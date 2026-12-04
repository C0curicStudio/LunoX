import SwiftUI
import WebKit

// 画板：模型输出 ```canvas 代码块（一段 HTML/CSS/JS）时，在回答里直接渲染，可以是图表、可交互演示，
// 也可以是能拖动旋转的 3D 模型。画板在独立的无痕网页环境里运行，碰不到 App 的数据。

enum CanvasHTML {
    static func wrap(_ body: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
        <style>:root{color-scheme:light dark}html,body{margin:0;padding:0;background:transparent}body{font:15px/1.5 -apple-system,"PingFang SC",sans-serif;color:#111114;overflow-x:hidden}
        @media(prefers-color-scheme:dark){body{color:#f2f2f5}}img,canvas,svg,video{max-width:100%}</style></head><body>
        \(body)
        <script>(function(){function r(){var h=Math.max(document.body.scrollHeight,document.documentElement.scrollHeight);window.webkit.messageHandlers.h.postMessage(h)}
        if(window.ResizeObserver)new ResizeObserver(r).observe(document.body);window.addEventListener('load',r);setTimeout(r,300);setTimeout(r,1200)})()</script>
        </body></html>
        """
    }

    static func model(_ url: String) -> String {
        let u = url.replacingOccurrences(of: "\"", with: "%22")
        return """
        <script type="module" src="https://ajax.googleapis.com/ajax/libs/model-viewer/4.0.0/model-viewer.min.js"></script>
        <model-viewer src="\(u)" camera-controls auto-rotate touch-action="pan-y" shadow-intensity="1" ar style="width:100%;height:340px;background:transparent"></model-viewer>
        """
    }
}

private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}

struct CanvasWeb: UIViewRepresentable {
    let html: String
    var scrolls = false
    var onHeight: (CGFloat) -> Void = { _ in }
    var openURL: (URL) -> Void = { _ in }

    func makeCoordinator() -> Coord { Coord() }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.allowsInlineMediaPlayback = true
        let uc = WKUserContentController()
        uc.add(WeakHandler(context.coordinator), name: "h")
        cfg.userContentController = uc
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.isOpaque = false; w.backgroundColor = .clear
        w.scrollView.backgroundColor = .clear; w.scrollView.isScrollEnabled = scrolls; w.scrollView.bounces = false
        w.navigationDelegate = context.coordinator
        context.coordinator.onHeight = onHeight; context.coordinator.openURL = openURL
        context.coordinator.loaded = html
        w.loadHTMLString(html, baseURL: URL(string: "https://canvas.lunox.local/"))
        return w
    }

    func updateUIView(_ w: WKWebView, context: Context) {
        context.coordinator.onHeight = onHeight; context.coordinator.openURL = openURL
        if context.coordinator.loaded != html {
            context.coordinator.loaded = html
            w.loadHTMLString(html, baseURL: URL(string: "https://canvas.lunox.local/"))
        }
    }

    final class Coord: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var loaded = ""
        var onHeight: (CGFloat) -> Void = { _ in }
        var openURL: (URL) -> Void = { _ in }

        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            let v = (m.body as? Double) ?? (m.body as? Int).map(Double.init)
            if let v { DispatchQueue.main.async { self.onHeight(CGFloat(v)) } }
        }

        func webView(_ w: WKWebView, decidePolicy a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = a.request.url
            if a.targetFrame?.isMainFrame == false { decisionHandler(.allow); return }
            if a.navigationType == .linkActivated, let url, ["http", "https"].contains(url.scheme ?? "") {
                decisionHandler(.cancel); openURL(url); return
            }
            if a.navigationType == .other, url?.host == "canvas.lunox.local" || url?.scheme == "about" { decisionHandler(.allow); return }
            decisionHandler(.cancel)
        }
    }
}

struct CanvasBlock: View {
    @Environment(AppStore.self) private var store
    let html: String
    var title = "画板"
    @State private var h: CGFloat = 240
    @State private var full = false
    @State private var source = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Label(title, systemImage: "square.on.square.dashed").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                Spacer()
                Button { Haptic.select(); withAnimation(.snappy) { source.toggle() } } label: { Image(systemName: "chevron.left.forwardslash.chevron.right") }
                Button { Haptic.tap(); full = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
            }
            .font(.system(size: 13)).foregroundStyle(Theme.secondary)
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
            if source {
                CodeBlockView(code: html, lang: "html").padding(8)
            } else {
                CanvasWeb(html: CanvasHTML.wrap(html), onHeight: { h = min(max($0, 80), 640) }, openURL: open)
                    .frame(height: h).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).padding(.horizontal, 6).padding(.bottom, 6)
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
        .fullScreenCover(isPresented: $full) {
            ZStack(alignment: .topLeading) {
                Theme.bg.ignoresSafeArea()
                CanvasWeb(html: CanvasHTML.wrap(html), scrolls: true, openURL: open).ignoresSafeArea(edges: .bottom)
                Button { full = false } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                        .frame(width: 40, height: 40).glass(Circle(), interactive: true)
                }.buttonStyle(.plain).padding(14)
            }
        }
    }

    private func open(_ u: URL) {
        full = false
        store.browserStore?.open(u.absoluteString, newTab: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { withAnimation { store.showBrowser = true } }
    }
}

/// 回答里出现 .glb / .gltf 链接时，直接给一个可以拖动旋转的 3D 查看器。
struct Model3DCard: View {
    let url: String
    var body: some View { CanvasBlock(html: CanvasHTML.model(url), title: "3D 模型") }
}
