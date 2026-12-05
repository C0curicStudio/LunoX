import SwiftUI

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
    var status: Status?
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

    func switchAgent(to target: Agent, provider: Provider?, model: String, allTiers: Bool, resumeID: String? = nil, resumeCwd: String? = nil) async {
        guard !busy else { return }
        busy = true; log = []; error = nil
        defer { busy = false }
        func step(_ s: String) { log.append(s) }
        do {
            await refresh()
            let current = Agent(rawValue: status?.mode ?? "")
            if let cur = current, cur != target, status?.tmux.contains(cur.session) == true {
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
            step("完成")
            await refresh()
        } catch { self.error = error.localizedDescription; log.append("出错") }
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
