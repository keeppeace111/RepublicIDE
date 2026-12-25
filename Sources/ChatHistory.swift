import Foundation
import Darwin
import SQLite3
import CryptoKit

// Whitelist persisted fields. Never serialize the transport, tool permissions,
// access tokens, directory snapshots, attachment contents, or WebKit state.
struct ChatState: Codable, Equatable {
    let number: Int
    let config: KitAIConfig
    let topic, draft: String
    let unsent, pending, partial: String?
    let modelID, effort, apiEffort: String?
    let codex, harness, apiIdentity: String?
    let web: Bool
    let link: String?
    let activation, total: Int
    let unread: Bool
}

struct ChatTurn: Codable {
    let exchange: KitAIExchange
    let caption: String
}

enum ChatIdentity {
    static func binding(_ config: KitAIConfig, key: String, previous: String?) throws -> String {
        let salt = previous?.components(separatedBy: ".").first ?? UUID().uuidString
        let fields = [salt, config.vendor.rawValue, try config.endpoint().absoluteString, key]
        let digest = SHA256.hash(data: try JSONEncoder().encode(fields))
        let result = salt + "." + Data(digest).base64EncodedString()
        if let previous, previous != result {
            throw KitAIFailure("此对话的服务地址或 API Key 已更换。请恢复原配置后继续，或新建对话。")
        }
        return result
    }
}

// Single writer per user. One transaction saves the transcript delta and
// its matching UI state. The working set of each open chat stays bounded.
final class ChatHistory {
    struct Entry: Equatable {
        let state: ChatState
        let position: Int
        let selected: Bool
    }
    struct Change {
        let entry: Entry
        let turns: [ChatTurn]
    }
    private var cache = [Int:Entry]()
    private var db: OpaquePointer?
    private var lock: Int32 = -1
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private var error: KitAIFailure {
        KitAIFailure("无法读写本机对话记录（SQLite \(sqlite3_errcode(db))），请检查磁盘和文件权限。")
    }
    static func location() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
            .appendingPathComponent("KiteDesk/ChatHistory", isDirectory: true)
    }
    init(_ directory: URL) throws {
        let fm = FileManager.default
        let attrs: [FileAttributeKey:Any] = [.posixPermissions: 0o700]
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attrs)
        guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw KitAIFailure("对话记录目录不可为符号链接。")
        }
        try fm.setAttributes(attrs, ofItemAtPath: directory.path)
        lock = open(directory.appendingPathComponent(".lock").path, O_RDWR|O_CREAT|O_NOFOLLOW|O_CLOEXEC, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX|LOCK_NB) == 0 else {
            throw KitAIFailure("本机对话记录正由其他窗口使用，或没有写入权限。")
        }
        let file = directory.appendingPathComponent("chats.sqlite3")
        let fd = open(file.path, O_RDWR|O_CREAT|O_NOFOLLOW|O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw KitAIFailure("无法打开本机对话记录。") }
        defer { Darwin.close(fd) }
        guard fchmod(fd, 0o600) == 0, sqlite3_open(file.path, &db) == SQLITE_OK else { throw error }
        try run("PRAGMA foreign_keys=ON; PRAGMA secure_delete=ON; PRAGMA synchronous=FULL;")
        let version = try integer("PRAGMA user_version")
        guard version == 0 || version == 1 else { throw KitAIFailure("请使用较新版本打开本机对话记录。") }
        if version == 0 {
            try run("""
                BEGIN IMMEDIATE;
                CREATE TABLE chats(id INTEGER PRIMARY KEY, pos INTEGER, active INTEGER, title TEXT, body BLOB NOT NULL);
                CREATE TABLE turns(chat INTEGER REFERENCES chats(id) ON DELETE CASCADE, seq INTEGER,
                                    body BLOB NOT NULL, PRIMARY KEY(chat,seq)) WITHOUT ROWID;
                PRAGMA user_version=1;
                COMMIT;
                """)
        }
    }
    deinit { close() }
    func close() {
        if let db { sqlite3_close_v2(db); self.db = nil }
        if lock >= 0 { Darwin.close(lock); lock = -1 }
    }
    private func run(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error }
    }
    private func query<T>(_ sql: String, _ values: [Int] = [], body: (OpaquePointer) throws -> T) throws -> T {
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let handle else { throw error }
        defer { sqlite3_finalize(handle) }
        for (i, v) in values.enumerated() {
            guard sqlite3_bind_int64(handle, Int32(i+1), Int64(v)) == SQLITE_OK else { throw error }
        }
        return try body(handle)
    }
    private func integer(_ sql: String) throws -> Int {
        try query(sql) { s in
            guard sqlite3_step(s) == SQLITE_ROW else { throw error }
            return Int(sqlite3_column_int64(s, 0))
        }
    }
    private func row(_ s: OpaquePointer) throws -> Bool {
        switch sqlite3_step(s) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw error
        }
    }
    private func read<T: Decodable>(_ s: OpaquePointer, _ col: Int32) throws -> T {
        guard let p = sqlite3_column_blob(s, col) else { throw error }
        let data = Data(bytes: p, count: Int(sqlite3_column_bytes(s, col)))
        return try JSONDecoder().decode(T.self, from: data)
    }
    private func write<T: Encodable>(_ s: OpaquePointer, _ col: Int32, _ value: T) throws {
        let data = try JSONEncoder().encode(value)
        let rc = data.withUnsafeBytes { sqlite3_bind_blob(s, col, $0.baseAddress, Int32($0.count), transient) }
        guard rc == SQLITE_OK, sqlite3_step(s) == SQLITE_DONE else { throw error }
    }
    func maxID() throws -> Int { try integer("SELECT coalesce(max(id),0) FROM chats") }
    func load(_ id: Int? = nil) throws -> [Entry] {
        let whereClause = id == nil ? "pos>=0 ORDER BY pos" : "id=?"
        return try query("SELECT id,pos,active,body FROM chats WHERE " + whereClause, id.map {[$0]} ?? []) { s in
            var all = [Entry]()
            while try row(s) {
                let state: ChatState = try read(s, 3)
                guard state.number == sqlite3_column_int64(s, 0), state.total >= 0,
                      state.number > 0, state.number < Int.max, state.activation < Int.max else { throw error }
                let entry = Entry(state: state, position: Int(sqlite3_column_int64(s, 1)),
                                  selected: sqlite3_column_int(s, 2) != 0)
                if entry.position >= 0 { cache[state.number] = entry }
                all.append(entry)
            }
            return all
        }
    }
    func archived() throws -> [(Int,String)] {
        try query("SELECT id,title FROM chats WHERE pos<0 ORDER BY id DESC") { s in
            var result = [(Int,String)]()
            while try row(s) {
                guard let title = sqlite3_column_text(s, 1) else { throw error }
                result.append((Int(sqlite3_column_int64(s, 0)), String(cString: title)))
            }
            return result
        }
    }
    func page(_ id: Int, through last: Int, limit: Int = KitAIProtocol.maxExchanges) throws -> [ChatTurn] {
        try query("SELECT seq,body FROM turns WHERE chat=? AND seq<=? ORDER BY seq DESC LIMIT ?",
                  [id,last,limit]) { s in
            var turns = [ChatTurn]()
            var size = 0
            while try row(s) {
                guard sqlite3_column_int64(s,0) == last - turns.count else { throw error }
                let t: ChatTurn = try read(s,1)
                size += t.exchange.byteCount
                if size > KitAIProtocol.historyBudget && !turns.isEmpty { break }
                turns.append(t)
            }
            if turns.count < min(limit,last) && size <= KitAIProtocol.historyBudget { throw error }
            return turns.reversed()
        }
    }
    func save(_ changes: [Change]) throws {
        let updates = changes.filter { !$0.turns.isEmpty || cache[$0.entry.state.number] != $0.entry }
        guard !updates.isEmpty else { return }
        try run("BEGIN IMMEDIATE")
        do {
            for change in updates {
                let entry = change.entry, state = entry.state
                try query("""
                    INSERT INTO chats(id,pos,active,title,body) VALUES(?,?,?,?,?)
                    ON CONFLICT(id) DO UPDATE SET pos=excluded.pos,active=excluded.active,title=excluded.title,body=excluded.body
                    """, [state.number,entry.position,entry.selected ? 1 : 0]) { s in
                    let title = (state.web ? "ChatGPT" : state.config.vendor.rawValue) + " · " +
                        (state.topic.isEmpty ? "对话 \(state.number)" : state.topic)
                    guard sqlite3_bind_text(s,4,title,-1,transient) == SQLITE_OK else { throw error }
                    try write(s,5,state)
                }
                for (i,t) in change.turns.enumerated() {
                    let seq = state.total - change.turns.count + i + 1
                    try query("INSERT INTO turns(chat,seq,body) VALUES(?,?,?)", [state.number,seq]) { s in
                        try write(s,3,t)
                    }
                }
            }
            try run("COMMIT")
            for change in updates { cache[change.entry.state.number] = change.entry }
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }
    func remove(_ id: Int, permanently: Bool) throws {
        let sql = permanently ? "DELETE FROM chats WHERE id=?" : "UPDATE chats SET pos=-1,active=0 WHERE id=?"
        try query(sql,[id]) { s in
            guard sqlite3_step(s) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw error }
        }
        cache.removeValue(forKey: id)
    }
}
