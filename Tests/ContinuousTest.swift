import Foundation
import Darwin

@main struct ContinuousTest {
    static let sample = "条目\t0001\t数据001\r\n"
    static func verify(_ b: @autoclosure () throws -> Bool, line: Int = #line) throws {
        guard try b() else {throw KError("Failed at line \(line)")}
    }
    static func run(_ url: URL, _ store: Store, _ repeatCount: Int) throws {
        let header = "编号\t分类\t数值\r\n"
        let h = try FileHandle(forWritingTo:url)
        try h.truncate(atOffset:0); try h.write(contentsOf:Data(header.utf8))
        let block = Data(String(repeating:sample,count:32768).utf8)
        for _ in 0..<repeatCount {try h.write(contentsOf:block)}
        let tail = "最后一个记录🔹\txyz"
        try h.write(contentsOf:Data(tail.utf8));try h.close()
        let file = try PagedFile(store:store,path:url.path)
        let initial = try file.window(0)
        try verify(file.fetched < 550_000 && file.totalLines == nil && initial.firstLine == 1)
        let second = try file.window(2)
        try verify(second.firstLine == 2 + (Int(second.start)-header.utf8.count)/sample.utf8.count)
        try verify(second.start < initial.end && second.firstLine < initial.lineCount)
        var stopped = false
        do {
            _ = try file.jump(line:repeatCount*32768+2,cancelled:{stopped},progress:{_,_ in stopped=true})
            throw KError("Cancellation ignored")
        } catch {try verify(stopped && error.localizedDescription.contains("取消"))}
        let began = Date()
        let last = try file.jump(line:repeatCount*32768+2,cancelled:{false},progress:{_,_ in})
        try verify(last.targetLine == repeatCount*32768+2 && file.totalLines == last.targetLine)
        try verify((last.text as NSString).substring(from:last.match!.location)==tail)
        print("PASS exact line jump",file.size,last.targetLine,"elapsed",Date().timeIntervalSince(began))
        let target = try file.search("记录🔹",from:initial,offset:0,backwards:false,cancelled:{false},progress:{_,_ in})!
        try verify((target.text as NSString).substring(with:target.match!)=="记录🔹" && target.targetLine == last.targetLine)
        let prev = try file.search("分类",from:target,offset:target.match!.location,backwards:true,cancelled:{false},progress:{_,_ in})!
        try verify(prev.targetLine == 1 && (prev.text as NSString).substring(with:prev.match!)=="分类")
        let updated = "NEW\t行\r\n" + initial.text
        try file.stage(initial,text:updated)
        let edited = try file.search("NEW",from:target,offset:0,backwards:true,cancelled:{false},progress:{_,_ in})!
        try verify(edited.targetLine==1 && edited.text.hasPrefix("NEW"))
        let shifted = try file.jump(line:last.targetLine+1,cancelled:{false},progress:{_,_ in})
        try verify((shifted.text as NSString).substring(from:shifted.match!.location)==tail)
        if repeatCount <= 100 {
            let middle = try file.window(3)
            let before = try Data(contentsOf:url)
            let midText = "追加一条\r\n" + middle.text
            try file.stage(middle,text:midText)
            let crossed = try file.search("数据001\r\n追加一条",from:initial,offset:0,backwards:false,cancelled:{false},progress:{_,_ in})
            try verify(crossed != nil)
            let found = try file.window(2)
            let range = (found.text as NSString).range(of:"数据001\r\n追加一条")
            try verify(range.location != NSNotFound)
            for back in [false,true] {
                let hit = try file.search("数据001\r\n追加一条",from:found,offset:range.location+7,backwards:back,cancelled:{false},progress:{_,_ in})
                try verify(hit != nil && (hit!.text as NSString).substring(with:hit!.match!) == "数据001\r\n追加一条")
            }
            let w = try file.window(2)
            let incoming = w.text.replacingOccurrences(of:"追加一条",with:"修改")
            try file.stage(w,text:incoming)
            try file.save(cancelled:{false},progress:{_,_ in})
            var expected = before
            expected.insert(contentsOf:"修改\r\n".utf8,at:Int(middle.start))
            expected.insert(contentsOf:"NEW\t行\r\n".utf8,at:0)
            try verify(try Data(contentsOf:url)==expected)
        }
        print("PASS",store.remote ? "SFTP" : "local","overlap, staged insertions, cancellation, whole-file forward/backward search")
    }
    static func main() throws {
        setbuf(stdout,nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:root)}
        let url = root.appendingPathComponent("test.tsv")
        try Data().write(to:url)
        let client = SFTPClient(testRoot:root)
        _ = try client.connect()
        defer {client.close()}
        try run(url,Store(),6)
        try run(url,Store(client),6)
        if ProcessInfo.processInfo.environment["KITE_BIG_SCAN"] == "1" {
            try run(url,Store(),Int((Int64(2)<<30) / Int64(sample.utf8.count*32768)) + 3)
        }
    }
}
