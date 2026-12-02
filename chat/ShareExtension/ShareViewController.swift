import UIKit
import UniformTypeIdentifiers

/// 分享菜单 → “发送到 LunoChat”：把文字/链接通过 lunochat:// 交给主 App。
final class ShareViewController: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Task { await handle() }
    }

    private func handle() async {
        var text = ""
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        for item in items {
            for p in item.attachments ?? [] {
                if p.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let u = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                    text += u.absoluteString + "\n"
                } else if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let s = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                    text += s + "\n"
                }
            }
            if text.isEmpty, let t = item.attributedContentText?.string { text = t }
        }
        var comps = URLComponents(string: "lunochat://ask")!
        comps.queryItems = [URLQueryItem(name: "text", value: String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4000)))]
        if let url = comps.url { openHost(url) }
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// 扩展里不能直接调用 UIApplication.open，沿响应链找到 UIApplication 再用 selector 调用。
    private func openHost(_ url: URL) {
        var responder: UIResponder? = self
        let sel = NSSelectorFromString("openURL:")
        while let r = responder {
            if r.responds(to: sel), r is UIApplication { _ = r.perform(sel, with: url); return }
            responder = r.next
        }
    }
}
