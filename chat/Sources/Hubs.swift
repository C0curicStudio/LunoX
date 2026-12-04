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
                case .library: LibraryHub()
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
    @State private var editing: ScheduledTask?
    @State private var isNew = false

    private var active: [ScheduledTask] { store.prefs.scheduled.filter { $0.active } }
    private var inactive: [ScheduledTask] { store.prefs.scheduled.filter { !$0.active } }

    var body: some View {
        List {
            hubHeader("定时任务", "到点自动新开对话，让 AI 帮你执行。需要 App 在前台或到点后打开（会推送通知提醒）。")
            if !active.isEmpty {
                Section("已启用") { ForEach(active) { row($0) } }
            }
            if !inactive.isEmpty {
                Section("非活跃") { ForEach(inactive) { row($0) } }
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
            ScheduleEditor(task: t, isNew: isNew).presentationDetents([.large])
        }
    }

    private func row(_ t: ScheduledTask) -> some View {
        Button { Haptic.select(); isNew = false; editing = t } label: {
            HStack(spacing: 12) {
                Image(systemName: t.repeatKind == 0 ? "clock" : "clock.arrow.2.circlepath")
                    .font(.system(size: 18)).foregroundStyle(t.active ? Theme.accent : Theme.secondary).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title.isEmpty ? "未命名" : t.title).foregroundStyle(Theme.text)
                    Text(t.scheduleText + (t.lastRun != nil && t.repeatKind == 0 ? " · 已执行" : "")).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { t.enabled },
                    set: { v in
                        if let i = store.prefs.scheduled.firstIndex(where: { $0.id == t.id }) {
                            store.prefs.scheduled[i].enabled = v
                            if v, t.repeatKind == 0, t.lastRun != nil { store.prefs.scheduled[i].lastRun = nil }
                            store.saveScheduled()
                        }
                    })).labelsHidden()
            }
        }
        .listRowBackground(Theme.surface)
        .swipeActions {
            Button(role: .destructive) {
                store.prefs.scheduled.removeAll { $0.id == t.id }; store.saveScheduled()
            } label: { Label("删除", systemImage: "trash") }
        }
    }
}

struct ScheduleEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var task: ScheduledTask
    let isNew: Bool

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
                        Button {
                            if let id = store.runScheduled(task) { store.open(id); store.hub = nil }
                        } label: { Label("立即运行一次", systemImage: "play.fill") }
                        Button(role: .destructive) {
                            store.prefs.scheduled.removeAll { $0.id == task.id }; store.saveScheduled(); dismiss()
                        } label: { Label("删除任务", systemImage: "trash") }
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle(isNew ? "新建任务" : "编辑任务").navigationBarTitleDisplayMode(.inline)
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
        .sheet(item: $editing) { w in WorkflowEditor(workflow: w) }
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

struct ConnectorsHub: View {
    @Environment(AppStore.self) private var store
    @State private var status: [UUID: (count: Int, error: String?)] = [:]
    @State private var checking = false
    @State private var tokenFor: MCPCatalogEntry?
    @State private var showImport = false
    @State private var newServer: UUID?

    var body: some View {
        @Bindable var store = store
        List {
            hubHeader("连接器", "用 MCP 把外部服务接给 AI：文档、搜索、代码仓库、地图等。工具会自动汇总，模型按需调用。")
            Section {
                Toggle("启用工具调用", isOn: $store.toolsEnabled)
            } footer: { Text("总开关。关闭后模型不会调用任何连接器、浏览器或手机工具。") }

            Section("我的连接器") {
                if store.mcpServers.isEmpty {
                    Text("还没有连接器，从下面的热门列表一键添加。").font(.system(size: 14)).foregroundStyle(Theme.secondary)
                }
                ForEach($store.mcpServers) { $s in
                    NavigationLink {
                        ConnectorDetail(server: $s)
                    } label: {
                        HStack(spacing: 10) {
                            Circle().fill(dot(s)).frame(width: 9, height: 9)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.name.isEmpty ? "未命名" : s.name).foregroundStyle(Theme.text)
                                Text(sub(s)).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                            }
                            Spacer()
                            if !s.enabled { Text("已停用").font(.system(size: 12)).foregroundStyle(Theme.secondary) }
                        }
                    }
                    .listRowBackground(Theme.surface)
                }
                .onDelete { store.mcpServers.remove(atOffsets: $0) }
            }

            Section("热门连接器") {
                ForEach(MCPCatalogEntry.all) { e in
                    let added = store.mcpServers.contains { $0.name == e.name }
                    HStack(spacing: 12) {
                        Image(systemName: e.icon).font(.system(size: 17)).foregroundStyle(Theme.accent).frame(width: 26)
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
                                if e.tokenHint != nil { tokenFor = e } else { add(e.make(token: "")) }
                            } label: {
                                Image(systemName: "plus.circle.fill").font(.system(size: 24)).foregroundStyle(Theme.accent)
                            }.buttonStyle(.plain)
                        }
                    }
                    .listRowBackground(Theme.surface)
                }
            } footer: { Text("Notion、Sentry 等需要网页授权（OAuth）的服务暂不支持；可以在下面用令牌方式手动添加。") }

            Section {
                Button { let s = MCPServer(); store.mcpServers.append(s); newServer = s.id } label: { Label("手动添加", systemImage: "plus") }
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
            TokenSheet(entry: e) { token in add(e.make(token: token)) }
                .presentationDetents([.height(300)])
        }
        .sheet(isPresented: $showImport) {
            ImportSheet { servers in
                for s in servers { add(s) }
            }
        }
        .navigationDestination(item: $newServer) { id in
            if let i = store.mcpServers.firstIndex(where: { $0.id == id }) { ConnectorDetail(server: $store.mcpServers[i]) }
        }
    }

    private func dot(_ s: MCPServer) -> Color {
        guard s.enabled else { return .gray.opacity(0.5) }
        guard let st = status[s.id] else { return .gray.opacity(0.5) }
        return st.error == nil ? .green : .orange
    }

    private func sub(_ s: MCPServer) -> String {
        if let st = status[s.id] { return st.error == nil ? "\(st.count) 个工具 · " + (URL(string: s.url)?.host() ?? "") : "连接失败：" + (st.error ?? "") }
        return URL(string: s.url)?.host() ?? s.url
    }

    private func add(_ s: MCPServer) {
        store.mcpServers.append(s)
        store.toolsEnabled = true
        store.save()
        Task { await refresh(force: false) }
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

private struct TokenSheet: View {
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
                } footer: { Text(entry.tokenRequired ? "需要令牌才能使用。令牌只保存在本机。" : "可以留空，之后在连接器详情里补充。") }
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

private struct ImportSheet: View {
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
    @State private var tools: [MCPTool] = []
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        @Bindable var store = store
        Form {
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
            } header: { Text("请求头（每行一个）") } footer: { Text("例如：Authorization: Bearer xxxx") }
            Section {
                if loading { HStack { ProgressView(); Text("正在连接…").foregroundStyle(Theme.secondary) } }
                if let error { Text("连接失败：" + error).font(.footnote).foregroundStyle(.orange) }
                ForEach(tools, id: \.name) { t in
                    let n = ToolRegistry.mcpName(server, t.name)
                    Toggle(isOn: Binding(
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
            } header: {
                HStack { Text("工具（\(tools.count)）"); Spacer(); Button("重新连接") { Task { await load(force: true) } }.font(.footnote) }
            } footer: { Text("可以单独关掉不想让模型用的工具，减少干扰和 token。") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle(server.name.isEmpty ? "连接器" : server.name).navigationBarTitleDisplayMode(.inline)
        .task { await load(force: false) }
        .onChange(of: server) { _, _ in store.save() }
    }

    private func load(force: Bool) async {
        guard !server.url.isEmpty else { return }
        loading = true; error = nil
        let r = await MCPHub.shared.tools(server, force: force)
        tools = r.tools; error = r.error; loading = false
    }
}

// MARK: 资料库

struct LibraryHub: View {
    var body: some View {
        List {
            hubHeader("资料库", "AI 会参考的个人资料：记忆、世界书、技能和快捷短语。")
            Section {
                NavigationLink { StringListView(title: "记忆", footer: "模型会在每次对话里参考这些内容。开启工具调用后，模型也会自己添加。", placeholder: "例如：我是初三学生，在学法语", keyPath: \.memories) } label: { Label("记忆", systemImage: "brain") }
                NavigationLink { WorldBookView() } label: { Label("世界书", systemImage: "book.closed") }
                NavigationLink { SkillsView() } label: { Label("技能", systemImage: "sparkles") }
                NavigationLink { StringListView(title: "快捷短语", footer: "在输入栏的“＋”菜单里一键插入。", placeholder: "例如：请用简洁的语言回答", keyPath: \.quickPhrases) } label: { Label("快捷短语", systemImage: "text.badge.plus") }
            }
            .listRowBackground(Theme.surface)
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
    }
}
