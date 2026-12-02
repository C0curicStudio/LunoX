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
                } label: { Label("推理参数", systemImage: "slider.horizontal.3") }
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
        Form {
            Section {
                Picker("上下文长度", selection: $store.localParams.nCtx) {
                    ForEach([2048, 4096, 8192, 16384], id: \.self) { Text("\($0)").tag($0) }
                }
                Stepper("最多生成 \(store.localParams.maxTokens) 个 token", value: $store.localParams.maxTokens, in: 128...8192, step: 128)
                Toggle("GPU 加速（Metal）", isOn: Binding(
                    get: { store.localParams.gpuLayers > 0 },
                    set: { store.localParams.gpuLayers = $0 ? 99 : 0 }))
            } footer: { Text("上下文越长越占内存；闪退时先调小它，或关闭 GPU 加速。改动会在下次生成时自动重新加载模型。") }
            Section("采样") {
                VStack(alignment: .leading) {
                    Text("温度 \(store.localParams.temperature, specifier: "%.2f")")
                    Slider(value: $store.localParams.temperature, in: 0...1.5)
                }
                VStack(alignment: .leading) {
                    Text("Top P \(store.localParams.topP, specifier: "%.2f")")
                    Slider(value: $store.localParams.topP, in: 0.1...1)
                }
                Stepper("Top K \(store.localParams.topK)", value: $store.localParams.topK, in: 1...200)
            }
            Section {
                Button("恢复默认") { store.localParams = LocalParams() }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("推理参数")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.localParams) { _, _ in store.save() }
    }
}
