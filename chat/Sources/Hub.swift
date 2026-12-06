import SwiftUI
import UserNotifications
import BackgroundTasks

// 云端 agent-hub（Hermes）：管理接口客户端、API 同步、MCP / 技能同步、Claude 订阅用量、主动消息通知。
// 服务器只在 tailnet 内可访问；/api/* 管理接口不需要密钥，/v1 对话接口需要 Bearer 密钥。
// 接口返回的字段名事先不确定，这里一律“宽松解析”。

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

    static func list(_ root: Any?, keys: [String]) -> [[String: Any]] {
        if let a = root as? [Any] { return a.compactMap { $0 as? [String: Any] } }
        guard let d = root as? [String: Any] else { return [] }
        for k in keys {
            if let a = d[k] as? [Any] { return a.compactMap { $0 as? [String: Any] } }
            if let m = d[k] as? [String: Any], !m.isEmpty, m.values.allSatisfy({ $0 is [String: Any] }) {
                var out: [[String: Any]] = []
                for (key, val) in m.sorted(by: { $0.key < $1.key }) {
                    var r = val as? [String: Any] ?? [:]
                    if r["id"] == nil { r["id"] = key }
                    out.append(r)
                }
                return out
            }
        }
        return []
    }

    static func strings(_ v: Any?) -> [String] {
        if let s = str(v) { return [s] }
        if let a = v as? [Any] { return a.flatMap { strings($0) } }
        if let d = v as? [String: Any], let s = pick(d, ["id", "name", "preset", "provider"]) { return [s] }
        return []
    }

    static func date(_ v: Any?) -> Date? {
        if let n = v as? NSNumber {
            let x = n.doubleValue
            return Date(timeIntervalSince1970: x > 1e12 ? x / 1000 : x)
        }
        guard let s = v as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

struct HubError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

// MARK: 管理接口客户端

/// 指向 tailnet 的地址走内置 Tailscale 的本机 SOCKS5，其余用系统默认
enum HubNet {
    nonisolated(unsafe) private static var cached: (port: Int, session: URLSession)?

    static func session(host: String?) -> URLSession {
        guard Tailscale.socksPort > 0, let h = host, Tailscale.routes(host: h) else { return .shared }
        let port = Tailscale.socksPort
        if let c = cached, c.port == port { return c.session }
        let cfg = URLSessionConfiguration.default
        cfg.connectionProxyDictionary = ["SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": port]
        let s = URLSession(configuration: cfg)
        cached = (port, s)
        return s
    }
}

struct HubClient {
    let root: String
    let key: String

    var host: String? { URL(string: root)?.host }
    var session: URLSession { HubNet.session(host: host) }
    /// http(s) → ws(s)
    var wsRoot: String { root.replacingOccurrences(of: "https://", with: "wss://").replacingOccurrences(of: "http://", with: "ws://") }

    /// 云端连接（Provider.cloud）→ 管理接口。管理地址没填就用对话地址去掉 /v1。
    init?(_ p: Provider?) {
        guard let p, p.cloud else { return nil }
        var s = (p.hubURL.trimmingCharacters(in: .whitespaces).isEmpty ? p.baseURL : p.hubURL).trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://"), !s.isEmpty { s = "http://" + s }
        for tail in ["/chat/completions", "/v1", "/"] { while s.hasSuffix(tail) { s.removeLast(tail.count) } }
        guard URL(string: s)?.host != nil else { return nil }
        root = s; key = p.keys.first ?? ""
    }

    init?(root: String, key: String) {
        guard URL(string: root)?.host != nil else { return nil }
        self.root = root; self.key = key
    }

    static func explain(_ e: Error) -> String {
        if let e = e as? HubError { return e.message }
        if let u = e as? URLError {
            switch u.code {
            case .cannotFindHost, .cannotConnectToHost, .timedOut, .notConnectedToInternet, .networkConnectionLost, .dnsLookupFailed:
                return "连不上服务器，请确认 Tailscale 已连接。（\(u.localizedDescription)）"
            case .cancelled: return "已取消"
            default: return u.localizedDescription
            }
        }
        return e.localizedDescription
    }

    @discardableResult
    func send(_ method: String, _ path: String, body: Any? = nil, auth: Bool = false, timeout: TimeInterval = 20) async throws -> (data: Data, status: Int) {
        guard let u = URL(string: root + path) else { throw HubError("地址无效") }
        var req = URLRequest(url: u)
        req.httpMethod = method; req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if auth, !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if let h = host, Tailscale.routes(host: h) { await Tailscale.shared.ensureRunning() }
        do {
            let (data, resp) = try await session.data(for: req)
            return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
        } catch { throw HubError(Self.explain(error)) }
    }

    func ok(_ method: String, _ path: String, body: Any? = nil, auth: Bool = false, timeout: TimeInterval = 20) async throws -> Data {
        let r = try await send(method, path, body: body, auth: auth, timeout: timeout)
        guard (200..<300).contains(r.status) else {
            throw HubError("HTTP \(r.status)：" + String(String(decoding: r.data, as: UTF8.self).prefix(200)))
        }
        return r.data
    }

    /// 草稿动作：approve / reject / snooze（带 minutes）。过期的草稿批准会返回 410。
    func draftAction(_ id: String, _ action: String, minutes: Int? = nil) async throws {
        let enc = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        var body: [String: Any] = [:]
        if let minutes { body["minutes"] = minutes }
        let r = try await send("POST", "/api/hermes/drafts/\(enc)/\(action)", body: body)
        if r.status == 410 { throw HubError("这条草稿已过期") }
        guard (200..<300).contains(r.status) else { throw HubError("HTTP \(r.status)：" + String(String(decoding: r.data, as: UTF8.self).prefix(200))) }
    }
}

extension AppStore {
    /// 云端连接（对话用的 Provider，不是模型）
    var hubProvider: Provider? { providers.first { $0.cloud } }
    var hubClient: HubClient? { HubClient(hubProvider) }
}

// MARK: 云端可选的模型供应商（和本地 API 同步）

struct HubProviderRow: Identifiable, Hashable {
    var id: String
    var name: String
    var model: String
    var active: Bool
}

@MainActor @Observable
final class HubModel {
    static let shared = HubModel()
    var rows: [HubProviderRow] = []
    var loading = false
    var error: String?
    var note: String?

    var activeName: String? { rows.first { $0.active }?.name }

    func refresh(_ p: Provider?) async {
        guard let c = HubClient(p) else { return }
        loading = true; defer { loading = false }
        do {
            let d = try await c.ok("GET", "/api/providers")
            let raw = J.list(J.parse(d), keys: ["providers", "items", "data"])
            var active = Set<String>()
            if let a = try? await c.ok("GET", "/api/active"), let o = J.parse(a) as? [String: Any] { active = Set(J.strings(o["hermes"] ?? o)) }
            rows = raw.enumerated().map { i, r in
                let id = J.pick(r, ["id", "name", "preset"]) ?? "\(i)"
                let on = (r["active"] as? Bool) == true || active.contains(id)
                return HubProviderRow(id: id, name: J.pick(r, ["name", "label", "preset", "id"]) ?? id, model: J.pick(r, ["model", "defaultModel"]) ?? "", active: on)
            }
            error = nil
        } catch { self.error = HubClient.explain(error) }
    }

    /// 让 Hermes 改用这个云端供应商（等于“选模型”）
    func use(_ p: Provider?, _ id: String) async {
        guard let c = HubClient(p) else { return }
        do { _ = try await c.ok("POST", "/api/switch", body: ["target": "hermes", "provider": id]); Haptic.success(); error = nil }
        catch { self.error = "切换失败：" + HubClient.explain(error) }
        await refresh(p)
    }
}

// MARK: 本地 API → 云端

/// 本地连过的 API（OpenAI 兼容 / Claude）自动同步到云端，Hermes 就能直接用。
/// 账号登录（订阅）、Gemini 不同步；同一个地址云端已经有的不重复添加。
enum ProviderSync {
    private static func norm(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while t.hasSuffix("/") { t.removeLast() }
        return t
    }

    @MainActor
    static func run(_ store: AppStore, _ c: HubClient) async -> String {
        let before: [[String: Any]]
        do { before = J.list(J.parse(try await c.ok("GET", "/api/providers")), keys: ["providers", "items", "data"]) }
        catch { return "API 同步失败：" + HubClient.explain(error) }
        var known = Set<String>()
        for r in before {
            for k in ["openaiBaseUrl", "anthropicBaseUrl", "baseUrl", "baseURL", "url"] { if let v = J.str(r[k]) { known.insert(norm(v)) } }
        }
        let beforeIDs = Set(before.compactMap { J.pick($0, ["id", "name", "preset"]) })

        var pushed: [String] = []
        for p in store.providers where p.enabled && !p.cloud && p.oauth == nil && p.kind != .gemini {
            let base = norm(p.baseURL)
            guard !base.isEmpty, let key = p.keys.first, !known.contains(base) else { continue }
            var body: [String: Any] = ["apiKey": key, "name": p.name.isEmpty ? base : p.name]
            body[p.kind == .anthropic ? "anthropicBaseUrl" : "openaiBaseUrl"] = p.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if let m = p.shownModels.first ?? p.models.first, !m.isEmpty { body["model"] = m }
            if (try? await c.ok("POST", "/api/providers", body: body)) != nil { known.insert(base); pushed.append(p.name.isEmpty ? base : p.name) }
        }
        guard !pushed.isEmpty else { return "API 已是最新" }

        // Hermes 还没有在用的供应商时，自动让它用刚同步上去的第一个
        if let d = try? await c.ok("GET", "/api/active"), let o = J.parse(d) as? [String: Any], let h = o["hermes"],
           h is NSNull || J.strings(h).isEmpty,
           let after = try? await c.ok("GET", "/api/providers"),
           let new = J.list(J.parse(after), keys: ["providers", "items", "data"]).compactMap({ J.pick($0, ["id", "name", "preset"]) }).first(where: { !beforeIDs.contains($0) }) {
            _ = try? await c.ok("POST", "/api/switch", body: ["target": "hermes", "provider": new])
        }
        return "API 已同步：" + pushed.joined(separator: "、")
    }
}

// MARK: 本地 ⇄ 云端 连接器 / 技能 / API 一并同步

@MainActor @Observable
final class CloudSync {
    static let shared = CloudSync()
    var note = ""
    var running = false
    private let sigKey = "cloudSync.sig"

    static func signature(_ s: AppStore) -> String {
        var h = Hasher()
        for m in s.mcpServers { h.combine(m.id); h.combine(m.url); h.combine(m.headers); h.combine(m.enabled); h.combine(m.oauthToken) }
        for k in s.prefs.skills { h.combine(k.id); h.combine(k.content); h.combine(k.enabled); h.combine(k.summary) }
        for p in s.providers where !p.cloud { h.combine(p.id); h.combine(p.baseURL); h.combine(p.apiKey); h.combine(p.enabled) }
        return String(h.finalize())
    }

    /// 本地和云端的 API、连接器（含自定义）、技能保持一致。force = 手动触发。
    func run(_ store: AppStore, force: Bool = false) async {
        guard !running else { return }
        let hub = store.hubClient
        guard hub != nil || DevServer.shared.configured else { return }
        let sig = Self.signature(store) + (store.hubProvider?.baseURL ?? "") + DevServer.shared.host
        if !force, UserDefaults.standard.string(forKey: sigKey) == sig { return }
        running = true; defer { running = false }
        var notes: [String] = []
        if let hub {
            notes.append(await ProviderSync.run(store, hub))
            notes.append(await Self.pushMCP(store, hub))
        }
        if DevServer.shared.configured {
            notes.append(await DevServer.shared.syncConnectors(store.mcpServers))
            notes.append(await DevServer.shared.syncSkills(store.prefs.skills))
        }
        note = notes.filter { !$0.isEmpty }.joined(separator: "；")
        if !notes.contains(where: { $0.contains("失败") }) { UserDefaults.standard.set(sig, forKey: sigKey) }
        await HubModel.shared.refresh(store.hubProvider)
    }

    /// 反过来：把云端 Hermes 上已有的 MCP 连接器拉到本地（按地址去重）
    static func pullMCP(_ store: AppStore, _ c: HubClient) async -> String {
        guard let d = try? await c.ok("GET", "/api/mcp", timeout: 30) else { return "读取云端连接器失败" }
        var found: [(name: String, url: String)] = []
        let root = J.parse(d)
        let rows = J.list(root, keys: ["servers", "mcp", "items", "data", "list"])
        if !rows.isEmpty {
            for r in rows { if let u = J.pick(r, ["url", "endpoint", "address"]), u.hasPrefix("http") { found.append((J.pick(r, ["name", "id", "title"]) ?? (URL(string: u)?.host ?? "连接器"), u)) } }
        } else {
            var text = String(decoding: d, as: UTF8.self)
            if let o = root as? [String: Any], let t = o["text"] as? String { text = t }
            let re = try? NSRegularExpression(pattern: "https?://[^\\s,)\"'>\\]]+")
            for line in text.components(separatedBy: "\n") {
                let ns = line as NSString
                guard let m = re?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
                let u = ns.substring(with: m.range)
                var n = ns.substring(to: m.range.location)
                n = n.trimmingCharacters(in: CharacterSet(charactersIn: " -*•:：=[]()·\t"))
                found.append((n.isEmpty ? (URL(string: u)?.host ?? "连接器") : n, u))
            }
        }
        var added = 0
        for f in found where !store.mcpServers.contains(where: { $0.url == f.url }) {
            var s = MCPServer(); s.name = f.name; s.url = f.url; s.enabled = true
            store.mcpServers.append(s); added += 1
        }
        if added > 0 { store.save() }
        return found.isEmpty ? "云端还没有连接器" : (added > 0 ? "已从云端拉取 \(added) 个连接器到本地" : "本地已经有云端的全部连接器")
    }

    /// Hermes 的 MCP：POST /api/mcp（云端按名字/地址去重）
    static func pushMCP(_ store: AppStore, _ c: HubClient) async -> String {
        var text = ""
        if let d = try? await c.ok("GET", "/api/mcp", timeout: 30) {
            if let o = J.parse(d) as? [String: Any], let t = o["text"] as? String { text = t } else { text = String(decoding: d, as: UTF8.self) }
        }
        var n = 0, bad = 0
        for s in store.mcpServers where s.enabled && s.url.hasPrefix("http") && !s.name.isEmpty {
            if text.contains(s.url) { continue }
            var body: [String: Any] = ["name": s.name, "url": s.url]
            var h: [String: String] = [:]
            for line in s.headers.split(separator: "\n") {
                let p = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if p.count == 2, !p[0].isEmpty { h[p[0]] = p[1] }
            }
            if let t = s.oauthToken, h["Authorization"] == nil { h["Authorization"] = "Bearer " + t }
            if !h.isEmpty { body["headers"] = h }
            if (try? await c.ok("POST", "/api/mcp", body: body, timeout: 30)) != nil { n += 1 } else { bad += 1 }
        }
        if bad > 0 { return "Hermes 连接器 \(bad) 个上传失败" }
        return n > 0 ? "Hermes 连接器 +\(n)" : ""
    }
}

// MARK: Claude 订阅用量

struct UsageRingData: Identifiable, Hashable {
    var id: String
    var label: String
    var percent: Double
    var reset: Date?
}

enum ClaudeUsage {
    private static func name(_ k: String) -> String {
        let s = k.lowercased()
        if s.contains("extra") { return "额外用量" }
        if s.contains("five") || s.contains("5h") || s.contains("5_hour") || s.contains("session") { return "5 小时" }
        if s.contains("opus") { return "Opus 每周" }
        if s.contains("sonnet") { return "Sonnet 每周" }
        if s.contains("seven") || s.contains("week") || s.contains("7d") { return "每周" }
        if s.contains("month") { return "每月" }
        return k
    }
    private static func rank(_ l: String) -> Int {
        switch l { case "5 小时": return 0; case "每周": return 1; default: return 2 }
    }

    /// 找形如 {utilization / percent, resets_at} 的块（Anthropic 的 /api/oauth/usage 就是这个形状）
    static func parse(_ root: Any?) -> [UsageRingData] {
        var out: [UsageRingData] = []
        func visit(_ v: Any?, _ key: String, _ depth: Int) {
            guard depth < 5, let d = v as? [String: Any] else { return }
            var pct: Double?
            for k in ["utilization", "percent", "percentage", "used_percent", "usedPercent"] {
                if let n = d[k] as? NSNumber { pct = n.doubleValue; break }
                if let s = d[k] as? String, let x = Double(s) { pct = x; break }
            }
            if let p = pct {
                let k = key.isEmpty ? "usage" : key
                out.append(UsageRingData(id: k, label: name(k), percent: min(100, max(0, p)), reset: J.date(d["resets_at"] ?? d["resetsAt"] ?? d["reset_at"])))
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
final class ClaudeUsageModel {
    static let shared = ClaudeUsageModel()
    var rings: [UsageRingData] = []
    var plan = ""
    var error: String?
    var loading = false
    var last: Date?

    /// 服务器上的 Claude Code 没有设置 API 令牌 = 走订阅
    var isSubscription: Bool { DevServer.shared.configured && DevServer.shared.status?.claudeAPI == false }

    func refresh(force: Bool = false) async {
        let dev = DevServer.shared
        guard dev.configured, !loading else { return }
        if !force, let l = last, Date().timeIntervalSince(l) < 120 { return }
        loading = true; defer { loading = false }
        if dev.status == nil { await dev.refresh() }
        guard isSubscription else { rings = []; error = nil; last = Date(); return }
        let r = await dev.claudeUsage()
        rings = r.rings; plan = r.plan; error = r.error; last = Date()
    }
}

/// 订阅用量卡片：每个窗口一个圆环
struct UsageCard: View {
    @State private var model = ClaudeUsageModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Claude 订阅用量" + (model.plan.isEmpty ? "" : " · " + model.plan.capitalized), systemImage: "gauge.with.dots.needle.50percent")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                if model.loading { ProgressView().controlSize(.small) }
                else { Button { Haptic.tap(); Task { await model.refresh(force: true) } } label: { Image(systemName: "arrow.clockwise").foregroundStyle(Theme.secondary) } }
            }
            if model.rings.isEmpty {
                Text(model.error ?? "暂无数据").font(.system(size: 13)).foregroundStyle(Theme.secondary)
            } else {
                HStack(spacing: 18) {
                    ForEach(model.rings) { r in
                        VStack(spacing: 6) {
                            UsageRing(percent: r.percent, size: 62, line: 6)
                            Text(r.label).font(.system(size: 12)).foregroundStyle(Theme.text)
                            if let d = r.reset { Text(Self.resetText(d)).font(.system(size: 11)).foregroundStyle(Theme.secondary) }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .task { await model.refresh() }
    }

    static func resetText(_ d: Date) -> String {
        let s = Int(d.timeIntervalSinceNow)
        if s <= 0 { return "即将重置" }
        if s < 3600 { return "\(s / 60) 分钟后重置" }
        if s < 86400 { return "\(s / 3600) 小时后重置" }
        return "\(s / 86400) 天后重置"
    }
}

/// 顶栏上的小圆环（只显示最紧张的那个窗口）
struct UsageMini: View {
    @State private var model = ClaudeUsageModel.shared

    var body: some View {
        Group {
            if model.isSubscription, let r = model.rings.first {
                UsageRing(percent: r.percent, size: 24, line: 3, showText: false)
            }
        }
        .task { await model.refresh() }
    }
}

// MARK: 主动消息（收件箱 / 草稿）→ Lunos 对话 + 手机通知

struct HubDraft: Identifiable, Hashable {
    var id: String
    var title: String
    var body: String
    var status: String
    var expires: Date?
    var payUrl: String?

    init(_ r: [String: Any], index: Int) {
        id = J.pick(r, ["id", "uuid", "key"]) ?? "d\(index)"
        var t = J.pick(r, ["title", "subject", "summary", "name", "kind", "type"]) ?? "待确认的草稿"
        if let to = J.pick(r, ["to"]) { t += " → " + to }
        title = t
        body = J.pick(r, ["body", "text", "content", "message", "detail", "description"]) ?? ""
        status = (J.pick(r, ["status", "state"]) ?? "pending").lowercased()
        expires = J.date(r["expiresAt"] ?? r["expires_at"])
        payUrl = J.pick(r, ["payUrl", "pay_url"])
    }

    var open: Bool { status == "pending" }
}

@MainActor @Observable
final class HubDrafts {
    static let shared = HubDrafts()
    var items: [HubDraft] = []
    var error: String?
    var loaded = false
    var open: [HubDraft] { items.filter { $0.open } }

    func refresh(_ p: Provider?) async {
        guard let c = HubClient(p) else { return }
        do {
            let d = try await c.ok("GET", "/api/hermes/drafts?status=pending")
            items = J.list(J.parse(d), keys: ["drafts", "items", "data", "list"]).enumerated().map { HubDraft($1, index: $0) }
            error = nil; loaded = true
        } catch { self.error = HubClient.explain(error) }
    }

    func act(_ p: Provider?, _ d: HubDraft, _ action: String, minutes: Int? = nil) async {
        guard let c = HubClient(p) else { return }
        do { try await c.draftAction(d.id, action, minutes: minutes); Haptic.success(); error = nil } catch { self.error = HubClient.explain(error) }
        await refresh(p)
    }
}

/// 收件箱一条：早报、晚间复习、任务结果、草稿提醒都在这里
struct HubInboxItem {
    var id: String
    var rawID: String
    var ts: String
    var text: String
    var draftId: String?

    init?(_ r: [String: Any], index: Int) {
        let title = J.pick(r, ["title"]) ?? "", body = J.pick(r, ["body", "text", "content", "message"]) ?? ""
        guard !(title.isEmpty && body.isEmpty) else { return nil }
        ts = J.pick(r, ["ts", "time", "created_at"]) ?? ""
        rawID = J.pick(r, ["id", "uuid"]) ?? ""
        id = "i:" + (rawID.isEmpty ? "\(ts)\(index)" : rawID)
        text = title.isEmpty ? body : (body.isEmpty ? "**\(title)**" : "**\(title)**\n\n\(body)")
        draftId = J.pick(r, ["draftId", "draft_id"])
    }

    static func fetch(_ c: HubClient, since: String?) async -> [HubInboxItem]? {
        var path = "/api/hermes/inbox"
        if let since, !since.isEmpty {
            path += "?since=" + (since.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? since).replacingOccurrences(of: "+", with: "%2B")
        } else { path += "?unread=1" }
        guard let d = try? await c.ok("GET", path, timeout: 20) else { return nil }
        return J.list(J.parse(d), keys: ["items", "inbox", "messages", "data", "list"]).enumerated().compactMap { HubInboxItem($1, index: $0) }
    }
}

@MainActor
enum LunosPoller {
    private static var last = Date.distantPast

    /// 拉收件箱：新的放进 Lunos 对话，并发手机通知。第一次只记录，不打扰。
    static func poll(_ store: AppStore, force: Bool = false) async {
        guard let p = store.hubProvider, let c = HubClient(p) else { return }
        guard force || Date().timeIntervalSince(last) > 30 else { return }
        last = Date()
        let ud = UserDefaults.standard
        ud.set(["root": c.root, "key": c.key], forKey: "hub.cfg")
        let first = ud.object(forKey: "hub.seeded") == nil
        var seen = Set(ud.stringArray(forKey: "hub.seen") ?? [])
        await HubDrafts.shared.refresh(p)
        guard let items = await HubInboxItem.fetch(c, since: ud.string(forKey: "hub.since")) else { return }
        let fresh = items.filter { !seen.contains($0.id) }
        for f in fresh { seen.insert(f.id) }
        if let m = items.map(\.ts).max(), !m.isEmpty { ud.set(m, forKey: "hub.since") }
        ud.set(Array(seen.prefix(800)), forKey: "hub.seen"); ud.set(true, forKey: "hub.seeded")
        guard !first, !fresh.isEmpty else { return }
        for f in fresh { store.receiveAgentMessage(agent: "hermes", text: f.text, draftID: f.draftId) }
        let ids = fresh.map(\.rawID).filter { !$0.isEmpty }
        if !ids.isEmpty { _ = try? await c.ok("POST", "/api/hermes/inbox/read", body: ["ids": ids]) }
        if !store.isLunosOpen {
            let first = fresh[0].text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "\n\n", with: "：")
            await notify(fresh.count == 1 ? String(first.prefix(120)) : "\(fresh.count) 条新消息：" + String(first.prefix(80)), badge: HubDrafts.shared.open.count)
        }
    }

    /// 系统后台刷新：只用缓存的地址，拉到新消息就发通知（打开 App 后再放进对话）
    static func pollBackground() async {
        guard let cfg = UserDefaults.standard.dictionary(forKey: "hub.cfg") as? [String: String],
              let c = HubClient(root: cfg["root"] ?? "", key: cfg["key"] ?? "") else { return }
        let ud = UserDefaults.standard
        guard ud.object(forKey: "hub.seeded") != nil else { return }
        var seen = Set(ud.stringArray(forKey: "hub.bgSeen") ?? [])
        let main = Set(ud.stringArray(forKey: "hub.seen") ?? [])
        guard let items = await HubInboxItem.fetch(c, since: ud.string(forKey: "hub.since")) else { return }
        let fresh = items.filter { !seen.contains($0.id) && !main.contains($0.id) }
        for f in fresh { seen.insert(f.id) }
        ud.set(Array(seen.prefix(800)), forKey: "hub.bgSeen")
        guard !fresh.isEmpty else { return }
        let t = fresh[0].text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "\n\n", with: "：")
        await notify(fresh.count == 1 ? String(t.prefix(120)) : "\(fresh.count) 条新消息：" + String(t.prefix(80)), badge: 0)
    }

    static func requestAuthorization() async {
        let nc = UNUserNotificationCenter.current()
        let st = await nc.notificationSettings()
        if st.authorizationStatus == .notDetermined { _ = try? await nc.requestAuthorization(options: [.alert, .sound, .badge]) }
    }

    static func notify(_ body: String, badge: Int) async {
        let nc = UNUserNotificationCenter.current()
        let st = await nc.notificationSettings()
        guard st.authorizationStatus == .authorized || st.authorizationStatus == .provisional else { return }
        let c = UNMutableNotificationContent()
        c.title = "Lunos"; c.body = body; c.sound = .default
        if badge > 0 { c.badge = NSNumber(value: badge) }
        try? await nc.add(UNNotificationRequest(identifier: "lunos-" + UUID().uuidString, content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
    }
}

/// 系统后台刷新：App 不在前台时，系统隔一段时间（不保证，通常十几分钟以上）叫醒一次去拉消息。
/// 要实时推送请在 云端连接 › Agent 管理 里配置 ntfy / Bark（服务器直接推）。
enum LunosBG {
    static let id = "app.lunox.agent.poll"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
            guard let t = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            schedule()
            let work = Task { @MainActor in
                await LunosPoller.pollBackground()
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

extension AppStore {
    /// 当前正停在 Lunos 对话页
    var isLunosOpen: Bool { cloudMode && current?.lunos == true }
}

func draftLeft(_ d: Date) -> String {
    let s = Int(d.timeIntervalSinceNow)
    if s <= 0 { return "已过期" }
    if s < 3600 { return "还剩 \(s / 60) 分 \(s % 60) 秒" }
    if s < 86400 { return "还剩 \(s / 3600) 小时 \((s % 3600) / 60) 分" }
    return "还剩 \(s / 86400) 天"
}

/// Lunos 对话里的草稿确认卡片（需要你操作的内容用卡片，不拆成气泡）
struct DraftCard: View {
    @Environment(AppStore.self) private var store
    @State private var model = HubDrafts.shared
    let id: String
    let fallback: String

    private var d: HubDraft? { model.items.first { $0.id == id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.accent)
                Text(d?.title ?? "待你确认").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(2)
            }
            let txt = (d?.body.isEmpty == false ? d?.body : nil) ?? fallback
            if !txt.isEmpty { Text(txt).font(.system(size: 14)).foregroundStyle(Theme.secondary).lineLimit(8) }
            if let d, d.open {
                if let e = d.expires {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(draftLeft(e)).font(.system(size: 12, weight: .medium)).foregroundStyle(e.timeIntervalSinceNow < 300 ? Color.orange : Theme.secondary)
                    }
                }
                HStack(spacing: 8) {
                    cardButton("批准", fill: true) { Task { await model.act(store.hubProvider, d, "approve") } }
                    cardButton("拒绝", fill: false) { Task { await model.act(store.hubProvider, d, "reject") } }
                    cardButton("稍后", fill: false) { Task { await model.act(store.hubProvider, d, "snooze", minutes: 60) } }
                }
            } else if model.loaded {
                if let d, d.status == "handoff", let u = d.payUrl.flatMap(URL.init(string:)) {
                    Link(destination: u) { Label("去付款", systemImage: "cart") }.font(.system(size: 15, weight: .medium))
                } else {
                    Text(d.map { Self.statusName($0.status) } ?? "已处理").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                }
            } else { ProgressView().controlSize(.small) }
            if let e = model.error { Text(e).font(.system(size: 12)).foregroundStyle(.red) }
        }
        .padding(14)
        .frame(maxWidth: UIScreen.main.bounds.width * 0.86, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .task { await model.refresh(store.hubProvider) }
    }

    private static func statusName(_ s: String) -> String {
        switch s { case "sent": return "已发送"; case "rejected": return "已拒绝"; case "expired": return "已过期"; case "handoff": return "已交接"; default: return s }
    }

    private func cardButton(_ t: String, fill: Bool, _ act: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); act() } label: {
            Text(t).font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity).frame(height: 40)
                .foregroundStyle(fill ? Theme.onAccent : Theme.text)
                .background(fill ? Theme.accent : Theme.userBubble, in: Capsule())
        }.buttonStyle(PressStyle(scale: 0.96))
    }
}

/// 待确认的草稿：批准 / 拒绝 / 稍后；带过期倒计时
struct DraftsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var model = HubDrafts.shared

    private func left(_ d: Date) -> String {
        let s = Int(d.timeIntervalSinceNow)
        if s <= 0 { return "已过期" }
        if s < 3600 { return "还剩 \(s / 60) 分 \(s % 60) 秒" }
        if s < 86400 { return "还剩 \(s / 3600) 小时 \((s % 3600) / 60) 分" }
        return "还剩 \(s / 86400) 天"
    }

    var body: some View {
        NavigationStack {
            List {
                if model.open.isEmpty { Text(model.error ?? "没有待确认的草稿").foregroundStyle(Theme.secondary) }
                ForEach(model.open) { d in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(d.title).font(.system(size: 16, weight: .semibold))
                        if !d.body.isEmpty { Text(d.body).font(.system(size: 14)).foregroundStyle(Theme.secondary) }
                        if let e = d.expires {
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                Text(left(e)).font(.system(size: 12, weight: .medium)).foregroundStyle(e.timeIntervalSinceNow < 300 ? Color.orange : Theme.secondary)
                            }
                        }
                        HStack(spacing: 10) {
                            Button("批准") { Task { await model.act(store.hubProvider, d, "approve") } }.buttonStyle(.borderedProminent)
                            Button("拒绝") { Task { await model.act(store.hubProvider, d, "reject") } }.buttonStyle(.bordered)
                            Button("稍后 1 小时") { Task { await model.act(store.hubProvider, d, "snooze", minutes: 60) } }.buttonStyle(.bordered)
                        }.controlSize(.small)
                    }.padding(.vertical, 4)
                }
                if let e = model.error, !model.open.isEmpty { Text(e).font(.footnote).foregroundStyle(.red) }
                let handoff = model.items.filter { $0.status == "handoff" && $0.payUrl != nil }
                ForEach(handoff) { d in
                    if let u = d.payUrl.flatMap(URL.init(string:)) { Link(destination: u) { Label("去付款：" + d.title, systemImage: "cart") } }
                }
            }
            .navigationTitle("待确认").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { Image(systemName: "xmark") } } }
            .task { await model.refresh(store.hubProvider) }
            .refreshable { await model.refresh(store.hubProvider) }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: 任务运行与提问（/v1/runs · SSE）

/// 提交一个任务，接收事件流；agent 中途提问（clarify）时可以直接回答。
/// 事件的字段名还没实测：原始事件会原样列出，方便对照。
@MainActor @Observable
final class HubRun {
    var lines: [String] = []
    var runID: String?
    var question: String?
    var busy = false
    var error: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ p: Provider?, task text: String) {
        guard let c = HubClient(p), !text.isEmpty else { return }
        lines = []; question = nil; error = nil; busy = true
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            defer { self.busy = false }
            do {
                let d = try await c.ok("POST", "/v1/runs", body: ["input": text, "model": "hermes-agent"], auth: true)
                self.lines.append("▶︎ " + String(String(decoding: d, as: UTF8.self).prefix(300)))
                guard let o = J.parse(d) as? [String: Any], let id = J.pick(o, ["run_id", "runId", "id"]) else { throw HubError("没有拿到运行编号") }
                self.runID = id
                guard let u = URL(string: c.root + "/v1/runs/\(id)/events") else { return }
                var req = URLRequest(url: u)
                req.timeoutInterval = 600
                req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                if !c.key.isEmpty { req.setValue("Bearer \(c.key)", forHTTPHeaderField: "Authorization") }
                let (bytes, _) = try await c.session.bytes(for: req)
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    guard line.hasPrefix("data:") else { continue }
                    let raw = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    guard !raw.isEmpty else { continue }
                    self.lines.append(String(raw.prefix(400)))
                    if self.lines.count > 80 { self.lines.removeFirst() }
                    if raw.lowercased().contains("clarify"), let o = J.parse(Data(raw.utf8)) as? [String: Any] {
                        self.question = Self.questionText(o) ?? raw
                    }
                }
            } catch { if !Task.isCancelled { self.error = HubClient.explain(error) } }
        }
    }

    private static func questionText(_ o: [String: Any]) -> String? {
        if let s = J.pick(o, ["question", "prompt", "message", "text"]) { return s }
        for v in o.values { if let d = v as? [String: Any], let s = questionText(d) { return s } }
        return nil
    }

    func answer(_ p: Provider?, _ text: String) async {
        guard let c = HubClient(p), let id = runID, !text.isEmpty else { return }
        do {
            let d = try await c.ok("POST", "/v1/runs/\(id)/clarify", body: ["answer": text, "response": text], auth: true)
            lines.append("↩︎ " + String(String(decoding: d, as: UTF8.self).prefix(200)))
            question = nil
        } catch { self.error = HubClient.explain(error) }
    }

    func stop() { task?.cancel(); busy = false }
}

struct RunsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var run = HubRun()
    @State private var text = ""
    @State private var reply = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                HStack {
                    TextField("交给 Lunos 一个任务", text: $text).textFieldStyle(.roundedBorder)
                    Button(run.busy ? "停止" : "开始") {
                        if run.busy { run.stop() } else { run.start(store.hubProvider, task: text) }
                    }.buttonStyle(.borderedProminent)
                }
                if let q = run.question {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(q, systemImage: "questionmark.bubble").font(.system(size: 15, weight: .medium))
                        HStack {
                            TextField("你的回答", text: $reply).textFieldStyle(.roundedBorder)
                            Button("回答") { let r = reply; reply = ""; Task { await run.answer(store.hubProvider, r) } }.buttonStyle(.bordered)
                        }
                    }
                    .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                if let e = run.error { Text(e).font(.footnote).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(run.lines.enumerated()), id: \.offset) { _, l in
                            Text(l).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.secondary).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(14)
            .navigationTitle("任务与提问").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { Image(systemName: "xmark") } } }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: 云端模式的“选择模型”：云端供应商（和本地 API 同步）

struct CloudModelPicker: View {
    /// Lunos 里只有 Hermes：不显示 Claude Code 和订阅用量
    var lunos = false
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var hub = HubModel.shared
    @State private var sync = CloudSync.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if !lunos { agentCard }
                    if !lunos, store.cloudAgent == "cc", ClaudeUsageModel.shared.isSubscription || DevServer.shared.status == nil { UsageCard() }
                    providersCard
                    Button {
                        Haptic.tap()
                        Task { await sync.run(store, force: true) }
                    } label: {
                        HStack { Label("同步本地 API / 连接器 / 技能到云端", systemImage: "arrow.triangle.2.circlepath"); Spacer(); if sync.running { ProgressView() } }
                            .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.accent).padding(.horizontal, 16).frame(height: 48)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }.buttonStyle(PressStyle(scale: 0.97))
                    Button {
                        Haptic.tap()
                        Task { if let c = store.hubClient { sync.note = await CloudSync.pullMCP(store, c) } }
                    } label: {
                        HStack { Label("从云端拉取连接器（MCP）到本地", systemImage: "arrow.down.circle"); Spacer() }
                            .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.accent).padding(.horizontal, 16).frame(height: 48)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }.buttonStyle(PressStyle(scale: 0.97))
                    if !sync.note.isEmpty { Text(sync.note).font(.system(size: 12)).foregroundStyle(Theme.secondary).padding(.horizontal, 6) }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .background(Theme.bg)
            .navigationTitle("云端").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { Image(systemName: "xmark") } } }
            .task { await hub.refresh(store.hubProvider) }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    private var agentCard: some View {
        VStack(spacing: 0) {
            agentRow("cc", "Claude Code", "经 SSH 在服务器上干活", "terminal")
            Divider().padding(.leading, 56)
            agentRow("hermes", "Hermes（Lunos）", "主动找你、长期记忆", nil)
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func agentRow(_ id: String, _ title: String, _ sub: String, _ icon: String?) -> some View {
        Button {
            Haptic.select()
            store.cloudAgent = id
            if id == "hermes" { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { store.openLunos() } }
        } label: {
            HStack(spacing: 12) {
                Group { if let icon { Image(systemName: icon).font(.system(size: 20)) } else { LunosMark(size: 24) } }.frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 17)).foregroundStyle(Theme.text)
                    Text(sub).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                if store.cloudAgent == id { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
            }
            .foregroundStyle(Theme.text).padding(.horizontal, 16).padding(.vertical, 12).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var providersCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Hermes 用的模型（与本地 API 同步）").font(.system(size: 13)).foregroundStyle(Theme.secondary).padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 6)
            if hub.rows.isEmpty {
                Text(hub.error ?? (hub.loading ? "读取中…" : "云端还没有供应商。点下面的同步，把本地 API 传上去。"))
                    .font(.system(size: 14)).foregroundStyle(Theme.secondary).padding(.horizontal, 16).padding(.bottom, 14)
            }
            ForEach(hub.rows) { r in
                Button {
                    Haptic.select()
                    Task { await hub.use(store.hubProvider, r.id) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.name).font(.system(size: 17)).foregroundStyle(Theme.text)
                            if !r.model.isEmpty { Text(r.model).font(.system(size: 12)).foregroundStyle(Theme.secondary) }
                        }
                        Spacer()
                        if r.active { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 11).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

// MARK: “＋”里的连接切换：API / 订阅账号 / Hermes

struct ConnectionPage: View {
    @Environment(AppStore.self) private var store
    let done: () -> Void
    @State private var note: String?
    @State private var busy = false
    @State private var dev = DevServer.shared

    private enum Mode { case api, sub, hermes }
    private var mode: Mode {
        if !store.cloudMode { return .api }
        if store.cloudAgent == "hermes" { return .hermes }
        return .sub
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                card {
                    option("key", "API", "用本地配置的服务商和模型", mode == .api) {
                        store.setCloudMode(false); done()
                    }
                    divider
                    option("person.crop.circle", "订阅账号", "云端 Claude Code · Claude 订阅", mode == .sub) {
                        store.setCloudMode(true); store.cloudAgent = "cc"
                        Task { await useSubscription() }
                    }
                    divider
                    option(nil, "Hermes", "Lunos · 主动找你", mode == .hermes) {
                        store.setCloudMode(true); store.cloudAgent = "hermes"
                        done(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { store.openLunos() }
                    }
                }
                if mode == .sub {
                    if !dev.configured { Text("先在 设置 › 云端连接 填好服务器地址").font(.footnote).foregroundStyle(Theme.secondary) }
                    else {
                        card {
                            Menu {
                                ForEach(store.providers.filter { !$0.cloud && $0.oauth == nil && $0.kind != .gemini }) { p in
                                    Button(p.name.isEmpty ? p.baseURL : p.name) { Task { await useAPI(p) } }
                                }
                            } label: {
                                HStack { Label("改用 API 供应商", systemImage: "arrow.left.arrow.right"); Spacer(); Image(systemName: "chevron.up.chevron.down").font(.system(size: 12)) }
                                    .font(.system(size: 16)).foregroundStyle(Theme.text).padding(.horizontal, 16).frame(height: 50)
                            }
                        }
                        UsageCard()
                    }
                }
                if busy { ProgressView() }
                if let note { Text(note).font(.footnote).foregroundStyle(Theme.secondary) }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .background(Theme.bg)
        .navigationTitle("连接方式").navigationBarTitleDisplayMode(.inline)
    }

    private var divider: some View { Divider().padding(.leading, 56) }
    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(spacing: 0) { c() }.background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func option(_ icon: String?, _ title: String, _ sub: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button { Haptic.select(); act() } label: {
            HStack(spacing: 12) {
                Group { if let icon { Image(systemName: icon).font(.system(size: 20)) } else { LunosMark(size: 24) } }.frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 17)).foregroundStyle(Theme.text)
                    Text(sub).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                if on { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
            }
            .foregroundStyle(Theme.text).padding(.horizontal, 16).padding(.vertical, 12).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    /// 云端 Claude Code 改走订阅：清掉服务器上的 API 令牌配置
    private func useSubscription() async {
        guard dev.configured else { note = "先在 设置 › 云端连接 填好服务器地址"; return }
        busy = true; defer { busy = false }
        do {
            await Tailscale.shared.ensureRunning()
            _ = try await dev.run(["op": "claude_env", "clear": true])
            await dev.refresh()
            ClaudeUsageModel.shared.last = nil
            await ClaudeUsageModel.shared.refresh(force: true)
            note = "已切到 Claude 订阅"
        } catch { note = error.localizedDescription }
    }

    private func useAPI(_ p: Provider) async {
        busy = true; defer { busy = false }
        do {
            await Tailscale.shared.ensureRunning()
            let token = p.keys.first ?? ""
            let m = p.shownModels.first ?? p.models.first ?? ""
            _ = try await dev.run(["op": "claude_env", "base": p.baseURL.trimmingCharacters(in: .whitespaces), "token": token, "model": m, "allTiers": true])
            await dev.refresh()
            note = "云端 Claude Code 已改用 \(p.name.isEmpty ? p.baseURL : p.name)"
        } catch { note = error.localizedDescription }
    }
}
