import Foundation
import Network

/// 在手机上开一个 OpenAI 兼容的本地接口（同一 Wi-Fi 下的其他设备可调用本地模型）。
final class LocalAPIServer: @unchecked Sendable {
    static let shared = LocalAPIServer()

    struct Resolved: Sendable {
        var path: String
        var params: LocalParams
        var template: String?
        var name: String
    }
    /// 按请求里的模型名解析本地模型；nil 表示用当前选中的
    var resolver: (@Sendable (String?) async -> Resolved?)?
    var modelNames: (@Sendable () async -> [String])?

    private var listener: NWListener?
    var isRunning: Bool { listener != nil }

    func start(port: UInt16) throws {
        stop()
        guard let p = NWEndpoint.Port(rawValue: port) else { throw LLMError(message: "端口无效") }
        let l = try NWListener(using: .tcp, on: p)
        l.newConnectionHandler = { [weak self] c in
            c.start(queue: .global())
            self?.read(c, Data())
        }
        l.start(queue: .global())
        listener = l
    }

    func stop() { listener?.cancel(); listener = nil }

    static func localIP() -> String? {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return nil }
        defer { freeifaddrs(addrs) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let a = ptr {
            let f = a.pointee
            if f.ifa_addr.pointee.sa_family == UInt8(AF_INET), String(cString: f.ifa_name) == "en0" {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(f.ifa_addr, socklen_t(f.ifa_addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                return String(cString: host)
            }
            ptr = f.ifa_next
        }
        return nil
    }

    // MARK: HTTP

    private struct Req { var method: String; var path: String; var body: Data }

    private func read(_ c: NWConnection, _ buf: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            var b = buf
            if let data { b.append(data) }
            if let req = Self.parse(b) {
                Task { await self?.respond(c, req) }
                return
            }
            if done || err != nil { c.cancel(); return }
            self?.read(c, b)
        }
    }

    private static func parse(_ d: Data) -> Req? {
        guard let r = d.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: d[..<r.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var length = 0
        for l in lines.dropFirst() where l.lowercased().hasPrefix("content-length:") {
            length = Int(l.dropFirst(15).trimmingCharacters(in: .whitespaces)) ?? 0
        }
        let body = d[r.upperBound...]
        guard body.count >= length else { return nil }
        return Req(method: String(parts[0]), path: String(parts[1]), body: Data(body.prefix(length)))
    }

    private func send(_ c: NWConnection, _ s: String, final: Bool = false) {
        c.send(content: Data(s.utf8), completion: .contentProcessed { _ in if final { c.cancel() } })
    }

    private func json(_ c: NWConnection, _ obj: Any, status: String = "200 OK") {
        let d = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        send(c, "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(d.count)\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n\(String(decoding: d, as: UTF8.self))", final: true)
    }

    private func respond(_ c: NWConnection, _ req: Req) async {
        let path = req.path.split(separator: "?").first.map(String.init) ?? req.path
        if req.method == "OPTIONS" {
            send(c, "HTTP/1.1 204 No Content\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: *\r\nAccess-Control-Allow-Methods: *\r\nConnection: close\r\n\r\n", final: true)
            return
        }
        if path.hasSuffix("/models") {
            let names = await modelNames?() ?? []
            json(c, ["object": "list", "data": names.map { ["id": $0, "object": "model", "owned_by": "local"] }])
            return
        }
        guard path.hasSuffix("/chat/completions"), req.method == "POST",
              let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
              let raw = obj["messages"] as? [[String: Any]] else {
            json(c, ["error": ["message": "not found"]], status: "404 Not Found"); return
        }
        guard let r = await resolver?(obj["model"] as? String) else {
            json(c, ["error": ["message": "没有可用的本地模型"]], status: "503 Service Unavailable"); return
        }
        var msgs: [ChatMessage] = []
        for m in raw {
            let role = ChatMessage.Role(rawValue: (m["role"] as? String) ?? "user") ?? .user
            var text = ""
            if let s = m["content"] as? String { text = s }
            else if let parts = m["content"] as? [[String: Any]] { text = parts.compactMap { $0["text"] as? String }.joined(separator: "\n") }
            msgs.append(ChatMessage(role: role == .system ? .system : role, text: text))
        }
        var params = r.params
        if let t = obj["temperature"] as? Double { params.temperature = t }
        if let t = obj["top_p"] as? Double { params.topP = t }
        if let t = obj["max_tokens"] as? Int { params.maxTokens = t }
        let streaming = (obj["stream"] as? Bool) ?? false
        let id = "chatcmpl-\(UUID().uuidString.prefix(8))"
        let created = Int(Date().timeIntervalSince1970)

        let stream = LocalLLM.shared.stream(path: r.path, params: params, template: r.template, system: nil, messages: msgs) { _ in }
        if streaming {
            send(c, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n")
            do {
                for try await piece in stream {
                    let chunk: [String: Any] = ["id": id, "object": "chat.completion.chunk", "created": created, "model": r.name,
                                                "choices": [["index": 0, "delta": ["content": piece], "finish_reason": NSNull()]]]
                    let d = (try? JSONSerialization.data(withJSONObject: chunk)) ?? Data()
                    send(c, "data: \(String(decoding: d, as: UTF8.self))\n\n")
                }
            } catch {}
            send(c, "data: [DONE]\n\n", final: true)
        } else {
            var out = ""
            do { for try await piece in stream { out += piece } } catch {
                json(c, ["error": ["message": error.localizedDescription]], status: "500 Internal Server Error"); return
            }
            json(c, ["id": id, "object": "chat.completion", "created": created, "model": r.name,
                     "choices": [["index": 0, "message": ["role": "assistant", "content": out], "finish_reason": "stop"]]])
        }
    }
}
