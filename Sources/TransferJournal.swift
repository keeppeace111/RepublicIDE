import CryptoKit
import Foundation

/// One local, private directory for each site, then a private subdirectory for each unfinished job.
/// A written intent can only be resumed explicitly after reconnect. Never store authentication material.
struct TransferRecord: Codable {
    let id: UUID
    let upload: Bool
    let item: Node
    let dest: String
    let created: Date
    var valid: Bool {
        [item.path, dest].allSatisfy {
            $0.hasPrefix("/") && !$0.contains("\0")
                && !$0.split(separator: "/").contains(where: { $0 == ".." || $0 == "." })
        } && validName(item.name) && leaf(dest) == item.name
    }
}
struct FilePair: Codable {
    let source: String
    let destination: String
    func valid(for task: TransferRecord) -> Bool {
        if !task.item.dir { return source == task.item.path && destination == task.dest }
        guard source.hasPrefix(task.item.path + "/") else { return false }
        let suffix = String(source.dropFirst(task.item.path.count + 1))
        return !suffix.isEmpty && !suffix.contains("\0")
            && suffix.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { validName(String($0)) }
            && destination == mergePath(task.dest, suffix)
    }
}
private func digest(_ chunks: [String]) -> Data {
    var hash = SHA256()
    for v in chunks {
        hash.update(data: Data(v.utf8))
        hash.update(data: Data([0]))
    }
    return Data(hash.finalize())
}
private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
extension SSHProfile {
    // The session cache and the on-disk transfer journal must agree on the
    // identity of a destination, including the account and the route through the gateway.
    var fileScope: String {
        var scope = [host, user, String(port), identity]
        if !jumpIdentity.isEmpty { scope.append(jumpIdentity) }
        return hex(digest(scope))
    }
}
struct TransferJournal {
    let folder: URL
    init(at root: URL, profile: SSHProfile) {
        folder = root.appendingPathComponent(profile.fileScope, isDirectory: true)
    }
    func url(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString, isDirectory: true) }
    func create(_ record: TransferRecord) throws {
        let d = url(record.id)
        try kdFM.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(record).write(to: d.appendingPathComponent("job.json"), options: .atomic)
    }
    func delete(_ id: UUID) throws {
        let d = url(id)
        if kdFM.fileExists(atPath: d.path) { try kdFM.removeItem(at: d) }
    }
    func restore() throws -> [TransferRecord] {
        guard kdFM.fileExists(atPath: folder.path) else { return [] }
        let dirs = try kdFM.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey])
        var result = [TransferRecord]()
        for dir in dirs {
            guard let id = UUID(uuidString: dir.lastPathComponent),
                (try? dir.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false
            else { continue }
            let file = dir.appendingPathComponent("job.json")
            guard kdFM.fileExists(atPath: file.path) else { continue }
            let r = try JSONDecoder().decode(TransferRecord.self, from: Data(contentsOf: file))
            if r.id == id && r.valid { result.append(r) }
        }
        return result.sorted { $0.created < $1.created }
    }
    // At most one file is in flight at a time. Keep a separate marker per unfinished file
    // so a directory reordered between launches cannot lose a previous partial.
    func marker(_ id: UUID, _ pair: FilePair) -> URL {
        url(id).appendingPathComponent("inflight-" + hex(digest([pair.source, pair.destination])) + ".json")
    }
    func mark(_ id: UUID, _ pair: FilePair) throws {
        try JSONEncoder().encode(pair).write(to: marker(id, pair), options: .atomic)
    }
    func unmark(_ id: UUID, _ pair: FilePair) {
        try? kdFM.removeItem(at: marker(id, pair))
    }
    func pending(_ task: TransferRecord) throws -> [FilePair] {
        let paths = try kdFM.contentsOfDirectory(at: url(task.id), includingPropertiesForKeys: nil)
        return try paths.filter { $0.lastPathComponent.hasPrefix("inflight-") }.map { path in
            let pair = try JSONDecoder().decode(FilePair.self, from: Data(contentsOf: path))
            guard pair.valid(for: task) else { throw KError("断点路径异常，请核对任务目录") }
            return pair
        }
    }
}

/// Append fixed-width receipts instead of copying the directory manifest after every file.
/// A resumed folder skips a completed child only when both endpoints still match.
final class TransferReceipts {
    private var seen = Set<Data>()
    private var stream: FileHandle?
    init(journal: TransferJournal?, task: TransferRecord) throws {
        guard task.item.dir, let db = journal else { return }
        let file = db.url(task.id).appendingPathComponent("receipts")
        if !kdFM.fileExists(atPath: file.path) { try Data().write(to: file, options: .withoutOverwriting) }
        let raw = try Data(contentsOf: file, options: .mappedIfSafe)
        let end = raw.count - raw.count % 32
        for pos in stride(from: 0, to: end, by: 32) { seen.insert(raw.subdata(in: pos..<(pos + 32))) }
        let writer = try FileHandle(forWritingTo: file)
        if raw.count != end { try writer.truncate(atOffset: UInt64(end)) }
        try writer.seekToEnd()
        stream = writer
    }
    private func receipt(_ src: Node, _ dst: Node) -> Data? {
        guard let from = src.modified, let to = dst.modified, src.size == dst.size else { return nil }
        return digest([
            src.path, dst.path, String(src.size), String(from.timeIntervalSince1970),
            String(to.timeIntervalSince1970),
        ])
    }
    func contains(_ src: Node, _ dst: Node) -> Bool {
        guard let stamp = receipt(src, dst) else { return false }
        return seen.contains(stamp)
    }
    func record(_ src: Node, _ dst: Node) throws {
        if let stamp = receipt(src, dst) { try stream?.write(contentsOf: stamp) }
    }
    deinit { try? stream?.close() }
}
