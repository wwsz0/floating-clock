import AppKit
import WebKit

final class ClaudeAgentQuotaReader: NSObject, WKNavigationDelegate, NSWindowDelegate {
    private static let page = URL(string: "https://claudeagent.com.cn/rentals")!
    private static let preference = "claudeAgentQuotaEnabled"

    let source = QuotaSource(path: "claude-agent", title: "Claude Agent", updateVerb: "读取")
    private let defaults: UserDefaults
    private lazy var script = Bundle.main.url(forResource: "ClaudeAgentQuota", withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    private var webView: WKWebView?
    private var loginWindow: NSWindow?
    private var timer: Timer?
    private var readDeadline: TimeInterval = 0
    private var reading = false
    private var loginRequired = false
    var onChange: (() -> Void)?
    var onSnapshot: ((QuotaSource, QuotaResponse) -> Void)?

    var isEnabled: Bool { defaults.bool(forKey: Self.preference) }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        super.init()
        source.statusMessage = isEnabled ? nil : "从菜单栏连接 Claude Agent 额度"
    }

    func refresh(userTriggered: Bool) {
        guard isEnabled, webView == nil, !loginRequired || userTriggered else { return }
        start(showLogin: false)
    }

    func connect() {
        if let window = loginWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        stopReading()
        loginRequired = false
        start(showLogin: true)
    }

    func disable() {
        stopReading()
        defaults.set(false, forKey: Self.preference)
        source.response = nil
        source.failed = false
        source.statusMessage = "从菜单栏连接 Claude Agent 额度"
        onChange?()
    }

    private func start(showLogin: Bool) {
        guard script != nil else {
            finish(message: "未找到网页额度读取脚本")
            return
        }
        let configuration = WKWebViewConfiguration()
        configuration.limitsNavigationsToAppBoundDomains = true
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 640), configuration: configuration)
        view.navigationDelegate = self
        webView = view
        source.loading = !showLogin
        source.failed = false
        source.statusMessage = showLogin ? "请在登录窗口完成登录" : nil
        readDeadline = ProcessInfo.processInfo.systemUptime + 20
        if showLogin {
            let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "连接 Claude Agent · claudeagent.com.cn"
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.delegate = self
            window.center()
            loginWindow = window
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        view.load(URLRequest(url: Self.page, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
        let poll = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in self?.readPage() }
        timer = poll
        RunLoop.main.add(poll, forMode: .common)
        onChange?()
    }

    private func readPage() {
        guard let view = webView, let script = script else { return }
        if loginWindow == nil {
            if let path = view.url?.path, ["/sign-in", "/sign-in/"].contains(path) {
                loginRequired = true
                finish(message: "请在菜单栏重新连接 Claude Agent")
                return
            }
            if ProcessInfo.processInfo.systemUptime >= readDeadline {
                finish(message: "网页未返回可用额度")
                return
            }
        }
        guard !reading, let url = view.url, Self.isSite(url), ["/rentals", "/rentals/"].contains(url.path) else { return }
        reading = true
        view.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self, weak view] result in
            guard let self = self, let view = view, self.webView === view else { return }
            self.reading = false
            guard let json = (try? result.get()) as? String, json.utf8.count <= 64 * 1024,
                  let response = try? JSONDecoder().decode(QuotaResponse.self, from: Data(json.utf8)) else { return }
            self.acceptSnapshot(response)
        }
    }

    func acceptSnapshot(_ response: QuotaResponse) {
        loginRequired = false
        if loginWindow != nil { defaults.set(true, forKey: Self.preference) }
        source.response = response
        finish(message: nil)
        onSnapshot?(source, response)
    }

    private func finish(message: String?) {
        stopReading()
        source.failed = message != nil
        source.statusMessage = message
        onChange?()
    }

    private func stopReading() {
        timer?.invalidate()
        timer = nil
        reading = false
        source.loading = false
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView = nil
        let window = loginWindow
        loginWindow = nil
        window?.delegate = nil
        window?.close()
        window?.contentView = nil
    }

    private static func isSite(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == page.host && (url.port == nil || url.port == 443) && url.user == nil && url.password == nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.targetFrame?.isMainFrame == false {
            decisionHandler(.allow)
            return
        }
        decisionHandler(navigationAction.request.url.map(Self.isSite) == true ? .allow : .cancel)
    }

    func windowWillClose(_ notification: Notification) {
        loginWindow = nil
        finish(message: "连接窗口已关闭 · 可在菜单栏重试")
    }
}
