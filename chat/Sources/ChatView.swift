import SwiftUI
import PhotosUI

struct ChatView: View {
    @Environment(AppStore.self) private var store
    let openSidebar: () -> Void
    @State private var text = ""
    @State private var pending: [Attachment] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var speech = SpeechInput()
    @State private var recorder = CloudRecorder()
    @State private var transcribing = false
    @State private var dictationBase = ""
    @FocusState private var focused: Bool

    private var micOn: Bool { speech.isRecording || recorder.isRecording }

    private func toggleMic() {
        haptic()
        if store.prefs.asrCloud {
            if recorder.isRecording {
                guard let data = recorder.stop(), let pid = store.prefs.asrProviderID,
                      let p = store.providers.first(where: { $0.id == pid }) else {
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
                Task { if let err = await recorder.start() { store.errorText = err } }
            }
            return
        }
        if speech.isRecording {
            speech.stop()
        } else {
            dictationBase = text.isEmpty ? "" : text + " "
            Task {
                let err = await speech.start(onDevice: store.prefs.asrOffline) { t in self.text = self.dictationBase + t }
                if let err { store.errorText = err }
            }
        }
    }

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pending.isEmpty }

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if let c = store.current, !c.messages.isEmpty {
                MessageList(conv: c).id(c.id)
            } else {
                emptyState
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { topBar }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .onChange(of: store.voiceTick) { _, _ in if !micOn { toggleMic() } }
        .onChange(of: store.draftText) { _, v in
            guard let v else { return }
            text = v; pending = store.draftAttachments
            store.draftText = nil; store.draftAttachments = []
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

    // MARK: 空状态

    private var emptyState: some View {
        VStack(spacing: 14) {
            if store.providers.isEmpty && store.localModels.isEmpty {
                Text("还没有模型").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.text)
                Button("添加服务商或本地模型") { store.showSettings = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        }
        .padding(.bottom, 80)
        .transition(.opacity)
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 14) {
            Button(action: openSidebar) {
                Image(systemName: "line.2.horizontal.decrease").font(.system(size: 20, weight: .regular)).foregroundStyle(Theme.text)
                    .frame(width: 34, height: 40)
            }.buttonStyle(.plain)
            modelMenu
            Spacer(minLength: 0)
            Button { haptic(); store.showBrowser = true } label: {
                Image(systemName: "safari").font(.system(size: 20)).foregroundStyle(Theme.text).frame(width: 36, height: 40)
            }.buttonStyle(.plain)
            Button { haptic(); store.newChat() } label: {
                Image(systemName: "square.and.pencil").font(.system(size: 20)).foregroundStyle(Theme.text).frame(width: 36, height: 40)
            }.buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.vertical, 2)
        .background(Theme.bg)
    }

    private var modelMenu: some View {
        Menu {
            if store.providers.isEmpty && store.localModels.isEmpty {
                Button("添加服务商或本地模型…") { store.showSettings = true }
            }
            if !store.localModels.isEmpty {
                Section("本地模型") {
                    ForEach(store.localModels) { lm in
                        Button { store.selectLocal(lm.id) } label: {
                            if store.localSelectedID == lm.id { Label(lm.name, systemImage: "checkmark") } else { Text(lm.name) }
                        }
                    }
                }
            }
            ForEach(store.providers) { p in
                Section(p.name) {
                    ForEach(p.models, id: \.self) { m in
                        Button {
                            store.select(p, m)
                        } label: {
                            if store.localSelectedID == nil && store.provider?.id == p.id && store.effectiveModel == m {
                                Label(m, systemImage: "checkmark")
                            } else {
                                Text(m)
                            }
                        }
                    }
                }
            }
            if !store.presets.isEmpty {
                Divider()
                Menu("助手") {
                    Button { store.selectPreset(nil) } label: {
                        if store.presetID == nil { Label("默认", systemImage: "checkmark") } else { Text("默认") }
                    }
                    ForEach(store.presets) { pr in
                        Button { store.selectPreset(pr.id) } label: {
                            if store.presetID == pr.id { Label("\(pr.emoji) \(pr.name)", systemImage: "checkmark") } else { Text("\(pr.emoji) \(pr.name)") }
                        }
                    }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(store.current?.title ?? "新对话").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            .frame(maxWidth: 220, alignment: .leading)
        }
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

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if store.isStreaming, store.browserLive, !store.showBrowser {
                Button { store.showBrowser = true } label: {
                    HStack(spacing: 8) {
                        SparkLogo(size: 16, spinning: true)
                        Text("正在操控网页 · 向左滑查看").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                    }
                    .padding(.horizontal, 14).frame(height: 34).glass(Capsule())
                }.buttonStyle(.plain).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let err = store.errorText {
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glass(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .onTapGesture { store.errorText = nil }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            VStack(alignment: .leading, spacing: 4) {
                if !pending.isEmpty { pendingRow }
                TextField("输入消息与AI聊天", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
                HStack(spacing: 4) {
                    Button {
                        haptic()
                        withAnimation(.snappy) { store.webSearch.toggle() }
                        store.save()
                    } label: {
                        Image(systemName: "globe").font(.system(size: 19))
                            .foregroundStyle(store.webSearch ? Theme.accent : Theme.secondary).frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    Button {
                        haptic()
                        withAnimation(.snappy) { store.toolsEnabled.toggle() }
                        store.save()
                    } label: {
                        Image(systemName: "wrench.and.screwdriver").font(.system(size: 18))
                            .foregroundStyle(store.toolsEnabled ? Theme.accent : Theme.secondary).frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    Button {
                        haptic()
                        withAnimation(.snappy) { store.imageMode.toggle() }
                    } label: {
                        Image(systemName: "paintbrush.pointed").font(.system(size: 18))
                            .foregroundStyle(store.imageMode ? Theme.accent : Theme.secondary).frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 0)
                    Button {
                        toggleMic()
                    } label: {
                        Image(systemName: micOn ? "waveform" : (transcribing ? "ellipsis" : "mic"))
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(micOn ? Color.red : Theme.text)
                            .symbolEffect(.variableColor.iterative, isActive: micOn)
                            .frame(width: 36, height: 36)
                            
                    }
                    .buttonStyle(.plain)
                    Menu {
                        Button { showPhotos = true } label: { Label("相册图片", systemImage: "photo") }
                        Button { showFiles = true } label: { Label("文件", systemImage: "doc") }
                        if !store.prefs.quickPhrases.isEmpty {
                            Menu {
                                ForEach(store.prefs.quickPhrases, id: \.self) { ph in
                                    Button(ph) { text += (text.isEmpty ? "" : " ") + ph }
                                }
                            } label: { Label("快捷短语", systemImage: "text.badge.plus") }
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 22, weight: .regular))
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 36, height: 36)
                    }
                    Button {
                        if store.isStreaming {
                            haptic(); store.stop()
                        } else if !canSend {
                            haptic(.medium); store.showVoiceCall = true
                        } else {
                            haptic(.medium)
                            speech.stop()
                            let t = text, att = pending
                            text = ""; pending = []
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { store.send(t, attachments: att) }
                        }
                    } label: {
                        Image(systemName: store.isStreaming ? "stop.fill" : (canSend ? "arrow.up" : "waveform"))
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle((canSend || store.isStreaming) ? Theme.onAccent : Theme.secondary)
                            .frame(width: 36, height: 36)
                            .background((canSend || store.isStreaming) ? Theme.accent : Theme.userBubble, in: Circle())
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 8)
            .glass(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .frame(maxWidth: Theme.maxWidth)
        .padding(.horizontal, 14).padding(.bottom, 6)
        .animation(.snappy, value: store.errorText)
        .animation(.snappy, value: canSend)
    }
}

struct MessageList: View {
    @Environment(AppStore.self) private var store
    let conv: Conversation

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(conv.messages.filter { !$0.hidden }) { m in
                        MessageRow(message: m, isLast: m.id == conv.messages.last(where: { !$0.hidden })?.id)
                            .id(m.id)
                            .transition(.opacity.combined(with: .offset(y: 14)))
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .frame(maxWidth: Theme.maxWidth)
                .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 14)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .onChange(of: conv.messages.last?.text) { _, _ in
                if store.isStreaming { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: conv.messages.count) { _, _ in
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }
}

/// 思考中的小标志（Hugluno 弹簧线圈）。
struct TypingDots: View {
    var body: some View { ThinkingMark() }
}
