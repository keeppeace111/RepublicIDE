import AppKit

// Route larger documents to PagedFile. Never used as a save limit.
let inlineEditThreshold = 2 * 1024 * 1024
struct Node: Codable {
    let path: String
    let dir: Bool
    var link: Bool = false
    var size: Int64 = 0
    var modified: Date? = nil
    var name: String { path == "/" ? "/" : leaf(path) }
    var ext: String { (name as NSString).pathExtension.lowercased() }
    var kind: (String, C) {
        if link { return ("link", Ink.violet) }
        if dir { return ("folder.fill", Ink.folder) }
        switch ext {
        case "py", "pyw": return ("chevron.left.forwardslash.chevron.right", Ink.gold)
        case "r", "rmd", "ipynb": return ("chart.bar.fill", Ink.sky)
        case "sh", "zsh", "slurm", "sbatch": return ("terminal", Ink.green)
        case "csv", "tsv", "xlsx", "bed": return ("tablecells", Ink.green)
        case "txt", "log", "md", "rst": return ("doc.text", Ink.sky)
        case "gz", "zip", "tar", "bz2", "xz": return ("archivebox", Ink.gold)
        case "yaml", "yml", "toml", "ini", "json", "xml": return ("curlybraces", Ink.violet)
        case "png", "jpg", "jpeg", "webp", "svg", "pdf": return ("photo", Ink.violet)
        case "swift", "rs", "java", "js", "ts", "c", "cpp", "go", "html", "css", "h":
            return ("chevron.left.forwardslash.chevron.right", Ink.source)
        default: return ("doc", Ink.dim)
        }
    }
    init(_ p: String, _ dir: Bool = false, link: Bool = false, size: Int64 = 0, date: Date? = nil) {
        path = p
        self.dir = dir
        self.link = link
        self.size = size
        modified = date
    }
    init(_ p: String, entry: RemoteEntry) {
        self.init(p, entry.isDirectory, link: entry.isLink, size: entry.size, date: entry.modified)
    }
}
final class Store {
    let client: SFTPClient?
    let queue: DispatchQueue
    let title: String
    var remote: Bool { client != nil }
    init(_ c: SFTPClient? = nil, title: String = "本地") {
        client = c
        self.title = title
        queue = DispatchQueue(label: "io.kitedesk.files." + UUID().uuidString, qos: .userInitiated)
    }
    func load<T>(_ operation: @escaping (Store) throws -> T, completion: @escaping (Result<T, Error>) -> Void) {
        queue.async {
            let result = Result { try operation(self) }
            kdAsync { completion(result) }
        }
    }
    func stat(_ p: String) throws -> Node? {
        if let c = client { return try c.stat(p).map { Node(p, entry: $0) } }
        let a: [FileAttributeKey: Any]
        do { a = try kdFM.attributesOfItem(atPath: p) } catch let e as NSError
            where e.domain == NSCocoaErrorDomain
            && (e.code == NSFileReadNoSuchFileError || e.code == NSFileNoSuchFileError)
        { return nil }
        let t = a[.type] as? FileAttributeType
        return Node(
            p, t == .typeDirectory, link: t == .typeSymbolicLink, size: (a[.size] as? NSNumber)?.int64Value ?? 0,
            date: a[.modificationDate] as? Date)
    }
    func listing(_ p: String) throws -> [Node] {
        let list: [Node]
        if let c = client {
            list = try c.list(p).filter { validName($0.name) }.map { Node(mergePath(p, $0.name), entry: $0) }
        } else {
            let keys: Set<URLResourceKey> = [
                .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
            ]
            let files = try kdFM.contentsOfDirectory(
                at: URL(fileURLWithPath: p, isDirectory: true), includingPropertiesForKeys: Array(keys))
            list = files.map { u in
                let v = try? u.resourceValues(forKeys: keys)
                return Node(
                    mergePath(p, u.lastPathComponent), v?.isDirectory == true, link: v?.isSymbolicLink == true,
                    size: Int64(v?.fileSize ?? 0), date: v?.contentModificationDate)
            }
        }
        return list.sorted {
            $0.dir == $1.dir ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.dir
        }
    }
    func resolve(_ p: String) throws -> String {
        if let c = client { return try c.realpath(p) }
        return URL(fileURLWithPath: (p as NSString).expandingTildeInPath).standardizedFileURL
            .resolvingSymlinksInPath().path
    }
    func read(_ p: String, limit: Int = inlineEditThreshold) throws -> Data {
        if let c = client { return try c.read(p, limit: limit) }
        let a = try kdFM.attributesOfItem(atPath: p)
        guard (a[.type] as? FileAttributeType) == .typeRegular else { throw KError("请选择普通文件") }
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: p))
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        if data.count > limit { throw KError("读取时文件变大了，请重新打开。") }
        return data
    }
    func write(_ data: Data, _ path: String, overwrite: Bool) throws {
        if let c = client {
            try c.write(data, to: path, overwrite: overwrite)
        } else {
            try data.write(to: URL(fileURLWithPath: path), options: overwrite ? .atomic : .withoutOverwriting)
        }
    }
    func mkdir(_ p: String) throws {
        if let c = client {
            try c.mkdir(p)
        } else {
            try kdFM.createDirectory(atPath: p, withIntermediateDirectories: false)
        }
    }
}
