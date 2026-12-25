import AppKit

extension Desk {
    func typeSettings() {
        let list = NSView(frame:NSRect(x:0,y:0,width:340,height:193))
        let panel = NSAlert()
        panel.messageText = "字体大小与颜色"
        panel.informativeText = "可分别设置深浅主题的正文颜色。语法高亮和终端 ANSI 颜色仍按原规则显示。"
        let before = DeskType.current
        func row(_ title: String, _ control: NSView, _ i: Int) {
            let y = 158 - 37 * i
            let name = label(title,13)
            name.frame = NSRect(x:2,y:y+4,width:171,height:23)
            control.frame = NSRect(x:184,y:y,width:146,height:30)
            list.addSubview(name); list.addSubview(control)
        }
        func sizes(_ title: String, _ range: ClosedRange<Int>, _ initial: Int, _ i: Int) -> NSPopUpButton {
            let popup = NSPopUpButton(frame:.zero,pullsDown:false)
            popup.addItems(withTitles:range.map { "\($0) pt" })
            popup.selectItem(at:initial - range.lowerBound)
            row(title,popup,i)
            return popup
        }
        func ink(_ title:String, _ hex:Int, _ i:Int) -> NSColorWell {
            let well = NSColorWell(frame:.zero)
            well.color = C(kd:hex)
            well.colorWellStyle = .expanded
            row(title,well,i)
            return well
        }
        let ui = sizes("界面与表格",11...16,before.ui,0)
        let code = sizes("文本编辑器",10...28,before.code,1)
        let terminal = sizes("终端",10...26,before.terminal,2)
        let dark = ink("黑色主题文字",before.dark,3)
        let light = ink("浅色主题文字",before.light,4)
        panel.accessoryView = list
        panel.addButton(withTitle:"应用")
        panel.addButton(withTitle:"取消")
        panel.addButton(withTitle:"恢复默认")
        styleDialog(panel)
        let answer = panel.runModal()
        dark.deactivate(); light.deactivate()
        func rgb(_ well:NSColorWell, _ fallback:Int) -> Int {
            guard let c=well.color.usingColorSpace(.sRGB) else {return fallback}
            func byte(_ x:CGFloat)->Int { min(255,max(0,Int((x*255).rounded()))) }
            return byte(c.redComponent)<<16 | byte(c.greenComponent)<<8 | byte(c.blueComponent)
        }
        if answer == .alertThirdButtonReturn { applyTypography(DeskType()) }
        else if answer == .alertFirstButtonReturn {
            applyTypography(DeskType(ui:ui.indexOfSelectedItem+11,code:code.indexOfSelectedItem+10,
                                     terminal:terminal.indexOfSelectedItem+10,dark:rgb(dark,before.dark),light:rgb(light,before.light)))
        }
    }

    func applyTypography(_ next: DeskType) {
        let old = DeskType.current, previous = Ink.text
        let delta = CGFloat(next.ui-old.ui)
        DeskType.current = next
        if !demo { next.store(.standard) }
        Ink.text = DeskTheme.color(next.dark,next.light)
        // Retain the existing controls and responders, including active sessions.
        func resize(_ f:NSFont) -> NSFont { NSFont(descriptor:f.fontDescriptor,size:max(10,f.pointSize+delta)) ?? f }
        func update(_ view:NSView) {
            view.needsLayout=true; view.needsDisplay=true
            if let tool = view as? Tool {
                tool.f = resize(tool.f)
                if tool.textColor === previous { tool.textColor = Ink.text }
                if tool.color === previous { tool.color = Ink.text }
            } else if let label = view as? NSTextField {
                if let f=label.font { label.font = resize(f) }
                if label.textColor === previous {label.textColor = Ink.text}
            }
            for child in view.subviews { update(child) }
        }
        update(root)
        for b in tabs.buffers where b.preview == nil {
            if b.content.superview == nil {update(b.content)}
            b.editor.refreshTypography()
            b.dataPane?.grid.needsDisplay = true
        }
        for browser in allBrowsers { browser.metricsChanged() }
        for session in bottom.terminal.sessions {session.screen.refreshTypography()}
        arrange()
        root.layoutSubtreeIfNeeded()
        message("已应用字体设置")
    }
}
