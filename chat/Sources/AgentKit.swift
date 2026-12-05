import SwiftUI
import UserNotifications

// 云端智能体（agent-hub / Hermes）：配置、接口客户端、数据模型。
// 服务器只在 tailnet 内可访问，手机需先连上 Tailscale。
// 管理接口不需要密钥；/v1 对话接口需要 Authorization: Bearer <密钥>。
// 收件箱、草稿等接口的字段名事先不确定，这里一律“宽松解析”，实际返回见「更多 › 诊断」。

struct AgentConfig: Codable, Equatable {
    var baseURL = ""
    var apiKey = ""
    var model = "hermes-agent"
    /// 收到新的主动消息时发本地通知（只在 App 打开 / 回到前台时拉取）
    var notify = false
    /// 已登记到普通聊天里的服务商
    var providerID: UUID?

    init() {}
    enum CodingKeys: String, CodingKey { case baseURL, apiKey, model, notify, providerID }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        baseURL = c.get(.baseURL, ""); apiKey = c.get(.apiKey, ""); model = c.get(.model, "hermes-agent")
        notify = c.get(.notify, false); providerID = try? c.decodeIfPresent(UUID.self, forKey: .providerID)
    }

    /// 去掉用户可能多粘的 /v1、/v1/chat/completions 和结尾斜杠
    var root: String {
        var s = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        for tail in ["/chat/completions", "/v1", "/"] { while s.hasSuffix(tail) { s.removeLast(tail.count) } }
        return s
    }
    var configured: Bool { URL(string: root)?.host != nil }
}

struct AgentError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

// MARK: 宽松 JSON

enum J {
    static func parse(_ data: Data) -> Any? { try? JSONSerialization.jsonObject(with: data) }

    static func str(_ v: Any?) -> String? {
        if let s = v as? String { let t = s.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }
    static func pick(_ d: [String: Any], _ keys: [String]) -> String? {
        for k in keys { if let s = str(d[k]) { return s } }
        return nil
    }
    /// 取出对象数组：根是数组，或在常见字段名下，或任意一个数组字段
    static func list(_ root: Any?, keys: [String]) -> [[String: Any]] {
        if let a = root as? [[String: Any]] { return a }
        guard let d = root as? [String: Any] else { return [] }
        for k in keys {
            if let a = d[k] as? [[String: Any]] { return a }
            if let inner = d[k] as? [String: Any] {
                let r = list(inner, keys: keys)
                if !r.isEmpty { return r }
            }
        }
        for (_, v) in d { if let a = v as? [[String: Any]] { return a } }
        return []
    }
    static func date(_ v: Any?) -> Date? {
        if let n = v as? NSNumber {
            let x = n.doubleValue
            return Date(timeIntervalSince1970: x > 1e11 ? x / 1000 : x)
        }
        guard let s = v as? String else { return nil }
        if let x = Double(s) { return Date(timeIntervalSince1970: x > 1e11 ? x / 1000 : x) }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        let g = DateFormatter(); g.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            g.dateFormat = fmt
            if let d = g.date(from: s) { return d }
        }
        return nil
    }
    static func pretty(_ data: Data) -> String {
        if let o = parse(data), JSONSerialization.isValidJSONObject(o),
           let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            return String(decoding: d, as: UTF8.self)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: 数据模型

struct AgentInboxItem: Identifiable, Hashable {
    var id: String
    var topic: String
    var text: String
    var date: Date?
    var status: String
    var raw: String

    init(_ d: [String: Any], index: Int) {
        text = J.pick(d, ["text", "body", "content", "message", "summary", "detail", "description"]) ?? ""
        topic = J.pick(d, ["topic", "thread", "subject", "title", "source", "channel", "category"]) ?? "消息"
        status = (J.pick(d, ["status", "state", "kind", "type"]) ?? "").lowercased()
        date = J.date(d["created_at"] ?? d["createdAt"] ?? d["time"] ?? d["timestamp"] ?? d["date"] ?? d["ts"])
        id = J.pick(d, ["id", "uuid", "key"]) ?? "i\(index)-\(topic)-\(text.prefix(24))"
        if let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]) { raw = String(decoding: data, as: UTF8.self) } else { raw = "" }
        if text.isEmpty { text = topic; topic = "消息" }
    }

    enum State { case needsYou, done, working, info }
    var state: State {
        let s = status
        if ["need", "pending", "wait", "confirm", "approv", "待", "action"].contains(where: { s.contains($0) }) { return .needsYou }
        if ["done", "complete", "success", "ok", "完成", "finish"].contains(where: { s.contains($0) }) { return .done }
        if ["run", "progress", "work", "watch", "进行", "监控"].contains(where: { s.contains($0) }) { return .working }
        return .info
    }
}

struct AgentDraft: Identifiable, Hashable {
    var id: String
    var kind: String
    var title: String
    var body: String
    var amount: String?
    var url: String?
    var status: String
    var expires: Date?
    var raw: String

    init(_ d: [String: Any], index: Int) {
        kind = (J.pick(d, ["kind", "type", "category", "action"]) ?? "").lowercased()
        title = J.pick(d, ["title", "subject", "name", "summary", "label"]) ?? "待确认"
        body = J.pick(d, ["body", "text", "content", "message", "detail", "description", "summary"]) ?? ""
        if body == title { body = "" }
        let amt = J.pick(d, ["amount", "price", "total", "cost", "fee"])
        if let amt, let cur = J.pick(d, ["currency"]), !amt.contains(cur) { amount = amt + " " + cur } else { amount = amt }
        url = J.pick(d, ["url", "link", "product_url", "productUrl", "href"])
        status = (J.pick(d, ["status", "state"]) ?? "pending").lowercased()
        expires = J.date(d["expires_at"] ?? d["expiresAt"] ?? d["expires"] ?? d["expire"])
        id = J.pick(d, ["id", "uuid", "key"]) ?? "d\(index)-\(title)"
        if let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]) { raw = String(decoding: data, as: UTF8.self) } else { raw = "" }
    }

    /// 还在等你处理
    var isOpen: Bool {
        let s = status
        return !["approv", "reject", "done", "sent", "execut", "cancel", "expire", "snooz", "已"].contains(where: { s.contains($0) })
    }
    var isPurchase: Bool { kind.contains("purchase") || kind.contains("buy") || kind.contains("购") }
    var kindName: String {
        if isPurchase { return "购买" }
        if kind.contains("mail") { return "邮件" }
        if kind.contains("message") || kind.contains("msg") || kind.contains("chat") { return "消息" }
        if kind.contains("action") { return "操作" }
        return kind.isEmpty ? "草稿" : kind
    }
    var kindIcon: String {
        if isPurchase { return "cart" }
        if kind.contains("mail") { return "envelope" }
        if kind.contains("message") || kind.contains("msg") || kind.contains("chat") { return "bubble.left" }
        return "bolt"
    }
}

struct AgentProviderRow: Identifiable, Hashable {
    var id: String
    var name: String
    var model: String
    var detail: String
    init(_ d: [String: Any], index: Int) {
        id = J.pick(d, ["id", "name", "preset"]) ?? "p\(index)"
        name = J.pick(d, ["name", "label", "preset", "id"]) ?? "供应商"
        model = J.pick(d, ["model", "defaultModel"]) ?? ""
        detail = J.pick(d, ["openaiBaseUrl", "baseUrl", "anthropicBaseUrl", "apiKey", "key"]) ?? ""
    }
}

struct AgentMCPRow: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var address: String
    var status: String
    var ok: Bool

    /// 每行 “名字: 地址 - ✔ Connected”
    static func parse(_ text: String) -> [AgentMCPRow] {
        text.split(whereSeparator: \.isNewline).compactMap { sub in
            let line = String(sub).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, let c = line.range(of: ": ") else { return nil }
            let name = String(line[..<c.lowerBound]).trimmingCharacters(in: .whitespaces)
            var rest = String(line[c.upperBound...])
            var status = ""
            if let d = rest.range(of: " - ", options: .backwards) {
                status = String(rest[d.upperBound...]).trimmingCharacters(in: .whitespaces)
                rest = String(rest[..<d.lowerBound])
            }
            guard !name.isEmpty else { return nil }
            let ok = status.contains("✔") || status.lowercased().contains("connected") && !status.lowercased().contains("fail") && !status.contains("✗")
            return AgentMCPRow(name: name, address: rest.trimmingCharacters(in: .whitespaces), status: status, ok: ok)
        }
    }
}

// MARK: 接口客户端

struct HermesClient {
    let root: String
    let key: String

    init?(_ c: AgentConfig) {
        guard c.configured else { return nil }
        root = c.root; key = c.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func url(_ path: String) -> URL? { URL(string: root + path) }

    /// 把网络错误翻译成人话（最常见的原因是没开 Tailscale）
    static func explain(_ e: Error) -> String {
        if let e = e as? AgentError { return e.message }
        if let u = e as? URLError {
            switch u.code {
            case .cannotFindHost, .cannotConnectToHost, .timedOut, .notConnectedToInternet, .networkConnectionLost, .dnsLookupFailed:
                return "连不上服务器。请确认手机已打开 Tailscale 并在线。（\(u.localizedDescription)）"
            case .cancelled: return "已取消"
            default: return u.localizedDescription
            }
        }
        return e.localizedDescription
    }

    @discardableResult
    func send(_ method: String, _ path: String, body: Any? = nil, auth: Bool = false, timeout: TimeInterval = 20) async throws -> (data: Data, status: Int) {
        guard let u = url(path) else { throw AgentError("地址无效") }
        var req = URLRequest(url: u)
        req.httpMethod = method; req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if auth, !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
        } catch { throw AgentError(Self.explain(error)) }
    }

    /// 2xx 才算成功，否则抛出带响应内容的错误
    func ok(_ method: String, _ path: String, body: Any? = nil, auth: Bool = false, timeout: TimeInterval = 20) async throws -> Data {
        let r = try await send(method, path, body: body, auth: auth, timeout: timeout)
        guard (200..<300).contains(r.status) else {
            throw AgentError("HTTP \(r.status)：" + String(String(decoding: r.data, as: UTF8.self).prefix(240)))
        }
        return r.data
    }

    // 草稿动作：先试 /drafts/{id}/{action}，不行再试 /drafts + {id, action}
    func draftAction(_ id: String, _ action: String, extra: [String: Any] = [:]) async throws {
        let enc = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let r = try await send("POST", "/api/hermes/drafts/\(enc)/\(action)", body: extra)
        if (200..<300).contains(r.status) { return }
        guard r.status == 404 || r.status == 405 else {
            throw AgentError("HTTP \(r.status)：" + String(String(decoding: r.data, as: UTF8.self).prefix(240)))
        }
        var b = extra; b["id"] = id; b["action"] = action
        _ = try await ok("POST", "/api/hermes/drafts", body: b)
    }

    // 对话（OpenAI 兼容，流式）
    func chatStream(model: String, messages: [[String: String]]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { cont in
            let work = Task {
                do {
                    guard let u = url("/v1/chat/completions") else { throw AgentError("地址无效") }
                    var req = URLRequest(url: u)
                    req.httpMethod = "POST"; req.timeoutInterval = 180
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
                    let body: [String: Any] = ["model": model, "messages": messages, "stream": true]
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)
                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    let http = resp as? HTTPURLResponse
                    let status = http?.statusCode ?? 0
                    let ctype = http?.value(forHTTPHeaderField: "Content-Type") ?? ""
                    if !(200..<300).contains(status) || ctype.contains("json") {
                        var data = Data()
                        for try await b in bytes { data.append(b); if data.count > 200_000 { break } }
                        guard (200..<300).contains(status) else {
                            throw AgentError("HTTP \(status)：" + String(String(decoding: data, as: UTF8.self).prefix(240)))
                        }
                        if let o = J.parse(data) as? [String: Any],
                           let ch = (o["choices"] as? [[String: Any]])?.first,
                           let t = ((ch["message"] as? [String: Any])?["content"] as? String) ?? (ch["text"] as? String) {
                            cont.yield(t)
                        }
                        cont.finish(); return
                    }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let o = J.parse(Data(payload.utf8)) as? [String: Any] else { continue }
                        if let err = (o["error"] as? [String: Any])?["message"] as? String { throw AgentError(err) }
                        if let ch = (o["choices"] as? [[String: Any]])?.first,
                           let t = (ch["delta"] as? [String: Any])?["content"] as? String, !t.isEmpty {
                            cont.yield(t)
                        }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: AgentError(Self.explain(error)))
                }
            }
            cont.onTermination = { _ in work.cancel() }
        }
    }
}

// MARK: 状态

struct AgentMsg: Identifiable, Hashable {
    var id = UUID()
    var role: String   // user / assistant
    var text: String
}

@MainActor @Observable
final class AgentModel {
    var inbox: [AgentInboxItem] = []
    var drafts: [AgentDraft] = []
    var loading = false
    var error: String?
    var lastFetch: Date?
    /// 各主题里和智能体聊过的内容（只在本次打开期间保留）
    var threads: [String: [AgentMsg]] = [:]

    var openDrafts: [AgentDraft] { drafts.filter { $0.isOpen } }

    struct Group: Identifiable {
        var id: String { topic }
        var topic: String
        var items: [AgentInboxItem]
        var state: AgentInboxItem.State { items.last?.state ?? .info }
        var latest: Date { items.compactMap { $0.date }.max() ?? .distantPast }
    }

    /// 按主题分组，最近有动静的在下面（和聊天一样）
    var groups: [Group] {
        var order: [String] = []
        var map: [String: [AgentInboxItem]] = [:]
        for it in inbox {
            if map[it.topic] == nil { order.append(it.topic) }
            map[it.topic, default: []].append(it)
        }
        let gs = order.map { Group(topic: $0, items: (map[$0] ?? []).sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }) }
        return gs.sorted { $0.latest < $1.latest }
    }

    func refresh(_ cfg: AgentConfig) async {
        guard let c = HermesClient(cfg) else { error = "还没有填写服务器地址（更多 › 连接设置）"; return }
        loading = true; defer { loading = false }
        let a = Task { try await c.ok("GET", "/api/hermes/inbox") }
        let b = Task { try await c.ok("GET", "/api/hermes/drafts") }
        let ra = await a.result, rb = await b.result
        var errs: [String] = []
        switch ra {
        case .success(let d):
            let rows = J.list(J.parse(d), keys: ["items", "inbox", "messages", "data", "list"])
            inbox = rows.enumerated().map { AgentInboxItem($1, index: $0) }
        case .failure(let e): errs.append("收件箱：" + HermesClient.explain(e))
        }
        switch rb {
        case .success(let d):
            let rows = J.list(J.parse(d), keys: ["drafts", "items", "data", "list"])
            drafts = rows.enumerated().map { AgentDraft($1, index: $0) }
        case .failure(let e): errs.append("草稿：" + HermesClient.explain(e))
        }
        error = errs.isEmpty ? nil : errs.joined(separator: "\n")
        if errs.isEmpty { lastFetch = Date() }
        UserDefaults.standard.set(openDrafts.count, forKey: "agent.pending")
    }

    func act(_ cfg: AgentConfig, _ draft: AgentDraft, _ action: String, extra: [String: Any] = [:]) async {
        guard let c = HermesClient(cfg) else { return }
        do {
            try await c.draftAction(draft.id, action, extra: extra)
            Haptic.success()
        } catch {
            self.error = "操作失败：" + HermesClient.explain(error); Haptic.tap()
        }
        await refresh(cfg)
    }
}

// MARK: 主动消息 → 本地通知

@MainActor
enum AgentPoller {
    private static var last = Date.distantPast

    /// App 打开 / 回到前台时拉一次收件箱和草稿；有新的就发本地通知（iOS 不允许常驻后台，这里没有推送）。
    static func poll(_ store: AppStore, force: Bool = false) async {
        let cfg = store.prefs.agent
        guard cfg.configured, let c = HermesClient(cfg) else { return }
        guard force || Date().timeIntervalSince(last) > 60 else { return }
        last = Date()
        var ids: [(String, String)] = []   // (id, 文字)
        if let d = try? await c.ok("GET", "/api/hermes/inbox") {
            for (i, row) in J.list(J.parse(d), keys: ["items", "inbox", "messages", "data", "list"]).enumerated() {
                let it = AgentInboxItem(row, index: i); ids.append(("i:" + it.id, it.text))
            }
        }
        var pending = 0
        if let d = try? await c.ok("GET", "/api/hermes/drafts") {
            for (i, row) in J.list(J.parse(d), keys: ["drafts", "items", "data", "list"]).enumerated() {
                let dr = AgentDraft(row, index: i)
                if dr.isOpen { pending += 1; ids.append(("d:" + dr.id, "待你确认：" + dr.title)) }
            }
        }
        UserDefaults.standard.set(pending, forKey: "agent.pending")
        let ud = UserDefaults.standard
        let seenKey = "agent.seen"
        let seen = Set(ud.stringArray(forKey: seenKey) ?? [])
        let fresh = ids.filter { !seen.contains($0.0) }
        ud.set(Array(Set(ids.map { $0.0 }).union(seen).prefix(600)), forKey: seenKey)
        // 第一次拉取只记录，不通知
        guard !seen.isEmpty, !fresh.isEmpty, cfg.notify else { return }
        let nc = UNUserNotificationCenter.current()
        let st = await nc.notificationSettings()
        guard st.authorizationStatus == .authorized || st.authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = "Lunos"
        content.body = fresh.count == 1 ? String(fresh[0].1.prefix(120)) : "\(fresh.count) 条新消息：" + String(fresh[0].1.prefix(80))
        content.sound = .default
        try? await nc.add(UNNotificationRequest(identifier: "agent-" + UUID().uuidString, content: content,
                                                trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
    }
}

// MARK: 登记成普通聊天里的服务商

extension AppStore {
    /// 把云端 agent 加成一个 OpenAI 兼容服务商，主聊天里也能直接选它。
    @discardableResult
    func registerAgentProvider() -> Bool {
        let cfg = prefs.agent
        guard cfg.configured else { return false }
        var p = providers.first { $0.id == cfg.providerID } ?? Provider()
        if let id = cfg.providerID { p.id = id }
        p.name = "Lunos 智能体"
        p.kind = .openai
        p.baseURL = cfg.root + "/v1"
        p.apiKey = cfg.apiKey
        let m = cfg.model.trimmingCharacters(in: .whitespaces).isEmpty ? "hermes-agent" : cfg.model
        p.models = [m]
        p.group = "智能体"
        p.showUsage = false
        upsert(p)
        prefs.agent.providerID = p.id
        select(p, m)
        return true
    }
}
