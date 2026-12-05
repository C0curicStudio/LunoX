import SwiftUI
import UIKit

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

/// 可点开大图的附件。
struct TappableChip: View {
    let att: Attachment
    let size: CGFloat
    @State private var viewer: ViewerItem?

    var body: some View {
        AttachmentChip(att: att, size: size)
            .onTapGesture {
                guard att.kind == .image, let img = Attachments.uiImage(att) else { return }
                Haptic.tap(); viewer = ViewerItem(image: img)
            }
            .fullScreenCover(item: $viewer) { ImageViewer(image: $0.image) }
    }
}

// MARK: 引用来源

struct SourcesChip: View {
    let sources: [Source]
    @State private var open = false

    private var label: String {
        let h = URL(string: sources[0].url)?.host() ?? sources[0].title
        let host = h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
        return sources.count > 1 ? "\(host) +\(sources.count - 1)" : host
    }

    var body: some View {
        Button { Haptic.tap(); open = true } label: {
            HStack(spacing: 8) {
                HStack(spacing: -6) {
                    ForEach(Array(sources.prefix(3).enumerated()), id: \.offset) { _, s in
                        SiteLogo(domain: SiteLogo.domain(of: s.url), size: 18)
                    }
                }
                Text(label).lineLimit(1)
            }
            .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.secondary)
            .padding(.horizontal, 10).frame(height: 30)
            .background(Theme.userBubble, in: Capsule())
        }
        .buttonStyle(PressStyle(scale: 0.95))
        .sheet(isPresented: $open) { SourcesSheet(sources: sources) }
    }
}

struct SourcesSheet: View {
    let sources: [Source]
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(Array(sources.enumerated()), id: \.element.id) { i, s in
                        SourceRow(index: i + 1, source: s) {
                            Haptic.tap()
                            dismiss()
                            store.browserStore?.open(s.url, newTab: true)
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.88)) { store.showBrowser = true }
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.bg)
            .navigationTitle("引用来源 \(sources.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct SourceRow: View {
    let index: Int
    let source: Source
    let action: () -> Void

    private var host: String { URL(string: source.url)?.host() ?? source.url }
    private var title: String { source.title.isEmpty ? source.url : source.title }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    SiteLogo(domain: SiteLogo.domain(of: source.url), size: 30)
                    Text(String(index)).font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.onAccent)
                        .frame(minWidth: 14, minHeight: 14).background(Theme.accent, in: Circle()).offset(x: 4, y: 4)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text).lineLimit(2)
                    Text(host).font(.system(size: 12)).foregroundStyle(Theme.accent).lineLimit(1)
                    if !source.snippet.isEmpty {
                        Text(source.snippet).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(3)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .contextMenu {
            if let u = URL(string: source.url) { Link(destination: u) { Label("用 Safari 打开", systemImage: "safari") } }
            Button { UIPasteboard.general.string = source.url } label: { Label("复制链接", systemImage: "doc.on.doc") }
        }
    }
}

// MARK: 大图查看

struct ViewerItem: Identifiable { let id = UUID(); let image: UIImage }

struct ImageViewer: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var base: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var last: CGSize = .zero
    @State private var dragY: CGFloat = 0
    @State private var saved = false

    var body: some View {
        ZStack {
            Color.black.opacity(1 - min(0.7, abs(dragY) / 400)).ignoresSafeArea()
            Image(uiImage: image).resizable().scaledToFit()
                .scaleEffect(scale)
                .offset(x: offset.width, y: offset.height + dragY)
                .gesture(
                    MagnifyGesture()
                        .onChanged { scale = min(6, max(0.8, base * $0.magnification)) }
                        .onEnded { _ in
                            base = max(1, scale)
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                if scale < 1.05 { scale = 1; base = 1; offset = .zero; last = .zero } else { scale = base }
                            }
                        }
                )
                .simultaneousGesture(
                    DragGesture()
                        .onChanged { v in
                            if scale > 1.02 { offset = CGSize(width: last.width + v.translation.width, height: last.height + v.translation.height) }
                            else { dragY = v.translation.height }
                        }
                        .onEnded { v in
                            if scale > 1.02 { last = offset }
                            else if abs(v.translation.height) > 130 { Haptic.tap(); dismiss() }
                            else { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { dragY = 0 } }
                        }
                )
                .onTapGesture(count: 2) {
                    Haptic.select()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                        if scale > 1.05 { scale = 1; base = 1; offset = .zero; last = .zero } else { scale = 2.5; base = 2.5 }
                    }
                }
        }
        .overlay(alignment: .top) {
            HStack(spacing: 14) {
                Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)) }
                Spacer()
                Button {
                    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                    Haptic.success(); withAnimation { saved = true }
                } label: { Image(systemName: saved ? "checkmark" : "square.and.arrow.down").font(.system(size: 17)) }
                ShareLink(item: Image(uiImage: image), preview: SharePreview("图片", image: Image(uiImage: image))) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 17))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 20).padding(.top, 12)
            .opacity(dragY == 0 ? 1 : 0.2)
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: 选择文字 / 编辑

struct SelectableText: UIViewRepresentable {
    let text: String
    var onQuote: (String) -> Void = { _ in }
    var onAsk: (String) -> Void = { _ in }

    func makeCoordinator() -> Coord { Coord() }

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false; v.isSelectable = true; v.backgroundColor = .clear
        v.font = .systemFont(ofSize: 17); v.textColor = .label
        v.tintColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.56, alpha: 1) : UIColor(white: 0.30, alpha: 1) }
        v.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 24, right: 12)
        v.text = text
        v.delegate = context.coordinator
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        context.coordinator.onQuote = onQuote; context.coordinator.onAsk = onAsk
    }

    final class Coord: NSObject, UITextViewDelegate {
        var onQuote: (String) -> Void = { _ in }
        var onAsk: (String) -> Void = { _ in }

        func textView(_ tv: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard range.length > 0, let r = Range(range, in: tv.text) else { return UIMenu(children: suggestedActions) }
            let sel = String(tv.text[r])
            let quote = UIAction(title: "引用", image: UIImage(systemName: "quote.opening")) { [weak self] _ in self?.onQuote(sel) }
            let ask = UIAction(title: "快捷提问", image: UIImage(systemName: "bubble.left.and.text.bubble.right")) { [weak self] _ in self?.onAsk(sel) }
            return UIMenu(children: [quote, ask] + suggestedActions)
        }
    }
}

struct SelectTextSheet: View {
    @Environment(AppStore.self) private var store
    let text: String
    @Environment(\.dismiss) private var dismiss
    @State private var ask: AskRef?

    var body: some View {
        NavigationStack {
            SelectableText(text: text,
                           onQuote: { s in withAnimation(.snappy) { store.quote = s }; Haptic.success(); dismiss() },
                           onAsk: { s in ask = AskRef(text: s) })
                .background(Theme.bg)
                .navigationTitle("选择文字")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("复制全部") { UIPasteboard.general.string = text; Haptic.tap() } }
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sheet(item: $ask) { QuickAskSheet(selection: $0.text) }
    }
}

struct EditTextSheet: View {
    @State var text: String
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .font(.system(size: 16))
                .padding(12)
                .background(Theme.bg)
                .navigationTitle("编辑")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("保存") { onSave(text); Haptic.success(); dismiss() }.fontWeight(.semibold) }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: 思考标签

enum ThinkSplit {
    /// 把 <think>…</think> 拆成 (思考, 正文)，兼容未闭合的流式状态。
    static func split(_ s: String) -> (think: String, body: String) {
        guard let open = s.range(of: "<think>") else { return ("", s) }
        let before = String(s[..<open.lowerBound])
        let rest = s[open.upperBound...]
        if let close = rest.range(of: "</think>") {
            return (String(rest[..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines),
                    before + String(rest[close.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (String(rest).trimmingCharacters(in: .whitespacesAndNewlines), before)
    }
}

// MARK: 对话列表

private enum Row: Identifiable {
    case user(ChatMessage)
    case assistant([ChatMessage])
    case divider(ChatMessage)

    var id: UUID {
        switch self {
        case .user(let m), .divider(let m): return m.id
        case .assistant(let g): return g[0].id
        }
    }
}

struct MessageList: View {
    @Environment(AppStore.self) private var store
    let conv: Conversation
    /// 小窗口（浏览器里的 AI 面板）用更紧凑的边距
    var compact = false
    @State private var atBottom = true
    /// 是否跟随最新内容：用户向上滑动后停止自动滚动，回到底部或点“↓”再恢复
    @State private var follow = true
    /// 只渲染最近的这些行：长对话全部铺开会让估算高度错位（出现整屏空白），更早的按需展开
    @State private var window = 30

    private var rows: [Row] {
        var out: [Row] = []
        for m in conv.messages where !m.hidden {
            switch m.role {
            case .user: out.append(.user(m))
            case .system: out.append(.divider(m))
            case .assistant:
                if m.speaker.hasPrefix("§") { out.append(.divider(m)) }
                else if case .assistant(var g)? = out.last, g[0].speaker == m.speaker { g.append(m); out[out.count - 1] = .assistant(g) } else { out.append(.assistant([m])) }
            }
        }
        return out
    }

    /// 流式更新时用来判断“有新内容”的指纹。
    private var tick: Int {
        guard let m = conv.messages.last else { return 0 }
        return m.text.count &+ m.reasoning.count &+ m.toolCalls.count &* 997 &+ (m.toolCalls.last?.result?.count ?? 0) &+ conv.messages.count &* 31
    }

    private func rowHas(_ r: Row, _ id: UUID) -> Bool {
        switch r {
        case .user(let m), .divider(let m): return m.id == id
        case .assistant(let g): return g.contains { $0.id == id }
        }
    }

    /// 滚到底。LazyVStack 里高度是估算的，一次滚动常常停在半路，所以隔一会儿没到底就再滚一次。
    private func toBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        let go = { proxy.scrollTo("bottom", anchor: .bottom) }
        if animated { withAnimation(.easeOut(duration: 0.28), go) } else { go() }
        for d in [0.12, 0.35, 0.75] {
            DispatchQueue.main.asyncAfter(deadline: .now() + d) { if !atBottom { go() } }
        }
    }

    var body: some View {
        let all = rows
        let rs = Array(all.suffix(window))
        let hidden = all.count - rs.count
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 16 : 22) {
                    if hidden > 0 {
                        Button {
                            Haptic.tap()
                            let anchor = rs.first?.id
                            follow = false
                            window += 30
                            if let anchor { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { proxy.scrollTo(anchor, anchor: .top) } }
                        } label: {
                            Text("显示更早的 \(hidden) 条").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.secondary)
                                .padding(.horizontal, 14).frame(height: 32).background(Theme.surface, in: Capsule())
                        }.buttonStyle(.plain).frame(maxWidth: .infinity)
                    }
                    let firstAI = rs.first(where: { if case .assistant = $0 { return true } else { return false } })?.id
                    ForEach(rs) { r in
                        Group {
                            switch r {
                            case .user(let m): UserRow(message: m)
                            case .assistant(let g): TurnView(msgs: g, isLastTurn: r.id == rs.last?.id, showDisclaimer: r.id == firstAI)
                            case .divider(let m):
                                if m.speaker.hasPrefix("§") { CollabMarker(message: m, isLast: r.id == rs.last?.id) } else { ContextDivider(message: m) }
                            }
                        }
                        .id(r.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                        .onAppear { atBottom = true; follow = true }
                        .onDisappear { atBottom = false }
                }
                .frame(maxWidth: Theme.maxWidth)
                .padding(.horizontal, compact ? 14 : 18).padding(.top, 8).padding(.bottom, 14)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(GeometryReader { g in
                // 小窗口被拖动改变高度、键盘弹出收起时，跟随状态下保持贴底，不错位
                Color.clear.onChange(of: g.size.height) { _, _ in if follow { toBottom(proxy, animated: false) } }
            })
            .defaultScrollAnchor(.bottom)
            .simultaneousGesture(
                DragGesture(minimumDistance: 6).onChanged { v in
                    if v.translation.height > 6 { follow = false }
                }
            )
            .onChange(of: tick) { _, _ in
                if store.isStreaming, follow { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { if follow, !atBottom { toBottom(proxy, animated: false) } } }
            .onChange(of: conv.messages.count) { old, new in
                if new > old, conv.messages.last?.role == .user { follow = true; window = max(window, 30) }
                if new > old, follow, store.isStreaming || conv.messages.last?.role == .user { toBottom(proxy) }
            }
            .onChange(of: store.scrollTarget) { _, id in
                guard let id else { return }
                follow = false
                // 目标在被折叠的更早消息里：先展开到包含它
                let ri = all.firstIndex { rowHas($0, id) }
                if let ri, all.count - ri > window { window = all.count - ri + 4 }
                let rowID = ri.map { all[$0].id } ?? id
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(rowID, anchor: .top) }
                for d in [0.15, 0.45] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { proxy.scrollTo(rowID, anchor: .top) } }
                store.scrollTarget = nil
            }
            .overlay(alignment: .bottomTrailing) {
                if !atBottom {
                    Button {
                        Haptic.tap(); follow = true
                        toBottom(proxy)
                    } label: {
                        Image(systemName: "arrow.down").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                            .frame(width: 40, height: 40).glass(Circle(), interactive: true)
                            .shadow(color: .black.opacity(0.1), radius: 6, y: 2)
                            .frame(width: 52, height: 52).contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .padding(.trailing, 8).padding(.bottom, 2)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.25), value: atBottom)
        }
    }
}

struct ContextDivider: View {
    @Environment(AppStore.self) private var store
    let message: ChatMessage
    var body: some View {
        HStack(spacing: 10) {
            line
            Label(message.text == "zip" ? "上下文已压缩为摘要" : "上下文已清除", systemImage: message.text == "zip" ? "arrow.down.right.and.arrow.up.left" : "scissors").font(.system(size: 12)).foregroundStyle(Theme.secondary).fixedSize()
            line
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button(role: .destructive) { store.deleteOne(message.id) } label: { Label("移除分割线", systemImage: "trash") }
        }
    }
    private var line: some View { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
}

/// 思考中的小标志（Hugluno 弹簧线圈）。
struct TypingDots: View {
    var body: some View { ThinkingMark() }
}

// MARK: 用户消息

struct UserRow: View {
    @Environment(AppStore.self) private var store
    let message: ChatMessage
    @State private var expanded = false
    @State private var selecting = false

    private var long: Bool { message.text.count > 360 || message.text.split(separator: "\n").count > 9 }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !message.attachments.isEmpty {
                HStack(spacing: 6) {
                    ForEach(message.attachments) { TappableChip(att: $0, size: 110) }
                }
            }
            if !message.text.isEmpty {
                VStack(alignment: .trailing, spacing: 6) {
                    Text(message.text)
                        .font(.system(size: store.prefs.fontSize))
                        .foregroundStyle(Theme.text)
                        .lineLimit(long && !expanded ? 8 : nil)
                    if long {
                        Button {
                            Haptic.select()
                            withAnimation(.snappy(duration: 0.3)) { expanded.toggle() }
                        } label: {
                            Text(expanded ? "收起" : "展开").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accent)
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 48)
        .contextMenu {
            Button { UIPasteboard.general.string = message.text } label: { Label("复制", systemImage: "doc.on.doc") }
            Button { selecting = true } label: { Label("选择文字", systemImage: "selection.pin.in.out") }
            Button { store.edit(message.id) } label: { Label("编辑并重发", systemImage: "pencil") }
            Button { store.fork(from: message.id) } label: { Label("从这里分叉对话", systemImage: "arrow.triangle.branch") }
            Button(role: .destructive) { store.deleteFrom(message.id) } label: { Label("删除此条及之后", systemImage: "trash") }
        }
        .sheet(isPresented: $selecting) { SelectTextSheet(text: message.text).popup() }
    }
}

// MARK: 助手回复（步骤时间线 + 正文）

struct TurnView: View {
    @Environment(AppStore.self) private var store
    let msgs: [ChatMessage]
    let isLastTurn: Bool
    var showDisclaimer = false
    private let speaker = Speaker.shared
    @State private var sharing = false
    @State private var selecting = false
    @State private var editing = false

    private var streaming: Bool { isLastTurn && store.isStreaming }

    private var blocks: [TBlock] {
        var out: [TBlock] = []
        var cur: [TStep] = []
        func flush() { if !cur.isEmpty { out.append(.steps("s\(out.count)\(msgs[0].id)", cur)); cur = [] } }
        for (mi, m) in msgs.enumerated() {
            let split = ThinkSplit.split(m.text)
            let think = m.reasoning.isEmpty ? split.think : m.reasoning
            var body = store.applyRegex(split.body, user: false)
            if streaming, m.info.hasPrefix("§gen:") { body = "" }
            if !streaming, store.prefs.entityLinks, !store.voiceMode, !body.contains("[[") { body = Entity.annotate(body) }
            let live = streaming && mi == msgs.count - 1 && body.isEmpty && m.toolCalls.isEmpty && m.thinkSecs == 0
            if !think.isEmpty { cur.append(.think(id: m.id, text: think, secs: m.thinkSecs, live: live)) }
            if !body.isEmpty { flush(); out.append(.text("t\(m.id)", body)) }
            for tc in m.toolCalls {
                if tc.name == "canvas" {
                    if let h = (try? JSONSerialization.jsonObject(with: Data(tc.arguments.utf8)) as? [String: Any])?["html"] as? String, !h.isEmpty {
                        flush(); out.append(.text("v\(tc.id)", "```canvas\n" + h + "\n```"))
                    }
                } else if tc.name == "browser" {
                    if case .browse(var g)? = cur.last { g.append(tc); cur[cur.count - 1] = .browse(g) } else { cur.append(.browse([tc])) }
                } else { cur.append(.tool(tc)) }
            }
            if !m.attachments.isEmpty || !m.sources.isEmpty || !m.translation.isEmpty { flush(); out.append(.extras(m)) }
        }
        flush()
        return out
    }

    /// 用来复制 / 朗读 / 翻译的那条（最后一条有正文的）。
    private var target: ChatMessage {
        msgs.last(where: { !ThinkSplit.split($0.text).body.isEmpty }) ?? msgs[msgs.count - 1]
    }
    /// 模型自己调用联网搜索得到的来源（去重）
    private var toolSources: [Source] {
        var seen = Set<String>(); var out: [Source] = []
        for m in msgs { for tc in m.toolCalls where tc.name == "web_search" { out += Source.parse(tc.result ?? "") } }
        return out.filter { seen.insert($0.url).inserted }
    }
    private var targetBody: String { store.applyRegex(ThinkSplit.split(target.text).body, user: false) }

    private var waiting: Bool {
        guard streaming, let l = msgs.last else { return false }
        return l.text.isEmpty && l.reasoning.isEmpty && l.toolCalls.isEmpty && l.attachments.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !msgs[0].speaker.isEmpty { SpeakerHeader(name: msgs[0].speaker) }
            let bs = blocks
            let lastID = bs.last?.id
            ForEach(bs) { b in
                switch b {
                case .steps(_, let s): StepsCard(steps: s)
                case .text(_, let t): MarkdownView(text: t, live: streaming && b.id == lastID)
                case .extras(let m): extras(m)
                }
            }
            if streaming, let g = msgs.last, g.info.hasPrefix("§gen:"), g.attachments.isEmpty {
                let parts = g.info.dropFirst(5).split(separator: "|")
                GenPlaceholder(video: parts.first == "video", start: Date(timeIntervalSince1970: Double(parts.last ?? "") ?? Date().timeIntervalSince1970), note: g.text)
            } else if waiting {
                if store.searching { Label("正在联网搜索…", systemImage: "globe").font(.system(size: 15)).foregroundStyle(Theme.secondary).symbolEffect(.pulse) }
                else { TypingDots() }
            }
            if !streaming, !blocks.isEmpty {
                if !toolSources.isEmpty { SourcesChip(sources: toolSources) }
                let links = LinkFetcher.urls(in: targetBody)
                if !links.isEmpty { LinkCards(urls: links) }
                ForEach(LinkFetcher.modelURLs(in: targetBody), id: \.self) { Model3DCard(url: $0) }
                if store.prefs.showInfo, let info = msgs.last(where: { !$0.info.isEmpty && !$0.info.hasPrefix("§") })?.info {
                    Text(info).font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                }
                if !targetBody.isEmpty || !target.attachments.isEmpty { actions }
                if showDisclaimer, !targetBody.isEmpty {
                    Text("LunoX 是 AI，可能会出错。").font(.system(size: 12)).foregroundStyle(Theme.secondary.opacity(0.8)).padding(.top, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(streaming ? nil : .snappy(duration: 0.3), value: blocks.count)
        .sheet(isPresented: $selecting) { SelectTextSheet(text: targetBody).popup() }
        .sheet(isPresented: $sharing) { ShareCardSheet(text: targetBody, title: store.current?.title ?? "LunoX").popup() }
        .sheet(isPresented: $editing) { EditTextSheet(text: targetBody) { store.setText(target.id, $0) }.popup() }
    }

    @ViewBuilder
    private func extras(_ m: ChatMessage) -> some View {
        if !m.attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { ForEach(m.attachments.filter { $0.kind != .video }) { TappableChip(att: $0, size: 240) } }
            }
            ForEach(m.attachments.filter { $0.kind == .video }) { VideoCard(att: $0) }
        }
        if !m.sources.isEmpty { SourcesChip(sources: m.sources) }
        if !m.translation.isEmpty {
            Text(m.translation)
                .font(.system(size: 15)).foregroundStyle(Theme.secondary)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .textSelection(.enabled)
        }
    }

    private var actions: some View {
        HStack(spacing: 0) {
            if !target.versions.isEmpty {
                HStack(spacing: 6) {
                    Button { Haptic.select(); store.rotateVersion(target.id, forward: false) } label: { Image(systemName: "chevron.left") }
                    Text("\(target.versions.count + 1) 个版本").font(.system(size: 12))
                    Button { Haptic.select(); store.rotateVersion(target.id, forward: true) } label: { Image(systemName: "chevron.right") }
                }
            }
            Button { UIPasteboard.general.string = targetBody; Haptic.success() } label: { Image(systemName: "doc.on.doc") }
            Button { Haptic.tap(); speaker.toggle(id: target.id, text: targetBody, cloud: store.cloudTTS) } label: {
                Image(systemName: speaker.speakingID == target.id ? "stop.circle" : "speaker.wave.2")
                    .contentTransition(.symbolEffect(.replace))
            }
            Button { Haptic.tap(); sharing = true } label: { Image(systemName: "square.and.arrow.up") }
            if isLastTurn, msgs[0].speaker.isEmpty {
                Button { Haptic.confirm(); store.regenerate() } label: { Image(systemName: "arrow.clockwise") }
            }
            Menu {
                Button { selecting = true } label: { Label("选择文字", systemImage: "selection.pin.in.out") }
                Button { store.translate(target.id) } label: { Label(store.translatingID == target.id ? "翻译中…" : "翻译", systemImage: "character.bubble") }
                Button { editing = true } label: { Label("编辑", systemImage: "pencil") }
                Button { store.fork(from: target.id) } label: { Label("从这里分叉对话", systemImage: "arrow.triangle.branch") }
                if isLastTurn {
                    Button { store.clearContext() } label: { Label("清除上下文", systemImage: "scissors") }
                }
                Divider()
                Button(role: .destructive) { store.deleteOne(target.id) } label: { Label("删除此条", systemImage: "trash") }
            } label: { Image(systemName: "ellipsis").frame(minWidth: 40, minHeight: 36).contentShape(Rectangle()) }
        }
        .font(.system(size: 15))
        .foregroundStyle(Theme.secondary)
        .buttonStyle(IconBtnStyle())
        .padding(.leading, -10)
    }
}
