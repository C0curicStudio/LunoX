import Foundation

extension AppStore {
    // MARK: 工作流

    /// 在界面里运行工作流：新开对话并切过去
    func runWorkflow(_ w: Workflow, input: String) {
        guard let id = launch(title: "⚙︎ " + w.name, prompt: w.prompt(input: input), tools: true, plan: w.stepList.map { PlanItem(text: $0) }) else {
            errorText = "请先添加服务商和模型"; showSettings = true; return
        }
        open(id); hub = nil
    }

    /// 后台新开一个对话并开始生成（不打断当前聊天）；可预置任务清单
    @discardableResult
    func launch(title: String, prompt: String, tools: Bool, plan: [PlanItem] = []) -> UUID? {
        guard localModel != nil || (provider != nil && effectiveModel != nil), !prompt.isEmpty else { return nil }
        var c = Conversation()
        c.cloud = cloudMode
        c.title = title
        c.plan = plan
        c.messages = [ChatMessage(role: .user, text: prompt)]
        conversations.insert(c, at: 0)
        let prev = toolsEnabled
        if tools { toolsEnabled = true }
        run(c.id)
        toolsEnabled = prev
        save()
        return c.id
    }

    // MARK: 定时任务

    func addScheduled(_ t: ScheduledTask) {
        prefs.scheduled.append(t)
        save(); Scheduler.sync(prefs.scheduled)
    }

    func saveScheduled() {
        save(); Scheduler.sync(prefs.scheduled)
    }

    /// 在后台新开一个对话执行任务，不打断当前聊天
    @discardableResult
    func runScheduled(_ t: ScheduledTask) -> UUID? {
        let id = launch(title: "⏰ " + (t.title.isEmpty ? "定时任务" : t.title), prompt: t.prompt, tools: t.useTools)
        if id != nil, let i = prefs.scheduled.firstIndex(where: { $0.id == t.id }) { prefs.scheduled[i].lastRun = Date() }
        save(); Scheduler.sync(prefs.scheduled)
        return id
    }

    /// 补跑已经到点但没执行过的任务（App 打开、回到前台、每 30 秒检查一次）
    func runDueTasks() {
        let now = Date()
        for t in prefs.scheduled where t.dueDate(now: now) != nil {
            runScheduled(t)
        }
    }
}


/// 给模型的“插件”：模型通过工具直接拉起工作流、管理定时任务和项目（不靠提示词）。
final class AgentOps: @unchecked Sendable {
    private weak var store: AppStore?
    private let chatID: UUID

    init(store: AppStore, chatID: UUID) { self.store = store; self.chatID = chatID }

    @MainActor private func findTask(_ key: String) -> ScheduledTask? {
        guard let s = store, !key.isEmpty else { return nil }
        let k = key.lowercased()
        return s.prefs.scheduled.first { $0.id.uuidString.lowercased().hasPrefix(k) } ?? s.prefs.scheduled.first { $0.title.lowercased().contains(k) }
    }

    func searchPlugins(_ q: String) async -> (String, Bool) {
        let query = q.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return ("缺少 query", true) }
        async let repos = SkillImporter.search(query)
        async let regs = SkillImporter.searchRegistry(query)
        let (r, g) = await (repos, regs)
        var out = ""
        if !r.isEmpty { out += "GitHub 技能仓库：\n" + r.prefix(6).map { "• \($0.fullName)（★\($0.stars)）\($0.desc.prefix(80))" }.joined(separator: "\n") + "\n" }
        if !g.isEmpty { out += "MCP 连接器：\n" + g.prefix(6).map { "• \($0.name)：\($0.desc.prefix(80)) \($0.url)" }.joined(separator: "\n") }
        return (out.isEmpty ? "没有找到" : out + "\n要安装技能，用 install 并给出仓库链接；连接器请让用户在“＋ → 插件”里添加。", false)
    }

    func openInstall(_ url: String) async -> (String, Bool) {
        await MainActor.run {
            guard let s = store, SkillImporter.parse(url) != nil else { return ("链接无效，需要 GitHub 仓库地址或 用户名/仓库名", true) }
            s.pendingImport = url
            s.hub = .plugins
            return ("已打开安装确认页，等用户确认后才会安装。", false)
        }
    }

    func workflows() async -> String {
        await MainActor.run {
            guard let s = store else { return "不可用" }
            return s.prefs.workflows.map { "• \($0.name)（\($0.stepList.count) 步）" + ($0.inputHint.isEmpty ? "" : "，需要输入：\($0.inputHint)") }.joined(separator: "\n")
        }
    }

    func runWorkflow(name: String, input: String) async -> (String, Bool) {
        await MainActor.run {
            guard let s = store else { return ("不可用", true) }
            let k = name.lowercased()
            guard let w = s.prefs.workflows.first(where: { $0.name.lowercased() == k }) ?? s.prefs.workflows.first(where: { $0.name.lowercased().contains(k) }) else {
                return ("没有叫“\(name)”的工作流。可用：" + s.prefs.workflows.map(\.name).joined(separator: "、"), true)
            }
            guard s.launch(title: "⚙︎ " + w.name, prompt: w.prompt(input: input), tools: true, plan: w.stepList.map { PlanItem(text: $0) }) != nil else { return ("没有可用的模型", true) }
            return ("已在新对话里启动工作流「\(w.name)」，它会在后台运行，用户可在侧边栏查看。", false)
        }
    }

    func tasks(_ a: [String: Any]) async -> (String, Bool) {
        await MainActor.run {
            guard let s = store else { return ("不可用", true) }
            let action = (a["action"] as? String) ?? "list"
            let key = ((a["id"] as? String) ?? (a["title"] as? String) ?? "")
            switch action {
            case "list":
                if s.prefs.scheduled.isEmpty { return ("还没有定时任务", false) }
                return (s.prefs.scheduled.map { "• [\($0.id.uuidString.prefix(8))] \($0.title)｜\($0.scheduleText)｜\($0.active ? "启用" : "停用")" }.joined(separator: "\n"), false)
            case "create", "update":
                var task = ScheduledTask()
                if action == "update" {
                    guard let f = findTask((a["id"] as? String) ?? "") ?? findTask((a["title"] as? String) ?? "") else { return ("没找到这个任务，先 list 看看", true) }
                    task = f
                }
                if let v = a["new_title"] as? String ?? (action == "create" ? a["title"] as? String : nil) { task.title = v }
                if let v = a["prompt"] as? String { task.prompt = v }
                if let tm = a["time"] as? String {
                    let hm = tm.split(separator: ":").compactMap { Int($0) }
                    if hm.count >= 2 { task.hour = min(max(hm[0], 0), 23); task.minute = min(max(hm[1], 0), 59) }
                }
                if let r = a["repeat"] as? String {
                    switch r {
                    case "once": task.repeatKind = 0
                    case "weekly": task.repeatKind = 2
                    default: task.repeatKind = 1
                    }
                }
                if let w = a["weekday"] as? Double { task.weekday = min(max(Int(w), 1), 7) }
                if task.repeatKind == 0 {
                    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"
                    if let ds = a["date"] as? String, let d = f.date(from: "\(ds) \(String(format: "%02d:%02d", task.hour, task.minute))") { task.once = d; task.lastRun = nil }
                    guard task.once > Date() else { return ("一次性任务需要将来的 date（yyyy-MM-dd）", true) }
                }
                guard !task.prompt.isEmpty else { return ("prompt 不能为空", true) }
                if action == "create" {
                    task.created = Date(); s.addScheduled(task)
                    if task.isCloud, let h = s.hubModel { let t = task; Task { await h.syncSchedule(t) } }
                    return ("已创建：\(task.title)（\(task.scheduleText)\(task.isCloud ? "，云端 Hermes 执行" : "")）", false)
                }
                if let i = s.prefs.scheduled.firstIndex(where: { $0.id == task.id }) { s.prefs.scheduled[i] = task; s.saveScheduled() }
                if task.isCloud, let h = s.hubModel { let t = task; Task { await h.syncSchedule(t) } }
                return ("已更新：\(task.title)（\(task.scheduleText)）", false)
            case "delete", "enable", "disable", "run":
                guard let t = findTask(key), let i = s.prefs.scheduled.firstIndex(where: { $0.id == t.id }) else { return ("没找到这个任务，先 list 看看", true) }
                switch action {
                case "delete":
                    s.prefs.scheduled.remove(at: i); s.saveScheduled()
                    if t.isCloud, let h = s.hubModel { Task { await h.removeSchedule(t) } }
                    return ("已删除：\(t.title)", false)
                case "enable", "disable":
                    s.prefs.scheduled[i].enabled = action == "enable"; s.saveScheduled()
                    let nt = s.prefs.scheduled[i]
                    if nt.isCloud, let h = s.hubModel { Task { await h.syncSchedule(nt) } }
                    return ((action == "enable" ? "已启用：" : "已停用：") + t.title, false)
                default:
                    return s.runScheduled(t) != nil ? ("已在新对话里开始执行：\(t.title)", false) : ("没有可用的模型", true)
                }
            default: return ("未知操作：\(action)", true)
            }
        }
    }

    func projects(_ a: [String: Any]) async -> (String, Bool) {
        await MainActor.run {
            guard let s = store else { return ("不可用", true) }
            let action = (a["action"] as? String) ?? "list"
            let name = (a["name"] as? String) ?? ""
            @MainActor func find() -> Int? {
                let k = name.lowercased()
                return s.prefs.projects.firstIndex { $0.name.lowercased() == k } ?? s.prefs.projects.firstIndex { $0.name.lowercased().contains(k) }
            }
            switch action {
            case "list":
                if s.prefs.projects.isEmpty { return ("还没有项目", false) }
                return (s.prefs.projects.map { p in "• \(p.name)（\(s.conversations.filter { $0.projectID == p.id }.count) 个聊天）" }.joined(separator: "\n"), false)
            case "create":
                guard !name.isEmpty else { return ("缺少项目名", true) }
                var p = Project(); p.name = name; p.instructions = (a["instructions"] as? String) ?? ""
                s.prefs.projects.insert(p, at: 0); s.save()
                return ("已创建项目「\(name)」", false)
            case "add_current_chat":
                guard let i = find() else { return ("没有这个项目", true) }
                s.mutate(chatID) { $0.projectID = s.prefs.projects[i].id }; s.save()
                return ("已把当前聊天加入项目「\(s.prefs.projects[i].name)」", false)
            case "delete":
                guard let i = find() else { return ("没有这个项目", true) }
                let pid = s.prefs.projects[i].id
                for j in s.conversations.indices where s.conversations[j].projectID == pid { s.conversations[j].projectID = nil }
                s.prefs.projects.remove(at: i); s.save()
                return ("已删除项目", false)
            default: return ("未知操作：\(action)", true)
            }
        }
    }
}
