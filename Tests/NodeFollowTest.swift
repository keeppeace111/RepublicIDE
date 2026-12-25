import AppKit
import Darwin

@MainActor func verifyIndependentConnections(_ tmp: URL, preview: URL? = nil) throws {
    // The local browser shortens /private/var to /var. The fixture SSH server
    // returns POSIX paths. Compare their physical locations on this test machine.
    func canonical(_ path: String) -> String? {
        guard let bytes = Darwin.realpath(path, nil) else { return nil }
        defer { free(bytes) }
        return String(cString: bytes)
    }
    guard let base = canonical(tmp.path) else { throw KError("Cannot resolve temporary directory") }
    let root = URL(fileURLWithPath: base).appendingPathComponent("terminal-follow")
    let local = root.appendingPathComponent("ExampleProject")
    let first = root.appendingPathComponent("node01")
    let second = root.appendingPathComponent("node02")
    let tree = first.appendingPathComponent("source")
    let transfer = first.appendingPathComponent("inbox")
    let other = second.appendingPathComponent("results")
    for dir in [local, tree, transfer, other] {
        try kdFM.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    let note = tree.appendingPathComponent("note.txt")
    try Data("original".utf8).write(to: note)
    let upload = Data("service,requests\nWeb,3\nAPI,5\n".utf8)
    try upload.write(to: local.appendingPathComponent("traffic.csv"))
    if preview != nil { try makePreviewData(local, second, other) }

    let nodes = ["node01", "node02", "node03", "node04", "node05"].map { SSHNode(name: $0, host: $0, nestedSSH: true) }
    for node in nodes.dropFirst(2) {
        try kdFM.createDirectory(at: root.appendingPathComponent(node.host), withIntermediateDirectories: true)
    }
    let gateway = SSHProfile(
        name: "Gateway", host: "192.0.2.10", user: "demo", port: 22, identity: "", folder: "~", nodes: nodes)
    let node01 = gateway.forNode(nodes[0])
    let node02 = gateway.forNode(nodes[1])
    // Keep a custom model or service name out of exported screenshots.
    let desk: Desk
    if preview != nil && KitAIProfiles().selected.vendor != .codex {
        let defaults = UserDefaults.standard
        let key = "KiteDesk.AI.selected.v1"
        let prior = defaults.object(forKey: key)
        defer { defaults.set(prior, forKey: key) }
        defaults.set(KitAIVendor.codex.rawValue, forKey: key)
        desk = Desk(testing: true)
    } else {
        desk = Desk(testing: true)
    }
    defer { desk.finish() }
    let panel = desk.bottom.terminal
    desk.profiles = [gateway]
    desk.confirmDirectoryChange = { _, _, _ in true }
    desk.bottom.queue.storageRoot = root.appendingPathComponent("jobs")
    var attempts = [String]()
    desk.makeFileStore = { site in
        precondition(site.viaGateway && !site.isLoginOnly)
        let fail = site.host == "node03" && !attempts.contains(site.host)
        attempts.append(site.host)
        if fail { return Store(title: site.host) }
        return Store(SFTPClient(testRoot: root.appendingPathComponent(site.host)), title: site.host)
    }
    func wait(_ name: String, _ ready: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(8)
        while !ready() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        guard ready() else {
            throw KError("Timeout " + name + " " + desk.bottom.messages.prefix(3).joined(separator: " / "))
        }
        precondition(canonical(desk.project.folder) == local.path && canonical(desk.left.folder) == local.path)
        print("PASS", name)
    }
    func showing(_ site: SSHProfile, _ sidebar: URL, _ target: URL) -> Bool {
        guard let fs = desk.remote, desk.connecting == nil, desk.activeProfile == site else { return false }
        return desk.remoteTree.store === fs && desk.right.store === fs
            && !desk.remoteTree.isLoading && !desk.right.isLoading
            && canonical(desk.remoteTree.folder) == sidebar.path && canonical(desk.right.folder) == target.path
            && desk.remotePanel.title.text.contains(site.host) && desk.bottom.right.path.text.hasPrefix(site.host)
            && desk.topServer.text == site.host
    }
    func cleared() -> Bool {
        desk.connecting == nil && desk.remote == nil && desk.activeProfile == nil
            && [desk.right, desk.remoteTree].allSatisfy { $0.store == nil && $0.folder.isEmpty && $0.rows.isEmpty }
    }

    desk.openFolder(local.path, reveal: false)
    try wait("local panes ready") {
        [desk.left, desk.project].allSatisfy { browser in browser.rows.contains { $0.node.name == "traffic.csv" } }
    }
    let source = desk.left.rows.first { $0.node.name == "traffic.csv" }!.node
    try panel.openFixture(in: first.path, site: node01)
    let a = panel.selected!
    precondition(attempts.isEmpty && cleared())
    print("PASS opening a terminal starts no automatic SFTP authentication")
    desk.connect(node01)
    try wait("explicit file connection on node01") { showing(node01, first, first) }
    precondition(!desk.transferShown)
    desk.showTransfer()
    desk.remoteTree.navigate(tree.path)
    desk.right.navigate(transfer.path)
    try wait("independent sidebar and transfer paths") { showing(node01, tree, transfer) }
    let original = desk.remote!
    guard let fetchDirectory = desk.ai.onRemoteDirectory else { throw KError("Missing remote listing callback") }
    do {
        let extra = tree.appendingPathComponent("记录 \"A\".tsv")
        let hidden = tree.appendingPathComponent(".private")
        let link = tree.appendingPathComponent("alias")
        let nested = tree.appendingPathComponent("children")
        defer { for url in [extra, hidden, link, nested] { try? kdFM.removeItem(at: url) } }
        try Data("private bytes".utf8).write(to: extra)
        try Data("hidden data".utf8).write(to: hidden)
        try kdFM.createSymbolicLink(at: link, withDestinationURL: transfer)
        try kdFM.createDirectory(at: nested, withIntermediateDirectories: false)
        try Data().write(to: nested.appendingPathComponent("nested-secret"))
        var snapshot: Result<String, Error>?
        fetchDirectory { precondition(Thread.isMainThread); snapshot = $0 }
        try wait("AI attachment reads the live sidebar directory only") { snapshot != nil }
        let text = try snapshot!.get()
        let payload = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
        let rows = payload["entries"] as! [[String: Any]]
        precondition(rows.count == 4 && payload["truncated"] as? Bool == false)
        let row = rows.first { $0["name"] as? String == extra.lastPathComponent }
        precondition(row?["sizeBytes"] as? Int == 13 && row?["modifiedUTC"] is String)
        precondition(rows.contains { $0["type"] as? String == "symlink" })
        for secret in [".private", "private bytes", "original", "nested-secret", "inbox", base, node01.host] {
            precondition(!text.contains(secret))
        }
        let filtered = try remoteDirectorySnapshot([Node("/x/Item.tsv"), Node("/x/.item.txt"), Node("/x/Other")], matching: "item")
        precondition(filtered.contains("Item.tsv") && !filtered.contains(".item.txt") && !filtered.contains("Other"))
        let long = try remoteDirectorySnapshot((0..<1000).map { Node("/private/记录-\($0).tsv", size: Int64($0)) })
        let clipped = try JSONSerialization.jsonObject(with: Data(long.utf8)) as! [String: Any]
        precondition(long.utf8.count <= 32768 && clipped["truncated"] as? Bool == true)
    }
    var stale: Result<String, Error>?
    fetchDirectory { stale = $0 }
    desk.remoteTree.refresh()
    try wait("AI directory request rejects navigation during a read") { stale != nil && showing(node01, tree, transfer) }
    if case .success = stale! { throw KError("Stale directory snapshot") }
    desk.showEditor()
    guard let remoteNote = desk.remoteTree.rows.first(where: { $0.node.name == note.lastPathComponent }) else {
        throw KError("Missing remote note")
    }
    desk.root.layoutSubtreeIfNeeded()
    let file = remoteNote.node
    guard let modified = file.modified else { throw KError("Missing SFTP modification time") }
    precondition(file.size == 8 && ListingDetails.size(file) == "8 B")
    let date = ListingDetails.date(file)
    precondition(date.count == 16 && date.contains(":") && date == ListingDetails.stamp.string(from: modified))
    precondition(desk.remoteTree.table.rowHeight == 26 && !desk.remotePanel.headings.isHidden)
    precondition(!desk.project.showDetails && desk.right.showDetails)
    let originalWidth = desk.remotePanel.W
    desk.sepAI.move?(-156)
    desk.root.layoutSubtreeIfNeeded()
    precondition(!desk.remotePanel.headings.isHidden)
    precondition(desk.remoteTree.table.rowHeight == 26)
    desk.sepAI.move?(desk.remotePanel.W - originalWidth)
    desk.root.layoutSubtreeIfNeeded()
    precondition(ListingDetails.size(Node("/folder", true)).isEmpty)
    precondition(ListingDetails(width: 280).compact && !ListingDetails(width: 460).compact)
    print("PASS remote file size and timestamp in compact and wide single-line layouts")
    desk.tabs.open(remoteNote.node.path, store: original)
    try wait("open on node01") { desk.tabs.current?.store === original }
    let edit = desk.tabs.current!
    edit.editor.selectedRange = NSRange(location: 0, length: 0)
    edit.editor.insertSnippet("edited ")
    precondition(edit.dirty)

    desk.showTransfer()
    try panel.openFixture(in: second.path, site: node02)
    let b = panel.selected!
    try wait("terminal on node02 keeps both file panes and dirty editor on node01") {
        panel.selected === b && showing(node01, tree, transfer)
    }
    precondition(desk.tabs.buffers.contains { $0 === edit } && edit.dirty && edit.store === original)
    desk.tabs.save(edit)
    try wait("save on node01 while using the node02 terminal") {
        !edit.saving && !edit.dirty && showing(node01, tree, transfer)
    }
    let saved = try Data(contentsOf: note)
    precondition(saved == Data("edited original".utf8))
    guard desk.send(desk.left, [source]), let job = desk.bottom.queue.jobs.last else {
        throw KError("Could not queue upload on node01")
    }
    panel.switchTo(a)
    panel.switchTo(b)
    try panel.openFixture(in: root.path, site: gateway)
    try wait("switching between terminal nodes and Gateway leaves queue intact") {
        job.state == .done && showing(node01, tree, transfer) && desk.bottom.queue.jobs.last === job
    }
    let received = try Data(contentsOf: transfer.appendingPathComponent(source.name))
    precondition(received == upload && attempts == ["node01"])
    panel.close(panel.selected!, withoutPrompt: true)
    precondition(panel.selected === b && desk.remote === original)
    desk.connect(gateway)
    precondition(attempts == ["node01"] && desk.remote === original)
    desk.connect(node02)
    panel.switchTo(a)
    try wait("an in-flight manual connection survives terminal selection") {
        showing(node02, second, second) && panel.selected === a
    }
    desk.right.navigate(other.path)
    try wait("node02 transfer directory") { showing(node02, second, other) }
    panel.switchTo(b)
    if let preview {
        desk.remoteTree.navigate(other.path)
        try wait("preview remote results") { showing(node02, other, other) }
        panel.switchTo(a)
        try wait("preview shell ready") { a.screen.plainText.contains("test $") }
        a.screen.insertText("ls inbox\r")
        try wait("preview shell listing") { a.screen.plainText.contains("traffic.csv") }
        a.screen.insertText("cat inbox/traffic.csv\r")
        try wait("preview independent terminal on node01 and files on node02") {
            a.screen.plainText.contains("API,5") && panel.selected === a && showing(node02, other, other)
        }
        try savePreview(desk, to: preview)
        panel.switchTo(b)
        desk.remoteTree.navigate(second.path)
        try wait("restore node02 sidebar root") { showing(node02, second, other) }
    }
    a.tab.fired()
    precondition(panel.selected === a && showing(node02, second, other))
    for _ in 0..<4 {
        panel.switchTo(b)
        panel.switchTo(a)
    }
    precondition(attempts == ["node01", "node02"] && showing(node02, second, other))
    let node03 = gateway.forNode(nodes[2])
    try panel.openFixture(in: root.appendingPathComponent("node03").path, site: node03)
    precondition(attempts.count == 2)
    desk.connect(node03)
    try wait("failed manual switch preserves the file connection") { showing(node02, second, other) }
    precondition(desk.disconnect())
    panel.switchTo(b)
    precondition(cleared() && attempts == ["node01", "node02", "node03"])
    print("PASS repeated terminal changes never start, replace or cancel SFTP")
}

private func makePreviewData(_ local: URL, _ remote: URL, _ results: URL) throws {
    for dir in [local, remote] {
        for name in ["data", "scripts", "config"] {
            try kdFM.createDirectory(at: dir.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data("# Service log\n".utf8).write(to: dir.appendingPathComponent("README.md"))
        try Data("#!/bin/sh\npython3 scripts/summary.py\n".utf8).write(to: dir.appendingPathComponent("run.sh"))
    }
    try kdFM.createDirectory(at: results.appendingPathComponent("plots"), withIntermediateDirectories: true)
    let files = [
        "summary.tsv": "Service\tRequests\tMean\nWeb\t3\t5.16\nAPI\t5\t5.82\n",
        "metrics.csv": "service,min,max\nWeb,4.9,5.4\nAPI,5.2,6.1\n",
        "run.log": "Loaded 8 requests.\nWrote summary.tsv\n",
        "parameters.json": "{\"threshold\": 3.0}\n",
        "notes.md": "# Results\nTwo services, eight requests.\n",
    ]
    for (name, text) in files { try Data(text.utf8).write(to: results.appendingPathComponent(name)) }
}

@MainActor private func savePreview(_ desk: Desk, to url: URL) throws {
    if let icon = NSImage(contentsOfFile: "Resources/AppIcon.icns") { desk.brand.image = icon }
    // Let the status bar show its standard route instead of temporary absolute paths.
    desk.notice?.cancel()
    desk.notice = nil
    desk.crumb.textColor = Ink.dim
    desk.arrange()
    let view = desk.root
    view.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    view.layoutSubtreeIfNeeded()
    guard
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(view.W) * 2, pixelsHigh: Int(view.H) * 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { throw KError("Cannot allocate terminal preview") }
    bitmap.size = view.bounds.size
    view.cacheDisplay(in: view.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw KError("Cannot encode preview")
    }
    try png.write(to: url)
}
