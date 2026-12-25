import AppKit
import Darwin
import PDFKit

private final class Figure: NSView {
    override var isFlipped: Bool { true }
    var page = 0
    override func draw(_ d: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        let dark = NSColor(kd: 0x202936), dim = NSColor(kd: 0x738096)
        let a = NSColor(kd: 0x1A817A), b = NSColor(kd: 0x7960B0)
        func title(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: NSColor, bold: Bool = false) {
            (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
                .font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular), .foregroundColor: color
            ])
        }
        title("SERVICE LOG     /     ILLUSTRATIVE DATA", 40, 30, 11, a, bold: true)
        title("Fig. 0\(page + 1)", 693, 29, 13, dim, bold: true)
        title(page == 0 ? "Response times for web requests" : "Latency for background jobs", 40, 55, 26, dark, bold: true)
        title("Mean response times per minute", 40, 96, 15, dim)
        title("●  Server A", 546, 99, 13, a, bold: true)
        title("●  Server B", 657, 99, 13, b, bold: true)
        for k in 0...4 {
            let y = CGFloat(336 - 47 * k)
            title("\(k * 10) ms", 39, y-8, 12.5, dim)
            NSColor(kd: 0xDDE1E8).setFill(); NSRect(x: 79, y: y, width: 665, height: 0.8).fill()
        }
        for i in 0...6 { title("\(i * 100)", CGFloat(73 + i * 109), 347, 13, dim) }
        title("Time (min)", 366, 381, 13, dark)
        for s in 0...1 {
            let curve = NSBezierPath()
            curve.lineJoinStyle = .round
            curve.lineWidth = 2.5
            let color = s == 0 ? a : b
            let base = Double(200 + 70 * s)
            for i in 0...60 {
                let x = 80 + Double(i) * 11
                var v = sin(Double(i) * 0.84 + Double(s)) * 12 + sin(Double(i) * 2.238) * 6
                v += sin(Double(i) / 3.8) * 13
                if s == 0 && (24...32).contains(i) { v += 71 }
                if s == 1 && (41...49).contains(i) { v -= 39 }
                let p = NSPoint(x: x, y: base + v)
                if i == 0 { curve.move(to: p) } else { curve.line(to: p) }
                if i % 4 == 0 {
                    color.setFill()
                    NSBezierPath(ovalIn: NSRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)).fill()
                }
            }
            color.setStroke(); curve.stroke()
        }
    }
}

@main struct PreviewTest {
    @MainActor static func main() throws {
        setbuf(stdout, nil)
        alarm(90)
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let root = kdFM.temporaryDirectory.appendingPathComponent("Preview-" + UUID().uuidString)
        PreviewSource.testCacheDirectory = root.appendingPathComponent("Cache")
        let local = root.appendingPathComponent("Local")
        let remote = root.appendingPathComponent("Results")
        defer { try? kdFM.removeItem(at: root) }
        for folder in [local, remote] { try kdFM.createDirectory(at: folder, withIntermediateDirectories: true) }
        let figure = Figure(frame: CGRect(x: 0, y: 0, width: 785, height: 420))
        let document = PDFDocument()
        for i in 0...1 {
            figure.page = i
            let data = figure.dataWithPDF(inside: figure.bounds)
            guard let page = PDFDocument(data: data)?.page(at: 0) else { throw KError("Missing PDF fixture") }
            document.insert(page, at: i)
        }
        let pdfBytes = document.dataRepresentation()!
        let raw = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4200, pixelsHigh: 2000,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        raw.size = figure.bounds.size
        figure.cacheDisplay(in: figure.bounds, to: raw)
        let png = raw.representation(using: .png, properties: [:])!
        let jpg = raw.representation(using: .jpeg, properties: [.compressionFactor: 0.85])!
        let svg = Data(#"""
        <svg width="1000" height="700" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">
            <defs><rect id="a" x="50" y="85" width="875" height="370" fill="#309776"/></defs>
            <use xlink:href="#a"/>
            <circle fill="#593a77" cx="600" cy="170" r="135"/>
        </svg>
        """#.utf8)
        let files = ["Service.pdf": pdfBytes, "Icons.svg": svg, "Tiles.PNG": png, "Photo.jpg": jpg,
                     "summary.tsv": Data("service\tvalue\nA\t4\n".utf8)]
        for (name, data) in files {
            try data.write(to: local.appendingPathComponent(name))
            try data.write(to: remote.appendingPathComponent(name))
        }
        let desk = Desk(size: NSSize(width: 1280, height: 806), testing: true)
        defer { desk.finish() }
        desk.installMenu()
        desk.terminalShown = false
        desk.rightWidth = 295
        desk.chatProportion = 0.28
        desk.openFolder(local.path, reveal: true)
        if let icon = NSImage(contentsOfFile: "Resources/AppIcon.icns") { desk.brand.image = icon }
        let seed = SSHProfile(name: "Gateway", host: "192.0.2.1", user: "demo", port: 22, identity: "", folder: "~",
                              nodes: [SSHNode(name: "node02", host: "node02", nestedSSH: true)])
        desk.makeFileStore = { _ in Store(SFTPClient(testRoot: remote), title: "node02") }
        desk.connect(seed.forNode(seed.nodes[0]))
        func wait(_ what: String, until flag: () -> Bool) throws {
            let end = Date().addingTimeInterval(10)
            while !flag() && Date() < end {
                desk.root.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.025))
            }
            if !flag() {
                throw KError("Timeout: " + what + ", " + (desk.tabs.current?.preview?.problem ?? "no preview error"))
            }
            desk.root.layoutSubtreeIfNeeded()
            print("PASS", what)
        }
        try wait("local and SFTP browsers") {
            [desk.project,desk.left,desk.remoteTree,desk.right].allSatisfy { $0.rows.contains { $0.node.name == "Service.pdf" } }
        }
        func open(_ list: Browser, _ name: String) throws -> Buffer {
            let row = list.rows.firstIndex { $0.node.name == name }!
            list.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            guard let action = list.table.doubleAction, list.table.sendAction(action, to: list.table.target)
            else { throw KError("Missing double-click") }
            try wait((list.store!.remote ? "remote " : "local ") + name + " double-click") {
                guard let tab = desk.tabs.current, tab.title == name, tab.store === list.store else { return false }
                return tab.preview?.ready ?? true
            }
            precondition(!desk.transferShown && !desk.aiShown)
            return desk.tabs.current!
        }
        func footprint() -> UInt64 {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let status = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return status == KERN_SUCCESS ? info.phys_footprint : 0
        }
        let text = try open(desk.project, "summary.tsv")
        precondition(text.preview == nil && text.editor.text.contains("A\t4"))
        let svgTab = try open(desk.project, "Icons.svg")
        precondition(svgTab.preview?.canvas.image?.vector != nil)
        let pngTab = try open(desk.remoteTree, "Tiles.PNG")
        precondition(svgTab.preview?.ready == false)
        let pixels = pngTab.preview!.canvas.image!.pixels!
        precondition(pixels.width == 4200 && pixels.height == 2000)
        let view = pngTab.preview!, old = view.frame
        view.setFrameSize(NSSize(width: 480, height: 360));view.layoutSubtreeIfNeeded()
        let small = view.canvas.scale
        view.setFrameSize(NSSize(width: 945, height: 600));view.layoutSubtreeIfNeeded()
        precondition(view.canvas.scale > small && view.canvas.image?.pixels === pixels)
        view.frame = old
        print("PASS native resolution preserved through resize", pixels.width, pixels.height)
        let report = try open(desk.remoteTree, "Service.pdf")
        let preview = report.preview!, cache = report.preview!.file!
        precondition(!desk.tabs.saveButton.isEnabled && !report.dirty)
        precondition(preview.pdf?.pageCount == 2 && cache.path != report.path)
        precondition(kdFM.contents(atPath: cache.path) == pdfBytes)
        if CommandLine.arguments.count > 1 {
            desk.notice?.cancel()
            desk.notice = nil
            desk.crumb.textColor = Ink.dim
            desk.syncEditor()
            desk.arrange()
            desk.root.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.45))
            desk.root.layoutSubtreeIfNeeded()
            let view = desk.root
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        preview.step(1)
        precondition(preview.pageIndex == 1)
        preview.step(-1)
        preview.showFind()
        preview.query.stringValue = "Latency"
        preview.search()
        try wait("PDF selected text search across pages") {
            preview.pageIndex == 1 && preview.canvas.selection?.string?.lowercased().contains("latency") == true
        }
        preview.rotate()
        preview.zoom(1.25)
        let zoom = preview.canvas.scale
        let angle = preview.canvas.angle
        precondition(angle == 90 && !preview.fitting)
        let duplicate = try open(desk.project, "Service.pdf")
        precondition(duplicate !== report && !preview.ready && preview.pdf == nil)
        precondition(duplicate.sourceLabel != nil && report.sourceLabel != nil)
        let again = try open(desk.remoteTree, "Service.pdf")
        precondition(again === report && preview.file == cache)
        precondition(preview.pageIndex == 1 && preview.canvas.angle == angle)
        precondition(abs(preview.canvas.scale - zoom) < 0.001)
        print("PASS reused tab, same-name isolation, rotation, page and zoom restoration")
        preview.fitPage()
        desk.showTransfer()
        precondition(!preview.ready)
        _ = try open(desk.left, "Photo.jpg")
        desk.showTransfer()
        _ = try open(desk.right, "Photo.jpg")
        _ = try open(desk.remoteTree, "Icons.svg")
        let image = try open(desk.project, "Tiles.PNG").preview!
        let initial = image.canvas.scale
        image.zoom(1.25)
        image.rotate()
        precondition(image.canvas.angle == 90 && image.canvas.scale > initial)
        image.zoom(1000)
        precondition(image.extent.H > 10_000 && image.canvas.H <= image.scroll.H && image.canvas.W <= image.scroll.W)
        image.scroll.contentView.scroll(to: NSPoint(x: 5320, y: 6200))
        precondition(image.canvas.frame.origin == image.scroll.contentView.bounds.origin)
        image.fitPage()
        precondition(image.fitting && image.extent.frame.size.height <= image.scroll.H + 1)
        print("PASS zoomed image and PDF backing bounded to viewport")
        precondition(desk.disconnect())
        precondition(!kdFM.fileExists(atPath: cache.path))
        precondition(desk.tabs.buffers.allSatisfy { !$0.store.remote })
        for item in desk.tabs.buffers { desk.tabs.close(item) }
        precondition(kdFM.contents(atPath: local.appendingPathComponent("Service.pdf").path) == pdfBytes)
        print("PASS remote cleanup, read-only original, image zoom and rotation")
        // Twelve simultaneous 4200 × 2000 tabs would retain 384 MiB of pixel
        // buffers alone if decoded eagerly. Measure the warm incremental cost.
        let before = footprint()
        for i in 0..<12 {
            try autoreleasepool {
                let file = local.appendingPathComponent("chart-\(i).png")
                try png.write(to: file)
                desk.tabs.open(file.path, store: desk.local)
                try wait("preview memory sample \(i+1)") { desk.tabs.current?.preview?.ready == true }
                precondition(desk.tabs.buffers.compactMap { $0.preview?.canvas.image }.count == 1)
            }
        }
        let after = footprint()
        print("PASS one decoded bitmap for 12 tabs, measured footprint delta", Int64(after)-Int64(before), "bytes")
        for item in desk.tabs.buffers { desk.tabs.close(item) }
        let invalid = local.appendingPathComponent("external.svg")
        try Data(#"<svg xmlns="http://www.w3.org/2000/svg"><image href="https://example.invalid/plot.png"/></svg>"#.utf8).write(to: invalid)
        desk.tabs.open(invalid.path, store: desk.local)
        try wait("SVG with external content refused") { desk.tabs.current?.preview?.problem != nil }
        desk.tabs.close(desk.tabs.current!)
        precondition(desk.tabs.buffers.isEmpty)
        print("PASS read-only preview and text coexistence")
    }
}
