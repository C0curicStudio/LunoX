import SwiftUI

/// 浏览器里的 AI 面板：和聊天共用同一段对话，页面始终可见、可被 agent 操作。
struct AIPanelSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(BrowserStore.self) private var browser
    let initialPrompt: String?
    var transparent = false
    @State private var text = ""
    @State private var started = false
    @FocusState private var focused: Bool

    private let chips = ["总结本页", "翻译本页", "提取要点", "帮我操作这个网页"]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(browser.current?.title.isEmpty == false ? browser.current!.title : "网页助手")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer()
                Button { store.newChat() } label: { Image(systemName: "square.and.pencil") }
            }
            .foregroundStyle(Theme.secondary).padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 8)

            if let c = store.current, !c.messages.filter({ !$0.hidden }).isEmpty {
                MessageList(conv: c).id(c.id)
            } else {
                VStack(spacing: 12) {
                    Spacer(minLength: 0)
                    SparkLogo(size: 40, spinning: store.isStreaming)
                    Text("要我帮你看什么、做什么？").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.text)
                    FlowChips(items: chips) { send(prompt(for: $0)) }
                    Spacer(minLength: 0)
                }.padding(.horizontal, 18)
            }

            HStack(spacing: 8) {
                TextField("让 AI 看着网页帮你做…", text: $text, axis: .vertical).lineLimit(1...4).focused($focused)
                    .foregroundStyle(Theme.text).padding(.leading, 6)
                Button {
                    if store.isStreaming { store.stop() } else { send(text); text = "" }
                } label: {
                    Image(systemName: store.isStreaming ? "stop.fill" : "arrow.up")
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.onAccent)
                        .frame(width: 34, height: 34).background(Theme.accent, in: Circle())
                }.buttonStyle(.plain).disabled(!store.isStreaming && text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(8).glass(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .background(transparent ? Color.clear : Theme.bg)
        .onAppear {
            guard !started else { return }
            started = true
            if let p = initialPrompt, !p.isEmpty { send(p) }
        }
    }

    private func prompt(for chip: String) -> String {
        switch chip {
        case "总结本页": return "请总结当前网页的要点。"
        case "翻译本页": return "请把当前网页的主要内容翻译成中文，保留结构。"
        case "提取要点": return "请提取当前网页里最重要的信息，用要点列出。"
        default: return "请先读取当前网页，然后告诉我你能帮我在这个页面上做哪些操作。"
        }
    }

    private func send(_ t: String) {
        store.toolsEnabled = true
        store.send(t)
    }
}

struct FlowChips: View {
    let items: [String]
    let tap: (String) -> Void
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
            ForEach(items, id: \.self) { i in
                Button { tap(i) } label: {
                    Text(i).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity).padding(.vertical, 10).background(Theme.userBubble, in: Capsule())
                }.buttonStyle(.plain)
            }
        }
    }
}
