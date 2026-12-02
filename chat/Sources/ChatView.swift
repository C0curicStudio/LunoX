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
    @State private var dictationBase = ""
    @FocusState private var focused: Bool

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
            Text("有什么可以帮忙的？")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Theme.text)
            if store.providers.isEmpty && store.localModels.isEmpty {
                Button("添加服务商或本地模型") { store.showSettings = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.top, 6)
            }
        }
        .padding(.bottom, 80)
        .transition(.opacity)
    }

    // MARK: 顶栏

    private var topBar: some View {
        HStack(spacing: 10) {
            circleButton("line.3.horizontal", action: openSidebar)
            Spacer(minLength: 0)
            modelMenu
            Spacer(minLength: 0)
            circleButton("square.and.pencil") { haptic(); store.newChat() }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
    }

    private func circleButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Theme.text)
                .frame(width: 42, height: 42)
                .glass(Circle(), interactive: true)
        }
        .buttonStyle(.plain)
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
                Menu("提示词预设") {
                    Button { store.presetID = nil; store.save() } label: {
                        if store.presetID == nil { Label("无", systemImage: "checkmark") } else { Text("无") }
                    }
                    ForEach(store.presets) { pr in
                        Button { store.presetID = pr.id; store.save() } label: {
                            if store.presetID == pr.id { Label(pr.name, systemImage: "checkmark") } else { Text(pr.name) }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(store.activeModelName ?? "选择模型")
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14).frame(height: 42)
            .glass(Capsule(), interactive: true)
        }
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
                TextField("给 LunoChat 发消息", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
                HStack(spacing: 8) {
                    Menu {
                        Button { showPhotos = true } label: { Label("相册图片", systemImage: "photo") }
                        Button { showFiles = true } label: { Label("文件", systemImage: "doc") }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .frame(width: 36, height: 36)
                            .background(Theme.userBubble.opacity(0.7), in: Circle())
                    }
                    Button {
                        haptic()
                        withAnimation(.snappy) { store.webSearch.toggle() }
                        store.save()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "globe")
                            Text("联网")
                        }
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(store.webSearch ? Theme.text : Theme.secondary)
                        .padding(.horizontal, 12).frame(height: 36)
                        .background(store.webSearch ? Theme.secondary.opacity(0.22) : Theme.userBubble.opacity(0.7), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 0)
                    Button {
                        haptic()
                        if speech.isRecording {
                            speech.stop()
                        } else {
                            dictationBase = text.isEmpty ? "" : text + " "
                            Task {
                                let err = await speech.start { t in self.text = self.dictationBase + t }
                                if let err { store.errorText = err }
                            }
                        }
                    } label: {
                        Image(systemName: speech.isRecording ? "waveform" : "mic")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(speech.isRecording ? Color.red : Theme.text)
                            .symbolEffect(.variableColor.iterative, isActive: speech.isRecording)
                            .frame(width: 36, height: 36)
                            .background(speech.isRecording ? Color.red.opacity(0.15) : Theme.userBubble.opacity(0.7), in: Circle())
                    }
                    .buttonStyle(.plain)
                    Button {
                        if store.isStreaming {
                            haptic(); store.stop()
                        } else if canSend {
                            haptic(.medium)
                            speech.stop()
                            let t = text, att = pending
                            text = ""; pending = []
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { store.send(t, attachments: att) }
                        }
                    } label: {
                        Image(systemName: store.isStreaming ? "stop.fill" : "arrow.up")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle((canSend || store.isStreaming) ? Theme.onAccent : Color.white)
                            .frame(width: 36, height: 36)
                            .background((canSend || store.isStreaming) ? Theme.accent : Theme.secondary.opacity(0.35), in: Circle())
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend && !store.isStreaming)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 8)
            .glass(RoundedRectangle(cornerRadius: 28, style: .continuous))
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
                    ForEach(conv.messages) { m in
                        MessageRow(message: m, isLast: m.id == conv.messages.last?.id)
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

struct AttachmentChip: View {
    let att: Attachment
    let size: CGFloat

    var body: some View {
        if att.kind == .image, let img = Attachments.uiImage(att) {
            Image(uiImage: img)
                .resizable().scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            HStack(spacing: 6) {
                Image(systemName: "doc.text").foregroundStyle(Theme.secondary)
                Text(att.name).font(.system(size: 13)).lineLimit(1).frame(maxWidth: 140)
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12).frame(height: size)
            .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

struct SourcesView: View {
    let sources: [Source]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("参考来源", systemImage: "globe")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(sources.enumerated()), id: \.element.id) { i, s in
                        if let url = URL(string: s.url) {
                            Link(destination: url) {
                                Text("[\(i + 1)] \(url.host() ?? s.title)")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.text)
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(Theme.userBubble, in: Capsule())
                            }
                        }
                    }
                }
            }
        }
    }
}

struct MessageRow: View {
    @Environment(AppStore.self) private var store
    let message: ChatMessage
    let isLast: Bool
    private let speaker = Speaker.shared

    var body: some View {
        if message.role == .user {
            VStack(alignment: .trailing, spacing: 6) {
                if !message.attachments.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(message.attachments) { AttachmentChip(att: $0, size: 110) }
                    }
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 48)
            .contextMenu {
                Button { UIPasteboard.general.string = message.text } label: { Label("复制", systemImage: "doc.on.doc") }
                Button { store.edit(message.id) } label: { Label("编辑并重发", systemImage: "pencil") }
                Button(role: .destructive) { store.deleteFrom(message.id) } label: { Label("删除此条及之后", systemImage: "trash") }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(message.toolCalls) { ToolCallCard(call: $0) }
                if message.text.isEmpty && message.toolCalls.isEmpty {
                    if store.searching && isLast {
                        Label("正在联网搜索…", systemImage: "globe")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.secondary)
                            .symbolEffect(.pulse)
                    } else {
                        TypingDots()
                    }
                } else if !message.text.isEmpty {
                    MarkdownView(text: message.text)
                }
                if !message.sources.isEmpty { SourcesView(sources: message.sources) }
                if !message.info.isEmpty && !(isLast && store.isStreaming) {
                    Text(message.info).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                }
                if isLast && !store.isStreaming && !message.text.isEmpty {
                    HStack(spacing: 18) {
                        Button { UIPasteboard.general.string = message.text; haptic() } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        Button { haptic(); speaker.toggle(id: message.id, text: message.text) } label: {
                            Image(systemName: speaker.speakingID == message.id ? "stop.circle" : "speaker.wave.2")
                        }
                        Button { haptic(); store.regenerate() } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.secondary)
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct TypingDots: View {
    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(Theme.text)
                        .frame(width: 7, height: 7)
                        .opacity(0.3 + 0.7 * (sin(t * 5 - Double(i) * 0.8) + 1) / 2)
                }
            }
            .frame(height: 22)
        }
    }
}
