import Foundation
import Observation

// 服务商额度 / 余额：用户连接的服务商（含中转站）都会自动去问一遍，问不到就如实写“不支持”。

struct QuotaRow: Identifiable, Hashable, Sendable {
    var id = UUID()
    var label: String
    var value: String
    /// 已用比例 0...1，用来画进度条
    var fraction: Double? = nil
    var note: String = ""
}

struct QuotaInfo: Identifiable, Sendable {
    enum Status: Sendable { case idle, ok, unsupported, failed }
    var id: UUID
    var name: String
    var vendor = ""
    var status: Status = .idle
    var message = ""
    var plan = ""
    var rows: [QuotaRow] = []
    var source = ""
    var updated: Date?
    var loading = false
}

enum ProviderQuota {
    struct Failure: Error {
        var message: String
        var unsupported = false
        var denied = false
    }

    private struct Out {
        var vendor = ""
        var rows: [QuotaRow] = []
        var plan = ""
        var source = ""
    }

    // MARK: 入口

    static func fetch(_ p0: Provider) async -> QuotaInfo {
        var info = QuotaInfo(id: p0.id, name: p0.name.isEmpty ? "未命名" : p0.name)
        info.updated = Date()
        do {
            let p = try await OAuthService.shared.resolve(p0)
            let out = try await dispatch(p)
            info.vendor = out.vendor; info.rows = out.rows; info.plan = out.plan; info.source = out.source
            info.status = out.rows.isEmpty ? .unsupported : .ok
            if out.rows.isEmpty { info.message = "返回里没有可用的额度信息" }
        } catch let e as Failure {
            info.status = e.unsupported ? .unsupported : .failed
            info.message = e.message
        } catch {
            info.status = .failed
            info.message = error.localizedDescription
        }
        return info
    }

    private static func hostOf(_ p: Provider) -> String {
        let raw = p.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if let h = URL(string: raw)?.host?.lowercased(), !h.isEmpty { return h }
        switch p.kind {
        case .openai: return "api.openai.com"
        case .anthropic: return "api.anthropic.com"
        case .gemini: return "generativelanguage.googleapis.com"
        }
    }

    private static func dispatch(_ p: Provider) async throws -> Out {
        if let k = p.oauth {
            switch k {
            case .chatgpt: return try await chatgpt(p)
            case .kimi: return try await kimiCode(host: "api.kimi.com", key: p.creds?.accessToken ?? "", headers: p.oauthHeaders)
            case .grok: throw Failure(message: "xAI 账号额度没有公开的查询接口", unsupported: true)
            }
        }
        let keys = p.keys
        guard !keys.isEmpty else { throw Failure(message: "还没有填写 Key", unsupported: true) }
        let host = hostOf(p)
        if host.hasSuffix("deepseek.com") {
            return try await eachKey(keys) { try await deepseek($0) }
        } else if host.contains("moonshot") {
            let intl = host.hasSuffix(".ai")
            return try await eachKey(keys) { try await moonshot($0, intl: intl) }
        } else if host.contains("siliconflow") {
            let intl = host.hasSuffix(".com")
            return try await eachKey(keys) { try await siliconflow($0, intl: intl) }
        } else if host == "openrouter.ai" {
            return try await eachKey(keys) { try await openrouter($0) }
        } else if host == "api.kimi.com" || host == "api.kimi.ai" {
            return try await eachKey(keys) { try await kimiCode(host: host, key: $0, headers: [:]) }
        } else if host == "api.openai.com" {
            return try await eachKey(keys) { try await openaiOfficial($0) }
        } else if host == "api.anthropic.com" {
            throw Failure(message: "Anthropic 官方没有按 Key 查询余额的接口，用量以下方的请求记录为准", unsupported: true)
        } else if host == "generativelanguage.googleapis.com" {
            throw Failure(message: "Google 官方没有按 Key 查询余额的接口，用量以下方的请求记录为准", unsupported: true)
        } else if host == "api.x.ai" {
            throw Failure(message: "xAI 的用量接口需要团队管理密钥，普通 Key 查不到", unsupported: true)
        }
        if !p.balancePath.trimmingCharacters(in: .whitespaces).isEmpty, let root = relayRoots(p.baseURL).first {
            return try await eachKey(keys) { try await customBalance(p, root: root, key: $0) }
        }
        // 其余（中转站、自建网关、各种兼容接口）：并发探测常见的余额接口，按返回结构自动识别
        let roots = relayRoots(p.baseURL)
        guard !roots.isEmpty else { throw Failure(message: "服务商地址为空", unsupported: true) }
        let ck = "quota.probe." + p.id.uuidString
        // 填了账户访问令牌：直接问站点要账户余额（这才是真正的“余额”）
        var acct: [QuotaRow] = []
        if !p.accountToken.trimmingCharacters(in: .whitespaces).isEmpty {
            acct = await newAPIAccount(roots, token: p.accountToken.trimmingCharacters(in: .whitespaces), uid: p.accountUserID.trimmingCharacters(in: .whitespaces))
        }
        do {
            var out = try await eachKey(keys) { try await smart(roots, key: $0, cacheKey: ck) }
            if !acct.isEmpty { out.rows = acct + out.rows.filter { $0.label != "账户余额" }.map { r in var y = r; if y.label == "剩余余额" { y.label = "这个 Key 剩余" }; return y } }
            return out
        } catch {
            if !acct.isEmpty { return Out(vendor: "中转站账户", rows: acct, plan: "", source: "/api/user/self") }
            throw error
        }
    }

    /// 多个 Key 时逐个查，行名前加 Key 序号。
    private static func eachKey(_ keys: [String], _ f: (String) async throws -> Out) async throws -> Out {
        var merged = Out()
        var firstError: Error?
        let list = Array(keys.prefix(5))
        for (i, k) in list.enumerated() {
            do {
                let r = try await f(k)
                if merged.vendor.isEmpty { merged.vendor = r.vendor; merged.source = r.source; merged.plan = r.plan }
                let tag = list.count > 1 ? "Key \(i + 1) · " : ""
                let rows = r.rows.map { (x: QuotaRow) -> QuotaRow in
                    var y = x; y.label = tag + x.label; return y
                }
                merged.rows.append(contentsOf: rows)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if merged.rows.isEmpty, let e = firstError { throw e }
        return merged
    }

    // MARK: 工具

    private static func get(_ url: String, key: String, headers: [String: String] = [:], timeout: TimeInterval = 20) async throws -> [String: Any] {
        guard let u = URL(string: url) else { throw Failure(message: "地址无效") }
        var req = URLRequest(url: u)
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let denied = code == 401 || code == 403
            throw Failure(message: denied ? "这个 Key 没有查询权限（HTTP \(code)）" : "HTTP \(code)",
                          unsupported: code == 404 || code == 405, denied: denied)
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failure(message: "返回内容不是 JSON", unsupported: true)
        }
        return obj
    }

    static func num(_ v: Any?) -> Double? {
        switch v {
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let s as String: return Double(s.trimmingCharacters(in: .whitespaces))
        case let n as NSNumber: return n.doubleValue
        default: return nil
        }
    }

    static func money(_ v: Double, _ cur: String) -> String {
        let table: [String: String] = ["CNY": "¥", "RMB": "¥", "USD": "$", "EUR": "€"]
        let sym = table[cur.uppercased()] ?? (cur.isEmpty ? "" : cur + " ")
        return sym + String(format: v > 0 && v < 0.01 ? "%.4f" : "%.2f", v)
    }

    static func after(_ s: Double) -> String {
        if s <= 0 { return "即将重置" }
        let m = Int(s / 60)
        if m < 60 { return "\(max(m, 1)) 分钟后重置" }
        let h = m / 60
        if h < 48 {
            let rest = m % 60 > 0 ? " \(m % 60) 分" : ""
            return "\(h) 小时\(rest)后重置"
        }
        return "\(h / 24) 天后重置"
    }

    static func windowName(_ secs: Double) -> String {
        let s = Int(secs)
        if s == 604_800 { return "每周额度" }
        if s > 0, s % 86400 == 0 { return "\(s / 86400) 天额度" }
        if s > 0, s % 3600 == 0 { return "\(s / 3600) 小时额度" }
        if s > 0 { return "\(max(s / 60, 1)) 分钟额度" }
        return "额度"
    }

    private static func parseDate(_ s: String) -> Date? {
        let a = ISO8601DateFormatter()
        a.formatOptions = [.withInternetDateTime]
        if let d = a.date(from: s) { return d }
        let b = ISO8601DateFormatter()
        b.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return b.date(from: s)
    }

    private static func resetNote(_ d: [String: Any]) -> String {
        for k in ["reset_at", "resetAt", "reset_time", "resetTime"] {
            guard let v = d[k] else { continue }
            if let n = num(v), !(v is String) {
                let t = n > 1e11 ? n / 1000 : n
                return after(Date(timeIntervalSince1970: t).timeIntervalSinceNow)
            }
            if let s = v as? String, let dt = parseDate(s) { return after(dt.timeIntervalSinceNow) }
        }
        for k in ["reset_after_seconds", "reset_in", "resetIn", "ttl"] {
            if let n = num(d[k]) { return after(n) }
        }
        return ""
    }

    private static func ymd(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    // MARK: 各家

    private static func deepseek(_ key: String) async throws -> Out {
        let o = try await get("https://api.deepseek.com/user/balance", key: key)
        var r = Out(vendor: "DeepSeek", source: "api.deepseek.com/user/balance")
        for b in (o["balance_infos"] as? [[String: Any]]) ?? [] {
            let cur = (b["currency"] as? String) ?? ""
            guard let total = num(b["total_balance"]) else { continue }
            var note = ""
            if let g = num(b["granted_balance"]), let t = num(b["topped_up_balance"]) {
                note = "充值 \(money(t, cur)) · 赠送 \(money(g, cur))"
            }
            r.rows.append(QuotaRow(label: "账户余额", value: money(total, cur), note: note))
        }
        if (o["is_available"] as? Bool) == false { r.rows.append(QuotaRow(label: "状态", value: "余额不足，暂时无法调用")) }
        if r.rows.isEmpty { throw Failure(message: "返回里没有余额信息", unsupported: true) }
        return r
    }

    private static func moonshot(_ key: String, intl: Bool) async throws -> Out {
        let base = intl ? "https://api.moonshot.ai" : "https://api.moonshot.cn"
        let o = try await get(base + "/v1/users/me/balance", key: key)
        let d = (o["data"] as? [String: Any]) ?? o
        let cur = intl ? "USD" : "CNY"
        guard let avail = num(d["available_balance"]) else { throw Failure(message: "返回里没有余额信息", unsupported: true) }
        var r = Out(vendor: "Moonshot", source: "/v1/users/me/balance")
        r.rows.append(QuotaRow(label: "可用余额", value: money(avail, cur)))
        if let v = num(d["voucher_balance"]) { r.rows.append(QuotaRow(label: "代金券", value: money(v, cur))) }
        if let c = num(d["cash_balance"]) { r.rows.append(QuotaRow(label: "现金余额", value: money(c, cur))) }
        return r
    }

    private static func siliconflow(_ key: String, intl: Bool) async throws -> Out {
        let base = intl ? "https://api.siliconflow.com" : "https://api.siliconflow.cn"
        let o = try await get(base + "/v1/user/info", key: key)
        let d = (o["data"] as? [String: Any]) ?? o
        let cur = intl ? "USD" : "CNY"
        guard let total = num(d["totalBalance"]) else { throw Failure(message: "返回里没有余额信息", unsupported: true) }
        var r = Out(vendor: "硅基流动", source: "/v1/user/info")
        r.rows.append(QuotaRow(label: "总余额", value: money(total, cur)))
        if let c = num(d["chargeBalance"]) { r.rows.append(QuotaRow(label: "充值余额", value: money(c, cur))) }
        if let g = num(d["balance"]) { r.rows.append(QuotaRow(label: "赠送余额", value: money(g, cur))) }
        return r
    }

    private static func openrouter(_ key: String) async throws -> Out {
        var firstErr: Error?
        var keyData: [String: Any] = [:]
        var credData: [String: Any] = [:]
        do {
            let o = try await get("https://openrouter.ai/api/v1/key", key: key)
            keyData = (o["data"] as? [String: Any]) ?? [:]
        } catch { firstErr = error }
        do {
            let o = try await get("https://openrouter.ai/api/v1/credits", key: key)
            credData = (o["data"] as? [String: Any]) ?? [:]
        } catch { if firstErr == nil { firstErr = error } }
        var r = Out(vendor: "OpenRouter", source: "/api/v1/key · /api/v1/credits")
        if let total = num(credData["total_credits"]), let used = num(credData["total_usage"]) {
            r.rows.append(QuotaRow(label: "账户余额", value: money(total - used, "USD"),
                                   fraction: total > 0 ? min(1, max(0, used / total)) : nil,
                                   note: "累计充值 \(money(total, "USD")) · 已用 \(money(used, "USD"))"))
        }
        if !keyData.isEmpty {
            if let limit = num(keyData["limit"]) {
                let remain = num(keyData["limit_remaining"]) ?? 0
                r.rows.append(QuotaRow(label: "这个 Key 的额度", value: "剩 " + money(remain, "USD"),
                                       fraction: limit > 0 ? min(1, max(0, 1 - remain / limit)) : nil,
                                       note: "上限 \(money(limit, "USD"))"))
            }
            if let v = num(keyData["usage_daily"]) { r.rows.append(QuotaRow(label: "今日已用", value: money(v, "USD"))) }
            if let v = num(keyData["usage_weekly"]) { r.rows.append(QuotaRow(label: "本周已用", value: money(v, "USD"))) }
            if let v = num(keyData["usage_monthly"]) { r.rows.append(QuotaRow(label: "本月已用", value: money(v, "USD"))) }
        }
        if r.rows.isEmpty, let e = firstErr { throw e }
        return r
    }

    private static func kimiRow(_ d: [String: Any], label: String?, window: [String: Any]?, fallback: String) -> QuotaRow? {
        guard let limit = num(d["limit"]), limit > 0 else { return nil }
        var used = 0.0
        if let u = num(d["used"]) { used = u } else if let rem = num(d["remaining"]) { used = limit - rem } else { return nil }
        var name = label ?? ""
        if name.isEmpty, let w = window, let dur = num(w["duration"]) {
            let unit = ((w["timeUnit"] as? String) ?? "").uppercased()
            var secs = dur * 60
            if unit.contains("HOUR") { secs = dur * 3600 }
            else if unit.contains("DAY") { secs = dur * 86400 }
            else if unit.contains("SECOND") { secs = dur }
            name = windowName(secs)
        }
        if name.isEmpty { name = fallback }
        let frac = min(1, max(0, used / limit))
        return QuotaRow(label: name, value: "\(Int(used.rounded())) / \(Int(limit.rounded()))", fraction: frac, note: resetNote(d))
    }

    private static func kimiOut(_ o: [String: Any]) -> Out? {
        var r = Out(vendor: "Kimi Code", source: "")
        func label(_ d: [String: Any]) -> String? {
            for k in ["name", "title", "scope"] {
                if let s = d[k] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(s.prefix(40)) }
            }
            return nil
        }
        if let u = o["usage"] as? [String: Any], let row = kimiRow(u, label: label(u), window: nil, fallback: "每周额度") {
            r.rows.append(row)
        }
        for (i, el) in ((o["limits"] as? [Any]) ?? []).enumerated() {
            guard let item = el as? [String: Any] else { continue }
            let detail = (item["detail"] as? [String: Any]) ?? item
            if let row = kimiRow(detail, label: label(item) ?? label(detail), window: item["window"] as? [String: Any], fallback: "额度 \(i + 1)") {
                r.rows.append(row)
            }
        }
        return r.rows.isEmpty ? nil : r
    }

    private static func kimiCode(host: String, key: String, headers: [String: String]) async throws -> Out {
        let h = host == "api.kimi.ai" ? "api.kimi.ai" : "api.kimi.com"
        let o = try await get("https://\(h)/coding/v1/usages", key: key, headers: headers)
        guard var r = kimiOut(o) else { throw Failure(message: "返回里没有可识别的额度", unsupported: true) }
        r.source = "\(h)/coding/v1/usages"
        return r
    }

    private static func windowRows(_ rl: [String: Any], prefix: String) -> [QuotaRow] {
        var rows: [QuotaRow] = []
        for key in ["primary_window", "secondary_window"] {
            guard let w = rl[key] as? [String: Any], let used = num(w["used_percent"]) else { continue }
            let secs = num(w["limit_window_seconds"]) ?? 0
            let name = secs > 0 ? windowName(secs) : (key == "primary_window" ? "短期额度" : "长期额度")
            rows.append(QuotaRow(label: prefix + name, value: "已用 \(Int(used.rounded()))%",
                                 fraction: min(1, max(0, used / 100)), note: resetNote(w)))
        }
        if (rl["limit_reached"] as? Bool) == true { rows.append(QuotaRow(label: prefix + "状态", value: "已达上限")) }
        return rows
    }

    private static func chatgpt(_ p: Provider) async throws -> Out {
        let o = try await get("https://chatgpt.com/backend-api/wham/usage", key: p.creds?.accessToken ?? "", headers: p.oauthHeaders)
        var r = Out(vendor: "ChatGPT", source: "chatgpt.com/backend-api/wham/usage")
        if let plan = o["plan_type"] as? String { r.plan = plan }
        if let rl = o["rate_limit"] as? [String: Any] { r.rows += windowRows(rl, prefix: "") }
        for extra in (o["additional_rate_limits"] as? [[String: Any]]) ?? [] {
            guard let name = extra["limit_name"] as? String, !name.isEmpty, let rl = extra["rate_limit"] as? [String: Any] else { continue }
            r.rows += windowRows(rl, prefix: name + " · ")
        }
        if let c = o["credits"] as? [String: Any], (c["has_credits"] as? Bool) == true {
            if (c["unlimited"] as? Bool) == true {
                r.rows.append(QuotaRow(label: "积分", value: "不限"))
            } else if let b = num(c["balance"]) {
                r.rows.append(QuotaRow(label: "积分余额", value: String(format: "%.2f", b)))
            }
        }
        if r.rows.isEmpty { throw Failure(message: "返回里没有额度窗口", unsupported: true) }
        return r
    }

    private static func openaiOfficial(_ key: String) async throws -> Out {
        guard key.hasPrefix("sk-admin") else {
            throw Failure(message: "OpenAI 官方只对管理员密钥（sk-admin-…）开放费用查询，普通 Key 看不到余额，用量以下方的请求记录为准", unsupported: true)
        }
        let start = Int(Date().addingTimeInterval(-30 * 86400).timeIntervalSince1970)
        let o = try await get("https://api.openai.com/v1/organization/costs?start_time=\(start)&bucket_width=1d&limit=31", key: key)
        var sum = 0.0
        for b in (o["data"] as? [[String: Any]]) ?? [] {
            for res in (b["results"] as? [[String: Any]]) ?? [] {
                if let a = res["amount"] as? [String: Any], let v = num(a["value"]) { sum += v }
            }
        }
        var r = Out(vendor: "OpenAI", source: "/v1/organization/costs")
        r.rows.append(QuotaRow(label: "近 30 天费用", value: money(sum, "USD")))
        return r
    }

    // MARK: 中转站

    private static func relayRoot(_ base: String) -> String {
        var s = ChatAPI.trimBase(base)
        if s.hasSuffix("/chat/completions") { s.removeLast("/chat/completions".count) }
        while s.hasSuffix("/") { s.removeLast() }
        if s.lowercased().hasSuffix("/v1") { s.removeLast(3) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private static func relayRoots(_ base: String) -> [String] {
        let r = relayRoot(base)
        guard !r.isEmpty, let u = URL(string: r), let scheme = u.scheme, let host = u.host else { return r.isEmpty ? [] : [r] }
        var origin = scheme + "://" + host
        if let port = u.port { origin += ":\(port)" }
        return origin == r ? [r] : [r, origin]
    }

    // MARK: 智能识别：不看域名，看返回的 JSON 长什么样

    private struct Probe {
        let id: String
        let path: String
        let parse: ([String: Any]) -> Out?
    }

    /// 越靠前越精确；通用启发式放最后，只在前面都没认出来时才采用。
    private static var probes: [Probe] {
        [
            Probe(id: "sub2api", path: "/v1/usage") { o in o["isValid"] is Bool ? ProviderQuota.sub2api(o) : nil },
            Probe(id: "newapi", path: "/api/usage/token") { o in
                guard let d = o["data"] as? [String: Any], d["total_granted"] != nil || d["total_available"] != nil else { return nil }
                return ProviderQuota.newAPI(d)
            },
            Probe(id: "deepseek", path: "/user/balance") { o in ProviderQuota.shapeDeepseek(o) ?? ProviderQuota.generic(o) },
            Probe(id: "moonshot", path: "/v1/users/me/balance") { o in ProviderQuota.shapeMoonshot(o) ?? ProviderQuota.generic(o) },
            Probe(id: "silicon", path: "/v1/user/info") { o in ProviderQuota.shapeSilicon(o) ?? ProviderQuota.generic(o) },
            Probe(id: "orcredits", path: "/api/v1/credits") { o in ProviderQuota.shapeORCredits(o) ?? ProviderQuota.generic(o) },
            Probe(id: "orkey", path: "/api/v1/key") { o in ProviderQuota.shapeORKey(o) },
            Probe(id: "kimi", path: "/coding/v1/usages") { o in ProviderQuota.kimiOut(o) },
            Probe(id: "billing", path: "/v1/dashboard/billing/subscription") { o in ProviderQuota.openAIBilling(o, usage: nil) },
            Probe(id: "g-credits", path: "/v1/credits") { o in ProviderQuota.generic(o) },
            Probe(id: "g-balance", path: "/v1/balance") { o in ProviderQuota.generic(o) },
            Probe(id: "g-ubalance", path: "/v1/user/balance") { o in ProviderQuota.generic(o) },
            Probe(id: "g-abalance", path: "/v1/account/balance") { o in ProviderQuota.generic(o) },
            Probe(id: "g-me", path: "/v1/me") { o in ProviderQuota.generic(o) },
            Probe(id: "g-key", path: "/v1/key") { o in ProviderQuota.generic(o) },
            Probe(id: "g-authkey", path: "/api/v1/auth/key") { o in ProviderQuota.generic(o) },
        ]
    }

    private static func tryProbe(_ pr: Probe, root: String, key: String) async -> (Out?, Bool) {
        do {
            let o = try await get(root + pr.path, key: key, timeout: 8)
            return (pr.parse(o), false)
        } catch let e as Failure {
            return (nil, e.denied)
        } catch {
            return (nil, false)
        }
    }

    private static func smart(_ roots: [String], key: String, cacheKey: String) async throws -> Out {
        let list = probes
        let defaults = UserDefaults.standard
        // 上次认出来的接口优先，通常一次请求就够
        if let c = defaults.string(forKey: cacheKey) {
            let parts = c.components(separatedBy: "|")
            if parts.count == 2, let pr = list.first(where: { $0.id == parts[1] }) {
                let r = await tryProbe(pr, root: parts[0], key: key)
                if let out = r.0 { return await finish(out, pr, root: parts[0], key: key) }
            }
            defaults.removeObject(forKey: cacheKey)
        }
        struct Hit { var pi: Int; var ri: Int; var out: Out }
        var hits: [Hit] = []
        var denied = false
        await withTaskGroup(of: (Int, Int, Out?, Bool).self) { g in
            for (ri, root) in roots.enumerated() {
                for (pi, pr) in list.enumerated() {
                    g.addTask {
                        let r = await tryProbe(pr, root: root, key: key)
                        return (ri, pi, r.0, r.1)
                    }
                }
            }
            for await r in g {
                if let o = r.2 { hits.append(Hit(pi: r.1, ri: r.0, out: o)) }
                if r.3 { denied = true }
            }
        }
        let ordered = hits.sorted { ($0.pi, $0.ri) < ($1.pi, $1.ri) }
        guard let best = ordered.first else {
            if denied { throw Failure(message: "这个 Key 没有查询余额的权限（服务商拒绝了请求）", denied: true) }
            throw Failure(message: "没有识别到这家的余额接口（已试 \(list.count) 种常见接口），用量以下方的请求记录为准", unsupported: true)
        }
        let pr = list[best.pi]
        defaults.set(roots[best.ri] + "|" + pr.id, forKey: cacheKey)
        return await finish(best.out, pr, root: roots[best.ri], key: key)
    }

    private static func finish(_ out: Out, _ pr: Probe, root: String, key: String) async -> Out {
        var o = out
        if pr.id == "billing" {
            let end = ymd(Date().addingTimeInterval(86400))
            let begin = ymd(Date().addingTimeInterval(-90 * 86400))
            let sub = try? await get(root + pr.path, key: key, timeout: 8)
            let use = try? await get(root + "/v1/dashboard/billing/usage?start_date=\(begin)&end_date=\(end)", key: key, timeout: 8)
            if let s = sub, let b = openAIBilling(s, usage: use) { o = b }
        }
        if pr.id == "newapi" {
            let (per, disp) = await siteStatus(root)
            if let t = try? await get(root + pr.path, key: key, timeout: 8), let d = t["data"] as? [String: Any] { o = newAPI(d, per: per, disp: disp) }
        }
        o.source = pr.path
        return o
    }

    // MARK: 按返回结构识别

    private static func shapeDeepseek(_ o: [String: Any]) -> Out? {
        guard let infos = o["balance_infos"] as? [[String: Any]] else { return nil }
        var r = Out(vendor: "DeepSeek 格式", source: "")
        for b in infos {
            let cur = (b["currency"] as? String) ?? ""
            guard let total = num(b["total_balance"]) else { continue }
            r.rows.append(QuotaRow(label: "账户余额", value: money(total, cur)))
        }
        return r.rows.isEmpty ? nil : r
    }

    private static func shapeMoonshot(_ o: [String: Any]) -> Out? {
        let d = (o["data"] as? [String: Any]) ?? o
        guard let avail = num(d["available_balance"]) else { return nil }
        var r = Out(vendor: "Moonshot 格式", source: "")
        r.rows.append(QuotaRow(label: "可用余额", value: money(avail, "")))
        if let v = num(d["voucher_balance"]) { r.rows.append(QuotaRow(label: "代金券", value: money(v, ""))) }
        if let c = num(d["cash_balance"]) { r.rows.append(QuotaRow(label: "现金余额", value: money(c, ""))) }
        return r
    }

    private static func shapeSilicon(_ o: [String: Any]) -> Out? {
        let d = (o["data"] as? [String: Any]) ?? o
        guard let total = num(d["totalBalance"]) else { return nil }
        var r = Out(vendor: "硅基流动格式", source: "")
        r.rows.append(QuotaRow(label: "总余额", value: money(total, "")))
        if let c = num(d["chargeBalance"]) { r.rows.append(QuotaRow(label: "充值余额", value: money(c, ""))) }
        if let g = num(d["balance"]) { r.rows.append(QuotaRow(label: "赠送余额", value: money(g, ""))) }
        return r
    }

    private static func shapeORCredits(_ o: [String: Any]) -> Out? {
        guard let d = o["data"] as? [String: Any], let total = num(d["total_credits"]), let used = num(d["total_usage"]) else { return nil }
        var r = Out(vendor: "OpenRouter 格式", source: "")
        r.rows.append(QuotaRow(label: "账户余额", value: money(total - used, "USD"),
                               fraction: total > 0 ? min(1, max(0, used / total)) : nil,
                               note: "累计充值 \(money(total, "USD")) · 已用 \(money(used, "USD"))"))
        return r
    }

    private static func shapeORKey(_ o: [String: Any]) -> Out? {
        guard let d = o["data"] as? [String: Any], d["usage"] != nil, d["limit"] != nil || d["limit_remaining"] != nil || d["label"] != nil else { return nil }
        var r = Out(vendor: "OpenRouter 格式", source: "")
        if let limit = num(d["limit"]) {
            let remain = num(d["limit_remaining"]) ?? 0
            r.rows.append(QuotaRow(label: "这个 Key 的额度", value: "剩 " + money(remain, "USD"),
                                   fraction: limit > 0 ? min(1, max(0, 1 - remain / limit)) : nil,
                                   note: "上限 \(money(limit, "USD"))"))
        } else {
            r.rows.append(QuotaRow(label: "这个 Key 的额度", value: "不限"))
        }
        if let v = num(d["usage"]) { r.rows.append(QuotaRow(label: "累计已用", value: money(v, "USD"))) }
        if let v = num(d["usage_daily"]) { r.rows.append(QuotaRow(label: "今日已用", value: money(v, "USD"))) }
        if let v = num(d["usage_monthly"]) { r.rows.append(QuotaRow(label: "本月已用", value: money(v, "USD"))) }
        return r
    }

    /// 兜底：在返回的 JSON 里按字段名找“剩余 / 总额 / 已用”。
    private static func generic(_ o: [String: Any]) -> Out? {
        struct Item { var key: String; var depth: Int; var val: Double }
        var items: [Item] = []
        var currency = ""
        func walk(_ v: [String: Any], _ depth: Int) {
            if depth > 3 { return }
            if currency.isEmpty, let c = v["currency"] as? String, !c.isEmpty { currency = c.uppercased() }
            for (k, x) in v {
                let nk = k.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
                if let d = x as? [String: Any] {
                    if nk.contains("rate") || nk.contains("window") || nk.contains("model") { continue }
                    walk(d, depth + 1)
                } else if let n = num(x), x is String || x is NSNumber {
                    items.append(Item(key: nk, depth: depth, val: n))
                }
            }
        }
        walk(o, 0)
        func pick(_ names: Set<String>) -> Double? {
            items.filter { names.contains($0.key) }.sorted { $0.depth < $1.depth }.first?.val
        }
        let remainNames: Set<String> = ["balance", "remaining", "available", "availablebalance", "totalavailable", "remainquota",
                                        "quotaremaining", "leftquota", "remain", "totalbalance", "creditbalance", "credits",
                                        "availablecredits", "limitremaining", "remainingquota", "remainingbalance", "remainingcredits"]
        let totalNames: Set<String> = ["total", "limit", "totalgranted", "granted", "totalcredits", "hardlimitusd", "quota",
                                       "totalquota", "totalamount", "grantedamount"]
        let usedNames: Set<String> = ["used", "usage", "totalused", "totalusage", "consumed", "spent", "usedquota", "usedamount",
                                      "totalcost", "cost", "usagetotal"]
        let total = pick(totalNames), used = pick(usedNames)
        var remain = pick(remainNames)
        if remain == nil, let t = total, let u = used, t > 0, t >= u { remain = t - u }
        guard let rem = remain else { return nil }
        func fmt(_ v: Double) -> String {
            if v >= 100_000_000 { return "不限" }
            return currency.isEmpty ? String(format: "%.2f", v) : money(v, currency)
        }
        var frac: Double? = nil
        if let t = total, t > 0, t < 100_000_000, let u = used { frac = min(1, max(0, u / t)) }
        var r = Out(vendor: "智能识别", source: "")
        r.rows.append(QuotaRow(label: "剩余", value: fmt(rem), fraction: frac, note: currency.isEmpty ? "单位以服务商为准" : ""))
        if let t = total { r.rows.append(QuotaRow(label: "总限额", value: fmt(t))) }
        if let u = used { r.rows.append(QuotaRow(label: "已用", value: fmt(u))) }
        return r
    }

    private static func sub2api(_ o: [String: Any]) -> Out {
        var r = Out(vendor: "中转站（Sub2API）", source: "/v1/usage")
        let totalUsage = (o["usage"] as? [String: Any])?["total"] as? [String: Any]
        let keyUsed = num(totalUsage?["actual_cost"])
        if (o["mode"] as? String) == "quota_limited" {
            let q = (o["quota"] as? [String: Any]) ?? [:]
            let limit = num(q["limit"]), remaining = num(q["remaining"])
            let used = num(q["used"]) ?? keyUsed
            if let rem = remaining {
                var frac: Double? = nil
                if let l = limit, l > 0, let u = used { frac = min(1, max(0, u / l)) }
                r.rows.append(QuotaRow(label: "剩余余额", value: money(max(0, rem), "USD"), fraction: frac))
            }
            if let l = limit { r.rows.append(QuotaRow(label: "Key 总限额", value: money(l, "USD"))) }
            if let u = used { r.rows.append(QuotaRow(label: "已用", value: money(u, "USD"))) }
        } else if let b = num(o["balance"]) {
            r.rows.append(QuotaRow(label: "账户余额", value: money(b, "USD")))
            if let u = keyUsed { r.rows.append(QuotaRow(label: "这个 Key 累计花费", value: money(u, "USD"))) }
        } else if let rem = num(o["remaining"]) {
            r.rows.append(QuotaRow(label: "订阅额度", value: rem < 0 ? "不限" : money(rem, "USD")))
            if let u = keyUsed { r.rows.append(QuotaRow(label: "已用", value: money(u, "USD"))) }
        } else if let u = keyUsed {
            r.rows.append(QuotaRow(label: "累计花费", value: money(u, "USD")))
        }
        if (o["isValid"] as? Bool) == false { r.rows.append(QuotaRow(label: "状态", value: "Key 已失效")) }
        return r
    }

    /// 自定义余额接口：GET 路径，按点号路径取字段
    private static func customBalance(_ p: Provider, root: String, key: String) async throws -> Out {
        var path = p.balancePath.trimmingCharacters(in: .whitespaces)
        if !path.hasPrefix("/") && !path.hasPrefix("http") { path = "/" + path }
        let o = try await get(path.hasPrefix("http") ? path : root + path, key: key, timeout: 15)
        var r = Out(vendor: "自定义接口", source: path)
        let field = p.balanceField.trimmingCharacters(in: .whitespaces)
        if field.isEmpty {
            if let g = generic(o) { r.rows = g.rows } else { r.rows = [QuotaRow(label: "返回", value: String(String(decoding: (try? JSONSerialization.data(withJSONObject: o)) ?? Data(), as: UTF8.self).prefix(160)))] }
            return r
        }
        var cur: Any? = o
        for part in field.split(separator: ".") {
            if let d = cur as? [String: Any] { cur = d[String(part)] }
            else if let a = cur as? [Any], let i = Int(part), a.indices.contains(i) { cur = a[i] }
            else { cur = nil }
        }
        guard let v = cur else { throw Failure(message: "返回里没有字段 \(field)", unsupported: true) }
        if let d = num(v) { r.rows = [QuotaRow(label: "余额", value: String(format: "%g", d))] } else { r.rows = [QuotaRow(label: "余额", value: "\(v)")] }
        return r
    }

    /// New API 系列站点：用系统访问令牌读账户余额（/api/user/self）
    private static func newAPIAccount(_ roots: [String], token: String, uid: String) async -> [QuotaRow] {
        var hs: [String: String] = ["Authorization": token]
        if !uid.isEmpty { for k in ["New-Api-User", "Veloera-User", "voapi-user", "User-id", "Rix-Api-User"] { hs[k] = uid } }
        for root in roots {
            guard let o = try? await get(root + "/api/user/self", key: "", headers: hs, timeout: 10),
                  let d = o["data"] as? [String: Any], let quota = num(d["quota"]) else { continue }
            let (per, disp) = await siteStatus(root)
            var rows = [QuotaRow(label: "账户余额", value: disp.fmt(quota, per: per), note: "剩余额度 \(units(quota))")]
            if let u = num(d["used_quota"]) { rows.append(QuotaRow(label: "账户累计已用", value: disp.fmt(u, per: per))) }
            return rows
        }
        return [QuotaRow(label: "账户余额", value: "查询失败", note: "请检查系统访问令牌和用户 ID")]
    }

    /// 站点自己设置的显示币种（美元 / 人民币 / 自定义 / 只显示额度）：按站点说的来，不自己换算。
    private struct Disp {
        var cur = "USD"; var mul = 1.0; var tokens = false
        func fmt(_ units: Double, per: Double) -> String {
            tokens ? ProviderQuota.unitsText(units) : ProviderQuota.money(units / per * mul, cur)
        }
    }

    private static func siteStatus(_ root: String) async -> (per: Double, disp: Disp) {
        var per = 500_000.0, disp = Disp()
        if let st = try? await get(root + "/api/status", key: "", timeout: 6), let d = st["data"] as? [String: Any] {
            if let q = num(d["quota_per_unit"]), q > 0 { per = q }
            switch (d["quota_display_type"] as? String)?.uppercased() ?? "" {
            case "CNY": disp = Disp(cur: "CNY", mul: num(d["usd_exchange_rate"]) ?? 1)
            case "CUSTOM": disp = Disp(cur: (d["custom_currency_symbol"] as? String) ?? "", mul: num(d["custom_currency_exchange_rate"]) ?? 1)
            case "TOKENS": disp.tokens = true
            default: if (d["display_in_currency"] as? Bool) == false { disp.tokens = true }
            }
        }
        return (per, disp)
    }

    static func unitsText(_ v: Double) -> String { units(v) + " 额度" }

    private static func units(_ v: Double) -> String {
        abs(v) >= 10_000 ? String(format: "%.1f 万", v / 10_000) : String(Int(v.rounded()))
    }

    private static func newAPI(_ d: [String: Any], per: Double = 500_000, disp: Disp = Disp()) -> Out {
        var r = Out(vendor: "中转站（New API）", source: "/api/usage/token")
        let granted = num(d["total_granted"]), used = num(d["total_used"]), avail = num(d["total_available"])
        let unlimited = (d["unlimited_quota"] as? Bool) == true || ((granted ?? 0) < 0)
        if unlimited {
            // 无限额的 Key 花的是账户余额，只靠 Key 查不到账户里还剩多少
            r.rows.append(QuotaRow(label: "账户余额", value: "需要访问令牌",
                                   note: "这个 Key 没有限额，花的是账户余额。在服务商设置 → 获取账户余额里填系统访问令牌和用户 ID 才能看到。"))
            if let u = used { r.rows.append(QuotaRow(label: "这个 Key 累计已用", value: disp.fmt(u, per: per))) }
        } else if let a = avail {
            var frac: Double? = nil
            if let g = granted, g > 0, let u = used { frac = min(1, max(0, u / g)) }
            r.rows.append(QuotaRow(label: "剩余余额", value: disp.fmt(max(0, a), per: per), fraction: frac, note: "剩余额度 \(units(a))"))
            if let u = used { r.rows.append(QuotaRow(label: "已用", value: disp.fmt(u, per: per))) }
            if let g = granted { r.rows.append(QuotaRow(label: "Key 总限额", value: disp.fmt(g, per: per))) }
        }
        if let n = d["name"] as? String, !n.isEmpty { r.plan = n }
        return r
    }

    private static func openAIBilling(_ sub: [String: Any], usage: [String: Any]?) -> Out? {
        let s = (sub["data"] as? [String: Any]) ?? sub
        let u = usage.flatMap { ($0["data"] as? [String: Any]) ?? $0 }
        var usedUSD: Double? = nil
        if let cents = num(u?["total_usage"]) { usedUSD = cents / 100 } else if let v = num(u?["used_usd"]) { usedUSD = v }
        var r = Out(vendor: "中转站（账单接口）", source: "/v1/dashboard/billing")
        if let b = num(s["balance"]) {
            r.rows.append(QuotaRow(label: "账户余额", value: money(b, "USD")))
            if let used = usedUSD { r.rows.append(QuotaRow(label: "已用", value: money(used, "USD"))) }
            return r
        }
        guard let hard = num(s["hard_limit_usd"]) else { return nil }
        if hard >= 100_000_000 {
            r.rows.append(QuotaRow(label: "账户余额", value: "需要访问令牌", note: "这个 Key 没有限额，花的是账户余额；在服务商设置 → 获取账户余额里填系统访问令牌和用户 ID 才能看到"))
            if let used = usedUSD { r.rows.append(QuotaRow(label: "已用", value: money(used, "USD"))) }
        } else {
            var frac: Double? = nil
            if let used = usedUSD, hard > 0 { frac = min(1, max(0, used / hard)) }
            if let used = usedUSD {
                r.rows.append(QuotaRow(label: "剩余余额", value: money(max(0, hard - used), "USD"), fraction: frac))
                r.rows.append(QuotaRow(label: "已用", value: money(used, "USD")))
            }
            r.rows.append(QuotaRow(label: usedUSD == nil ? "Key 限额" : "Key 总限额", value: money(hard, "USD"),
                                   note: usedUSD == nil ? "没读到已用金额，算不出实际剩余" : ""))
        }
        return r
    }
}

// MARK: 自动刷新

@MainActor @Observable
final class QuotaCenter {
    static let shared = QuotaCenter()
    var infos: [UUID: QuotaInfo] = [:]
    var busy = false
    @ObservationIgnored private var lastAuto = Date.distantPast
    @ObservationIgnored private let launched = Date()

    func refresh(_ providers: [Provider]) async {
        guard !busy else { return }
        busy = true
        lastAuto = Date()
        var list: [Provider] = []
        for p in providers {
            if p.isOAuth || !p.keys.isEmpty {
                list.append(p)
                var i = infos[p.id] ?? QuotaInfo(id: p.id, name: p.name.isEmpty ? "未命名" : p.name)
                i.loading = true
                infos[p.id] = i
            } else {
                var i = QuotaInfo(id: p.id, name: p.name.isEmpty ? "未命名" : p.name)
                i.status = .unsupported; i.message = "还没有填写 Key"
                infos[p.id] = i
            }
        }
        await withTaskGroup(of: QuotaInfo.self) { group in
            for p in list { group.addTask { await ProviderQuota.fetch(p) } }
            for await r in group { self.infos[r.id] = r }
        }
        busy = false
    }

    /// 启动 / 回到前台时静默刷新，至少隔 15 分钟。
    func autoRefresh(_ providers: [Provider]) {
        // 启动后 4 秒内不查，别和首屏抢网络
        guard !busy, Date().timeIntervalSince(launched) > 4, Date().timeIntervalSince(lastAuto) > 900, !providers.isEmpty else { return }
        Task { await refresh(providers) }
    }
}
