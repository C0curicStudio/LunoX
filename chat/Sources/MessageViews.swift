import SwiftUI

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

/// 思考过程（折叠）
struct ReasoningView: View {
    let text: String
    let streaming: Bool
    @State private var open = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(Theme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        } label: {
            HStack(spacing: 6) {
                SparkLogo(size: 18, spinning: streaming, color: Theme.secondary)
                Text(streaming ? "正在思考…" : "思考过程")
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.secondary)
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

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

struct MessageRow: View {
    @Environment(AppStore.self) private var store
    let message: ChatMessage
    let isLast: Bool
    private let speaker = Speaker.shared

    var body: some View {
        if message.role == .user { userRow } else { assistantRow }
    }

    private var userRow: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !message.attachments.isEmpty {
                HStack(spacing: 6) {
                    ForEach(message.attachments) { AttachmentChip(att: $0, size: 110) }
                }
            }
            if !message.text.isEmpty {
                Text(message.text)
                    .font(.system(size: store.prefs.fontSize))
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
    }

    private var assistantRow: some View {
        let split = ThinkSplit.split(message.text)
        let think = message.reasoning.isEmpty ? split.think : message.reasoning
        let body = store.applyRegex(split.body, user: false)
        let streamingThis = isLast && store.isStreaming
        return VStack(alignment: .leading, spacing: 10) {
            if !think.isEmpty { ReasoningView(text: think, streaming: streamingThis && body.isEmpty) }
            ForEach(message.toolCalls) { ToolCallCard(call: $0) }
            if body.isEmpty && message.toolCalls.isEmpty && message.attachments.isEmpty && think.isEmpty {
                if store.searching && isLast {
                    Label("正在联网搜索…", systemImage: "globe")
                        .font(.system(size: 15)).foregroundStyle(Theme.secondary).symbolEffect(.pulse)
                } else {
                    TypingDots()
                }
            } else if !body.isEmpty {
                MarkdownView(text: body)
            }
            if !message.attachments.isEmpty {
                HStack(spacing: 8) {
                    ForEach(message.attachments) { AttachmentChip(att: $0, size: 240) }
                }
            }
            if !message.sources.isEmpty { SourcesView(sources: message.sources) }
            if !message.translation.isEmpty {
                Text(message.translation)
                    .font(.system(size: 15)).foregroundStyle(Theme.secondary)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .textSelection(.enabled)
            }
            if store.prefs.showInfo, !message.info.isEmpty, !streamingThis {
                Text(message.info).font(.system(size: 12)).foregroundStyle(Theme.secondary)
            }
            if !streamingThis && !(body.isEmpty && message.toolCalls.isEmpty && message.attachments.isEmpty) { actions(body) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func actions(_ body: String) -> some View {
        HStack(spacing: 18) {
            if !message.versions.isEmpty {
                HStack(spacing: 6) {
                    Button { store.rotateVersion(message.id, forward: false) } label: { Image(systemName: "chevron.left") }
                    Text("\(message.versions.count + 1) 个版本").font(.system(size: 12))
                    Button { store.rotateVersion(message.id, forward: true) } label: { Image(systemName: "chevron.right") }
                }
            }
            Button { UIPasteboard.general.string = body; haptic() } label: { Image(systemName: "doc.on.doc") }
            Button { haptic(); speaker.toggle(id: message.id, text: body, cloud: store.cloudTTS) } label: {
                Image(systemName: speaker.speakingID == message.id ? "stop.circle" : "speaker.wave.2")
            }
            Button { haptic(); store.translate(message.id) } label: {
                if store.translatingID == message.id { ProgressView().controlSize(.small) } else { Image(systemName: "character.bubble") }
            }
            if isLast {
                Button { haptic(); store.regenerate() } label: { Image(systemName: "arrow.clockwise") }
            }
        }
        .font(.system(size: 15))
        .foregroundStyle(Theme.secondary)
        .buttonStyle(.plain)
    }
}
