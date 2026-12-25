import AppKit

@MainActor func verifyFreeLayout(_ desk: Desk) throws {
    let surface = desk.surface
    let mode = desk.bottom.mode
    let visibility = (desk.navShown, desk.sidebarShown, desk.terminalShown)
    let widths = (desk.navWidth, desk.rightWidth)
    let splits = (desk.bottomHeight, desk.chatProportion, desk.bottom.ratio)
    let responder = desk.window.firstResponder
    defer {
        (desk.navShown, desk.sidebarShown, desk.terminalShown) = visibility
        (desk.navWidth, desk.rightWidth) = widths
        (desk.bottomHeight, desk.chatProportion, desk.bottom.ratio) = splits
        desk.bottom.needsLayout = true
        desk.bottom.select(mode)
        switch surface {
        case .editor: desk.showEditor()
        case .assistant: desk.showChat()
        case .transfer: desk.showTransfer(mode: mode)
        }
        desk.root.layoutSubtreeIfNeeded()
        desk.window.makeFirstResponder(responder)
    }

    desk.navShown = true
    desk.sidebarShown = true
    desk.terminalShown = true
    desk.showTransfer()
    let transfer = desk.bottom
    let handles = [desk.sepLeft, desk.sepAI, desk.sepChat, desk.sepBottom, transfer.divider]
    let panes: [NSView] = [
        desk.nav, desk.project, desk.tabs, desk.ai, desk.ai.indexView, desk.remotePanel, desk.remoteTree,
        transfer, transfer.left, transfer.right, desk.left, desk.right, transfer.grid, transfer.terminal,
    ]
    func layout() throws {
        desk.root.layoutSubtreeIfNeeded()
        for pane in panes {
            let size = pane.frame.size
            guard [size.width, size.height, pane.W, pane.H].allSatisfy({ $0.isFinite && $0 >= 0 })
            else { throw KError("Invalid pane geometry for \(type(of: pane)): \(pane.frame)") }
        }
    }
    func reset() throws {
        for handle in handles { handle.resetSize?() }
        try layout()
    }
    func reachable(_ handle: Handle) -> Bool {
        // Adjacent handles can share pixels at the edge. Try the center first,
        // then the remaining strip within the handle's physical hit area.
        let width = handle.vertical ? handle.W : handle.H
        let probes = [width / 2] + (0..<Int(width)).map { CGFloat($0) + 0.5 }
        return probes.contains { offset in
            let p = handle.vertical ? NSPoint(x: offset, y: handle.H / 2) : NSPoint(x: handle.W / 2, y: offset)
            return desk.root.hitTest(handle.convert(p, to: desk.root.superview)) === handle
        }
    }
    let cases: [(Handle, NSView, CGFloat, String)] = [
        (desk.sepLeft, desk.nav, -1, "local sidebar"),
        (desk.sepLeft, transfer, 1, "center from left"),
        (desk.sepAI, desk.remotePanel, 1, "remote sidebar"),
        (desk.sepAI, transfer, -1, "center from right"),
        (desk.sepChat, desk.ai.indexView, -1, "AI list"),
        (desk.sepChat, desk.remotePanel, 1, "remote tree"),
        (desk.sepBottom, transfer.terminal, 1, "terminal"),
        (desk.sepBottom, transfer, -1, "workspace"),
        (transfer.divider, transfer.left, -1, "local transfer"),
        (transfer.divider, transfer.right, 1, "remote transfer"),
    ]
    for (handle, pane, direction, name) in cases {
        try reset()
        func size() -> CGFloat { handle.vertical ? pane.W : pane.H }
        func position() -> CGFloat { handle.vertical ? handle.frame.midX : handle.frame.midY }
        let home = position()
        let distance = direction * max(desk.root.W, desk.root.H) * 2
        handle.move?(distance)
        try layout()
        let edge = size()
        guard edge <= 8, reachable(handle) else {
            throw KError("Cannot collapse and grab \(name): size \(edge), handle \(handle.frame)")
        }
        handle.move?(-direction * 44)
        try layout()
        guard size() >= edge + 32, !pane.isHiddenOrHasHiddenAncestor else {
            throw KError("Cannot drag \(name) back from the edge")
        }
        handle.move?(distance)
        try layout()
        guard abs(size() - edge) <= 1 else { throw KError("Inconsistent edge for \(name)") }
        handle.resetSize?()
        try layout()
        guard abs(position() - home) <= 1, size() > 8 else { throw KError("Cannot reset \(name)") }
    }
    print("PASS all five splitters collapse, remain reachable, drag back and reset in both directions")

    for surface in [Desk.Surface.editor, .assistant, .transfer] {
        try reset()
        let pane: NSView
        switch surface {
        case .editor:
            desk.showEditor()
            pane = desk.tabs
        case .assistant:
            desk.showChat()
            pane = desk.ai
        case .transfer:
            desk.showTransfer()
            pane = transfer
        }
        try layout()
        desk.sepLeft.move?(pane.W - 6)
        try layout()
        desk.sepBottom.move?(6 - pane.H)
        try layout()
        guard pane.W <= 8, pane.H <= 8 else { throw KError("Minimum size still imposed on \(surface)") }
        if desk.transferShown {
            for tab in [1, 2, 0] {
                transfer.select(tab)
                try layout()
            }
        }
        try reset()
        guard pane.W > 8, pane.H > 8 else { throw KError("Cannot restore \(surface)") }
    }
    print("PASS tiny editor, AI, transfer, queue and log layouts")
}
