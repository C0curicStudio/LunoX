import SwiftUI
import UserNotifications

/// claude-dev 服务器：通过 SSH（tailnet 内）管理 Claude Code / Hermes、tmux 会话和 agentmemory。
@MainActor @Observable
final class DevServer {
    static let shared = DevServer()

    struct Status {
        var claudeBase = "", claudeModel = ""
        var claudeAPI = false
        var cleanup: Int?
        var mode = ""
        var tmux: [String] = []
        var claudeVersion = "", hermesVersion = ""
        var hasAgents = false, hasProgress = false
        var amClaude = false, amHermes = false
    }

    enum Agent: String, CaseIterable, Identifiable {
        case ccSub, ccAPI, hermes
        var id: String { rawValue }
        var title: String { self == .ccSub ? "Claude Code（订阅）" : (self == .ccAPI ? "Claude Code（API 模型）" : "Hermes") }
        var session: String { self == .hermes ? "hermes" : "cc" }
    }

    var host: String { didSet { UserDefaults.standard.set(host, forKey: "dev.host") } }
    var user: String { didSet { UserDefaults.standard.set(user, forKey: "dev.user") } }
    var key: String { didSet { UserDefaults.standard.set(key, forKey: "dev.key") } }
    var ttlDays: Int { didSet { UserDefaults.standard.set(ttlDays, forKey: "dev.ttl") } }
    weak var store: AppStore?
    var status: Status?
    /// 通知：服务器上的观察者 + App 内本地通知；推送渠道可选（ntfy / Bark / Webhook）
    var notifyOn: Bool { didSet { UserDefaults.standard.set(notifyOn, forKey: "dev.notify") } }
    var pushKind: String { didSet { UserDefaults.standard.set(pushKind, forKey: "dev.pushKind") } }
    var pushURL: String { didSet { UserDefaults.standard.set(pushURL, forKey: "dev.pushURL") } }
    var events: [DevEvent] = []
    var quotaSession: String?
    var showQuota = false
    var quotaNote: String?
    private var offset = -1
    var busy = false
    var error: String?
    var log: [String] = []

    init() {
        let ud = UserDefaults.standard
        host = ud.string(forKey: "dev.host") ?? ""
        user = ud.string(forKey: "dev.user") ?? "root"
        key = ud.string(forKey: "dev.key") ?? ""
        let t = ud.integer(forKey: "dev.ttl")
        ttlDays = t > 0 ? t : 3
        notifyOn = ud.bool(forKey: "dev.notify")
        pushKind = ud.string(forKey: "dev.pushKind") ?? ""
        pushURL = ud.string(forKey: "dev.pushURL") ?? ""
        UNUserNotificationCenter.current().delegate = DevNotifyDelegate.shared
    }

    var configured: Bool { !host.trimmingCharacters(in: .whitespaces).isEmpty }
    private var address: String {
        let h = host.trimmingCharacters(in: .whitespaces)
        return h.contains(":") && !h.hasPrefix("[") && h.filter({ $0 == ":" }).count == 1 ? h : "\(h):22"
    }

    func run(_ payload: [String: Any]) async throws -> [String: Any] {
        guard configured else { throw DevError.msg("先填服务器地址") }
        let addr = address, u = user, k = key
        let body = DevScripts.source + "\n#PAYLOAD\n" + (String(data: (try? JSONSerialization.data(withJSONObject: payload)) ?? Data(), encoding: .utf8) ?? "{}")
        let raw: String = await Task.detached { Tailscale.ssh(addr: addr, user: u, key: k, cmd: DevScripts.launcher, stdin: body) }.value
        guard let d = raw.data(using: .utf8), let r = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw DevError.msg("SSH 返回无法解析") }
        if let f = r["fail"] as? String, !f.isEmpty { throw DevError.msg(Self.friendly(f)) }
        let out = (r["out"] as? String) ?? "", code = (r["code"] as? Int) ?? 0
        if code != 0 { throw DevError.msg("命令失败：" + String(((r["err"] as? String) ?? "").suffix(300))) }
        let last = out.split(separator: "\n").last.map(String.init) ?? ""
        guard let j = last.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: j) as? [String: Any] else {
            throw DevError.msg("服务器没有返回结果（可能没装 python3）")
        }
        return o
    }

    private static func friendly(_ f: String) -> String {
        if f.contains("unable to authenticate") { return "SSH 认证失败：Tailscale SSH 未对本设备放行，或需要填私钥" }
        if f.contains("no such host") || f.contains("i/o timeout") || f.contains("timeout") { return "连不上服务器：检查 Tailscale 是否已连接、地址是否正确" }
        return f
    }

    func refresh() async {
        busy = true; defer { busy = false }
        do {
            let r = try await run(["op": "status"])
            var s = Status()
            let c = r["claude"] as? [String: Any] ?? [:]
            s.claudeBase = c["base"] as? String ?? ""; s.claudeModel = c["model"] as? String ?? ""
            s.claudeAPI = c["api"] as? Bool ?? false; s.cleanup = c["cleanup"] as? Int
            s.mode = r["mode"] as? String ?? ""; s.tmux = r["tmux"] as? [String] ?? []
            s.claudeVersion = r["claudeVersion"] as? String ?? ""; s.hermesVersion = r["hermesVersion"] as? String ?? ""
            let f = r["files"] as? [String: Bool] ?? [:]
            s.hasAgents = f["AGENTS.md"] ?? false; s.hasProgress = f["PROGRESS.md"] ?? false
            s.amClaude = r["amClaude"] as? Bool ?? false; s.amHermes = r["amHermes"] as? Bool ?? false
            status = s; error = nil
        } catch { self.error = error.localizedDescription }
    }

    // MARK: 切换 agent + 交接

    func switchAgent(to target: Agent, provider: Provider?, model: String, allTiers: Bool, resumeID: String? = nil, resumeCwd: String? = nil, skipHandoff: Bool = false) async {
        guard !busy else { return }
        busy = true; log = []; error = nil
        defer { busy = false }
        func step(_ s: String) { log.append(s) }
        do {
            await refresh()
            let current = Agent(rawValue: status?.mode ?? "")
            if !skipHandoff, let cur = current, cur != target, status?.tmux.contains(cur.session) == true {
                step("让 \(cur.title) 写交接…")
                let token = "HANDOFF-" + String(UUID().uuidString.prefix(6))
                let ask = "【交接】请把当前任务的进度、已完成、待办、关键决定写进 ~/work/PROGRESS.md，并用 agentmemory 的 memory_save 存一条记忆（ttlDays 设为 \(ttlDays)）。全部做完后回复这个暗号：\(token)"
                _ = try await run(["op": "send", "session": cur.session, "text": ask, "keys": ["Enter"]])
                var done = false
                for _ in 0..<40 {
                    try await Task.sleep(nanoseconds: 3_000_000_000)
                    let r = try await run(["op": "capture", "session": cur.session, "lines": 200])
                    if ((r["text"] as? String) ?? "").components(separatedBy: token).count - 1 >= 2 { done = true; break }
                }
                step(done ? "交接已写好" : "等了 2 分钟没看到完成，继续切换（进度可能不完整）")
            }
            switch target {
            case .ccSub:
                step("写入 Claude Code 配置（订阅）…")
                _ = try await run(["op": "claude_env", "clear": true])
            case .ccAPI:
                guard let p = provider else { throw DevError.msg("先选一个模型提供商") }
                step("写入 Claude Code 配置（\(p.name)）…")
                let token = p.apiKey.split(whereSeparator: { $0 == "\n" || $0 == "," }).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
                _ = try await run(["op": "claude_env", "base": p.baseURL.trimmingCharacters(in: .whitespaces), "token": token, "model": model, "allTiers": allTiers])
            case .hermes:
                guard let p = provider else { throw DevError.msg("先选一个模型提供商") }
                step("写入 Hermes 配置（\(p.name)）…")
                let token = p.apiKey.split(whereSeparator: { $0 == "\n" || $0 == "," }).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
                let r = try await run(["op": "hermes_set", "base": p.baseURL.trimmingCharacters(in: .whitespaces), "token": token, "model": model])
                if (r["ok"] as? Bool) != true { throw DevError.msg("hermes config set 失败，请在终端里检查") }
            }
            step("启动 \(target.title)…")
            var cmd = target == .hermes ? "hermes" : "claude --continue"
            if target != .hermes, let id = resumeID { cmd = "claude --resume \(id)" }
            _ = try await run(["op": "tmux_start", "session": target.session, "cmd": cmd, "cwd": resumeCwd ?? "", "restart": true, "mode": target.rawValue])
            try await Task.sleep(nanoseconds: 6_000_000_000)
            if current != nil, current != target {
                step("让新 agent 先读 AGENTS.md / PROGRESS.md 并召回记忆…")
                let ask = "【接手】请先读 ~/work/AGENTS.md 和 ~/work/PROGRESS.md，再用 agentmemory 召回与当前任务相关的记忆，然后继续上一位 agent 的工作。"
                _ = try await run(["op": "send", "session": target.session, "text": ask, "keys": ["Enter"]])
            }
            if let p = provider, target != .ccSub {
                let ud = UserDefaults.standard
                ud.set(p.id.uuidString, forKey: target == .hermes ? "dev.hermesProvider" : "dev.apiProvider")
                ud.set(model, forKey: target == .hermes ? "dev.hermesModel" : "dev.apiModel")
            }
            step("完成")
            await refresh()
        } catch { self.error = error.localizedDescription; log.append("出错") }
    }

    // MARK: 通知 / 额度

    func setNotify(_ on: Bool) async {
        notifyOn = on; error = nil
        do {
            if on {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
                let r = try await run(["op": "watch_install", "script": DevScripts.watcher, "kind": pushKind, "url": pushURL])
                if (r["ok"] as? Bool) != true { throw DevError.msg(r["error"] as? String ?? "安装观察者失败") }
                offset = -1
            } else {
                _ = try await run(["op": "watch_stop"])
            }
        } catch { self.error = error.localizedDescription; notifyOn = false }
    }

    func savePush() async {
        guard notifyOn else { return }
        await setNotify(true)
    }

    /// 前台时轮询服务器上的事件，弹本地通知；额度用尽时弹出切换选择
    func pollEvents() async {
        guard configured, notifyOn else { return }
        while !Task.isCancelled {
            if let r = try? await run(["op": "events", "since": offset]) {
                let new = (r["offset"] as? Int) ?? offset
                if offset >= 0 {
                    for e in r["events"] as? [[String: Any]] ?? [] {
                        let ev = DevEvent(kind: e["kind"] as? String ?? "", session: e["session"] as? String ?? "", msg: e["msg"] as? String ?? "", t: e["t"] as? Int ?? 0)
                        events.insert(ev, at: 0)
                        notify(ev)
                        await deliver(ev)
                        if ev.kind == "quota" { quotaSession = ev.session; quotaNote = nil; showQuota = true }
                    }
                    events = Array(events.prefix(30))
                }
                offset = new
            }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
        }
    }

    /// agent 主动找你：把事件放进它的对话里（完成时附上画面末尾几行当摘要）
    private func deliver(_ e: DevEvent) async {
        let who = e.session == "hermes" ? "Hermes" : "Claude Code"
        let label = e.kind == "quota" ? "额度用尽" : (e.kind == "permission" ? "等你确认" : "任务完成")
        var body = "- **\(who)**：\(e.msg)"
        if e.kind != "quota", let r = try? await run(["op": "capture", "session": e.session, "lines": 40]) {
            let tail = ((r["text"] as? String) ?? "").split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(8)
            if !tail.isEmpty { body += "\n\n```\n" + tail.joined(separator: "\n") + "\n```" }
        }
        store?.receiveAgentMessage(agent: e.session == "hermes" ? "hermes" : "cc", text: body, label: label)
    }

    private func notify(_ e: DevEvent) {
        let c = UNMutableNotificationContent()
        c.title = e.session == "hermes" ? "Hermes" : "Claude Code"
        c.body = e.msg; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    /// 额度用尽后的一键切换：自动接着当前 Claude Code 会话（resume）；当前 agent 已经没额度，不再等它写交接
    func handleQuota(_ target: Agent, providers: [Provider]) async -> Bool {
        let ud = UserDefaults.standard
        let pk = target == .hermes ? "dev.hermesProvider" : "dev.apiProvider", mk = target == .hermes ? "dev.hermesModel" : "dev.apiModel"
        guard let id = ud.string(forKey: pk).flatMap(UUID.init(uuidString:)), let p = providers.first(where: { $0.id == id }), let m = ud.string(forKey: mk), !m.isEmpty else {
            quotaNote = "还没有为「\(target.title)」保存过提供商，先在 claude-dev 里手动切换一次。"
            return false
        }
        var sid: String?, cwd: String?
        if target != .hermes, let r = try? await run(["op": "sessions", "limit": 1]), let one = (r["sessions"] as? [[String: Any]])?.first {
            sid = one["id"] as? String; cwd = one["cwd"] as? String
        }
        await switchAgent(to: target, provider: p, model: m, allTiers: true, resumeID: sid, resumeCwd: cwd, skipHandoff: true)
        showQuota = false
        return error == nil
    }

    /// 本地所有已启用的连接器（含自定义）同步给云端 Claude Code；令牌只经 SSH 送达
    func syncConnectors(_ servers: [MCPServer]) async -> String {
        let list: [[String: Any]] = servers.filter { $0.enabled && !$0.url.isEmpty && $0.url.hasPrefix("http") }.map { s in
            var h = s.headers.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains(":") }
            if let t = s.oauthToken, !h.contains(where: { $0.lowercased().hasPrefix("authorization") }) { h.append("Authorization: Bearer " + t) }
            return ["name": s.name, "url": s.url, "headers": h]
        }
        guard !list.isEmpty else { return "没有可同步的连接器" }
        do {
            await Tailscale.shared.ensureRunning()
            let r = try await run(["op": "mcp_sync", "servers": list])
            let rs = r["results"] as? [[String: Any]] ?? []
            let ok = rs.filter { $0["ok"] as? Bool == true }.count
            let bad = rs.filter { $0["ok"] as? Bool != true }.compactMap { $0["name"] as? String }
            return "连接器已同步 \(ok)/\(rs.count)" + (bad.isEmpty ? "" : "，失败：" + bad.joined(separator: "、"))
        } catch { return error.localizedDescription }
    }

    /// 本地安装的技能同步给云端（Claude Code 与 Hermes 共用）
    func syncSkills(_ skills: [Skill]) async -> String {
        let list: [[String: Any]] = skills.filter { $0.enabled && !$0.name.isEmpty && !$0.content.isEmpty }.map {
            ["name": $0.name, "summary": $0.summary, "content": $0.content, "files": $0.files]
        }
        do {
            await Tailscale.shared.ensureRunning()
            let r = try await run(["op": "skills_sync", "skills": list])
            return "技能已同步 \(r["count"] as? Int ?? list.count) 个"
        } catch { return error.localizedDescription }
    }

    /// Claude 订阅用量（服务器上的 Claude Code 登录的是订阅账号时才有）
    func claudeUsage() async -> (rings: [UsageRingData], plan: String, error: String?) {
        do {
            await Tailscale.shared.ensureRunning()
            let r = try await run(["op": "cc_usage"])
            if let e = r["error"] as? String { return ([], "", e) }
            return (ClaudeUsage.parse(r["usage"]), r["plan"] as? String ?? "", nil)
        } catch { return ([], "", error.localizedDescription) }
    }

    func setCleanup(_ days: Int) async -> String? {
        do {
            let r = try await run(["op": "cleanup", "days": days])
            await refresh()
            return r["error"] as? String
        } catch { return error.localizedDescription }
    }
}

enum DevError: LocalizedError {
    case msg(String)
    var errorDescription: String? { if case .msg(let s) = self { return s }; return nil }
}


struct DevEvent: Identifiable, Hashable {
    let id = UUID()
    let kind: String, session: String, msg: String, t: Int
}

final class DevNotifyDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = DevNotifyDelegate()
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }
}
