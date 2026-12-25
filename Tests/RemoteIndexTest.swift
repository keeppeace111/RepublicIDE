import Foundation
import Darwin

@main struct RemoteIndexTest {
    static func check(_ ok:@autoclosure () throws -> Bool, line:Int = #line) throws {
        if try !ok() { throw KError("Remote index assertion at \(line)") }
    }
    static func main() throws {
        setbuf(stdout,nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("KD 远程 ' " + UUID().uuidString)
        let cache = root.appendingPathComponent("cache")
        let url = root.appendingPathComponent("数据表 ' $(false) [*].tsv")
        try FileManager.default.createDirectory(at:root, withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let script = URL(fileURLWithPath: "Resources/kite_index.py")
        let many = ProcessInfo.processInfo.environment["KITE_REMOTE_GB"] == "1"
        let row = "LOG条目📦\t12345\t37348\r\n"
        let stripe = Data(String(repeating:row,count:32768).utf8)
        let reps = many ? (2 << 30)/stripe.count+2 : 12
        let last = reps*32768+2
        let head = "\u{FEFF}记录\tA\tB\r\n", tail = "尾行📁\t123\tEND"
        try Data(head.utf8).write(to:url)
        let output = try FileHandle(forWritingTo:url)
        try output.seekToEnd()
        for _ in 0..<reps { try output.write(contentsOf:stripe) }
        try output.write(contentsOf:Data(tail.utf8));try output.close()
        let open = { () throws -> PagedFile in
            let c = SFTPClient(testRoot:root)
            _ = try c.connect()
            c.enableIndexTest(script:script,cache:cache)
            let file = try PagedFile(store:Store(c),path:url.path)
            file.approveScan = { why in print("Unexpected fallback:",why);return false }
            return file
        }
        let never = {false}
        let report:(Int64,Int64)->Void = {_,_ in}
        do {
            let file = try open()
            let initial = try file.window(0)
            try check(initial.firstLine == 1 && file.indexStatus.isEmpty && file.fetched < 550000)
            let t = Date()
            let w = try file.jump(line:last,cancelled:never,progress:report)
            try check(w.targetLine==last && file.totalLines==last && file.indexStatus=="服务器索引已保存")
            try check((w.text as NSString).substring(from:w.match!.location)==tail)
            try check(file.windowBytes==w.end-w.start)
            print("PASS cold index",file.size,"bytes, line",last,"in",Date().timeIntervalSince(t),"s, SFTP window",file.windowBytes)
        }
        let file = try open()
        let first = try file.window(0)
        let t = Date()
        let w = try file.jump(line:last,cancelled:never,progress:report)
        try check(file.indexStatus=="服务器索引已复用" && w.targetLine==last)
        print("PASS reopened, reused persisted index in",Date().timeIntervalSince(t),"s")
        let snapshot = file.windowBytes
        let notFound = try file.search("does-not-exist-此项不存在",from:first,offset:0,backwards:false,cancelled:never,progress:report)
        try check(notFound==nil && file.windowBytes==snapshot)
        let found = try file.search("📁\t123",from:first,offset:0,backwards:false,cancelled:never,progress:report)
        try check(found?.targetLine==last && file.windowBytes==snapshot)
        let prev = try file.search("记录",from:w,offset:w.match!.location,backwards:true,cancelled:never,progress:report)
        try check(prev?.targetLine==1 && prev?.match?.location==0)
        print("PASS missing and matching whole-file searches, Unicode, BOM, reverse and unchanged-window reuse")
        let center = file.count/2
        let mid = try file.window(center)
        let n = file.windowBytes
        let near = try file.window(center+1)
        try check(file.windowBytes-n==near.end-mid.end)
        let expectedLine = 2+Int(mid.start-Int64(head.utf8.count))/row.utf8.count
        try check(mid.firstLine==expectedLine)
        print("PASS adjacent scroll SFTP bytes",file.windowBytes-n,"global first line",expectedLine)
        if !many {
            let changed = "本机草稿\t1\t2\r\n"+mid.text
            try file.stage(mid,text:changed)
            let hit = try file.search("本机草稿",from:first,offset:0,backwards:false,cancelled:never,progress:report)
            try check(hit?.targetLine==expectedLine)
            let shifted = try file.jump(line:last+1,cancelled:never,progress:report)
            try check((shifted.text as NSString).substring(from:shifted.match!.location)==tail)
            try check(try file.search("尾行",from:first,offset:0,backwards:false,cancelled:never,progress:report)?.targetLine==last+1)
            try file.save(cancelled:never,progress:report)
            let updated = try file.jump(line:last+1,cancelled:never,progress:report)
            try check(updated.targetLine==last+1 && file.indexStatus=="服务器索引已复用" && file.savedDelta?.mode=="updated")
            print("PASS staged edits, global line delta, commit and index invalidation")
            let before = try FileManager.default.attributesOfItem(atPath:url.path)[.modificationDate] as! Date
            let edit = try FileHandle(forWritingTo:url)
            try edit.seek(toOffset:UInt64(head.utf8.count))
            try edit.write(contentsOf:Data("ABC".utf8));try edit.close()
            try FileManager.default.setAttributes([.modificationDate:before],ofItemAtPath:url.path)
            do { _ = try file.jump(line:10,cancelled:never,progress:report);throw KError("stale index used") }
            catch {try check(error.localizedDescription.contains("已移动"))}
            let next = try open()
            _ = try next.window(0)
            _ = try next.jump(line:16,cancelled:never,progress:report)
            try check(next.indexStatus=="服务器索引已保存")
            print("PASS same-length external change with restored modification time")
            let c = SFTPClient(testRoot:root);_ = try c.connect()
            let fallback = try PagedFile(store:Store(c),path:url.path)
            fallback.approveScan = {_ in false}
            do { _ = try fallback.jump(line:last,cancelled:never,progress:report);throw KError("unapproved scan") }
            catch {try check(error.localizedDescription.contains("未传输"))}
            try check(fallback.fetched==0)
            fallback.approveScan = {_ in true}
            try check(try fallback.jump(line:last,cancelled:never,progress:report).targetLine==last)
            print("PASS fallback requires consent and original SFTP remains available")
        }
    }
}
