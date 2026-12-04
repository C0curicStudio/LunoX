import WebKit

/// 提前拉起网页进程：第一次打开网页 / 让模型操控网页时少等几百毫秒。
/// 只在后台保留几秒就释放，不常驻占内存。
@MainActor
enum WebPrewarm {
    private static var holder: WKWebView?
    private static var last = Date.distantPast

    static func warm() {
        guard holder == nil, Date().timeIntervalSince(last) > 120 else { return }
        last = Date()
        let cfg = WKWebViewConfiguration()
        cfg.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1"
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.loadHTMLString("<html></html>", baseURL: nil)
        holder = w
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            holder = nil
        }
    }
}
