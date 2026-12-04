import SwiftUI

struct MDBlock: Identifiable {
    enum Kind { case text, heading(Int), code, quote, rule, table, image, list }
    let id: Int
    let kind: Kind
    let text: String
    var lang: String = ""
    var rows: [[String]] = []
}

enum MD {
    private final class Box { let blocks: [MDBlock]; init(_ b: [MDBlock]) { blocks = b } }
    private static let cache: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.countLimit = 160; return c }()

    /// 解析并缓存：流式输出时前面已经完成的段落不用重复解析。
    static func parse(_ s: String) -> [MDBlock] {
        if let c = cache.object(forKey: s as NSString) { return c.blocks }
        let b = parseRaw(s)
        cache.setObject(Box(b), forKey: s as NSString)
        return b
    }

    /// 列表行：无序 / 有序 / 任务列表，按缩进算层级。
    private static func listItem(_ line: String) -> (level: Int, marker: String, text: String)? {
        let spaces = line.prefix(while: { $0 == " " || $0 == "\t" }).count
        let t = line.trimmingCharacters(in: .whitespaces)
        var marker = ""
        var rest = ""
        if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("+ ") {
            marker = "•"; rest = String(t.dropFirst(2))
        } else if let r = t.range(of: "^[0-9]{1,3}[.)] ", options: .regularExpression) {
            marker = String(t[t.startIndex..<r.upperBound]).trimmingCharacters(in: .whitespaces)
            rest = String(t[r.upperBound...])
        } else {
            return nil
        }
        if rest.hasPrefix("[ ] ") { marker = "☐"; rest = String(rest.dropFirst(4)) }
        else if rest.hasPrefix("[x] ") || rest.hasPrefix("[X] ") { marker = "☑"; rest = String(rest.dropFirst(4)) }
        return (spaces / 2, marker, rest)
    }

    static func parseUncached(_ s: String) -> [MDBlock] { parseRaw(s) }

    private static func cells(_ line: String) -> [String] {
        var parts = line.trimmingCharacters(in: .whitespaces).split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.first == "" { parts.removeFirst() }
        if parts.last == "" { parts.removeLast() }
        return parts
    }

    private static func isSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.contains("|") else { return false }
        return t.allSatisfy { "|-: ".contains($0) }
    }

    private static let imgMD = try? NSRegularExpression(pattern: "!\\[[^\\]]*\\]\\(\\s*<?([^)\\s>]+)>?(?:\\s+(?:\"[^\"]*\"|'[^']*'))?\\s*\\)")
    private static let imgWrap = try? NSRegularExpression(pattern: "\\[(!\\[[^\\]]*\\]\\([^)]*\\))\\]\\([^)]*\\)")
    private static let imgTag = try? NSRegularExpression(pattern: "<img\\b[^>]*?\\bsrc=[\"']([^\"']+)[\"'][^>]*>", options: [.caseInsensitive])
    private static let imgBare = try? NSRegularExpression(pattern: "^https?://\\S+\\.(?:png|jpe?g|gif|webp|svg|bmp)(?:\\?\\S*)?$", options: [.caseInsensitive])

    /// 模型常把图片写在句子中间、列表里、带标题、套链接、或写成 <img>、裸链接：统一拆成独占一行的 ![](url)，由下面按块渲染。
    private static func expandImages(_ lines: [String]) -> [String] {
        var out: [String] = []
        var fence = false
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") { fence.toggle(); out.append(line); continue }
            if fence || (!t.contains("![") && !t.lowercased().contains("<img") && imgBare?.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) == nil) { out.append(line); continue }
            var cur = line
            if let w = imgWrap { cur = w.stringByReplacingMatches(in: cur, range: NSRange(cur.startIndex..., in: cur), withTemplate: "$1") }
            if imgBare?.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { out += ["", "![](\(t))", ""]; continue }
            var hits: [(NSRange, String)] = []
            let ns = cur as NSString, full = NSRange(location: 0, length: ns.length)
            for re in [imgMD, imgTag] {
                for m in re?.matches(in: cur, range: full) ?? [] where m.numberOfRanges > 1 { hits.append((m.range, ns.substring(with: m.range(at: 1)))) }
            }
            if hits.isEmpty { out.append(line); continue }
            hits.sort { $0.0.location < $1.0.location }
            var pos = 0
            func text(_ r: NSRange) {
                let x = ns.substring(with: r).trimmingCharacters(in: .whitespaces)
                if !x.isEmpty, !["-", "*", "+", ">", "•"].contains(x) { out.append(x) }
            }
            for (r, u) in hits where r.location >= pos {
                text(NSRange(location: pos, length: r.location - pos))
                let url = u.hasPrefix("//") ? "https:" + u : u
                out += ["", "![](\(url))", ""]
                pos = r.location + r.length
            }
            text(NSRange(location: pos, length: ns.length - pos))
        }
        return out
    }

    private static func parseRaw(_ s: String) -> [MDBlock] {
        var blocks: [MDBlock] = []
        var para: [String] = []
        let lines = expandImages(s.components(separatedBy: "\n"))
        var i = 0

        func flush() {
            if !para.isEmpty {
                blocks.append(MDBlock(id: blocks.count, kind: .text, text: para.joined(separator: "\n")))
                para = []
            }
        }
        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                flush()
                let lang = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { code.append(lines[i]); i += 1 }
                blocks.append(MDBlock(id: blocks.count, kind: .code, text: code.joined(separator: "\n"), lang: lang))
                i += 1
                continue
            }
            if t.isEmpty { flush(); i += 1; continue }
            if t.hasPrefix("#") {
                let level = t.prefix(while: { $0 == "#" }).count
                let rest = t.dropFirst(level)
                if level <= 6, rest.first == " " {
                    flush()
                    blocks.append(MDBlock(id: blocks.count, kind: .heading(level), text: rest.trimmingCharacters(in: .whitespaces)))
                    i += 1; continue
                }
            }
            if t.count >= 3, t.allSatisfy({ $0 == "-" }) || t.allSatisfy({ $0 == "*" }) || t.allSatisfy({ $0 == "_" }) {
                flush(); blocks.append(MDBlock(id: blocks.count, kind: .rule, text: "")); i += 1; continue
            }
            if t.hasPrefix(">") {
                flush()
                var q: [String] = []
                while i < lines.count {
                    let l = lines[i].trimmingCharacters(in: .whitespaces)
                    guard l.hasPrefix(">") else { break }
                    q.append(String(l.dropFirst()).trimmingCharacters(in: .whitespaces)); i += 1
                }
                blocks.append(MDBlock(id: blocks.count, kind: .quote, text: q.joined(separator: "\n")))
                continue
            }
            if t.hasPrefix("|"), i + 1 < lines.count, isSeparator(lines[i + 1]) {
                flush()
                var rows = [cells(t)]
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") { rows.append(cells(lines[i])); i += 1 }
                let n = rows.map { $0.count }.max() ?? 0
                rows = rows.map { $0 + Array(repeating: "", count: n - $0.count) }
                blocks.append(MDBlock(id: blocks.count, kind: .table, text: "", rows: rows))
                continue
            }
            if t.hasPrefix("!["), t.hasSuffix(")"), let r = t.range(of: "](") {
                let url = String(t[r.upperBound...].dropLast())
                if url.hasPrefix("http") { flush(); blocks.append(MDBlock(id: blocks.count, kind: .image, text: url)); i += 1; continue }
            }
            if listItem(line) != nil {
                flush()
                var items: [[String]] = []
                while i < lines.count, let it = listItem(lines[i]) {
                    items.append([it.marker, it.text, String(it.level)])
                    i += 1
                }
                blocks.append(MDBlock(id: blocks.count, kind: .list, text: "", rows: items))
                continue
            }
            para.append(line)
            i += 1
        }
        flush()
        return blocks
    }

    static func inline(_ s: String) -> AttributedString {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var out = try? AttributedString(markdown: s.contains("[[") ? Entity.link(s) : s, options: opts) else { return AttributedString(s) }
        var ents: [Range<AttributedString.Index>] = [], links: [Range<AttributedString.Index>] = []
        for run in out.runs {
            if let u = run.link { if u.scheme == Entity.scheme { ents.append(run.range) } else { links.append(run.range) } }
        }
        for r in ents { out[r].swiftUI.underlineStyle = Text.LineStyle(pattern: .dot, color: nil) }
        for r in links { out[r].swiftUI.underlineStyle = Text.LineStyle.single }
        // 行内代码：等宽 + 浅底色（ChatGPT 风格）
        var ranges: [Range<AttributedString.Index>] = []
        for run in out.runs {
            if let i = run.inlinePresentationIntent, i.contains(.code) { ranges.append(run.range) }
        }
        for r in ranges {
            out[r].font = .system(size: 14, design: .monospaced)
            out[r].backgroundColor = Color.gray.opacity(0.22)
        }
        return out
    }
}

struct MarkdownView: View {
    @Environment(AppStore.self) private var store
    let text: String
    /// 正在流式输出：关闭文字选择（选择状态会让每次刷新都重排）、不写解析缓存
    var live = false

    var body: some View {
        if !store.prefs.renderMarkdown {
            Text(text).font(.system(size: store.prefs.fontSize)).foregroundStyle(Theme.text)
                .modifier(SelectIf(on: !live)).frame(maxWidth: .infinity, alignment: .leading)
        } else { rendered }
    }

    private var rendered: some View {
        content
            .tint(Theme.selection)
            .environment(\.openURL, OpenURLAction { url in
                if url.scheme == Entity.scheme, let n = Entity.name(url) {
                    Haptic.tap()
                    store.entity = EntityRef(name: n, context: Entity.context(in: text, name: n))
                    return .handled
                }
                if ["http", "https"].contains(url.scheme ?? "") {
                    store.browserStore?.open(url.absoluteString, newTab: true)
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.88)) { store.showBrowser = true }
                    return .handled
                }
                return .systemAction
            })
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(live ? MD.parseUncached(text) : MD.parse(text)) { b in
                switch b.kind {
                case .text:
                    Text(MD.inline(b.text))
                        .font(.system(size: store.prefs.fontSize))
                        .lineSpacing(5)
                        .foregroundStyle(Theme.text)
                        .modifier(SelectIf(on: !live))
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .heading(let level):
                    Text(MD.inline(b.text))
                        .font(.system(size: level == 1 ? 24 : level == 2 ? 21 : 18, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .padding(.top, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .list:
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(Array(b.rows.enumerated()), id: \.offset) { _, r in
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text(r[0]).font(.system(size: r[0] == "•" ? store.prefs.fontSize + 3 : store.prefs.fontSize, weight: r[0] == "•" ? .bold : .regular))
                                    .foregroundStyle(r[0] == "•" ? Theme.text.opacity(0.55) : Theme.secondary)
                                    .frame(minWidth: 16, alignment: .trailing)
                                Text(MD.inline(r[1])).font(.system(size: store.prefs.fontSize)).lineSpacing(5)
                                    .foregroundStyle(Theme.text)
                                    .modifier(SelectIf(on: !live))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.leading, CGFloat(Int(r[2]) ?? 0) * 20)
                        }
                    }
                case .code:
                    if b.lang.lowercased() == "canvas" {
                        if live {
                            Label("正在生成画板…", systemImage: "square.on.square.dashed").font(.system(size: 14)).foregroundStyle(Theme.secondary)
                                .frame(maxWidth: .infinity, minHeight: 90)
                                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        } else { CanvasBlock(html: b.text) }
                    } else {
                        CodeBlockView(code: b.text, lang: b.lang)
                    }
                case .quote:
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 2).fill(Theme.accent.opacity(0.5)).frame(width: 3)
                        Text(MD.inline(b.text)).font(.system(size: store.prefs.fontSize - 1)).lineSpacing(4)
                            .foregroundStyle(Theme.secondary).modifier(SelectIf(on: !live))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.fixedSize(horizontal: false, vertical: true)
                case .rule:
                    Rectangle().fill(Theme.hairline).frame(height: 1).padding(.vertical, 4)
                case .table:
                    MDTable(rows: b.rows)
                case .image:
                    AsyncImage(url: URL(string: b.text)) { ph in
                        if let img = ph.image { img.resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)) }
                        else if ph.error != nil { Label("图片加载失败", systemImage: "photo").font(.footnote).foregroundStyle(Theme.secondary) }
                        else { ProgressView().frame(maxWidth: .infinity, minHeight: 80) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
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
                    Haptic.success()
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

struct MDTable: View {
    let rows: [[String]]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { ri, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(MD.inline(cell))
                                .font(.system(size: 14, weight: ri == 0 ? .semibold : .regular))
                                .foregroundStyle(Theme.text)
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                .frame(minWidth: 72, alignment: .leading)
                                .background(ri == 0 ? Theme.userBubble.opacity(0.6) : Color.clear)
                                .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
                        }
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
    }
}


struct SelectIf: ViewModifier {
    let on: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if on { content.textSelection(.enabled) } else { content }
    }
}
