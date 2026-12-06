import Foundation
import UserNotifications

// MARK: 任务清单

struct PlanItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var text: String
    /// pending / doing / done
    var status: String = "pending"
}

// MARK: 工作流模板

struct Workflow: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = ""
    var icon = "list.bullet.clipboard"
    var summary = ""
    /// 每行一个步骤
    var steps = ""
    /// 运行前需要用户填写的内容提示；空表示无需输入
    var inputHint = ""
    var builtin = false

    var stepList: [String] {
        steps.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func prompt(input: String) -> String {
        var s = "请按下面的工作流完成任务（任务清单已经列好，做完一步就用 update_plan 更新状态）。\n\n工作流：\(name)\n"
        for (i, t) in stepList.enumerated() { s += "\(i + 1). \(t)\n" }
        let x = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !x.isEmpty { s += "\n用户输入：\(x)\n" }
        s += "\n全部完成后给出清晰的最终结果。"
        return s
    }

    static let seeds: [Workflow] = [
        Workflow(name: "深度调研", icon: "magnifyingglass.circle", summary: "拆解问题 → 并行搜集 → 交叉验证 → 成文",
                 steps: "把问题拆成 3-5 个子问题\n用 delegate 并行搜集各子问题的资料\n交叉核对不同来源，标出分歧\n写出带来源链接的调研报告", inputHint: "要调研的主题", builtin: true),
        Workflow(name: "法语单词课", icon: "character.book.closed", summary: "一个主题的 10 个词 + 例句 + 小测",
                 steps: "列出 10 个与主题相关的常用法语单词（含词性、阴阳性、中文释义）\n每个词给一个简单例句和中文翻译\n标出容易读错的发音和连诵\n出 5 道填空小测，最后给答案", inputHint: "主题，如 学校 / 旅行 / 餐厅", builtin: true),
        Workflow(name: "文章精读", icon: "doc.text.magnifyingglass", summary: "抓取链接 → 提炼观点 → 批判性点评",
                 steps: "用 fetch_url 抓取文章正文\n用 5 句话概括核心观点\n列出关键论据和数据\n指出可能的漏洞或偏见\n给出 3 个值得进一步思考的问题", inputHint: "文章链接", builtin: true),
        Workflow(name: "代码审查", icon: "chevron.left.forwardslash.chevron.right", summary: "找 bug、风险和可简化之处",
                 steps: "通读代码，说明它的作用\n找出 bug 和边界情况\n指出安全或性能风险\n给出修改后的完整代码", inputHint: "粘贴代码", builtin: true),
        Workflow(name: "每日简报", icon: "newspaper", summary: "搜索今日要闻并整理成简报",
                 steps: "获取当前日期\n搜索今日重要新闻（国内、国际、科技各 2-3 条）\n每条用一句话概括并附链接\n最后写一句今日小结", inputHint: "关注的领域（可空）", builtin: true),
    ]
}

// MARK: 定时任务

struct ScheduledTask: Codable, Identifiable, Hashable {
    var id = UUID()
    var title = ""
    var prompt = ""
    /// 0 仅一次  1 每天  2 每周
    var repeatKind = 1
    var hour = 8
    var minute = 0
    /// 每周几（Calendar：1 周日 … 7 周六）
    var weekday = 2
    var once = Date().addingTimeInterval(3600)
    var enabled = true
    var useTools = true
    var lastRun: Date?
    var created = Date()

    private var comps: DateComponents {
        var c = DateComponents(hour: hour, minute: minute)
        if repeatKind == 2 { c.weekday = weekday }
        return c
    }

    /// 最近一次“应该已经触发”的时间点（没触发过才算到期）
    func dueDate(now: Date = Date()) -> Date? {
        guard enabled else { return nil }
        if repeatKind == 0 { return (lastRun == nil && once <= now) ? once : nil }
        guard let occ = Calendar.current.nextDate(after: now, matching: comps, matchingPolicy: .nextTime, direction: .backward) else { return nil }
        return occ > (lastRun ?? created) ? occ : nil
    }

    func nextRun(now: Date = Date()) -> Date? {
        if repeatKind == 0 { return lastRun == nil ? once : nil }
        return Calendar.current.nextDate(after: now, matching: comps, matchingPolicy: .nextTime)
    }

    var scheduleText: String {
        let t = String(format: "%02d:%02d", hour, minute)
        switch repeatKind {
        case 0:
            let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "M月d日 HH:mm"
            return "仅一次 · " + f.string(from: once)
        case 2:
            let names = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
            return "每\(names[min(max(weekday, 1), 7)]) \(t)"
        default: return "每天 \(t)"
        }
    }

    /// 仅一次且已经跑过 → 视为非活跃
    var active: Bool { enabled && !(repeatKind == 0 && lastRun != nil) }
}

enum Scheduler {
    static let prefix = "lunox.task."

    /// 把已启用的任务注册成本地通知（App 不在前台时提醒用户；点开后会自动补跑）
    static func sync(_ tasks: [ScheduledTask]) {
        let c = UNUserNotificationCenter.current()
        c.getPendingNotificationRequests { reqs in
            let old = reqs.map(\.identifier).filter { $0.hasPrefix(prefix) }
            c.removePendingNotificationRequests(withIdentifiers: old)
            let live = tasks.filter { $0.active }
            guard !live.isEmpty else { return }
            c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
                guard ok else { return }
                for t in live {
                    let m = UNMutableNotificationContent()
                    m.title = t.title.isEmpty ? "定时任务" : t.title
                    m.body = "点开让 LunoX 执行：" + String(t.prompt.prefix(60))
                    m.sound = .default
                    var dc = DateComponents(hour: t.hour, minute: t.minute)
                    var repeats = true
                    if t.repeatKind == 2 { dc.weekday = t.weekday }
                    if t.repeatKind == 0 {
                        guard t.once > Date() else { continue }
                        dc = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: t.once)
                        repeats = false
                    }
                    let trig = UNCalendarNotificationTrigger(dateMatching: dc, repeats: repeats)
                    c.add(UNNotificationRequest(identifier: prefix + t.id.uuidString, content: m, trigger: trig))
                }
            }
        }
    }
}

// MARK: 子任务（并行）

enum SubAgent {
    static func runAll(provider: Provider, model: String, search: SearchConfig, gp: GenParams, tasks: [String]) async -> String {
        let list = Array(tasks.prefix(5))
        var out = Array(repeating: "", count: list.count)
        await withTaskGroup(of: (Int, String).self) { g in
            for (i, t) in list.enumerated() {
                g.addTask { (i, await run(provider: provider, model: model, search: search, gp: gp, task: t)) }
            }
            for await (i, r) in g { out[i] = r }
        }
        return out.enumerated().map { "【子任务 \($0.offset + 1)：\(list[$0.offset].prefix(30))】\n\($0.element)" }.joined(separator: "\n\n")
    }

    static func run(provider: Provider, model: String, search: SearchConfig, gp: GenParams, task: String, maxRounds: Int = 5) async -> String {
        let names: Set<String> = ["web_search", "fetch_url", "get_current_time"]
        let tools = ToolRegistry.builtin(search: search).filter { names.contains($0.name) }
        let schemas = tools.map { $0.schema }
        let system = "你是子任务助手：独立完成用户给的这一个子任务。需要时用 web_search / fetch_url 查资料。最后只输出简洁、有要点的结论（不超过 400 字），带上关键来源链接，不要寒暄。"
        var msgs = [ChatMessage(role: .user, text: task)]
        for round in 0...maxRounds {
            var text = ""
            var builders: [Int: ToolCall] = [:]
            do {
                let s = ChatAPI.stream(provider: provider, model: model, system: system, messages: msgs,
                                       tools: round == maxRounds ? [] : schemas, params: gp, usage: UsageTag(kind: "子任务"))
                for try await ev in s {
                    switch ev {
                    case .text(let d): text += d
                    case .toolDelta(let i, let tid, let name, let args):
                        var tc = builders[i] ?? ToolCall(id: UUID().uuidString, name: "", arguments: "")
                        if let tid, !tid.isEmpty { tc.id = tid }
                        if let name, !name.isEmpty, name != tc.name { tc.name += name }
                        tc.arguments += args
                        builders[i] = tc
                    default: break
                    }
                }
            } catch { return "失败：\(error.localizedDescription)" }
            let calls = builders.sorted { $0.key < $1.key }.map { $0.value }.filter { !$0.name.isEmpty }
            if calls.isEmpty || Task.isCancelled { return text.isEmpty ? "（没有输出）" : text }
            var a = ChatMessage(role: .assistant, text: text)
            a.toolCalls = calls
            for i in calls.indices {
                if let d = tools.first(where: { $0.name == calls[i].name }) {
                    let r = await d.run(calls[i].arguments)
                    a.toolCalls[i].result = r.text; a.toolCalls[i].isError = r.isError
                } else { a.toolCalls[i].result = "未知工具"; a.toolCalls[i].isError = true }
            }
            msgs.append(a)
        }
        return "（未得出结论）"
    }
}

// MARK: 模型可用的“智能体”工具

enum AgentTools {
    static func build(_ ctx: ToolContext) -> [ToolDef] {
        func obj(_ a: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(a.utf8))) as? [String: Any] ?? [:] }
        var out: [ToolDef] = []

        if let set = ctx.setPlan {
            out.append(ToolDef(
                name: "update_plan",
                schema: ["name": "update_plan",
                         "description": "创建或更新任务清单（会实时显示在聊天界面）。复杂任务开始前先列出步骤；每完成一步就再次调用，把该步改为 done、下一步改为 doing。每次都传完整清单。",
                         "parameters": ["type": "object",
                                        "properties": ["items": ["type": "array", "description": "完整的步骤清单",
                                                                 "items": ["type": "object",
                                                                           "properties": ["text": ["type": "string"],
                                                                                          "status": ["type": "string", "enum": ["pending", "doing", "done"]]],
                                                                           "required": ["text"]]]],
                                        "required": ["items"]]],
                run: { args in
                    let arr = (obj(args)["items"] as? [[String: Any]]) ?? []
                    let items = arr.compactMap { d -> PlanItem? in
                        guard let t = d["text"] as? String, !t.isEmpty else { return nil }
                        let s = (d["status"] as? String) ?? "pending"
                        return PlanItem(text: t, status: ["pending", "doing", "done"].contains(s) ? s : "pending")
                    }
                    await set(items)
                    let done = items.filter { $0.status == "done" }.count
                    return ("清单已更新（\(done)/\(items.count) 完成）", false)
                }))
        }

        if !ctx.prefs.memories.isEmpty {
            let mem = ctx.prefs.memories
            out.append(ToolDef(
                name: "recall_memory",
                schema: ["name": "recall_memory",
                         "description": "读取已保存的关于用户的记忆（身份、年级、偏好、约定）。回答涉及用户个人情况、需要个性化时调用；可传 query 筛选。",
                         "parameters": ["type": "object", "properties": ["query": ["type": "string", "description": "关键词（可空，空则返回全部）"]]]],
                run: { args in
                    let q = ((obj(args)["query"] as? String) ?? "").lowercased()
                    let hit = q.isEmpty ? mem : mem.filter { $0.lowercased().contains(q) }
                    return ((hit.isEmpty ? mem : hit).map { "- " + $0 }.joined(separator: "\n"), false)
                }))
        }

        if ctx.prefs.canvasOutput {
            out.append(ToolDef(
                name: "canvas",
                schema: ["name": "canvas",
                         "description": "在回答里渲染一块画板：图表、可交互演示、时间线、对比卡片、3D 模型。html 是一段完整 HTML（可含 style/script，可引用 cdn.jsdelivr.net 的库；3D 用 <model-viewer> 加载公开 .glb 并加 camera-controls，或 three.js+OrbitControls）。宽度自适应、背景透明，高度用固定 px，不要用 vh。只在确实需要直观展示时用。",
                         "parameters": ["type": "object", "properties": ["html": ["type": "string"], "title": ["type": "string"]], "required": ["html"]]],
                run: { _ in ("画板已显示给用户，不用再重复描述其中代码。", false) }))
        }

        if let delegate = ctx.delegate {
            out.append(ToolDef(
                name: "delegate",
                schema: ["name": "delegate",
                         "description": "把互不依赖的子任务分给多个子助手并行完成（每个可以联网搜索、抓网页），最多 5 个，返回各自的结论。适合同时调研多个对象、多个角度。每个子任务要写成完整、独立、能单独执行的指令。",
                         "parameters": ["type": "object",
                                        "properties": ["tasks": ["type": "array", "items": ["type": "string"], "description": "子任务列表"]],
                                        "required": ["tasks"]]],
                run: { args in
                    let list = ((obj(args)["tasks"] as? [Any]) ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty }
                    guard !list.isEmpty else { return ("没有子任务", true) }
                    return (await delegate(list), false)
                }))
        }

        if let ops = ctx.ops {
            out.append(ToolDef(
                name: "run_workflow",
                schema: ["name": "run_workflow",
                         "description": "拉起用户保存的工作流模板：会在新对话里自动开始执行（带任务清单），在后台运行。不传 name 时列出可用工作流。",
                         "parameters": ["type": "object",
                                        "properties": ["name": ["type": "string", "description": "工作流名称（不传则列出全部）"],
                                                       "input": ["type": "string", "description": "工作流需要的输入，如主题、链接"]]]],
                run: { args in
                    let a = obj(args)
                    let n = (a["name"] as? String) ?? ""
                    if n.isEmpty { return (await ops.workflows(), false) }
                    return await ops.runWorkflow(name: n, input: (a["input"] as? String) ?? "")
                }))
            if ctx.prefs.toolSchedule {
                out.append(ToolDef(
                    name: "scheduled_tasks",
                    schema: ["name": "scheduled_tasks",
                             "description": "管理定时任务：到点 App 会自动新开对话执行 prompt（需要用户打开 App 时才会运行，到点会推送通知）。action：list / create / update / delete / enable / disable / run（立即执行一次）。",
                             "parameters": ["type": "object",
                                            "properties": ["action": ["type": "string", "enum": ["list", "create", "update", "delete", "enable", "disable", "run"]],
                                                           "id": ["type": "string", "description": "任务 id（list 返回的前 8 位）或标题关键词"],
                                                           "title": ["type": "string"], "new_title": ["type": "string", "description": "update 时的新标题"],
                                                           "prompt": ["type": "string", "description": "到点要执行的完整指令"],
                                                           "repeat": ["type": "string", "enum": ["once", "daily", "weekly"]],
                                                           "time": ["type": "string", "description": "HH:mm，如 08:30"],
                                                           "weekday": ["type": "number", "description": "weekly：1 周日 … 7 周六"],
                                                           "date": ["type": "string", "description": "once：yyyy-MM-dd"]],
                                            "required": ["action"]]],
                    run: { args in await ops.tasks(obj(args)) }))
            }
            out.append(ToolDef(
                name: "projects",
                schema: ["name": "projects",
                         "description": "管理“项目”（把相关聊天归在一起并共享指令）。action：list / create（name、instructions）/ add_current_chat（把当前聊天加入 name 项目）/ delete。",
                         "parameters": ["type": "object",
                                        "properties": ["action": ["type": "string", "enum": ["list", "create", "add_current_chat", "delete"]],
                                                       "name": ["type": "string"], "instructions": ["type": "string"]],
                                        "required": ["action"]]],
                run: { args in await ops.projects(obj(args)) }))
        }
        return out
    }
}

// MARK: MCP 目录 / 缓存 / 导入

struct MCPCatalogEntry: Identifiable {
    var id: String { name }
    let name: String
    let summary: String
    /// 官方网站域名（用来显示真实 logo）
    let domain: String
    /// 地址；含 {token} 时把令牌填进地址
    let url: String
    /// nil = 不需要令牌；否则为令牌说明
    var tokenHint: String? = nil
    var tokenRequired = false
    /// 令牌放在哪个请求头（nil = 放在地址里）
    var header: String? = "Authorization"
    var prefix: String = "Bearer "
    /// 连接时登录平台账号（网页授权）
    var login = false

    func make(token: String) -> MCPServer {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        var u = url
        var h = ""
        if url.contains("{token}") {
            if t.isEmpty, let q = u.firstIndex(of: "?") { u = String(u[..<q]) } else { u = u.replacingOccurrences(of: "{token}", with: t) }
        } else if !t.isEmpty, let header { h = "\(header): \(prefix)\(t)" }
        var s = MCPServer(name: name, url: u, headers: h, enabled: true)
        s.logo = domain
        return s
    }

    static let all: [MCPCatalogEntry] = [
        .init(name: "Notion", summary: "搜索和编辑你的 Notion 页面", domain: "notion.so", url: "https://mcp.notion.com/mcp", login: true),
        .init(name: "Linear", summary: "查看和管理 Linear 任务", domain: "linear.app", url: "https://mcp.linear.app/mcp", login: true),
        .init(name: "Sentry", summary: "查看错误和性能问题", domain: "sentry.io", url: "https://mcp.sentry.dev/mcp", login: true),
        .init(name: "Vercel", summary: "项目、部署和日志", domain: "vercel.com", url: "https://mcp.vercel.com", login: true),
        .init(name: "Stripe", summary: "查询和管理 Stripe 账户", domain: "stripe.com", url: "https://mcp.stripe.com", login: true),
        .init(name: "GitHub", summary: "仓库、Issue、PR、代码搜索", domain: "github.com", url: "https://api.githubcopilot.com/mcp/", tokenHint: "GitHub 个人访问令牌（PAT）", tokenRequired: true),
        .init(name: "Hugging Face", summary: "搜索模型、数据集、论文和 Spaces", domain: "huggingface.co", url: "https://huggingface.co/mcp", tokenHint: "HF Token（可留空）"),
        .init(name: "Context7", summary: "最新的库 / 框架官方文档", domain: "context7.com", url: "https://mcp.context7.com/mcp"),
        .init(name: "DeepWiki", summary: "GitHub 仓库的文档与问答", domain: "deepwiki.com", url: "https://mcp.deepwiki.com/mcp"),
        .init(name: "Microsoft Learn", summary: "微软官方技术文档检索", domain: "learn.microsoft.com", url: "https://learn.microsoft.com/api/mcp"),
        .init(name: "Cloudflare Docs", summary: "Cloudflare 文档检索", domain: "cloudflare.com", url: "https://docs.mcp.cloudflare.com/mcp"),
        .init(name: "Exa 搜索", summary: "语义网页搜索与抓取（免费额度可用，填 Key 更稳）", domain: "exa.ai",
              url: "https://mcp.exa.ai/mcp?exaApiKey={token}", tokenHint: "Exa API Key（可留空）", header: nil),
        .init(name: "Tavily", summary: "面向 AI 的搜索与网页提取", domain: "tavily.com", url: "https://mcp.tavily.com/mcp/", tokenHint: "Tavily API Key", tokenRequired: true),
        .init(name: "高德地图", summary: "地点搜索、路线规划、天气", domain: "amap.com", url: "https://mcp.amap.com/mcp?key={token}", tokenHint: "高德 Web 服务 Key", tokenRequired: true, header: nil),
        .init(name: "百度地图", summary: "地点检索、路线规划、天气、地理编码", domain: "map.baidu.com", url: "https://mcp.map.baidu.com/mcp?ak={token}", tokenHint: "百度地图开放平台 AK", tokenRequired: true, header: nil),
        .init(name: "智谱联网搜索", summary: "国内可用的网页搜索（智谱 Web Search）", domain: "bigmodel.cn", url: "https://open.bigmodel.cn/api/mcp/web_search_prime/mcp", tokenHint: "智谱 API Key", tokenRequired: true),
        .init(name: "智谱网页读取", summary: "读取网页正文（智谱 Web Reader）", domain: "bigmodel.cn", url: "https://open.bigmodel.cn/api/mcp/web_reader/mcp", tokenHint: "智谱 API Key", tokenRequired: true),
    ]
}

enum MCPImport {
    /// 解析常见的 MCP 配置 JSON（{"mcpServers": {...}}），只收 HTTP 类型
    static func parse(_ text: String) -> (servers: [MCPServer], skipped: Int) {
        guard let data = text.data(using: .utf8), var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return ([], 0) }
        if let inner = root["mcpServers"] as? [String: Any] ?? root["servers"] as? [String: Any] { root = inner }
        var out: [MCPServer] = []; var skipped = 0
        for (name, v) in root.sorted(by: { $0.key < $1.key }) {
            guard let d = v as? [String: Any] else { continue }
            guard let url = (d["url"] ?? d["serverUrl"] ?? d["httpUrl"]) as? String, url.hasPrefix("http") else { skipped += 1; continue }
            let hs = (d["headers"] as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
            out.append(MCPServer(name: name, url: url, headers: hs, enabled: true))
        }
        return (out, skipped)
    }
}

/// 连接器中枢：复用连接（会话），缓存工具列表（成功 5 分钟，失败 1 分钟），失败自动重连一次。
actor MCPHub {
    static let shared = MCPHub()
    private var clients: [String: MCPClient] = [:]
    private var cache: [String: (at: Date, tools: [MCPTool], error: String?)] = [:]

    private func key(_ s: MCPServer) -> String { s.id.uuidString + "|" + s.url + "|" + s.headers + "|" + (s.oauthToken ?? "") }

    private func client(_ s: MCPServer, fresh: Bool = false) -> MCPClient {
        let k = key(s)
        if !fresh, let c = clients[k] { return c }
        let c = MCPClient(server: s); clients[k] = c; return c
    }

    func tools(_ s0: MCPServer, force: Bool = false) async -> (tools: [MCPTool], error: String?) {
        let s = await MCPOAuth.fresh(s0)
        let k = key(s)
        if !force, let c = cache[k], Date().timeIntervalSince(c.at) < (c.error == nil ? 300 : 60) { return (c.tools, c.error) }
        do {
            let t = try await client(s, fresh: force).listTools()
            cache[k] = (Date(), t, nil)
            return (t, nil)
        } catch {
            cache[k] = (Date(), [], error.localizedDescription)
            return ([], error.localizedDescription)
        }
    }

    func call(_ s0: MCPServer, name: String, args: [String: Any]) async throws -> String {
        let s = await MCPOAuth.fresh(s0)
        do { return try await client(s).callTool(name: name, arguments: args) }
        catch {
            // 会话可能过期：换一个新连接再试一次
            if let r = try? await client(s, fresh: true).callTool(name: name, arguments: args) { return r }
            throw error
        }
    }
}
