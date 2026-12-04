import Foundation

extension AppStore {
    // MARK: 工作流

    /// 新开一个对话并按模板运行（自动开启工具）
    func runWorkflow(_ w: Workflow, input: String) {
        guard localModel != nil || (provider != nil && effectiveModel != nil) else {
            errorText = "请先添加服务商和模型"; showSettings = true; return
        }
        newChat()
        toolsEnabled = true
        send(w.prompt(input: input))
        if let id = currentID { rename(id, "⚙︎ " + w.name) }
        hub = nil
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
        guard localModel != nil || (provider != nil && effectiveModel != nil), !t.prompt.isEmpty else { return nil }
        var c = Conversation()
        c.title = "⏰ " + (t.title.isEmpty ? "定时任务" : t.title)
        c.messages = [ChatMessage(role: .user, text: t.prompt)]
        conversations.insert(c, at: 0)
        let prev = toolsEnabled
        if t.useTools { toolsEnabled = true }
        run(c.id)
        toolsEnabled = prev
        if let i = prefs.scheduled.firstIndex(where: { $0.id == t.id }) {
            prefs.scheduled[i].lastRun = Date()
        }
        save(); Scheduler.sync(prefs.scheduled)
        return c.id
    }

    /// 补跑已经到点但没执行过的任务（App 打开、回到前台、每 30 秒检查一次）
    func runDueTasks() {
        let now = Date()
        for t in prefs.scheduled where t.dueDate(now: now) != nil {
            runScheduled(t)
        }
    }
}
