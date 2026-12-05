import SwiftUI

// 学习自动化：待办 / 错题 / 周小结 / 文件。数据都在服务器的 Hermes 资料库（/api/hermes/library）。

struct LibEntry: Identifiable, Hashable {
    var path: String
    var name: String
    var isDir: Bool
    var mtime: Date?
    var size: Int?
    var id: String { path }
}

extension HubClient {
    private static func q(_ p: String) -> String {
        var cs = CharacterSet.urlQueryAllowed
        cs.remove(charactersIn: "&+=#?")
        return p.addingPercentEncoding(withAllowedCharacters: cs) ?? p
    }

    /// 读文件；文件不存在返回 nil
    func readFile(_ path: String) async throws -> String? {
        let r = try await send("GET", "/api/hermes/library/file?path=" + Self.q(path))
        if r.status == 404 { return nil }
        guard (200..<300).contains(r.status) else {
            throw HubError("HTTP \(r.status)：" + String(String(decoding: r.data, as: UTF8.self).prefix(160)))
        }
        if let d = J.parse(r.data) as? [String: Any] {
            for k in ["text", "content", "data", "body"] { if let s = d[k] as? String { return s } }
            if d["error"] != nil { return nil }
        }
        return String(decoding: r.data, as: UTF8.self)
    }

    func writeFile(_ path: String, _ text: String) async throws {
        let body: [String: Any] = ["path": path, "text": text, "overwrite": true]
        _ = try await ok("PUT", "/api/hermes/library/file", body: body)
    }

    /// 目录树 → 扁平列表（文件和文件夹）
    func library() async throws -> [LibEntry] {
        let d = try await ok("GET", "/api/hermes/library")
        var out: [LibEntry] = []
        Self.walk(J.parse(d), prefix: "", into: &out)
        return out
    }

    private static func walk(_ node: Any?, prefix: String, into out: inout [LibEntry]) {
        if let arr = node as? [Any] {
            for x in arr {
                if let s = x as? String {
                    var p = s
                    while p.hasPrefix("/") { p.removeFirst() }
                    out.append(LibEntry(path: p, name: (p as NSString).lastPathComponent, isDir: p.hasSuffix("/"), mtime: nil, size: nil))
                } else {
                    walk(x, prefix: prefix, into: &out)
                }
            }
            return
        }
        guard let d = node as? [String: Any] else { return }
        var kids: Any?
        for k in ["children", "items", "entries", "files", "tree", "nodes", "root", "library"] {
            if let v = d[k] { kids = v; break }
        }
        let rawPath = J.pick(d, ["path", "rel", "relpath"])
        if let name = J.pick(d, ["name", "title"]) ?? rawPath.map({ ($0 as NSString).lastPathComponent }) {
            var path = rawPath ?? (prefix.isEmpty ? name : prefix + "/" + name)
            while path.hasPrefix("/") { path.removeFirst() }
            let t = (J.pick(d, ["type", "kind"]) ?? "").lowercased()
            let isDir = (d["dir"] as? Bool) ?? (kids != nil || ["dir", "directory", "folder"].contains(t))
            let md = J.date(d["mtime"] ?? d["modified"] ?? d["updated_at"] ?? d["updatedAt"])
            let size = (d["size"] as? NSNumber)?.intValue
            out.append(LibEntry(path: path, name: name, isDir: isDir, mtime: md, size: size))
            if let kids { walk(kids, prefix: path, into: &out) }
        } else if let kids {
            walk(kids, prefix: prefix, into: &out)
        } else {
            for (_, v) in d.sorted(by: { $0.key < $1.key }) where v is [Any] || v is [String: Any] {
                walk(v, prefix: prefix, into: &out)
            }
        }
    }
}

extension Array where Element == LibEntry {
    /// 路径里含 key（如 "学习笔记/错题/"）的文件
    func files(in key: String) -> [LibEntry] {
        filter { !$0.isDir && $0.path.contains(key) }
    }
}

// MARK: 小型 Markdown 显示

struct MDText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
                line(raw)
            }
        }
        .foregroundStyle(Theme.text)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func line(_ raw: String) -> some View {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.isEmpty {
            Color.clear.frame(height: 4)
        } else if t.hasPrefix("#") {
            Text(attr(String(t.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)))
                .font(.system(size: 17, weight: .semibold)).padding(.top, 4)
        } else if t.hasPrefix("- ") || t.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•")
                Text(attr(String(t.dropFirst(2))))
            }.font(.system(size: 15))
        } else {
            Text(attr(t)).font(.system(size: 15))
        }
    }

    private func attr(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s)) ?? AttributedString(s)
    }
}

// MARK: 容器

enum StudyKind: String, Identifiable, CaseIterable {
    case todo, mistakes, weekly, files, cron
    var id: String { rawValue }
    var title: String {
        switch self { case .todo: return "待办"; case .mistakes: return "错题"; case .weekly: return "周小结"; case .files: return "文件"; case .cron: return "定时" }
    }
    var subtitle: String {
        switch self {
        case .todo: return "作业与截止"; case .mistakes: return "薄弱点与错因"; case .weekly: return "本周回顾"
        case .files: return "60 天自动清理"; case .cron: return "早报、复习提醒"
        }
    }
    var icon: String {
        switch self {
        case .todo: return "checklist"; case .mistakes: return "exclamationmark.bubble.fill"; case .weekly: return "chart.bar.doc.horizontal.fill"
        case .files: return "folder.fill"; case .cron: return "alarm.fill"
        }
    }
    var color: Color {
        switch self {
        case .todo: return .orange; case .mistakes: return .pink; case .weekly: return .green; case .files: return .blue; case .cron: return .purple
        }
    }
    var tab: Int {
        switch self { case .todo, .cron: return 0; case .mistakes: return 1; case .weekly: return 2; case .files: return 3 }
    }
    /// 点“问助手”时预填到输入框的话
    var ask: String {
        switch self {
        case .todo: return "看看我的待办，帮我安排今天的学习顺序。"
        case .mistakes: return "根据我的错题和薄弱点，出几道练习题。"
        case .weekly: return "根据这份周小结，下周我该怎么调整？"
        case .files: return "帮我整理一下学习文件。"
        case .cron: return "帮我调整学习提醒的时间："
        }
    }
    /// 助手消息里提到哪类内容，就在气泡下面挂对应的卡片
    static func match(_ s: String) -> StudyKind? {
        if s.contains("周小结") { return .weekly }
        if s.contains("错题") || s.contains("薄弱") { return .mistakes }
        if s.contains("待办") || s.contains("作业") || s.contains("截止") { return .todo }
        if s.contains("群文件") || s.contains("文件整理") { return .files }
        return nil
    }
}

@MainActor @Observable
final class StudySummary {
    var line = ""
    var urgent = false
    func refresh(_ store: AppStore) async {
        guard let c = store.hubClient, let t = (try? await c.readFile("学习笔记/待办.md")) ?? nil else { return }
        let open = TodoParse.parse(t).filter { !$0.done }
        guard !open.isEmpty else { line = "没有待办"; urgent = false; return }
        urgent = open.contains { $0.urgent }
        line = "\(open.count) 项" + (urgent ? " · 有临近截止" : "")
    }
}

/// Lunos 聊天页顶部的彩色入口卡片：点开对应页面
struct StudyStrip: View {
    @Environment(AppStore.self) private var store
    let open: (StudyKind) -> Void
    @State private var sum = StudySummary()

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(StudyKind.allCases) { k in
                    Button { Haptic.tap(); open(k) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Image(systemName: k.icon).font(.system(size: 20, weight: .semibold)).foregroundStyle(k.color)
                            Spacer(minLength: 0)
                            Text(k.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                            Text(k == .todo && !sum.line.isEmpty ? sum.line : k.subtitle)
                                .font(.system(size: 12)).foregroundStyle(k == .todo && sum.urgent ? Color.red : Theme.secondary).lineLimit(1)
                        }
                        .padding(12).frame(width: 132, height: 96, alignment: .leading)
                        .background(k.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }.buttonStyle(PressStyle(scale: 0.96))
                }
            }.padding(.horizontal, 12)
        }
        .padding(.horizontal, -12)
        .task { await sum.refresh(store) }
    }
}

/// 助手气泡下面的彩色卡片（Duet 式）：点开页面，或直接接着聊
struct StudyLinkCard: View {
    let kind: StudyKind
    let open: (StudyKind) -> Void
    var body: some View {
        Button { Haptic.tap(); open(kind) } label: {
            HStack(spacing: 10) {
                Image(systemName: kind.icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(kind.color)
                VStack(alignment: .leading, spacing: 1) {
                    Text("打开" + kind.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(kind.subtitle).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 14).frame(height: 56)
            .frame(maxWidth: UIScreen.main.bounds.width * 0.7, alignment: .leading)
            .background(kind.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }.buttonStyle(PressStyle(scale: 0.97))
    }
}

struct StudyHub: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let initial: StudyKind
    let onAsk: (String) -> Void
    @State private var tab: Int
    @State private var tree: [LibEntry] = []
    @State private var treeError: String?
    @State private var loaded = false

    init(initial: StudyKind, onAsk: @escaping (String) -> Void) {
        self.initial = initial; self.onAsk = onAsk
        _tab = State(initialValue: initial.tab)
    }

    private var kind: StudyKind { StudyKind.allCases.first { $0.tab == tab && $0 != .cron } ?? .todo }

    var body: some View {
        NavigationStack {
            if initial == .cron {
                CloudCronHub(only: "hermes")
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } }
                        ToolbarItem(placement: .topBarTrailing) { askButton(.cron) }
                    }
            } else {
                VStack(spacing: 0) {
                    Picker("", selection: $tab) {
                        Text("待办").tag(0); Text("错题").tag(1); Text("周小结").tag(2); Text("文件").tag(3)
                    }
                    .pickerStyle(.segmented).padding(.horizontal, 16).padding(.vertical, 8)
                    Group {
                        switch tab {
                        case 0: TodoTab()
                        case 1: MistakeTab(tree: tree, loaded: loaded, error: treeError)
                        case 2: WeeklyTab(tree: tree, loaded: loaded, error: treeError)
                        default: FilesTab(tree: tree, loaded: loaded, error: treeError)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(Theme.bg)
                .navigationTitle("学习笔记").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } }
                    ToolbarItem(placement: .topBarTrailing) { askButton(kind) }
                }
                .task { await loadTree() }
            }
        }
    }

    private func askButton(_ k: StudyKind) -> some View {
        Button { onAsk(k.ask); dismiss() } label: { Label("问助手", systemImage: "bubble.left.and.text.bubble.right") }
    }

    private func loadTree() async {
        guard let c = store.hubClient else { treeError = "还没连接云端"; loaded = true; return }
        do { tree = try await c.library(); treeError = nil } catch { treeError = HubClient.explain(error) }
        loaded = true
    }
}

private struct EmptyNote: View {
    let text: String
    var error: String?
    var body: some View {
        VStack(spacing: 8) {
            Text(text).font(.system(size: 15)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(.red).multilineTextAlignment(.center) }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: 待办

struct TodoItem: Identifiable {
    var id: Int            // 行号
    var raw: String
    var done: Bool
    var subject: String
    var content: String
    var due: String
    var date: Date?
    var plain = false      // 解析不了的行，原样显示

    var urgent: Bool {
        guard !done, let d = date else { return false }
        return d < Date().addingTimeInterval(48 * 3600)
    }

    var left: String {
        guard let d = date else { return due }
        let s = d.timeIntervalSinceNow
        if s < 0 { return due + " · 已过期" }
        let days = Int(s / 86400)
        return due + (days == 0 ? " · 今天" : " · 还剩 \(days) 天")
    }
}

enum TodoParse {
    static func parse(_ text: String) -> [TodoItem] {
        var out: [TodoItem] = []
        for (i, raw) in text.components(separatedBy: "\n").enumerated() {
            var t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("- ") || t.hasPrefix("* ") { t = String(t.dropFirst(2)) }
            let done: Bool
            if t.hasPrefix("[ ]") { done = false }
            else if t.hasPrefix("[x]") || t.hasPrefix("[X]") { done = true }
            else {
                if !t.isEmpty, !t.hasPrefix("#") {
                    out.append(TodoItem(id: i, raw: raw, done: false, subject: "", content: t, due: "", date: nil, plain: true))
                }
                continue
            }
            let rest = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            let parts = rest.replacingOccurrences(of: "|", with: "｜").components(separatedBy: "｜").map { $0.trimmingCharacters(in: .whitespaces) }
            var subject = "", content = "", due = ""
            if parts.count >= 3 {
                subject = parts[0]; due = parts[parts.count - 1]
                content = parts[1..<(parts.count - 1)].joined(separator: " ")
            } else if parts.count == 2 {
                subject = parts[0]; content = parts[1]
            } else {
                content = parts.first ?? ""
            }
            out.append(TodoItem(id: i, raw: raw, done: done, subject: subject, content: content, due: due, date: date(due)))
        }
        return out
    }

    /// 2026-12-08 / 12月8日 / 12/8 / 12-08 18:00
    static func date(_ s: String) -> Date? {
        var nums: [Int] = []
        var cur = ""
        for ch in s {
            if ch.isNumber { cur.append(ch) }
            else if !cur.isEmpty { nums.append(Int(cur) ?? 0); cur = "" }
        }
        if !cur.isEmpty { nums.append(Int(cur) ?? 0) }
        let cal = Calendar.current
        var comps = DateComponents()
        var rest = nums[...]
        if let f = rest.first, f >= 2000 {
            guard nums.count >= 3 else { return nil }
            comps.year = nums[0]; comps.month = nums[1]; comps.day = nums[2]
            rest = nums.dropFirst(3)
        } else {
            guard nums.count >= 2 else { return nil }
            comps.year = cal.component(.year, from: Date()); comps.month = nums[0]; comps.day = nums[1]
            rest = nums.dropFirst(2)
        }
        if rest.count >= 2 { comps.hour = rest[rest.startIndex]; comps.minute = rest[rest.startIndex + 1] }
        else { comps.hour = 23; comps.minute = 59 }
        guard var d = cal.date(from: comps) else { return nil }
        // 没写年份、且已经过去很久 → 当作明年
        if nums.first ?? 0 < 2000, d.timeIntervalSinceNow < -180 * 86400, let n = cal.date(byAdding: .year, value: 1, to: d) { d = n }
        return d
    }
}

struct TodoTab: View {
    @Environment(AppStore.self) private var store
    private static let path = "学习笔记/待办.md"
    @State private var text = ""
    @State private var missing = false
    @State private var loading = true
    @State private var error: String?

    private var items: [TodoItem] { TodoParse.parse(text) }
    private var open: [TodoItem] {
        items.filter { !$0.done && !$0.plain }.sorted { a, b in
            switch (a.date, b.date) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.id < b.id
            }
        }
    }
    private var done: [TodoItem] { items.filter { $0.done } }
    private var plain: [TodoItem] { items.filter { $0.plain } }

    var body: some View {
        Group {
            if loading && text.isEmpty { ProgressView() }
            else if missing { EmptyNote(text: "还没有待办。每天晚上的作业总结跑完后会出现在这里。", error: error) }
            else {
                List {
                    if let e = error { Text(e).font(.footnote).foregroundStyle(.red).listRowBackground(Color.clear) }
                    if open.isEmpty { Text("没有待办 🎉").foregroundStyle(Theme.secondary).listRowBackground(Color.clear) }
                    ForEach(open) { row($0) }
                    if !plain.isEmpty {
                        Section("其他") {
                            ForEach(plain) { Text($0.content).font(.system(size: 15)).foregroundStyle(Theme.secondary).listRowBackground(Color.clear) }
                        }
                    }
                    if !done.isEmpty {
                        Section("已完成") { ForEach(done) { row($0) } }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func row(_ it: TodoItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Button { Haptic.tap(); Task { await toggle(it) } } label: {
                Image(systemName: it.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 24)).foregroundStyle(it.done ? Theme.accent : (it.urgent ? Color.red : Theme.secondary))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if !it.subject.isEmpty {
                        Text(it.subject).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.accent)
                            .padding(.horizontal, 6).padding(.vertical, 1).background(Theme.accent.opacity(0.14), in: Capsule())
                    }
                    if !it.due.isEmpty {
                        Text(it.left).font(.system(size: 12, weight: it.urgent ? .semibold : .regular))
                            .foregroundStyle(it.urgent ? Color.red : Theme.secondary)
                    }
                }
                Text(it.content).font(.system(size: 16)).foregroundStyle(it.done ? Theme.secondary : Theme.text)
                    .strikethrough(it.done)
            }
            .padding(.top, 8)
            Spacer(minLength: 0)
        }
        .listRowBackground(Color.clear)
    }

    private func load() async {
        guard let c = store.hubClient else { error = "还没连接云端"; loading = false; return }
        do {
            if let t = try await c.readFile(Self.path) { text = t; missing = false } else { missing = true }
            error = nil
        } catch { self.error = HubClient.explain(error) }
        loading = false
    }

    /// 勾选：先读最新内容，只翻转这一行，再整份写回
    private func toggle(_ it: TodoItem) async {
        guard let c = store.hubClient else { return }
        do {
            let cur = try await c.readFile(Self.path) ?? text
            var lines = cur.components(separatedBy: "\n")
            var idx = lines.firstIndex(of: it.raw)
            if idx == nil, it.id < lines.count { idx = it.id }
            guard let i = idx else { throw HubError("待办文件已变化，下拉刷新后再试") }
            var l = lines[i]
            if let r = l.range(of: "[ ]") { l.replaceSubrange(r, with: "[x]") }
            else if let r = l.range(of: "[x]") ?? l.range(of: "[X]") { l.replaceSubrange(r, with: "[ ]") }
            lines[i] = l
            let new = lines.joined(separator: "\n")
            try await c.writeFile(Self.path, new)
            withAnimation(.snappy) { text = new }
            Haptic.success(); error = nil
        } catch { self.error = HubClient.explain(error) }
    }
}

// MARK: 错题

struct MistakeTab: View {
    @Environment(AppStore.self) private var store
    let tree: [LibEntry]
    let loaded: Bool
    let error: String?
    @State private var texts: [String: String] = [:]
    @State private var weak = ""
    @State private var busy = true

    private static let defaults = ["语文", "数学", "英语", "物理", "化学", "历史", "道法", "法语"]

    private struct Subj: Identifiable { var name: String; var path: String; var id: String { name } }

    private var subjects: [Subj] {
        let f = tree.files(in: "错题/").filter { $0.name.hasSuffix(".md") && !$0.name.contains("薄弱点") }
        if !f.isEmpty { return f.map { Subj(name: String($0.name.dropLast(3)), path: $0.path) } }
        return Self.defaults.map { Subj(name: $0, path: "学习笔记/错题/\($0).md") }
    }
    private var weakPaths: [String] {
        let f = tree.filter { !$0.isDir && $0.name == "薄弱点.md" }.map { $0.path }
        return f.isEmpty ? ["学习笔记/错题/薄弱点.md", "学习笔记/薄弱点.md"] : f
    }

    var body: some View {
        Group {
            if !loaded || (busy && texts.isEmpty && weak.isEmpty) { ProgressView() }
            else if texts.isEmpty && weak.isEmpty { EmptyNote(text: "还没有错题。", error: error) }
            else {
                List {
                    if !weak.isEmpty {
                        Section {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("薄弱点", systemImage: "exclamationmark.triangle.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.orange)
                                MDText(text: weak)
                            }.padding(.vertical, 4)
                        }
                    }
                    ForEach(subjects.filter { texts[$0.name] != nil }) { s in
                        Section {
                            DisclosureGroup {
                                MDText(text: texts[s.name] ?? "").padding(.vertical, 6)
                            } label: {
                                Text(s.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .task(id: loaded) { if loaded { await load() } }
        .refreshable { await load() }
    }

    private func load() async {
        guard let c = store.hubClient else { busy = false; return }
        var got: [String: String] = [:]
        var w = ""
        await withTaskGroup(of: (String, String?).self) { g in
            for s in subjects {
                g.addTask { (s.name, (try? await c.readFile(s.path)) ?? nil) }
            }
            for await (n, t) in g { if let t, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { got[n] = t } }
        }
        for p in weakPaths {
            if let t = (try? await c.readFile(p)) ?? nil, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { w = t; break }
        }
        texts = got; weak = w; busy = false
    }
}

// MARK: 周小结

struct WeeklyTab: View {
    @Environment(AppStore.self) private var store
    let tree: [LibEntry]
    let loaded: Bool
    let error: String?
    @State private var picked: String?
    @State private var text = ""
    @State private var busy = false
    @State private var err: String?

    private var files: [LibEntry] {
        tree.files(in: "周小结/").sorted { a, b in
            if let x = a.mtime, let y = b.mtime, x != y { return x > y }
            return a.path > b.path
        }
    }
    private var current: LibEntry? { files.first { $0.path == picked } ?? files.first }

    var body: some View {
        Group {
            if !loaded { ProgressView() }
            else if files.isEmpty { EmptyNote(text: "还没有周小结。每周日晚上会自动生成。", error: error) }
            else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if files.count > 1 {
                            Menu {
                                ForEach(files) { f in Button(f.name) { picked = f.path } }
                            } label: {
                                Label(current?.name ?? "", systemImage: "calendar").font(.system(size: 14, weight: .medium))
                            }
                        } else if let c = current {
                            Text(c.name).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                        }
                        if busy { ProgressView() }
                        MDText(text: text)
                        if let e = err ?? error { Text(e).font(.footnote).foregroundStyle(.red) }
                    }.padding(16)
                }
            }
        }
        .task(id: current?.path ?? "") { await load() }
    }

    private func load() async {
        guard let c = store.hubClient, let f = current else { return }
        busy = true; defer { busy = false }
        do { text = try await c.readFile(f.path) ?? "（空）"; err = nil } catch { err = HubClient.explain(error) }
    }
}

// MARK: 文件

struct FilesTab: View {
    @Environment(AppStore.self) private var store
    let tree: [LibEntry]
    let loaded: Bool
    let error: String?
    @State private var open: LibEntry?

    private var files: [LibEntry] {
        tree.files(in: "学习笔记/文件/").sorted { ($0.mtime ?? .distantPast) > ($1.mtime ?? .distantPast) }
    }

    var body: some View {
        Group {
            if !loaded { ProgressView() }
            else {
                List {
                    Label("这里的文件 60 天后自动清理，需要长期保留的请另存。", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 13)).foregroundStyle(Theme.secondary).listRowBackground(Color.clear)
                    if let e = error { Text(e).font(.footnote).foregroundStyle(.red).listRowBackground(Color.clear) }
                    if files.isEmpty { Text("文件夹是空的。").foregroundStyle(Theme.secondary).listRowBackground(Color.clear) }
                    ForEach(files) { f in
                        Button { if Self.readable(f) { open = f } } label: {
                            HStack(spacing: 12) {
                                Image(systemName: icon(f)).font(.system(size: 20)).foregroundStyle(Theme.accent).frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(f.name).font(.system(size: 16)).foregroundStyle(Theme.text).lineLimit(1)
                                    Text(sub(f)).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                                }
                                Spacer(minLength: 0)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).listRowBackground(Color.clear)
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .sheet(item: $open) { f in FileViewer(entry: f).presentationDetents([.large]) }
    }

    private static func readable(_ f: LibEntry) -> Bool {
        ["md", "txt"].contains((f.name as NSString).pathExtension.lowercased())
    }

    private func icon(_ f: LibEntry) -> String {
        let e = (f.name as NSString).pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "heic", "gif"].contains(e) { return "photo" }
        if e == "pdf" { return "doc.richtext" }
        return "doc.text"
    }

    private func sub(_ f: LibEntry) -> String {
        var parts: [String] = []
        if let s = f.size { parts.append(ByteCountFormatter.string(fromByteCount: Int64(s), countStyle: .file)) }
        parts.append("60 天后自动清理")
        return parts.joined(separator: " · ")
    }
}

struct FileViewer: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let entry: LibEntry
    @State private var text: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let text { MDText(text: text) }
                    else if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                    else { ProgressView().frame(maxWidth: .infinity) }
                }.padding(16)
            }
            .background(Theme.bg)
            .navigationTitle(entry.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            .task {
                guard let c = store.hubClient else { return }
                do { text = try await c.readFile(entry.path) ?? "（空）" } catch { self.error = HubClient.explain(error) }
            }
        }
    }
}
