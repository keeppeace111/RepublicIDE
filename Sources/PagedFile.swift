import Foundation
import CryptoKit
import Darwin

/// Byte-addressed pages keep opening and jumping independent of file size.
/// All I/O runs on Store.queue. Only the first page and the displayed one need text buffers.
final class PagedFile {
    private typealias Change = SFTPClient.EditorChange
    struct Page {
        let text: String
        let index: Int
        let start, end: Int64
        let fragment: Bool
        fileprivate let openEnd: Bool
        fileprivate let digest: SHA256.Digest
        fileprivate let generation: UInt64
        fileprivate var parts = [Page]()
        fileprivate var scanBytes: Data?
        var firstLine = 1
        var lineCount = 1
        var focusLine = 1
        var focusOffset = 0
        var match: NSRange?
        var targetLine = 1
    }

    private static let scanDigest = SHA256.hash(data: Data())
    private static let step: Int64 = 128 * 1024
    private static let back: Int64 = 48 * 1024
    private static let look: Int64 = 64 * 1024
    private static let chunk: Int64 = 512 * 1024
    private let store: Store
    private let path: String
    private var modified: Date?
    private var identity: Identity?
    private var generation: UInt64 = 0
    private(set) var size: Int64
    private(set) var firstText = ""
    private var needsFirst = true
    private var edits = [Int: Change]()
    private var digests = [Int: SHA256.Digest]()
    private var scratch: Int32 = -1
    private var cursor: Int64 = 0
    private var originals = [Int:Int64]()
    private(set) var savedDelta: SaveReceipt?
    private(set) var recovered = false
    private var blockedSave: KError?
    var beginCommit: (() -> Bool)?
    struct SaveReceipt {
        let id:String, mode:String
        let uploaded:Int64, scanned:Int64
        let inplace:Bool, written:Int64, journalBytes:Int64
        var summary:String {
            let detail = mode == "updated" ? "索引已增量更新" :
                (mode == "temporary" ? "临时索引已更新" : "尚无可复用的索引")
            let write = inplace ? "原位写入 \(written) 字节    ·    " : ""
            return write + "已上传 \(uploaded) 字节更改    ·    " + detail
        }
    }
    private var known = true
    // Serialised by Store.queue. The UI copies the state on command completion.
    private var indexID = ""
    private var scanLocally = false
    private var remoteParts = [Page]()
    private struct Delta { let breaks: Int, split: Bool, terminalBreak: Bool }
    private var deltas = [Int:Delta]()
    private var stagedLayout = [Int:Int]()
    private(set) var indexStatus = ""
    var approveScan: ((String) -> Bool)?
    #if SFTP_TEST
    private(set) var windowBytes: Int64 = 0
    #endif
    // One counter per 128 KiB, never an offset per line or an index of cells.
    private var breaks = [Int: Int]()
    private var prefix = [0]
    private var lastNonempty = [Int: Bool]()
    private(set) var totalLines: Int?
    var dirty: Bool { !edits.isEmpty }
    var count: Int {
        // Fold a short tail into its preceding page. Otherwise a boundary
        // advanced to the final line ending could leave an empty last page.
        max(1, Int(size / Self.step) + (size % Self.step > Self.look + 4 ? 1 : 0))
    }
    #if SFTP_TEST
    private(set) var fetched: Int64 = 0
    #endif

    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: Int64
        let mode: mode_t
        let modified, changed: Int, modifiedNanos, changedNanos: Int
        init(_ s: Darwin.stat) throws {
            guard s.st_mode & S_IFMT == S_IFREG else { throw KError("请选择普通文本文件。") }
            device = s.st_dev; inode = s.st_ino; size = s.st_size; mode = s.st_mode
            modified = s.st_mtimespec.tv_sec; modifiedNanos = s.st_mtimespec.tv_nsec
            changed = s.st_ctimespec.tv_sec; changedNanos = s.st_ctimespec.tv_nsec
        }
        init(path: String) throws {
            var s = Darwin.stat()
            guard Darwin.lstat(path, &s) == 0 else { throw PagedFile.io("无法获取文件信息") }
            try self.init(s)
        }
        init(fd: Int32) throws {
            var s = Darwin.stat()
            guard Darwin.fstat(fd, &s) == 0 else { throw PagedFile.io("无法确认文件状态") }
            try self.init(s)
        }
    }
    private static func io(_ action: String) -> KError {
        KError(action + " · " + String(cString: strerror(errno)))
    }
    private static var conflict: KError {
        KError("原文件已移动或被其他程序修改，请先保留当前编辑内容并重新打开。")
    }
    private static var unknownCommit: KError {
        KError("无法确认上次保存结果，已禁止重复提交。请保留当前修改并重新打开文件，核对服务器内容。")
    }
    private static func nodeError(_ code:String?) -> KError {
        switch code {
        case "changed": return conflict
        case "uncertain": return unknownCommit
        case "busy": return KError("服务器文件正被占用。请等待其他操作结束后重新打开文件。")
        case "unsafe": return KError("服务器无法安全写入该文件。请检查文件权限、硬链接和文件系统锁支持，核对后重新打开。")
        case "recovery": return KError("无法安全恢复上次中断的保存。请保留原文件和 .undo 日志，核对文件状态后重新打开。")
        default: return KError("服务器保存失败，请检查写入权限、可用空间和文件状态。修改仍保留在本机。")
        }
    }
    private static func recoverIfNeeded(_ client:SFTPClient, path:String) throws -> Bool {
        // Use the exact UTF-8 basename sent over SFTP, including decomposed
        // Unicode. Avoid starting the SSH helper for an ordinary clean open.
        let bytes = Array(path.utf8)
        let start = bytes.lastIndex(of:47).map { $0 + 1 } ?? 0
        let hash = SHA256.hash(data:Data(bytes[start...])).map { String(format:"%02x",$0) }.joined()
        let journal = String(decoding:bytes[..<start],as:UTF8.self) + ".kitedesk-" + hash + ".undo"
        guard let marker = try client.stat(journal) else { return false }
        guard !marker.isDirectory, !marker.isLink,
              let result = try client.indexQuery(["op":"saveRecover","path":path],cancelled:{false},progress:{_,_ in})
        else { throw nodeError("recovery") }
        guard result["ok"] as? Bool == true else {
            let reason = result["error"] as? String
            throw nodeError(reason == "busy" || reason == "changed" || reason == "unsafe" ? reason : "recovery")
        }
        guard let restored = result["recovered"] as? Bool, try client.stat(journal) == nil
        else { throw nodeError("recovery") }
        return restored
    }
    init(store: Store, path: String) throws {
        self.store = store
        self.path = path
        if let client = store.client {
            recovered = try Self.recoverIfNeeded(client,path:path)
        }
        // Recovery can change the source identity. Read metadata only after
        // the journal has been resolved and before loading any source bytes.
        guard let node = try store.stat(path), !node.dir, !node.link, node.size >= 0 else {
            throw KError("仅支持按需打开普通文件。")
        }
        size = node.size
        modified = node.modified
        if !store.remote {
            let info = try Identity(path: path)
            guard info.size == size else { throw Self.conflict }
            identity = info
        }
    }

    deinit { releaseEdits() }
    private func releaseEdits() {
        if scratch >= 0 { Darwin.close(scratch); scratch = -1 }
        edits.removeAll(); digests.removeAll(); deltas.removeAll(); originals.removeAll()
        cursor = 0
    }

    private static func read(_ fd: Int32, _ offset: Int64, _ length: Int) throws -> Data {
        var result = Data(count: length)
        try result.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            var done = 0
            while done < length {
                let n = pread(fd, bytes.baseAddress!.advanced(by: done), length - done, offset + Int64(done))
                if n < 0 && errno == EINTR { continue }
                if n == 0 { throw conflict }
                guard n > 0 else { throw io("读取失败") }
                done += n
            }
        }
        return result
    }
    private static func write(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var done = 0
            while done < bytes.count {
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: done), bytes.count - done)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw io("写入失败，请检查剩余空间或权限") }
                done += n
            }
        }
    }

    private func reader<T>(_ body: ((_ range: Range<Int64>) throws -> Data) throws -> T) throws -> T {
        guard known else { throw Self.conflict }
        if let client = store.client {
            return try client.withEditorReader(path, size: size, modified: modified, body)
        }
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Self.io("文件打开失败") }
        defer { Darwin.close(fd) }
        guard try Identity(fd: fd) == identity else { throw Self.conflict }
        let result = try body { try Self.read(fd, $0.lowerBound, $0.count) }
        guard try Identity(fd: fd) == identity else { throw Self.conflict }
        return result
    }

    func load(_ index: Int) throws -> Page {
        guard index >= 0 && index < count else { throw KError("位置超出文件范围。") }
        if index != 0 && needsFirst { _ = try load(0) }
        return try reader { try piece(index, read: $0) }
    }

    private func piece(_ index: Int, scan: Bool = false, read: (Range<Int64>) throws -> Data) throws -> Page {
        let nominal = Int64(index) * Self.step
        let lower = max(0, nominal - Self.back - 1)
        let last = index == count - 1
        let upper = last ? size : nominal + min(size - nominal, Self.step + Self.look + 4)
        let data = try read(lower..<upper)
        #if SFTP_TEST
        fetched += Int64(data.count)
        #endif
        // Each boundary is a pure function of its nominal byte offset. Adjacent
        // requests agree even when pages are opened in reverse order.
        func boundary(_ absolute: Int64) -> (Int, Bool) {
            let offset = Int(absolute - lower)
            if data[offset - 1] == 10 || (data[offset - 1] == 13 && data[offset] != 10) {
                return (offset, false)
            }
            let limit = min(data.count, offset + Int(Self.look))
            for i in offset..<limit {
                if data[i] == 10 { return (i + 1, false) }
                if data[i] == 13 {
                    return (i + (i+1 < data.count && data[i+1] == 10 ? 2 : 1), false)
                }
            }
            for i in stride(from: offset - 1, through: offset - Int(Self.back), by: -1) {
                if data[i-1] == 10 || (data[i-1] == 13 && data[i] != 10) { return (i, false) }
            }
            // A single very long line can span several pages. Keep every UTF-8
            // scalar intact and use raw text rather than inventing a record.
            var cut = offset
            while cut < data.count && cut < offset + 3 && data[cut] & 0xc0 == 0x80 { cut += 1 }
            return (cut, true)
        }
        let a = index == 0 ? (data.starts(with: [0xef,0xbb,0xbf]) ? 3 : 0, false) : boundary(nominal)
        let b = last ? (data.count, false) : boundary(nominal + Self.step)
        let start = lower + Int64(a.0), end = lower + Int64(b.0)
        return try decode(data.subdata(in:a.0..<b.0), index:index, range:start..<end,
                          left:a.1, right:b.1, scan:scan)
    }

    private func decode(_ source:Data, index:Int, range:Range<Int64>, left:Bool, right:Bool,
                        scan:Bool = false) throws -> Page {
        let start = range.lowerBound, end = range.upperBound
        var bytes = source
        // A sequential scan needs raw bytes only. Never expose scan-only
        // pieces to the editor or stage them as validated edit targets.
        if scan && edits[index] == nil {
            var part = Page(text:"",index:index,start:start,end:end,fragment:false,
                            openEnd:right,digest:Self.scanDigest,generation:generation)
            part.scanBytes = bytes
            return part
        }
        let digest = SHA256.hash(data: bytes)
        if let patch = edits[index] {
            guard patch.range == start..<end, digest == patch.original else { throw Self.conflict }
            bytes = try Self.read(scratch, patch.offset, Int(patch.length))
            guard SHA256.hash(data: bytes) == digests[index] else { throw KError("暂存修改无法验证，请勿覆盖源文件。") }
        }
        guard !bytes.contains(0), let text = String(data: bytes, encoding: .utf8) else {
            throw KError("该区域含二进制数据或无效的 UTF-8 编码，未修改源文件。")
        }
        if index == 0 { firstText = text; needsFirst = false }
        var unbalanced = false
        if count > 1 { for ch in bytes where ch == 34 { unbalanced.toggle() } }
        return Page(text: text, index: index, start: start, end: end, fragment: left || right || unbalanced,
                    openEnd: right, digest: digest, generation: generation)
    }

    /// Edited ranges keep original coordinates until commit. Unlink the private
    /// spool immediately, so a crash also closes and removes its contents.
    func stage(_ page: Page, text: String) throws {
        guard page.generation == generation, page.end <= size else { throw Self.conflict }
        if !page.parts.isEmpty {
            try stageWindow(page, text)
            return
        }
        var value = text
        // A grid edit cannot merge the final record into an invisible next page.
        if page.end < size && !page.openEnd && !text.isEmpty && text.utf8.last != 10 && text.utf8.last != 13 {
            if page.text.hasSuffix("\r\n") { value += "\r\n" }
            else { value += page.text.utf8.last == 13 ? "\r" : "\n" }
        }
        let bytes = Data(value.utf8)
        guard !bytes.contains(0) else { throw KError("文本中含空字符，请删除后重试。") }
        let next = SHA256.hash(data: bytes)
        if next == digests[page.index] || (digests[page.index] == nil && next == page.digest) { return }
        forget(page.index)
        if next == page.digest {
            digests[page.index] = nil
            edits[page.index] = nil
            deltas[page.index] = nil

        } else {
            if scratch < 0 {
                var pattern = Array(FileManager.default.temporaryDirectory.appendingPathComponent("kd-page.XXXXXX").path.utf8CString)
                let fd = pattern.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
                guard fd >= 0 else { throw Self.io("无法暂存修改") }
                guard Darwin.unlink(String(cString: pattern)) == 0 else {
                    Darwin.close(fd); throw Self.io("无法保护临时文件")
                }
                _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
                scratch = fd
            }
            // Keep the first version of a touched source block on the same
            // unlinked private spool. Later edits need no SFTP read-back.
            if store.remote && originals[page.index] == nil {
                var original = Data(page.text.utf8)
                if SHA256.hash(data:original) != page.digest {
                    original = try reader { try $0(page.start..<page.end) }
                }
                guard SHA256.hash(data:original) == page.digest else { throw Self.conflict }
                guard lseek(scratch,cursor,SEEK_SET) == cursor else { throw Self.io("暂存定位失败") }
                try Self.write(scratch,original)
                originals[page.index] = cursor
                cursor += Int64(original.count)
            }
            guard lseek(scratch, cursor, SEEK_SET) == cursor else { throw Self.io("暂存定位失败") }
            try Self.write(scratch, bytes)
            edits[page.index] = Change(range: page.start..<page.end, original: page.digest,
                                       offset: cursor, length: Int64(bytes.count))
            digests[page.index] = next
            deltas[page.index] = Delta(breaks:Self.lineBreaks(value),split:page.fragment,
                                       terminalBreak:bytes.last == 10 || bytes.last == 13)
            cursor += Int64(bytes.count)
        }
        if page.index == 0 { firstText = value }
    }

    private func plan() throws -> ([Change], Int64) {
        guard known else { throw Self.conflict }
        let list = edits.values.sorted { $0.range.lowerBound < $1.range.lowerBound }
        var total = size, previous: Int64 = 0
        for (index, item) in edits {
            let data = try Self.read(scratch, item.offset, Int(item.length))
            guard SHA256.hash(data: data) == digests[index] else { throw KError("暂存内容不完整，已停止保存。") }
        }
        for item in list {
            guard item.range.lowerBound >= previous, item.range.upperBound <= size else { throw Self.conflict }
            let (new, overflow) = (total - Int64(item.range.count)).addingReportingOverflow(item.length)
            guard !overflow else { throw KError("目标文件长度超出文件系统的寻址范围。") }
            total = new; previous = item.range.upperBound
        }
        return (list, total)
    }

    private func publish(
        _ destination: URL, replace: Bool, cancelled: () -> Bool, progress: (Int64, Int64) -> Void
    ) throws -> Int64 {
        let (changes, total) = try plan()
        func check() throws {
            if cancelled() { throw KError("已取消保存，编辑内容仍在。") }
        }
        try check()
        if replace, let client = store.client {
            #if SFTP_TEST
            if client.subsystemFixtureOnly {
                try client.applyEditorChanges(path, size: size, modified: modified, changes: changes,
                                          newSize: total, readPatch: { try Self.read(self.scratch, $0, $1) },
                                          progress: { done, length in
                try check(); progress(done, length)
                }, check: check)
                return total
            }
            #endif
            savedDelta = try merge(client, total:total, cancelled:cancelled, progress:progress)
            return total
        }

        progress(0, total)
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".kitedesk-" + UUID().uuidString + ".part")
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Self.io("无法在目标目录创建临时文件") }
        var opened = true, published = false
        defer {
            if opened { Darwin.close(fd) }
            if !published { _ = Darwin.unlink(temp.path) }
        }
        _ = fcntl(fd, F_NOCACHE, 1)
        var written: Int64 = 0
        try reader { source in
            func transfer(_ range: Range<Int64>, from: (Range<Int64>) throws -> Data) throws {
                var pos = range.lowerBound
                while pos < range.upperBound {
                    try check()
                    let next = pos + min(Self.chunk, range.upperBound - pos)
                    try autoreleasepool {
                        let bytes = try from(pos..<next)
                        guard bytes.count == Int(next - pos) else { throw Self.conflict }
                        try Self.write(fd, bytes)
                    }
                    written += next - pos; pos = next
                    progress(written, total)
                }
            }
            var cursor: Int64 = 0
            for change in changes {
                try check()
                guard try SHA256.hash(data: source(change.range)) == change.original else { throw Self.conflict }
                try transfer(cursor..<change.range.lowerBound, from: source)
                try transfer(change.offset..<(change.offset + change.length)) {
                    try Self.read(self.scratch, $0.lowerBound, $0.count)
                }
                cursor = change.range.upperBound
            }
            try transfer(cursor..<size, from: source)
        }
        try check()
        guard written == total, try Identity(fd: fd).size == total else { throw KError("临时文件长度不匹配。") }
        if replace, let identity, fchmod(fd, identity.mode & 0o777) != 0 { throw Self.io("无法保留文件权限") }
        guard Darwin.fsync(fd) == 0 else { throw Self.io("文件同步失败") }
        opened = false
        guard Darwin.close(fd) == 0 else { throw Self.io("文件关闭失败") }
        try check()
        if replace {
            guard try Identity(path: path) == identity else { throw Self.conflict }
            guard Darwin.rename(temp.path, path) == 0 else { throw Self.io("未能替换源文件") }
        } else {
            guard renamex_np(temp.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                throw Self.io("无法保存副本，请使用未占用的文件名")
            }
        }
        published = true
        return total
    }

    func saveCopy(to url: URL, cancelled: () -> Bool, progress: (Int64, Int64) -> Void) throws {
        guard url.isFileURL else { throw KError("请选择本地目录。") }
        _ = try publish(url, replace: false, cancelled: cancelled, progress: progress)
    }

    func save(cancelled: () -> Bool, progress: (Int64, Int64) -> Void) throws {
        if let blockedSave { throw blockedSave }
        savedDelta = nil
        guard dirty else { return }
        let newSize = try publish(URL(fileURLWithPath: path), replace: true, cancelled: cancelled, progress: progress)
        // From this point onward the commit has succeeded. Never replay edits
        // if a later refresh or a network disconnection prevents new reads.
        generation &+= 1
        size = newSize
        indexID = savedDelta.flatMap { $0.mode == "missing" ? nil : $0.id } ?? ""
        indexStatus = savedDelta?.mode == "updated" ? "索引已增量更新" : ""
        remoteParts.removeAll(); stagedLayout.removeAll()
        breaks.removeAll(); lastNonempty.removeAll(); prefix = [0]; totalLines = nil
        releaseEdits()
        firstText = ""; needsFirst = true
        known = false
        if store.remote {
            if let node = try? store.stat(path), !node.dir, !node.link, node.size == newSize {
                modified = node.modified; known = true
            }
        } else if let current = try? Identity(path: path), current.size == newSize {
            identity = current; known = true
        }
    }
}

extension PagedFile {
    private func forget(_ i: Int) {
        breaks[i] = nil; lastNonempty[i] = nil
        if prefix.count > i + 1 { prefix.removeLast(prefix.count - i - 1) }
        totalLines = nil
    }

    // A moving window is always backed by the same original byte ranges. Map
    // unchanged prefixes/suffixes back to those ranges after an edit, snapping
    // cuts in the changed span to a line break. No overlapping disk patches.
    private func stageWindow(_ page: Page, _ text: String) throws {
        let parts = page.parts
        if text.utf8.elementsEqual(page.text.utf8) && !parts.contains(where: { edits[$0.index] != nil }) { return }
        var updated = text
        if page.end < size && !page.openEnd && !updated.isEmpty && updated.utf8.last != 10 && updated.utf8.last != 13 {
            updated += page.text.hasSuffix("\r\n") ? "\r\n" : page.text.utf8.last == 13 ? "\r" : "\n"
        }
        let old = Array(page.text.utf8), new = Array(updated.utf8)
        var pre = 0, post = 0
        while pre < min(old.count,new.count) && old[pre] == new[pre] { pre += 1 }
        while post < min(old.count,new.count) - pre && old[old.count-1-post] == new[new.count-1-post] { post += 1 }
        var oldEnd = 0, start = 0
        let before = edits, hashes = digests, first = firstText, previousDelta = deltas
        var newLayout = [Int:Int]()
        do {
            for p in parts {
                oldEnd += p.text.utf8.count
                var end = oldEnd <= pre ? oldEnd : oldEnd >= old.count - post ? new.count - (old.count - oldEnd) : new.count - post
                end = max(start,min(end,new.count))
                if p.index == parts.last!.index { end = new.count }
                else if p.openEnd {
                    while end < new.count && new[end] & 0xc0 == 0x80 { end += 1 }
                } else {
                    while end > start && end < new.count && new[end-1] != 10 && !(new[end-1] == 13 && new[end] != 10) { end += 1 }
                }
                let value = String(decoding:new[start..<end],as:UTF8.self)
                newLayout[p.index] = value.utf16.count
                if !value.utf8.elementsEqual(p.text.utf8) || digests[p.index] != nil {
                    try stage(p,text:value)
                }
                start = end
            }
        } catch {
            edits = before; digests = hashes; firstText = first; deltas = previousDelta
            throw error
        }
        stagedLayout = newLayout
        if !dirty { releaseEdits() }
    }

    // Reuse one file handle, including on SFTP. Sequential scans read each
    // aligned half-megabyte at most once while retaining only two such buffers.
    private func blocks<T>(_ cancel: () -> Bool, decoding: Range<Int> = 0..<0,
                           _ body: ((Int) throws -> Page) throws -> T) throws -> T {
        try withoutActuallyEscaping(cancel) { cancel in
        try reader { input in
            try withoutActuallyEscaping(input) { source in
            var recent = [(Int64, Data)]()
            func read(_ range: Range<Int64>) throws -> Data {
                var pos = range.lowerBound
                var data = Data(capacity: range.count)
                while pos < range.upperBound {
                    let base = pos / Self.chunk * Self.chunk
                    if let i = recent.firstIndex(where:{ $0.0 == base }) {
                        if i > 0 { recent.swapAt(0,i) }
                    } else {
                        if cancel() { throw KError("已取消") }
                        let d = try source(base..<(base + min(size-base, Self.chunk)))
                        recent.insert((base,d),at:0)
                        if recent.count > 2 { recent.removeLast() }
                    }
                    let end = min(range.upperBound, base + Int64(recent[0].1.count))
                    guard end > pos else { throw Self.conflict }
                    data.append(recent[0].1[Int(pos-base)..<Int(end-base)])
                    pos = end
                }
                return data
            }
            return try body { i in
                if cancel() { throw KError("已取消") }
                return try autoreleasepool { try self.piece(i,scan: !decoding.contains(i),read:read) }
            }
            }
        }
        }
    }
    private static func lineBreaks(_ s: String) -> Int {
        var n = 0, cr = false
        for b in s.utf8 {
            if b == 13 || (b == 10 && !cr) { n += 1 }
            cr = b == 13
        }
        return n
    }
    private func remember(_ p: Page) {
        if breaks[p.index] == nil {
            if let data = p.scanBytes {
                breaks[p.index] = data.withUnsafeBytes { raw -> Int in
                    var n = 0, prev: UInt8 = 0
                    for byte in raw.bindMemory(to: UInt8.self) {
                        if byte == 13 || (byte == 10 && prev != 13) { n += 1 }
                        prev = byte
                    }
                    return n
                }
            } else { breaks[p.index] = Self.lineBreaks(p.text) }
        }
        if let b = p.scanBytes?.last ?? p.text.utf8.last { lastNonempty[p.index] = b == 10 || b == 13 }
        while let n = breaks[prefix.count-1], prefix.count <= count { prefix.append(prefix.last! + n) }
        if prefix.count == count + 1 && totalLines == nil {
            let end = lastNonempty.keys.max().flatMap { lastNonempty[$0] } ?? false
            totalLines = max(1, prefix.last! + (end ? 0 : 1))
        }
    }
    private func indexTo(_ end: Int, read: (Int) throws -> Page,
                         progress: (Int64,Int64)->Void) throws {
        while prefix.count <= end {
            let k = prefix.count - 1
            let page = try read(k)
            remember(page)
            progress(page.end, size)
        }
    }
    func window(_ index: Int, cancelled: () -> Bool = {false},
                progress: (Int64, Int64)->Void = {_,_ in}) throws -> Page {
        guard index >= 0 && index < count else { throw KError("已到达文件边界") }
        // Initial open and nearby sequential reads stay instant. A random
        // seek never scans across the network without explicit permission.
        if store.remote && !scanLocally && (!indexID.isEmpty || index > prefix.count) {
            if let result = try query(["op":"window","block":index],cancelled,progress) {
                guard result["block"] as? Int == index else { throw Self.conflict }
                return try showIndexed(result, cancelled)
            }
        }
        let begin = max(0,index-1), finish = min(count,index+2)
        if needsFirst && begin > 0 { remember(try load(0)) }
        return try blocks(cancelled,decoding:begin..<finish) { read in
            try indexTo(begin,read:read,progress:progress)
            var parts = [Page]()
            var text = "", focus = 0
            for i in begin..<finish {
                let p = try read(i)
                if i == index { focus = text.utf16.count }
                remember(p); parts.append(p); text += p.text
            }
            let left = parts.first!, right = parts.last!
            let start = prefix[begin] + 1, center = prefix[index] + 1
            var result = Page(text:text,index:index,start:left.start,end:right.end,
                              fragment:parts.contains { $0.fragment },openEnd:right.openEnd,
                              digest:left.digest,generation:generation)
            result.parts = parts; result.firstLine = start
            result.lineCount = max(1,prefix[finish] - prefix[begin] + ((text.utf8.last == 10 || text.utf8.last == 13) ? 0 : 1))
            result.focusLine = center; result.targetLine = center; result.focusOffset = focus
            return result
        }
    }

    func jump(line: Int, cancelled: () -> Bool, progress: (Int64,Int64)->Void) throws -> Page {
        guard line > 0 else { throw KError("行号从 1 开始。") }
        if let response = try query(["op":"line","line":line],cancelled,progress) {
            guard response["found"] as? Bool == true else {
                throw KError(totalLines.map { "文件共有 \($0) 行，行号超出范围。" } ?? "行号超出文件范围。")
            }
            let window = try showIndexed(response,cancelled)
            return try locate(line, in:window)
        }
        if prefix.count <= count && prefix.last! < line {
            try blocks(cancelled) { read in
                while prefix.count <= count && prefix.last! < line {
                    let p = try read(prefix.count - 1)
                    remember(p); progress(p.end,size)
                }
            }
        }
        if let totalLines, line > totalLines { throw KError("文件共有 \(totalLines) 行，行号超出范围。") }
        var lo = 0, hi = prefix.count-1
        while lo < hi {
            let m = (lo + hi) / 2
            if prefix[m] < line - 1 { lo = m+1 } else { hi = m }
        }
        let index = max(0,min(count-1,lo-1))
        return try locate(line, in:window(index,cancelled:cancelled,progress:progress))
    }
    private func locate(_ line:Int, in initial:Page) throws -> Page {
        var w = initial
        var local = 0, current = w.firstLine
        let raw = Array(w.text.utf8)
        while current < line && local < raw.count {
            let b = raw[local]; local += 1
            if b == 13 && local < raw.count && raw[local] == 10 { local += 1 }
            if b == 13 || b == 10 { current += 1 }
        }
        guard current == line else { throw KError("没有找到指定行。") }
        w.match = NSRange(location:String(decoding:raw[..<local],as:UTF8.self).utf16.count,length:0)
        w.targetLine = line
        return w
    }
}

extension PagedFile {
    /// Literal UTF-8 search with a sliding overlap. Search includes the staged
    /// edits, and wraps once. Only an actual match needs a UTF-16 conversion.
    func search(_ term: String, from page: Page, offset: Int, backwards: Bool,
                cancelled: () -> Bool, progress: (Int64,Int64)->Void) throws -> Page? {
        guard !term.isEmpty, page.generation == generation else { return nil }
        let needle = Data(term.utf8)
        guard needle.count <= 65536 else { throw KError("查找内容过长。") }
        if store.remote && !scanLocally {
            let result = try indexedSearch(term,page,offset,backwards,cancelled,progress)
            if !scanLocally { return result }
        }
        let lower = page.parts.first?.index ?? page.index
        let hit: (Int,Int)? = try blocks(cancelled,decoding:lower..<(lower+max(1,page.parts.count))) { read in
            var center = lower, at = max(0,offset)
            var active = try read(center)
            while at > active.text.utf16.count && center + 1 < count {
                at -= active.text.utf16.count; center += 1
                active = try read(center)
            }
            let start = (active.text as NSString).substring(to:min(at,active.text.utf16.count)).utf8.count
            func scan(_ first: Int, _ final: Int, wrapped: Bool) throws -> (Int, Int)? {
                var carry = Data(), i = first
                var prior = [(Int,Int)]()
                while backwards ? i >= final : i <= final {
                    let p = i == center ? active : try read(i)
                    remember(p)
                    let raw = p.scanBytes ?? Data(p.text.utf8)
                    var l = 0, r = raw.count
                    // Only split on the first pass. A match may contain
                    // the original caret, including at a fragment boundary.
                    if i == center && !wrapped {
                        if backwards { r = min(start,r) } else { l = min(start,r) }
                    }
                    let part = l == 0 && r == raw.count ? raw : raw.subdata(in:l..<r)
                    let segment = backwards ? part + carry : carry + part
                    if let match = segment.range(of:needle,options:backwards ? .backwards : []) {
                        if backwards { return (i,l + match.lowerBound) }
                        var pos = match.lowerBound - carry.count
                        if pos >= 0 { return (i,l+pos) }
                        for (id,n) in prior.reversed() {
                            pos += n
                            if pos >= 0 {return (id,pos)}
                        }
                    }
                    let keep = min(needle.count-1,segment.count)
                    carry = backwards ? Data(segment.prefix(keep)) : Data(segment.suffix(keep))
                    if !backwards {
                        prior.append((i,r))
                        if prior.count > 8 { prior.removeFirst() }
                    }
                    progress(backwards ? size - p.start : p.end,size)
                    i += backwards ? -1 : 1
                }
                return nil
            }
            if let hit = try scan(center,backwards ? 0 : count-1,wrapped:false) { return hit }
            let overlap = backwards ? max(0,center-1) : min(count-1,center+1)
            return try scan(backwards ? count-1 : 0,overlap,wrapped:true)
        }
        guard let (index,byte) = hit else { return nil }
        var w = try window(index,cancelled:cancelled,progress:progress)
        let before = w.parts.prefix(while:{$0.index < index}).reduce(0) { $0 + $1.text.utf8.count }
        let prefix = String(decoding:w.text.utf8.prefix(before+byte),as:UTF8.self)
        let location = prefix.utf16.count
        w.targetLine = w.firstLine + Self.lineBreaks(prefix)
        w.match = NSRange(location:location,length:min(term.utf16.count,w.text.utf16.count-location))
        return w
    }
}

// MARK: - File-node index
extension PagedFile {
    private func localFallback(_ why: String) throws {
        #if SFTP_TEST
        let permission = approveScan?(why) ?? true
        #else
        let permission = approveScan?(why) ?? false
        #endif
        guard permission else { throw KError("已停止，未传输整份文件。") }
        scanLocally = true
        indexStatus = "本地分块扫描"
    }

    private func baseRequest(_ op:String) -> [String:Any] {
        ["op":op,"platform":"mac","path":path,"size":size,
         "mtime":Int64(modified?.timeIntervalSince1970 ?? -1),"id":indexID]
    }

    // Validate a file identity supplied over the SSH channel, in addition to
    // SFTP v3's seconds-only size/time checks on the open file handle.
    private func checkIndex(_ cancel: () -> Bool) throws {
        guard !cancel() else { throw KError("已取消") }
        guard let client = store.client, !indexID.isEmpty,
              let reply = try client.indexQuery(baseRequest("check"),cancelled:cancel,progress:{_,_ in})
        else { throw Self.conflict }
        if let code = reply["error"] as? String, ["busy","recovery","unsafe","uncertain"].contains(code) {
            throw Self.nodeError(code)
        }
        guard reply["ok"] as? Bool == true, reply["id"] as? String == indexID
        else { throw Self.conflict }
    }

    private func query(_ fields:[String:Any], _ cancel: () -> Bool, _ progress:(Int64,Int64)->Void)
        throws -> [String:Any]? {
        guard let client = store.client, !scanLocally else { return nil }
        guard known else { throw Self.conflict }
        guard !cancel() else { throw KError("已取消") }
        if deltas.count > 32_768 {
            try localFallback("未保存的修改分布在过多区段。")
            return nil
        }
        var request = baseRequest("window").merging(fields) { _, v in v }
        if dirty { request["edits"] = deltas.map { [$0.key,$0.value.breaks] } }
        if let last = deltas[count-1] { request["terminalBreak"] = last.terminalBreak }
        let response = try client.indexQuery(request,cancelled:cancel,progress:progress)
        guard !cancel() else { throw KError("已取消") }
        guard let result = response, result["ok"] as? Bool == true else {
            if let code = response?["error"] as? String, code != "unavailable" {
                if ["changed","busy","recovery","unsafe","uncertain"].contains(code) { throw Self.nodeError(code) }
                throw KError("服务器无法确认文件位置，请检查文件类型并重新打开。")
            }
            try localFallback("节点未提供 Python 3、SSH 命令通道或索引服务暂不可用。")
            return nil
        }
        guard let id = result["id"] as? String, !id.isEmpty, id.count <= 512,
              indexID.isEmpty || indexID == id else { throw Self.conflict }
        indexID = id
        if let total = result["total"] as? Int, total >= 1, Int64(total) - 1 <= size || dirty {
            totalLines = total
        } else { totalLines = nil }
        if result["stored"] as? Bool == true {
            indexStatus = result["cached"] as? Bool == true ? "服务器索引已复用" : "服务器索引已保存"
        } else { indexStatus = "服务器临时索引" }
        return result
    }

    // Ranges must correspond to the neighbouring deterministic editor blocks.
    // Read exactly their union, reusing overlapping immutable source pieces.
    private func showIndexed(_ reply:[String:Any], _ cancel: () -> Bool) throws -> Page {
        guard let index = reply["block"] as? Int, index >= 0 && index < count,
              let first = reply["first"] as? Int, first >= 1,
              let bounds = reply["bounds"] as? [[Any]] else { throw Self.conflict }
        let begin = max(0,index-1), finish = min(count,index+2)
        guard bounds.count == finish-begin else { throw Self.conflict }
        var ranges = [Range<Int64>](), splits = [(Bool,Bool)]()
        for (n,row) in bounds.enumerated() {
            let i = begin+n
            let nominal = Int64(i)*Self.step
            guard row.count == 4, let a = row[0] as? Int64, let b = row[1] as? Int64,
                  let left = row[2] as? Bool, let right = row[3] as? Bool,
                  a >= 0 && b > a && b <= size && b-a <= Self.step*3,
                  i == 0 ? a == 0 || a == 3 : a >= nominal-Self.back && a <= nominal+Self.look+4,
                  i == count-1 ? b == size : b >= nominal+Self.step-Self.back && b <= nominal+Self.step+Self.look+4,
                  n == 0 || (ranges[n-1].upperBound == a && splits[n-1].1 == left)
            else { throw Self.conflict }
            ranges.append(a..<b); splits.append((left,right))
        }
        if needsFirst && begin > 0 { _ = try load(0) }
        var pieces = [Page?](repeating:nil,count:ranges.count)
        for i in ranges.indices {
            let range = ranges[i]
            // Never reuse a pre-edit page when a patch has appeared or been undone.
            if let part = remoteParts.first(where: { $0.index == begin+i }),
                part.start == range.lowerBound, part.end == range.upperBound,
                SHA256.hash(data:Data(part.text.utf8)) == (digests[part.index] ?? part.digest) {
                pieces[i] = part
            }
        }
        if let low = pieces.firstIndex(where:{$0 == nil}), let high = pieces.lastIndex(where:{$0 == nil}) {
            try reader { read in
                let start = ranges[low].lowerBound, end = ranges[high].upperBound
                var raw = Data(capacity:Int(end-start)), pos = start
                while pos < end {
                    guard !cancel() else { throw KError("已取消") }
                    let stop = pos+min(end-pos,Self.chunk)
                    raw.append(try read(pos..<stop))
                    #if SFTP_TEST
                    windowBytes += stop-pos; fetched += stop-pos
                    #endif
                    pos = stop
                }
                guard raw.count == Int(end-start) else { throw Self.conflict }
                for i in low...high where pieces[i] == nil {
                    let r = ranges[i]
                    let data = raw.subdata(in:Int(r.lowerBound-start)..<Int(r.upperBound-start))
                    pieces[i] = try decode(data,index:begin+i,range:r,left:splits[i].0,right:splits[i].1)
                }
            }
        }
        try checkIndex(cancel)
        let parts = pieces.compactMap{$0}
        guard parts.count == bounds.count, let left = parts.first, let right = parts.last else {throw Self.conflict}
        let text = parts.map(\.text).joined()
        let prior = parts.prefix(index-begin).map(\.text).joined()
        let ending = text.utf8.last
        guard first < Int.max - text.utf8.count - 2 else { throw Self.conflict }
        var w = Page(text:text,index:index,start:left.start,end:right.end,fragment:parts.contains{$0.fragment},
                     openEnd:right.openEnd,digest:left.digest,generation:generation)
        w.parts = parts
        w.firstLine = first
        w.lineCount = max(1, Self.lineBreaks(text) + (ending == 10 || ending == 13 ? 0 : 1))
        w.focusOffset = prior.utf16.count
        w.focusLine = first + Self.lineBreaks(prior)
        w.targetLine = w.focusLine
        remoteParts = parts
        return w
    }

    private struct Hit {
        let block:Int, offset:Int, wrapped:Bool
        func precedes(_ other:Hit, _ back:Bool) -> Bool {
            if wrapped != other.wrapped { return !wrapped }
            if block != other.block { return back ? block > other.block : block < other.block }
            return back ? offset > other.offset : offset < other.offset
        }
    }

    // Modified bytes stay in the local unlinked spool. Only changed block
    // numbers and line counts cross SSH. Interleave matches in document order.
    private func indexedSearch(_ term:String, _ page:Page, _ offset:Int, _ back:Bool,
                               _ cancel: () -> Bool, _ progress:(Int64,Int64)->Void) throws -> Page? {
        if dirty && (term.utf8.contains(10) || term.utf8.contains(13) || deltas.values.contains(where:{$0.split})) {
            try localFallback("查找涉及跨区段的未保存内容。保留在本机的修改不会发往服务器。")
            return nil
        }
        let parts = page.parts.isEmpty ? [page] : page.parts
        var start = parts[0].index, at = max(0,offset)
        for part in parts {
            start = part.index
            let length = stagedLayout[start] ?? part.text.utf16.count
            if at <= length || part.index == parts.last!.index { at = min(at,length); break }
            at -= length
        }
        guard let response = try query(["op":"search","needle":term,"block":start,
                                        "offset":at,"back":back],cancel,progress) else { return nil }
        var best:Hit?
        var local = false
        if response["found"] as? Bool == true {
            guard let n = response["block"] as? Int, let u = response["offset"] as? Int,
                n >= 0 && n < count && u >= 0, edits[n] == nil else { throw Self.conflict }
            let wrapped = back ? (n > start || (n == start && u >= at)) : (n < start || (n == start && u < at))
            best = Hit(block:n,offset:u,wrapped:wrapped)
        }
        for (i,patch) in edits {
            guard !cancel() else { throw KError("已取消") }
            try autoreleasepool {
                let bytes = try Self.read(scratch,patch.offset,Int(patch.length))
                guard SHA256.hash(data:bytes) == digests[i] else { throw Self.conflict }
                let value = String(decoding:bytes,as:UTF8.self) as NSString
                let cut = min(value.length,at)
                let all = NSRange(location:0,length:value.length)
                let before = NSRange(location:0,length:cut), after = NSRange(location:cut,length:value.length-cut)
                let search:NSString.CompareOptions = back ? [.literal,.backwards] : [.literal]
                var m = value.range(of:term, options:search,range:i == start ? (back ? before : after) : all)
                var wrapped = back ? i > start : i < start
                if i == start && m.location == NSNotFound {
                    m = value.range(of:term, options:search,range:all)
                    wrapped = true
                }
                guard m.location != NSNotFound else { return }
                let item = Hit(block:i,offset:m.location,wrapped:wrapped)
                if best == nil || item.precedes(best!,back) { best = item; local = true }
            }
        }
        guard let hit = best else { return nil }
        var result = response
        if local {
            guard let target = try query(["op":"window","block":hit.block],cancel,progress) else { return nil }
            result = target
        }
        var w = try showIndexed(result,cancel)
        guard hit.block == w.index, hit.offset <= w.text.utf16.count-w.focusOffset else { throw Self.conflict }
        let location = w.focusOffset + hit.offset
        let raw = w.text as NSString
        let match = NSRange(location:location,length:term.utf16.count)
        guard NSMaxRange(match) <= raw.length, raw.substring(with:match).utf8.elementsEqual(term.utf8) else {
            throw Self.conflict
        }
        w.match = match
        w.targetLine = w.firstLine + Self.lineBreaks(raw.substring(to:location))
        return w
    }
}

extension PagedFile {
    /// The transaction lives on the file node. Every request before saveCommit
    /// is cancellable. No streaming upload fallback is allowed for a replacement.
    private func merge(_ client:SFTPClient, total:Int64, cancelled:()->Bool,
                       progress:(Int64,Int64)->Void) throws -> SaveReceipt {
        var tx = "", committed = false, sent:Int64 = 0
        var commitStarted = false
        func block(_ reason:KError) -> KError {
            blockedSave = reason
            return reason
        }
        func check() throws {
            if !commitStarted && cancelled() { throw KError("已取消保存，修改仍保留在本机。") }
        }
        func askNode(_ op:String, _ fields:[String:Any] = [:]) throws -> [String:Any] {
            try check()
            var req = fields
            req["op"] = op
            if !tx.isEmpty {req["tx"] = tx}
            let response:[String:Any]?
            do {
                response = try client.indexQuery(req,cancelled:{!commitStarted && cancelled()},progress:progress)
            } catch {
                if commitStarted { throw block(Self.unknownCommit) }
                throw error
            }
            guard let response, let ok = response["ok"] as? Bool else {
                if commitStarted { throw block(Self.unknownCommit) }
                throw KError("节点无法执行增量保存。请检查 SSH 命令权限与 Python 3。未上传整个文件，修改仍保留在本机。")
            }
            guard ok else {
                let code = response["error"] as? String
                if code == "recovery" || code == "uncertain" { throw block(Self.nodeError(code)) }
                if commitStarted && code == nil { throw block(Self.unknownCommit) }
                throw Self.nodeError(code)
            }
            return response
        }
        var begin = baseRequest("saveBegin")
        begin["newSize"] = total
        let started = try askNode("saveBegin",begin)
        guard let token = started["tx"] as? String, !token.isEmpty else {throw KError("无法确认增量保存会话。")}
        tx = token
        defer {
            if !committed && !commitStarted {
                _ = try? client.indexQuery(["op":"saveAbort","tx":tx],cancelled:{false},progress:{_,_ in})
            }
        }
        // A mismatched helper must not copy an entire equal-sized file
        // before we discover at commit time that it lacks in-place support.
        if total == size && started["inplace"] as? Bool != true {
            throw KError("服务器未确认支持原位保存，已停止写入。请重新连接后再试。")
        }
        for i in edits.keys.sorted() {
            try check()
            try autoreleasepool {
                guard let patch = edits[i], let originalPos = originals[i] else {throw Self.conflict}
                let raw = try Self.read(scratch,originalPos,patch.range.count)
                let new = try Self.read(scratch,patch.offset,Int(patch.length))
                guard SHA256.hash(data:raw) == patch.original, SHA256.hash(data:new) == digests[i] else {
                    throw KError("暂存数据发生变化，已停止保存。")
                }
                let sha = patch.original.map {String(format:"%02x",$0)}.joined()
                var list = [[Any]](), budget = 0
                func flush() throws {
                    if list.isEmpty {return}
                    _ = try askNode("savePart",["at":patch.range.lowerBound,"end":patch.range.upperBound,
                                               "sha":sha,"changes":list])
                    list.removeAll(keepingCapacity:true); budget = 0
                }
                for span in ByteDelta.edits(raw,new) {
                    try check()
                    var a = patch.range.lowerBound + Int64(span.source.lowerBound)
                    let b = patch.range.lowerBound + Int64(span.source.upperBound)
                    var pos = span.replacement.lowerBound
                    repeat {
                        let end = min(pos+256*1024,span.replacement.upperBound)
                        let data = new.subdata(in:pos..<end)
                        // Reserve even the worst-case slash escaping in JSON.
                        let cost = 64 + 8*((data.count+2)/3)
                        if list.count>=8000 || budget+cost>980000 {try flush()}
                        list.append([a,b,data.base64EncodedString()])
                        budget += cost; sent += Int64(data.count)
                        a = b; pos = end
                    } while pos < span.replacement.upperBound
                }
                try flush()
            }
        }
        let ready = try askNode("saveReady")
        guard ready["uploaded"] as? Int64 == sent else {throw KError("增量校验失败，已取消保存。")}
        if total != size { progress(total,total) }
        else { progress(sent,sent) }
        try check()
        guard beginCommit?() != false else { throw KError("已取消保存，修改仍保留在本机。") }
        commitStarted = true
        let done = try askNode("saveCommit")
        committed = true
        guard let id = done["id"] as? String, !id.isEmpty,
              done["size"] as? Int64 == total, done["uploaded"] as? Int64 == sent,
              let inplace = done["inplace"] as? Bool, inplace == (total == size),
              let written = done["written"] as? Int64, written >= 0, written <= total,
              let journal = done["journalBytes"] as? Int64, journal >= 0
        else { throw block(Self.unknownCommit) }
        return SaveReceipt(id:id,mode:done["mode"] as? String ?? "missing",
                           uploaded:sent,scanned:done["scanned"] as? Int64 ?? 0,
                           inplace:inplace,written:written,journalBytes:journal)
    }
}
