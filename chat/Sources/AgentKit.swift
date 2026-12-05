import SwiftUI
import UserNotifications
import BackgroundTasks

// 云端智能体（agent-hub / Hermes）：配置、接口客户端、数据模型。
// 服务器只在 tailnet 内可访问，手机需先连上 Tailscale。
// 管理接口不需要密钥；/v1 对话接口需要 Authorization: Bearer <密钥>。
// 收件箱、草稿等接口的字段名事先不确定，这里一律“宽松解析”，实际返回见「更多 › 诊断」。

struct AgentConfig: Codable, Equatable {
    var baseURL = ""
    var apiKey = ""
    var model = "hermes-agent"
    /// 收到新的主动消息时发本地通知（只在 App 打开 / 回到前台时拉取）
    var notify = true
    /// 旧版本登记到普通聊天里的服务商（现在不再登记，只用来识别并隐藏）
    var providerID: UUID?
    /// 本地连过的 API 自动同步到云端
    var syncAPIs = true
    /// 云端 Linux 桌面的网页地址（相对服务器地址），如 noVNC
    var desktopPath = "/vnc.html?autoconnect=true&resize=scale"
    /// Claude Code 的连接方式：空 = 未设置，auto = Claude 订阅，其余 = 服务商 id
    var claudeMode = ""
    /// 云端聊天也带上本地的助手提示词、指令注入、记忆和世界书
    var useLocalInstructions = true

    init() {}
    enum CodingKeys: String, CodingKey { case baseURL, apiKey, model, notify, providerID, claudeMode, useLocalInstructions, syncAPIs, desktopPath }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        baseURL = c.get(.baseURL, ""); apiKey = c.get(.apiKey, ""); model = c.get(.model, "hermes-agent")
        notify = c.get(.notify, true); providerID = try? c.decodeIfPresent(UUID.self, forKey: .providerID)
        claudeMode = c.get(.claudeMode, ""); useLocalInstructions = c.get(.useLocalInstructions, true)
        syncAPIs = c.get(.syncAPIs, true); desktopPath = c.get(.desktopPath, "/vnc.html?autoconnect=true&resize=scale")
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
    /// 把任意 JSON 里的字符串全部摊平
    static func strings(_ v: Any?) -> [String] {
        if let s = v as? String { return [s] }
        if let a = v as? [Any] { return a.flatMap { strings($0) } }
        if let d = v as? [String: Any] { return d.values.flatMap { strings($0) } }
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

struct AgentMsg: Identifiable, Hashable, Codable {
    var id = UUID()
    var role: String   // user / assistant
    var text: String
}

/// 和智能体的一段聊天。有了对话才会出现在侧边栏的对话记录里。
struct AgentThread: Codable, Identifiable, Hashable {
    var id = UUID()
    /// 从收件箱某个主题点进来的，记下主题名
    var topic: String?
    var msgs: [AgentMsg] = []
    var updated = Date()

    var hasChat: Bool { msgs.contains { $0.role == "user" } }
    var title: String {
        if let t = topic, !t.isEmpty { return t }
        let u = msgs.first(where: { $0.role == "user" })?.text ?? "新对话"
        return String(u.replacingOccurrences(of: "\n", with: " ").prefix(20))
    }
}

@MainActor @Observable
final class AgentThreads {
    static let shared = AgentThreads()
    private(set) var items: [AgentThread] = []
    @ObservationIgnored private let fileURL: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("agent-threads.json")
        if let d = try? Data(contentsOf: fileURL), let a = try? JSONDecoder().decode([AgentThread].self, from: d) { items = a }
    }

    /// 侧边栏里显示的：只有真的聊过的
    var visible: [AgentThread] { items.filter { $0.hasChat }.sorted { $0.updated > $1.updated } }
    func thread(_ id: UUID) -> AgentThread? { items.first { $0.id == id } }
    func forTopic(_ t: String) -> AgentThread? { items.first { $0.topic == t && $0.hasChat } }

    func put(_ t: AgentThread) {
        guard t.hasChat else { return }
        var t = t; t.updated = Date()
        if let i = items.firstIndex(where: { $0.id == t.id }) { items[i] = t } else { items.append(t) }
        persist()
    }
    func delete(_ id: UUID) { items.removeAll { $0.id == id }; persist() }

    private func persist() {
        let snap = items, url = fileURL
        DispatchQueue.global(qos: .utility).async {
            if let d = try? JSONEncoder().encode(snap) { try? d.write(to: url, options: [.atomic, .completeFileProtection]) }
        }
    }
}

// MARK: Claude Code 订阅用量

struct UsageRingData: Identifiable, Hashable {
    var id: String
    var label: String
    var percent: Double
    var reset: Date?
}

enum ClaudeUsage {
    /// 服务器可能暴露用量的几个位置（依次试）
    static let paths = ["/api/claude/usage", "/api/usage", "/api/claude/status", "/api/claude"]

    private static func name(_ k: String) -> String {
        let s = k.lowercased()
        if s == "usage" { return "用量" }
        if s.contains("extra") { return "额外用量" }
        if s.contains("five") || s.contains("5h") || s.contains("5_hour") || s.contains("session") { return "5 小时" }
        if s.contains("opus") { return "Opus 每周" }
        if s.contains("sonnet") { return "Sonnet 每周" }
        if s.contains("seven") || s.contains("week") || s.contains("7d") { return "每周" }
        if s.contains("month") { return "每月" }
        return k
    }
    private static func rank(_ l: String) -> Int {
        switch l { case "5 小时": return 0; case "每周": return 1; case "用量": return 0; default: return 2 }
    }

    /// 在返回里找形如 {utilization / percent / used+limit, resets_at} 的块（Anthropic 的 /api/oauth/usage 就是这个形状）
    static func parse(_ root: Any?) -> [UsageRingData] {
        var out: [UsageRingData] = []
        func visit(_ v: Any?, _ key: String, _ depth: Int) {
            guard depth < 5, let d = v as? [String: Any] else { return }
            var pct: Double?
            for k in ["utilization", "percent", "percentage", "used_percent", "usedPercent", "usage_percent"] {
                if let n = d[k] as? NSNumber { pct = n.doubleValue; break }
                if let s = d[k] as? String, let x = Double(s) { pct = x; break }
            }
            if pct == nil, let u = (d["used"] as? NSNumber)?.doubleValue, let l = (d["limit"] as? NSNumber)?.doubleValue, l > 0 { pct = u / l * 100 }
            if let p = pct {
                let k = key.isEmpty ? "usage" : key
                out.append(UsageRingData(id: k, label: name(k), percent: min(100, max(0, p)),
                                         reset: J.date(d["resets_at"] ?? d["resetsAt"] ?? d["reset_at"] ?? d["reset"])))
                return
            }
            for (k, c) in d.sorted(by: { $0.key < $1.key }) { visit(c, k, depth + 1) }
        }
        visit(root, "", 0)
        return out.sorted { rank($0.label) < rank($1.label) }
    }
}

struct UsageRing: View {
    let percent: Double
    var size: CGFloat = 64
    var line: CGFloat = 7
    var showText = true

    private var color: Color { percent >= 90 ? .red : (percent >= 70 ? .orange : Theme.accent) }

    var body: some View {
        ZStack {
            Circle().stroke(Theme.hairline, lineWidth: line)
            Circle().trim(from: 0, to: max(0.001, percent / 100))
                .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if showText {
                Text("\(Int(percent.rounded()))%").font(.system(size: size * 0.26, weight: .semibold)).foregroundStyle(Theme.text)
            }
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.5), value: percent)
    }
}

@MainActor @Observable
final class AgentModel {
    var inbox: [AgentInboxItem] = []
    var drafts: [AgentDraft] = []
    var loading = false
    var error: String?
    var lastFetch: Date?
    /// 云端可用的模型供应商（Hermes 用哪个）
    var cloudProviders: [AgentProviderRow] = []
    var cloudActive = Set<String>()

    func refreshProviders(_ cfg: AgentConfig) async {
        guard let c = HermesClient(cfg) else { return }
        var raw: [[String: Any]] = []
        if let d = try? await c.ok("GET", "/api/providers") { raw = J.list(J.parse(d), keys: ["providers", "items", "data"]) }
        cloudProviders = raw.enumerated().map { AgentProviderRow($1, index: $0) }
        var ids = Set<String>()
        if let d = try? await c.ok("GET", "/api/active"), let o = J.parse(d) as? [String: Any] { ids = Set(J.strings(o["hermes"] ?? o)) }
        for r in raw where (r["active"] as? Bool) == true { if let id = J.pick(r, ["id", "name", "preset"]) { ids.insert(id) } }
        cloudActive = ids
    }

    /// 让 Hermes 改用这个云端供应商（等于“选模型”）
    func useProvider(_ cfg: AgentConfig, _ id: String) async {
        guard let c = HermesClient(cfg) else { return }
        do { _ = try await c.ok("POST", "/api/switch", body: ["target": "hermes", "provider": id]); Haptic.success() }
        catch { self.error = "切换失败：" + HermesClient.explain(error) }
        await refreshProviders(cfg)
    }

    /// Claude Code 是否走 Claude 订阅，以及订阅用量
    var claudeSub = false
    var claudeRings: [UsageRingData] = []
    var claudeNote: String?
    @ObservationIgnored private var claudeFailAt: Date?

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
        await refreshClaude(cfg)
    }

    /// 读 Claude Code 当前连接方式；走订阅时再取用量画圆环
    func refreshClaude(_ cfg: AgentConfig, force: Bool = false) async {
        guard let c = HermesClient(cfg) else { return }
        var mode = cfg.claudeMode
        if let d = try? await c.ok("GET", "/api/active"), let o = J.parse(d) as? [String: Any], let v = o["claude"] {
            let s = J.strings(v)
            if s.contains("auto") { mode = "auto" } else if let f = s.first { mode = f }
        }
        guard mode == "auto" || mode.isEmpty else { claudeSub = false; claudeRings = []; claudeNote = nil; return }
        if !force, let f = claudeFailAt, Date().timeIntervalSince(f) < 300 { return }
        for p in ClaudeUsage.paths {
            guard let d = try? await c.ok("GET", p, timeout: 30) else { continue }
            let r = ClaudeUsage.parse(J.parse(d))
            if !r.isEmpty { claudeRings = r; claudeSub = true; claudeNote = nil; claudeFailAt = nil; return }
        }
        claudeFailAt = Date()
        claudeRings = []
        claudeSub = mode == "auto"
        claudeNote = mode == "auto" ? "服务器还没有提供用量接口（试过 \(ClaudeUsage.paths.joined(separator: "、"))）" : nil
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

// MARK: 主动消息 → 手机通知

extension Notification.Name {
    static let lunoOpenAgent = Notification.Name("lunoOpenAgent")
}

@MainActor
enum AgentPoller {
    private static var last = Date.distantPast

    /// 回到前台：拉收件箱和草稿，有新的发通知，顺便同步 MCP 和 API。
    static func poll(_ store: AppStore, force: Bool = false) async {
        let cfg = store.prefs.agent
        guard cfg.configured else { return }
        guard force || Date().timeIntervalSince(last) > 60 else { return }
        last = Date()
        await check(cfg)
        Task { await MCPSync.run(store) }
        Task { await ProviderSync.run(store) }
    }

    /// 后台刷新（系统给机会时）也走这里：只用缓存的配置，不需要界面。
    static func pollBackground() async {
        guard let d = UserDefaults.standard.data(forKey: "agent.cfg"), let cfg = try? JSONDecoder().decode(AgentConfig.self, from: d), cfg.configured else { return }
        await check(cfg)
    }

    private static func check(_ cfg: AgentConfig) async {
        guard let c = HermesClient(cfg) else { return }
        var ids: [(String, String)] = []   // (id, 文字)
        var ok = false
        if let d = try? await c.ok("GET", "/api/hermes/inbox") {
            ok = true
            for (i, row) in J.list(J.parse(d), keys: ["items", "inbox", "messages", "data", "list"]).enumerated() {
                let it = AgentInboxItem(row, index: i); ids.append(("i:" + it.id, it.text))
            }
        }
        var pending = 0
        if let d = try? await c.ok("GET", "/api/hermes/drafts") {
            ok = true
            for (i, row) in J.list(J.parse(d), keys: ["drafts", "items", "data", "list"]).enumerated() {
                let dr = AgentDraft(row, index: i)
                if dr.isOpen { pending += 1; ids.append(("d:" + dr.id, "待你确认：" + dr.title)) }
            }
        }
        guard ok else { return }
        let ud = UserDefaults.standard
        ud.set(pending, forKey: "agent.pending")
        let seen = Set(ud.stringArray(forKey: "agent.seen") ?? [])
        let fresh = ids.filter { !seen.contains($0.0) }
        ud.set(Array(Set(ids.map { $0.0 }).union(seen).prefix(600)), forKey: "agent.seen")
        // 第一次拉取只记录，不通知
        guard !seen.isEmpty, !fresh.isEmpty, cfg.notify else { return }
        await notify(fresh.count == 1 ? String(fresh[0].1.prefix(120)) : "\(fresh.count) 条新消息：" + String(fresh[0].1.prefix(80)), badge: pending)
    }

    static func requestAuthorization() async {
        let nc = UNUserNotificationCenter.current()
        let st = await nc.notificationSettings()
        if st.authorizationStatus == .notDetermined { _ = try? await nc.requestAuthorization(options: [.alert, .sound, .badge]) }
    }

    static func notify(_ body: String, badge: Int = 0) async {
        let nc = UNUserNotificationCenter.current()
        let st = await nc.notificationSettings()
        guard st.authorizationStatus == .authorized || st.authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = "Lunos"
        content.body = body
        content.sound = .default
        content.userInfo = ["agent": true]
        if badge > 0 { content.badge = NSNumber(value: badge) }
        try? await nc.add(UNNotificationRequest(identifier: "agent-" + UUID().uuidString, content: content,
                                                trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
    }
}

/// 系统后台刷新：App 不在前台时，系统会隔一段时间（不保证，通常十几分钟以上）叫醒一次去拉消息。
enum AgentBG {
    static let id = "app.lunox.agent.poll"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
            guard let t = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            schedule()
            let work = Task { @MainActor in
                await AgentPoller.pollBackground()
                t.setTaskCompleted(success: true)
            }
            t.expirationHandler = { work.cancel() }
        }
    }

    static func schedule() {
        let r = BGAppRefreshTaskRequest(identifier: id)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }
}

// MARK: 云端 agent 不是“模型”：不进模型列表

extension AppStore {
    /// 这个服务商是不是指向云端 agent-hub 本身（地址主机相同）
    func isAgentHub(_ p: Provider) -> Bool {
        let cfg = prefs.agent
        if p.id == cfg.providerID { return true }
        guard cfg.configured, let h = URL(string: cfg.root)?.host?.lowercased(), !h.isEmpty else { return false }
        return URL(string: p.baseURL.trimmingCharacters(in: .whitespaces))?.host?.lowercased() == h
    }

    /// 选模型、切连接方式时能看到的服务商（不含云端 agent 本身）
    var modelProviders: [Provider] { providers.filter { $0.enabled && !isAgentHub($0) } }
}

// MARK: 本地 API → 云端（整合同步）

/// 本地连过的 API（OpenAI 兼容 / Claude）自动同步到云端，Hermes 和 Claude Code 就能直接用同一批。
/// 账号登录（订阅）、Gemini 不同步；同一个地址云端已经有的不重复添加。
@MainActor
enum ProviderSync {
    private static var running = false
    private static var last = Date.distantPast
    private static var pending: Task<Void, Never>?

    private static func norm(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while t.hasSuffix("/") { t.removeLast() }
        return t
    }

    static func schedule(_ store: AppStore) {
        guard store.prefs.agent.configured, store.prefs.agent.syncAPIs else { return }
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            _ = await run(store, force: true)
        }
    }

    @discardableResult
    static func run(_ store: AppStore, force: Bool = false) async -> String {
        let cfg = store.prefs.agent
        guard cfg.configured, cfg.syncAPIs, let c = HermesClient(cfg) else { return "" }
        guard !running else { return "正在同步" }
        guard force || Date().timeIntervalSince(last) > 300 else { return "" }
        running = true; defer { running = false }
        last = Date()

        let before: [[String: Any]]
        do { before = J.list(J.parse(try await c.ok("GET", "/api/providers")), keys: ["providers", "items", "data"]) }
        catch { return "同步失败：" + HermesClient.explain(error) }
        var known = Set<String>()
        for r in before {
            for k in ["openaiBaseUrl", "anthropicBaseUrl", "baseUrl", "baseURL", "url"] { if let v = J.str(r[k]) { known.insert(norm(v)) } }
        }
        let beforeIDs = Set(before.compactMap { J.pick($0, ["id", "name", "preset"]) })

        var pushed: [String] = []
        for p in store.providers where p.enabled && !p.isOAuth && p.kind != .gemini && !store.isAgentHub(p) {
            let base = norm(p.baseURL)
            guard !base.isEmpty, let key = p.keys.first, !known.contains(base) else { continue }
            var body: [String: Any] = ["apiKey": key, "name": p.name.isEmpty ? base : p.name]
            body[p.kind == .anthropic ? "anthropicBaseUrl" : "openaiBaseUrl"] = p.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if let m = p.shownModels.first ?? p.models.first, !m.isEmpty { body["model"] = m }
            if (try? await c.ok("POST", "/api/providers", body: body)) != nil { known.insert(base); pushed.append(p.name.isEmpty ? base : p.name) }
        }
        guard !pushed.isEmpty else { return "已是最新" }

        // Hermes 还没有在用的供应商时，自动让它用刚同步上去的第一个
        if let d = try? await c.ok("GET", "/api/active"), let o = J.parse(d) as? [String: Any], let h = o["hermes"],
           h is NSNull || J.strings(h).isEmpty,
           let after = try? await c.ok("GET", "/api/providers"),
           let new = J.list(J.parse(after), keys: ["providers", "items", "data"]).compactMap({ J.pick($0, ["id", "name", "preset"]) }).first(where: { !beforeIDs.contains($0) }) {
            _ = try? await c.ok("POST", "/api/switch", body: ["target": "hermes", "provider": new])
        }
        return "已同步到云端：" + pushed.joined(separator: "、")
    }
}

// MARK: 本地 ⇄ 云端 MCP 自动同步

/// 本地的 MCP 连接器和云端智能体的 MCP 合成一份：本地新增的传到云端，云端新增的拉到本地，
/// 删除也互相带上（只限同步过的）。带令牌的默认不上传，在 MCP 页里单独打开才会传。
@MainActor
enum MCPSync {
    private static var running = false
    private static var last = Date.distantPast
    private static var pending: Task<Void, Never>?
    private static let key = "agent.mcp.synced"

    static func secretFree(_ s: MCPServer) -> Bool {
        let u = s.url.lowercased()
        return s.headers.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && s.oauthToken == nil
            && !u.contains("key=") && !u.contains("token=") && !s.url.contains("{")
    }

    static func shouldSync(_ s: MCPServer) -> Bool {
        guard s.enabled, s.url.hasPrefix("http"), !s.name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        if let v = s.cloudSync { return v }
        return secretFree(s)
    }

    private static func headerDict(_ s: MCPServer) -> [String: String] {
        var out: [String: String] = [:]
        for line in s.headers.split(separator: "\n") {
            let p = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if p.count == 2, !p[0].isEmpty { out[p[0]] = p[1] }
        }
        return out
    }

    /// 本地改动后稍等一下再同步（编辑过程中不要频繁上传）
    static func schedule(_ store: AppStore) {
        guard store.prefs.agent.configured else { return }
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            _ = await run(store, force: true)
        }
    }

    @discardableResult
    static func run(_ store: AppStore, force: Bool = false) async -> String {
        let cfg = store.prefs.agent
        guard cfg.configured, let c = HermesClient(cfg) else { return "还没有填写服务器地址" }
        guard !running else { return "正在同步" }
        guard force || Date().timeIntervalSince(last) > 300 else { return "" }
        running = true; defer { running = false }
        last = Date()

        let text: String
        do {
            let d = try await c.ok("GET", "/api/mcp", timeout: 45)
            if let o = J.parse(d) as? [String: Any], let t = o["text"] as? String { text = t } else { text = String(decoding: d, as: UTF8.self) }
        } catch { return "同步失败：" + HermesClient.explain(error) }

        let cloud = AgentMCPRow.parse(text)
        let cloudNames = Set(cloud.map { $0.name }), cloudURLs = Set(cloud.map { $0.address })
        var synced = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        var log: [String] = []
        var localChanged = false
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s }

        // 1. 本地删了（或不再同步）的 → 云端也删
        for n in Array(synced) {
            let local = store.mcpServers.first { $0.name == n }
            if local == nil || !shouldSync(local!) {
                if cloudNames.contains(n), (try? await c.ok("DELETE", "/api/mcp?name=\(enc(n))", timeout: 45)) != nil { log.append("云端移除 \(n)") }
                synced.remove(n)
            }
        }
        // 2. 云端删了的 → 本地也删（云端列表为空多半是读取异常，不动）
        if !cloud.isEmpty {
            for s in store.mcpServers where synced.contains(s.name) && !cloudNames.contains(s.name) && !cloudURLs.contains(s.url) {
                store.mcpServers.removeAll { $0.id == s.id }; synced.remove(s.name); localChanged = true; log.append("本地移除 \(s.name)")
            }
        }
        // 3. 本地 → 云端
        for s in store.mcpServers where shouldSync(s) && !cloudNames.contains(s.name) && !cloudURLs.contains(s.url) {
            var body: [String: Any] = ["name": s.name, "url": s.url]
            let h = headerDict(s)
            if !h.isEmpty { body["headers"] = h }
            if (try? await c.ok("POST", "/api/mcp", body: body, timeout: 45)) != nil { synced.insert(s.name); log.append("上传 \(s.name)") }
            else { log.append("上传失败 \(s.name)") }
        }
        // 4. 云端 → 本地
        for r in cloud where r.address.hasPrefix("http") && !store.mcpServers.contains(where: { $0.name == r.name || $0.url == r.address }) {
            var s = MCPServer(name: r.name, url: r.address, headers: "", enabled: true)
            s.logo = SiteLogo.domain(of: r.address)
            s.cloudSync = true
            store.mcpServers.append(s); synced.insert(r.name); localChanged = true; log.append("拉取 \(r.name)")
        }
        UserDefaults.standard.set(Array(synced), forKey: key)
        if localChanged { store.save() }
        return log.isEmpty ? "已是最新" : log.joined(separator: "、")
    }
}
