import SwiftUI
import UIKit
import Security

// Agent 中枢：遥控 agent-hub 上常驻的 Claude Code 与 Hermes。
// 所有功能都走后端 API（真实机器上的功能），客户端只做遥控与显示；备用 API 的 key 只提交给后端，界面只显示掩码。
// 后端返回的字段结构没有文档化，这里一律宽松解析（多个候选字段名），拿不准就显示原始响应。

typealias JObj = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func s(_ keys: String...) -> String? {
        for k in keys {
            guard let v = self[k] else { continue }
            if let t = v as? String { if !t.isEmpty { return t } }
            else if let n = v as? NSNumber { return n.stringValue }
        }
        return nil
    }
    func b(_ keys: String...) -> Bool? {
        for k in keys { if let n = self[k] as? NSNumber { return n.boolValue } }
        return nil
    }
    func i(_ keys: String...) -> Int? {
        for k in keys {
            if let n = self[k] as? NSNumber { return n.intValue }
            if let t = self[k] as? String, let n = Int(t) { return n }
        }
        return nil
    }
    func o(_ keys: String...) -> JObj? {
        for k in keys { if let v = self[k] as? JObj { return v } }
        return nil
    }
}

/// 把各种形状的列表响应统一成字典数组：[..] / {providers:[..]} / {名字:{..}}
func hubItems(_ any: Any?, _ keys: [String] = []) -> [JObj] {
    if let arr = any as? [Any] {
        return arr.compactMap { e -> JObj? in
            if let d = e as? JObj { return d }
            if let s = e as? String { return ["name": s] }
            return nil
        }
    }
    if let d = any as? JObj {
        for k in keys {
            if let v = d[k] {
                let r = hubItems(v, [])
                if !r.isEmpty || v is [Any] { return r }
            }
        }
        if !d.isEmpty, d.values.allSatisfy({ $0 is JObj }) {
            return d.keys.sorted().compactMap { k -> JObj? in
                guard var x = d[k] as? JObj else { return nil }
                if x["name"] == nil { x["name"] = k }
                return x
            }
        }
    }
    return []
}

func hubName(_ d: JObj) -> String { d.s("name", "id", "title", "key", "tmux", "session") ?? "（未命名）" }

func hubPretty(_ any: Any?) -> String {
    guard let any else { return "" }
    if let s = any as? String { return s }
    if JSONSerialization.isValidJSONObject(any),
       let d = try? JSONSerialization.data(withJSONObject: any, options: [.prettyPrinted, .sortedKeys]),
       let s = String(data: d, encoding: .utf8) { return s }
    return String(describing: any)
}

func hubTime(_ any: Any?) -> String? {
    let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "M月d日 HH:mm"
    if let n = any as? NSNumber {
        var v = n.doubleValue
        if v > 1e12 { v /= 1000 }
        guard v > 1e8 else { return nil }
        return f.string(from: Date(timeIntervalSince1970: v))
    }
    if let s = any as? String, !s.isEmpty {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return f.string(from: d) }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: s) { return f.string(from: d) }
        return s
    }
    return nil
}

struct HubError: LocalizedError {
    let text: String
    /// 后端 {"error","code"} 里的英文 code（no_model / expired …）和 HTTP 状态码
    var code: String?
    var status: Int?
    init(_ t: String) { text = t }
    init(_ t: String, code: String?, status: Int?) { text = t; self.code = code; self.status = status }

    /// 后端失败格式 {"error":"一句中文","code":"…"}：error 直接显示；没有就显示原文
    static func api(_ status: Int, _ body: String) -> HubError {
        if let j = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? JObj, let e = j.s("error") {
            return HubError(e, code: j.s("code"), status: status)
        }
        return HubError("HTTP \(status)：" + (body.isEmpty ? "（无内容）" : String(body.prefix(1500))), code: nil, status: status)
    }
    var errorDescription: String? { text }
}

// MARK: 钥匙串（只存访问令牌）

enum HubKeychain {
    private static func base(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.lunox.agenthub",
         kSecAttrAccount as String: key]
    }
    static func get(_ key: String) -> String? {
        var q = base(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var r: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ value: String?, _ key: String) {
        SecItemDelete(base(key) as CFDictionary)
        guard let v = value, !v.isEmpty else { return }
        var add = base(key)
        add[kSecValueData as String] = Data(v.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: 网络：指向 tailnet 的地址自动走内置 Tailscale 的本机 SOCKS5（和模型请求一致）

@MainActor
enum HubNet {
    private static var cache: [Int: URLSession] = [:]

    static func session(for baseURL: String) -> URLSession {
        guard Tailscale.socksPort > 0, let h = URL(string: baseURL)?.host, Tailscale.routes(host: h) else { return .shared }
        let port = Tailscale.socksPort
        if let s = cache[port] { return s }
        let c = URLSessionConfiguration.default
        c.connectionProxyDictionary = ["SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": port]
        let s = URLSession(configuration: c)
        cache[port] = s
        return s
    }

    /// 网络错误 → 一句中文 + 原始错误（详情）。区分“网络没通”和“服务异常”。
    static func friendly(_ e: Error) -> HubError {
        if let u = e as? URLError {
            switch u.code {
            case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .timedOut, .networkConnectionLost, .dnsLookupFailed, .secureConnectionFailed:
                let hint = Tailscale.shared.running ? "内置 Tailscale 已连接，但服务器没响应，可能是 agent-hub 没在运行或网络不稳。"
                    : "Tailscale 没连上：到“设置 → Tailscale”点“重新连接”，或打开系统的 Tailscale。"
                return HubError("连不上服务器。" + hint + "\n详情：" + u.localizedDescription)
            default: break
            }
        }
        return HubError(e.localizedDescription)
    }
}

// MARK: 本地配置（只含地址、白名单这类非敏感项）

struct HubConfig: Codable, Equatable {
    var baseURL = "https://agent-hub.tail90768c.ts.net/"
    var bridgeOn = false
    var whitelist: [String] = []
    var recentProjects: [String] = []
    /// 默认 Hermes
    var lastAgent = "hermes"
    /// 侧边栏“本地 / 云端”，默认云端
    var cloud = true
    /// 局域网直连地址（可选）：同一个后端在局域网里能连上时优先用它，不走 Tailscale
    var lanURL = ""
    /// Lunos 对话通道：auto（后端连不上时改走 API）/ hub（只走后端）/ api（只走 API 服务商，如局域网里的 Responses API）
    var chatVia = "auto"
    var apiProviderID = ""

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? baseURL
        bridgeOn = try c.decodeIfPresent(Bool.self, forKey: .bridgeOn) ?? false
        whitelist = try c.decodeIfPresent([String].self, forKey: .whitelist) ?? []
        recentProjects = try c.decodeIfPresent([String].self, forKey: .recentProjects) ?? []
        lastAgent = try c.decodeIfPresent(String.self, forKey: .lastAgent) ?? "hermes"
        cloud = try c.decodeIfPresent(Bool.self, forKey: .cloud) ?? true
        lanURL = try c.decodeIfPresent(String.self, forKey: .lanURL) ?? ""
        chatVia = try c.decodeIfPresent(String.self, forKey: .chatVia) ?? "auto"
        apiProviderID = try c.decodeIfPresent(String.self, forKey: .apiProviderID) ?? ""
    }
}

struct HubAuditEntry: Codable, Identifiable {
    var id = UUID()
    var time = Date()
    var tool: String
    var host: String
    var detail: String
    var result: String
}

/// 后端接口路径集中在这里，后端改了只改这一处。
enum HubPath {
    static let health = "/api/health"
    static let presets = "/api/presets"
    static let providers = "/api/providers"
    static let active = "/api/active"
    static let gateway = "/api/gateway"
    static let rebuild = "/api/gateway/rebuild"
    static let sw = "/api/switch"
    static let sessions = "/api/sessions"
    static let run = "/api/run"
    static let stop = "/api/stop"
    static let projects = "/api/projects"          // 文档里没有；有就用，没有就手填项目名
    static let retention = "/api/retention"
    static let mcp = "/api/mcp"
    static let plugins = "/api/plugins"
    static let skills = "/api/skills"
    static let progress = "/api/progress"
    static let memSearch = "/api/memory/smart-search"
    static let memRemember = "/api/memory/remember"
    static let memList = "/api/memory/list"
    static let browserWS = "/api/browser/ws"
    static let chat = "/api/hermes/chat"           // Lunos 对话（SSE，请求带 sessionId，空则新建）
    static let desktop = "/api/hermes/desktop"      // 云端桌面：状态 / start / stop / observe / takeover / handback / events(SSE) / ws(RFB)
    static let modules = "/api/hermes/modules"
    static let library = "/api/hermes/library"
    static let hermesMemory = "/api/hermes/memory"
    static let hermesStatus = "/api/hermes/status"   // gateway / modelConnected / draftsPending / inboxUnread
    static let connectors = "/api/hermes/connectors"
    static let accounts = "/api/hermes/accounts"
    static let inbox = "/api/hermes/inbox"
    static let drafts = "/api/hermes/drafts"
    static let schedules = "/api/hermes/cron"      // 云端定时任务：文档只有 GET 列表和 pause/resume/run，新建按 POST 同路径假定
}

// MARK: 中枢模型

@MainActor @Observable
final class HubModel {
    var cfg = HubConfig()
    var token = ""
    var loading = false
    /// GET /api/hermes/status 的结果（Lunos 顶部图标的状态）
    var hermesStatus: JObj = [:]
    @ObservationIgnored weak var store: AppStore?

    // 状态页
    var healthOK: Bool?
    var gatewayOK: Bool?
    var activeRaw: Any?
    var gatewayRaw: Any?
    var statusError: String?

    // 列表与错误（key：providers presets mcp plugins skills projects sessions）
    var lists: [String: [JObj]] = [:]
    var errors: [String: String] = [:]

    // 进度 / 保留设置
    var progress: String?
    var progressTime: String?
    var progressError: String?
    var retention: JObj?
    var retentionError: String?

    let bridge = HubBridge()
    let chat = HubChat()
    /// 云端定时任务同步失败的原因（任务 id → 后端原始错误）
    var scheduleErrors: [String: String] = [:]

    init() {
        chat.model = self
        if let d = UserDefaults.standard.data(forKey: "agenthub.cfg"), let c = try? JSONDecoder().decode(HubConfig.self, from: d) { cfg = c }
        token = HubKeychain.get("token") ?? ""
        bridge.model = self
    }

    func attach(store: AppStore, browser: BrowserStore) {
        self.store = store
        if bridge.agent == nil { bridge.agent = BrowserAgent(store: store, browser: browser) }
        if cfg.bridgeOn { bridge.start() }
    }

    func update(_ f: (inout HubConfig) -> Void) {
        f(&cfg)
        if let d = try? JSONEncoder().encode(cfg) { UserDefaults.standard.set(d, forKey: "agenthub.cfg") }
    }

    func setToken(_ t: String) {
        token = t.trimmingCharacters(in: .whitespacesAndNewlines)
        HubKeychain.set(token, "token")
    }

    func remember(project: String) {
        let p = project.trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty else { return }
        update { c in
            c.recentProjects.removeAll { $0 == p }
            c.recentProjects.insert(p, at: 0)
            if c.recentProjects.count > 20 { c.recentProjects = Array(c.recentProjects.prefix(20)) }
        }
    }

    // MARK: 请求

    /// 中枢地址：优先用“云端 Agent 连接”里填的（和连接一起保存），没填用默认的 Tailscale 地址
    var baseText: String {
        let fromProvider = store?.providers.first(where: { $0.cloud && $0.enabled && !$0.hubURL.trimmingCharacters(in: .whitespaces).isEmpty })?.hubURL
        var s = (fromProvider ?? cfg.baseURL).trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    var lanUp = false

    func probeLAN() async {
        let l = cfg.lanURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !l.isEmpty, let u = URL(string: (l.hasSuffix("/") ? String(l.dropLast()) : l) + HubPath.health) else { if lanUp { lanUp = false }; return }
        var r = URLRequest(url: u); r.timeoutInterval = 1.5
        let ok = ((try? await URLSession.shared.data(for: r))?.1 as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
        if ok != lanUp { lanUp = ok }
    }

    func request(_ method: String, _ path: String, query: [String: String] = [:], body: Any? = nil, timeout: TimeInterval = 20) async throws -> (value: Any, resp: HTTPURLResponse) {
        let base = baseText
        guard !base.isEmpty else { throw HubError("还没填后端地址（设置里填）") }
        guard var c = URLComponents(string: base + path) else { throw HubError("地址无效：\(base + path)") }
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = c.url else { throw HubError("地址无效：\(base + path)") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if !token.isEmpty { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            guard JSONSerialization.isValidJSONObject(body) else { throw HubError("请求内容无法编码") }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let resp: URLResponse
        do { let r = try await HubNet.session(for: base).data(for: req); data = r.0; resp = r.1 }
        catch { throw HubNet.friendly(error) }
        guard let http = resp as? HTTPURLResponse else { throw HubError("响应无效") }
        let text = String(data: data, encoding: .utf8) ?? ""
        guard (200..<300).contains(http.statusCode) else {
            throw HubError.api(http.statusCode, text)
        }
        if data.isEmpty { return ([:] as JObj, http) }
        if let j = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) { return (j, http) }
        return (text, http)
    }

    /// 写操作：成功返回后端原样内容，失败返回后端原始错误。
    func send(_ method: String, _ path: String, query: [String: String] = [:], body: Any? = nil) async -> (ok: Bool, text: String) {
        do { let r = try await request(method, path, query: query, body: body); return (true, hubPretty(r.value)) }
        catch { return (false, error.localizedDescription) }
    }

    private func probe(_ path: String) async -> Result<Any, HubError> {
        do { return .success(try await request("GET", path, timeout: 10).value) }
        catch { return .failure(HubError(error.localizedDescription)) }
    }

    // MARK: 状态

    func refreshStatus() async {
        loading = true
        defer { loading = false }
        await probeLAN()
        async let h = probe(HubPath.health)
        async let a = probe(HubPath.active)
        async let s = probe(HubPath.sessions)
        async let g = probe(HubPath.gateway)
        let (hr, ar, sr, gr) = await (h, a, s, g)
        var errs: [String] = []
        switch hr {
        case .success: healthOK = true
        case .failure(let e): healthOK = false; errs.append(e.text)
        }
        switch ar {
        case .success(let v): activeRaw = v
        case .failure(let e): errs.append(e.text)
        }
        switch sr {
        case .success(let v): lists["sessions"] = hubItems(v, ["sessions", "items", "data"]); errors["sessions"] = nil
        case .failure(let e): errors["sessions"] = e.text
        }
        switch gr {
        case .success(let v): gatewayOK = true; gatewayRaw = v
        case .failure: gatewayOK = false
        }
        statusError = errs.first
    }

    /// 取 Claude Code / Hermes 当前的模式与供应商
    func activeInfo(_ who: String) -> (mode: String, provider: String)? {
        guard let d = activeRaw as? JObj else { return nil }
        let node: Any? = d[who] ?? (d["active"] as? JObj)?[who]
        if let s = node as? String { return (s == "subscription" ? "订阅" : "备用 API", s) }
        guard let n = node as? JObj else { return nil }
        let p = n.s("provider", "providerId", "name", "id") ?? ""
        let m = n.s("mode", "type", "kind") ?? ""
        let isSub = p.isEmpty || p == "subscription" || m == "subscription" || n.b("subscription") == true
        return (isSub ? "订阅" : "备用 API", isSub ? "" : p)
    }

    func activeSummary(_ who: String) -> String {
        if let a = activeInfo(who) {
            if who == "hermes" && a.provider.isEmpty { return "已启用" }
            return a.provider.isEmpty ? a.mode : "\(a.mode) · \(a.provider)"
        }
        return activeRaw == nil ? "—" : "未识别（看调试页的原始响应）"
    }

    // MARK: 通用列表

    func load(_ key: String, _ path: String, keys: [String], query: [String: String] = [:]) async {
        do {
            let v = try await request("GET", path, query: query).value
            lists[key] = hubItems(v, keys)
            errors[key] = nil
        } catch { errors[key] = error.localizedDescription }
    }

    func loadProviders() async {
        await load("providers", HubPath.providers, keys: ["providers", "items", "data"])
        await load("presets", HubPath.presets, keys: ["presets", "items", "data"])
    }
    func loadMCP() async { await load("mcp", HubPath.mcp, keys: ["servers", "mcp", "items", "data"]) }
    func loadPlugins() async { await load("plugins", HubPath.plugins, keys: ["plugins", "items", "data"]) }
    func loadSkills() async { await load("skills", HubPath.skills, keys: ["skills", "items", "data"]) }
    func loadProjects() async { await load("projects", HubPath.projects, keys: ["projects", "items", "data"]) }

    func loadProgress() async {
        do {
            let r = try await request("GET", HubPath.progress)
            var text = ""
            var when: String?
            if let s = r.value as? String { text = s }
            else if let d = r.value as? JObj {
                text = d.s("content", "text", "progress", "markdown", "body") ?? ""
                when = hubTime(d["mtime"] ?? d["updatedAt"] ?? d["updated"] ?? d["modified"] ?? d["lastModified"] ?? d["updated_at"])
            }
            if when == nil, let lm = r.resp.value(forHTTPHeaderField: "Last-Modified") {
                let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                if let d = f.date(from: lm) {
                    let o = DateFormatter(); o.locale = Locale(identifier: "zh_CN"); o.dateFormat = "M月d日 HH:mm"
                    when = o.string(from: d)
                }
            }
            progress = text; progressTime = when; progressError = nil
        } catch { progressError = error.localizedDescription }
    }

    func loadRetention() async {
        do {
            let v = try await request("GET", HubPath.retention).value
            retention = (v as? JObj) ?? [:]
            retentionError = nil
        } catch { retentionError = error.localizedDescription }
    }

    // MARK: 云端定时任务（由服务器上的 Hermes 到点执行）

    /// cron 表达式（一次性任务用“N 分钟后”，后端支持 30m / every 2h 这类写法）
    private func scheduleExpr(_ t: ScheduledTask) -> String {
        switch t.repeatKind {
        case 2: return "\(t.minute) \(t.hour) * * \(t.weekday - 1)"   // cron：0 = 周日
        case 0: return "\(max(1, Int(t.once.timeIntervalSinceNow / 60)))m"
        default: return "\(t.minute) \(t.hour) * * *"
        }
    }

    /// 新建 / 修改 / 启停都走这里。服务器给任务分配 id（存在 cloudID）：
    /// 内容没变只做 resume / pause；内容变了先 remove 再新建。新建的任务按 enabled 决定是否暂停（默认暂停，开了才会消耗模型用量）。
    func syncSchedule(_ t: ScheduledTask) async {
        let cur = store?.prefs.scheduled.first { $0.id == t.id } ?? t
        let expr = scheduleExpr(cur)
        let sig = cur.title + "\u{1}" + cur.prompt + "\u{1}" + expr
        let key = t.id.uuidString
        if let cid = cur.cloudID, cur.cloudSig == sig {
            let r = await send("POST", HubPath.schedules + "/" + cid + (cur.enabled ? "/resume" : "/pause"))
            scheduleErrors[key] = r.ok ? nil : r.text
            return
        }
        if let cid = cur.cloudID { _ = await send("POST", HubPath.schedules + "/" + cid + "/remove") }
        let name = cur.title.isEmpty ? String(cur.prompt.prefix(20)) : cur.title
        let body: JObj = ["name": name, "schedule": expr, "prompt": cur.prompt, "deliver": "local", "paused": !cur.enabled]
        do {
            let v = try await request("POST", HubPath.schedules, body: body).value
            let j = (v as? JObj) ?? [:]
            guard let cid = j.s("id") ?? j.o("item", "job", "task")?.s("id") else {
                scheduleErrors[key] = "后端创建了任务但没有返回 id：" + hubPretty(v); return
            }
            scheduleErrors[key] = nil
            if let st = store, let i = st.prefs.scheduled.firstIndex(where: { $0.id == t.id }) {
                st.prefs.scheduled[i].cloudID = cid
                st.prefs.scheduled[i].cloudSig = sig
                st.save()
            }
        } catch { scheduleErrors[key] = error.localizedDescription }
    }

    func removeSchedule(_ t: ScheduledTask) async {
        let cid = t.cloudID ?? store?.prefs.scheduled.first { $0.id == t.id }?.cloudID
        scheduleErrors[t.id.uuidString] = nil
        guard let cid else { return }
        let r = await send("POST", HubPath.schedules + "/" + cid + "/remove")
        if !r.ok { scheduleErrors["删除失败 " + t.id.uuidString] = r.text }
    }

    // MARK: 审计 / 域名

    func hostAllowed(_ host: String?) -> Bool {
        let wl = cfg.whitelist.map { $0.lowercased() }.filter { !$0.isEmpty }
        if wl.isEmpty { return true }
        guard let h = host?.lowercased(), !h.isEmpty else { return false }
        return wl.contains { h == $0 || h.hasSuffix("." + $0) }
    }
}

// MARK: 手机上弹窗确认（任何界面之上，不依赖当前页面）

@MainActor
enum HubPrompt {
    static func confirm(title: String, message: String, ok: String = "允许") async -> Bool {
        guard let vc = topController() else { return false }
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "拒绝", style: .cancel) { _ in c.resume(returning: false) })
            a.addAction(UIAlertAction(title: ok, style: .destructive) { _ in c.resume(returning: true) })
            vc.present(a, animated: true)
        }
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) else { return nil }
        var v = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController ?? scene.windows.first?.rootViewController
        while let p = v?.presentedViewController { v = p }
        return v
    }
}
