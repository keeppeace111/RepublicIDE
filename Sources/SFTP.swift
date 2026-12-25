import CryptoKit
import Darwin
import Foundation
import Security

struct SSHNode: Codable, Equatable, Identifiable {
    var name: String
    var host: String
    var user: String = ""
    var port: Int = 0
    var identity: String = ""
    var folder: String = ""
    var viaHost: Bool = true
    var sharePassword: Bool = false
    var id: String = UUID().uuidString
    // Absent in pre-0.6 profiles. Keep their direct / stdio-forwarding route.
    var nestedSSH: Bool? = nil
    var viaGateway: Bool { nestedSSH == true }
}

private func sshDigest(_ strings: [String]) -> String {
    var hash = SHA256()
    for value in strings {
        hash.update(data: Data(value.utf8))
        hash.update(data: Data([0]))
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}

private struct SSHAddress: Equatable {
    var host: String
    var user: String
    var port: Int
    var identity: String
    init(_ p: SSHProfile) {
        host = p.host.trimmingCharacters(in: .whitespacesAndNewlines)
        user = p.user.trimmingCharacters(in: .whitespacesAndNewlines)
        port = p.port
        identity = p.identity
        if user.isEmpty, let mark = host.firstIndex(of: "@") {
            user = String(host[..<mark])
            host = String(host[host.index(after: mark)...])
        }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
    }
    func validate() throws {
        let hostChars = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._:%")
        let userChars = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._@+")
        guard !host.isEmpty, !host.hasPrefix("-"), host.unicodeScalars.allSatisfy(hostChars.contains),
            !user.hasPrefix("-"), user.unicodeScalars.allSatisfy(userChars.contains), (0...65535).contains(port),
            !identity.utf8.contains(0), !identity.contains("\n"), !identity.contains("\r")
        else {
            throw SFTPError("请检查 SSH 主机、用户名、端口和私钥路径")
        }
    }
    func keyPath() throws -> String? {
        if identity.isEmpty { return nil }
        let path = (identity as NSString).expandingTildeInPath
        guard path.hasPrefix("/"), FileManager.default.isReadableFile(atPath: path) else {
            throw SFTPError("找不到可读的 SSH 私钥文件")
        }
        return path
    }
    var endpoint: String { sshDigest([host.lowercased(), String(port), user]) }
    func credentialKey(route: String) -> String {
        guard !user.isEmpty, (try? validate()) != nil else { return "" }
        return sshDigest(["ssh-v1", route, endpoint])
    }
}

struct SSHProfile: Codable, Equatable {
    var name: String
    var host: String
    var user: String
    var port: Int
    var identity: String
    var folder: String
    var nodes: [SSHNode] = []
    var loginOnly: Bool?

    // A resolved node lives only for the lifetime of its connection. Sites
    // persist the original node list and never carry a password or lookup key.
    // The local SSH client handles proxy forwarding. Nested SSH runs on the gateway.
    fileprivate var proxyJump: SSHAddress?
    fileprivate var sharedOwner: SSHAddress?
    fileprivate var gateway: SSHAddress?
    var viaGateway: Bool { gateway != nil }
    var isLoginOnly: Bool {
        // Explicit settings take precedence. Older profiles infer the role from the route.
        loginOnly ?? nodes.contains { $0.viaGateway }
    }
    var sftpNodes: [SSHNode] {
        guard isLoginOnly else { return nodes }
        let login = SSHAddress(self)
        return nodes.filter {
            let address = SSHAddress(forNode($0))
            return address.host.lowercased() != login.host.lowercased()
        }
    }
    var terminalLabel: String {
        let target = SSHAddress(self)
        let label = target.user.isEmpty ? target.host : target.user + "@" + target.host
        return viaGateway ? "网关 → " + label : label
    }
    private enum CodingKeys: String, CodingKey { case name, host, user, port, identity, folder, nodes, loginOnly }
    init(
        name: String, host: String, user: String, port: Int, identity: String, folder: String,
        nodes: [SSHNode] = [],
        loginOnly: Bool? = nil
    ) {
        self.name = name
        self.host = host
        self.user = user
        self.port = port
        self.identity = identity
        self.folder = folder
        self.nodes = nodes
        self.loginOnly = loginOnly
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        host = try values.decode(String.self, forKey: .host)
        user = try values.decodeIfPresent(String.self, forKey: .user) ?? ""
        port = try values.decodeIfPresent(Int.self, forKey: .port) ?? 0
        identity = try values.decodeIfPresent(String.self, forKey: .identity) ?? ""
        folder = try values.decodeIfPresent(String.self, forKey: .folder) ?? "~"
        nodes = try values.decodeIfPresent([SSHNode].self, forKey: .nodes) ?? []
        loginOnly = try values.decodeIfPresent(Bool.self, forKey: .loginOnly)
    }
    func forNode(_ node: SSHNode) -> SSHProfile {
        let parent = SSHAddress(self)
        if node.viaGateway {
            // Resolve the second hop on the login host, including its default
            // user, port, home and ssh_config. No Mac identity is sent to it.
            var p = SSHProfile(
                name: node.name, host: node.host, user: node.user, port: node.port,
                identity: "", folder: node.folder, loginOnly: false)
            p.gateway = parent
            p.sharedOwner = node.sharePassword ? parent : nil
            return p
        }
        let implicit = node.user.isEmpty && !node.host.contains("@")
        var p = SSHProfile(
            name: node.name, host: node.host, user: implicit ? parent.user : node.user, port: node.port,
            identity: node.identity.isEmpty ? identity : node.identity,
            folder: node.folder.isEmpty ? folder : node.folder, loginOnly: false)
        p.proxyJump = node.viaHost ? parent : nil
        p.sharedOwner = node.sharePassword ? parent : nil
        return p
    }
    var jumpIdentity: String {
        // Never fall back to credentials or partial transfers from a different route.
        if let gateway { return sshDigest(["gateway-ssh-v1", gateway.endpoint, gateway.identity]) }
        return proxyJump?.endpoint ?? ""
    }
    fileprivate var loginAddress: SSHAddress {
        var address = SSHAddress(self)
        if address.user.isEmpty, let gateway { address.user = gateway.user }
        return address
    }
    func validateSSH() throws {
        let target = SSHAddress(self)
        try target.validate()
        try proxyJump?.validate()
        try gateway?.validate()
        try sharedOwner?.validate()
        if let gateway, gateway.host.lowercased() == target.host.lowercased(),
            (gateway.port == 0 ? 22 : gateway.port) == (target.port == 0 ? 22 : target.port)
        {
            throw SFTPError("计算节点应填写网关可访问的节点名或内网地址，例如 node01")
        }
        if let gate = proxyJump, gate.host.lowercased() == target.host.lowercased(), gate.port == target.port {
            throw SFTPError("节点地址与跳板机相同，请改为直连或修改节点地址")
        }
    }
}

enum SSHPasswords {
    static func account(for profile: SSHProfile) -> String {
        if let owner = profile.sharedOwner { return owner.credentialKey(route: "") }
        return profile.loginAddress.credentialKey(route: profile.jumpIdentity)
    }
    #if SFTP_TEST
        // Integration tests must never touch the real login keychain.
        private static let lock = NSLock()
        private static var fixtures = [String: Data]()
    #else
        private static func query(_ account: String) -> [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "app.kitedesk.ssh.password.v1",
                kSecAttrAccount as String: account,
            ]
        }
        private static func check(_ status: OSStatus) throws {
            guard status == errSecSuccess else { throw SFTPError("钥匙串操作失败（\(status)），请检查访问权限") }
        }
    #endif
    static func has(_ profile: SSHProfile) -> Bool {
        let key = account(for: profile)
        guard !key.isEmpty else { return false }
        #if SFTP_TEST
            lock.lock()
            defer { lock.unlock() }
            return fixtures[key] != nil
        #else
            var item = query(key)
            item[kSecReturnAttributes as String] = true
            item[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            return SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess
        #endif
    }
    static func save(_ password: String, for profile: SSHProfile) throws {
        try profile.validateSSH()
        guard profile.sharedOwner == nil else { throw SFTPError("共用密码请在登录服务器设置中修改") }
        let key = account(for: profile)
        guard !key.isEmpty else { throw SFTPError("保存密码需要明确填写用户名") }
        guard !password.isEmpty, password.utf8.count <= 1022,
            !password.utf8.contains(0), !password.utf8.contains(10), !password.utf8.contains(13)
        else { throw SFTPError("SSH 密码为空、过长或包含换行符") }
        var bytes = Data(password.utf8)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        #if SFTP_TEST
            lock.lock()
            defer { lock.unlock() }
            fixtures[key] = bytes
        #else
            let item = query(key)
            var newItem = item
            newItem[kSecValueData as String] = bytes
            newItem[kSecAttrLabel as String] = "RepublicIDE SSH · " + SSHAddress(profile).host
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let status = SecItemAdd(newItem as CFDictionary, nil)
            if status == errSecDuplicateItem {
                let patch = [kSecValueData as String: bytes]
                try check(SecItemUpdate(item as CFDictionary, patch as CFDictionary))
            } else {
                try check(status)
            }
        #endif
    }
    static func delete(for profile: SSHProfile) throws {
        guard profile.sharedOwner == nil else { throw SFTPError("请在登录服务器设置中删除共用密码") }
        let key = account(for: profile)
        guard !key.isEmpty else { return }
        #if SFTP_TEST
            lock.lock()
            defer { lock.unlock() }
            fixtures.removeValue(forKey: key)
        #else
            let status = SecItemDelete(query(key) as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
        #endif
    }
    static func fetch(_ key: String) -> Data? {
        guard !key.isEmpty else { return nil }
        #if SFTP_TEST
            lock.lock()
            defer { lock.unlock() }
            return fixtures[key]
        #else
            var item = query(key)
            item[kSecReturnData as String] = true
            item[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess else { return nil }
            return result as? Data
        #endif
    }
}

struct RemoteEntry {
    let name: String
    let isDirectory: Bool
    let isLink: Bool
    let size: Int64
    let modified: Date?
}

private struct SFTPError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private func systemError(_ action: String, _ number: Int32 = errno) -> SFTPError {
    SFTPError("\(action) · \(String(cString: strerror(number)))")
}

// SFTP v3 uses length-prefixed binary fields, even for filenames and opaque handles.
private struct Wire {
    var bytes = Data()
    var cursor = 0
    var remaining: Int { bytes.count - cursor }
    mutating func put(_ x: UInt32) {
        withUnsafeBytes(of: x.bigEndian) { bytes.append(contentsOf: $0) }
    }
    mutating func put64(_ x: UInt64) {
        withUnsafeBytes(of: x.bigEndian) { bytes.append(contentsOf: $0) }
    }
    mutating func blob(_ data: Data) {
        put(UInt32(data.count))
        bytes.append(data)
    }
    mutating func text(_ value: String) { blob(Data(value.utf8)) }
    mutating func path(_ value: String) throws {
        guard !value.isEmpty, !value.utf8.contains(0), value.utf8.count <= 65536 else {
            throw SFTPError("远程路径为空、过长或含有无效字符")
        }
        text(value)
    }
    mutating func number<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let length = MemoryLayout<T>.size
        guard remaining >= length else { throw SFTPError("SFTP 返回的字段不完整") }
        let value = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: T.self) }
        cursor += length
        return T(bigEndian: value)
    }
    mutating func int() throws -> UInt32 { try number(UInt32.self) }
    mutating func blob() throws -> Data {
        let length = Int(try int())
        guard remaining >= length else { throw SFTPError("SFTP 返回的字段长度错误") }
        let start = cursor
        cursor += length
        return bytes.subdata(in: start..<cursor)
    }
    mutating func text() throws -> String {
        guard let s = String(data: try blob(), encoding: .utf8), !s.utf8.contains(0) else {
            throw SFTPError("服务器返回了非 UTF-8 文件名")
        }
        return s
    }
    mutating func attrs() throws -> Attributes {
        let flags = try int()
        var a = Attributes()
        if flags & 1 != 0 {
            let raw = try number(UInt64.self)
            guard raw <= UInt64(Int64.max) else { throw SFTPError("文件过大") }
            a.size = Int64(raw)
        }
        if flags & 2 != 0 { _ = try number(UInt64.self) }
        if flags & 4 != 0 { a.mode = try int() }
        if flags & 8 != 0 {
            _ = try int()
            a.modified = Date(timeIntervalSince1970: TimeInterval(try int()))
        }
        if flags & 0x8000_0000 != 0 {
            let n = try int()
            guard n <= 4096 else { throw SFTPError("SFTP 扩展属性过多") }
            for _ in 0..<n {
                _ = try blob()
                _ = try blob()
            }
        }
        return a
    }
}

private struct Attributes {
    var size: Int64?
    var mode: UInt32?
    var modified: Date?
    var kind: UInt32 { (mode ?? 0) & 0o170000 }
    var isRegular: Bool { kind == 0 || kind == 0o100000 }
    func entry(_ name: String) -> RemoteEntry {
        RemoteEntry(
            name: name, isDirectory: kind == 0o040000, isLink: kind == 0o120000,
            size: size ?? 0, modified: modified)
    }
}

private enum FX: UInt8 {
    case initRequest = 1
    case version, open, close, read, write, lstat, fstat, setstat, fsetstat
    case opendir, readdir, remove, mkdir, rmdir, realpath, stat, rename
    case status = 101
    case handle, data, name, attrs
    case extended = 200
}

private struct Response {
    let id: UInt32
    let type: FX
    var payload: Wire
    var status: UInt32?
    func expect(_ kind: FX) throws {
        if type == .status, let status = status, status != 0 {
            let reasons: [UInt32: String] = [
                1: "文件已到末尾", 2: "远程路径不存在", 3: "远程权限不足",
                4: "远程操作失败，请检查同名文件、磁盘空间和权限", 5: "SFTP 数据包无效",
                6: "未连接到服务器", 7: "连接已中断", 8: "服务器不支持此操作",
            ]
            throw SFTPError(reasons[status] ?? "SFTP 错误 \(status)")
        }
        guard type == kind else { throw SFTPError("SFTP 返回了非预期的响应") }
    }
}

// One request pipe per connection. Each helper generates its own ephemeral
// key and reply FIFO, both bound to a particular OpenSSH prompt. Credentials
// only travel as authenticated ciphertext. No password is placed in argv,
// the environment, preferences, the filesystem or an SSH configuration file.
private func sshPromptID(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

struct SSHPasswordRoute {
    private let profile: SSHProfile
    private var used = Set<Bool>()
    init(_ profile: SSHProfile) { self.profile = profile }
    mutating func claim(prompt: String, jump: Bool) -> String? {
        claim(promptID: sshPromptID(prompt), jump: jump)
    }
    fileprivate mutating func claim(promptID: String, jump: Bool) -> String? {
        guard !used.contains(jump) else { return nil }
        let endpoint: SSHAddress
        let key: String
        if jump {
            guard let gate = profile.proxyJump else { return nil }
            endpoint = gate
            key = gate.credentialKey(route: "")
        } else {
            endpoint = profile.loginAddress
            key = SSHPasswords.account(for: profile)
        }
        guard !key.isEmpty, !endpoint.user.isEmpty else { return nil }
        let expected = endpoint.user + "@" + endpoint.host + "'s password:"
        let lowerHost = endpoint.user + "@" + endpoint.host.lowercased() + "'s password:"
        guard
            [expected, expected + " ", lowerHost, lowerHost + " "].contains(where: { sshPromptID($0) == promptID })
        else { return nil }
        used.insert(jump)
        return key
    }
}

final class SSHPasswordBroker {
    private let fd: Int32
    private let dir: String
    let path: String
    private let helper: String
    private var route: SSHPasswordRoute
    private var source: DispatchSourceRead?
    private var primary: pid_t = -1
    private var pending = Data()
    #if SFTP_TEST
        var testSSH: String = "/usr/bin/ssh"
    #else
        private let testSSH: String = "/usr/bin/ssh"
    #endif

    init?(_ profile: SSHProfile, helper: String) {
        let directory = "/tmp/kd-ssh-" + UUID().uuidString
        let file = directory + "/requests"
        guard mkdir(directory, 0o700) == 0 else { return nil }
        guard mkfifo(file, 0o600) == 0 else {
            _ = rmdir(directory)
            return nil
        }
        let pipe = Darwin.open(file, O_RDWR | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard pipe >= 0 else {
            _ = unlink(file)
            _ = rmdir(directory)
            return nil
        }
        dir = directory
        path = file
        fd = pipe
        self.helper = URL(fileURLWithPath: helper).resolvingSymlinksInPath().path
        route = SSHPasswordRoute(profile)
    }
    func activate(pid: pid_t) {
        guard pid > 1, source == nil else { return }
        primary = pid
        let s = DispatchSource.makeReadSource(
            fileDescriptor: fd, queue: DispatchQueue(label: "app.kitedesk.ssh.askpass", qos: .userInitiated))
        source = s
        s.setEventHandler { [weak self] in self?.readRequests() }
        s.setCancelHandler { [fd, path, dir] in
            Darwin.close(fd)
            _ = unlink(path)
            _ = rmdir(dir)
        }
        s.resume()
    }
    deinit {
        if let source = source {
            source.cancel()
        } else {
            Darwin.close(fd)
            _ = unlink(path)
            _ = rmdir(dir)
        }
    }

    private func parent(_ id: pid_t, executable: String) -> pid_t? {
        guard id > 1 else { return nil }
        var path = [CChar](repeating: 0, count: 4096)
        var info = proc_bsdinfo()
        let length = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidpath(id, &path, UInt32(path.count)) > 0,
            URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath().path == executable,
            proc_pidinfo(id, PROC_PIDTBSDINFO, 0, &info, length) == length, info.pbi_uid == getuid()
        else { return nil }
        return pid_t(info.pbi_ppid)
    }

    private func readRequests() {
        var buf = [UInt8](repeating: 0, count: 2048)
        let n = Darwin.read(fd, &buf, buf.count)
        guard n > 0 else { return }
        pending.append(contentsOf: buf.prefix(n))
        while let end = pending.firstIndex(of: 10) {
            let message = String(decoding: pending[..<end], as: UTF8.self)
            pending.removeSubrange(...end)
            reply(message)
        }
        if pending.count > 512 { pending.removeAll() }
    }

    private func reply(_ message: String) {
        let fields = message.split(separator: " ")
        guard fields.count == 4, let pid = pid_t(fields[0]), pid > 1, let helperFD = Int32(fields[1]),
            helperFD >= 0,
            fields[2].count == 64, fields[2].allSatisfy({ $0.isHexDigit }),
            fields[3].count == 64, fields[3].allSatisfy({ $0.isHexDigit })
        else { return }
        let promptID = String(fields[2])
        let filename = dir + "/" + String(pid) + "-" + promptID + "-" + fields[3]
        let out = Darwin.open(filename, O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard out >= 0 else { return }
        defer { Darwin.close(out) }
        var info = Darwin.stat()
        guard fstat(out, &info) == 0, info.st_mode & S_IFMT == S_IFIFO, info.st_uid == getuid(), info.st_nlink == 1,
            fcntl(out, F_SETNOSIGPIPE, 1) == 0
        else { return }
        var response = Data([0, 0])
        defer { _ = response.withUnsafeBytes { Darwin.write(out, $0.baseAddress, $0.count) } }
        // The named pipe must actually be open inside the bundled helper.
        // The process must be a child of this connection or its configured hop.
        var opened = vnode_fdinfowithpath()
        let length = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        guard let owner = parent(pid, executable: helper), let issuer = parent(owner, executable: testSSH),
            (owner == primary && issuer == getpid())
                || (owner != primary && issuer == primary && parent(primary, executable: testSSH) == getpid()),
            proc_pidfdinfo(pid, helperFD, PROC_PIDFDVNODEPATHINFO, &opened, length) == length,
            opened.pvip.vip_vi.vi_stat.vst_ino == info.st_ino, opened.pvip.vip_vi.vi_stat.vst_dev == info.st_dev
        else { return }
        let actual = withUnsafeBytes(of: &opened.pvip.vip_path) {
            String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
        }
        guard actual == "/private" + filename || actual == filename, unlink(filename) == 0,
            let key = route.claim(promptID: promptID, jump: owner != primary),
            var answer = SSHPasswords.fetch(key)
        else { return }
        defer { answer.resetBytes(in: 0..<answer.count) }
        guard !answer.isEmpty, answer.count <= 1022, !answer.contains(0), !answer.contains(10), !answer.contains(13)
        else { return }
        do {
            let raw = Array(fields[3].utf8)
            let bytes = stride(from: 0, to: raw.count, by: 2).compactMap {
                UInt8(String(decoding: raw[$0...($0 + 1)], as: UTF8.self), radix: 16)
            }
            let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: Data(bytes))
            let sender = Curve25519.KeyAgreement.PrivateKey()
            let shared = try sender.sharedSecretFromKeyAgreement(with: peer)
            let k = shared.hkdfDerivedSymmetricKey(
                using: SHA256.self, salt: Data(promptID.utf8),
                sharedInfo: Data("KiteDesk SSH v1".utf8), outputByteCount: 32)
            let box = try ChaChaPoly.seal(answer, using: k)
            let packet = sender.publicKey.rawRepresentation + box.combined
            response = Data([UInt8(packet.count >> 8), UInt8(packet.count & 255)]) + packet
        } catch { return }
    }
}

struct SSHLaunch {
    var options: [String]
    var environment: [String: String]
    var broker: SSHPasswordBroker?
    var nodeLogin: GatewayAuthentication?

    // sshd parses its command using the account shell. The node command needs
    // one more layer of quoting when passed through the shell on the gateway.
    static func shellWord(_ text: String) -> String {
        var quoted = "'"
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 39: quoted += "'\"'\"'"
            case 92: quoted += "'\"\\\\\"'"
            default: quoted.unicodeScalars.append(scalar)
            }
        }
        return quoted + "'"
    }

    private static func nodeCommand(_ target: SSHAddress, command: String?) -> String {
        // Replace the gateway shell. A failed or ended node session must never
        // leave an interactive login-host shell under the node's tab.
        var words = [
            "exec", "ssh", "-tt", "-e", "none", "-oBatchMode=no", "-oStrictHostKeyChecking=ask",
            "-oForwardAgent=no", "-oForwardX11=no", "-oClearAllForwardings=yes", "-oControlPath=none",
            "-oPermitLocalCommand=no", "-oConnectTimeout=12", "-oConnectionAttempts=1",
        ]
        if !target.user.isEmpty { words += ["-l", shellWord(target.user)] }
        if target.port != 0 { words += ["-p", String(target.port)] }
        words += ["--", shellWord(target.host)]
        if let command { words.append(shellWord(command)) }
        return words.joined(separator: " ")
    }

    // The only extra remote command is this fixed bootstrap. Neither the
    // source of the helper nor paths or searches appear on command lines.
    // The helper uses os.read(). A one-byte buffer prevents the bootstrap
    // from swallowing any part of the first request during its final read.
    static let indexLoader = """
        import sys,io; i=io.BufferedReader(io.FileIO(0,"rb",closefd=False),1); \
        i.read(4)==b"KDI1" or sys.exit(1); \
        sys.stdout.buffer.write(b"KI01"); n=int.from_bytes(i.read(4),"big"); \
        exec(compile(i.read(n),"kite_index.py","exec"))
        """
    init(profile requested: SSHProfile, terminal: Bool, terminalCommand: String? = nil, manualNode: Bool = false,
         indexing: Bool = false)
        throws
    {
        try requested.validateSSH()
        guard !indexing || !terminal else { throw SFTPError("文件索引不能使用交互式终端") }
        let indexCommand = indexing ? "exec python3 -I -u -c " + Self.shellWord(Self.indexLoader) : nil
        guard terminal || !requested.isLoginOnly else { throw SFTPError("该服务器仅用于登录，请选择文件所在的计算节点") }
        let profile: SSHProfile
        if let gateway = requested.gateway {
            // The local ssh process and its broker authenticate only the gateway.
            profile = SSHProfile(
                name: "", host: gateway.host, user: gateway.user, port: gateway.port, identity: gateway.identity, folder: "")
        } else {
            profile = requested
        }
        let endpoint = SSHAddress(profile)
        var env = ProcessInfo.processInfo.environment
        for key in [
            "SSH_ASKPASS_PROMPT", "SSH_ASKPASS", "SSH_ASKPASS_REQUIRE", "KITEDESK_AUTH_PIPE",
            "KITEDESK_JUMP_IDENTITY",
        ] {
            env.removeValue(forKey: key)
        }
        var hasHelper = false
        if let helper = getenv("KITEDESK_ASKPASS").map({ String(cString: $0) }), helper.hasPrefix("/"),
            FileManager.default.isExecutableFile(atPath: helper)
        {
            env["SSH_ASKPASS"] = helper
            env["SSH_ASKPASS_REQUIRE"] = "force"
            hasHelper = true
            let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/AskPass")
            if URL(fileURLWithPath: helper).resolvingSymlinksInPath() == bundled.resolvingSymlinksInPath(),
                !endpoint.user.isEmpty || profile.proxyJump?.user.isEmpty == false,
                let channel = SSHPasswordBroker(profile, helper: helper)
            {
                broker = channel
                env["KITEDESK_AUTH_PIPE"] = channel.path
            }
        } else {
            env["SSH_ASKPASS_REQUIRE"] = "never"
        }
        var common = [
            "-oConnectTimeout=12", "-oConnectionAttempts=1", "-oServerAliveInterval=15", "-oServerAliveCountMax=3",
            "-oForwardAgent=no", "-oForwardX11=no", "-oClearAllForwardings=yes", "-oControlPath=none",
            "-oNumberOfPasswordPrompts=2", "-oPermitLocalCommand=no", "-oForkAfterAuthentication=no",
        ]
        common +=
            terminal || hasHelper
            ? ["-oStrictHostKeyChecking=ask", "-oBatchMode=no"]
            : ["-oStrictHostKeyChecking=yes", "-oBatchMode=yes"]
        // A nested file connection requests the subsystem on the node only.
        var args = (terminal ? ["-tt"] : (requested.viaGateway || indexing ? ["-T"] : ["-T", "-s"])) + common
        if requested.viaGateway { args += ["-e", "none"] }
        // Prefer the unambiguous OpenSSH password prompt over generic PAM
        // questions only when this endpoint has an explicitly saved password.
        let passwordOrder = "-oPreferredAuthentications=publickey,password,keyboard-interactive"
        if broker != nil && SSHPasswords.has(profile) { args.append(passwordOrder) }
        if let jump = profile.proxyJump {
            // OpenSSH -W is a stdio tunnel, like ProxyJump, but lets the login
            // host have its own selected key and the same host verification as
            // the outer session. Shell tokens are constants, validated names,
            // decimal ports or an explicitly quoted identity-path variable.
            var proxy = ["/usr/bin/ssh", "-T"] + common
            let login = SSHProfile(
                name: "", host: jump.host, user: jump.user, port: jump.port,
                identity: jump.identity, folder: "")
            if broker != nil && SSHPasswords.has(login) { proxy.append(passwordOrder) }
            if !jump.user.isEmpty { proxy += ["-l", jump.user] }
            if jump.port > 0 { proxy += ["-p", String(jump.port)] }
            if let identity = try jump.keyPath() {
                env["KITEDESK_JUMP_IDENTITY"] = identity
                proxy += ["-i", "\"$KITEDESK_JUMP_IDENTITY\"", "-oIdentitiesOnly=yes"]
            }
            proxy += ["-W", "'[%h]:%p'", "--", jump.host.replacingOccurrences(of: "%", with: "%%")]
            args.append("-oProxyCommand=" + proxy.joined(separator: " "))
        }
        if !endpoint.user.isEmpty { args += ["-l", endpoint.user] }
        if endpoint.port > 0 { args += ["-p", String(endpoint.port)] }
        if let path = try endpoint.keyPath() { args += ["-i", path, "-oIdentitiesOnly=yes"] }
        args += ["--", endpoint.host]
        if requested.viaGateway && (!terminal || (!manualNode && SSHPasswords.has(requested))) {
            let auth = GatewayAuthentication(requested)
            let node = SSHAddress(requested)
            nodeLogin = auth
            args.append(
                GatewayBridge.command(
                    token: auth.token, terminal: terminal, host: node.host,
                    user: node.user, port: node.port, directoryCommand: terminalCommand, indexCommand: indexCommand))
        } else if let indexCommand {
            args.append(indexCommand)
        } else if !terminal {
            args.append("sftp")
        } else if requested.viaGateway {
            args.append(Self.nodeCommand(SSHAddress(requested), command: terminalCommand))
        } else if let terminalCommand {
            args.append(terminalCommand)
        }
        options = args
        environment = env
    }
}

// All requests are issued serially by the caller. Only close() can run concurrently.
// Keep stderr separate from the binary protocol, and retain only a bounded diagnostic tail.
private final class SSHTransport {
    private let child = Process()
    private var broker: SSHPasswordBroker?
    private var nodeLogin: GatewayAuthentication?
    #if SFTP_TEST
        var testLogin: (URL, [String], GatewayAuthentication)?
        var indexCache: URL?
    #endif
    private let input = Pipe(), output = Pipe(), diagnostic = Pipe()
    private let lock = NSLock()
    private var stopped = false
    private var log = Data()
    private let logDone = DispatchGroup()

    func launch(profile: SSHProfile, localRoot: URL?, indexScript: Data? = nil,
                cancelled: () -> Bool = { false }) throws {
        var credentials: SSHPasswordBroker?
        var login: GatewayAuthentication?
        if let root = localRoot {
            child.executableURL = URL(fileURLWithPath: "/usr/libexec/sftp-server")
            child.currentDirectoryURL = root
            #if SFTP_TEST
                if indexScript != nil, let indexCache {
                    child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                    child.arguments = ["python3", "-I", "-u", "-c", SSHLaunch.indexLoader]
                    var env = ProcessInfo.processInfo.environment
                    env["KITEDESK_INDEX_CACHE"] = indexCache.path
                    child.environment = env
                }
            #endif
        } else {
            let plan = try SSHLaunch(profile: profile, terminal: false, indexing: indexScript != nil)
            child.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            child.arguments = plan.options
            child.environment = plan.environment
            credentials = plan.broker
            login = plan.nodeLogin
            #if SFTP_TEST
                if let testLogin {
                    child.executableURL = testLogin.0
                    child.arguments = testLogin.1
                    login = testLogin.2
                }
            #endif
        }
        child.standardInput = input
        child.standardOutput = output
        child.standardError = diagnostic
        // Never let a disappearing SSH child deliver SIGPIPE to the UI process.
        let fd = input.fileHandleForWriting.fileDescriptor
        guard fcntl(fd, F_SETNOSIGPIPE, 1) != -1,
            fcntl(fd, F_SETFL, O_NONBLOCK) != -1
        else { throw systemError("无法初始化传输管道") }
        try lock.withLock {
            guard !stopped else { throw SFTPError("连接已取消") }
            try child.run()
            broker = credentials
            broker?.activate(pid: child.processIdentifier)
            nodeLogin = login
        }
        let err = diagnostic.fileHandleForReading
        logDone.enter()
        DispatchQueue.global(qos: .utility).async { [weak self, logDone] in
            defer { logDone.leave() }
            while true {
                let chunk = err.availableData
                if chunk.isEmpty { break }
                guard let self = self else { return }
                self.lock.lock()
                self.log.append(chunk)
                if self.log.count > 8192 { self.log.removeFirst(self.log.count - 8192) }
                self.lock.unlock()
            }
        }
        // Complete all host checks and challenges before sending even the
        // SFTP version packet. The subsystem never sees a password as data.
        if let login {
            let fd = output.fileHandleForReading.fileDescriptor
            while !login.ready {
                try ready(fd, POLLIN, handshake: login, cancelled: cancelled)
                var bytes = [UInt8](repeating: 0, count: 8192)
                let n = Darwin.read(fd, &bytes, bytes.count)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw disconnected() }
                _ = try login.feed(Data(bytes.prefix(n))) { try self.write($0, cancelled: cancelled) }
            }
            lock.withLock { nodeLogin = nil }
        }
        if let indexScript {
            // Wait for Python before sending the bundled code, so a forced
            // SFTP subsystem or a non-exec shell cannot consume the request.
            try write(Data("KDI1".utf8), cancelled: cancelled)
            let reply = try receive(4, cancelled: cancelled, timeout: 90)
            guard reply.bytes == Data("KI01".utf8) else { throw SFTPError("远程索引服务不可用") }
            try send(Wire(bytes: indexScript), cancelled: cancelled)
        }
    }
    var running: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !stopped && child.isRunning
    }
    func stop() {
        lock.lock()
        defer { lock.unlock() }
        if !stopped {
            stopped = true
            nodeLogin?.cancel()
            nodeLogin = nil
            broker = nil
            if child.isRunning { child.terminate() }
        }
    }
    deinit { stop() }
    private func disconnected() -> SFTPError {
        _ = logDone.wait(timeout: .now() + .milliseconds(140))
        lock.lock()
        defer { lock.unlock() }
        if stopped { return SFTPError("连接已关闭") }
        let raw = String(decoding: log, as: UTF8.self)
        if raw.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") {
            return SFTPError("服务器主机密钥已变更。请联系管理员核对指纹后再连接。")
        }
        if raw.contains("Host key verification failed") { return SFTPError("主机指纹未通过验证") }
        if raw.contains("Permission denied") { return SFTPError("SSH 认证失败，请检查用户名、密钥或密码") }
        let tail = raw.split(whereSeparator: { $0.isNewline }).suffix(2).joined(separator: " ").suffix(420)
        return SFTPError(tail.isEmpty ? "SSH 连接已中断" : "SSH 连接中断 · \(tail)")
    }
    private func ready(_ fd: Int32, _ event: Int32, handshake: GatewayAuthentication? = nil,
                       cancelled: () -> Bool = { false }, timeout: TimeInterval = 180) throws {
        var item = pollfd(fd: fd, events: Int16(event), revents: 0)
        let until =
            ProcessInfo.processInfo.systemUptime
            + (handshake?.timeout ?? timeout)
        while true {
            if cancelled() { throw SFTPError("已取消") }
            lock.lock()
            let done = stopped
            lock.unlock()
            if done { throw SFTPError("连接已关闭") }
            let rc = poll(&item, 1, 125)
            if rc > 0 {
                if item.revents & Int16(event) != 0 { return }
                throw disconnected()
            }
            if rc < 0 && errno != EINTR { throw disconnected() }
            if ProcessInfo.processInfo.systemUptime > until {
                throw SFTPError(handshake?.timeoutMessage ?? "SFTP 响应超时，请重新连接")
            }
        }
    }
    func send(_ packet: Wire, cancelled: () -> Bool = { false }) throws {
        var frame = Wire()
        frame.blob(packet.bytes)
        try write(frame.bytes, cancelled: cancelled)
    }
    private func write(_ bytes: Data, cancelled: () -> Bool = { false }) throws {
        let fd = input.fileHandleForWriting.fileDescriptor
        try bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var sent = 0
            while sent < raw.count {
                try ready(fd, POLLOUT, cancelled: cancelled)
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: sent), raw.count - sent)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw disconnected() }
                sent += n
            }
        }
    }
    private func receive(_ count: Int, cancelled: () -> Bool = { false }, timeout: TimeInterval = 180) throws -> Wire {
        let fd = output.fileHandleForReading.fileDescriptor
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            var done = 0
            while done < count {
                try ready(fd, POLLIN, cancelled: cancelled, timeout: timeout)
                let n = Darwin.read(fd, raw.baseAddress!.advanced(by: done), count - done)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw disconnected() }
                done += n
            }
        }
        return Wire(bytes: data)
    }
    func receive() throws -> Wire {
        var header = try receive(4)
        let length = Int(try header.int())
        guard (5...2_097_152).contains(length) else {
            throw SFTPError("无效的 SFTP 数据流，请检查服务器是否启用 SFTP")
        }
        return try receive(length)
    }
    func indexResponse(cancelled: () -> Bool) throws -> [String: Any] {
        var header = try receive(4, cancelled: cancelled)
        let n = Int(try header.int())
        guard (2...1_048_576).contains(n) else { throw SFTPError("远程索引响应长度无效") }
        let bytes = try receive(n, cancelled: cancelled).bytes
        guard let message = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw SFTPError("远程索引响应格式无效")
        }
        return message
    }
}

final class SFTPClient {
    private let profile: SSHProfile
    private let channel = SSHTransport()
    // Store.queue serializes requests. Only shutdown can race with one.
    private let indexLock = NSLock()
    private var indexChannel: SSHTransport?
    private var indexUnavailable = false
    private var fixtureRoot: URL?
    private var nextID: UInt32 = 0
    private var extensions = Set<String>()
    private let block = 32 * 1024
    private let window = 16

    init(profile: SSHProfile) { self.profile = profile }
    #if SFTP_TEST
        private var indexFixture: (script: URL, cache: URL)?
        private var indexLogin: (URL, [String], GatewayAuthentication)?
        func enableIndexTest(script: URL, cache: URL) {
            indexFixture = (script, cache)
            indexUnavailable = false
        }
        func testIndexNode(_ program: URL, _ args: [String], _ login: GatewayAuthentication) {
            indexLogin = (program, args, login)
        }
        func testNodeConnection(_ program: URL, _ args: [String], _ login: GatewayAuthentication) {
            channel.testLogin = (program, args, login)
        }
        var subsystemFixtureOnly:Bool { fixtureRoot != nil && indexFixture == nil }
        private(set) var testServerCopiedBytes: Int64 = 0
        private(set) var testStreamedBytes: Int64 = 0
        var testCanCopyData: Bool { extensions.contains("copy-data") }
        func disableCopyDataForTest() { extensions.remove("copy-data") }
        init(testRoot: URL) {
            profile = SSHProfile(name: "test", host: "", user: "", port: 0, identity: "", folder: ".")
            fixtureRoot = testRoot
        }
    #endif
    var isConnected: Bool { channel.running }
    func close() {
        channel.stop()
        indexLock.withLock {
            indexChannel?.stop()
            indexChannel = nil
        }
    }
    deinit { close() }

    /// Start one optional helper per active file connection, independent of
    /// the SFTP byte stream and any currently selected terminal. A missing
    /// interpreter or disabled SSH exec leaves ordinary SFTP available.
    func indexQuery(_ request: [String: Any], cancelled: () -> Bool,
                    progress: (Int64, Int64) -> Void) throws -> [String: Any]? {
        if cancelled() { throw SFTPError("已取消") }
        guard !indexUnavailable else { return nil }
        #if SFTP_TEST
            guard let fixture = indexFixture else { return nil }
            let scriptURL = fixture.script
        #else
            guard let scriptURL = Bundle.main.url(forResource: "kite_index", withExtension: "py") else {
                indexUnavailable = true
                return nil
            }
        #endif
        let data = try JSONSerialization.data(withJSONObject: request)
        guard data.count <= 1_048_576 else { return nil }
        let pipe: SSHTransport = try indexLock.withLock {
            guard isConnected else { throw SFTPError("SSH 连接已断开，请重新连接") }
            if let current = indexChannel, current.running { return current }
            let fresh = SSHTransport()
            indexChannel = fresh
            return fresh
        }
        var active = pipe.running
        do {
            if !active {
                var source = Data()
                if scriptURL.lastPathComponent == "kite_index.py" {
                    let mergeURL = scriptURL.deletingLastPathComponent().appendingPathComponent("kite_save.py")
                    source = try Data(contentsOf:mergeURL)
                    source.append(10)
                }
                source.append(try Data(contentsOf:scriptURL))
                guard (1...1_048_576).contains(source.count) else { throw SFTPError("索引脚本不可用") }
                #if SFTP_TEST
                    pipe.indexCache = fixture.cache
                    pipe.testLogin = indexLogin
                #endif
                try pipe.launch(profile: profile, localRoot: fixtureRoot, indexScript: source, cancelled: cancelled)
                active = true
            }
            try pipe.send(Wire(bytes: data), cancelled: cancelled)
            while true {
                let result = try pipe.indexResponse(cancelled: cancelled)
                if cancelled() { throw SFTPError("已取消") }
                guard let done = result["progress"] as? NSNumber, let total = result["size"] as? NSNumber else {
                    return result
                }
                progress(done.int64Value, total.int64Value)
            }
        } catch {
            // Drop the side channel before returning. A later command must
            // never receive stale frames from a cancelled operation.
            indexLock.withLock { indexChannel = nil }
            pipe.stop()
            if cancelled() { throw SFTPError("已取消") }
            guard isConnected else { throw SFTPError("SSH 连接已断开，请重新连接") }
            if !active { indexUnavailable = true }
            return nil
        }
    }

    func connect() throws -> String {
        guard !channel.running else { throw SFTPError("已有连接") }
        do {
            try channel.launch(profile: profile, localRoot: fixtureRoot)
            var hello = Wire()
            hello.bytes.append(FX.initRequest.rawValue)
            hello.put(3)
            try channel.send(hello)
            var response = try channel.receive()
            guard try response.number(UInt8.self) == FX.version.rawValue, try response.int() == 3 else {
                throw SFTPError("服务器未提供 SFTP v3")
            }
            while response.remaining > 0 {
                let key = try response.text()
                let value = try response.blob()
                if value == Data("1".utf8) { extensions.insert(key) }
            }
            let path = profile.folder
            let initial =
                path == "~" || path.isEmpty ? "." : (path.hasPrefix("~/") ? String(path.dropFirst(2)) : path)
            return try realpath(initial.isEmpty ? "." : initial)
        } catch {
            close()
            throw error
        }
    }

    private func send(_ type: FX, _ build: (inout Wire) throws -> Void) throws -> UInt32 {
        var packet = Wire()
        nextID &+= 1
        packet.bytes.append(type.rawValue)
        packet.put(nextID)
        try build(&packet)
        guard channel.running else { throw SFTPError("SSH 连接已断开，请重新连接") }
        do { try channel.send(packet) } catch {
            close()
            throw error
        }
        return nextID
    }
    private func receive() throws -> Response {
        do {
            var packet = try channel.receive()
            guard let type = FX(rawValue: try packet.number(UInt8.self)) else { throw SFTPError("SFTP 响应类型无效") }
            let id = try packet.int()
            let status = type == .status ? try packet.int() : nil
            return Response(id: id, type: type, payload: packet, status: status)
        } catch {
            close()
            throw error
        }
    }
    private func request(_ type: FX, _ build: (inout Wire) throws -> Void) throws -> Response {
        let id = try send(type, build)
        let reply = try receive()
        guard reply.id == id else {
            close()
            throw SFTPError("SFTP 响应编号不匹配")
        }
        return reply
    }
    // Drain the full window before calling user code so a cancelled transfer never
    // leaves stale replies on the connection. Servers may reply out of order.
    private func collect(_ ids: [UInt32]) throws -> [Response] {
        var pending = Set(ids)
        var replies = [UInt32: Response]()
        for _ in ids {
            let response = try receive()
            guard pending.remove(response.id) != nil else {
                close()
                throw SFTPError("SFTP 响应编号不匹配")
            }
            replies[response.id] = response
        }
        return ids.compactMap { replies[$0] }
    }
    func realpath(_ path: String) throws -> String {
        var reply = try request(.realpath) { try $0.path(path) }
        try reply.expect(.name)
        guard try reply.payload.int() == 1 else { throw SFTPError("无法定位远程目录") }
        let canonical = try reply.payload.text()
        guard canonical.hasPrefix("/") else { throw SFTPError("服务器未返回绝对路径") }
        return canonical
    }
    private func attributes(_ path: String, follow: Bool = false) throws -> Attributes? {
        var reply = try request(follow ? .stat : .lstat) { try $0.path(path) }
        if reply.status == 2 { return nil }
        try reply.expect(.attrs)
        return try reply.payload.attrs()
    }
    func stat(_ path: String) throws -> RemoteEntry? {
        try attributes(path)?.entry((path as NSString).lastPathComponent)
    }
    func mkdir(_ path: String) throws {
        try request(.mkdir) {
            try $0.path(path)
            $0.put(0)
        }.expect(.status)
    }
    func rename(_ from: String, _ to: String) throws {
        try request(.rename) {
            try $0.path(from)
            try $0.path(to)
        }.expect(.status)
    }
    func remove(_ path: String, directory: Bool) throws {
        try request(directory ? .rmdir : .remove) { try $0.path(path) }.expect(.status)
    }
    private func handle(_ reply: Response) throws -> Data {
        try reply.expect(.handle)
        var body = reply.payload
        let h = try body.blob()
        guard h.count <= 512 else { throw SFTPError("无效的 SFTP 文件句柄") }
        return h
    }
    private func finish(_ h: Data) throws {
        try request(.close) { $0.blob(h) }.expect(.status)
    }
    func list(_ path: String) throws -> [RemoteEntry] {
        let h = try handle(request(.opendir) { try $0.path(path) })
        defer { try? finish(h) }
        var results = [RemoteEntry]()
        while true {
            var reply = try request(.readdir) { $0.blob(h) }
            if reply.status == 1 { return results }
            try reply.expect(.name)
            let count = Int(try reply.payload.int())
            if count == 0 { return results }
            guard count <= 100000 - results.count else { throw SFTPError("单目录超过十万项，请输入更具体的子目录路径") }
            for _ in 0..<count {
                let name = try reply.payload.text()
                _ = try reply.payload.blob()  // longname is server-defined, never parse it.
                let a = try reply.payload.attrs()
                guard name != ".", name != "..", !name.isEmpty, !name.utf8.contains(47) else { continue }
                results.append(a.entry(name))
            }
        }
    }

    private func dataBlock(_ reply: Response, maxLength: Int) throws -> Data {
        try reply.expect(.data)
        var body = reply.payload
        let bytes = try body.blob()
        guard !bytes.isEmpty, bytes.count <= maxLength else { throw SFTPError("远程读取长度异常") }
        return bytes
    }
    private func readRequest(_ h: Data, _ offset: Int64, _ length: Int) throws -> UInt32 {
        try send(.read) {
            $0.blob(h)
            $0.put64(UInt64(offset))
            $0.put(UInt32(length))
        }
    }
    private func readBody(
        _ h: Data, total: Int64, start: Int64, span: Int, sink: (Data) throws -> Void,
        progress: (Int64, Int64) throws -> Void
    ) throws {
        var done = start
        while done < total {
            var ids = [UInt32]()
            var lengths = [Int]()
            var offset = done
            let end = done + min(total - done, Int64(span))
            while ids.count < window && offset < end {
                let length = min(block, Int(end - offset))
                ids.append(try readRequest(h, offset, length))
                lengths.append(length)
                offset += Int64(length)
            }
            let replies = try collect(ids)
            for (response, length) in zip(replies, lengths) {
                var reply = response
                var remaining = length
                while remaining > 0 {
                    let data = try dataBlock(reply, maxLength: remaining)
                    try sink(data)
                    done += Int64(data.count)
                    remaining -= data.count
                    if remaining > 0 {
                        let id = try readRequest(h, done, remaining)
                        reply = try collect([id])[0]
                    }
                }
            }
            try progress(done, total)
        }
    }
    private func writeBody(
        _ h: Data, size: Int64, start: Int64, span: Int, source: (Int) throws -> Data,
        progress: (Int64, Int64) throws -> Void
    ) throws {
        var done = start
        while done < size {
            // Read the complete window before issuing writes. A local I/O error
            // must not leave pending SFTP writes behind when a queue continues.
            var chunks = [Data]()
            var offset = done
            let end = done + min(size - done, Int64(span))
            while chunks.count < window && offset < end {
                let target = min(block, Int(end - offset))
                let chunk = try source(target)
                guard !chunk.isEmpty, chunk.count <= target else { throw SFTPError("本地文件在传输期间被截断") }
                chunks.append(chunk)
                offset += Int64(chunk.count)
            }
            var ids = [UInt32]()
            for chunk in chunks {
                ids.append(
                    try send(.write) {
                        $0.blob(h)
                        $0.put64(UInt64(done))
                        $0.blob(chunk)
                    })
                done += Int64(chunk.count)
            }
            for reply in try collect(ids) { try reply.expect(.status) }
            try progress(done, size)
        }
    }
    private func stream(
        _ path: String, limit: Int64, sink: (Data) throws -> Void,
        progress: (Int64, Int64) throws -> Void
    ) throws {
        guard let before = try attributes(path, follow: true), before.isRegular else {
            throw SFTPError("只能读取已存在的普通文件")
        }
        let h = try handle(
            request(.open) {
                try $0.path(path)
                $0.put(1)
                $0.put(0)
            })
        defer { try? finish(h) }
        func metadata() throws -> Attributes {
            var reply = try request(.fstat) { $0.blob(h) }
            try reply.expect(.attrs)
            return try reply.payload.attrs()
        }
        let a = try metadata()
        guard let total = a.size, a.isRegular else { throw SFTPError("无法确认文件大小或类型") }
        guard total <= limit else { throw SFTPError("读取时文件变大了，请重新打开。") }
        try progress(0, total)
        try readBody(h, total: total, start: 0, span: window * block, sink: sink, progress: progress)
        let end = try metadata()
        guard end.size == total, end.modified == a.modified else { throw SFTPError("传输期间远程文件已变化，请重试") }
    }
    func read(_ path: String, limit: Int) throws -> Data {
        var result = Data()
        try stream(path, limit: Int64(limit), sink: { result.append($0) }, progress: { _, _ in })
        return result
    }

    private func store(
        _ path: String, size: Int64, mode: UInt32, overwrite: Bool,
        source: (Int) throws -> Data, progress: (Int64, Int64) throws -> Void
    ) throws {
        try progress(0, size)
        try stagedWrite(path, mode: mode, overwrite: overwrite, beforeCommit: {}) { h in
            try writeBody(h, size: size, start: 0, span: window * block, source: source, progress: progress)
        }
    }
    private func stagedWrite(
        _ path: String, mode: UInt32, overwrite: Bool,
        beforeCommit: () throws -> Void, populate: (Data) throws -> Void
    ) throws {
        let old = try attributes(path)
        if let old = old {
            guard overwrite else { throw SFTPError("远程文件已存在") }
            guard old.isRegular else { throw SFTPError("不能覆盖目录、链接或特殊文件") }
            guard extensions.contains("posix-rename@openssh.com") else {
                throw SFTPError("服务器不支持原子替换，请使用其他文件名")
            }
        }
        let prefix = path.lastIndex(of: "/").map { String(path[...$0]) } ?? ""
        let tmp = prefix + ".kitedesk-" + UUID().uuidString + ".part"
        let h = try handle(
            request(.open) {
                try $0.path(tmp)
                $0.put(0x2 | 0x8 | 0x20)  // write, create, exclusive
                $0.put(4)
                $0.put(old == nil ? mode & 0o777 : 0o600)
            })
        var opened = true
        var committed = false
        defer {
            if opened { try? finish(h) }
            if !committed { try? remove(tmp, directory: false) }
        }
        try populate(h)
        if let permissions = old?.mode {
            try request(.fsetstat) {
                $0.blob(h)
                $0.put(4)
                $0.put(permissions & 0o777)
            }.expect(.status)
        }
        if extensions.contains("fsync@openssh.com") {
            try request(.extended) {
                $0.text("fsync@openssh.com")
                $0.blob(h)
            }.expect(.status)
        }
        try finish(h)
        opened = false
        try beforeCommit()
        if let old = old {
            guard let current = try attributes(path), current.isRegular,
                old.size == current.size, old.modified == current.modified
            else {
                throw SFTPError("传输期间远程目标已变化，未覆盖")
            }
            try request(.extended) {
                $0.text("posix-rename@openssh.com")
                try $0.path(tmp)
                try $0.path(path)
            }.expect(.status)
        } else {
            try rename(tmp, path)
        }
        committed = true
    }
    func write(_ data: Data, to path: String, overwrite: Bool) throws {
        var offset = data.startIndex
        try store(
            path, size: Int64(data.count), mode: 0o600, overwrite: overwrite,
            source: { n in
                defer { offset += n }
                return data.subdata(in: offset..<(offset + n))
            }, progress: { _, _ in })
    }
    func upload(
        _ local: URL, to remote: String, overwrite: Bool,
        progress: (Int64, Int64) throws -> Void
    ) throws {
        let fd = Darwin.open(local.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw systemError("本地文件打开失败") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = Darwin.stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw SFTPError("仅可上传普通文件") }
        try store(
            remote, size: info.st_size, mode: UInt32(info.st_mode), overwrite: overwrite,
            source: { try handle.read(upToCount: $0) ?? Data() },
            progress: { done, total in
                try progress(done, total)
                if done == total {
                    var last = Darwin.stat()
                    guard fstat(fd, &last) == 0, last.st_size == info.st_size,
                        last.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
                        last.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec
                    else {
                        throw SFTPError("传输期间本地文件已变化，未上传")
                    }
                }
            })
    }
    func download(
        _ remote: String, to local: URL, overwrite: Bool,
        progress: (Int64, Int64) throws -> Void
    ) throws {
        var existing = Darwin.stat()
        let exists = lstat(local.path, &existing) == 0
        if exists {
            guard overwrite else { throw SFTPError("本地文件已存在") }
            guard existing.st_mode & S_IFMT == S_IFREG else { throw SFTPError("不能覆盖本地目录、链接或特殊文件") }
        } else if errno != ENOENT {
            throw systemError("无法检查本地目标")
        }
        let tmp = local.deletingLastPathComponent().appendingPathComponent(
            ".kitedesk-" + UUID().uuidString + ".part")
        let fd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw systemError("无法创建本地临时文件") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var opened = true
        var committed = false
        defer {
            if opened { try? file.close() }
            if !committed { _ = Darwin.unlink(tmp.path) }
        }
        try stream(remote, limit: Int64.max, sink: { try file.write(contentsOf: $0) }, progress: progress)
        if exists, fchmod(fd, existing.st_mode & 0o777) != 0 { throw systemError("无法保留原文件权限") }
        try file.synchronize()
        try file.close()
        opened = false
        if exists {
            var current = Darwin.stat()
            guard lstat(local.path, &current) == 0, current.st_ino == existing.st_ino,
                current.st_size == existing.st_size, current.st_mtimespec.tv_sec == existing.st_mtimespec.tv_sec,
                current.st_mtimespec.tv_nsec == existing.st_mtimespec.tv_nsec
            else {
                throw SFTPError("传输期间本地目标已变化，未覆盖")
            }
            guard Darwin.rename(tmp.path, local.path) == 0 else { throw systemError("本地替换失败") }
        } else {
            guard renamex_np(tmp.path, local.path, UInt32(RENAME_EXCL)) == 0 else { throw systemError("本地文件保存失败") }
        }
        committed = true
    }
}

// MARK: - Durable file-level checkpoints
//
// Only confirmed SFTP windows are committed to the local journal. A process that
// dies during a window can leave a longer payload, so its file size alone is
// never considered a resume offset. All remote writes use explicit v3 offsets.
private struct ResumeStamp: Codable, Equatable {
    let size: Int64
    let mtime: Int64
    let localIdentity: String?
    init(_ s: Darwin.stat) {
        size = s.st_size
        mtime = Int64(s.st_mtimespec.tv_sec)
        localIdentity =
            "\(s.st_dev):\(s.st_ino):\(s.st_mtimespec.tv_nsec):\(s.st_ctimespec.tv_sec):\(s.st_ctimespec.tv_nsec)"
    }
    init(_ a: Attributes) throws {
        guard a.kind == 0o100000, let size = a.size, let modified = a.modified else {
            throw SFTPError("断点续传要求远程文件具备大小、类型和修改时间，不能使用链接或特殊文件")
        }
        self.size = size
        mtime = Int64(modified.timeIntervalSince1970)
        localIdentity = nil
    }
}

private struct ResumeRecord: Codable {
    let key: String
    let origin: ResumeStamp
    let sample: Data
    var confirmed: Int64 = 0
    var boundary = Data()
    var localPart: ResumeStamp?
}

private func resumeStat(_ path: String) throws -> Darwin.stat? {
    var s = Darwin.stat()
    if lstat(path, &s) != 0 {
        if errno == ENOENT { return nil }
        throw systemError("无法检查本地文件")
    }
    guard s.st_mode & S_IFMT == S_IFREG else { throw SFTPError("不能使用符号链接、目录或特殊文件续传") }
    return s
}

private func resumeInfo(_ fd: Int32) throws -> Darwin.stat {
    var s = Darwin.stat()
    guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG else {
        throw SFTPError("断点文件类型无效")
    }
    return s
}

private struct ResumeSlot {
    let key: String
    let part: String
    let journal: URL

    func load() throws -> ResumeRecord? {
        guard let info = try resumeStat(journal.path) else { return nil }
        guard info.st_nlink == 1, info.st_size <= 8192 else { throw SFTPError("断点记录异常，请先清除该任务断点") }
        let fd = Darwin.open(journal.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw systemError("无法读取断点记录") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let data = try file.read(upToCount: 8193) ?? Data()
        guard let record = try? JSONDecoder().decode(ResumeRecord.self, from: data),
            record.key == key, record.confirmed >= 0, record.confirmed <= record.origin.size
        else { throw SFTPError("断点记录损坏，请先清除该任务断点") }
        return record
    }

    func save(_ record: ResumeRecord) throws {
        let dir = journal.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // A regular file atomically replaces the old record. No paths, usernames
        // or raw source bytes are persisted in the journal.
        try JSONEncoder().encode(record).write(to: journal, options: .atomic)
    }

    func clear() throws {
        if try resumeStat(journal.path) != nil, Darwin.unlink(journal.path) != 0 {
            throw systemError("清除断点记录失败")
        }
    }
}

extension SFTPClient {
    private func resumeSlot(_ local: URL, _ remote: String, _ upload: Bool, _ id: UUID) throws -> ResumeSlot {
        var fields = [
            "v1", id.uuidString, upload ? "up" : "down", profile.user, profile.host, String(profile.port),
            profile.identity, local.path, remote,
        ]
        if !profile.jumpIdentity.isEmpty { fields.append(profile.jumpIdentity) }
        let key = SHA256.hash(data: try JSONEncoder().encode(fields)).map { String(format: "%02x", $0) }.joined()
        let filename = ".kitedesk-\(id.uuidString)-\(key.prefix(32)).part"
        let prefix = remote.lastIndex(of: "/").map { String(remote[...$0]) } ?? ""
        let part =
            upload ? prefix + filename : local.deletingLastPathComponent().appendingPathComponent(filename).path
        guard remote != part, local.path != part else { throw SFTPError("断点名称与目标冲突") }
        let base: URL
        #if SFTP_TEST
            let env = ProcessInfo.processInfo.environment["KITEDESK_TEST_ROOT"].map { URL(fileURLWithPath: $0) }
            base = (env ?? fixtureRoot?.deletingLastPathComponent() ?? FileManager.default.temporaryDirectory)
                .appendingPathComponent("KiteDesk-Test-Resume", isDirectory: true)
        #else
            base = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            .appendingPathComponent("KiteDesk/Resume", isDirectory: true)
        #endif
        return ResumeSlot(key: key, part: part, journal: base.appendingPathComponent(key + ".json"))
    }

    func discardUpload(_ local: URL, to remote: String, resumeID: UUID) throws {
        let slot = try resumeSlot(local, remote, true, resumeID)
        if let part = try attributes(slot.part) {
            _ = try ResumeStamp(part)
            try remove(slot.part, directory: false)
        }
        try slot.clear()
    }

    func discardDownload(_ remote: String, to local: URL, resumeID: UUID) throws {
        let slot = try resumeSlot(local, remote, false, resumeID)
        if let info = try resumeStat(slot.part) {
            guard info.st_nlink == 1 else { throw SFTPError("断点文件存在多个硬链接，拒绝删除") }
            guard Darwin.unlink(slot.part) == 0 else { throw systemError("清除本地断点文件失败") }
        }
        try slot.clear()
    }

    private func remoteInfo(_ h: Data) throws -> ResumeStamp {
        var reply = try request(.fstat) { $0.blob(h) }
        try reply.expect(.attrs)
        return try ResumeStamp(reply.payload.attrs())
    }

    private func sampleRanges(_ size: Int64, boundary: Bool = false) -> [(Int64, Int)] {
        guard size > 0 else { return [] }
        let bytes = min(size, 4096)
        let last = size - bytes
        if boundary { return [(last, Int(bytes))] }
        // Intervals include both ends and five points in between; prevent
        // both overlapping reads for short files and overflow for large files.
        let steps = min(6, last / bytes)
        guard steps > 0 else { return [(0, Int(size))] }
        return (0...steps).map { ($0 == steps ? last : last / steps * $0, Int(bytes)) }
    }

    private func localDigest(_ fd: Int32, _ size: Int64, boundary: Bool = false) throws -> Data {
        var sha = SHA256()
        for (offset, length) in sampleRanges(size, boundary: boundary) {
            var block = Data(count: length)
            try block.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
                var n = 0
                while n < length {
                    let read = pread(fd, p.baseAddress!.advanced(by: n), length - n, offset + Int64(n))
                    if read < 0 && errno == EINTR { continue }
                    guard read > 0 else { throw SFTPError("读取本地断点校验数据失败，请检查源文件") }
                    n += read
                }
            }
            sha.update(data: block)
        }
        return Data(sha.finalize())
    }

    private func remoteDigest(_ h: Data, _ size: Int64) throws -> Data {
        let ranges = sampleRanges(size)
        let replies = try collect(ranges.map { try readRequest(h, $0.0, $0.1) })
        var sha = SHA256()
        for ((offset, len), reply) in zip(ranges, replies) {
            var data = try dataBlock(reply, maxLength: len)
            while data.count < len {
                let n = len - data.count
                let id = try readRequest(h, offset + Int64(data.count), n)
                data.append(try dataBlock(collect([id])[0], maxLength: n))
            }
            sha.update(data: data)
        }
        return Data(sha.finalize())
    }

    private func matchesPrefix(
        _ record: ResumeRecord, _ source: ResumeStamp, _ sample: Data,
        _ fd: Int32, _ h: Data, _ available: Int64
    ) throws -> Bool {
        let n = record.confirmed
        guard n > 0, n <= available, source == record.origin, sample == record.sample,
            try localDigest(fd, n, boundary: true) == record.boundary
        else { return false }
        return try localDigest(fd, n) == remoteDigest(h, n)
    }

    private func spanForResume(_ size: Int64) -> Int {
        if size > 32768 && size <= 1024 * 1024 { return Int((size + 3) / 4) }
        return block * window
    }

    private func checkpoint(
        _ record: inout ResumeRecord, _ slot: ResumeSlot, _ fd: Int32, _ done: Int64,
        _ upload: Bool
    ) throws {
        record.confirmed = done
        record.boundary = try localDigest(fd, done, boundary: true)
        if !upload { record.localPart = ResumeStamp(try resumeInfo(fd)) }
        try slot.save(record)
    }

    func upload(
        _ local: URL, to remote: String, overwrite: Bool, resumeID: UUID,
        progress: (Int64, Int64) throws -> Void
    ) throws {
        let slot = try resumeSlot(local, remote, true, resumeID)
        let old = try attributes(remote)
        if let old = old {
            guard overwrite else { throw SFTPError("远程文件已存在") }
            _ = try ResumeStamp(old)
            guard extensions.contains("posix-rename@openssh.com") else {
                throw SFTPError("服务器不支持原子替换，请使用其他文件名")
            }
        }
        let fd = Darwin.open(local.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw systemError("无法打开本地源文件") }
        let source = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? source.close() }
        let info = try resumeInfo(fd)
        let stamp = ResumeStamp(info)
        let sample = try localDigest(fd, stamp.size)
        var record = ResumeRecord(key: slot.key, origin: stamp, sample: sample)
        var active: Data?
        defer { if let active = active { try? finish(active) } }
        if let existing = try attributes(slot.part) {
            let snapshot = try ResumeStamp(existing)
            guard let previous = try slot.load() else { throw SFTPError("远程断点缺少记录，请先清除该任务断点") }
            let h = try handle(
                request(.open) {
                    try $0.path(slot.part)
                    $0.put(3)
                    $0.put(0)
                })
            active = h
            guard try remoteInfo(h) == snapshot else { throw SFTPError("远程断点发生变化，已停止续传") }
            if try matchesPrefix(previous, stamp, sample, fd, h, snapshot.size) {
                record = previous
                if snapshot.size != record.confirmed {
                    try request(.fsetstat) {
                        $0.blob(h)
                        $0.put(1)
                        $0.put64(UInt64(record.confirmed))
                    }.expect(.status)
                }
            } else {
                // Never mix two file versions, even if their byte counts are identical.
                try finish(h)
                active = nil
                try remove(slot.part, directory: false)
            }
        }
        if active == nil {
            try slot.save(record)
            active = try handle(
                request(.open) {
                    try $0.path(slot.part)
                    $0.put(0x1 | 0x2 | 0x8 | 0x20)
                    $0.put(4)
                    $0.put(0o600)
                })
        }
        guard let h = active else { throw SFTPError("建立续传文件失败") }
        try source.seek(toOffset: UInt64(record.confirmed))
        try progress(record.confirmed, stamp.size)
        try writeBody(
            h, size: stamp.size, start: record.confirmed, span: spanForResume(stamp.size),
            source: { try source.read(upToCount: $0) ?? Data() },
            progress: { done, total in
                try checkpoint(&record, slot, fd, done, true)
                try progress(done, total)
            })
        guard try ResumeStamp(resumeInfo(fd)) == stamp,
            let finalLocal = try resumeStat(local.path), ResumeStamp(finalLocal) == stamp,
            try remoteInfo(h).size == stamp.size, try remoteDigest(h, stamp.size) == sample
        else { throw SFTPError("源文件发生变化或远程校验失败，未覆盖目标") }
        let permissions = old?.mode ?? (UInt32(info.st_mode) & 0o755)
        try request(.fsetstat) {
            $0.blob(h)
            $0.put(4)
            $0.put(permissions & 0o777)
        }.expect(.status)
        if extensions.contains("fsync@openssh.com") {
            try request(.extended) {
                $0.text("fsync@openssh.com")
                $0.blob(h)
            }.expect(.status)
        }
        let finalPart = try remoteInfo(h)
        try finish(h)
        active = nil
        guard let check = try attributes(slot.part), try ResumeStamp(check) == finalPart else {
            throw SFTPError("远程临时文件发生变化，未覆盖目标")
        }
        if let old = old {
            guard let current = try attributes(remote), try ResumeStamp(current) == ResumeStamp(old) else {
                throw SFTPError("传输期间远程目标已变化，未覆盖")
            }
            try request(.extended) {
                $0.text("posix-rename@openssh.com")
                try $0.path(slot.part)
                try $0.path(remote)
            }.expect(.status)
        } else {
            try rename(slot.part, remote)
        }
        try? slot.clear()
    }

    func download(
        _ remote: String, to local: URL, overwrite: Bool, resumeID: UUID,
        progress: (Int64, Int64) throws -> Void
    ) throws {
        let slot = try resumeSlot(local, remote, false, resumeID)
        let old = try resumeStat(local.path)
        guard old == nil || overwrite else { throw SFTPError("本地文件已存在") }
        guard let initial = try attributes(remote) else { throw SFTPError("远程源文件不存在") }
        let stamp = try ResumeStamp(initial)
        let h = try handle(
            request(.open) {
                try $0.path(remote)
                $0.put(1)
                $0.put(0)
            })
        defer { try? finish(h) }
        guard try remoteInfo(h) == stamp else { throw SFTPError("远程源文件已变化") }
        let sample = try remoteDigest(h, stamp.size)
        var record = ResumeRecord(key: slot.key, origin: stamp, sample: sample)
        let existing = try resumeStat(slot.part)
        var previous: ResumeRecord?
        if let existing = existing {
            guard existing.st_nlink == 1 else { throw SFTPError("断点文件存在多个硬链接，拒绝写入") }
            previous = try slot.load()
            guard previous != nil else { throw SFTPError("本地断点缺少记录，请先清除该任务断点") }
        } else {
            try slot.save(record)
        }
        let flags = O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | (existing == nil ? O_CREAT | O_EXCL : 0)
        let fd = Darwin.open(slot.part, flags, 0o600)
        guard fd >= 0 else { throw systemError("无法打开本地断点文件") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var opened = true
        defer { if opened { try? file.close() } }
        let part = try resumeInfo(fd)
        guard part.st_nlink == 1,
            existing == nil || (existing?.st_dev == part.st_dev && existing?.st_ino == part.st_ino)
        else { throw SFTPError("本地断点身份已变化，拒绝写入") }
        if let previous = previous {
            if previous.confirmed < part.st_size || previous.localPart == ResumeStamp(part),
                try matchesPrefix(previous, stamp, sample, fd, h, part.st_size)
            {
                record = previous
            }
            if part.st_size != record.confirmed {
                try file.truncate(atOffset: UInt64(record.confirmed))
                try checkpoint(&record, slot, fd, record.confirmed, false)
            }
        }
        try file.seek(toOffset: UInt64(record.confirmed))
        try progress(record.confirmed, stamp.size)
        try readBody(
            h, total: stamp.size, start: record.confirmed, span: spanForResume(stamp.size),
            sink: { try file.write(contentsOf: $0) },
            progress: { done, total in
                try checkpoint(&record, slot, fd, done, false)
                try progress(done, total)
            })
        guard try remoteInfo(h) == stamp, let current = try attributes(remote), try ResumeStamp(current) == stamp,
            try remoteDigest(h, stamp.size) == sample, try localDigest(fd, stamp.size) == sample,
            try resumeInfo(fd).st_size == stamp.size
        else { throw SFTPError("远程源文件变化或本地校验失败，未覆盖目标") }
        if let old = old, fchmod(fd, old.st_mode & 0o777) != 0 { throw systemError("保留本地权限失败") }
        try file.synchronize()
        let finalPart = try resumeInfo(fd)
        try file.close()
        opened = false
        guard let fresh = try resumeStat(slot.part), fresh.st_nlink == 1,
            ResumeStamp(fresh) == ResumeStamp(finalPart)
        else {
            throw SFTPError("本地临时文件发生变化，未覆盖目标")
        }
        if let old = old {
            guard let current = try resumeStat(local.path), ResumeStamp(current) == ResumeStamp(old) else {
                throw SFTPError("传输期间本地目标已变化，未覆盖")
            }
            guard Darwin.rename(slot.part, local.path) == 0 else { throw systemError("本地替换失败") }
        } else {
            guard renamex_np(slot.part, local.path, UInt32(RENAME_EXCL)) == 0 else { throw systemError("本地保存失败") }
        }
        try? slot.clear()
    }
}

// MARK: - Same-session remote copy and recursive removal
extension SFTPClient {
    // Work with the exact SFTP path, never a local URL or shell expression.
    // A selected item must be below / and its parents must be real directories.
    private func treeParent(_ path: String) throws -> String {
        let bytes = path.utf8
        guard bytes.first == 47, bytes.count <= 65536, !bytes.contains(0) else {
            throw SFTPError("请选择远程目录内的有效绝对路径")
        }
        let components = bytes.dropFirst().split(separator: 47, omittingEmptySubsequences: false)
        guard !components.isEmpty,
            components.allSatisfy({ component in
                !component.isEmpty && !component.elementsEqual(".".utf8) && !component.elementsEqual("..".utf8)
            })
        else { throw SFTPError("禁止操作根目录或带有空路径、.、.. 的路径") }
        var parent = ""
        for item in components.dropLast() {
            parent += "/" + String(decoding: item, as: UTF8.self)
            guard let entry = try attributes(parent), entry.kind == 0o040000 else {
                throw SFTPError("上级目录不存在或含符号链接，请进入实际目录操作")
            }
        }
        return parent.isEmpty ? "/" : parent
    }

    private func childPath(_ folder: String, _ name: String) -> String {
        (folder == "/" ? "/" : folder + "/") + name
    }
    // SFTP v3 does not have descriptor-relative unlinkat/openat. Recheck the
    // current parent before traversing or acting after a progress callback.
    private func requireDirectory(_ path: String) throws {
        guard try realpath(path) == path else {
            throw SFTPError("目录指向已变化或包含符号链接，操作已停止")
        }
    }

    func removeTree(
        _ path: String, expected: RemoteEntry? = nil, beforeRemove: () throws -> Void = {},
        progress: @escaping (Int64) throws -> Void = { _ in }
    ) throws {
        let rootParent = try treeParent(path)
        var removed: Int64 = 0
        try progress(0)
        func visit(_ current: String, _ parent: String, _ depth: Int, _ snapshot: RemoteEntry?) throws {
            guard depth <= 128 else { throw SFTPError("目录超过 128 层，已停止删除") }
            try requireDirectory(parent)
            guard let entry = try attributes(current), entry.kind != 0 else {
                throw SFTPError("无法确认远程项目类型，已停止删除")
            }
            // Decide whether to descend only after matching the selection or
            // the parent's READDIR snapshot with a fresh, non-following LSTAT.
            // In particular, a replaced file must never turn into a tree walk.
            if let snapshot {
                let kind: UInt32 = snapshot.isLink ? 0o120000 : (snapshot.isDirectory ? 0o040000 : 0o100000)
                guard childPath(parent, snapshot.name) == current,
                    kind == entry.kind,
                    snapshot.modified == nil || snapshot.modified == entry.modified,
                    kind != 0o100000 || snapshot.size == entry.size
                else {
                    throw SFTPError("远程项目已变化，请刷新后重新选择。\n" + current)
                }
            }
            if entry.kind == 0o040000 {
                try requireDirectory(current)
                for child in try list(current) {
                    try visit(childPath(current, child.name), current, depth + 1, child)
                }
                try requireDirectory(current)
                try beforeRemove()
                try remove(current, directory: true)
            } else {
                // REMOVE unlinks a symlink (including a dangling one) itself.
                // Never resolve a leaf path and never inspect a link's target.
                try beforeRemove()
                try remove(current, directory: false)
            }
            removed += 1
            try progress(removed)
        }
        try visit(path, rootParent, 0, expected)
    }

    private func copiedFileInfo(_ h: Data) throws -> Attributes {
        var packet = try request(.fstat) { $0.blob(h) }
        try packet.expect(.attrs)
        return try packet.payload.attrs()
    }

    private func copyBytes(
        _ source: Data, _ dest: Data, _ count: Int64,
        sourceOffset: Int64 = 0, destOffset: Int64 = 0, advance: (Int64) throws -> Void
    ) throws {
        var offset: Int64 = 0
        if extensions.contains("copy-data") {
            // Explicit bounded lengths, because a length of zero means "until EOF".
            while offset < count {
                let n = min(4 * 1024 * 1024, count - offset)
                let reply = try request(.extended) {
                    $0.text("copy-data")
                    $0.blob(source)
                    $0.put64(UInt64(sourceOffset + offset))
                    $0.put64(UInt64(n))
                    $0.blob(dest)
                    $0.put64(UInt64(destOffset + offset))
                }
                if reply.status == 8 {
                    extensions.remove("copy-data")
                    break
                }
                try reply.expect(.status)
                offset += n
                #if SFTP_TEST
                    testServerCopiedBytes += n
                #endif
                try advance(n)
            }
        }
        guard offset < count else { return }
        // Legacy servers get one bounded 16 x 32 KiB read window then a write
        // window on the same channel. No local files or whole-file buffers.
        let span = block * window
        var buffer = Data()
        buffer.reserveCapacity(span)
        try readBody(
            source, total: sourceOffset + count, start: sourceOffset + offset, span: span, sink: { buffer.append($0) },
            progress: { absolute, _ in
                let end = absolute - sourceOffset
                var start = 0
                try writeBody(
                    dest, size: destOffset + end, start: destOffset + offset, span: span,
                    source: { n in
                        guard n <= buffer.count - start else { throw SFTPError("远程复制数据不完整") }
                        defer { start += n }
                        return buffer.subdata(in: start..<(start + n))
                    }, progress: { _, _ in })
                let n = end - offset
                offset = end
                buffer.removeAll(keepingCapacity: true)
                #if SFTP_TEST
                    testStreamedBytes += n
                #endif
                try advance(n)
            })
    }

    func copyRemote(_ source: String, to destination: String, progress: @escaping (Int64) throws -> Void = { _ in })
        throws
    {
        let fromParent = try treeParent(source)
        let toParent = try treeParent(destination)
        guard source != destination, !destination.hasPrefix(source + "/") else {
            throw SFTPError("不能复制到自身或自己的子目录")
        }
        try requireDirectory(fromParent)
        try requireDirectory(toParent)
        guard try attributes(destination) == nil else { throw SFTPError("目标已存在，请换一个名称") }
        let temporaryName = ".kitedesk-" + UUID().uuidString + ".part"
        let temporary = childPath(toParent, temporaryName)
        var staged = false
        var total: Int64 = 0
        try progress(0)
        func copyItem(_ src: String, _ dest: String, _ parent: String, _ targetFolder: String, _ depth: Int) throws
        {
            guard depth <= 128 else { throw SFTPError("目录超过 128 层，已停止复制") }
            try requireDirectory(parent)
            try requireDirectory(targetFolder)
            guard let entry = try attributes(src) else { throw SFTPError("复制源已不存在") }
            if entry.kind == 0o120000 { throw SFTPError("复制范围包含符号链接，请单独选择普通文件或无链接的文件夹") }
            if entry.kind == 0o040000 {
                try requireDirectory(src)
                try request(.mkdir) {
                    try $0.path(dest)
                    $0.put(4)
                    $0.put(0o700)
                }.expect(.status)
                if depth == 0 { staged = true }
                for child in try list(src) {
                    guard child.name != temporaryName else { throw SFTPError("不能复制到自己的子目录") }
                    try copyItem(childPath(src, child.name), childPath(dest, child.name), src, dest, depth + 1)
                }
                try progress(total)
                guard let fresh = try attributes(src), fresh.kind == entry.kind, fresh.modified == entry.modified,
                    try attributes(dest)?.kind == 0o040000
                else {
                    throw SFTPError("目录在复制期间发生变化，复制已停止")
                }
                return
            }
            guard entry.kind == 0o100000, let size = entry.size, let mode = entry.mode else {
                throw SFTPError("只能复制普通文件和文件夹，不能复制设备、管道或其他特殊文件")
            }
            let input = try handle(
                request(.open) {
                    try $0.path(src)
                    $0.put(1)
                    $0.put(0)
                })
            defer { try? finish(input) }
            func matches(_ a: Attributes?) -> Bool {
                a?.kind == entry.kind && a?.size == size && a?.modified == entry.modified
            }
            guard try matches(copiedFileInfo(input)), try matches(attributes(src)) else {
                throw SFTPError("源文件在打开时发生变化")
            }
            let output = try handle(
                request(.open) {
                    try $0.path(dest)
                    $0.put(0x2 | 0x8 | 0x20)
                    $0.put(4)
                    $0.put(mode & 0o755)
                })
            if depth == 0 { staged = true }
            var open = true
            defer { if open { try? finish(output) } }
            try copyBytes(input, output, size) { n in
                guard total <= Int64.max - n else { throw SFTPError("复制的文件总量过大") }
                total += n
                try progress(total)
            }
            if size == 0 { try progress(total) }
            guard try matches(copiedFileInfo(input)), try matches(attributes(src)),
                try copiedFileInfo(output).size == size
            else {
                throw SFTPError("源文件发生变化或副本大小异常，复制已停止")
            }
            try finish(output)
            open = false
            guard let current = try attributes(dest), current.kind == 0o100000, current.size == size else {
                throw SFTPError("临时副本发生变化，复制已停止")
            }
        }
        do {
            try copyItem(source, temporary, fromParent, toParent, 0)
            try requireDirectory(toParent)
            guard try attributes(destination) == nil else { throw SFTPError("目标已存在，未覆盖") }
            // Standard SFTP v3 RENAME rejects collisions. Publish only after all
            // descendants and handles are complete. Never use replacing rename.
            try progress(total)
            try rename(temporary, destination)
        } catch {
            if staged {
                let failure = error
                do { try removeTree(temporary) } catch {
                    throw SFTPError(failure.localizedDescription + "。临时副本未能清理，请核对 " + temporary)
                }
            }
            throw error
        }
    }
}

// All operations are serialized by Store.queue. The handle stays on that
// queue and is never retained by a tab between requests.
extension SFTPClient {
    private func editorSource<T>(
        _ path: String, size: Int64, modified: Date?, _ body: (Data) throws -> T
    ) throws -> T {
        let changed = SFTPError("服务器上的文件已更改，请重新打开。")
        guard let st = try attributes(path), st.kind == 0o100000, st.size == size, st.modified == modified else { throw changed }
        let source = try handle(request(.open) {
            try $0.path(path)
            $0.put(1)
            $0.put(0)
        })
        defer { try? finish(source) }
        let info = try copiedFileInfo(source)
        guard info.kind == 0o100000, info.size == size, info.modified == modified else { throw changed }
        return try body(source)
    }

    private func editorRead(_ handle: Data, _ range: Range<Int64>, _ size: Int64) throws -> Data {
        guard range.lowerBound >= 0, range.upperBound <= size, range.count <= block * window else {
            throw SFTPError("读取范围无效")
        }
        var data = Data(capacity: range.count)
        try readBody(handle, total: range.upperBound, start: range.lowerBound, span: block * window,
                     sink: { data.append($0) }, progress: { _, _ in })
        return data
    }

    func withEditorReader<T>(
        _ path: String, size: Int64, modified: Date?,
        _ body: ((_ range: Range<Int64>) throws -> Data) throws -> T
    ) throws -> T {
        try editorSource(path, size: size, modified: modified) { source in
            let value = try body { try editorRead(source, $0, size) }
            let end = try copiedFileInfo(source)
            guard end.size == size, end.modified == modified else {
                throw SFTPError("读取期间远程文件已更改，请重新打开。")
            }
            return value
        }
    }

    struct EditorChange {
        let range: Range<Int64>
        let original: SHA256.Digest
        let offset: Int64
        let length: Int64
    }

    #if SFTP_TEST
    // Retain the old path only to exercise the bare SFTP protocol fixture.
    func applyEditorChanges(
        _ path: String, size: Int64, modified: Date?, changes: [EditorChange],
        newSize: Int64, readPatch: (Int64, Int) throws -> Data,
        progress: (Int64, Int64) throws -> Void, check: () throws -> Void
    ) throws {
        try editorSource(path, size: size, modified: modified) { source in
            func verify() throws {
                try check()
                let attrs = try copiedFileInfo(source)
                guard attrs.size == size, attrs.modified == modified else {
                    throw SFTPError("保存期间源文件已变化，取消替换。")
                }
                for c in changes {
                    try check()
                    let bytes = try editorRead(source, c.range, size)
                    guard SHA256.hash(data: bytes) == c.original else {
                        throw SFTPError("服务器上的编辑区域已有其他修改，已停止覆盖。")
                    }
                }
            }
            try verify()
            try stagedWrite(path, mode: 0o600, overwrite: true, beforeCommit: {
                try verify()
                try check()
            }) { dest in
                var input: Int64 = 0, output: Int64 = 0
                func unchanged(to end: Int64) throws {
                    guard end >= input, end <= size else { throw SFTPError("文件位置不一致") }
                    try copyBytes(source, dest, end - input, sourceOffset: input, destOffset: output) { n in
                        output += n
                        try progress(output, newSize)
                    }
                    input = end
                }
                for c in changes {
                    try unchanged(to: c.range.lowerBound)
                    var offset = c.offset
                    try writeBody(dest, size: output + c.length, start: output, span: block * window,
                                  source: { n in
                        let d = try readPatch(offset, n)
                        offset += Int64(d.count)
                        return d
                    }, progress: { done, _ in try progress(done, newSize) })
                    output += c.length
                    input = c.range.upperBound
                }
                try unchanged(to: size)
                guard output == newSize, try copiedFileInfo(dest).size == newSize else {
                    throw SFTPError("临时文件长度不匹配，原文件未变。")
                }
            }
        }
    }
    #endif
}
