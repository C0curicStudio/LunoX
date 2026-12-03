import SwiftUI
import PhotosUI
import UIKit

struct ChatView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    let openSidebar: () -> Void
    @State private var text = ""
    @State private var pending: [Attachment] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showExport = false
    @State private var showCamera = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var speech = SpeechInput()
    @State private var recorder = CloudRecorder()
    @State private var transcribing = false
    @State private var dictationBase = ""
    @State private var holding = false
    @State private var holdCancel = false
    @State private var pressStart: Date?
    @State private var holdTimer: Task<Void, Never>?
    @State private var call = VoiceCall()
    @State private var callLive = false
    @State private var bounceSearch = 0
    @FocusState private var focused: Bool

    private var micOn: Bool { speech.isRecording || recorder.isRecording }
    private var inCall: Bool { store.showVoiceCall }

    // MARK: 语音输入

    private func startDictation() {
        if store.prefs.asrCloud {
            Task { if let err = await recorder.start() { store.errorText = err } }
        } else {
            dictationBase = text.isEmpty ? "" : text + " "
            Task {
                let err = await speech.start(onDevice: store.prefs.asrOffline) { t in self.text = self.dictationBase + t }
                if let err { store.errorText = err }
            }
        }
    }

    private func stopDictation(cancel: Bool = false) {
        if store.prefs.asrCloud {
            guard recorder.isRecording else { return }
            let data = recorder.stop()
            if cancel { return }
            guard let data, let pid = store.prefs.asrProviderID, let p = store.providers.first(where: { $0.id == pid }) else {
                store.errorText = "请先在 设置 › 朗读与语音 里选择识别服务商"; return
            }
            transcribing = true
            Task {
                do {
                    let t = try await ChatAPI.transcribe(provider: p, model: store.prefs.asrModel, audio: data)
                    text += (text.isEmpty ? "" : " ") + t
                } catch { store.errorText = "识别失败：\(error.localizedDescription)" }
                transcribing = false
            }
        } else {
            speech.stop()
            if cancel { text = String(dictationBase.dropLast(dictationBase.isEmpty ? 0 : 1)) }
        }
    }

    private func toggleMic() {
        Haptic.tap()
        if micOn { stopDictation() } else { startDictation() }
    }

    private func beginHold() {
        guard !holding, !inCall, !store.isStreaming else { return }
        holding = true; holdCancel = false
        focused = false
        Haptic.press()
        startDictation()
    }

    private func endHold() {
        guard holding else { return }
        holding = false
        if holdCancel { Haptic.warning() } else { Haptic.confirm() }
        stopDictation(cancel: holdCancel)
        holdCancel = false
    }

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pending.isEmpty }

    private func send() {
        Haptic.confirm()
        speech.stop()
        let t = text, att = pending
        text = ""; pending = []
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { store.send(t, attachments: att) }
    }

    // MARK: 主体

    var body: some View {
        @Bindable var store = store
        ZStack {
            Theme.bg.ignoresSafeArea()
            if let c = store.current, !c.messages.isEmpty {
                MessageList(conv: c).id(c.id).transition(.opacity)
            } else {
                // 用 ScrollView 包起来：键盘弹出时内容再高也不会把整个页面撑出屏幕
                GeometryReader { geo in
                    ScrollView {
                        emptyState.frame(maxWidth: .infinity, minHeight: geo.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollDismissesKeyboard(.interactively)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { topBar }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .animation(.easeInOut(duration: 0.25), value: store.current?.messages.isEmpty)
        .onChange(of: store.voiceTick) { _, _ in if !micOn { toggleMic() } }
        .onChange(of: store.draftText) { _, v in
            guard let v else { return }
            text = v; pending = store.draftAttachments
            store.draftText = nil; store.draftAttachments = []
        }
        .onChange(of: store.showVoiceCall) { _, on in
            if on { startCall() } else { endCall() }
        }
        .onChange(of: scenePhase) { _, p in
            if p != .active { endHold() }
        }
        .onAppear {
            Haptic.prepare()
            if store.showVoiceCall { startCall() }
        }
        .sheet(isPresented: $store.showModelPicker) { ModelPickerSheet() }
        .sheet(isPresented: $store.showReasoning) { ReasoningSheet() }
        .sheet(isPresented: $store.showTools) { ToolsSheet() }
        .sheet(isPresented: $store.showMiniMap) { MiniMapSheet() }
        .sheet(isPresented: $showExport) { if let c = store.current { ExportSheet(conv: c) } }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 4, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                for it in items {
                    if let d = try? await it.loadTransferable(type: Data.self),
                       let a = Attachments.makeImage(d, name: "图片") {
                        withAnimation(.snappy) { pending.append(a) }
                    }
                }
                photoItems = []
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { img in
                if let d = img.jpegData(compressionQuality: 0.9), let a = Attachments.makeImage(d, name: "照片") {
                    withAnimation(.snappy) { pending.append(a) }
                }
            }.ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for u in urls {
                if let a = Attachments.makeFile(url: u) {
                    withAnimation(.snappy) { pending.append(a) }
                } else {
                    store.errorText = "无法读取：\(u.lastPathComponent)"
                }
            }
        }
    }

    private func startCall() {
        guard !callLive else { return }
        callLive = true
        holding = false
        if micOn { stopDictation(cancel: true) }
        Haptic.press()
        Task { await call.start(store: store) }
    }

    private func endCall() {
        guard callLive else { return }
        callLive = false
        call.end()
        Haptic.confirm()
    }

    // MARK: 空状态

    private var suggestions: [String] {
        let q = store.prefs.quickPhrases.filter { !$0.isEmpty }
        return Array((q.isEmpty ? ["帮我总结一段文字", "用简单的话解释一个概念", "帮我写一封邮件", "联网搜索今天的新闻"] : q).prefix(4))
    }

    private var emptyState: some View {
        VStack(spacing: 22) {
            if store.providers.isEmpty && store.localModels.isEmpty {
                Text("还没有模型").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.text)
                Button("添加服务商或本地模型") { store.showSettings = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            } else {
                CoilHeader()
                VStack(spacing: 8) {
                    ForEach(Array(suggestions.enumerated()), id: \.offset) { i, s in
                        Button {
                            Haptic.tap(); text = s; focused = true
                        } label: {
                            Text(s).font(.system(size: 14)).foregroundStyle(Theme.text).lineLimit(1)
                                .padding(.horizontal, 16).frame(height: 38)
                                .background(Theme.surface, in: Capsule())
                                .overlay(Capsule().stroke(Theme.hairline, lineWidth: 0.5))
                        }
                        .buttonStyle(PressStyle(scale: 0.95))
                        .transition(.opacity.combined(with: .offset(y: 10)))
                    }
                }
            }
        }
        .padding(.bottom, 90)
        .transition(.opacity)
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 12) {
            Button { Haptic.tap(); openSidebar() } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Capsule().frame(width: 20, height: 2)
                    Capsule().frame(width: 12, height: 2)
                }
                .foregroundStyle(Theme.text)
                .frame(width: 34, height: 40, alignment: .leading)
                .contentShape(Rectangle())
            }.buttonStyle(PressStyle())
            Button { Haptic.tap(); store.showModelPicker = true } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.current?.title ?? "新对话").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                .frame(maxWidth: 210, alignment: .leading)
                .contentShape(Rectangle())
            }.buttonStyle(PressStyle(scale: 0.97))
            Spacer(minLength: 0)
            if (store.current?.messages.count ?? 0) > 1 {
                Button { Haptic.tap(); store.showMiniMap = true } label: {
                    Image(systemName: "map").font(.system(size: 19)).foregroundStyle(Theme.text).frame(width: 34, height: 40)
                }.buttonStyle(PressStyle()).transition(.scale.combined(with: .opacity))
            }
            Button { Haptic.tap(); withAnimation(.spring(response: 0.4, dampingFraction: 0.88)) { store.showBrowser = true } } label: {
                Image(systemName: "safari").font(.system(size: 19)).foregroundStyle(Theme.text).frame(width: 34, height: 40)
            }.buttonStyle(PressStyle())
            Button { Haptic.confirm(); withAnimation(.snappy) { store.newChat() } } label: {
                Image(systemName: "square.and.pencil").font(.system(size: 19)).foregroundStyle(Theme.text).frame(width: 34, height: 40)
            }.buttonStyle(PressStyle())
        }
        .padding(.horizontal, 14).padding(.vertical, 2)
        .background(Theme.bg)
        .animation(.snappy, value: store.current?.messages.count ?? 0 > 1)
    }

    private var subtitle: String {
        guard let m = store.activeModelName else { return "选择模型" }
        if store.localModel != nil { return "\(m)（本地）" }
        let kind = store.provider?.kind == .openai ? "OpenAI" : (store.provider?.kind == .anthropic ? "Claude" : "Gemini")
        return "\(m)（\(kind)）"
    }

    private var pendingRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pending) { a in
                    AttachmentChip(att: a, size: 56)
                        .overlay(alignment: .topTrailing) {
                            Button {
                                Haptic.tap()
                                Attachments.remove(a)
                                withAnimation(.snappy) { pending.removeAll { $0.id == a.id } }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 18))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, Color.black.opacity(0.55))
                            }
                            .offset(x: 6, y: -6)
                        }
                        .padding(.top, 6).padding(.trailing, 6)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 8)
        }
    }

    // MARK: 输入栏

    /// 轻点 = 开始输入；按住 0.4 秒 = 语音转文字，松开完成，上滑取消。
    /// 手势挂在稳定的外层容器上（里面的内容在录音时会换成波形，挂在里面会被中途销毁）。
    private var holdGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if pressStart == nil {
                    pressStart = Date()
                    holdTimer?.cancel()
                    holdTimer = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        if !Task.isCancelled, pressStart != nil, !holding { beginHold() }
                    }
                }
                let moved = abs(v.translation.width) > 14 || abs(v.translation.height) > 14
                if holding {
                    let c = v.translation.height < -70
                    if c != holdCancel { holdCancel = c; Haptic.select() }
                } else if moved {
                    holdTimer?.cancel()
                }
            }
            .onEnded { v in
                holdTimer?.cancel()
                let wasHolding = holding
                let moved = abs(v.translation.width) > 14 || abs(v.translation.height) > 14
                pressStart = nil
                if wasHolding { endHold() } else if !moved { focused = true }
            }
    }

    private var inputField: some View {
        ZStack(alignment: .topLeading) {
            if holding {
                VStack(alignment: .leading, spacing: 8) {
                    if !text.isEmpty {
                        Text(text).font(.system(size: 16)).foregroundStyle(Theme.secondary).lineLimit(3)
                    }
                    HStack(spacing: 10) {
                        WaveBars(level: speech.level, color: holdCancel ? .red : Theme.accent).frame(height: 26)
                        Text(holdCancel ? "松开取消" : "正在听…松开完成，上滑取消")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(holdCancel ? Color.red : Theme.accent)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
                .transition(.opacity)
            } else {
                TextField(transcribing ? "正在识别…" : "输入消息与AI聊天（长按说话）", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
                    .allowsHitTesting(focused)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(holdGesture, including: focused && !holding ? .subviews : .all)
        .animation(.easeInOut(duration: 0.2), value: holding)
    }

    private func toolbarIcon(_ name: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button { action() } label: {
            Image(systemName: name).font(.system(size: 18))
                .foregroundStyle(on ? Theme.accent : Theme.secondary).frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }

    private var reasoningIcon: String {
        switch store.prefs.reasoning { case 1: return "lightbulb.slash"; case 2...: return "lightbulb.fill"; default: return "lightbulb" }
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if store.isStreaming, store.browserLive, !store.showBrowser {
                Button { Haptic.tap(); withAnimation(.spring(response: 0.4, dampingFraction: 0.88)) { store.showBrowser = true } } label: {
                    HStack(spacing: 8) {
                        SparkLogo(size: 16, spinning: true)
                        Text("正在操控网页 · 向左滑查看").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                    }
                    .padding(.horizontal, 14).frame(height: 34).glass(Capsule())
                }.buttonStyle(PressStyle(scale: 0.96)).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let req = store.approval {
                ToolApprovalCard(req: req).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let err = store.errorText {
                HStack(spacing: 10) {
                    Text(err).font(.footnote).foregroundStyle(.red).lineLimit(3)
                    if !store.isStreaming, !(store.current?.messages.isEmpty ?? true) {
                        Button("重试") { Haptic.confirm(); store.errorText = nil; store.regenerate() }
                            .font(.footnote.weight(.semibold)).buttonStyle(.plain).foregroundStyle(Theme.accent)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .glass(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .onTapGesture { store.errorText = nil }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if inCall {
                CallBar(call: call).transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                inputCard.transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: Theme.maxWidth)
        .padding(.horizontal, 14).padding(.bottom, 6)
        .animation(.snappy(duration: 0.3), value: store.errorText)
        .animation(.snappy(duration: 0.3), value: store.approval?.id)
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: inCall)
        .animation(.snappy, value: canSend)
        .animation(.snappy, value: pending.count)
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !pending.isEmpty { pendingRow }
            inputField
            HStack(spacing: 2) {
                toolbarIcon("cpu", on: false) { Haptic.tap(); store.showModelPicker = true }
                toolbarIcon("globe", on: store.webSearch) {
                    Haptic.select(); bounceSearch += 1
                    withAnimation(.snappy) { store.webSearch.toggle() }
                    store.save()
                }
                .symbolEffect(.bounce, value: bounceSearch)
                toolbarIcon(reasoningIcon, on: store.prefs.reasoning >= 2) { Haptic.tap(); store.showReasoning = true }
                toolbarIcon("wrench.and.screwdriver", on: store.toolsEnabled || store.imageMode) { Haptic.tap(); store.showTools = true }
                Spacer(minLength: 0)
                Menu {
                    Button { showPhotos = true } label: { Label("相册图片", systemImage: "photo") }
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button { showCamera = true } label: { Label("拍照", systemImage: "camera") }
                    }
                    Button { showFiles = true } label: { Label("文件", systemImage: "doc") }
                    if !store.prefs.quickPhrases.isEmpty {
                        Menu {
                            ForEach(store.prefs.quickPhrases, id: \.self) { ph in
                                Button(ph) { text += (text.isEmpty ? "" : " ") + ph }
                            }
                        } label: { Label("快捷短语", systemImage: "text.badge.plus") }
                    }
                    if !store.presets.isEmpty {
                        Menu {
                            Button { store.selectPreset(nil) } label: { Label("默认", systemImage: store.presetID == nil ? "checkmark" : "bubble.left") }
                            ForEach(store.presets) { pr in
                                Button { store.selectPreset(pr.id) } label: {
                                    Label("\(pr.emoji) \(pr.name)", systemImage: store.presetID == pr.id ? "checkmark" : "person.crop.circle")
                                }
                            }
                        } label: { Label("助手", systemImage: "person.crop.circle") }
                    }
                    if !(store.current?.messages.isEmpty ?? true) {
                        Button { showExport = true } label: { Label("导出对话", systemImage: "square.and.arrow.up") }
                        Button { store.clearContext() } label: { Label("清除上下文", systemImage: "scissors") }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 36, height: 36)
                }
                Button {
                    if store.isStreaming {
                        Haptic.confirm(); store.stop()
                    } else if !canSend {
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { store.showVoiceCall = true }
                    } else {
                        send()
                    }
                } label: {
                    Image(systemName: store.isStreaming ? "stop.fill" : (canSend ? "arrow.up" : "waveform"))
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle((canSend || store.isStreaming) ? Theme.onAccent : Theme.secondary)
                        .frame(width: 36, height: 36)
                        .background((canSend || store.isStreaming) ? Theme.accent : Theme.userBubble, in: Circle())
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(PressStyle(scale: 0.9))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .glass(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .scaleEffect(holding ? 1.015 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: holding)
    }
}

/// 说话时的声波条。
struct WaveBars: View {
    let level: Float
    var color: Color = Theme.accent

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<18, id: \.self) { i in
                    let wave = (sin(t * 7 + Double(i) * 0.7) + 1) / 2
                    let h = 4 + CGFloat(wave) * (6 + CGFloat(min(1, level * 1.4)) * 16)
                    Capsule().fill(color).frame(width: 3, height: h)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(width: 18 * 6)
    }
}

/// 拍照。
struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .camera
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coord { Coord(self) }

    final class Coord: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ p: CameraPicker) { parent = p }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage { parent.onImage(img) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
