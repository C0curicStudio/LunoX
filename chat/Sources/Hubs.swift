import SwiftUI

// MARK: 任务清单卡片（聊天里实时显示）

struct PlanCard: View {
    let items: [PlanItem]
    @State private var open = true

    var body: some View {
        let done = items.filter { $0.status == "done" }.count
        VStack(alignment: .leading, spacing: 0) {
            Button { Haptic.select(); withAnimation(.snappy) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checklist").foregroundStyle(Theme.accent)
                    Text("任务清单").font(.system(size: 14, weight: .semibold))
                    Text("\(done)/\(items.count)").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
                        .rotationEffect(.degrees(open ? 0 : -90))
                }
                .foregroundStyle(Theme.text)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(items) { it in
                        HStack(alignment: .top, spacing: 8) {
                            Group {
                                switch it.status {
                                case "done": Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                                case "doing": ProgressView().controlSize(.mini)
                                default: Image(systemName: "circle").foregroundStyle(Theme.secondary)
                                }
                            }.frame(width: 18, height: 18)
                            Text(it.text).font(.system(size: 14))
                                .foregroundStyle(it.status == "done" ? Theme.secondary : Theme.text)
                                .strikethrough(it.status == "done")
                        }
                    }
                }
                .padding(.top, 10)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
    }
}

// MARK: 独立功能页容器

struct HubSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let hub: AppStore.Hub

    var body: some View {
        NavigationStack {
            Group {
                switch hub {
                case .schedule: ScheduleHub()
                case .workflows: WorkflowsHub()
                case .connectors: ConnectorsHub()
                case .projects: ProjectsHub()
                case .plugins: PluginsHub()
                case .collab: CollabSetup()
                case .agentHub: AgentHubHub()
                case .lunos: HubChatView(root: true)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
        }
        .tint(Theme.accent)
    }
}

private func hubHeader(_ title: String, _ sub: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        Text(title).font(.system(size: 28, weight: .bold)).foregroundStyle(Theme.text)
        Text(sub).font(.system(size: 15)).foregroundStyle(Theme.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .listRowBackground(Color.clear).listRowSeparator(.hidden)
    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
}

private struct BottomButton: View {
    let title: String
    let icon: String
    let action: () -> Void
    var body: some View {
        Button(action: { Haptic.confirm(); action() }) {
            Label(title, systemImage: icon).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, 22).padding(.vertical, 13)
                .background(Theme.accent, in: Capsule())
        }
        .buttonStyle(PressStyle(scale: 0.95))
        .padding(.bottom, 10)
    }
}

// MARK: 定时任务

struct ScheduleHub: View {
    @Environment(AppStore.self) private var store
    @Environment(HubModel.self) private var hub
    @State private var editing: ScheduledTask?
    @State private var isNew = false

    private var active: [ScheduledTask] { store.prefs.scheduled.filter { $0.active } }
    private var inactive: [ScheduledTask] { store.prefs.scheduled.filter { !$0.active } }

    var body: some View {
        List {
            hubHeader("定时任务", "默认在云端由服务器上的 Hermes 到点执行，手机不用开着。也可以改成本地：到点自动新开对话，需要 App 在前台或到点后打开。")
            if !active.isEmpty {
                Section("已启用") { ForEach(active) { row($0) } }
            }
            if !inactive.isEmpty {
                Section("非活跃") { ForEach(inactive) { row($0) } }
            }
            let localIDs = Set(store.prefs.scheduled.map { $0.id.uuidString.lowercased() })
            let remote = (hub.lists["cron"] ?? []).filter { !localIDs.contains(($0.s("id") ?? "").lowercased()) }
            if !remote.isEmpty {
                Section {
                    ForEach(Array(remote.enumerated()), id: \.offset) { _, t in cloudRow(t) }
                } header: { Text("云端已有（Hermes）") } footer: { Text("任务默认暂停，由你打开；每次到点都会消耗模型用量。") }
            }
            if let e = hub.errors["cron"] {
                Text("读取云端任务失败：" + e).font(.system(size: 12)).foregroundStyle(.red).listRowBackground(Color.clear)
            }
            if store.prefs.scheduled.isEmpty {
                Text("还没有定时任务。点下面的“新建任务”，或者在聊天里直接对 AI 说“每天早上 8 点帮我整理新闻”。")
                    .font(.system(size: 14)).foregroundStyle(Theme.secondary)
                    .listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            BottomButton(title: "新建任务", icon: "plus") { isNew = true; editing = ScheduledTask() }
        }
        .sheet(item: $editing) { t in
            ScheduleEditor(task: t, isNew: isNew).presentationDetents([.medium, .large])
        }
        .task { await hub.load("cron", HubPath.schedules, keys: ["tasks", "jobs", "items", "data", "cron"]) }
        .refreshable { await hub.load("cron", HubPath.schedules, keys: ["tasks", "jobs", "items", "data", "cron"]) }
    }

    /// 服务器上已有的 Hermes 定时任务：开 / 关（resume / pause）和立即跑一次
    private func cloudRow(_ t: JObj) -> some View {
        let id = t.s("id", "name") ?? ""
        let paused = t.b("paused") ?? (t.b("enabled").map { !$0 } ?? ((t.s("state", "status") ?? "").lowercased().contains("pause")))
        return HStack(spacing: 12) {
            Image(systemName: "cloud").font(.system(size: 17)).foregroundStyle(paused ? Theme.secondary : Theme.accent).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(hubName(t)).foregroundStyle(Theme.text)
                Text([t.s("schedule", "cron", "frequency"), paused ? "已暂停" : "运行中"].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 13)).foregroundStyle(Theme.secondary)
            }
            Spacer()
            Button { Task { _ = await hub.send("POST", HubPath.schedules + "/" + id + "/run"); Haptic.success() } } label: {
                Image(systemName: "play.circle").font(.system(size: 22)).foregroundStyle(Theme.accent)
            }.buttonStyle(.plain)
            Toggle("", isOn: Binding(
                get: { !paused },
                set: { on in
                    Task {
                        _ = await hub.send("POST", HubPath.schedules + "/" + id + (on ? "/resume" : "/pause"))
                        await hub.load("cron", HubPath.schedules, keys: ["tasks", "jobs", "items", "data", "cron"])
                    }
                })).labelsHidden()
        }
        .listRowBackground(Theme.surface)
    }

    private func row(_ t: ScheduledTask) -> some View {
        Button { Haptic.select(); isNew = false; editing = t } label: {
            HStack(spacing: 12) {
                Image(systemName: t.repeatKind == 0 ? "clock" : "clock.arrow.2.circlepath")
                    .font(.system(size: 18)).foregroundStyle(t.active ? Theme.accent : Theme.secondary).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title.isEmpty ? "未命名" : t.title).foregroundStyle(Theme.text)
                    Text((t.isCloud ? "云端 · " : "本地 · ") + t.scheduleText + (t.lastRun != nil && t.repeatKind == 0 && !t.isCloud ? " · 已执行" : "")).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    if t.isCloud, let e = hub.scheduleErrors[t.id.uuidString] {
                        Text("未同步到云端：" + e).font(.system(size: 12)).foregroundStyle(.red).lineLimit(3)
                    }
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { t.enabled },
                    set: { v in
                        if let i = store.prefs.scheduled.firstIndex(where: { $0.id == t.id }) {
                            store.prefs.scheduled[i].enabled = v
                            if v, t.repeatKind == 0, t.lastRun != nil { store.prefs.scheduled[i].lastRun = nil }
                            store.saveScheduled()
                            if t.isCloud { let nt = store.prefs.scheduled[i]; Task { await hub.syncSchedule(nt) } }
                        }
                    })).labelsHidden()
            }
        }
        .listRowBackground(Theme.surface)
        .swipeActions {
            Button(role: .destructive) {
                store.prefs.scheduled.removeAll { $0.id == t.id }; store.saveScheduled()
                if t.isCloud { Task { await hub.removeSchedule(t) } }
            } label: { Label("删除", systemImage: "trash") }
        }
    }
}

struct ScheduleEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(HubModel.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @State var task: ScheduledTask
    let isNew: Bool

    private var wasCloud: Bool { initialCloud }
    @State private var initialCloud = false

    private var cloudBinding: Binding<Bool> {
        Binding(get: { task.isCloud }, set: { task.cloud = $0 })
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: task.hour, minute: task.minute, second: 0, of: Date()) ?? Date() },
            set: { d in
                let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                task.hour = c.hour ?? 8; task.minute = c.minute ?? 0
            })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称，如 早间新闻", text: $task.title)
                    TextEditor(text: $task.prompt).frame(minHeight: 110)
                        .overlay(alignment: .topLeading) {
                            if task.prompt.isEmpty { Text("到点要让 AI 做什么").foregroundStyle(.tertiary).padding(.top, 8).padding(.leading, 5).allowsHitTesting(false) }
                        }
                } header: { Text("任务") }
                Section {
                    Picker("运行位置", selection: cloudBinding) {
                        Text("云端 · Hermes").tag(true); Text("本地").tag(false)
                    }.pickerStyle(.segmented)
                } header: { Text("在哪里运行") } footer: {
                    Text(task.isCloud ? "由服务器上的 Hermes 到点执行，手机不用开着。" : "需要 App 在前台，或到点后点开通知才会执行。")
                }
                Section("时间") {
                    Picker("重复", selection: $task.repeatKind) {
                        Text("仅一次").tag(0); Text("每天").tag(1); Text("每周").tag(2)
                    }
                    if task.repeatKind == 0 {
                        DatePicker("时间", selection: $task.once, displayedComponents: [.date, .hourAndMinute])
                    } else {
                        DatePicker("时间", selection: timeBinding, displayedComponents: .hourAndMinute)
                        if task.repeatKind == 2 {
                            Picker("星期", selection: $task.weekday) {
                                ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { Text(["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"][$0]).tag($0) }
                            }
                        }
                    }
                }
                Section {
                    Toggle("允许使用工具（联网、浏览器等）", isOn: $task.useTools)
                    Toggle("启用", isOn: $task.enabled)
                }
                if !isNew {
                    Section {
                        if !task.isCloud {
                            Button {
                                if let id = store.runScheduled(task) { store.open(id); store.hub = nil }
                            } label: { Label("立即运行一次", systemImage: "play.fill") }
                        }
                        Button(role: .destructive) {
                            let t = task
                            store.prefs.scheduled.removeAll { $0.id == t.id }; store.saveScheduled()
                            if t.isCloud || wasCloud { Task { await hub.removeSchedule(t) } }
                            dismiss()
                        } label: { Label("删除任务", systemImage: "trash") }
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle(isNew ? "新建任务" : "编辑任务").navigationBarTitleDisplayMode(.inline)
            .onAppear { initialCloud = !isNew && task.isCloud }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var t = task
                        if t.repeatKind == 0 {
                            let c = Calendar.current.dateComponents([.hour, .minute], from: t.once)
                            t.hour = c.hour ?? 8; t.minute = c.minute ?? 0
                            t.lastRun = nil
                        }
                        if isNew { t.created = Date(); store.addScheduled(t) }
                        else if let i = store.prefs.scheduled.firstIndex(where: { $0.id == t.id }) { store.prefs.scheduled[i] = t; store.saveScheduled() }
                        if t.isCloud { Task { await hub.syncSchedule(t) } }
                        else if wasCloud { Task { await hub.removeSchedule(t) } }
                        Haptic.success(); dismiss()
                    }
                    .disabled(task.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

// MARK: 工作流

struct WorkflowsHub: View {
    @Environment(AppStore.self) private var store
    @State private var running: Workflow?
    @State private var editing: Workflow?

    var body: some View {
        List {
            hubHeader("工作流", "一键运行的任务模板：AI 会先列任务清单，再逐步完成，能并行的步骤交给子助手同时做。")
            Section {
                ForEach(store.prefs.workflows) { w in
                    Button { Haptic.select(); running = w } label: {
                        HStack(spacing: 12) {
                            Image(systemName: w.icon).font(.system(size: 18)).foregroundStyle(Theme.accent).frame(width: 26)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(w.name.isEmpty ? "未命名" : w.name).foregroundStyle(Theme.text)
                                Text(w.summary.isEmpty ? "\(w.stepList.count) 个步骤" : w.summary).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(2)
                            }
                            Spacer()
                            Image(systemName: "play.circle.fill").font(.system(size: 22)).foregroundStyle(Theme.accent)
                        }
                    }
                    .listRowBackground(Theme.surface)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { store.prefs.workflows.removeAll { $0.id == w.id }; store.save() } label: { Label("删除", systemImage: "trash") }
                        Button { editing = w } label: { Label("编辑", systemImage: "pencil") }.tint(.gray)
                    }
                }
            } footer: {
                Text("左滑可编辑或删除。")
            }
            if Workflow.seeds.contains(where: { s in !store.prefs.workflows.contains { $0.name == s.name } }) {
                Button("恢复内置模板") {
                    for s in Workflow.seeds where !store.prefs.workflows.contains(where: { $0.name == s.name }) { store.prefs.workflows.append(s) }
                    store.save()
                }.listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            BottomButton(title: "新建工作流", icon: "plus") { editing = Workflow(name: "", icon: "list.bullet.clipboard") }
        }
        .sheet(item: $running) { w in WorkflowRunSheet(workflow: w).presentationDetents([.medium, .large]) }
        .sheet(item: $editing) { w in WorkflowEditor(workflow: w).popup() }
    }
}

struct WorkflowRunSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let workflow: Workflow
    @State private var input = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("步骤") {
                    ForEach(Array(workflow.stepList.enumerated()), id: \.offset) { i, s in
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(i + 1)").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.onAccent)
                                .frame(width: 20, height: 20).background(Theme.accent, in: Circle())
                            Text(s).font(.system(size: 15))
                        }
                    }
                }
                if !workflow.inputHint.isEmpty {
                    Section(workflow.inputHint) {
                        TextEditor(text: $input).frame(minHeight: 90)
                    }
                }
                Section {
                    Button {
                        dismiss()
                        store.runWorkflow(workflow, input: input)
                    } label: { Label("开始运行", systemImage: "play.fill").frame(maxWidth: .infinity) }
                    .disabled(!workflow.inputHint.isEmpty && !workflow.inputHint.contains("可空") && !workflow.inputHint.contains("可选") && input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle(workflow.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

struct WorkflowEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var workflow: Workflow

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $workflow.name)
                    TextField("一句话说明（可选）", text: $workflow.summary)
                    TextField("运行时让用户填什么（留空 = 不需要输入）", text: $workflow.inputHint)
                }
                Section {
                    TextEditor(text: $workflow.steps).frame(minHeight: 180)
                } header: { Text("步骤（每行一个）") } footer: { Text("运行时 AI 会把它们变成任务清单，逐步完成。") }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle("工作流").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var w = workflow; w.builtin = false
                        if let i = store.prefs.workflows.firstIndex(where: { $0.id == w.id }) { store.prefs.workflows[i] = w } else { store.prefs.workflows.append(w) }
                        store.save(); Haptic.success(); dismiss()
                    }
                    .disabled(workflow.name.trimmingCharacters(in: .whitespaces).isEmpty || workflow.stepList.isEmpty)
                }
            }
        }
    }
}

// MARK: 连接器（MCP）

struct ConnectorRow: View {
    let s: MCPServer
    let status: (count: Int, error: String?)?

    private var needsLogin: Bool { (status?.error ?? "").contains("401") && s.oauthToken == nil }

    private var subtitle: String {
        guard let st = status else { return SiteLogo.domain(of: s.url) }
        if st.error == nil { return "\(st.count) 个工具" + (s.oauthToken != nil ? " · 已登录" : "") }
        return needsLogin ? "需要登录账号" : "连接失败"
    }

    var body: some View {
        HStack(spacing: 12) {
            SiteLogo(domain: s.logo ?? SiteLogo.domain(of: s.url), size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.name.isEmpty ? "未命名" : s.name).foregroundStyle(Theme.text)
                Text(subtitle).font(.system(size: 12)).foregroundStyle(needsLogin ? Color.orange : Theme.secondary).lineLimit(1)
            }
            Spacer()
            if !s.enabled { Text("已停用").font(.system(size: 12)).foregroundStyle(Theme.secondary) }
        }
    }
}

struct ConnectorsHub: View {
    @Environment(AppStore.self) private var store
    @State private var status: [UUID: (count: Int, error: String?)] = [:]
    @State private var checking = false
    @State private var tokenFor: MCPCatalogEntry?
    @State private var showImport = false
    @State private var newServer: UUID?
    @State private var loginError: String?

    var body: some View {
        @Bindable var store = store
        List {
            hubHeader("连接器", "连接一个平台，登录一次账号，AI 就能替你查资料、管任务。工具自动汇总，按需调用。")
            Section {
                Toggle("启用工具调用", isOn: $store.toolsEnabled)
            } footer: { Text("总开关。关闭后模型不会调用任何连接器、浏览器或手机工具。") }

            if !store.mcpServers.isEmpty {
                Section("已连接") {
                    ForEach($store.mcpServers) { $s in
                        NavigationLink {
                            ConnectorDetail(server: $s, onChange: { Task { await refresh(force: true) } })
                        } label: {
                            ConnectorRow(s: s, status: status[s.id])
                        }
                        .listRowBackground(Theme.surface)
                    }
                    .onDelete { store.mcpServers.remove(atOffsets: $0) }
                }
            }

            Section("添加连接器") {
                ForEach(MCPCatalogEntry.all) { e in
                    catalogRow(e)
                }
            }

            Section {
                Button { let s = MCPServer(); store.mcpServers.append(s); newServer = s.id } label: { Label("自定义连接器（填地址）", systemImage: "plus") }
                    .listRowBackground(Theme.surface)
                Button { showImport = true } label: { Label("从 JSON 配置导入", systemImage: "square.and.arrow.down") }
                    .listRowBackground(Theme.surface)
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { Task { await refresh(force: true) } } label: {
                    if checking { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
            }
        }
        .task { await refresh(force: false) }
        .onChange(of: store.mcpServers) { _, _ in store.save() }
        .sheet(item: $tokenFor) { e in
            TokenSheet(entry: e) { token in add(e.make(token: token), login: false) }
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showImport) {
            ImportSheet { servers in for s in servers { add(s, login: false) } }.popup()
        }
        .navigationDestination(item: $newServer) { id in
            if let i = store.mcpServers.firstIndex(where: { $0.id == id }) {
                ConnectorDetail(server: $store.mcpServers[i], onChange: { Task { await refresh(force: true) } })
            }
        }
        .alert("登录失败", isPresented: Binding(get: { loginError != nil }, set: { if !$0 { loginError = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(loginError ?? "") }
    }

    private func catalogRow(_ e: MCPCatalogEntry) -> some View {
        let added = store.mcpServers.contains { $0.name == e.name }
        return HStack(spacing: 12) {
            SiteLogo(domain: e.domain, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.name).foregroundStyle(Theme.text)
                Text(e.summary).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(2)
            }
            Spacer()
            if added {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
            } else {
                Button {
                    Haptic.select()
                    if e.login { add(e.make(token: ""), login: true) }
                    else if e.tokenHint != nil { tokenFor = e }
                    else { add(e.make(token: ""), login: false) }
                } label: {
                    Text(e.login ? "登录" : "添加").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 14).padding(.vertical, 6).background(Theme.accent, in: Capsule())
                }.buttonStyle(.plain)
            }
        }
        .listRowBackground(Theme.surface)
    }

    private func add(_ s: MCPServer, login: Bool) {
        store.mcpServers.append(s)
        store.toolsEnabled = true
        store.save()
        if login { Task { await signIn(s.id) } } else { Task { await refresh(force: false) } }
    }

    private func signIn(_ id: UUID) async {
        guard let i = store.mcpServers.firstIndex(where: { $0.id == id }) else { return }
        do {
            let n = try await MCPOAuth.login(store.mcpServers[i])
            if let j = store.mcpServers.firstIndex(where: { $0.id == id }) { store.mcpServers[j] = n }
            store.save(); Haptic.success()
        } catch {
            loginError = error.localizedDescription
        }
        await refresh(force: true)
    }

    private func refresh(force: Bool) async {
        checking = true
        for s in store.mcpServers where s.enabled && !s.url.isEmpty {
            let r = await MCPHub.shared.tools(s, force: force)
            status[s.id] = (r.tools.count, r.error)
        }
        checking = false
    }
}

struct TokenSheet: View {
    @Environment(\.dismiss) private var dismiss
    let entry: MCPCatalogEntry
    let done: (String) -> Void
    @State private var token = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(entry.tokenHint ?? "令牌", text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: { Text(entry.tokenRequired ? "这个平台用令牌连接（不支持网页登录）。令牌只保存在本机。" : "可以留空，之后在连接器详情里补充。") }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle("添加 " + entry.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") { done(token); dismiss() }
                        .disabled(entry.tokenRequired && token.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

struct ImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let done: ([MCPServer]) -> Void
    @State private var text = ""
    @State private var msg: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text).frame(minHeight: 200)
                        .font(.system(size: 13, design: .monospaced))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: { Text("粘贴常见的 MCP 配置，如 {\"mcpServers\": {\"名称\": {\"url\": \"https://…\", \"headers\": {…}}}}。只支持 HTTP 类型的服务，本地命令行（stdio）类型会被跳过。") }
                if let msg { Text(msg).font(.footnote).foregroundStyle(.orange) }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle("导入配置").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") {
                        let r = MCPImport.parse(text)
                        if r.servers.isEmpty { msg = r.skipped > 0 ? "这些都是本地命令行类型，手机上无法运行" : "没有识别到可用的配置"; return }
                        done(r.servers); dismiss()
                    }.disabled(text.isEmpty)
                }
            }
        }
    }
}

struct ConnectorDetail: View {
    @Environment(AppStore.self) private var store
    @Binding var server: MCPServer
    var onChange: () -> Void = {}
    @State private var tools: [MCPTool] = []
    @State private var error: String?
    @State private var loading = false
    @State private var signing = false
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    SiteLogo(domain: server.logo ?? SiteLogo.domain(of: server.url), size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.name.isEmpty ? "连接器" : server.name).font(.system(size: 17, weight: .semibold))
                        Text(server.oauthToken != nil ? "已登录账号" : "未登录").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    }
                    Spacer()
                    if signing {
                        ProgressView()
                    } else if server.oauthToken != nil {
                        Button("退出登录") { server = MCPOAuth.logout(server); store.save(); onChange() }.font(.system(size: 14))
                    } else {
                        Button("登录账号") { Task { await signIn() } }.font(.system(size: 14, weight: .semibold))
                    }
                }
                if let loginError { Text(loginError).font(.footnote).foregroundStyle(.orange) }
            } footer: { Text("点“登录账号”会打开该平台的网页授权，登录一次后自动保持。只有不支持网页授权的服务才需要在下方填令牌。") }
            Section {
                TextField("名称", text: $server.name)
                TextField("地址，如 https://example.com/mcp", text: $server.url)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Toggle("启用", isOn: $server.enabled)
            }
            Section {
                TextEditor(text: $server.headers).frame(minHeight: 64)
                    .font(.system(size: 14, design: .monospaced))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("请求头（令牌方式，每行一个）") } footer: { Text("例如：Authorization: Bearer xxxx") }
            Section {
                if loading { HStack { ProgressView(); Text("正在连接…").foregroundStyle(Theme.secondary) } }
                if let error { Text(error.contains("401") ? "需要登录账号" : "连接失败：" + error).font(.footnote).foregroundStyle(.orange) }
                ForEach(tools, id: \.name) { t in
                    toolToggle(t)
                }
            } header: {
                HStack { Text("工具（\(tools.count)）"); Spacer(); Button("重新连接") { Task { await load(force: true) } }.font(.footnote) }
            } footer: { Text("可以单独关掉不想让模型用的工具，减少干扰和 token。") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle(server.name.isEmpty ? "连接器" : server.name).navigationBarTitleDisplayMode(.inline)
        .task { await load(force: false) }
        .onChange(of: server) { _, _ in store.save() }
    }

    private func toolToggle(_ t: MCPTool) -> some View {
        let n = ToolRegistry.mcpName(server, t.name)
        return Toggle(isOn: Binding(
            get: { !store.prefs.disabledTools.contains(n) },
            set: { on in
                if on { store.prefs.disabledTools.removeAll { $0 == n } }
                else if !store.prefs.disabledTools.contains(n) { store.prefs.disabledTools.append(n) }
                store.save()
            })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(t.name).font(.system(size: 15))
                if !t.description.isEmpty { Text(t.description).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(2) }
            }
        }
    }

    private func signIn() async {
        signing = true; loginError = nil
        do { server = try await MCPOAuth.login(server); store.save(); Haptic.success() }
        catch { loginError = error.localizedDescription }
        signing = false
        await load(force: true); onChange()
    }

    private func load(force: Bool) async {
        guard !server.url.isEmpty else { return }
        loading = true; error = nil
        let r = await MCPHub.shared.tools(server, force: force)
        tools = r.tools; error = r.error; loading = false
    }
}

// MARK: 项目（聊天聚合）

struct Project: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = ""
    /// 项目指令：项目里的每个聊天都会带上
    var instructions = ""
    var created = Date()
}

struct ProjectsHub: View {
    @Environment(AppStore.self) private var store
    @State private var selected: UUID?

    private func count(_ p: Project) -> Int { store.conversations.filter { $0.projectID == p.id }.count }

    private func ago(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter(); f.locale = Locale(identifier: "zh_CN"); f.unitsStyle = .short
        return f.localizedString(for: d, relativeTo: Date())
    }

    var body: some View {
        List {
            hubHeader("项目", "把相关的聊天归在一起，并给整个项目设定统一的指令。")
            ForEach(store.prefs.projects) { p in
                NavigationLink(value: p.id) {
                    HStack(spacing: 14) {
                        Image(systemName: "folder").font(.system(size: 17)).foregroundStyle(Theme.secondary)
                            .frame(width: 34, height: 34).background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name.isEmpty ? "未命名项目" : p.name).font(.system(size: 17)).foregroundStyle(Theme.text)
                            Text("\(count(p)) 个聊天 · \(ago(p.created))").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                        }
                    }
                }
                .listRowBackground(Theme.surface)
                .swipeActions {
                    Button(role: .destructive) { remove(p) } label: { Label("删除", systemImage: "trash") }
                }
            }
            if store.prefs.projects.isEmpty {
                Text("还没有项目。点下面的“新建项目”。").font(.system(size: 14)).foregroundStyle(Theme.secondary).listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: UUID.self) { id in ProjectDetail(projectID: id) }
        .navigationDestination(item: $selected) { id in ProjectDetail(projectID: id) }
        .safeAreaInset(edge: .bottom) {
            BottomButton(title: "新建项目", icon: "plus") {
                let p = Project(); store.prefs.projects.insert(p, at: 0); store.save(); selected = p.id
            }
        }
    }

    private func remove(_ p: Project) {
        for i in store.conversations.indices where store.conversations[i].projectID == p.id { store.conversations[i].projectID = nil }
        store.prefs.projects.removeAll { $0.id == p.id }
        store.save()
    }
}

struct ProjectDetail: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let projectID: UUID
    @State private var adding = false

    private var idx: Int? { store.prefs.projects.firstIndex { $0.id == projectID } }
    private var chats: [Conversation] { store.conversations.filter { $0.projectID == projectID }.sorted { $0.updated > $1.updated } }

    var body: some View {
        if let i = idx {
            List {
                Section {
                    TextField("项目名称", text: Binding(get: { store.prefs.projects[i].name }, set: { store.prefs.projects[i].name = $0 }))
                    TextEditor(text: Binding(get: { store.prefs.projects[i].instructions }, set: { store.prefs.projects[i].instructions = $0 }))
                        .frame(minHeight: 90)
                        .overlay(alignment: .topLeading) {
                            if store.prefs.projects[i].instructions.isEmpty {
                                Text("项目指令（可选），如：你是我的错题练习助手…").foregroundStyle(.tertiary).padding(.top, 8).padding(.leading, 5).allowsHitTesting(false)
                            }
                        }
                } header: { Text("设置") }
                Section {
                    ForEach(chats) { c in
                        Button {
                            store.open(c.id); store.hub = nil
                        } label: {
                            HStack {
                                Text(c.title).foregroundStyle(Theme.text).lineLimit(1)
                                Spacer()
                                if store.streamingIDs.contains(c.id) { ProgressView().controlSize(.mini) }
                            }
                        }
                        .listRowBackground(Theme.surface)
                        .swipeActions {
                            Button { store.mutate(c.id) { $0.projectID = nil }; store.save() } label: { Label("移出", systemImage: "minus.circle") }.tint(.orange)
                        }
                    }
                    Button { adding = true } label: { Label("添加已有聊天", systemImage: "plus.bubble") }.listRowBackground(Theme.surface)
                    Button {
                        store.newChat(); store.newProjectID = projectID; store.hub = nil
                    } label: { Label("在项目里新建聊天", systemImage: "square.and.pencil") }.listRowBackground(Theme.surface)
                } header: { Text("聊天（\(chats.count)）") }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle(store.prefs.projects[i].name.isEmpty ? "项目" : store.prefs.projects[i].name)
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: store.prefs.projects) { _, _ in store.save() }
            .sheet(isPresented: $adding) { AddChatsSheet(projectID: projectID).popup() }
        } else {
            Color.clear.onAppear { dismiss() }
        }
    }
}

private struct AddChatsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let projectID: UUID
    @State private var picked = Set<UUID>()

    private var candidates: [Conversation] {
        store.conversations.filter { $0.projectID != projectID }.sorted { $0.updated > $1.updated }
    }

    var body: some View {
        NavigationStack {
            List(candidates) { c in
                Button {
                    Haptic.select()
                    if picked.contains(c.id) { picked.remove(c.id) } else { picked.insert(c.id) }
                } label: {
                    HStack {
                        Image(systemName: picked.contains(c.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(picked.contains(c.id) ? Theme.accent : Theme.secondary)
                        Text(c.title).foregroundStyle(Theme.text).lineLimit(1)
                        Spacer()
                        if c.projectID != nil { Text("在其他项目").font(.system(size: 12)).foregroundStyle(Theme.secondary) }
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle("选择聊天").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("加入（\(picked.count)）") {
                        for id in picked { store.mutate(id) { $0.projectID = projectID } }
                        store.save(); Haptic.success(); dismiss()
                    }.disabled(picked.isEmpty)
                }
            }
        }
    }
}
