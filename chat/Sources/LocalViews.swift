import SwiftUI
import UniformTypeIdentifiers

struct LocalModelsView: View {
    @Environment(AppStore.self) private var store
    @State private var showImporter = false
    @State private var importing = false
    @State private var alert: String?
    private let dl = Downloads.shared

    var body: some View {
        @Bindable var store = store
        List {
            Section {
                if store.localModels.isEmpty {
                    Text("还没有模型。可以从 Hugging Face 下载，或导入 .gguf 文件。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(store.localModels) { m in
                    Button {
                        haptic(); store.selectLocal(m.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(m.name).foregroundStyle(Theme.text).lineLimit(2)
                                Text([m.quant, LocalFiles.sizeString(m.size)].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if store.localSelectedID == m.id {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                            }
                        }
                    }
                    .swipeActions {
                        Button("删除", role: .destructive) { store.deleteLocal(m.id) }
                    }
                    .contextMenu {
                        NavigationLink("详情与设置") { LocalModelDetailView(id: m.id) }
                    }
                }
            } header: { Text("已下载") } footer: {
                Text("点一下选中，之后在聊天顶部的模型菜单里也能切换。左滑删除。")
            }

            let active = dl.items.values.sorted { $0.id < $1.id }
            if !active.isEmpty {
                Section("下载中") {
                    ForEach(active) { it in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(it.file).lineLimit(1).font(.subheadline)
                            if it.state == .failed {
                                Text(it.error ?? "失败").font(.footnote).foregroundStyle(.red)
                                HStack {
                                    Button("重试") {
                                        dl.start(repo: it.repo, file: it.file, total: it.total, endpoint: store.hfEndpoint, token: store.hfToken)
                                    }
                                    Spacer()
                                    Button("取消", role: .destructive) { dl.cancel(it.id) }
                                }
                                .buttonStyle(.borderless)
                            } else {
                                ProgressView(value: it.progress)
                                HStack {
                                    Text("\(LocalFiles.sizeString(it.received)) / \(LocalFiles.sizeString(it.total))")
                                        .font(.footnote).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("取消", role: .destructive) { dl.cancel(it.id) }
                                        .font(.footnote).buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                }
            }

            Section {
                NavigationLink {
                    HFBrowserView()
                } label: { Label("从 Hugging Face 下载", systemImage: "arrow.down.circle") }
                Button {
                    showImporter = true
                } label: {
                    HStack {
                        Label("导入 .gguf 文件", systemImage: "square.and.arrow.down")
                        if importing { Spacer(); ProgressView() }
                    }
                }
                .disabled(importing)
                NavigationLink {
                    LocalParamsView()
                } label: { Label("全局推理参数", systemImage: "slider.horizontal.3") }
                NavigationLink {
                    LocalServerView()
                } label: { Label("本地接口（OpenAI 兼容）", systemImage: "antenna.radiowaves.left.and.right") }
                NavigationLink {
                    HFSettingsView()
                } label: { Label("Hugging Face 设置", systemImage: "network") }
            } footer: {
                Text("也可以用“文件”App 把 .gguf 拖进 LunoChat 文件夹，下次打开设置会自动导入。模型越大越占内存，建议不超过手机内存的一半。")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("本地模型")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.scanLocalDocuments() }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item]) { result in
            guard case .success(let url) = result else { return }
            importing = true
            Task.detached {
                do {
                    let m = try LocalFiles.importFile(url)
                    await MainActor.run { store.addLocal(m); importing = false }
                } catch {
                    await MainActor.run { store.errorText = "导入失败：\(error.localizedDescription)"; importing = false }
                }
            }
        }
    }
}

struct HFBrowserView: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var repos: [HFRepo] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            ForEach(repos) { r in
                NavigationLink {
                    HFFilesView(repo: r.id)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(r.id).lineLimit(2)
                        Text("↓ \(r.downloads.formatted(.number.notation(.compactName)))  ♥ \(r.likes)")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if loading { HStack { Spacer(); ProgressView(); Spacer() } }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Hugging Face")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索模型，如 qwen、gemma、llama")
        .onSubmit(of: .search) { Task { await load() } }
        .task { if repos.isEmpty { await load() } }
    }

    private func load() async {
        loading = true; error = nil
        defer { loading = false }
        do { repos = try await HF.search(query, endpoint: store.hfEndpoint, token: store.hfToken) }
        catch { self.error = "搜索失败：\(error.localizedDescription)。网络不通时可在“Hugging Face 设置”里换镜像地址。" }
    }
}

struct HFFilesView: View {
    @Environment(AppStore.self) private var store
    let repo: String
    @State private var files: [HFFile] = []
    @State private var loading = true
    @State private var error: String?
    private let dl = Downloads.shared

    private var ram: Int64 { Int64(ProcessInfo.processInfo.physicalMemory) }

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if !loading && files.isEmpty && error == nil {
                Text("这个仓库里没有可直接下载的 .gguf 文件（分片文件暂不支持）。").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(files) { f in
                let k = Downloads.key(repo, f.name)
                let have = store.localModels.contains { $0.fileName == f.name }
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(f.name).font(.subheadline).lineLimit(2)
                        HStack(spacing: 8) {
                            let q = LocalFiles.quant(f.name)
                            if !q.isEmpty { Text(q) }
                            Text(LocalFiles.sizeString(f.size))
                            if f.size > ram * 6 / 10 { Text("可能内存不足").foregroundStyle(.orange) }
                        }
                        .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if have {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    } else if let it = dl.items[k], it.state == .running {
                        ProgressView(value: it.progress).frame(width: 60)
                    } else {
                        Button {
                            dl.start(repo: repo, file: f.name, total: f.size, endpoint: store.hfEndpoint, token: store.hfToken)
                        } label: { Image(systemName: "arrow.down.circle.fill").font(.title2) }
                        .buttonStyle(.borderless)
                    }
                }
            }
            if loading { HStack { Spacer(); ProgressView(); Spacer() } }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle(repo.split(separator: "/").last.map(String.init) ?? repo)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do { files = try await HF.files(repo, endpoint: store.hfEndpoint, token: store.hfToken) }
            catch { self.error = error.localizedDescription }
            loading = false
        }
    }
}

struct HFSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Button("官方 huggingface.co") { store.hfEndpoint = "https://huggingface.co"; store.save() }
                Button("镜像 hf-mirror.com（国内可用）") { store.hfEndpoint = "https://hf-mirror.com"; store.save() }
                TextField("自定义地址", text: $store.hfEndpoint)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("下载源") }
            Section {
                SecureField("hf_…（可选）", text: $store.hfToken)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("Access Token") } footer: {
                Text("下载需要同意协议的模型（如部分 Llama、Gemma）时才需要。")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Hugging Face 设置")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.hfEndpoint) { _, _ in store.save() }
        .onChange(of: store.hfToken) { _, _ in store.save() }
    }
}

struct LocalParamsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        LocalParamsForm(params: $store.localParams)
            .navigationTitle("推理参数").navigationBarTitleDisplayMode(.inline)
            .onChange(of: store.localParams) { _, _ in store.save() }
    }
}

struct LocalParamsForm: View {
    @Binding var params: LocalParams

    var body: some View {
        Form {
            Section {
                Picker("上下文长度", selection: $params.nCtx) {
                    ForEach([1024, 2048, 4096, 8192, 16384, 32768], id: \.self) { Text("\($0)").tag($0) }
                }
                Stepper("最多生成 \(params.maxTokens) 个 token", value: $params.maxTokens, in: 64...8192, step: 64)
                Picker("批大小 (n_batch)", selection: $params.nBatch) {
                    ForEach([128, 256, 512, 1024, 2048], id: \.self) { Text("\($0)").tag($0) }
                }
                Stepper(params.nThreads == 0 ? "线程数：自动" : "线程数：\(params.nThreads)", value: $params.nThreads, in: 0...12)
                Toggle("GPU 加速（Metal）", isOn: Binding(get: { params.gpuLayers > 0 }, set: { params.gpuLayers = $0 ? 99 : 0 }))
                Toggle("Flash Attention", isOn: $params.flashAttn)
                Picker("KV 缓存精度", selection: $params.kvType) {
                    Text("F16（默认）").tag(0); Text("Q8_0（省内存）").tag(1); Text("Q4_0（更省）").tag(2)
                }
            } footer: { Text("上下文越长越占内存；闪退时先调小它，或关闭 GPU 加速。KV 缓存量化需要 Flash Attention。改动会在下次生成时自动重新加载模型。") }
            Section("采样") {
                VStack(alignment: .leading) { Text("温度 \(params.temperature, specifier: "%.2f")"); Slider(value: $params.temperature, in: 0...1.5) }
                VStack(alignment: .leading) { Text("Top P \(params.topP, specifier: "%.2f")"); Slider(value: $params.topP, in: 0.1...1) }
                VStack(alignment: .leading) { Text("Min P \(params.minP, specifier: "%.2f")"); Slider(value: $params.minP, in: 0...0.5) }
                Stepper("Top K \(params.topK)", value: $params.topK, in: 1...200)
                VStack(alignment: .leading) { Text("重复惩罚 \(params.repeatPenalty, specifier: "%.2f")"); Slider(value: $params.repeatPenalty, in: 1...1.5) }
                Stepper(params.seed < 0 ? "随机种子：随机" : "随机种子：\(params.seed)", value: $params.seed, in: -1...99999)
            }
            Section { Button("恢复默认") { params = LocalParams() } }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
    }
}

enum ChatTemplates {
    static let builtin = ["chatml", "llama2", "llama3", "llama4", "mistral-v1", "mistral-v3", "mistral-v3-tekken", "mistral-v7",
                          "phi3", "phi4", "gemma", "deepseek", "deepseek2", "deepseek3", "command-r", "zephyr", "vicuna", "orion",
                          "monarch", "openchat", "chatglm3", "chatglm4", "glmedge", "minicpm", "exaone3", "granite", "gigachat", "smolvlm"]
}

struct LocalModelDetailView: View {
    @Environment(AppStore.self) private var store
    let id: UUID
    @State private var benching = false
    @State private var benchText: String?
    @State private var card: String?
    @State private var loadingCard = false

    private var idx: Int? { store.localModels.firstIndex { $0.id == id } }
    private var ramGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }

    var body: some View {
        if let i = idx {
            let m = store.localModels[i]
            let p = m.params ?? store.localParams
            // 粗略估计：权重 ×1.1 + KV 缓存（按上下文长度线性估算）
            let est = Double(m.size) / 1_073_741_824 * 1.1 + Double(p.nCtx) / 4096 * 0.35 * (p.kvType == 0 ? 1 : (p.kvType == 1 ? 0.5 : 0.28))
            Form {
                Section {
                    LabeledContent("文件", value: m.fileName)
                    LabeledContent("大小", value: LocalFiles.sizeString(m.size))
                    if !m.quant.isEmpty { LabeledContent("量化", value: m.quant) }
                    if let r = m.repo { LabeledContent("来源", value: r) }
                    LabeledContent("预计内存", value: String(format: "≈ %.1f GB / 设备 %.0f GB", est, ramGB))
                    if est > ramGB * 0.6 { Text("这个模型可能超出手机可用内存，容易闪退。").font(.footnote).foregroundStyle(.orange) }
                }
                Section {
                    Toggle("为此模型单独设置参数", isOn: Binding(
                        get: { store.localModels[i].params != nil },
                        set: { store.localModels[i].params = $0 ? store.localParams : nil; store.save() }))
                    if store.localModels[i].params != nil {
                        NavigationLink("编辑参数") {
                            LocalParamsForm(params: Binding(
                                get: { store.localModels[i].params ?? store.localParams },
                                set: { store.localModels[i].params = $0; store.save() }))
                            .navigationTitle("模型参数").navigationBarTitleDisplayMode(.inline)
                        }
                    }
                }
                Section {
                    Picker("聊天模板", selection: Binding(
                        get: { store.localModels[i].chatTemplate ?? "" },
                        set: { store.localModels[i].chatTemplate = $0.isEmpty ? nil : $0; store.save() })) {
                        Text("自动（模型自带）").tag("")
                        ForEach(ChatTemplates.builtin, id: \.self) { Text($0).tag($0) }
                    }
                } footer: { Text("一般用“自动”。回答格式混乱、出现奇怪标记时，换成和模型匹配的模板。") }
                Section {
                    Button {
                        Task {
                            benching = true; benchText = nil
                            do {
                                let r = try await LocalLLM.shared.bench(path: m.url.path, params: p)
                                benchText = String(format: "预填充 %.1f token/s\n生成 %.1f token/s", r.pp, r.tg)
                            } catch { benchText = "跑分失败：\(error.localizedDescription)" }
                            benching = false
                        }
                    } label: { HStack { Text("跑分"); if benching { Spacer(); ProgressView() } } }
                    .disabled(benching)
                    if let benchText { Text(benchText).font(.system(size: 14, design: .monospaced)) }
                }
                if let repo = m.repo {
                    Section("模型说明") {
                        if let card { Text(card).font(.footnote).textSelection(.enabled) }
                        else {
                            Button { Task { await loadCard(repo) } } label: { HStack { Text("查看 README"); if loadingCard { Spacer(); ProgressView() } } }
                        }
                    }
                }
                Section { Button("删除模型", role: .destructive) { store.deleteLocal(id) } }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle(m.name).navigationBarTitleDisplayMode(.inline)
        }
    }

    private func loadCard(_ repo: String) async {
        loadingCard = true
        defer { loadingCard = false }
        var base = store.hfEndpoint.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: "\(base)/\(repo)/resolve/main/README.md") else { return }
        var req = URLRequest(url: url); req.timeoutInterval = 20
        if !store.hfToken.isEmpty { req.setValue("Bearer \(store.hfToken)", forHTTPHeaderField: "Authorization") }
        if let (d, _) = try? await URLSession.shared.data(for: req) { card = String(String(decoding: d, as: UTF8.self).prefix(6000)) }
        else { card = "无法获取" }
    }
}

struct LocalServerView: View {
    @Environment(AppStore.self) private var store
    @State private var running = LocalAPIServer.shared.isRunning
    @State private var error: String?

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("启动本地接口", isOn: Binding(get: { running }, set: { toggle($0) }))
                Stepper("端口 \(store.prefs.apiServerPort)", value: $store.prefs.apiServerPort, in: 1024...65000)
                    .disabled(running)
                if running {
                    let ip = LocalAPIServer.localIP() ?? "手机IP"
                    LabeledContent("地址", value: "http://\(ip):\(store.prefs.apiServerPort)/v1")
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            } footer: { Text("在同一 Wi-Fi 的电脑或其他设备上，把这个地址当作 OpenAI 兼容接口使用（Key 随便填）。仅在 App 位于前台时可用，使用的是当前选中的本地模型。") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("本地接口").navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.prefs) { _, _ in store.save() }
    }

    private func toggle(_ on: Bool) {
        error = nil
        if on {
            let s = store
            LocalAPIServer.shared.resolver = { name in
                await MainActor.run {
                    let m = s.localModels.first { $0.name == name || $0.fileName == name } ?? s.localModel
                    guard let m else { return nil }
                    return LocalAPIServer.Resolved(path: m.url.path, params: m.params ?? s.localParams, template: m.chatTemplate, name: m.name)
                }
            }
            LocalAPIServer.shared.modelNames = { await MainActor.run { s.localModels.map { $0.name } } }
            do { try LocalAPIServer.shared.start(port: UInt16(store.prefs.apiServerPort)); running = true }
            catch { self.error = "启动失败：\(error.localizedDescription)"; running = false }
        } else {
            LocalAPIServer.shared.stop(); running = false
        }
    }
}
