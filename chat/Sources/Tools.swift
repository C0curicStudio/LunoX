import Foundation

// MARK: 模型

struct ToolCall: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var arguments: String
    var result: String?
    var isError = false
    /// 耗时（毫秒）
    var ms: Int?
    /// 浏览类工具：页面标题 / 网址 / 缩略图（Attachments 目录下的 id.jpg）
    var pageTitle: String?
    var pageURL: String?
    var thumb: String?
}

struct MCPServer: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = ""
    var url: String = ""
    /// 每行一个 “Header: value”
    var headers: String = ""
    var enabled = true
    /// 账号登录（OAuth）得到的令牌
    var oauthToken: String?
    var oauthRefresh: String?
    var oauthExpires: Date?
    var oauthClientID: String?
    var oauthTokenURL: String?
    /// 显示 logo 用的网站域名
    var logo: String?
    /// 是否同步到云端智能体：nil = 自动（不带令牌的才同步），true = 强制，false = 不同步
    var cloudSync: Bool?
}

struct WorldEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = ""
    /// 逗号分隔；为空表示始终生效
    var keywords: String = ""
    var content: String = ""
    var enabled = true
}

// MARK: 工具定义

struct ToolContext: @unchecked Sendable {
    var prefs: Prefs
    var skills: [Skill]
    var remember: @Sendable (String) async -> Void
    var lastImage: Data? = nil
    var agent: BrowserAgent? = nil
    var setPlan: (@Sendable ([PlanItem]) async -> Void)? = nil
    var delegate: (@Sendable ([String]) async -> String)? = nil
    var ops: AgentOps? = nil
}

struct ToolDef: @unchecked Sendable {
    let name: String
    let schema: [String: Any]            // OpenAI "function" 对象
    let run: @Sendable (String) async -> (text: String, isError: Bool)
    /// 连接器工具所属的服务名（用来按需启用）
    var group: String? = nil
}

enum ToolRegistry {
    /// 构建本轮可用的工具：内置 + 已启用的 MCP 服务。
    static func build(mcp: [MCPServer], search: SearchConfig, sandbox: Bool = false, ctx: ToolContext) async -> [ToolDef] {
        var tools = builtin(search: search)
        tools += memoryAndSkillTools(ctx)
        tools += PhoneTools.build(ctx)
        tools += HardwareTools.build(ctx)
        tools += AgentTools.build(ctx)
        if let a = ctx.agent { tools += await MainActor.run { a.tools() } }
        if sandbox { tools.append(shellTool()) }
        let live = mcp.filter { $0.enabled && !$0.url.isEmpty }
        // 连接器并行取工具列表（有缓存，失败的服务不会拖慢每条消息）
        let lists: [(MCPServer, [MCPTool])] = await withTaskGroup(of: (Int, MCPServer, [MCPTool]).self) { g in
            for (i, server) in live.enumerated() { g.addTask { (i, server, await MCPHub.shared.tools(server).tools) } }
            var r: [(Int, MCPServer, [MCPTool])] = []
            for await x in g { r.append(x) }
            return r.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
        }
        for (server, list) in lists {
            for t in list {
                let fname = mcpName(server, t.name)
                let original = t.name
                tools.append(ToolDef(
                    name: fname,
                    schema: ["name": fname, "description": t.description, "parameters": t.inputSchema],
                    run: { args in
                        do {
                            let obj = (try? JSONSerialization.jsonObject(with: Data(args.utf8))) as? [String: Any] ?? [:]
                            return (try await MCPHub.shared.call(server, name: original, args: obj), false)
                        } catch {
                            return ("调用失败：\(error.localizedDescription)", true)
                        }
                    }, group: server.name.isEmpty ? "连接器" : server.name))
            }
        }
        tools.removeAll { ctx.prefs.disabledTools.contains($0.name) }
        return tools
    }

    /// 模型看到的 MCP 工具名：服务名_工具名
    static func mcpName(_ server: MCPServer, _ tool: String) -> String {
        let prefix = sanitize(server.name.isEmpty ? "mcp" : server.name)
        return String((prefix + "_" + sanitize(tool)).prefix(64))
    }

    private static func sanitize(_ s: String) -> String {
        let mapped = s.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") ? String($0) : "_" }.joined()
        return mapped.isEmpty ? "tool" : mapped
    }

    // MARK: 记忆 / 技能

    static func memoryAndSkillTools(_ ctx: ToolContext) -> [ToolDef] {
        var out: [ToolDef] = [
            ToolDef(
                name: "remember",
                schema: ["name": "remember", "description": "把关于用户的长期信息（偏好、身份、约定）存入记忆，以后每次对话都会带上。只在用户明确要求记住，或信息明显长期有用时调用。",
                         "parameters": ["type": "object",
                                        "properties": ["fact": ["type": "string", "description": "要记住的一句话"]],
                                        "required": ["fact"]]],
                run: { args in
                    let f = ((try? JSONSerialization.jsonObject(with: Data(args.utf8))) as? [String: Any])?["fact"] as? String ?? ""
                    if f.isEmpty { return ("缺少 fact", true) }
                    await ctx.remember(f)
                    return ("已记住：\(f)", false)
                })
        ]
        if !ctx.skills.isEmpty {
            let skills = ctx.skills
            let names = skills.map(\.name).joined(separator: "、")
            out.append(ToolDef(
                name: "load_skill",
                schema: ["name": "load_skill", "description": "读取技能的完整说明。技能是现成的做事方法，遇到匹配的任务先读取再动手。可用：\(names)。file 可读它附带的参考文件。",
                         "parameters": ["type": "object",
                                        "properties": ["name": ["type": "string", "description": "技能名称"],
                                                       "file": ["type": "string", "description": "可选：附带文件名"]],
                                        "required": ["name"]]],
                run: { args in
                    let a = (try? JSONSerialization.jsonObject(with: Data(args.utf8))) as? [String: Any] ?? [:]
                    let n = (a["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                    let k = n.lowercased()
                    guard let s = skills.first(where: { $0.name.lowercased() == k }) ?? skills.first(where: { $0.name.lowercased().contains(k) || k.contains($0.name.lowercased()) })
                        ?? skills.first(where: { $0.summary.lowercased().contains(k) }) else { return ("没有这个技能：\(n)。可用：\(names)", true) }
                    if let f = a["file"] as? String, !f.isEmpty {
                        if let t = s.files[f] { return (t, false) }
                        return ("没有这个文件。可用：" + s.files.keys.sorted().joined(separator: "、"), true)
                    }
                    var t = s.content
                    if !s.source.isEmpty {
                        t += "\n\n[适配说明] 这是外部技能：文中的 Bash 对应 run_shell（沙盒），WebSearch 对应 web_search，WebFetch 对应 fetch_url，浏览器对应 browser。"
                        if !s.files.isEmpty { t += "\n附带文件（用 file 参数读取）：" + s.files.keys.sorted().joined(separator: "、") + "。需要运行脚本时，把内容写进沙盒再执行。" }
                    }
                    return (t, false)
                }))
        }
        if let ops = ctx.ops {
            out.append(ToolDef(
                name: "plugin_store",
                schema: ["name": "plugin_store", "description": "查找或安装新的技能 / 连接器。search：在 GitHub 和 MCP 注册表搜索；install：给出 GitHub 链接，打开安装确认页，由用户确认后安装。只在现有能力不够用时使用。",
                         "parameters": ["type": "object",
                                        "properties": ["action": ["type": "string", "enum": ["search", "install"]],
                                                       "query": ["type": "string", "description": "search 的关键词"],
                                                       "url": ["type": "string", "description": "install 的 GitHub 链接或 用户名/仓库"]],
                                        "required": ["action"]]],
                run: { args in
                    let a = (try? JSONSerialization.jsonObject(with: Data(args.utf8))) as? [String: Any] ?? [:]
                    if (a["action"] as? String) == "install" { return await ops.openInstall((a["url"] as? String) ?? "") }
                    return await ops.searchPlugins((a["query"] as? String) ?? "")
                }))
        }
        return out
    }

    // MARK: 内置工具

    static func shellTool() -> ToolDef {
        ToolDef(
            name: "run_shell",
            schema: ["name": "run_shell",
                     "description": "在手机内的 Alpine Linux 沙盒（ARM64，工作目录 /root）里执行 shell 命令，返回输出和退出码；需要软件时先 apk add；输出可能被截断，必要时重定向到文件再分段查看。",
                     "parameters": ["type": "object",
                                    "properties": ["command": ["type": "string", "description": "要执行的 shell 命令"],
                                                   "timeout": ["type": "integer", "description": "超时秒数，默认 60，最大 180"]],
                                    "required": ["command"]]],
            run: { args in
                let o = (try? JSONSerialization.jsonObject(with: Data(args.utf8))) as? [String: Any] ?? [:]
                let cmd = (o["command"] as? String) ?? ""
                if cmd.isEmpty { return ("缺少 command 参数", true) }
                let t = (o["timeout"] as? Double) ?? 60
                return await SandboxManager.shared.runTool(cmd, timeout: t)
            })
    }

    static func builtin(search: SearchConfig) -> [ToolDef] {
        [
            ToolDef(
                name: "get_current_time",
                schema: ["name": "get_current_time", "description": "获取当前日期、时间和时区",
                         "parameters": ["type": "object", "properties": [String: Any]()]],
                run: { _ in
                    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss EEEE"
                    f.locale = Locale(identifier: "zh_CN")
                    return ("\(f.string(from: Date())) (\(TimeZone.current.identifier))", false)
                }),
            ToolDef(
                name: "web_search",
                schema: ["name": "web_search", "description": "联网搜索，返回标题、链接和摘要",
                         "parameters": ["type": "object",
                                        "properties": ["query": ["type": "string", "description": "搜索关键词"]],
                                        "required": ["query"]]],
                run: { args in
                    let q = ((try? JSONSerialization.jsonObject(with: Data(args.utf8))) as? [String: Any])?["query"] as? String ?? ""
                    do {
                        let r = try await SearchService.search(q, config: search)
                        return (r.enumerated().map { "[\($0.offset + 1)] \($0.element.title)\n\($0.element.url)\n\($0.element.snippet)" }.joined(separator: "\n\n"), false)
                    } catch { return ("搜索失败：\(error.localizedDescription)", true) }
                }),
            ToolDef(
                name: "fetch_url",
                schema: ["name": "fetch_url", "description": "抓取网页并返回正文文字",
                         "parameters": ["type": "object",
                                        "properties": ["url": ["type": "string", "description": "网页地址"]],
                                        "required": ["url"]]],
                run: { args in
                    let u = ((try? JSONSerialization.jsonObject(with: Data(args.utf8))) as? [String: Any])?["url"] as? String ?? ""
                    guard let url = URL(string: u), url.scheme?.hasPrefix("http") == true else { return ("地址无效", true) }
                    do {
                        var req = URLRequest(url: url); req.timeoutInterval = 20
                        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148", forHTTPHeaderField: "User-Agent")
                        let (data, _) = try await URLSession.shared.data(for: req)
                        var t = String(decoding: data, as: UTF8.self)
                        t = t.replacingOccurrences(of: "<(script|style)[\\s\\S]*?</\\1>", with: " ", options: [.regularExpression, .caseInsensitive])
                        t = t.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                        t = t.replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
                        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                        return (String(t.prefix(5000)), false)
                    } catch { return ("抓取失败：\(error.localizedDescription)", true) }
                }),
        ]
    }
}

// MARK: MCP（Streamable HTTP）

struct MCPTool {
    var name: String
    var description: String
    var inputSchema: [String: Any]
}

actor MCPClient {
    let server: MCPServer
    private var sessionID: String?
    private var ready = false
    private var nextID = 1

    init(server: MCPServer) { self.server = server }

    func listTools() async throws -> [MCPTool] {
        try await ensureReady()
        let r = try await rpc("tools/list", [:])
        let arr = (r?["tools"] as? [[String: Any]]) ?? []
        return arr.compactMap { d in
            guard let n = d["name"] as? String else { return nil }
            return MCPTool(name: n, description: (d["description"] as? String) ?? "",
                           inputSchema: (d["inputSchema"] as? [String: Any]) ?? ["type": "object", "properties": [String: Any]()])
        }
    }

    func callTool(name: String, arguments: [String: Any]) async throws -> String {
        try await ensureReady()
        let r = try await rpc("tools/call", ["name": name, "arguments": arguments])
        let content = (r?["content"] as? [[String: Any]]) ?? []
        let text = content.compactMap { c -> String? in
            if let t = c["text"] as? String { return t }
            if let type = c["type"] as? String { return "[\(type)]" }
            return nil
        }.joined(separator: "\n")
        if (r?["isError"] as? Bool) == true { throw LLMError(message: text.isEmpty ? "工具返回错误" : text) }
        return text.isEmpty ? "（无输出）" : text
    }

    private func ensureReady() async throws {
        if ready { return }
        _ = try await rpc("initialize", [
            "protocolVersion": "2025-03-26",
            "capabilities": [String: Any](),
            "clientInfo": ["name": "LunoChat", "version": "1.0"],
        ])
        _ = try await rpc("notifications/initialized", nil, notify: true)
        ready = true
    }

    private func rpc(_ method: String, _ params: [String: Any]?, notify: Bool = false) async throws -> [String: Any]? {
        guard let url = URL(string: server.url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw LLMError(message: "MCP 地址无效")
        }
        var body: [String: Any] = ["jsonrpc": "2.0", "method": method]
        var myID = 0
        if !notify { myID = nextID; nextID += 1; body["id"] = myID }
        if let params { body["params"] = params }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = method == "tools/call" ? 120 : 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("2025-03-26", forHTTPHeaderField: "MCP-Protocol-Version")
        if let sid = sessionID { req.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id") }
        if let t = server.oauthToken, !t.isEmpty { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        for line in server.headers.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty { req.setValue(parts[1], forHTTPHeaderField: parts[0]) }
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw LLMError(message: "MCP 无响应") }
        if let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionID = sid }
        guard (200..<300).contains(http.statusCode) else {
            throw LLMError(message: "MCP HTTP \(http.statusCode)：\(String(decoding: data.prefix(300), as: UTF8.self))")
        }
        if notify { return nil }

        let ctype = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        var objects: [[String: Any]] = []
        if ctype.contains("text/event-stream") {
            for line in String(decoding: data, as: UTF8.self).components(separatedBy: "\n") where line.hasPrefix("data:") {
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if let o = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] { objects.append(o) }
            }
        } else if let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            objects = [o]
        }
        guard let msg = objects.first(where: { ($0["id"] as? Int) == myID }) ?? objects.last else {
            throw LLMError(message: "MCP 返回内容无法识别")
        }
        if let err = msg["error"] as? [String: Any] { throw LLMError(message: (err["message"] as? String) ?? "MCP 错误") }
        return msg["result"] as? [String: Any]
    }
}
