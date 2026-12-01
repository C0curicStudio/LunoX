import SwiftUI

struct ChatView: View {
    @Environment(AppStore.self) private var store
    let openSidebar: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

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
    }

    // MARK: 空状态

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkle")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(Theme.accent)
                .symbolEffect(.pulse)
            Text("今天想聊点什么？")
                .font(.system(size: 30, weight: .regular, design: .serif))
                .foregroundStyle(Theme.text)
            if store.providers.isEmpty {
                Button("添加服务商") { store.showSettings = true }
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
            if store.providers.isEmpty {
                Button("添加服务商…") { store.showSettings = true }
            }
            ForEach(store.providers) { p in
                Section(p.name) {
                    ForEach(p.models, id: \.self) { m in
                        Button {
                            store.select(p, m)
                        } label: {
                            if store.provider?.id == p.id && store.effectiveModel == m {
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
                Text(store.effectiveModel ?? "选择模型")
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14).frame(height: 42)
            .glass(Capsule(), interactive: true)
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
            HStack(alignment: .bottom, spacing: 8) {
                TextField("给 LunoChat 发消息", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .foregroundStyle(Theme.text)
                    .padding(.leading, 8).padding(.vertical, 9)
                Button {
                    if store.isStreaming {
                        haptic(); store.stop()
                    } else if canSend {
                        haptic(.medium)
                        let t = text; text = ""
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { store.send(t) }
                    }
                } label: {
                    Image(systemName: store.isStreaming ? "stop.fill" : "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background((canSend || store.isStreaming) ? Theme.accent : Theme.secondary.opacity(0.35), in: Circle())
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .disabled(!canSend && !store.isStreaming)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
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

struct MessageRow: View {
    @Environment(AppStore.self) private var store
    let message: ChatMessage
    let isLast: Bool

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 48)
                Text(message.text)
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if message.text.isEmpty {
                    TypingDots()
                } else {
                    MarkdownView(text: message.text)
                }
                if isLast && !store.isStreaming && !message.text.isEmpty {
                    HStack(spacing: 18) {
                        Button { UIPasteboard.general.string = message.text; haptic() } label: {
                            Image(systemName: "doc.on.doc")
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
                        .fill(Theme.accent)
                        .frame(width: 7, height: 7)
                        .opacity(0.3 + 0.7 * (sin(t * 5 - Double(i) * 0.8) + 1) / 2)
                }
            }
            .frame(height: 22)
        }
    }
}
