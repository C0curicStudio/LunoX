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
    @State private var showPlus = false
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
        var t = text
        if let q = store.quote {
            t = q.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n") + "\n\n" + t
            store.quote = nil
        }
        let att = pending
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
        .sheet(isPresented: $store.showTools) { ToolsSheet() }
        .sheet(isPresented: $store.showMiniMap) { MiniMapSheet() }
        .sheet(isPresented: $showExport) { if let c = store.current { ExportSheet(conv: c) } }
        .sheet(isPresented: $showPlus) {
            PlusSheet(
                addImages: { list in
                    for d in list { if let a = Attachments.makeImage(d, name: "图片") { withAnimation(.snappy) { pending.append(a) } } }
                },
                camera: { showCamera = true }, files: { showFiles = true }, allPhotos: { showPhotos = true },
                export: { showExport = true },
                insertText: { text += (text.isEmpty ? "" : " ") + $0 })
        }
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

    private var emptyState: some View {
        VStack(spacing: 22) {
            if store.providers.isEmpty && store.localModels.isEmpty {
                Text("还没有模型").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.text)
                Button("添加服务商或本地模型") { store.showSettings = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            } else {
                CoilHeader()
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
                .frame(width: 42, height: 42)
                .glass(Circle(), interactive: true)
                .contentShape(Circle())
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
            HStack(spacing: 0) {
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
            .padding(.horizontal, 6).frame(height: 42).glass(Capsule(), interactive: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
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
                TextField(transcribing ? "正在识别…" : "询问 LunoX 或长按说话", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 6).padding(.vertical, 10)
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
            if let plan = store.current?.plan, !plan.isEmpty, !inCall {
                PlanCard(items: plan).transition(.move(edge: .bottom).combined(with: .opacity))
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
        .animation(.snappy, value: store.current?.plan)
    }

    /// 点开输入条才展开模型和强度；失去焦点且没有内容时自动收起。
    private var expanded: Bool { focused || holding || !text.isEmpty || !pending.isEmpty || store.quote != nil }

    private var queuedRows: some View {
        let q = store.queued[store.currentID ?? UUID()] ?? []
        return VStack(spacing: 4) {
            ForEach(q) { m in
                HStack(spacing: 8) {
                    Image(systemName: "clock").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    Text(m.text.isEmpty ? "（附件）" : m.text).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    Button { withAnimation(.snappy) { store.dropQueued(m.id) } } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.secondary).frame(width: 36, height: 32).contentShape(Rectangle()) }.buttonStyle(.plain)
                }
                .padding(.horizontal, 12).padding(.top, 6)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            queuedRows
            if let q = store.quote {
                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 1.5).fill(Theme.accent.opacity(0.6)).frame(width: 3)
                    Text(q).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(3)
                    Spacer(minLength: 0)
                    Button { withAnimation(.snappy) { store.quote = nil } } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.secondary).frame(width: 36, height: 32).contentShape(Rectangle()) }.buttonStyle(.plain)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.top, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if !pending.isEmpty { pendingRow.padding(.top, 6) }
            HStack(alignment: .bottom, spacing: 6) {
                Button { Haptic.tap(); focused = false; showPlus = true } label: {
                    Image(systemName: "plus").font(.system(size: 20, weight: .regular)).foregroundStyle(Theme.text)
                        .frame(width: 40, height: 40).background(Theme.userBubble, in: Circle())
                }.buttonStyle(PressStyle(scale: 0.9))
                inputField.frame(minHeight: 40)
                HStack(spacing: 6) {
                    if store.isStreaming {
                        Button { Haptic.confirm(); store.stop() } label: {
                            Image(systemName: "stop.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.text)
                                .frame(width: 40, height: 40).background(Theme.userBubble, in: Circle())
                        }.buttonStyle(PressStyle(scale: 0.9)).transition(.scale.combined(with: .opacity))
                    }
                    if canSend {
                        Button { send() } label: {
                            Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.onAccent)
                                .frame(width: 40, height: 40).background(Theme.accent, in: Circle())
                        }.buttonStyle(PressStyle(scale: 0.9)).transition(.scale.combined(with: .opacity))
                    } else if !store.isStreaming {
                        Button { withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { store.showVoiceCall = true } } label: {
                            Image(systemName: "waveform").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                                .frame(width: 40, height: 40).background(Theme.userBubble, in: Circle())
                        }.buttonStyle(PressStyle(scale: 0.9)).transition(.scale.combined(with: .opacity))
                    }
                }
            }
            if expanded {
                HStack(spacing: 2) {
                    Button { Haptic.tap(); store.showModelPicker = true } label: {
                        BrandIcon(name: store.activeModelName ?? "", fallback: (store.provider?.name ?? "") + " " + (store.provider?.baseURL ?? ""), size: 26)
                            .frame(width: 36, height: 36)
                    }.buttonStyle(PressStyle(scale: 0.9))
                    if store.currentCaps?.reasoning == true {
                        toolbarIcon(reasoningIcon, on: (store.effortLabel ?? "") != "" && store.effortLabel != "关闭") { Haptic.tap(); store.pickerEffort = true; store.showModelPicker = true }
                    }
                    Spacer(minLength: 0)
                    Button { Haptic.tap(); store.showModelPicker = true } label: {
                        HStack(spacing: 5) {
                            Text(store.pillTitle).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                            if let e = store.effortLabel { Text(e).font(.system(size: 14)).foregroundStyle(Theme.secondary) }
                        }
                        .padding(.horizontal, 13).frame(height: 32)
                        .background(Theme.userBubble, in: Capsule())
                        .frame(maxWidth: 190)
                    }.buttonStyle(PressStyle(scale: 0.95))
                }
                .padding(.top, 4).padding(.horizontal, 4)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
        .padding(6)
        .glass(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .scaleEffect(holding ? 1.015 : 1)
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: expanded)
        .animation(.snappy(duration: 0.28), value: store.isStreaming)
        .animation(.snappy(duration: 0.28), value: store.queued[store.currentID ?? UUID()]?.count ?? 0)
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
