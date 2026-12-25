import Darwin
import Foundation

@main struct DeltaSaveTest {
    static func verify(_ value:@autoclosure () throws -> Bool, line:Int = #line) throws {
        if try !value() { throw KError("delta check failed at line \(line)") }
    }
    static func exerciseEdits() throws {
        var seed:UInt64 = 789
        func rand(_ n:Int)->Int {
            seed = seed &* 6364136223846793005 &+ 11
            return Int(seed >> 32) % n
        }
        for i in 0..<460 {
            let count = i%3==0 ? 2200 : 80
            let old = Data((0..<rand(count)).map{ _ in UInt8(rand(22)) })
            var edited = old
            for _ in 0...rand(8) {
                let left = rand(edited.count+1)
                let stop = left+rand(min(edited.count-left, i%2==0 ? 6:160)+1)
                edited.replaceSubrange(left..<stop,with:(0..<rand(i%2==0 ? 15:270)).map{_ in UInt8(rand(13))})
            }
            var copy = old
            let edits = ByteDelta.edits(old,edited)
            for e in edits.reversed() {copy.replaceSubrange(e.source,with:edited[e.replacement])}
            try verify(copy==edited)
        }
        print("PASS 460 byte diff round trips, insert, delete, repeats and large paste")
    }
    static func exerciseInPlace(_ root:URL, _ cache:URL) throws {
        let fm = FileManager.default
        let file = root.appendingPathComponent("记录 ' A\u{301}.tsv")
        let normal = URL(fileURLWithPath:"Resources/kite_index.py")
        let progress:(Int64,Int64)->Void = {_,_ in}
        func open(_ source:URL?) throws -> PagedFile {
            let c = SFTPClient(testRoot:root)
            _ = try c.connect()
            if let source { c.enableIndexTest(script:source,cache:cache) }
            let doc = try PagedFile(store:Store(c),path:file.path)
            doc.approveScan = {_ in false}
            return doc
        }
        func statFile() throws -> Darwin.stat {
            var s = Darwin.stat()
            try verify(Darwin.lstat(file.path,&s) == 0)
            return s
        }
        func temporaryFiles() throws -> [String] {
            try fm.contentsOfDirectory(atPath:root.path).filter{$0.hasPrefix(".kitedesk-")}
        }
        var contents = Data(("\u{FEFF}ID\tA\tB\r\n" + String(repeating:"12\t34\t56\r\n",count:300_000)).utf8)
        try contents.write(to:file)
        let before = try statFile()
        let doc = try open(normal)
        let first = try doc.window(0)
        let target = "ID\tA\tB\r\n".utf8.count
        var text = Data(first.text.utf8)
        text[target] = 55
        try doc.stage(first,text:String(decoding:text,as:UTF8.self))
        let read = doc.fetched
        doc.beginCommit = {false}
        do {
            try doc.save(cancelled:{false},progress:progress)
            throw KError("cancel did not stop the write")
        } catch {try verify(doc.dirty && error.localizedDescription.contains("取消"))}
        try verify(try Data(contentsOf:file)==contents && temporaryFiles().isEmpty)
        doc.beginCommit = nil
        try doc.save(cancelled:{false},progress:progress)
        guard let saved = doc.savedDelta else {throw KError("no save receipt")}
        contents[target+3] = 55
        try verify(saved.inplace && saved.uploaded==1 && saved.written==1 && saved.summary.contains("原位写入 1 字节"))
        try verify(saved.journalBytes>0 && saved.journalBytes<4096 && doc.fetched==read)
        try verify(saved.mode=="missing" && saved.scanned==0 && doc.size==before.st_size)
        try verify(try statFile().st_ino==before.st_ino && Data(contentsOf:file)==contents && temporaryFiles().isEmpty)
        print("PASS one digit, pre-commit cancel, same inode, no index build, temporary journal",saved.journalBytes)

        let page = try doc.window(0)
        let last = try doc.jump(line:300_001,cancelled:{false},progress:progress)
        var a = Data(page.text.utf8), b = Data(last.text.utf8)
        a[target+1] = 57
        b[b.count-3] = 48
        try doc.stage(page,text:String(decoding:a,as:UTF8.self))
        try doc.stage(last,text:String(decoding:b,as:UTF8.self))
        try doc.save(cancelled:{false},progress:progress)
        contents[target+4] = 57
        contents[contents.count-3] = 48
        guard let multiple = doc.savedDelta else {throw KError("no multi-edit receipt")}
        try verify(multiple.inplace && multiple.written==2 && multiple.uploaded==2 && multiple.mode=="updated")
        try verify(try statFile().st_ino==before.st_ino && Data(contentsOf:file)==contents && temporaryFiles().isEmpty)
        let reopened = try open(normal)
        let end = try reopened.jump(line:300_001,cancelled:{false},progress:progress)
        try verify(reopened.indexStatus=="服务器索引已复用" && end.text.hasSuffix("12\t34\t50\r\n"))
        print("PASS two distant in-place edits, BOM, CRLF, exact contents and persistent index")

        // Kill only the fixture's isolated Python worker after its first
        // positional write. The production recovery path must run on reopen.
        let interrupted = root.appendingPathComponent("interrupted.py")
        let save = try String(contentsOfFile:"Resources/kite_save.py",encoding:.utf8)
        let trap = """

        original_put = _kd_put
        def _kd_put(fd, pos, data):
            original_put(fd, pos, data)
            os.fsync(fd)
            os._exit(77)

        """
        let script = save + trap + (try String(contentsOf:normal,encoding:.utf8))
        try Data(script.utf8).write(to:interrupted)
        let crash = try open(interrupted)
        let prior = try crash.window(0)
        var patch = Data(prior.text.utf8)
        patch[target] = 49
        try crash.stage(prior,text:String(decoding:patch,as:UTF8.self))
        for _ in 0..<2 {
            do {
                try crash.save(cancelled:{false},progress:progress)
                throw KError("lost commit was replayed")
            } catch {try verify(crash.dirty && error.localizedDescription.contains("禁止重复提交"))}
        }
        try verify(try Data(contentsOf:file) != contents && temporaryFiles().first?.hasSuffix(".undo")==true)
        do {
            _ = try open(nil)
            throw KError("unresolved journal allowed an open")
        } catch { try verify(error.localizedDescription.contains(".undo")) }
        let restored = try open(normal)
        try verify(try restored.recovered && restored.window(0).text==prior.text)
        try verify(try statFile().st_ino==before.st_ino && Data(contentsOf:file)==contents && temporaryFiles().isEmpty)
        print("PASS real worker interruption, no replay, fail-closed without recovery and verified rollback on reopen")

        if ProcessInfo.processInfo.environment["KITE_INPLACE_SPARSE"]=="1" {
            let length:UInt64 = 32 << 30
            let writer = try FileHandle(forWritingTo:file)
            try writer.seek(toOffset:length-UInt64(contents.count))
            try writer.write(contentsOf:contents)
            try writer.close()
            let huge = try open(normal)
            let final = try huge.load(huge.count-1)
            var bytes = Data(final.text.utf8)
            bytes[bytes.count-3] = 56
            let initial = try statFile()
            try huge.stage(final,text:String(decoding:bytes,as:UTF8.self))
            try huge.save(cancelled:{false},progress:progress)
            let after = try statFile()
            try verify(huge.savedDelta?.written==1 && huge.savedDelta?.uploaded==1 && huge.savedDelta?.mode=="missing")
            try verify(after.st_size==Int64(length) && after.st_ino==initial.st_ino && after.st_blocks<=initial.st_blocks+128)
            try verify(try huge.load(huge.count-1).text.hasSuffix("12\t34\t58\r\n") && temporaryFiles().isEmpty)
            print("PASS sparse 32 GiB, saved one digit at offset",length-3,"allocated blocks",initial.st_blocks,after.st_blocks)
        }
    }
    static func main() throws {
        setbuf(stdout,nil)
        try exerciseEdits()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Delta test "+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:root)}
        let cache = root.appendingPathComponent("cache")
        try exerciseInPlace(root,cache)
        let url = root.appendingPathComponent("LOG '测试$.tsv")
        let large = ProcessInfo.processInfo.environment["KITE_DELTA_GB"] == "1"
        let stripe = Data(String(repeating:"条目\t12345\t67890\r\n",count:32768).utf8)
        let repeats = large ? (2<<30)/stripe.count+1 : 7
        let head = "\u{FEFF}sample\tX\tY\r\n"
        try Data(head.utf8).write(to:url)
        let out = try FileHandle(forWritingTo:url)
        try out.seekToEnd()
        for _ in 0..<repeats {try out.write(contentsOf:stripe)}
        try out.write(contentsOf:Data("LAST\t100\t200".utf8))
        try out.close()
        func open()throws -> PagedFile {
            let client = SFTPClient(testRoot:root); _ = try client.connect()
            client.enableIndexTest(script:URL(fileURLWithPath:"Resources/kite_index.py"),cache:cache)
            client.disableCopyDataForTest()
            let doc = try PagedFile(store:Store(client),path:url.path)
            doc.approveScan = {_ in false}
            return doc
        }
        let never = {false}, progress:(Int64,Int64)->Void = {_,_ in}
        let f = try open()
        let initial = try f.window(0), last = repeats*32768+2
        let end = try f.jump(line:last,cancelled:never,progress:progress)
        let oldSize = f.size
        let start = initial.text as NSString
        var data = Data(initial.text.utf8)
        let indices = [head.utf8.count-3+7,head.utf8.count-3+5000*20+10]
        for pos in indices {data[pos]=90}
        data.insert(contentsOf:Data("A\n".utf8),at:head.utf8.count-3+300*20)
        try verify(start.length>10000)
        let text = String(decoding:data,as:UTF8.self)
        try f.stage(initial,text:text)
        try f.stage(end,text:end.text.replacingOccurrences(of:"LAST",with:"LA9T"))
        let n = f.fetched
        if !large {
            var cancel = false
            do {
                try f.save(cancelled:{cancel},progress:{ done,_ in if done>0 {cancel=true} })
                throw KError("cancel failed")
            } catch {try verify(cancel && f.dirty && error.localizedDescription.contains("取消"))}
            try verify(try Data(contentsOf:url).suffix(12)==Data("LAST\t100\t200".utf8))
        }
        try f.save(cancelled:never,progress:progress)
        guard let receipt = f.savedDelta else { throw KError("No receipt") }
        print("PASS server merge, bytes",oldSize,"uploaded",receipt.uploaded,"index mode",receipt.mode,"scanned",receipt.scanned,"SFTP content read during save",f.fetched-n)
        try verify(!receipt.inplace && receipt.uploaded==5 && receipt.mode=="updated" && receipt.scanned<64)
        try verify(f.fetched==n && f.size==oldSize+2)
        let next = try open()
        let firstPage = try next.window(0)
        try verify(firstPage.text.hasPrefix(String(text.prefix(100000))))
        let w = try next.jump(line:last+1,cancelled:never,progress:progress)
        try verify(next.indexStatus=="服务器索引已复用" && w.text.hasSuffix("LA9T\t100\t200"))
        print("PASS reused saved index at line",last+1)
        if !large {
            let opened = try open()
            let p = try opened.window(0)
            let b = String(repeating:"x",count:840_000)
            try opened.stage(p,text:b+p.text)
            try opened.save(cancelled:never,progress:progress)
            try verify(opened.savedDelta?.uploaded==840_000 && opened.savedDelta?.mode=="updated")
            try verify(try Data(contentsOf:url).dropFirst(3).starts(with:b.utf8))
            let other = root.appendingPathComponent("fresh.tsv")
            try FileManager.default.copyItem(at:url,to:other)
            let c = SFTPClient(testRoot:root); _ = try c.connect()
            c.enableIndexTest(script:URL(fileURLWithPath:"Resources/kite_index.py"),cache:cache)
            let unindexed = try PagedFile(store:Store(c),path:other.path)
            let p2 = try unindexed.window(0)
            try unindexed.stage(p2,text:"B"+p2.text)
            try unindexed.save(cancelled:never,progress:progress)
            try verify(unindexed.savedDelta?.mode=="missing" && unindexed.savedDelta?.scanned==0)
            print("PASS large multi-frame change and no forced index creation on save")
        }
    }
}
