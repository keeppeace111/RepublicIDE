import Foundation

enum JobState: String {
    case waiting = "等待"
    case active = "传输中"
    case pausing = "暂停中"
    case paused = "已暂停"
    case cancelling = "取消中"
    case done = "完成"
    case failed = "中断"
    case stopped = "已取消"
    case skipped = "已跳过"
}
final class Job {
    let store: Store
    let task: TransferRecord
    var id: UUID { task.id }
    var item: Node { task.item }
    var dest: String { task.dest }
    var upload: Bool { task.upload }
    var state: JobState = .waiting
    var detail = "", percent: Double = 0
    var firstOffset: Int64 = 0
    var resumedBytes: Int64 = 0
    var reusedFiles = 0
    private let gate = NSLock()
    enum Interrupt { case pause, discard }
    private var request: Interrupt?
    var interrupt: Interrupt? {
        gate.lock()
        defer { gate.unlock() }
        return request
    }
    func set(_ value: Interrupt?) {
        gate.lock()
        request = value
        gate.unlock()
    }
    func check() throws { if interrupt != nil { throw KError("传输已中断") } }
    init(_ record: TransferRecord, _ fs: Store) {
        store = fs
        task = record
    }
    var running: Bool { [.waiting, .active, .pausing, .cancelling].contains(state) }
    var resumable: Bool { state == .paused || state == .failed }
}
private struct MoveTotals {
    var count = 0, skips = 0, prior = 0
    var offset: Int64 = 0
    var finalSize: Int64 = 0
}
final class MoveQueue {
    private(set) var jobs = [Job]()
    var refresh: (() -> Void)?
    var didFinish: ((Job) -> Void)?
    var conflict: ((String) -> Int)?
    var problem: ((String) -> Void)?
    var storageRoot: URL?
    private var journal: TransferJournal?
    private var busy = false
    #if SFTP_TEST
        var testProgress: ((UUID, Int64, Int64) -> Void)?
    #endif
    var hasRunning: Bool { busy || jobs.contains { $0.running } }
    func bind(_ store: Store, profile: SSHProfile?) throws {
        guard !hasRunning else { throw KError("请等待传输暂停") }
        jobs = []
        journal = nil
        if let root = storageRoot, let p = profile {
            let ledger = TransferJournal(at: root, profile: p)
            journal = ledger
            jobs = try ledger.restore().map {
                let job = Job($0, store)
                job.state = .paused
                job.detail = "已恢复任务，点“继续”校验断点"
                return job
            }
        }
        refresh?()
    }
    func unbind() {
        guard !hasRunning else { return }
        jobs = []
        journal = nil
        refresh?()
    }
    @discardableResult func add(_ items: [Node], upload: Bool, dir: String, store: Store) -> Int {
        var added = 0
        for n in items {
            let dest = mergePath(dir, n.name)
            if let prior = jobs.first(where: {
                $0.store === store && $0.item.path == n.path && $0.dest == dest && $0.upload == upload
                    && ($0.running || $0.resumable)
            }) {
                if prior.resumable {
                    prior.set(nil)
                    prior.state = .waiting
                    prior.detail = "等待续传"
                    added += 1
                }
                continue
            }
            let task = TransferRecord(id: UUID(), upload: upload, item: n, dest: dest, created: Date())
            guard task.valid else {
                problem?("文件或目标路径无效")
                continue
            }
            do { try journal?.create(task) } catch {
                problem?("无法写入续传队列。" + error.localizedDescription)
                break
            }
            jobs.append(Job(task, store))
            added += 1
        }
        refresh?()
        pump()
        return added
    }
    func resume(_ j: Job) {
        guard j.resumable, jobs.contains(where: { $0 === j }) else { return }
        j.set(nil)
        j.state = .waiting
        j.detail = "等待续传"
        refresh?()
        pump()
    }
    func pause(_ j: Job) {
        if j.state == .waiting {
            j.state = .paused
            j.detail = "等待继续"
        } else if j.state == .active {
            j.set(.pause)
            j.state = .pausing
        }
        refresh?()
    }
    func pauseAll() { for j in jobs where j.running { pause(j) } }
    func discard(_ j: Job) {
        guard j.running || j.resumable, j.state != .cancelling else { return }
        if j.state == .waiting { j.state = .paused }
        let inFlight = j.state == .active || j.state == .pausing
        j.set(.discard)
        j.state = .cancelling
        refresh?()
        if !inFlight { removePending(j) }
    }
    func prune() {
        jobs.removeAll { !$0.running && !$0.resumable }
        refresh?()
    }
    private func clean(_ j: Job, _ pair: FilePair) throws {
        guard let client = j.store.client else { throw KError("原连接不可用") }
        if j.upload {
            try client.discardUpload(URL(fileURLWithPath: pair.source), to: pair.destination, resumeID: j.id)
        } else {
            try client.discardDownload(pair.source, to: URL(fileURLWithPath: pair.destination), resumeID: j.id)
        }
        journal?.unmark(j.id, pair)
    }
    private func removePending(_ j: Job) {
        let db = journal
        j.store.load({ [self] _ in
            if let db = db { for pair in try db.pending(j.task) { try clean(j, pair) } }
            try db?.delete(j.id)
        }) { [self] outcome in
            switch outcome {
            case .success:
                j.state = .stopped
                j.detail = "已取消，已完成的文件保留"
            case .failure(let e):
                j.state = .failed
                j.detail = "清理未完成，请重连后再取消。" + e.localizedDescription
            }
            refresh?()
            didFinish?(j)
            pump()
        }
    }
    private func pump() {
        guard !busy, let j = jobs.first(where: { $0.state == .waiting }) else { return }
        busy = true
        j.state = .active
        j.detail = "正在核对文件与断点…"
        j.firstOffset = 0
        refresh?()
        j.store.load({ [self] _ in try run(j) }) { [self] result in
            busy = false
            switch result {
            case .success(let totals):
                j.state = totals.count == 0 && totals.skips > 0 ? .skipped : .done
                j.percent = 1
                j.resumedBytes = totals.offset
                j.reusedFiles = totals.prior
                j.detail = j.item.dir ? "完成 \(totals.count) 个文件" : formatBytes(totals.finalSize)
                if totals.prior > 0 { j.detail += " · 保留 \(totals.prior) 个已完成文件" }
                if totals.skips > 0 { j.detail += " · 跳过 \(totals.skips)" }
                if totals.offset > 0 { j.detail += " · 从 " + formatBytes(totals.offset) + " 续传" }
            case .failure(let e):
                if j.interrupt == .discard {
                    j.state = .cancelling
                    removePending(j)
                    return
                }
                if j.interrupt == .pause {
                    j.state = .paused
                } else {
                    j.state = .failed
                    j.detail = e.localizedDescription
                }
                if j.store.client?.isConnected != true {
                    for w in jobs where w.state == .waiting {
                        w.state = .paused
                        w.detail = "等待重连原站点"
                    }
                }
            }
            refresh?()
            didFinish?(j)
            pump()
        }
    }
    private func run(_ j: Job) throws -> MoveTotals {
        let local = Store()
        let src = j.upload ? local : j.store
        let dst = j.upload ? j.store : local
        guard let client = j.store.client, client.isConnected else { throw KError("请重新连接原站点") }
        // Recheck the selected parent when the queued job actually starts.
        // A changed symlink must not redirect a drop to a different folder.
        let targetParent = parentOf(j.dest)
        guard let folder = try dst.stat(targetParent), folder.dir, !folder.link,
            try dst.resolve(targetParent) == targetParent
        else { throw KError("目标文件夹已改变，请重新选择传输位置。") }
        let history = try TransferReceipts(journal: journal, task: j.task)
        var result = MoveTotals()
        var all = false
        var last = 0.0
        let db = journal
        let pending = try db?.pending(j.task) ?? []
        var leftovers = Set(pending.map { $0.source })
        func visit(_ n: Node, _ dest: String, _ depth: Int) throws {
            try j.check()
            guard depth < 80, validName(n.name) else { throw KError("文件名无效或目录过深") }
            if n.link {
                result.skips += 1
                return
            }
            let existing = try dst.stat(dest)
            if existing?.link == true { throw KError("目标是符号链接，已停止传输") }
            if n.dir {
                if let current = existing {
                    guard current.dir else { throw KError("同名文件已存在") }
                } else {
                    try dst.mkdir(dest)
                }
                for child in try src.listing(n.path) {
                    if child.name.hasPrefix(".kitedesk-") && child.name.hasSuffix(".part") { continue }
                    try visit(child, mergePath(dest, child.name), depth + 1)
                }
                return
            }
            let pair = FilePair(source: n.path, destination: dest)
            let hadPart = leftovers.remove(n.path) != nil
            if existing?.dir == true { throw KError("目标已有同名文件夹") }
            if let current = existing, history.contains(n, current) {
                if hadPart { try clean(j, pair) }
                result.prior += 1
                result.count += 1
                return
            }
            if existing != nil && !all {
                let option = DispatchQueue.main.sync { self.conflict?(j.store.title + "\n" + dest) ?? 1 }
                if option == 1 {
                    if hadPart { try clean(j, pair) }
                    result.skips += 1
                    return
                }
                if option == 2 { all = true }
                if option != 0 && option != 2 {
                    j.set(.discard)
                    try j.check()
                }
            }
            try j.check()
            try db?.mark(j.id, pair)
            let started = ProcessInfo.processInfo.systemUptime
            var start: Int64?
            let progress: (Int64, Int64) throws -> Void = { [weak self] sent, total in
                #if SFTP_TEST
                    self?.testProgress?(j.id, sent, total)
                #endif
                let initial = start == nil
                if initial { start = sent }
                let prior = start ?? 0
                let now = ProcessInfo.processInfo.systemUptime
                if now - last >= 0.14 || (initial && prior > 0) || j.interrupt != nil {
                    last = now
                    kdAsync {
                        guard j.state == .active || j.state == .pausing else { return }
                        j.firstOffset = prior
                        j.percent = total > 0 ? Double(sent) / Double(total) : 0
                        j.detail =
                            (prior > 0 ? "续传 · " : "") + n.name + "   " + String(Int(j.percent * 100)) + "%   "
                            + formatBytes(sent) + " / " + formatBytes(total)
                        if now - started > 0.25 && sent > prior {
                            let rate = Int64(Double(sent - prior) / (now - started))
                            j.detail += "  ·  " + formatBytes(rate) + "/s"
                        }
                        self?.refresh?()
                    }
                }
                try j.check()
            }
            if j.upload {
                try client.upload(
                    URL(fileURLWithPath: n.path), to: dest, overwrite: existing != nil, resumeID: j.id,
                    progress: progress)
            } else {
                try client.download(
                    n.path, to: URL(fileURLWithPath: dest), overwrite: existing != nil, resumeID: j.id,
                    progress: progress)
            }
            result.offset += start ?? 0
            result.finalSize = n.size
            if j.item.dir, let post = try dst.stat(dest) { try history.record(n, post) }
            db?.unmark(j.id, pair)
            result.count += 1
        }
        guard let actual = try src.stat(j.item.path), actual.dir == j.item.dir else {
            throw KError("源路径不存在或文件类型已变化")
        }
        try visit(actual, j.dest, 0)
        if !leftovers.isEmpty { throw KError("目录中有未完成的源文件已移走。恢复源文件后继续，或取消任务以清理断点。") }
        try db?.delete(j.id)
        return result
    }
}
