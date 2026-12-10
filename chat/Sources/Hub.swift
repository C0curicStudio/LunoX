import SwiftUI
import UserNotifications
import BackgroundTasks
import CryptoKit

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

// MARK: 局域网直连（不经 Tailscale）

/// 云端连接填了局域网地址和令牌时：在同一局域网就直连 agent-hub 的局域网端口（对话 /v1 也经它转给 Hermes），
/// 不在就照常走 Tailscale。探测结果缓存 60 秒，探测只用 1.5 秒超时，不会拖慢对话。
final class LANRoute: @unchecked Sendable {
    static let shared = LANRoute()
    private let lock = NSLock()
    private var cache: [String: (ok: Bool, at: Date)] = [:]

    static func root(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "http://" + s }
        guard var c = URLComponents(string: s), c.host != nil else { return nil }
        if c.port == nil { c.port = 8788 }
        c.path = ""; c.query = nil
        return c.string
    }

    func reachable(_ root: String, _ token: String) async -> Bool {
        lock.lock(); let c = cache[root]; lock.unlock()
        if let c, Date().timeIntervalSince(c.at) < 60 { return c.ok }
        var ok = false
        if let u = URL(string: root + "/api/active") {
            var req = URLRequest(url: u); req.timeoutInterval = 1.5
            req.setValue(token, forHTTPHeaderField: "X-Agenthub-Token")
            if let res = try? await URLSession.shared.data(for: req) { ok = (res.1 as? HTTPURLResponse)?.statusCode == 200 }
        }
        lock.lock(); cache[root] = (ok, Date()); lock.unlock()
        return ok
    }

    /// 对话请求：云端连接 + 局域网可达 → 改走局域网地址并带上令牌
    func route(_ p: Provider) async -> Provider {
        guard p.cloud, !p.lanToken.isEmpty, let root = Self.root(p.lanURL), await reachable(root, p.lanToken) else { return p }
        var q = p
        q.baseURL = root + "/v1"
        q.customHeaders = (p.customHeaders.isEmpty ? "" : p.customHeaders + "\n") + "X-Agenthub-Token: " + p.lanToken
        return q
    }
}

struct HubClient {
    let root: String
    let key: String
    var lanRoot: String?
    var lanToken = ""

    /// 云端连接（Provider.cloud）→ 管理接口。管理地址没填就用对话地址去掉 /v1。
    init?(_ p: Provider?) {
        guard let p, p.cloud else { return nil }
        var s = (p.hubURL.trimmingCharacters(in: .whitespaces).isEmpty ? p.baseURL : p.hubURL).trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://"), !s.isEmpty { s = "http://" + s }
        for tail in ["/chat/completions", "/v1", "/"] { while s.hasSuffix(tail) { s.removeLast(tail.count) } }
        guard URL(string: s)?.host != nil else { return nil }
        root = s; key = p.keys.first ?? ""
        if !p.lanToken.isEmpty, let l = LANRoute.root(p.lanURL) { lanRoot = l; lanToken = p.lanToken }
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
    func send(_ method: String, _ path: String, body: Any? = nil, timeout: TimeInterval = 20) async throws -> (data: Data, status: Int) {
        var base = root
        var lan = false
        if let l = lanRoot, await LANRoute.shared.reachable(l, lanToken) { base = l; lan = true }
        guard let u = URL(string: base + path) else { throw HubError("地址无效") }
        var req = URLRequest(url: u)
        req.httpMethod = method; req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if lan { req.setValue(lanToken, forHTTPHeaderField: "X-Agenthub-Token") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
        } catch { throw HubError(Self.explain(error)) }
    }

    func ok(_ method: String, _ path: String, body: Any? = nil, timeout: TimeInterval = 20) async throws -> Data {
        let r = try await send(method, path, body: body, timeout: timeout)
        guard (200..<300).contains(r.status) else {
            throw HubError("HTTP \(r.status)：" + String(String(decoding: r.data, as: UTF8.self).prefix(200)))
        }
        return r.data
    }

    func draftAction(_ id: String, _ action: String) async throws {
        let enc = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let r = try await send("POST", "/api/hermes/drafts/\(enc)/\(action)", body: [String: String]())
        if (200..<300).contains(r.status) { return }
        guard r.status == 404 || r.status == 405 else { throw HubError("HTTP \(r.status)：" + String(String(decoding: r.data, as: UTF8.self).prefix(200))) }
        _ = try await ok("POST", "/api/hermes/drafts", body: ["id": id, "action": action])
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
            // 新接口：一次 PUT /api/sync 把 API 和连接器都交给云端（增删改都同步、云端校验、不会反复重启服务）；
            // 老服务器没有这个接口（404）就退回逐个上传。
            if let n = await Self.pushAll(store, hub, applyNow: force) { notes.append(n) }
            else {
                notes.append(await ProviderSync.run(store, hub))
                notes.append(await Self.pushMCP(store, hub))
            }
        }
        if DevServer.shared.configured {
            notes.append(await DevServer.shared.syncConnectors(store.mcpServers))
            notes.append(await DevServer.shared.syncSkills(store.prefs.skills))
        }
        note = notes.filter { !$0.isEmpty }.joined(separator: "；")
        if !notes.contains(where: { $0.contains("失败") }) { UserDefaults.standard.set(sig, forKey: sigKey) }
        await HubModel.shared.refresh(store.hubProvider)
    }

    /// 稳定的云端 id：同一个地址每次都一样（Swift 的 Hasher 每次启动会变，不能用）
    static func stableID(_ prefix: String, _ s: String) -> String {
        let d = SHA256.hash(data: Data(s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().utf8))
        return prefix + d.prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// 云端连接器名字只能是字母数字 - _；中文名就用 地址 生成
    static func mcpName(_ s: MCPServer) -> String {
        let ok = s.name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_" ? Character($0) : "-" }
        var n = String(ok).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        while n.contains("--") { n = n.replacingOccurrences(of: "--", with: "-") }
        if n.count < 2 || n.count > 40 { n = stableID("mcp-", s.url) }
        return n
    }

    /// PUT /api/sync。返回 nil = 服务器太旧，没有这个接口。
    static func pushAll(_ store: AppStore, _ c: HubClient, applyNow: Bool) async -> String? {
        var provs: [[String: Any]] = [], noModel: [String] = []
        for p in store.providers where p.enabled && !p.cloud && p.oauth == nil && p.kind != .gemini {
            let base = p.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !base.isEmpty, let key = p.keys.first, !key.isEmpty else { continue }
            guard let m = p.shownModels.first ?? p.models.first, !m.isEmpty else { noModel.append(p.name.isEmpty ? base : p.name); continue }
            var b: [String: Any] = ["id": stableID("lx-", base + "|" + key.suffix(6)), "name": p.name.isEmpty ? base : p.name, "apiKey": key, "model": m]
            b[p.kind == .anthropic ? "anthropicBaseUrl" : "openaiBaseUrl"] = base
            provs.append(b)
        }
        var mcp: [[String: Any]] = []
        for s in store.mcpServers where s.enabled && s.url.hasPrefix("http") {
            var h: [String: String] = [:]
            for line in s.headers.split(separator: "\n") {
                let p = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if p.count == 2, !p[0].isEmpty { h[p[0]] = p[1] }
            }
            if let t = s.oauthToken, h["Authorization"] == nil { h["Authorization"] = "Bearer " + t }
            mcp.append(["name": mcpName(s), "url": s.url, "headers": h])
        }
        // 本地一个都没有时不发（防止数据还没加载完就把云端的全删了）
        var body: [String: Any] = ["applyNow": applyNow]
        if !provs.isEmpty { body["providers"] = provs }
        if !mcp.isEmpty { body["mcp"] = mcp }
        let r: (data: Data, status: Int)
        do { r = try await c.send("PUT", "/api/sync", body: body, timeout: 240) }
        catch { return "同步失败：" + HubClient.explain(error) }
        if r.status == 404 { return nil }
        guard (200..<300).contains(r.status), let o = J.parse(r.data) as? [String: Any] else {
            return "同步失败：HTTP \(r.status) " + String(String(decoding: r.data, as: UTF8.self).prefix(120))
        }
        var out: [String] = []
        if let p = o["providers"] as? [String: Any] {
            let a = (p["added"] as? [Any])?.count ?? 0, d = (p["removed"] as? [Any])?.count ?? 0
            if a + d > 0 { out.append("API +\(a) −\(d)") }
        }
        if let m = o["mcp"] as? [String: Any] {
            let a = ((m["added"] as? [Any])?.count ?? 0) + ((m["updated"] as? [Any])?.count ?? 0), d = (m["removed"] as? [Any])?.count ?? 0
            if a + d > 0 { out.append("连接器 +\(a) −\(d)") }
            if let f = m["failed"] as? [[String: Any]], !f.isEmpty { out.append("连接器失败：" + f.compactMap { J.str($0["name"]) }.joined(separator: "、")) }
        }
        if let h = J.str(o["hermesProvider"]) { out.append("Hermes 已改用 \(h)") }
        if J.str(o["hermesRestart"]) == "on next start" { out.append("Hermes 下次重启加载新连接器（手动同步会立即生效）") }
        if let sk = o["skipped"] as? [[String: Any]], !sk.isEmpty {
            out.append("跳过：" + sk.prefix(4).map { (J.str($0["id"]) ?? "?") + "（" + (J.str($0["reason"]) ?? "") + "）" }.joined(separator: "、"))
        }
        if !noModel.isEmpty { out.append("没选模型、未同步：" + noModel.joined(separator: "、")) }
        return out.isEmpty ? "云端已是最新" : out.joined(separator: "；")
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
    var open: Bool

    init(_ r: [String: Any], index: Int) {
        id = J.pick(r, ["id", "uuid", "key"]) ?? "d\(index)"
        title = J.pick(r, ["title", "subject", "summary", "name", "kind", "type"]) ?? "待确认的草稿"
        body = J.pick(r, ["body", "text", "content", "message", "detail", "description"]) ?? ""
        let st = (J.pick(r, ["status", "state"]) ?? "").lowercased()
        open = st.isEmpty || ["pending", "open", "waiting", "draft", "needs_approval", "awaiting"].contains(st)
    }
}

@MainActor @Observable
final class HubDrafts {
    static let shared = HubDrafts()
    var items: [HubDraft] = []
    var error: String?
    var open: [HubDraft] { items.filter { $0.open } }

    func refresh(_ p: Provider?) async {
        guard let c = HubClient(p) else { return }
        do {
            let d = try await c.ok("GET", "/api/hermes/drafts")
            items = J.list(J.parse(d), keys: ["drafts", "items", "data", "list"]).enumerated().map { HubDraft($1, index: $0) }
            error = nil
        } catch { self.error = HubClient.explain(error) }
    }

    func act(_ p: Provider?, _ d: HubDraft, _ action: String) async {
        guard let c = HubClient(p) else { return }
        do { try await c.draftAction(d.id, action); Haptic.success() } catch { self.error = HubClient.explain(error) }
        await refresh(p)
    }
}

@MainActor
enum LunosPoller {
    private static var last = Date.distantPast

    /// 拉收件箱和草稿：新的放进 Lunos 对话，并发手机通知。第一次只记录，不打扰。
    static func poll(_ store: AppStore, force: Bool = false) async {
        guard let p = store.hubProvider, let c = HubClient(p) else { return }
        guard force || Date().timeIntervalSince(last) > 30 else { return }
        last = Date()
        UserDefaults.standard.set(["root": c.root, "key": c.key], forKey: "hub.cfg")
        let ud = UserDefaults.standard
        var seen = Set(ud.stringArray(forKey: "hub.seen") ?? [])
        let first = seen.isEmpty && ud.object(forKey: "hub.seeded") == nil
        var fresh: [(String, String)] = []
        var ok = false
        if let d = try? await c.ok("GET", "/api/hermes/inbox") {
            ok = true
            for (i, r) in J.list(J.parse(d), keys: ["items", "inbox", "messages", "data", "list"]).enumerated() {
                let text = J.pick(r, ["text", "message", "body", "content", "summary", "title"]) ?? ""
                guard !text.isEmpty else { continue }
                let id = "i:" + (J.pick(r, ["id", "uuid", "ts", "time", "created_at"]) ?? "\(i):\(text.prefix(24))")
                if !seen.contains(id) { fresh.append((id, text)) }
            }
        }
        await HubDrafts.shared.refresh(p)
        for dr in HubDrafts.shared.open {
            let id = "d:" + dr.id
            if !seen.contains(id) { fresh.append((id, "待你确认：" + dr.title + (dr.body.isEmpty ? "" : "\n" + String(dr.body.prefix(160))))) }
        }
        guard ok || !HubDrafts.shared.items.isEmpty else { return }
        for f in fresh { seen.insert(f.0) }
        ud.set(Array(seen.prefix(800)), forKey: "hub.seen"); ud.set(true, forKey: "hub.seeded")
        guard !first, !fresh.isEmpty else { return }
        for f in fresh { store.receiveAgentMessage(agent: "hermes", text: f.1) }
        if !store.isLunosOpen { await notify(fresh.count == 1 ? String(fresh[0].1.prefix(120)) : "\(fresh.count) 条新消息：" + String(fresh[0].1.prefix(80)), badge: HubDrafts.shared.open.count) }
    }

    /// 系统后台刷新：只用缓存的地址，拉到新消息就发通知（等下次打开 App 再放进对话）
    static func pollBackground() async {
        guard let cfg = UserDefaults.standard.dictionary(forKey: "hub.cfg") as? [String: String],
              let c = HubClient(root: cfg["root"] ?? "", key: cfg["key"] ?? "") else { return }
        let ud = UserDefaults.standard
        var seen = Set(ud.stringArray(forKey: "hub.bgSeen") ?? [])
        let main = Set(ud.stringArray(forKey: "hub.seen") ?? [])
        var fresh: [String] = []
        if let d = try? await c.ok("GET", "/api/hermes/inbox", timeout: 15) {
            for (i, r) in J.list(J.parse(d), keys: ["items", "inbox", "messages", "data", "list"]).enumerated() {
                let text = J.pick(r, ["text", "message", "body", "content", "summary", "title"]) ?? ""
                let id = "i:" + (J.pick(r, ["id", "uuid", "ts", "time", "created_at"]) ?? "\(i):\(text.prefix(24))")
                if !text.isEmpty, !seen.contains(id), !main.contains(id) { fresh.append(text); seen.insert(id) }
            }
        }
        if let d = try? await c.ok("GET", "/api/hermes/drafts", timeout: 15) {
            for (i, r) in J.list(J.parse(d), keys: ["drafts", "items", "data", "list"]).enumerated() {
                let dr = HubDraft(r, index: i)
                let id = "d:" + dr.id
                if dr.open, !seen.contains(id), !main.contains(id) { fresh.append("待你确认：" + dr.title); seen.insert(id) }
            }
        }
        ud.set(Array(seen.prefix(800)), forKey: "hub.bgSeen")
        guard !fresh.isEmpty, !main.isEmpty else { return }
        await notify(fresh.count == 1 ? String(fresh[0].prefix(120)) : "\(fresh.count) 条新消息：" + String(fresh[0].prefix(80)), badge: 0)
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

/// 待确认的草稿：批准 / 拒绝 / 稍后
struct DraftsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var model = HubDrafts.shared

    var body: some View {
        NavigationStack {
            List {
                if model.open.isEmpty { Text(model.error ?? "没有待确认的草稿").foregroundStyle(Theme.secondary) }
                ForEach(model.open) { d in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(d.title).font(.system(size: 16, weight: .semibold))
                        if !d.body.isEmpty { Text(d.body).font(.system(size: 14)).foregroundStyle(Theme.secondary) }
                        HStack(spacing: 10) {
                            Button("批准") { Task { await model.act(store.hubProvider, d, "approve") } }.buttonStyle(.borderedProminent)
                            Button("拒绝") { Task { await model.act(store.hubProvider, d, "reject") } }.buttonStyle(.bordered)
                            Button("稍后") { Task { await model.act(store.hubProvider, d, "snooze") } }.buttonStyle(.bordered)
                        }.controlSize(.small)
                    }.padding(.vertical, 4)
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

// MARK: 云端模式的“选择模型”：云端供应商（和本地 API 同步）

struct CloudModelPicker: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var hub = HubModel.shared
    @State private var sync = CloudSync.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    agentCard
                    if store.cloudAgent == "cc", ClaudeUsageModel.shared.isSubscription || DevServer.shared.status == nil { UsageCard() }
                    providersCard
                    Button {
                        Haptic.tap()
                        Task { await sync.run(store, force: true) }
                    } label: {
                        HStack { Label("同步本地 API / 连接器 / 技能到云端", systemImage: "arrow.triangle.2.circlepath"); Spacer(); if sync.running { ProgressView() } }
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
