import Foundation

/// OpenAI 兼容接口（适用于官方与各类中转站）。
enum ChatAPI {
    struct APIError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func endpoint(_ base: String, _ path: String) -> URL? {
        var s = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if path == "/chat/completions", s.hasSuffix("/chat/completions") { return URL(string: s) }
        return URL(string: s + path)
    }

    private static func apply(_ req: inout URLRequest, _ p: Provider) {
        let key = p.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
    }

    private static func errorMessage(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let e = obj["error"] as? [String: Any], let m = e["message"] as? String { return m }
        if let m = obj["error"] as? String { return m }
        return obj["message"] as? String
    }

    /// 纯文本（文件附件展开，忽略图片）——本地模型使用。
    static func textOnly(_ m: ChatMessage) -> String {
        var text = m.text
        for a in m.attachments where a.kind == .file {
            text += "\n\n[附件：\(a.name)]\n```\n\(a.text)\n```"
        }
        return text
    }

    /// 文本 + 文件附件拼成文字；有图片时用多段内容（视觉模型格式）。
    static func content(_ m: ChatMessage) -> Any {
        var text = m.text
        for a in m.attachments where a.kind == .file {
            text += "\n\n[附件：\(a.name)]\n```\n\(a.text)\n```"
        }
        let images = m.attachments.filter { $0.kind == .image }
        if images.isEmpty || m.role != .user { return text }
        var parts: [[String: Any]] = [["type": "text", "text": text.isEmpty ? "请看这张图片" : text]]
        for a in images {
            if let d = Attachments.imageData(a) {
                parts.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + d.base64EncodedString()]])
            }
        }
        return parts
    }

    enum Event {
        case text(String)
        case toolDelta(index: Int, id: String?, name: String?, args: String)
    }

    static func stream(provider: Provider, model: String, system: String?, messages: [ChatMessage],
                       tools: [[String: Any]] = []) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { cont in
            let work = Task {
                do {
                    guard let url = endpoint(provider.baseURL, "/chat/completions") else {
                        throw APIError(message: "服务商地址无效")
                    }
                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.timeoutInterval = 120
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    apply(&req, provider)

                    var msgs: [[String: Any]] = []
                    if let s = system, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        msgs.append(["role": "system", "content": s])
                    }
                    for m in messages where !(m.role == .assistant && m.text.isEmpty && m.toolCalls.isEmpty) {
                        if m.role == .assistant && !m.toolCalls.isEmpty {
                            msgs.append(["role": "assistant", "content": m.text,
                                         "tool_calls": m.toolCalls.map { tc in
                                             ["id": tc.id, "type": "function",
                                              "function": ["name": tc.name, "arguments": tc.arguments.isEmpty ? "{}" : tc.arguments]] as [String: Any]
                                         }])
                            for tc in m.toolCalls {
                                msgs.append(["role": "tool", "tool_call_id": tc.id, "content": tc.result ?? ""])
                            }
                        } else {
                            msgs.append(["role": m.role.rawValue, "content": content(m)])
                        }
                    }
                    var body: [String: Any] = ["model": model, "messages": msgs, "stream": true]
                    if !tools.isEmpty { body["tools"] = tools.map { ["type": "function", "function": $0] as [String: Any] } }
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        var data = Data()
                        for try await b in bytes {
                            data.append(b)
                            if data.count > 4000 { break }
                        }
                        let detail = errorMessage(data) ?? String(decoding: data, as: UTF8.self)
                        throw APIError(message: "HTTP \(http.statusCode)：\(detail)")
                    }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let d = payload.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                              let choices = obj["choices"] as? [[String: Any]],
                              let delta = choices.first?["delta"] as? [String: Any] else { continue }
                        if let s = delta["content"] as? String, !s.isEmpty { cont.yield(.text(s)) }
                        if let tcs = delta["tool_calls"] as? [[String: Any]] {
                            for tc in tcs {
                                let fn = tc["function"] as? [String: Any]
                                cont.yield(.toolDelta(index: (tc["index"] as? Int) ?? 0, id: tc["id"] as? String,
                                                      name: fn?["name"] as? String, args: (fn?["arguments"] as? String) ?? ""))
                            }
                        }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in work.cancel() }
        }
    }

    static func fetchModels(_ provider: Provider) async throws -> [String] {
        guard let url = endpoint(provider.baseURL, "/models") else { throw APIError(message: "服务商地址无效") }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        apply(&req, provider)
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError(message: "HTTP \(http.statusCode)：\(errorMessage(data) ?? "获取失败")")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["data"] as? [[String: Any]] else { throw APIError(message: "返回格式不是 OpenAI 模型列表") }
        return arr.compactMap { $0["id"] as? String }.sorted()
    }
}
