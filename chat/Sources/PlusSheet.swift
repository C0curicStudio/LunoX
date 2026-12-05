import SwiftUI
import Photos

// “＋”面板：最近照片预览、相机、文件、权限、连接器（工具）等。

@MainActor @Observable
final class RecentPhotos {
    var assets: [PHAsset] = []
    var thumbs: [String: UIImage] = [:]
    var denied = false
    private let manager = PHCachingImageManager()

    func load() {
        let go = { [weak self] (st: PHAuthorizationStatus) in
            Task { @MainActor in
                guard let self else { return }
                guard st == .authorized || st == .limited else { self.denied = true; return }
                let o = PHFetchOptions()
                o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
                o.fetchLimit = 30
                let r = PHAsset.fetchAssets(with: .image, options: o)
                var out: [PHAsset] = []
                r.enumerateObjects { a, _, _ in out.append(a) }
                self.assets = out
            }
        }
        let st = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if st == .notDetermined { PHPhotoLibrary.requestAuthorization(for: .readWrite) { go($0) } } else { go(st) }
    }

    func thumb(_ a: PHAsset, _ done: @escaping (UIImage) -> Void) {
        let o = PHImageRequestOptions(); o.deliveryMode = .opportunistic; o.isNetworkAccessAllowed = true
        manager.requestImage(for: a, targetSize: CGSize(width: 360, height: 480), contentMode: .aspectFill, options: o) { img, _ in
            if let img { DispatchQueue.main.async { done(img) } }
        }
    }

    func data(_ a: PHAsset) async -> Data? {
        await withCheckedContinuation { c in
            let o = PHImageRequestOptions(); o.isNetworkAccessAllowed = true; o.deliveryMode = .highQualityFormat
            manager.requestImageDataAndOrientation(for: a, options: o) { d, _, _, _ in c.resume(returning: d) }
        }
    }
}

struct PlusSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var addImages: ([Data]) -> Void
    var camera: () -> Void
    var files: () -> Void
    var allPhotos: () -> Void
    var export: () -> Void
    var insertText: (String) -> Void

    // MARK: 连接方式：API / 订阅账号 / Hermes

    private var apiProviders: [Provider] { store.providers.filter { $0.enabled && !$0.isOAuth && $0.id != store.prefs.agent.providerID } }
    private var subProviders: [Provider] { store.providers.filter { $0.enabled && $0.isOAuth } }
    private var onHermes: Bool { store.prefs.agent.providerID != nil && store.provider?.id == store.prefs.agent.providerID }
    private var modeName: String {
        if onHermes { return "Hermes" }
        if store.provider?.isOAuth == true { return "订阅账号" }
        return "API"
    }

    private func pick(_ p: Provider) {
        let m = p.models.contains(store.model) && store.provider?.id == p.id ? store.model : (p.shownModels.first ?? p.models.first ?? "")
        store.select(p, m)
        Haptic.select()
    }

    private var connectionMenu: some View {
        Menu {
            Section("API") {
                ForEach(apiProviders) { p in
                    Button { pick(p) } label: {
                        Label(p.name.isEmpty ? "未命名" : p.name, systemImage: store.provider?.id == p.id ? "checkmark" : "key")
                    }
                }
                if apiProviders.isEmpty { Text("还没有 API 服务商") }
            }
            Section("订阅账号") {
                ForEach(subProviders) { p in
                    Button { pick(p) } label: {
                        Label(p.name.isEmpty ? "未命名" : p.name, systemImage: store.provider?.id == p.id ? "checkmark" : "person.badge.key")
                    }
                }
                if subProviders.isEmpty { Text("还没有登录订阅账号（设置 › 添加服务商 › 账号登录）") }
            }
            Section("智能体") {
                Button {
                    // 切到 Hermes：登记成当前服务商，并直接打开 Lunos 聊天页
                    Haptic.confirm()
                    store.registerAgentProvider()
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { store.hub = .agent }
                } label: {
                    Label("Hermes（Lunos 智能体）", systemImage: onHermes ? "checkmark" : "sparkles")
                }
            }
        } label: { rowLabel("arrow.left.arrow.right", "连接方式", value: modeName, chevron: true) }
    }

    @State private var recent = RecentPhotos()
    @State private var chosen: [String] = []
    @State private var path: [String] = []

    var body: some View {
        @Bindable var store = store
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 14) {
                    photoStrip
                    card {
                        row("camera", "相机") { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { camera() } }
                        divider
                        row("doc.badge.arrow.up", "添加文件") { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { files() } }
                    }
                    card { connectionMenu }
                    card {
                        navRow("bolt", "权限", value: store.prefs.askBeforeRun ? "每次询问" : "自动") { path.append("perm") }
                    }
                    card {
                        navRow("puzzlepiece.extension", "插件", value: "\(store.mcpServers.filter { $0.enabled }.count + store.activeSkills(model: "").count)") {
                            dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { store.hub = .plugins }
                        }
                        navRow("person.2", "多模型协作", value: nil) {
                            dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { store.hub = .collab }
                        }
                        navRow("list.bullet.clipboard", "工作流", value: nil) {
                            dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { store.hub = .workflows }
                        }
                        navRow("square.grid.2x2", "工具开关", value: store.toolsEnabled ? "已开启" : nil) {
                            dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { store.showTools = true }
                        }
                    }
                    card {
                        if !store.presets.isEmpty {
                            Menu {
                                Button { store.selectPreset(nil) } label: { Label("默认", systemImage: store.presetID == nil ? "checkmark" : "bubble.left") }
                                ForEach(store.presets) { pr in
                                    Button { store.selectPreset(pr.id) } label: { Label("\(pr.emoji) \(pr.name)", systemImage: store.presetID == pr.id ? "checkmark" : "person.crop.circle") }
                                }
                            } label: { rowLabel("person.crop.circle", "助手", value: store.preset?.name ?? "默认", chevron: true) }
                            divider
                        }
                        if !store.prefs.quickPhrases.isEmpty {
                            Menu {
                                ForEach(store.prefs.quickPhrases, id: \.self) { ph in Button(ph) { insertText(ph); dismiss() } }
                            } label: { rowLabel("text.badge.plus", "快捷短语", value: nil, chevron: true) }
                            divider
                        }
                        if !(store.current?.messages.isEmpty ?? true) {
                            row("square.and.arrow.up", "导出对话") { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { export() } }
                            divider
                            row("scissors", "清除上下文") { store.clearContext(); dismiss() }
                            divider
                            row("arrow.down.right.and.arrow.up.left", store.compressing ? "正在压缩…" : "压缩上下文") { store.compressContext(); dismiss() }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .background(Theme.bg)
            .navigationTitle("添加上下文").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { Image(systemName: "xmark") } }
                ToolbarItem(placement: .topBarTrailing) {
                    if chosen.isEmpty { Button("照片") { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { allPhotos() } } }
                    else { Button("添加 \(chosen.count) 张") { attach() }.fontWeight(.semibold) }
                }
            }
            .navigationDestination(for: String.self) { _ in permPage }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { recent.load() }
    }

    // MARK: 最近照片

    @ViewBuilder
    private var photoStrip: some View {
        if recent.denied {
            Button { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { allPhotos() } } label: {
                Text("允许访问照片后，这里会显示最近的照片。点这里从相册选择。")
                    .font(.system(size: 14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }.buttonStyle(.plain)
        } else if !recent.assets.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(recent.assets, id: \.localIdentifier) { a in
                        PhotoCell(asset: a, recent: recent, selected: chosen.contains(a.localIdentifier)) {
                            Haptic.select()
                            withAnimation(.snappy) {
                                if let i = chosen.firstIndex(of: a.localIdentifier) { chosen.remove(at: i) }
                                else if chosen.count < 4 { chosen.append(a.localIdentifier) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.horizontal, -16)
            .frame(height: 200)
        }
    }

    private func attach() {
        let ids = chosen
        let list = recent.assets.filter { ids.contains($0.localIdentifier) }
        Task {
            var out: [Data] = []
            for a in list { if let d = await recent.data(a) { out.append(d) } }
            addImages(out)
            dismiss()
        }
    }

    // MARK: 权限页

    private var permPage: some View {
        @Bindable var store = store
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                card {
                    permRow("自动", "写日历、执行命令等敏感工具直接运行", on: !store.prefs.askBeforeRun) { store.prefs.askBeforeRun = false }
                    divider
                    permRow("每次询问", "敏感工具执行前先让你确认", on: store.prefs.askBeforeRun) { store.prefs.askBeforeRun = true }
                }
                Text("只影响会改动手机数据或运行命令的工具；读取类工具不会打扰你。")
                    .font(.system(size: 13)).foregroundStyle(Theme.secondary).padding(.horizontal, 6)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .background(Theme.bg)
        .navigationTitle("权限").navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.prefs.askBeforeRun) { _, _ in store.save() }
    }

    private func permRow(_ t: String, _ s: String, on: Bool, _ a: @escaping () -> Void) -> some View {
        Button { Haptic.select(); a() } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t).font(.system(size: 17)).foregroundStyle(Theme.text)
                    Text(s).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                if on { Image(systemName: "checkmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.accent) }
            }
            .padding(.horizontal, 18).padding(.vertical, 12).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    // MARK: 积木

    private var divider: some View { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 56) }

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(spacing: 0) { c() }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func rowLabel(_ icon: String, _ t: String, value: String?, chevron: Bool) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 20)).foregroundStyle(Theme.text).frame(width: 26)
            Text(t).font(.system(size: 18)).foregroundStyle(Theme.text)
            Spacer()
            if let value { Text(value).font(.system(size: 17)).foregroundStyle(Theme.secondary) }
            if chevron { Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.secondary.opacity(0.7)) }
        }
        .padding(.horizontal, 18).frame(height: 58).contentShape(Rectangle())
    }

    private func row(_ icon: String, _ t: String, _ a: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); a() } label: { rowLabel(icon, t, value: nil, chevron: false) }.buttonStyle(.plain)
    }

    private func navRow(_ icon: String, _ t: String, value: String?, _ a: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); a() } label: { rowLabel(icon, t, value: value, chevron: true) }.buttonStyle(.plain)
    }
}

private struct PhotoCell: View {
    let asset: PHAsset
    let recent: RecentPhotos
    let selected: Bool
    let tap: () -> Void
    @State private var img: UIImage?

    var body: some View {
        Button(action: tap) {
            ZStack(alignment: .topTrailing) {
                if let img { Image(uiImage: img).resizable().scaledToFill() } else { Theme.userBubble }
                if selected {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 24)).foregroundStyle(Theme.onAccent, Theme.accent).padding(8)
                }
            }
            .frame(width: 150, height: 200).clipped()
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(selected ? Theme.accent : .clear, lineWidth: 2.5))
        }
        .buttonStyle(.plain)
        .onAppear { recent.thumb(asset) { img = $0 } }
    }
}

// MARK: 选中文字后的快捷提问

struct AskRef: Identifiable { let id = UUID(); let text: String }

struct QuickAskSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let selection: String
    @State private var question = ""
    @State private var answer = ""
    @State private var running = false
    @State private var task: Task<Void, Never>?
    @FocusState private var focused: Bool

    private let quick = ["解释一下", "举个例子", "翻译成中文", "用更简单的话说"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 8) {
                        RoundedRectangle(cornerRadius: 1.5).fill(Theme.accent.opacity(0.6)).frame(width: 3)
                        Text(selection).font(.system(size: 14)).foregroundStyle(Theme.secondary).lineLimit(5)
                    }.fixedSize(horizontal: false, vertical: true)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(quick, id: \.self) { q in
                                Button { ask(q) } label: {
                                    Text(q).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
                                        .padding(.horizontal, 14).frame(height: 34).background(Theme.userBubble, in: Capsule())
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    if running && answer.isEmpty { ProgressView() }
                    if !answer.isEmpty { MarkdownView(text: answer, live: running) }
                }
                .padding(18)
            }
            .background(Theme.bg)
            .navigationTitle("快捷提问").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 8) {
                    TextField("针对这段文字提问…", text: $question, axis: .vertical).lineLimit(1...3).focused($focused)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                    Button { running ? stop() : ask(question) } label: {
                        Image(systemName: running ? "stop.fill" : "arrow.up").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.onAccent)
                            .frame(width: 34, height: 34).background(Theme.accent, in: Circle())
                    }.buttonStyle(.plain).disabled(!running && question.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(6).glass(Capsule()).padding(.horizontal, 14).padding(.vertical, 8)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func stop() { task?.cancel(); running = false }

    private func ask(_ q: String) {
        let q = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let p = store.provider, let m = store.effectiveModel, store.localModel == nil else {
            if store.localModel != nil || store.provider == nil { answer = "请先选择一个在线模型。" }
            return
        }
        question = ""; focused = false; answer = ""; running = true
        task?.cancel()
        task = Task {
            let user = "选中的文字：\n\(selection)\n\n问题：\(q)"
            let sys = "你是 LunoX 的快捷提问助手。用户在阅读时选中了一段文字并针对它提问，请直接、简洁地用中文回答，必要时用 Markdown。"
            do {
                let s = ChatAPI.stream(provider: p, model: m, system: sys, messages: [ChatMessage(role: .user, text: user)],
                                       params: GenParams(reasoning: ModelCatalog.shared.effective(1, p, m)), usage: UsageTag(kind: "快捷提问"))
                for try await ev in s { if case .text(let t) = ev { answer += t } }
            } catch { if answer.isEmpty && !UsageProbe.isCancel(error) { answer = "出错了：\(error.localizedDescription)" } }
            running = false
        }
    }
}
