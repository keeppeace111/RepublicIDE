import AppKit

#if !SFTP_TEST
    import WebKit
#endif

/// The ChatGPT website owns its sign-in, model picker and chat history. It has
/// no script bridge, credential access or shared session with the local CLI.
final class ChatGPTView: NSView {
    private static let home = URL(string: "https://chatgpt.com/")!
    private let notice = NSView()
    private let spinner = NSProgressIndicator()
    private let heading = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let retry = NSButton(title: "重新加载", target: nil, action: nil)
    private let browser = NSButton(title: "在浏览器打开", target: nil, action: nil)
    var onTitle: ((String) -> Void)?
    var onLink: (() -> Void)?
    private var conversationURL: URL? {
        didSet { if oldValue != conversationURL { onLink?() } }
    }
    var savedLink: String? { conversationURL?.absoluteString }
    func restoreLink(_ link: String?) {
        guard let link, let url = URL(string: link) else { return }
        conversationURL = Self.conversationLink(url)
    }
    private var started = false
    private var browserOnly = false
    private var showLoginInstead = false

    // Persist only in this row, and never pass an authentication challenge,
    // callback, query string, fragment or credentials to another browser.
    static func conversationLink(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.host?.lowercased() == "chatgpt.com", url.port == nil,
              url.query == nil, url.fragment == nil,
              url.path.hasPrefix("/c/"), let id = UUID(uuidString: String(url.path.dropFirst(3)))
        else { return nil }
        return home.appendingPathComponent("c").appendingPathComponent(id.uuidString.lowercased())
    }
    static func official(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              (url.port ?? 443) == 443, let host = url.host?.lowercased() else { return false }
        return ["chatgpt.com","www.chatgpt.com","auth.chatgpt.com","auth.openai.com",
                "auth0.openai.com","accounts.openai.com","auth0.chatgpt.com",
                "challenges.cloudflare.com"].contains(host) || host.hasSuffix(".auth.openai.com")
    }
    private var waiting = false
    #if !SFTP_TEST
        private var page: WKWebView?
        private var locationObserver: NSKeyValueObservation?
        private var titleObserver: NSKeyValueObservation?
        private static let profile = UUID(uuidString: "88E81669-9A42-46D8-9393-84F58215B9D0")!
    #endif

    override var isFlipped: Bool { true }
    override init(frame frameRect: NSRect = .zero) {
        super.init(frame: frameRect)
        clipsToBounds = true
        isHidden = true
        wantsLayer = true
        kdBackground(DeskTheme.color(0x191A1E, 0xFFFFFF))
        addSubview(notice)
        notice.wantsLayer = true
        notice.kdBackground(DeskTheme.color(0x191A1E, 0xFFFFFF))
        notice.clipsToBounds = true
        for view in [spinner, heading, detail, retry, browser] as [NSView] { notice.addSubview(view) }
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        heading.font = face(16, .medium)
        heading.alignment = .center
        heading.lineBreakMode = .byTruncatingTail
        detail.font = face(13)
        detail.alignment = .center
        detail.textColor = .secondaryLabelColor
        detail.maximumNumberOfLines = 3
        for b in [retry, browser] {
            b.font = face(12)
            b.bezelStyle = .rounded
            b.target = self
        }
        retry.action = #selector(reloadChat)
        browser.action = #selector(openInBrowser)
        browser.toolTip = "打开 https://chatgpt.com/"
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        #if !SFTP_TEST
            page?.frame = bounds
        #endif
        notice.frame = bounds
        let width = min(410, max(0, bounds.width - 16))
        let x = round((bounds.width - width) / 2)
        let center = round(bounds.height / 2)
        spinner.frame = NSRect(x: max(0, round(bounds.midX - 8)), y: center + 48, width: 16, height: 16)
        heading.frame = NSRect(x: x, y: center + 14, width: width, height: 27)
        detail.frame = NSRect(x: x, y: center - 43, width: width, height: 51)
        let compact = width < 225
        let bw = min(120, width)
        let bx = round(bounds.midX + (compact ? -bw / 2 : -9))
        browser.frame = NSRect(x: bx, y: center - 77, width: bw, height: 30)
        retry.frame = NSRect(
            x: compact ? bx : bx - 102, y: center - (compact ? 110 : 77),
            width: compact ? bw : 96, height: 30)
    }

    private func show(_ title: String, _ info: String, loading: Bool = false) {
        heading.stringValue = title
        detail.stringValue = info
        notice.isHidden = false
        waiting = loading
        if loading && !isHidden { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        needsLayout = true
    }

    func present() {
        isHidden = false
        if !started { newChat() } else if waiting { spinner.startAnimation(nil) }
    }

    func suspend() {
        spinner.stopAnimation(nil)
        isHidden = true
    }

    @objc private func openInBrowser() {
        #if !SFTP_TEST
            NSWorkspace.shared.open(conversationURL ?? Self.home)
        #endif
    }

    func browserMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: conversationURL == nil ? "打开 ChatGPT 官网" : "在浏览器中继续此对话",
                     action: #selector(openInBrowser), keyEquivalent: "").target = self
        if conversationURL == nil {
            menu.addItem(withTitle: "关联浏览器中的已有对话…",
                         action: #selector(bindLink), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "在内嵌网页中登录", action: #selector(embeddedLogin), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: max(0,bounds.width - 205), y: bounds.maxY), in: self)
    }
    @objc private func bindLink() {
        let box = NSAlert()
        box.messageText = "继续浏览器里的 ChatGPT 对话"
        box.informativeText = "粘贴地址栏中的 https://chatgpt.com/c/… 对话地址。只在当前行保留对话编号。请勿粘贴登录链接、共享链接或密钥。"
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 355, height: 26))
        box.accessoryView = input
        box.addButton(withTitle:"关联并打开")
        box.addButton(withTitle:"取消")
        box.window.initialFirstResponder = input
        guard box.runModal() == .alertFirstButtonReturn, conversationURL == nil else { return }
        guard let url = URL(string: input.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)),
              let clean = Self.conversationLink(url) else {
            let warning = NSAlert()
            warning.messageText = "仅支持不含参数的 ChatGPT 官方对话地址。"
            warning.runModal()
            return
        }
        conversationURL = clean
        onTitle?("ChatGPT · " + String(clean.lastPathComponent.prefix(8)))
        browserOnly = true
        browserFallback()
        openInBrowser()
    }

    @objc private func embeddedLogin() {
        browserOnly = false
        showLoginInstead = false
        #if !SFTP_TEST
            notice.isHidden = true
            page?.load(URLRequest(url: conversationURL ?? URL(string:"https://chatgpt.com/auth/login")!))
        #endif
    }
    private func browserFallback() {
        browserOnly = true
        showLoginInstead = true
        retry.title = "内嵌登录"
        browser.title = "浏览器对话"
        show("ChatGPT · 系统浏览器", "浏览器和内嵌网页分别登录。可用浏览器继续，或用上方箭头关联已有对话。若选择内嵌登录，请在本窗口完成验证。")
    }

    private func newChat() {
        started = true
        #if SFTP_TEST
            show("ChatGPT", "离线测试没有加载网页。")
        #else
            if page == nil {
                let config = WKWebViewConfiguration()
                config.websiteDataStore = WKWebsiteDataStore(forIdentifier: Self.profile)
                config.preferences.javaScriptCanOpenWindowsAutomatically = false
                let view = WKWebView(frame: bounds, configuration: config)
                view.navigationDelegate = self
                view.underPageBackgroundColor = DeskTheme.color(0x191A1E, 0xFFFFFF)
                view.allowsBackForwardNavigationGestures = true
                addSubview(view, positioned: .below, relativeTo: notice)
                page = view
                locationObserver = view.observe(\.url, options: [.new]) { [weak self] view, _ in
                    guard let self, !self.browserOnly, let url = view.url, let link = Self.conversationLink(url) else { return }
                    self.conversationURL = link
                }
                titleObserver = view.observe(\.title, options: [.new]) { [weak self] view, _ in
                    guard let self, !self.browserOnly, let url = view.url, Self.conversationLink(url) != nil,
                          let title = view.title, !title.isEmpty else { return }
                    self.onTitle?(String(title.prefix(70)))
                }
            }
            show("正在打开 ChatGPT", "请在官方网页登录。若无法完成验证，可改用系统浏览器。", loading: true)
            page?.load(URLRequest(url: conversationURL ?? Self.home, timeoutInterval: 40))
        #endif
    }

    @objc func reloadChat() {
        if showLoginInstead { embeddedLogin(); return }
        #if !SFTP_TEST
            if let page {
                let url = conversationURL ?? Self.home
                notice.isHidden = true
                if page.url == url { page.reload() }
                else { page.load(URLRequest(url:url)) }
            }
        #endif
    }

    func shutdown() {
        suspend()
        #if !SFTP_TEST
            locationObserver = nil
            titleObserver = nil
            page?.navigationDelegate = nil
            page?.stopLoading()
            page?.removeFromSuperview()
            page = nil
        #endif
        started = false
    }
}

#if !SFTP_TEST
    extension ChatGPTView: WKNavigationDelegate {
        // Login callbacks stay in this persistent WebKit data store.
        // Never scrape browser cookies or inject login credentials.
        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = action.request.url else {
                decisionHandler(.cancel)
                return
            }
            let https = url.scheme?.lowercased() == "https" && url.user == nil && url.password == nil
            if action.targetFrame?.isMainFrame == false {
                // Permit HTTPS verification frames and sandboxed document frames.
                let internalFrame = ["about:blank", "about:srcdoc"].contains(url.absoluteString)
                decisionHandler(https || internalFrame ? .allow : .cancel)
                return
            }
            if url.absoluteString == "about:blank" {
                decisionHandler(action.targetFrame == nil ? .cancel : .allow)
                return
            }
            if Self.official(url) {
                if action.targetFrame == nil {
                    decisionHandler(.cancel)
                    webView.load(action.request)
                } else {
                    decisionHandler(.allow)
                }
                return
            }
            decisionHandler(.cancel)
            let fromChat =
                action.sourceFrame.isMainFrame
                && ["chatgpt.com", "www.chatgpt.com"].contains(action.sourceFrame.securityOrigin.host.lowercased())
            let knownLogin = [
                "accounts.google.com", "appleid.apple.com", "login.live.com", "login.microsoftonline.com",
            ]
            .contains(url.host?.lowercased() ?? "")
            // Never forward a third-party login challenge or callback to a
            // different cookie jar. Browser fallback always starts at home.
            if fromChat && !knownLogin && https && action.navigationType == .linkActivated
                && action.request.httpMethod == "GET"
            {
                NSWorkspace.shared.open(url)
            } else if action.targetFrame != nil || knownLogin {
                // A non-HTTPS app-link, cancelled popup or unrelated redirect must
                // not put a permanent curtain over a valid first-party session.
                if knownLogin {
                    browserFallback()
                } else if webView.url == nil {
                    show("无法验证登录页面", "请重新加载 ChatGPT 官网或在浏览器中继续。")
                }
            }
        }

        func webView(
            _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            if response.isForMainFrame {
                if response.response.url?.absoluteString == "about:blank" { decisionHandler(.allow); return }
                let code = (response.response as? HTTPURLResponse)?.statusCode ?? 0
                guard let url = response.response.url, Self.official(url), response.canShowMIMEType,
                    code < 400 || code == 403 || code == 429
                else {
                    decisionHandler(.cancel)
                    show("无法打开 ChatGPT", "请检查网络或在系统浏览器中打开 ChatGPT，完成登录和访问验证。")
                    return
                }
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            guard !browserOnly else { return }
            waiting = false
            spinner.stopAnimation(nil)
            notice.isHidden = true
            retry.title = "重新加载"
            browser.title = "在浏览器打开"
        }

        private func failed(_ error: Error) {
            // Replaced requests are expected when following a login redirect.
            let e = error as NSError
            if (e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled)
                || (e.domain == "WebKitErrorDomain" && e.code == 102)
            {
                return
            }
            show("ChatGPT 加载失败", "请检查网络后重新加载，或在浏览器中打开 ChatGPT。")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failed(error)
        }

        func webView(
            _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            failed(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            show("ChatGPT 页面已暂停", "网页进程已退出，请重新加载。")
        }
    }
#endif
