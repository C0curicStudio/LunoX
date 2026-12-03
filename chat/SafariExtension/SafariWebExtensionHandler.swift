import SafariServices

/// Safari 扩展与 LunoX 绑定：模型配置直接取自 App（经 App Group），不需要单独设置。
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let msg = item?.userInfo?[SFExtensionMessageKey] as? [String: Any]
        var reply: [String: Any] = ["ok": true]
        if (msg?["type"] as? String) == "getConfig" {
            if SharedConfig.defaults == nil {
                reply["error"] = "扩展没有拿到 App Group（group.app.lunox.browser）。请确认安装包签名时保留了 App Group 权限，并重新安装 LunoX。"
            } else if let h = SharedConfig.readHub(), !h.providers.isEmpty {
                reply["hub"] = [
                    "pid": h.pid, "model": h.model, "effort": h.effort,
                    "providers": h.providers.map { ["id": $0.id, "name": $0.name, "kind": $0.kind, "baseURL": $0.baseURL, "apiKey": $0.key, "models": $0.models] as [String: Any] },
                ] as [String: Any]
            } else {
                reply["error"] = "还没有同步到模型。请打开一次 LunoX，并至少添加一个使用 API Key 的服务商。"
            }
        }
        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: reply]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }
}
