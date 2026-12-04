import SwiftUI
import PhotosUI
import UIKit

/// 聊天输入栏：聊天页和浏览器里的 AI 面板共用。
/// 收起：输入框 + “＋” + 发送；展开：附件 / 输入框 / 底部一行（模型图标 + 药丸 … ＋ 发送）。
struct ComposerBar: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    var onExport: () -> Void = {}
    @State private var text = ""
    @State private var pending: [Attachment] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showPlus = false
    @State private var showCamera = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var speech = SpeechInput()
    @State private var recorder = SampleRecorder()
    @State private var transcribing = false
    @State private var dictationBase = ""
    @State private var holding = false
    @State private var holdCancel = false
    @State private var pressStart: Date?
    @State private var holdTimer: Task<Void, Never>?
    @FocusState private var focused: Bool

    private var micOn: Bool { speech.isRecording || recorder.isRecording }
    private var inCall: Bool { store.showVoiceCall }

    // MARK: 语音输入

    private func startDictation() {
        ASRRouter.warmUp(store)
        if ASRRouter.engine(store) != .system {
            Task { if let err = await recorder.start() { store.errorText = err; store.voiceIssue = err } }
        } else {
            dictationBase = text.isEmpty ? "" : text + " "
            Task {
                let err = await speech.start(onDevice: store.prefs.asrOffline) { t in self.text = self.dictationBase + t }
                if let err { store.errorText = err; store.voiceIssue = err }
            }
        }
    }

    private func stopDictation(cancel: Bool = false) {
        if recorder.isRecording {
            let samples = recorder.stop()
            if cancel { return }
            transcribing = true
            Task {
                do {
                    let t = try await ASRRouter.transcribe(samples, store: store)
                    if !t.isEmpty { text += (text.isEmpty ? "" : " ") + t }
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

    private var slashItems: [SlashCommand] {
        guard text.hasPrefix("/"), !text.contains(" "), !text.contains("\n"), !holding, !micOn else { return [] }
        return Slash.match(String(text.dropFirst()))
    }
    private var slashEnv: SlashEnv { SlashEnv(export: { onExport() }, setText: { text = $0 }) }

    private func runSlash(_ c: SlashCommand, arg: String = "") {
        Haptic.select()
        text = ""
        c.run(store, arg, slashEnv)
    }
    private func pickSlash(_ c: SlashCommand) {
        if c.arg != nil { text = "/" + c.name + " "; focused = true } else { runSlash(c) }
    }

    private func send() {
        if let (c, a) = Slash.parse(text) { runSlash(c, arg: a); return }
        if text.hasPrefix("/"), !text.contains(" "), let c = slashItems.first, text.count > 1 { pickSlash(c); return }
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

    var body: some View {
        inputCard
            .overlay(alignment: .top) {
                if !slashItems.isEmpty {
                    SlashPanel(items: slashItems, pick: pickSlash).alignmentGuide(.top) { $0[.bottom] + 8 }
                }
            }
            .animation(.snappy(duration: 0.2), value: slashItems.map(\.name))
            .onChange(of: store.voiceTick) { _, _ in if !micOn { toggleMic() } }
            .onChange(of: store.draftText) { _, v in
                guard let v else { return }
                text = v; pending = store.draftAttachments
                store.draftText = nil; store.draftAttachments = []
            }
            .onChange(of: store.showVoiceCall) { _, on in
                if on { holding = false; if micOn { stopDictation(cancel: true) } }
            }
            .onChange(of: scenePhase) { _, p in if p != .active { endHold() } }
            .onAppear { Haptic.prepare() }
            .sheet(isPresented: $showPlus) {
                PlusSheet(
                    addImages: { list in
                        for d in list { if let a = Attachments.makeImage(d, name: "图片") { withAnimation(.snappy) { pending.append(a) } } }
                    },
                    camera: { showCamera = true }, files: { showFiles = true }, allPhotos: { showPhotos = true },
                    export: { onExport() },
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

    private var pendingRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(pending) { a in
                    AttachmentChip(att: a, size: 72)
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
                        WaveBars(level: max(speech.level, recorder.level), color: holdCancel ? .red : Theme.accent).frame(height: 26)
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

    /// 点开输入条才展开模型和强度；失去焦点且没有内容时自动收起。
    private var expanded: Bool { focused && !holding && !micOn || !pending.isEmpty || store.quote != nil }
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

    private var plusButton: some View {
        Button { Haptic.tap(); focused = false; showPlus = true } label: {
            Image(systemName: "plus").font(.system(size: 20, weight: .regular)).foregroundStyle(Theme.text)
                .frame(width: 40, height: 40).background(Theme.userBubble, in: Circle())
        }.buttonStyle(PressStyle(scale: 0.9))
    }

    /// “＋”在发送键左边
    private var actionButtons: some View {
        HStack(spacing: 6) {
            plusButton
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

    private var modelRow: some View {
        HStack(spacing: 4) {
            Button { Haptic.tap(); store.showModelPicker = true } label: {
                HStack(spacing: 6) {
                    BrandIcon(name: store.activeModelName ?? "", fallback: (store.provider?.name ?? "") + " " + (store.provider?.baseURL ?? ""), size: 26)
                    HStack(spacing: 5) {
                        Text(store.pillTitle).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                        if let e = store.effortLabel { Text(e).font(.system(size: 14)).foregroundStyle(Theme.secondary).lineLimit(1) }
                    }
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(Theme.userBubble, in: Capsule())
                }
                .contentShape(Rectangle())
            }.buttonStyle(PressStyle(scale: 0.95))
            Spacer(minLength: 0)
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
                inputField.frame(minHeight: 40)
                if !expanded { actionButtons }
            }
            if expanded {
                HStack(spacing: 6) {
                    modelRow
                    actionButtons
                }
                .padding(.top, 2)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
        .padding(6)
        .background(Theme.surface.opacity(0.94), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .glass(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .scaleEffect(holding ? 1.015 : 1)
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: expanded)
        .animation(.snappy(duration: 0.28), value: store.isStreaming)
        .animation(.snappy(duration: 0.28), value: canSend)
        .animation(.snappy(duration: 0.28), value: pending.count)
        .animation(.snappy(duration: 0.28), value: store.queued[store.currentID ?? UUID()]?.count ?? 0)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: holding)
    }
}
