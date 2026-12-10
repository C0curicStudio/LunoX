import Foundation

struct GenParams {
    var temperature: Double?
    var topP: Double?
    var maxTokens: Int?
    /// 0 自动 1 关闭 2 低 3 中 4 高
    var reasoning = 0
    var effort: String? { reasoning >= 2 && reasoning <= 5 ? ["low", "medium", "high", "xhigh"][reasoning - 2] : nil }
}

/// 多服务商接口：OpenAI 兼容 / Claude / Gemini。
enum ChatAPI {
    struct APIError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    enum Event {
        case text(String)
        case reasoning(String)
        case toolDelta(index: Int, id: String?, name: String?, args: String)
        case usage(input: Int, output: Int)
    }

    // MARK: 通用工具

    private static let rotation = NSLock()
    nonisolated(unsafe) private static var rotateIndex = 0

    /// 额度用完 / 被拒的 Key：到期时间之前不再使用（顺序模式会自动换下一个）
    nonisolated(unsafe) private static var spent: [String: Date] = [:]
    nonisolated(unsafe) private static var lastKey: [UUID: String] = [:]

    static func exhaustedUntil(_ k: String) -> Date? {
        rotation.lock(); defer { rotation.unlock() }
        if let d = spent[k], d > Date() { return d }
        return nil
    }
    static func clearExhausted(_ k: String? = nil) {
        rotation.lock(); defer { rotation.unlock() }
        if let k { spent[k] = nil } else { spent = [:] }
    }

    /// 取下一个 Key。策略 0：顺序——一个用完（额度耗尽 / 失效）再用下一个；1 随机；2 轮询。
    static func nextKey(_ p: Provider) -> String {
        if p.isOAuth { return p.creds?.accessToken ?? "" }
        var ks = p.keys.filter { !p.disabledKeys.contains($0) }
        if ks.isEmpty { ks = p.keys }
        guard !ks.isEmpty else { return "" }
        if !p.multiKey { return ks[0] }
        rotation.lock(); defer { rotation.unlock() }
        let now = Date()
        let live = ks.filter { (spent[$0] ?? .distantPast) <= now }
        let pool = live.isEmpty ? [ks.min { (spent[$0] ?? .distantPast) < (spent[$1] ?? .distantPast) } ?? ks[0]] : live
        let k: String
        switch p.keyStrategy {
        case 1: k = pool.randomElement() ?? pool[0]
        case 2: rotateIndex += 1; k = pool[rotateIndex % pool.count]
        default: k = pool[0]
        }
        lastKey[p.id] = k
        return k
    }

    /// 请求失败后判断是不是“这个 Key 用不了了”，是就记下来（返回 true 表示可以换 Key 重试）。
    static func markIfSpent(_ p: Provider, _ error: Error) -> Bool {
        guard p.multiKey, !p.isOAuth, p.keys.count > 1 else { return false }
        let m = error.localizedDescription.lowercased()
        let quota = ["insufficient", "quota", "balance", "billing", "arrear", "exceeded your", "余额", "额度", "欠费", "充值", "no available", "credit"].contains { m.contains($0) }
        let auth = m.contains("http 401") || m.contains("http 402") || m.contains("http 403")
        let limited = m.contains("http 429")
        guard quota || auth || limited else { return false }
        rotation.lock(); defer { rotation.unlock() }
        guard let k = lastKey[p.id] else { return false }
        spent[k] = Date().addingTimeInterval(quota || auth ? 6 * 3600 : 90)
        return true
    }

    // MARK: 按服务商定制：网络代理 / 自定义请求 / 接口路径 / 图片预算

    nonisolated(unsafe) private static var sessions: [String: URLSession] = [:]

    static func session(_ p: Provider) -> URLSession {
        // 指向 tailnet 的地址（100.x / *.ts.net / MagicDNS 短名）自动走内置 Tailscale 的本机 SOCKS5
        if Tailscale.socksPort > 0, let h = URL(string: p.baseURL)?.host, Tailscale.routes(host: h) {
            let port = Tailscale.socksPort
            rotation.lock(); defer { rotation.unlock() }
            let k = "ts|\(port)"
            if let s = sessions[k] { return s }
            let c = URLSessionConfiguration.default
            c.connectionProxyDictionary = ["SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": port]
            let s = URLSession(configuration: c); sessions[k] = s; return s
        }
        guard p.proxyOn, !p.proxyHost.isEmpty, let port = Int(p.proxyPort.trimmingCharacters(in: .whitespaces)) else { return .shared }
        let k = "\(p.proxyType)|\(p.proxyHost)|\(port)|\(p.proxyUser)"
        rotation.lock(); defer { rotation.unlock() }
        if let s = sessions[k] { return s }
        let c = URLSessionConfiguration.default
        var d: [String: Any] = [:]
        if p.proxyType == 1 {
            d["SOCKSEnable"] = 1; d["SOCKSProxy"] = p.proxyHost; d["SOCKSPort"] = port
            if !p.proxyUser.isEmpty { d["SOCKSUser"] = p.proxyUser; d["SOCKSPassword"] = p.proxyPass }
        } else {
            for (e, h, pt) in [("HTTPEnable", "HTTPProxy", "HTTPPort"), ("HTTPSEnable", "HTTPSProxy", "HTTPSPort")] {
                d[e] = 1; d[h] = p.proxyHost; d[pt] = port
            }
        }
        c.connectionProxyDictionary = d
        let s = URLSession(configuration: c)
        sessions[k] = s
        return s
    }

    /// 自定义请求头 / 请求体字段（覆盖同名项）
    static func applyCustom(_ req: inout URLRequest, _ body: inout [String: Any], _ p: Provider) {
        for line in p.customHeaders.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty { req.setValue(parts[1], forHTTPHeaderField: parts[0]) }
        }
        let t = p.customBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, let o = (try? JSONSerialization.jsonObject(with: Data(t.utf8))) as? [String: Any] {
            for (k, v) in o { body[k] = v }
        }
    }

    /// 接口地址：有自定义路径就用自定义的
    static func chatURL(_ p: Provider, default path: String) -> URL? {
        let c = p.apiPath.trimmingCharacters(in: .whitespaces)
        if c.hasPrefix("http") { return URL(string: c) }
        if c.isEmpty { return endpoint(p.baseURL, path) }
        return URL(string: trimBase(p.baseURL) + (c.hasPrefix("/") ? c : "/" + c))
    }

    static func trimBase(_ base: String) -> String {
        var s = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    static func endpoint(_ base: String, _ path: String) -> URL? {
        let s = trimBase(base)
        if path == "/chat/completions", s.hasSuffix("/chat/completions") { return URL(string: s) }
        return URL(string: s + path)
    }

    private static func errorMessage(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let e = obj["error"] as? [String: Any], let m = e["message"] as? String { return m }
        if let m = obj["error"] as? String { return m }
        return obj["message"] as? String
    }

    private static func openStream(_ req: URLRequest, _ p: Provider) async throws -> URLSession.AsyncBytes {
        let (bytes, resp) = try await session(p).bytes(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var data = Data()
            for try await b in bytes { data.append(b); if data.count > 4000 { break } }
            let detail = errorMessage(data) ?? String(decoding: data, as: UTF8.self)
            throw APIError(message: "HTTP \(http.statusCode)：\(detail)")
        }
        return bytes
    }

    private static func json(_ line: Substring) -> [String: Any]? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" || payload.isEmpty { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any]
    }

    /// 纯文本（文件附件展开，忽略图片）。
    static func textOnly(_ m: ChatMessage) -> String {
        var text = m.text
        for a in m.attachments where a.kind == .file {
            text += "\n\n[附件：\(a.name)]\n```\n\(a.text)\n```"
        }
        return text
    }

    private static func images(_ m: ChatMessage) -> [Data] {
        let side = ReqCtx.maxSide
        return m.attachments.filter { $0.kind == .image }.compactMap { a in
            guard let d = Attachments.imageData(a) else { return nil }
            return side > 0 ? Attachments.resized(d, maxSide: side) : d
        }
    }

    private static func argsObject(_ s: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:]
    }

    // MARK: 入口

    /// 对外入口：转发原始流，同时计量并写入用量记录。
    static func stream(provider: Provider, model: String, system: String?, messages: [ChatMessage],
                       tools: [[String: Any]] = [], params: GenParams = GenParams(),
                       usage tag: UsageTag = UsageTag(kind: "其他")) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { cont in
            let work = ReqCtx.$conv.withValue(tag.convID) { ReqCtx.$maxSide.withValue(provider.imageMaxSide) { Task {
                let meter = UsageMeter(provider: provider, model: model, tag: tag, system: system, messages: messages)
                var attempt = 0
                while true {
                    var emitted = false
                    do {
                        for try await ev in rawStream(provider: provider, model: model, system: system, messages: messages, tools: tools, params: params) {
                            emitted = true
                            meter.see(ev)
                            cont.yield(ev)
                        }
                        meter.finish(error: nil, cancelled: Task.isCancelled)
                        cont.finish()
                    } catch {
                        // 这个 Key 额度用完 / 被拒，还没输出任何内容：自动换下一个 Key 重试
                        attempt += 1
                        if !emitted, !Task.isCancelled, attempt < min(provider.keys.count, 6), markIfSpent(provider, error) { continue }
                        meter.finish(error: error, cancelled: Task.isCancelled || UsageProbe.isCancel(error))
                        cont.finish(throwing: error)
                    }
                    break
                }
            } } }
            cont.onTermination = { _ in work.cancel() }
        }
    }

    private static func rawStream(provider: Provider, model: String, system: String?, messages: [ChatMessage],
                                  tools: [[String: Any]], params: GenParams) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { cont in
            let work = Task {
                do {
                    let rp = await LANRoute.shared.route(try await OAuthService.shared.resolve(provider))
                    if rp.oauth?.usesResponses == true || (rp.kind == .openai && rp.useResponses && rp.oauth == nil) {
                        try await responses(rp, model, system, messages, tools, params, cont)
                        cont.finish(); return
                    }
                    switch rp.kind {
                    case .openai: try await openAI(rp, model, system, messages, tools, params, cont)
                    case .anthropic: try await claude(rp, model, system, messages, tools, params, cont)
                    case .gemini: try await gemini(rp, model, system, messages, tools, params, cont)
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in work.cancel() }
        }
    }

    /// 一次性生成（翻译、自动标题等）。
    static func complete(provider: Provider, model: String, system: String?, prompt: String, kind: String = "其他") async throws -> String {
        var out = ""
        let m = ChatMessage(role: .user, text: prompt)
        for try await ev in stream(provider: provider, model: model, system: system, messages: [m], usage: UsageTag(kind: kind)) {
            if case .text(let t) = ev { out += t }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: OpenAI 兼容

    private static func openAIContent(_ m: ChatMessage) -> Any {
        let text = textOnly(m)
        let imgs = images(m)
        if imgs.isEmpty || m.role != .user { return text }
        var parts: [[String: Any]] = [["type": "text", "text": text.isEmpty ? "请看这张图片" : text]]
        for d in imgs {
            parts.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + d.base64EncodedString()]])
        }
        return parts
    }

    private static func openAI(_ p: Provider, _ model: String, _ system: String?, _ messages: [ChatMessage],
                               _ tools: [[String: Any]], _ gp: GenParams,
                               _ cont: AsyncThrowingStream<Event, Error>.Continuation) async throws {
        guard let url = chatURL(p, default: "/chat/completions") else { throw APIError(message: "服务商地址无效") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let key = nextKey(p)
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        p.oauthHeaders.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        if p.cloud, let c = ReqCtx.conv { req.setValue(c.uuidString, forHTTPHeaderField: "X-Hermes-Session-Id") }   // 让服务器端会话和这个对话一一对应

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
                for tc in m.toolCalls { msgs.append(["role": "tool", "tool_call_id": tc.id, "content": tc.result ?? ""]) }
            } else {
                msgs.append(["role": m.role.rawValue, "content": openAIContent(m)])
            }
        }
        var body: [String: Any] = ["model": model, "messages": msgs, "stream": true]
        if p.showUsage { body["stream_options"] = ["include_usage": true] }
        if let t = gp.temperature { body["temperature"] = t }
        if let t = gp.topP { body["top_p"] = t }
        if let t = gp.maxTokens { body["max_tokens"] = t }
        if p.cacheKey, let c = ReqCtx.conv { body["prompt_cache_key"] = c.uuidString }
        if let e = gp.effort { body["reasoning_effort"] = e }
        if gp.reasoning == 1 {   // 关闭思考：各家写法不同，官方 OpenAI 只认 reasoning_effort，其余兼容接口用 thinking / enable_thinking
            let m = model.lowercased()
            if (URL(string: p.baseURL)?.host ?? "").hasSuffix("openai.com") {
                if m.hasPrefix("gpt-5") { body["reasoning_effort"] = m.contains("5.1") || m.contains("5.2") ? "none" : "minimal" }
                else if m.hasPrefix("o") { body["reasoning_effort"] = "low" }
            } else {
                body["thinking"] = ["type": "disabled"]
                body["enable_thinking"] = false
            }
        }
        if !tools.isEmpty { body["tools"] = tools.map { ["type": "function", "function": $0] as [String: Any] } }
        applyCustom(&req, &body, p)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let bytes = try await openStream(req, p)
        for try await line in bytes.lines {
            guard let obj = json(Substring(line)) else { continue }
            if let u = obj["usage"] as? [String: Any], let i = u["prompt_tokens"] as? Int, let o = u["completion_tokens"] as? Int {
                cont.yield(.usage(input: i, output: o))
            }
            // 云端 Agent 的工具进度事件（Hermes 的 hermes.tool.progress）：显示在思考里，不在本地执行
            if p.cloud, obj["choices"] == nil, let tool = obj["tool"] as? String {
                let tag = (obj["emoji"] as? String) ?? "🔧"
                cont.yield(.reasoning("\(tag) \(tool) \((obj["label"] as? String) ?? "")\n"))
                continue
            }
            guard let choices = obj["choices"] as? [[String: Any]], let delta = choices.first?["delta"] as? [String: Any] else { continue }
            if let s = delta["content"] as? String, !s.isEmpty { cont.yield(.text(s)) }
            if let r = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !r.isEmpty { cont.yield(.reasoning(r)) }
            if let tcs = delta["tool_calls"] as? [[String: Any]] {
                for tc in tcs {
                    let fn = tc["function"] as? [String: Any]
                    cont.yield(.toolDelta(index: (tc["index"] as? Int) ?? 0, id: tc["id"] as? String,
                                          name: fn?["name"] as? String, args: (fn?["arguments"] as? String) ?? ""))
                }
            }
        }
    }

    // MARK: Responses API（ChatGPT 账号 / Grok 账号）

    private static func responses(_ p: Provider, _ model: String, _ system: String?, _ messages: [ChatMessage],
                                  _ tools: [[String: Any]], _ gp: GenParams,
                                  _ cont: AsyncThrowingStream<Event, Error>.Continuation) async throws {
        guard let url = URL(string: trimBase(p.baseURL) + "/responses") else { throw APIError(message: "服务商地址无效") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(nextKey(p))", forHTTPHeaderField: "Authorization")
        p.oauthHeaders.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        if p.oauth == .chatgpt { req.setValue("model=\(model)", forHTTPHeaderField: "x-codex-routing-hint") }

        var input: [[String: Any]] = []
        for m in messages where !(m.role == .assistant && m.text.isEmpty && m.toolCalls.isEmpty) {
            if m.role == .user || m.role == .system {
                var parts: [[String: Any]] = []
                for d in images(m) { parts.append(["type": "input_image", "image_url": "data:image/jpeg;base64," + d.base64EncodedString()]) }
                let t = textOnly(m)
                parts.append(["type": "input_text", "text": t.isEmpty ? "请看这张图片" : t])
                input.append(["type": "message", "role": m.role == .system ? "developer" : "user", "content": parts])
            } else {
                if !m.text.isEmpty { input.append(["type": "message", "role": "assistant", "content": [["type": "output_text", "text": m.text]]]) }
                for tc in m.toolCalls {
                    input.append(["type": "function_call", "call_id": tc.id, "name": tc.name, "arguments": tc.arguments.isEmpty ? "{}" : tc.arguments])
                    input.append(["type": "function_call_output", "call_id": tc.id, "output": tc.result ?? ""])
                }
            }
        }
        var body: [String: Any] = ["model": model, "input": input, "stream": true, "store": false,
                                   "instructions": (system ?? "").trimmingCharacters(in: .whitespacesAndNewlines)]
        if p.oauth == .chatgpt {
            body["include"] = ["reasoning.encrypted_content"]
            if gp.reasoning != 1 { body["reasoning"] = ["effort": gp.effort ?? "medium", "summary": "auto"] }
        } else if let e = gp.effort { body["reasoning"] = ["effort": e] }
        if !tools.isEmpty {
            body["tools"] = tools.map { t -> [String: Any] in
                ["type": "function", "name": t["name"] ?? "", "description": t["description"] ?? "",
                 "parameters": t["parameters"] ?? ["type": "object", "properties": [String: Any]()]]
            }
            body["tool_choice"] = "auto"
        }
        if p.oauth == .grok {
            if let t = gp.temperature { body["temperature"] = t }
            if let t = gp.maxTokens { body["max_output_tokens"] = t }
        }
        applyCustom(&req, &body, p)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let bytes = try await openStream(req, p)
        var callIndex: [Int: Int] = [:]     // output_index -> 工具序号
        for try await line in bytes.lines {
            guard let obj = json(Substring(line)), let type = obj["type"] as? String else { continue }
            switch type {
            case "response.output_text.delta":
                if let d = obj["delta"] as? String { cont.yield(.text(d)) }
            case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
                if let d = obj["delta"] as? String { cont.yield(.reasoning(d)) }
            case "response.output_item.added":
                if let item = obj["item"] as? [String: Any], (item["type"] as? String) == "function_call" {
                    let oi = (obj["output_index"] as? Int) ?? callIndex.count
                    let idx = callIndex.count; callIndex[oi] = idx
                    cont.yield(.toolDelta(index: idx, id: (item["call_id"] as? String) ?? (item["id"] as? String), name: item["name"] as? String, args: (item["arguments"] as? String) ?? ""))
                }
            case "response.function_call_arguments.delta":
                if let d = obj["delta"] as? String, let oi = obj["output_index"] as? Int, let idx = callIndex[oi] {
                    cont.yield(.toolDelta(index: idx, id: nil, name: nil, args: d))
                }
            case "response.completed":
                if let r = obj["response"] as? [String: Any], let u = r["usage"] as? [String: Any],
                   let i = u["input_tokens"] as? Int, let o = u["output_tokens"] as? Int { cont.yield(.usage(input: i, output: o)) }
            case "response.failed", "error":
                let msg = ((obj["response"] as? [String: Any])?["error"] as? [String: Any])?["message"] as? String ?? (obj["message"] as? String) ?? (obj["error"] as? [String: Any])?["message"] as? String
                throw APIError(message: msg ?? "服务返回错误")
            default: break
            }
        }
    }

    // MARK: Claude

    private static func claude(_ p: Provider, _ model: String, _ system: String?, _ messages: [ChatMessage],
                               _ tools: [[String: Any]], _ gp: GenParams,
                               _ cont: AsyncThrowingStream<Event, Error>.Continuation) async throws {
        var base = trimBase(p.baseURL)
        if base.isEmpty { base = "https://api.anthropic.com" }
        let path = base.hasSuffix("/v1") ? "/messages" : "/v1/messages"
        guard let url = p.apiPath.isEmpty ? URL(string: base + path) : chatURL(p, default: path) else { throw APIError(message: "服务商地址无效") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let key = nextKey(p)
        if !key.isEmpty { req.setValue(key, forHTTPHeaderField: "x-api-key") }

        var msgs: [[String: Any]] = []
        for m in messages where m.role != .system && !(m.role == .assistant && m.text.isEmpty && m.toolCalls.isEmpty) {
            if m.role == .user {
                var blocks: [[String: Any]] = []
                for d in images(m) {
                    blocks.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": d.base64EncodedString()]])
                }
                let t = textOnly(m)
                blocks.append(["type": "text", "text": t.isEmpty ? "请看这张图片" : t])
                msgs.append(["role": "user", "content": blocks])
            } else {
                var blocks: [[String: Any]] = []
                if !m.text.isEmpty { blocks.append(["type": "text", "text": m.text]) }
                for tc in m.toolCalls {
                    blocks.append(["type": "tool_use", "id": tc.id, "name": tc.name, "input": argsObject(tc.arguments)])
                }
                msgs.append(["role": "assistant", "content": blocks])
                if !m.toolCalls.isEmpty {
                    msgs.append(["role": "user", "content": m.toolCalls.map { tc in
                        ["type": "tool_result", "tool_use_id": tc.id, "content": tc.result ?? ""] as [String: Any]
                    }])
                }
            }
        }
        var body: [String: Any] = ["model": model, "max_tokens": gp.maxTokens ?? 4096, "messages": msgs, "stream": true]
        var cc: [String: Any] = ["type": "ephemeral"]
        if p.cacheLong { cc["ttl"] = "1h" }
        if let s = system, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body["system"] = p.claudeCache ? ([["type": "text", "text": s, "cache_control": cc]] as [[String: Any]]) : (s as Any)
        }
        if let t = gp.temperature { body["temperature"] = min(t, 1.0) }
        if let t = gp.topP, gp.temperature == nil { body["top_p"] = t }
        if gp.reasoning >= 2, tools.isEmpty {   // 带工具循环时需回传 thinking 签名，这里不支持，故仅无工具时开启
            let budget = [2048, 8192, 24000, 48000][min(gp.reasoning - 2, 3)]
            body["thinking"] = ["type": "enabled", "budget_tokens": budget]
            body["max_tokens"] = max(gp.maxTokens ?? 4096, budget + 2048)
            body.removeValue(forKey: "temperature"); body.removeValue(forKey: "top_p")
        }
        if !tools.isEmpty {
            body["tools"] = tools.map { t -> [String: Any] in
                ["name": t["name"] ?? "", "description": t["description"] ?? "",
                 "input_schema": t["parameters"] ?? ["type": "object", "properties": [String: Any]()]]
            }
            if p.claudeCache, var arr = body["tools"] as? [[String: Any]], !arr.isEmpty {
                arr[arr.count - 1]["cache_control"] = cc
                body["tools"] = arr
            }
        }
        applyCustom(&req, &body, p)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let bytes = try await openStream(req, p)
        var inputTokens = 0
        for try await line in bytes.lines {
            guard let obj = json(Substring(line)), let type = obj["type"] as? String else { continue }
            switch type {
            case "message_start":
                inputTokens = (((obj["message"] as? [String: Any])?["usage"] as? [String: Any])?["input_tokens"] as? Int) ?? 0
            case "content_block_start":
                if let cb = obj["content_block"] as? [String: Any], (cb["type"] as? String) == "tool_use" {
                    cont.yield(.toolDelta(index: (obj["index"] as? Int) ?? 0, id: cb["id"] as? String, name: cb["name"] as? String, args: ""))
                }
            case "content_block_delta":
                guard let d = obj["delta"] as? [String: Any], let dt = d["type"] as? String else { continue }
                if dt == "text_delta", let t = d["text"] as? String { cont.yield(.text(t)) }
                else if dt == "thinking_delta", let t = d["thinking"] as? String { cont.yield(.reasoning(t)) }
                else if dt == "input_json_delta", let t = d["partial_json"] as? String {
                    cont.yield(.toolDelta(index: (obj["index"] as? Int) ?? 0, id: nil, name: nil, args: t))
                }
            case "message_delta":
                if let u = obj["usage"] as? [String: Any], let o = u["output_tokens"] as? Int { cont.yield(.usage(input: inputTokens, output: o)) }
            case "error":
                throw APIError(message: ((obj["error"] as? [String: Any])?["message"] as? String) ?? "Claude 返回错误")
            default: break
            }
        }
    }

    // MARK: Gemini

    private static func cleanSchema(_ v: Any) -> Any {
        if var d = v as? [String: Any] {
            d.removeValue(forKey: "additionalProperties"); d.removeValue(forKey: "$schema")
            return d.mapValues { cleanSchema($0) }
        }
        if let a = v as? [Any] { return a.map { cleanSchema($0) } }
        return v
    }

    private static func gemini(_ p: Provider, _ model: String, _ system: String?, _ messages: [ChatMessage],
                               _ tools: [[String: Any]], _ gp: GenParams,
                               _ cont: AsyncThrowingStream<Event, Error>.Continuation) async throws {
        var base = trimBase(p.baseURL)
        if base.isEmpty { base = "https://generativelanguage.googleapis.com" }
        let prefix = base.contains("/v1") ? "" : "/v1beta"
        guard let url = URL(string: "\(base)\(prefix)/models/\(model):streamGenerateContent?alt=sse") else { throw APIError(message: "服务商地址无效") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = nextKey(p)
        if !key.isEmpty { req.setValue(key, forHTTPHeaderField: "x-goog-api-key") }

        var contents: [[String: Any]] = []
        for m in messages where m.role != .system && !(m.role == .assistant && m.text.isEmpty && m.toolCalls.isEmpty) {
            if m.role == .user {
                var parts: [[String: Any]] = []
                for d in images(m) { parts.append(["inline_data": ["mime_type": "image/jpeg", "data": d.base64EncodedString()]]) }
                let t = textOnly(m)
                parts.append(["text": t.isEmpty ? "请看这张图片" : t])
                contents.append(["role": "user", "parts": parts])
            } else {
                var parts: [[String: Any]] = []
                if !m.text.isEmpty { parts.append(["text": m.text]) }
                for tc in m.toolCalls { parts.append(["functionCall": ["name": tc.name, "args": argsObject(tc.arguments)]]) }
                contents.append(["role": "model", "parts": parts])
                if !m.toolCalls.isEmpty {
                    contents.append(["role": "user", "parts": m.toolCalls.map { tc in
                        ["functionResponse": ["name": tc.name, "response": ["result": tc.result ?? ""]]] as [String: Any]
                    }])
                }
            }
        }
        var body: [String: Any] = ["contents": contents]
        if let s = system, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body["systemInstruction"] = ["parts": [["text": s]]]
        }
        var gc: [String: Any] = [:]
        if let t = gp.temperature { gc["temperature"] = t }
        if let t = gp.topP { gc["topP"] = t }
        if let t = gp.maxTokens { gc["maxOutputTokens"] = t }
        if gp.reasoning == 1 { gc["thinkingConfig"] = ["thinkingBudget": model.lowercased().contains("pro") ? 128 : 0, "includeThoughts": false] }
        if gp.reasoning >= 2 { gc["thinkingConfig"] = ["thinkingBudget": [1024, 8192, 24576, 32768][min(gp.reasoning - 2, 3)], "includeThoughts": true] }
        if !gc.isEmpty { body["generationConfig"] = gc }
        if !tools.isEmpty {
            body["tools"] = [["functionDeclarations": tools.map { cleanSchema($0) }]]
        }
        applyCustom(&req, &body, p)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let bytes = try await openStream(req, p)
        var callIndex = 0
        for try await line in bytes.lines {
            guard let obj = json(Substring(line)) else { continue }
            if let u = obj["usageMetadata"] as? [String: Any], let i = u["promptTokenCount"] as? Int {
                cont.yield(.usage(input: i, output: (u["candidatesTokenCount"] as? Int) ?? 0))
            }
            guard let cands = obj["candidates"] as? [[String: Any]],
                  let parts = (cands.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] else { continue }
            for part in parts {
                if let t = part["text"] as? String {
                    if (part["thought"] as? Bool) == true { cont.yield(.reasoning(t)) } else { cont.yield(.text(t)) }
                } else if let fc = part["functionCall"] as? [String: Any], let name = fc["name"] as? String {
                    let args = (try? JSONSerialization.data(withJSONObject: fc["args"] ?? [String: Any]())).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                    cont.yield(.toolDelta(index: callIndex, id: "call_\(UUID().uuidString.prefix(8))", name: name, args: args))
                    callIndex += 1
                }
            }
        }
    }

    // MARK: 模型列表

    static func fetchModels(_ p0: Provider) async throws -> [String] {
        let p = await LANRoute.shared.route(try await OAuthService.shared.resolve(p0))
        var req: URLRequest
        if let k = p.oauth {
            let suffix = k == .chatgpt ? "/models?client_version=\(OAuthService.codexVersion)" : "/models"
            guard let url = URL(string: trimBase(p.baseURL) + suffix) else { throw APIError(message: "服务商地址无效") }
            req = URLRequest(url: url); req.timeoutInterval = 30
            req.setValue("Bearer \(nextKey(p))", forHTTPHeaderField: "Authorization")
            p.oauthHeaders.forEach { req.setValue($1, forHTTPHeaderField: $0) }
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw APIError(message: "HTTP \(http.statusCode)：\(errorMessage(data) ?? "获取模型失败")")
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw APIError(message: "返回格式无法识别") }
            let rows = ((obj["models"] ?? obj["data"]) as? [[String: Any]]) ?? []
            let meta = ModelCatalog.parse(p.kind, rows), prov = p0
            Task { @MainActor in ModelCatalog.shared.ingest(prov, meta) }
            return rows.compactMap { r -> String? in
                if let v = (r["visibility"] as? String)?.lowercased(), v == "hide" || v == "hidden" { return nil }
                return (r["slug"] as? String) ?? (r["id"] as? String)
            }.sorted()
        }
        switch p.kind {
        case .openai:
            guard let url = endpoint(p.baseURL, "/models") else { throw APIError(message: "服务商地址无效") }
            req = URLRequest(url: url)
            let k = nextKey(p); if !k.isEmpty { req.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization") }
        case .anthropic:
            var base = trimBase(p.baseURL); if base.isEmpty { base = "https://api.anthropic.com" }
            guard let url = URL(string: base + (base.hasSuffix("/v1") ? "/models" : "/v1/models") + "?limit=100") else { throw APIError(message: "服务商地址无效") }
            req = URLRequest(url: url)
            req.setValue(nextKey(p), forHTTPHeaderField: "x-api-key"); req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .gemini:
            var base = trimBase(p.baseURL); if base.isEmpty { base = "https://generativelanguage.googleapis.com" }
            guard let url = URL(string: base + (base.contains("/v1") ? "" : "/v1beta") + "/models?pageSize=200") else { throw APIError(message: "服务商地址无效") }
            req = URLRequest(url: url)
            req.setValue(nextKey(p), forHTTPHeaderField: "x-goog-api-key")
        }
        req.timeoutInterval = 30
        let (data, resp) = try await session(p).data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError(message: "HTTP \(http.statusCode)：\(errorMessage(data) ?? "获取失败")")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw APIError(message: "返回格式无法识别") }
        if p.kind == .gemini, let arr = obj["models"] as? [[String: Any]] {
            let meta = ModelCatalog.parse(.gemini, arr), prov = p
            Task { @MainActor in ModelCatalog.shared.ingest(prov, meta) }
            return arr.compactMap { d in
                guard let n = d["name"] as? String else { return nil }
                if let methods = d["supportedGenerationMethods"] as? [String], !methods.contains("generateContent") { return nil }
                return n.hasPrefix("models/") ? String(n.dropFirst(7)) : n
            }.sorted()
        }
        guard let arr = obj["data"] as? [[String: Any]] else { throw APIError(message: "返回格式无法识别") }
        let meta = ModelCatalog.parse(p.kind, arr), prov = p
        Task { @MainActor in ModelCatalog.shared.ingest(prov, meta) }
        return arr.compactMap { $0["id"] as? String }.sorted()
    }

    // MARK: 图片生成 / 语音合成（OpenAI 兼容）

    static func generateImage(provider p: Provider, prompt: String) async throws -> Data {
        try await UsageProbe.timed(p, model: p.imageModel, kind: "图像") {
            if p.imageModel.isEmpty { throw APIError(message: "请先在服务商设置里填写“绘图模型”") }
            if p.kind == .gemini { return try await MediaGen.geminiImage(p, prompt: prompt) }
            do { return try await generateImageRaw(provider: p, prompt: prompt) }
            catch {
                // 不是标准绘图接口：试试走对话接口出图（OpenRouter 等）
                if let d = try? await MediaGen.chatImage(p, prompt: prompt) { return d }
                throw error
            }
        }
    }

    private static func generateImageRaw(provider p: Provider, prompt: String) async throws -> Data {
        guard !p.imageModel.isEmpty, let url = endpoint(p.baseURL, "/images/generations") else {
            throw APIError(message: "请先在服务商设置里填写“绘图模型”")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let k = nextKey(p); if !k.isEmpty { req.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model": p.imageModel, "prompt": prompt, "n": 1])
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError(message: "HTTP \(http.statusCode)：\(errorMessage(data) ?? "生成失败")")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (obj["data"] as? [[String: Any]])?.first else { throw APIError(message: "返回格式无法识别") }
        if let b64 = first["b64_json"] as? String, let d = Data(base64Encoded: b64) { return d }
        if let u = first["url"] as? String, let url = URL(string: u) {
            return try await URLSession.shared.data(from: url).0
        }
        throw APIError(message: "没有返回图片")
    }

    static func speech(provider p: Provider, model: String, voice: String, text: String) async throws -> Data {
        try await UsageProbe.timed(p, model: model, kind: "语音合成") { try await speechRaw(provider: p, model: model, voice: voice, text: text) }
    }

    private static func speechRaw(provider p: Provider, model: String, voice: String, text: String) async throws -> Data {
        guard let url = endpoint(p.baseURL, "/audio/speech") else { throw APIError(message: "服务商地址无效") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let k = nextKey(p); if !k.isEmpty { req.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "input": String(text.prefix(4000)), "voice": voice])
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError(message: "HTTP \(http.statusCode)：\(errorMessage(data) ?? "合成失败")")
        }
        return data
    }

    static func transcribe(provider p: Provider, model: String, audio: Data, file: String = "audio.m4a", mime: String = "audio/m4a") async throws -> String {
        try await UsageProbe.timed(p, model: model, kind: "语音识别") { try await transcribeRaw(provider: p, model: model, audio: audio, file: file, mime: mime) }
    }

    private static func transcribeRaw(provider p: Provider, model: String, audio: Data, file: String, mime: String) async throws -> String {
        guard let url = endpoint(p.baseURL, "/audio/transcriptions") else { throw APIError(message: "服务商地址无效") }
        let boundary = "luno-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"; req.timeoutInterval = 90
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let k = nextKey(p); if !k.isEmpty { req.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization") }
        var body = Data()
        func field(_ n: String, _ v: String) { body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(n)\"\r\n\r\n\(v)\r\n".utf8)) }
        field("model", model)
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(file)\"\r\nContent-Type: \(mime)\r\n\r\n".utf8))
        body.append(audio)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        req.httpBody = body
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError(message: "HTTP \(http.statusCode)：\(errorMessage(data) ?? "识别失败")")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let t = obj["text"] as? String else {
            throw APIError(message: "返回格式无法识别")
        }
        return t
    }
}
