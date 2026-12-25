import Foundation
import CryptoKit
import Darwin

#if SFTP_TEST
@main struct PagedFileTest {
    static let fm = FileManager.default
    static let saveProgress: (Int64, Int64) -> Void = { _, _ in }
    static let bom = Data([239,187,191])
    static let row = "entry000004|env=QA\t西区\t0004\t321\r\n"

    static func check(_ ok: @autoclosure () throws -> Bool, _ line: Int = #line) throws {
        guard try ok() else { throw KError("PagedFileTest failed at line \(line)") }
    }
    static func fails(_ run: () throws -> Void, _ line: Int = #line) throws {
        do { try run() } catch { return }
        throw KError("Expected rejection at line \(line)")
    }
    static func roundTrip(_ file: URL, _ store: Store) throws {
        let path = file.path
        let original = bom + Data(("id\tregion\tscore\tcount\r\n" + String(repeating:row,count:120000) + "last\t东区\t047\t3").utf8)
        try original.write(to:file)
        let doc = try PagedFile(store:store,path:path)
        let first = try doc.load(0)
        var prev = first.start
        var rebuilt = bom
        for i in 0..<doc.count {
            let p = try doc.load(i)
            try check(!p.fragment && p.start == prev)
            rebuilt.append(contentsOf:p.text.utf8)
            prev = p.end
        }
        try check(rebuilt == original && prev == doc.size && first.start == 3)
        let middle = try doc.load(doc.count / 2)
        let last = try doc.load(doc.count-1)
        let a = first.text.replacingOccurrences(of:"region",with:"分类名称")
        let b = "改过的记录\t东区\t0009\t01\r\n" + middle.text
        let c = last.text.replacingOccurrences(of:"last\t东区",with:"尾行")
        try doc.stage(first,text:a); try doc.stage(middle,text:b); try doc.stage(last,text:c)
        try check(doc.dirty && doc.firstText == a)
        try check(try doc.load(middle.index).text == b)
        var expected = original
        for (page, changed) in [(last,c),(middle,b),(first,a)] {
            expected.replaceSubrange(Int(page.start)..<Int(page.end),with:changed.utf8)
        }
        var cancel = false
        try fails { try doc.save(cancelled:{cancel},progress:{ n,_ in if n>500000 {cancel = true} }) }
        try check(doc.dirty && cancel)
        try check(try Data(contentsOf:file) == original)
        try check(try !fm.contentsOfDirectory(atPath:file.deletingLastPathComponent().path).contains { $0.hasSuffix(".part") })
        let dest = file.deletingLastPathComponent().appendingPathComponent("saveAs.tsv")
        try doc.saveCopy(to:dest, cancelled:{false}, progress:saveProgress)
        try check(try Data(contentsOf:dest) == expected)
        try fails { try doc.saveCopy(to:dest, cancelled:{false}, progress:saveProgress) }
        try fm.removeItem(at:dest)
        var prevDone:Int64 = -1
        try doc.save(cancelled:{false},progress:{ n,m in precondition(n >= prevDone && n<=m);prevDone=n })
        try check(!doc.dirty && prevDone == Int64(expected.count))
        try check(try Data(contentsOf:file) == expected)
        let again = try doc.load(doc.count-1)
        try check(again.text.contains("尾行") && doc.firstText.hasPrefix("id\t分类名称"))
        try fails {try doc.stage(first,text:"stale")}
        try doc.stage(again,text:"");try doc.stage(again,text:again.text)
        try check(!doc.dirty)
        try doc.stage(again,text:"will conflict")
        let stamp = try fm.attributesOfItem(atPath:path)[.modificationDate]!
        let handle = try FileHandle(forWritingTo:file)
        try handle.seek(toOffset:UInt64(again.start)+5)
        try handle.write(contentsOf:Data([97,98]))
        try handle.close()
        try fm.setAttributes([.modificationDate:stamp],ofItemAtPath:path)
        let external = try Data(contentsOf:file)
        try fails {try doc.save(cancelled:{false},progress:saveProgress)}
        try check(doc.dirty)
        try check(try Data(contentsOf:file) == external)
        print("PASS",store.remote ? "SFTP":"local", "all pages exact, mixed edits, BOM, CRLF, cancel, save-copy, external conflict")
    }

    static func edges(_ url: URL) throws {
        let store = Store()
        let step = 128 * 1024
        for s in [String(repeating:"条目🔹",count:76000),String(repeating:"x",count:step-1)+"\r\n"+String(repeating:"z\n",count:step),
                  String(repeating:"x\n",count:step+1),String(repeating:"A\tB\r",count:step+97),
                  String(repeating:"x\n",count:step+32770),String(repeating:"x\n",count:step+32771),""] {
            let bytes = Data(s.utf8)
            try bytes.write(to:url)
            let file = try PagedFile(store:store,path:url.path)
            var reconstructed = Data()
            for i in 0..<file.count {
                let p = try file.load(i)
                try check(!p.text.isEmpty || bytes.isEmpty)
                if s.contains("🔹") {try check(p.fragment)}
                reconstructed.append(contentsOf:p.text.utf8)
                try file.stage(p,text:p.text)
            }
            try check(!file.dirty && reconstructed == bytes)
        }
        let empty = try PagedFile(store:store,path:url.path)
        try empty.stage(empty.load(0),text:"sample\n")
        try empty.save(cancelled:{false},progress:saveProgress)
        try check(try empty.load(0).text == "sample\n")
        try empty.stage(empty.load(0),text:"")
        try empty.save(cancelled:{false},progress:saveProgress)
        try check(try empty.load(0).text == "")
        print("PASS boundary CRLF, tails, empty files, 4-byte UTF-8 text fragments and no spurious edits")
    }

    // Set KITE_HUGE_TEST=1 to write and replace a real TSV exceeding 2 GiB.
    static func huge(_ file: URL, _ remote: Store) throws {
        var head = "id\tsample\tcount\n", tail = "last\t末尾\t0006"
        let row = "block_0000000001\t分类1\t000045\n"
        let block = Data(String(repeating:row,count:32768).utf8)
        let n = Int((Int64(2) << 30) / Int64(block.count)) + 3
        try Data(head.utf8).write(to:file)
        let h = try FileHandle(forWritingTo:file)
        try h.seekToEnd()
        for _ in 0..<n { try h.write(contentsOf:block) }
        try h.write(contentsOf:Data(tail.utf8));try h.close()
        for store in [remote,Store()] {
            let f = try PagedFile(store:store,path:file.path)
            let start = Date()
            let one = try f.load(0), middle = try f.load(f.count/2), last = try f.load(f.count-1)
            try check(one.text.hasPrefix(head) && middle.text.contains("分类1") && last.text.hasSuffix(tail))
            try check(last.start > Int64(Int32.max) && f.fetched < 900000)
            print("PASS",store.remote ? "SFTP":"local","size",f.size,"pages",f.count,"3 requests fetched",f.fetched,"bytes in",Date().timeIntervalSince(start),"s")

            let newHead = store.remote ? "编号\t记录\t计数\n" : "记录编号\t分类\t数量\n"
            let newTail = store.remote ? "last\t测试完成\t007" : "end\t分类2\t000008"
            try f.stage(one,text:one.text.replacingOccurrences(of:head,with:newHead))
            try f.stage(last,text:last.text.replacingOccurrences(of:tail,with:newTail))
            try f.save(cancelled:{false},progress:saveProgress)
            let read = try FileHandle(forReadingFrom:file)
            try check(try read.read(upToCount:newHead.utf8.count) == Data(newHead.utf8))
            for _ in 0..<n {
                try autoreleasepool {try check(try read.read(upToCount:block.count) == block)}
            }
            try check(try read.read(upToCount:newTail.utf8.count) == Data(newTail.utf8))
            try check(try read.offset() == UInt64(f.size))
            try read.close()
            head = newHead; tail = newTail
            print(store.remote ? "SFTP" : "local", "PASS real 2+ GiB staged save and byte-for-byte comparison of all untouched rows")
        }
    }

    static func main() throws {
        setbuf(stdout, nil)
        let dir = fm.temporaryDirectory.appendingPathComponent("kd-paged-" + UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? fm.removeItem(at:dir)}
        let url = dir.appendingPathComponent("测试 数据.tsv")
        let client = SFTPClient(testRoot:dir)
        _ = try client.connect()
        defer {client.close()}
        let remote = Store(client)
        try edges(url)
        try roundTrip(url,Store())
        try roundTrip(url,remote)
        print("Server-side bytes",client.testServerCopiedBytes)
        if ProcessInfo.processInfo.environment["KITE_HUGE_TEST"] == "1" {
            try huge(url,remote)
        }
        client.disableCopyDataForTest()
        try roundTrip(url,remote)
        try check(client.testStreamedBytes > 0)
    }
}
#endif
