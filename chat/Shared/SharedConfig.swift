import Foundation

/// 主 App 与键盘扩展之间共享的 AI 配置（通过 App Group）。
enum SharedConfig {
    static let group = "group.app.lunox.browser"
    static var defaults: UserDefaults? { UserDefaults(suiteName: group) }

    struct AI: Codable {
        var kind: String      // openai / anthropic / gemini
        var baseURL: String
        var key: String
        var model: String
    }

    /// 扩展用：所有可用服务商 + 当前选择，扩展里可以自己换模型、调思考强度。
    struct Hub: Codable {
        struct P: Codable { var id: String; var name: String; var kind: String; var baseURL: String; var key: String; var models: [String] }
        var providers: [P]
        var pid: String
        var model: String
        /// 0 自动 1 关闭 2 低 3 中 4 高
        var effort: Int
    }

    static func writeHub(_ h: Hub?) {
        guard let d = defaults else { return }
        if let h, let data = try? JSONEncoder().encode(h) { d.set(data, forKey: "hub") } else { d.removeObject(forKey: "hub") }
    }

    static func readHub() -> Hub? {
        guard let d = defaults, let data = d.data(forKey: "hub") else { return nil }
        return try? JSONDecoder().decode(Hub.self, from: data)
    }

    static func write(_ ai: AI?) {
        guard let d = defaults else { return }
        if let ai, let data = try? JSONEncoder().encode(ai) { d.set(data, forKey: "ai") } else { d.removeObject(forKey: "ai") }
    }

    static func read() -> AI? {
        guard let d = defaults, let data = d.data(forKey: "ai") else { return nil }
        return try? JSONDecoder().decode(AI.self, from: data)
    }
}

/// 精简的一次性补全（键盘用）：OpenAI 兼容 / Claude / Gemini，非流式。
enum MiniAI {
    struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }

    static func complete(_ ai: SharedConfig.AI, system: String, user: String) async throws -> String {
        let key = ai.key.split(whereSeparator: { ",\n;".contains($0) }).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        var base = ai.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        var req: URLRequest
        var body: [String: Any]
        switch ai.kind {
        case "anthropic":
            if base.isEmpty { base = "https://api.anthropic.com" }
            req = URLRequest(url: URL(string: base + (base.hasSuffix("/v1") ? "/messages" : "/v1/messages"))!)
            req.setValue(key, forHTTPHeaderField: "x-api-key"); req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = ["model": ai.model, "max_tokens": 2048, "system": system, "messages": [["role": "user", "content": user]]]
        case "gemini":
            if base.isEmpty { base = "https://generativelanguage.googleapis.com" }
            req = URLRequest(url: URL(string: "\(base)\(base.contains("/v1") ? "" : "/v1beta")/models/\(ai.model):generateContent")!)
            req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            body = ["systemInstruction": ["parts": [["text": system]]], "contents": [["role": "user", "parts": [["text": user]]]]]
        default:
            guard let u = URL(string: base + (base.hasSuffix("/chat/completions") ? "" : "/chat/completions")) else { throw Failure(message: "服务商地址无效") }
            req = URLRequest(url: u)
            if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            body = ["model": ai.model, "messages": [["role": "system", "content": system], ["role": "user", "content": user]]]
        }
        req.httpMethod = "POST"; req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            throw Failure(message: "HTTP \(h.statusCode)：\(String(decoding: data.prefix(160), as: UTF8.self))")
        }
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure(message: "返回无法解析") }
        if let c = (o["choices"] as? [[String: Any]])?.first, let m = c["message"] as? [String: Any], let t = m["content"] as? String { return t.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let arr = o["content"] as? [[String: Any]] { return arr.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines) }
        if let c = (o["candidates"] as? [[String: Any]])?.first, let parts = (c["content"] as? [String: Any])?["parts"] as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        throw Failure(message: "返回内容为空")
    }
}
