import SwiftUI

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        LocalModelsView()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("本地模型", systemImage: "cpu")
                            Text(store.localModels.isEmpty ? "在手机上离线运行，下载 GGUF 即可" : "\(store.localModels.count) 个模型")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    NavigationLink { ToolsView() } label: { Label("工具与 MCP", systemImage: "wrench.and.screwdriver") }
                    NavigationLink { SandboxView() } label: { Label("Linux 沙盒（Agent）", systemImage: "terminal") }
                    NavigationLink { WorldBookView() } label: { Label("世界书", systemImage: "book.closed") }
                    NavigationLink { BackupView() } label: { Label("备份与导入", systemImage: "externaldrive") }
                }
                Section("服务商") {
                    ForEach(store.providers) { p in
                        NavigationLink {
                            ProviderEditView(draft: p, isNew: false)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name.isEmpty ? "未命名" : p.name)
                                Text("\(p.models.count) 个模型").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    NavigationLink {
                        ProviderEditView(draft: Provider(), isNew: true)
                    } label: {
                        Label("添加服务商", systemImage: "plus.circle.fill")
                    }
                }
                Section("助手 / 提示词预设") {
                    ForEach(store.presets) { pr in
                        NavigationLink(pr.name.isEmpty ? "未命名" : pr.name) {
                            PresetEditView(draft: pr, isNew: false)
                        }
                    }
                    NavigationLink {
                        PresetEditView(draft: Preset(), isNew: true)
                    } label: {
                        Label("添加预设", systemImage: "plus.circle.fill")
                    }
                }
                Section {
                    Picker("搜索服务", selection: $store.searchConfig.kind) {
                        ForEach(SearchConfig.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if store.searchConfig.kind == .tavily {
                        SecureField("Tavily API Key", text: $store.searchConfig.apiKey)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    if store.searchConfig.kind == .searxng {
                        TextField("实例地址，如 https://searx.example.com", text: $store.searchConfig.baseURL)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                } header: { Text("联网搜索") } footer: {
                    Text("在输入框点“联网”开启。DuckDuckGo 无需 Key，但部分网络可能无法访问。")
                }
                Section {
                    Button("清空所有对话", role: .destructive) { confirmClear = true }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .onChange(of: store.searchConfig) { _, _ in store.save() }
            .confirmationDialog("确定清空所有对话？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) { store.clearAll() }
            }
        }
    }
}

struct ProviderEditView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var draft: Provider
    let isNew: Bool
    @State private var newModel = ""
    @State private var fetching = false
    @State private var message: String?

    var body: some View {
        Form {
            Section("基本信息") {
                TextField("名称", text: $draft.name)
                TextField("接口地址，如 https://example.com/v1", text: $draft.baseURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("API Key", text: $draft.apiKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Section {
                ForEach(draft.models, id: \.self) { Text($0) }
                    .onDelete { draft.models.remove(atOffsets: $0) }
                HStack {
                    TextField("手动添加模型名", text: $newModel)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("添加") {
                        let m = newModel.trimmingCharacters(in: .whitespaces)
                        if !m.isEmpty, !draft.models.contains(m) { draft.models.append(m) }
                        newModel = ""
                    }
                    .disabled(newModel.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Button {
                    Task { await fetch() }
                } label: {
                    HStack {
                        Text("从服务商获取模型列表")
                        if fetching { Spacer(); ProgressView() }
                    }
                }
                .disabled(fetching || draft.baseURL.isEmpty)
            } header: { Text("模型") } footer: {
                if let message { Text(message) }
            }
            if !isNew {
                Section {
                    Button("删除此服务商", role: .destructive) {
                        store.deleteProvider(draft.id); dismiss()
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle(isNew ? "添加服务商" : "编辑服务商")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { store.upsert(draft); dismiss() }
                    .disabled(draft.baseURL.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func fetch() async {
        fetching = true; message = nil
        defer { fetching = false }
        do {
            let list = try await ChatAPI.fetchModels(draft)
            for m in list where !draft.models.contains(m) { draft.models.append(m) }
            message = "获取到 \(list.count) 个模型"
        } catch {
            message = error.localizedDescription
        }
    }
}

struct PresetEditView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var draft: Preset
    let isNew: Bool

    var body: some View {
        Form {
            Section("名称") { TextField("例如：写作助手", text: $draft.name) }
            Section("系统提示词") {
                TextEditor(text: $draft.prompt).frame(minHeight: 220)
            }
            if !isNew {
                Section { Button("删除此预设", role: .destructive) { store.deletePreset(draft.id); dismiss() } }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle(isNew ? "添加预设" : "编辑预设")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { store.upsert(draft); dismiss() }
                    .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}
