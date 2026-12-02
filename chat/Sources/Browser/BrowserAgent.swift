import SwiftUI
import WebKit

/// 让模型像人一样“看”和“操作”内置浏览器里的网页。
@MainActor
final class BrowserAgent {
    weak var store: AppStore?
    let browser: BrowserStore
    var pendingImage: Data?

    private static let script: String = {
        guard let u = Bundle.main.url(forResource: "agent", withExtension: "js"), let s = try? String(contentsOf: u, encoding: .utf8) else { return "" }
        return s
    }()

    init(store: AppStore, browser: BrowserStore) { self.store = store; self.browser = browser }

    // MARK: 基础

    private func lit(_ s: String) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: [s]), let t = String(data: d, encoding: .utf8) else { return "\"\"" }
        return String(t.dropFirst().dropLast())
    }

    /// 确保浏览器已显示并有一个当前标签页。
    private func prepare() async -> BrowserTab {
        if store?.showBrowser != true {
            store?.showBrowser = true
            try? await Task.sleep(nanoseconds: 600_000_000)
        }
        let t = browser.current ?? browser.newTab(url: nil)
        t.ensureWebView()
        return t
    }

    private func inject(_ tab: BrowserTab) async -> Bool {
        guard tab.url != nil else { return false }
        if (await tab.js("typeof window.__lunoAgent")) as? String != "object" {
            _ = await tab.js(Self.script)
        }
        return (await tab.js("typeof window.__lunoAgent")) as? String == "object"
    }

    private func call(_ expr: String, waitAfter: Bool = false) async -> (String, Bool) {
        let tab = await prepare()
        await tab.waitForLoad()
        guard await inject(tab) else { return ("当前没有打开的网页，请先用 browser_open 打开一个地址。", true) }
        _ = await tab.js("window.__lunoAgent.setActive(true)")
        let r = await tab.js("window.__lunoAgent.\(expr)")
        if waitAfter {
            try? await Task.sleep(nanoseconds: 700_000_000)
            await tab.waitForLoad(timeout: 10)
        }
        if let s = r as? String { return (s, s.hasPrefix("错误")) }
        return (String(describing: r ?? "(无返回)"), r == nil)
    }

    func contextBlock() async -> String {
        guard let tab = browser.current, tab.url != nil else { return "\n\n[内置浏览器] 目前没有打开网页。需要时可以用 browser_open 打开。" }
        var s = "\n\n[内置浏览器] 用户正在看：\(tab.title)（\(tab.url?.absoluteString ?? "")）。"
        if await inject(tab), let t = await tab.js("window.__lunoAgent.text(2500)") as? String, !t.isEmpty { s += "\n页面开头的文字：\n" + t }
        return s
    }

    func finishActive() async { _ = await browser.current?.js("window.__lunoAgent&&window.__lunoAgent.setActive(false)") }

    func takePendingImage() -> Data? { defer { pendingImage = nil }; return pendingImage }

    // MARK: 工具

    func tools() -> [ToolDef] {
        func def(_ name: String, _ desc: String, _ props: [String: Any] = [:], req: [String] = [],
                 run: @escaping @Sendable ([String: Any]) async -> (String, Bool)) -> ToolDef {
            var params: [String: Any] = ["type": "object", "properties": props]
            if !req.isEmpty { params["required"] = req }
            return ToolDef(name: name, schema: ["name": name, "description": desc, "parameters": params], run: { a in
                let o = (try? JSONSerialization.jsonObject(with: Data(a.utf8))) as? [String: Any] ?? [:]
                let r = await run(o)
                return (r.0, r.1)
            })
        }
        let me = self
        return [
            def("browser_open", "在内置浏览器里打开网址或搜索关键词，并等待加载完成。会自动显示浏览器。",
                ["url": ["type": "string", "description": "完整网址，或要搜索的关键词"]], req: ["url"]) { a in
                await me.open((a["url"] as? String) ?? "")
            },
            def("page_read", "读取当前网页：返回网址、标题、可操作元素列表（带编号 [n]）和页面文字。操作页面前先调用它；页面变化后需要重新调用。") { _ in
                await me.call("snapshot()")
            },
            def("page_click", "点击页面元素（用 page_read 返回的编号）。", ["id": ["type": "integer", "description": "元素编号"]], req: ["id"]) { a in
                await me.call("click(\(Int((a["id"] as? Int) ?? Int((a["id"] as? Double) ?? 0))))", waitAfter: true)
            },
            def("page_type", "在输入框里输入文字；submit 为 true 时按回车提交。",
                ["id": ["type": "integer"], "text": ["type": "string"], "submit": ["type": "boolean", "description": "输入后是否回车提交"]],
                req: ["id", "text"]) { a in
                let id = Int((a["id"] as? Int) ?? Int((a["id"] as? Double) ?? 0))
                let sub = (a["submit"] as? Bool) ?? false
                return await me.call("type(\(id), \(await me.lit((a["text"] as? String) ?? "")), \(sub))", waitAfter: sub)
            },
            def("page_select", "在下拉框里选择一项。", ["id": ["type": "integer"], "value": ["type": "string"]], req: ["id", "value"]) { a in
                let id = Int((a["id"] as? Int) ?? Int((a["id"] as? Double) ?? 0))
                return await me.call("select(\(id), \(await me.lit((a["value"] as? String) ?? "")))")
            },
            def("page_scroll", "滚动页面。direction：up / down / top / bottom。",
                ["direction": ["type": "string"], "amount": ["type": "integer", "description": "像素，默认约一屏"]], req: ["direction"]) { a in
                let amt = (a["amount"] as? Int).map(String.init) ?? "0"
                return await me.call("scroll(\(await me.lit((a["direction"] as? String) ?? "down")), \(amt))")
            },
            def("page_press", "按键：Enter、Tab、Escape、ArrowDown 等。", ["key": ["type": "string"]], req: ["key"]) { a in
                await me.call("press(\(await me.lit((a["key"] as? String) ?? "Enter")))", waitAfter: true)
            },
            def("page_back", "返回上一页") { _ in await me.nav { $0.goBack() } },
            def("page_forward", "前进到下一页") { _ in await me.nav { $0.goForward() } },
            def("page_wait", "等待几秒（页面加载或动画）。", ["seconds": ["type": "number"]]) { a in
                let s = min(max((a["seconds"] as? Double) ?? 1, 0.2), 10)
                try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
                return ("已等待 \(s) 秒", false)
            },
            def("page_screenshot", "截取当前网页画面，下一轮对话里你就能“看到”它（需要支持图片的模型）。") { _ in await me.screenshot() },
        ]
    }

    private func open(_ input: String) async -> (String, Bool) {
        guard !input.isEmpty else { return ("缺少 url", true) }
        _ = await prepare()
        browser.open(input)
        try? await Task.sleep(nanoseconds: 400_000_000)
        let t = browser.current
        await t?.waitForLoad(timeout: 15)
        return ("已打开：\(t?.title ?? "")（\(t?.url?.absoluteString ?? "")）。需要内容请调用 page_read。", false)
    }

    private func nav(_ f: @MainActor (BrowserTab) -> Void) async -> (String, Bool) {
        let t = await prepare()
        f(t)
        try? await Task.sleep(nanoseconds: 500_000_000)
        await t.waitForLoad()
        return ("当前：\(t.title)（\(t.url?.absoluteString ?? "")）", false)
    }

    private func screenshot() async -> (String, Bool) {
        let t = await prepare()
        await t.waitForLoad()
        guard let img = await t.snapshotImage(width: 800), let d = img.jpegData(compressionQuality: 0.6) else { return ("截图失败", true) }
        pendingImage = d
        return ("已截图，画面会在下一条消息里提供。", false)
    }
}
