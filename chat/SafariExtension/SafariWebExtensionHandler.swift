import SafariServices

/// Safari 扩展与 LunoX 绑定：模型配置直接取自 App（经 App Group），不需要单独设置。
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let msg = item?.userInfo?[SFExtensionMessageKey] as? [String: Any]
        var reply: [String: Any] = ["ok": true]
        if (msg?["type"] as? String) == "getConfig" {
            if let ai = SharedConfig.read() {
                reply["cfg"] = ["kind": ai.kind, "baseURL": ai.baseURL, "apiKey": ai.key, "model": ai.model]
            } else {
                reply["error"] = "请先在 LunoX 里选择一个使用 API Key 的服务商和模型"
            }
        }
        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: reply]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }
}
