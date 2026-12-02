import SwiftUI

struct MDBlock: Identifiable {
    enum Kind { case text, heading(Int), code }
    let id: Int
    let kind: Kind
    let text: String
    var lang: String = ""
}

enum MD {
    static func parse(_ s: String) -> [MDBlock] {
        var blocks: [MDBlock] = []
        var para: [String] = []
        var code: [String] = []
        var lang = ""
        var inCode = false

        func flush() {
            if !para.isEmpty {
                blocks.append(MDBlock(id: blocks.count, kind: .text, text: para.joined(separator: "\n")))
                para = []
            }
        }
        for line in s.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                if inCode {
                    blocks.append(MDBlock(id: blocks.count, kind: .code, text: code.joined(separator: "\n"), lang: lang))
                    code = []; inCode = false
                } else {
                    flush(); inCode = true
                    lang = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
                continue
            }
            if inCode { code.append(line); continue }
            if t.isEmpty { flush(); continue }
            if t.hasPrefix("#") {
                let level = t.prefix(while: { $0 == "#" }).count
                let rest = t.dropFirst(level)
                if level <= 6, rest.first == " " {
                    flush()
                    blocks.append(MDBlock(id: blocks.count, kind: .heading(level), text: rest.trimmingCharacters(in: .whitespaces)))
                    continue
                }
            }
            if t.hasPrefix("- ") || t.hasPrefix("* ") {
                let indent = String(line.prefix(while: { $0 == " " }))
                para.append(indent + "•  " + t.dropFirst(2))
            } else {
                para.append(line)
            }
        }
        if inCode { blocks.append(MDBlock(id: blocks.count, kind: .code, text: code.joined(separator: "\n"), lang: lang)) }
        flush()
        return blocks
    }

    static func inline(_ s: String) -> AttributedString {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: s, options: opts)) ?? AttributedString(s)
    }
}

struct MarkdownView: View {
    @Environment(AppStore.self) private var store
    let text: String

    var body: some View {
        if !store.prefs.renderMarkdown {
            Text(text).font(.system(size: store.prefs.fontSize)).foregroundStyle(Theme.text)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        } else { rendered }
    }

    private var rendered: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(MD.parse(text)) { b in
                switch b.kind {
                case .text:
                    Text(MD.inline(b.text))
                        .font(.system(size: store.prefs.fontSize))
                        .lineSpacing(5)
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .heading(let level):
                    Text(MD.inline(b.text))
                        .font(.system(size: level == 1 ? 24 : level == 2 ? 21 : 18, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .padding(.top, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .code:
                    CodeBlockView(code: b.text, lang: b.lang)
                }
            }
        }
    }
}

struct CodeBlockView: View {
    let code: String
    let lang: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(lang.isEmpty ? "代码" : lang)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    haptic()
                    withAnimation { copied = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { withAnimation { copied = false } }
                } label: {
                    Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 6)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.bottom, 12)
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.secondary.opacity(0.18), lineWidth: 0.5))
    }
}
