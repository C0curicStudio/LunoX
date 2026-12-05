import SwiftUI
import WebKit

/// 记下页面里的内嵌框架（跨域的也能记下），让 agent 可以进到框架里按坐标操作。
final class FrameProbe: NSObject, WKScriptMessageHandler {
    weak var tab: BrowserTab?
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard !m.frameInfo.isMainFrame else { return }
        let info = m.frameInfo
        let key = info.request.url?.absoluteString ?? ""
        Task { @MainActor in self.tab?.frames[key] = info }
    }
    static let script = WKUserScript(source: "if (window.top !== window) { try { window.webkit.messageHandlers.lunoFrame.postMessage(1); } catch (e) {} }",
                                     injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .page)
}

/// 一个标签页：薄薄包一层 WKWebView，保持和 Safari 一致的网络与渲染路径（直连、系统默认配置）。
@MainActor @Observable
final class BrowserTab: NSObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id: UUID
    var title = ""
    var url: URL?
    var progress = 0.0
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    var secure = false
    var desktop = false
    var thumbRevision = 0
    var thumbnail: UIImage? { _ = thumbRevision; return ThumbStore.load(id) }
    var aiConversationID: UUID?
    var failed = false
    /// 向下滚动时底栏收成药丸
    var compactBar = false
    @ObservationIgnored private var lastY: CGFloat = 0
    let isPrivate: Bool

    @ObservationIgnored weak var store: BrowserStore?
    @ObservationIgnored private(set) var webView: WKWebView?
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var pendingURL: URL?
    @ObservationIgnored private var restoreState: Data?
    @ObservationIgnored private var givenConfig: WKWebViewConfiguration?
    @ObservationIgnored private var loadWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var lastTouched = Date()
    @ObservationIgnored var frames: [String: WKFrameInfo] = [:]
    @ObservationIgnored private let probe = FrameProbe()
    @ObservationIgnored private let ptr = PtrProbe()
    @ObservationIgnored private(set) var overlay: AgentOverlay?

    init(id: UUID = UUID(), url: URL? = nil, title: String = "", isPrivate: Bool = false, desktop: Bool = false, config: WKWebViewConfiguration? = nil) {
        self.id = id; self.url = url; self.title = title; self.isPrivate = isPrivate; self.desktop = desktop
        self.pendingURL = url; self.givenConfig = config
        super.init()
    }

    // MARK: WebView

    @discardableResult
    func ensureWebView() -> WKWebView {
        lastTouched = Date()
        if let w = webView { return w }
        let isPopup = givenConfig != nil
        let cfg = givenConfig ?? WKWebViewConfiguration()
        givenConfig = nil
        if !isPopup { cfg.websiteDataStore = isPrivate ? .nonPersistent() : .default() }
        cfg.allowsInlineMediaPlayback = true
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1"
        cfg.defaultWebpagePreferences.preferredContentMode = desktop ? .desktop : .mobile
        if let list = store?.blocker.list, store?.prefs.blockTrackers == true { cfg.userContentController.add(list) }
        if let sp = store.flatMap({ EnvSpoof.userScript(prefs: $0.prefs) }) { cfg.userContentController.addUserScript(sp) }
        probe.tab = self
        ptr.tab = self
        cfg.userContentController.add(ptr, contentWorld: .page, name: "lunoPtr")
        cfg.userContentController.add(probe, contentWorld: .page, name: "lunoFrame")
        cfg.userContentController.addUserScript(FrameProbe.script)

        let w = WKWebView(frame: .zero, configuration: cfg)
        w.navigationDelegate = self
        w.uiDelegate = self
        w.allowsBackForwardNavigationGestures = false   // 右滑留给“返回聊天”，前进后退用底栏按钮
        w.allowsLinkPreview = true
        w.isInspectable = true
        let rc = UIRefreshControl()
        rc.addTarget(self, action: #selector(pulled), for: .valueChanged)
        w.scrollView.refreshControl = rc
        w.scrollView.contentInset.bottom = 88
        w.scrollView.verticalScrollIndicatorInsets.bottom = 88
        let ov = AgentOverlay(frame: .zero)
        w.addSubview(ov); overlay = ov

        observers = [
            w.observe(\.estimatedProgress) { [weak self] w, _ in let v = w.estimatedProgress; MainActor.assumeIsolated { if let s = self, abs(s.progress - v) > 0.02 || v >= 1 { s.progress = v } } },
            w.observe(\.title) { [weak self] w, _ in let v = w.title ?? ""; Task { @MainActor in if !v.isEmpty { self?.title = v } } },
            w.observe(\.url) { [weak self] w, _ in let v = w.url; Task { @MainActor in if v != nil { self?.url = v } } },
            w.observe(\.canGoBack) { [weak self] w, _ in let v = w.canGoBack; Task { @MainActor in self?.canGoBack = v } },
            w.observe(\.canGoForward) { [weak self] w, _ in let v = w.canGoForward; Task { @MainActor in self?.canGoForward = v } },
            w.observe(\.isLoading) { [weak self] w, _ in let v = w.isLoading; Task { @MainActor in self?.isLoading = v } },
            w.scrollView.observe(\.contentOffset) { [weak self] sv, _ in
                let y = sv.contentOffset.y, drag = sv.isDragging || sv.isDecelerating
                MainActor.assumeIsolated { self?.scrolled(y, dragging: drag) }
            },
            w.observe(\.hasOnlySecureContent) { [weak self] w, _ in let v = w.hasOnlySecureContent; Task { @MainActor in self?.secure = v } },
        ]
        webView = w
        if let s = restoreState { w.interactionState = s; restoreState = nil }
        else if let u = pendingURL { w.load(URLRequest(url: u)) }
        pendingURL = nil
        return w
    }

    private func scrolled(_ y: CGFloat, dragging: Bool) {
        let d = y - lastY
        lastY = y
        guard dragging else { return }
        if y <= 4 { if compactBar { compactBar = false } }
        else if d > 8, y > 60 { if !compactBar { compactBar = true } }
        else if d < -8 { if compactBar { compactBar = false } }
    }

    /// 释放后台标签的 WebView 以省内存，保留历史和滚动位置。
    func suspend() {
        guard let w = webView else { return }
        restoreState = w.interactionState as? Data
        pendingURL = restoreState == nil ? w.url : nil
        observers.removeAll()
        w.navigationDelegate = nil; w.uiDelegate = nil
        w.removeFromSuperview()
        webView = nil; overlay = nil
        isLoading = false; progress = 0
    }

    var savedInteractionState: Data? { (webView?.interactionState as? Data) ?? restoreState }

    // MARK: 操作

    /// 带上伪装地区的 Accept-Language（页面里的请求由注入脚本处理，这里管导航本身）
    private func request(_ u: URL) -> URLRequest {
        var r = URLRequest(url: u)
        if let p = store.flatMap({ EnvSpoof.region(for: u, prefs: $0.prefs) }) { r.setValue(p.acceptLanguage, forHTTPHeaderField: "Accept-Language") }
        return r
    }

    /// 环境伪装设置变了：重装脚本并重新加载当前页
    func applyEnv(reload: Bool = true) {
        guard let w = webView else { return }
        let ucc = w.configuration.userContentController
        ucc.removeAllUserScripts()
        ucc.addUserScript(FrameProbe.script)
        if let sp = store.flatMap({ EnvSpoof.userScript(prefs: $0.prefs) }) { ucc.addUserScript(sp) }
        if reload, let u = w.url ?? url { w.load(request(u)) }
    }

    func load(_ u: URL) {
        url = u; failed = false
        if let w = webView { w.load(request(u)) } else { pendingURL = u; restoreState = nil; ensureWebView() }
    }
    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() {
        if webView?.url == nil, let u = url { load(u) }
        else if let w = webView, let u = w.url, store.flatMap({ EnvSpoof.region(for: u, prefs: $0.prefs) }) != nil { w.load(request(u)) }
        else { webView?.reload() }
    }
    func stop() { webView?.stopLoading() }
    @objc private func pulled() { reload(); webView?.scrollView.refreshControl?.endRefreshing() }

    func toggleDesktop() {
        desktop.toggle()
        webView?.configuration.defaultWebpagePreferences.preferredContentMode = desktop ? .desktop : .mobile
        webView?.reload()
    }

    func find(_ text: String, backwards: Bool = false) async -> Bool {
        guard let w = webView, !text.isEmpty else { return false }
        let c = WKFindConfiguration(); c.backwards = backwards; c.wraps = true; c.caseSensitive = false
        return (try? await w.find(text, configuration: c))?.matchFound ?? false
    }

    func js(_ code: String) async -> Any? {
        guard let w = webView else { return nil }
        return try? await w.evaluateJavaScript(code)
    }

    /// 执行表达式并等它的 Promise 完成（点击、输入、平滑滚动都是异步的），结果才可靠。
    func jsAwait(_ expr: String) async -> Any? {
        guard let w = webView else { return nil }
        return try? await w.callAsyncJavaScript("return await (\(expr));", arguments: [:], in: nil, contentWorld: .page)
    }

    /// 在某个内嵌框架里执行（先确保框架里有 agent 脚本）
    func jsInFrame(_ info: WKFrameInfo, script: String, call: String) async -> Any? {
        guard let w = webView else { return nil }
        let body = "if (!window.__lunoAgent) {\n\(script)\n}\nreturn await window.__lunoAgent.\(call);"
        return try? await w.callAsyncJavaScript(body, arguments: [:], in: info, contentWorld: .page)
    }

    func captureThumbnail() async {
        guard let w = webView, w.bounds.width > 0 else { return }
        let cfg = WKSnapshotConfiguration(); cfg.snapshotWidth = 320
        if let img = try? await w.takeSnapshot(configuration: cfg) { ThumbStore.save(img, id); thumbRevision += 1 }
    }

    func snapshotImage(width: CGFloat = 900, grid: Bool = false) async -> UIImage? {
        guard let w = webView, w.bounds.width > 0 else { return nil }
        let cfg = WKSnapshotConfiguration(); cfg.snapshotWidth = NSNumber(value: Double(width))
        // 后台运行的网页 alpha 很低，直接截图会发白发淡：截图时临时拉到不透明（在 App 界面后面，用户看不到）
        let oldAlpha = w.alpha
        if oldAlpha < 1 { w.alpha = 1; try? await Task.sleep(nanoseconds: 80_000_000) }
        defer { if oldAlpha < 1 { w.alpha = oldAlpha } }
        guard let img = try? await w.takeSnapshot(configuration: cfg) else { return nil }
        guard grid else { return img }
        // 画坐标网格：每 100 个页面像素一条线并标出数字，模型按图上的位置就能算出 click_at 的坐标
        let cssW = (await js("innerWidth") as? Double) ?? Double(w.bounds.width)
        guard cssW > 0 else { return img }
        let k = img.size.width / CGFloat(cssW)
        let r = UIGraphicsImageRenderer(size: img.size)
        return r.image { ctx in
            img.draw(at: .zero)
            let c = ctx.cgContext
            c.setStrokeColor(UIColor.magenta.withAlphaComponent(0.45).cgColor); c.setLineWidth(1)
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: UIColor.white, .backgroundColor: UIColor.magenta.withAlphaComponent(0.75)]
            var x: CGFloat = 0
            while x * k < img.size.width {
                c.move(to: CGPoint(x: x * k, y: 0)); c.addLine(to: CGPoint(x: x * k, y: img.size.height))
                if x > 0 { ("\(Int(x))" as NSString).draw(at: CGPoint(x: x * k + 2, y: 2), withAttributes: attrs) }
                x += 100
            }
            var y: CGFloat = 0
            while y * k < img.size.height {
                c.move(to: CGPoint(x: 0, y: y * k)); c.addLine(to: CGPoint(x: img.size.width, y: y * k))
                if y > 0 { ("\(Int(y))" as NSString).draw(at: CGPoint(x: 2, y: y * k + 2), withAttributes: attrs) }
                y += 100
            }
            c.strokePath()
        }
    }

    /// 等待当前加载结束（最多 `timeout` 秒）。
    func waitForLoad(timeout: Double = 12) async {
        if !isLoading { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            loadWaiters.append(c)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.flushWaiters() }
        }
    }
    private func flushWaiters() { let w = loadWaiters; loadWaiters = []; w.forEach { $0.resume() } }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.preferredContentMode = desktop ? .desktop : .mobile
        guard let u = navigationAction.request.url else { return (.allow, preferences) }
        if let scheme = u.scheme?.lowercased(), !["http", "https", "about", "blob", "data", "file", "javascript"].contains(scheme) {
            if navigationAction.targetFrame?.isMainFrame ?? true { _ = await UIApplication.shared.open(u) }
            return (.cancel, preferences)
        }
        if navigationAction.shouldPerformDownload { return (.download, preferences) }
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        navigationResponse.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { store?.downloads.attach(download) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { store?.downloads.attach(download) }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { failed = false; frames.removeAll() }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.scrollView.refreshControl?.endRefreshing()
        flushWaiters()
        if let u = webView.url, !isPrivate { store?.recordHistory(title: webView.title ?? "", url: u) }
        store?.save()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(webView, error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(webView, error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    private func fail(_ webView: WKWebView, _ error: Error) {
        webView.scrollView.refreshControl?.endRefreshing()
        flushWaiters()
        let ns = error as NSError
        if ns.code == NSURLErrorCancelled || ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }
        let failedURL = (ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? url
        failed = true
        let esc = (failedURL?.absoluteString ?? "").replacingOccurrences(of: "<", with: "&lt;")
        let html = """
        <html><head><meta name="viewport" content="width=device-width,initial-scale=1"><style>
        body{font-family:-apple-system;display:flex;min-height:80vh;align-items:center;justify-content:center;text-align:center;color:#6b6b6b;background:Canvas;color:CanvasText}
        h2{font-weight:600}p{opacity:.65;font-size:14px;padding:0 24px;word-break:break-all}
        a{display:inline-block;margin-top:18px;padding:10px 22px;border-radius:99px;background:CanvasText;color:Canvas;text-decoration:none;font-weight:600}
        </style></head><body><div><h2>无法打开网页</h2><p>\(esc)</p><p>\(error.localizedDescription.replacingOccurrences(of: "<", with: "&lt;"))</p><a href="\(esc)">重试</a></div></body></html>
        """
        webView.loadHTMLString(html, baseURL: failedURL)
    }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if (store?.prefs.blockPopups ?? true), navigationAction.navigationType == .other, !navigationAction.sourceFrame.isMainFrame {
            return nil
        }
        guard let s = store else { return nil }
        return s.newTab(url: nil, isPrivate: isPrivate, config: configuration).ensureWebView()
    }

    func webViewDidClose(_ webView: WKWebView) { if let s = store { s.close(self) } }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let a = UIAlertController(title: frame.request.url?.host, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "好", style: .default) { _ in c.resume() })
            if !Self.present(a) { c.resume() }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let a = UIAlertController(title: frame.request.url?.host, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in c.resume(returning: false) })
            a.addAction(UIAlertAction(title: "好", style: .default) { _ in c.resume(returning: true) })
            if !Self.present(a) { c.resume(returning: false) }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            let a = UIAlertController(title: frame.request.url?.host, message: prompt, preferredStyle: .alert)
            a.addTextField { $0.text = defaultText }
            a.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in c.resume(returning: nil) })
            a.addAction(UIAlertAction(title: "好", style: .default) { _ in c.resume(returning: a.textFields?.first?.text) })
            if !Self.present(a) { c.resume(returning: nil) }
        }
    }

    private static func present(_ vc: UIViewController) -> Bool {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
              var top = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return false }
        while let p = top.presentedViewController { top = p }
        top.present(vc, animated: true)
        return true
    }
}

/// 缩略图放在磁盘缓存里，内存里只留很少几张。
enum ThumbStore {
    private static let cache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 6; return c }()
    private static var dir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func save(_ img: UIImage, _ id: UUID) {
        cache.setObject(img, forKey: id.uuidString as NSString)
        try? img.jpegData(compressionQuality: 0.5)?.write(to: dir.appendingPathComponent("\(id.uuidString).jpg"))
    }
    static func load(_ id: UUID) -> UIImage? {
        if let i = cache.object(forKey: id.uuidString as NSString) { return i }
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("\(id.uuidString).jpg")), let i = UIImage(data: d) else { return nil }
        cache.setObject(i, forKey: id.uuidString as NSString)
        return i
    }
    static func remove(_ id: UUID) { cache.removeObject(forKey: id.uuidString as NSString); try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(id.uuidString).jpg")) }
}
