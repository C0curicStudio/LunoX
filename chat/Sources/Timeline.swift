import SwiftUI

// MARK: 工具信息（名称 / 图标 / 预览）

enum ToolMeta {
    struct Info { let title: String; let icon: String }

    private static let table: [String: Info] = [
        "run_shell": .init(title: "运行命令", icon: "terminal"),
        "browser": .init(title: "浏览网页", icon: "macwindow"),
        "web_search": .init(title: "联网搜索", icon: "magnifyingglass"),
        "fetch_url": .init(title: "读取网页", icon: "doc.text.magnifyingglass"),
        "browse_page": .init(title: "读取网页", icon: "safari"),
        "open_url": .init(title: "打开链接", icon: "link"),
        "get_current_time": .init(title: "时间信息", icon: "clock"),
        "remember": .init(title: "记住", icon: "brain"),
        "load_skill": .init(title: "读取技能", icon: "book"),
        "enable_tools": .init(title: "启用工具", icon: "wrench.and.screwdriver"),
        "plugin_store": .init(title: "查找插件", icon: "puzzlepiece.extension"),
        "calendar_list_events": .init(title: "查询日历", icon: "calendar"),
        "calendar_add_event": .init(title: "创建日程", icon: "calendar.badge.plus"),
        "reminders_list": .init(title: "查询提醒", icon: "checklist"),
        "reminders_add": .init(title: "创建提醒", icon: "text.badge.plus"),
        "get_location": .init(title: "当前位置", icon: "location"),
        "geocode": .init(title: "地点查询", icon: "mappin.and.ellipse"),
        "get_weather": .init(title: "天气", icon: "cloud.sun"),
        "clipboard_read": .init(title: "读取剪切板", icon: "doc.on.clipboard"),
        "clipboard_write": .init(title: "写入剪切板", icon: "clipboard"),
        "device_info": .init(title: "设备信息", icon: "iphone"),
        "schedule_notification": .init(title: "定时通知", icon: "bell"),
        "ocr_image": .init(title: "文字识别", icon: "text.viewfinder"),
        "classify_image": .init(title: "图像分类", icon: "photo.on.rectangle"),
        "text_analyze": .init(title: "文本分析", icon: "textformat.abc"),
        "health_summary": .init(title: "健康摘要", icon: "heart.text.square"),
        "bluetooth_scan": .init(title: "蓝牙扫描", icon: "dot.radiowaves.left.and.right"),
        "nfc_read": .init(title: "NFC 读取", icon: "wave.3.right"),
        "home_list": .init(title: "家居设备", icon: "house"),
        "home_set_power": .init(title: "家居开关", icon: "lightbulb"),
        "schedule_task": .init(title: "定时任务", icon: "clock.badge"),
        "update_plan": .init(title: "任务清单", icon: "checklist"),
        "delegate": .init(title: "并行子任务", icon: "square.stack.3d.up"),
        "scheduled_tasks": .init(title: "定时任务", icon: "clock.badge.checkmark"),
        "run_workflow": .init(title: "运行工作流", icon: "list.bullet.clipboard"),
        "projects": .init(title: "项目", icon: "folder"),
        "canvas": .init(title: "画板", icon: "rectangle.on.rectangle"),
        "recall_memory": .init(title: "读取记忆", icon: "brain"),
    ]

    static func info(_ name: String) -> Info { table[name] ?? Info(title: name, icon: "wrench.and.screwdriver") }

    /// 工具面板里列出的本地工具（按显示顺序）。
    static let catalog: [String] = [
        "get_current_time", "web_search", "fetch_url", "browser", "browse_page", "open_url", "clipboard_read", "clipboard_write",
        "calendar_list_events", "calendar_add_event", "reminders_list", "reminders_add", "get_location", "geocode", "get_weather",
        "ocr_image", "classify_image", "text_analyze", "health_summary", "device_info", "schedule_notification", "scheduled_tasks", "run_workflow", "projects", "update_plan", "delegate",
        "bluetooth_scan", "nfc_read", "home_list", "home_set_power", "remember",
    ]

    static func args(_ tc: ToolCall) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(tc.arguments.utf8))) as? [String: Any] ?? [:]
    }

    /// 一行摘要：命令、网址或参数开头。
    static func preview(_ tc: ToolCall) -> String {
        let a = args(tc)
        for k in ["command", "url", "query", "text", "title", "fact"] { if let s = a[k] as? String, !s.isEmpty { return s } }
        return String(tc.arguments.prefix(160))
    }

    static func exitCode(_ r: String) -> Int? {
        guard let m = r.range(of: "\\[退出码 (-?\\d+)\\]\\s*$", options: .regularExpression) else { return nil }
        return Int(r[m].filter { $0.isNumber || $0 == "-" })
    }

    static func duration(_ ms: Int?) -> String {
        guard let ms else { return "" }
        return ms >= 1000 ? String(format: "%.1fs", Double(ms) / 1000) : "\(ms)ms"
    }

    static func browseLabel(_ tc: ToolCall) -> String {
        let a = args(tc)
        switch (a["action"] as? String) ?? "" {
        case "open", "new_tab": return "打开 " + ((a["url"] as? String) ?? "")
        case "snapshot": return "查看页面"
        case "extract": return "读取正文"
        case "screenshot": return "截图"
        case "click": return "点击 [\(a["ref"] ?? "")]"
        case "type": return "输入 “\((a["text"] as? String) ?? "")”"
        case "select_option": return "选择 “\((a["value"] as? String) ?? "")”"
        case "press": return "按键 \((a["key"] as? String) ?? "")"
        case "scroll": return "滚动"
        case "wait": return "等待"
        case "back": return "后退"
        case "forward": return "前进"
        case "reload": return "刷新"
        case "list_tabs": return "查看标签页"
        case "switch_tab": return "切换标签页"
        case "close_tab": return "关闭标签页"
        default: return "操作网页"
        }
    }
}

// MARK: 步骤模型

enum TStep: Identifiable {
    case think(id: UUID, text: String, secs: Double, live: Bool)
    case tool(ToolCall)
    case browse([ToolCall])

    var id: String {
        switch self {
        case .think(let id, _, _, _): return "t" + id.uuidString
        case .tool(let c): return "c" + c.id
        case .browse(let g): return "b" + (g.first?.id ?? "")
        }
    }
}

enum TBlock: Identifiable {
    case steps(String, [TStep])
    case text(String, String)
    case extras(ChatMessage)

    var id: String {
        switch self {
        case .steps(let i, _): return i
        case .text(let i, _): return i
        case .extras(let m): return "x" + m.id.uuidString
        }
    }
}

// MARK: 缩略图缓存

enum ThumbCache {
    private static let cache = NSCache<NSString, UIImage>()
    static func image(_ id: String?) -> UIImage? {
        guard let id else { return nil }
        if let i = cache.object(forKey: id as NSString) { return i }
        guard let i = UIImage(contentsOfFile: Attachments.thumbURL(id).path) else { return nil }
        cache.setObject(i, forKey: id as NSString)
        return i
    }
}

// MARK: 步骤卡片

struct StepsCard: View {
    let steps: [TStep]
    @State private var collapsed = false

    private var running: Bool {
        steps.contains { st in
            switch st {
            case .think(_, _, _, let live): return live
            case .tool(let c): return c.result == nil
            case .browse(let g): return g.contains { $0.result == nil }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { Haptic.select(); withAnimation(.snappy(duration: 0.28)) { collapsed.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: running ? "gearshape.2" : "checkmark.circle")
                        .font(.system(size: 14)).foregroundStyle(running ? Theme.accent : Theme.secondary)
                        .symbolEffect(.pulse, isActive: running)
                    Text(running ? "正在执行 · \(steps.count) 步" : "已执行 \(steps.count) 步")
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.secondary)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
                        .rotationEffect(.degrees(collapsed ? -90 : 0))
                }
                .padding(.bottom, collapsed ? 6 : 10).frame(minHeight: 28).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if !collapsed {
                ForEach(Array(steps.enumerated()), id: \.element.id) { i, st in
                    StepRow(step: st, last: i == steps.count - 1)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)
        .background(Theme.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
        .animation(.snappy(duration: 0.3), value: steps.count)
    }
}

private struct StepRow: View {
    let step: TStep
    let last: Bool

    private var icon: String {
        switch step {
        case .think: return "lightbulb"
        case .tool(let c): return ToolMeta.info(c.name).icon
        case .browse: return "macwindow"
        }
    }

    private var running: Bool {
        switch step {
        case .think(_, _, _, let live): return live
        case .tool(let c): return c.result == nil
        case .browse(let g): return g.contains { $0.result == nil }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundStyle(running ? Theme.accent : Theme.secondary)
                    .symbolEffect(.pulse, isActive: running)
                    .frame(width: 22, height: 22)
                if !last { Rectangle().fill(Theme.hairline).frame(width: 1).frame(maxHeight: .infinity) }
            }
            .frame(width: 22)
            Group {
                switch step {
                case .think(_, let t, let s, let live): ThinkStep(text: t, secs: s, live: live)
                case .tool(let c): ToolStep(call: c)
                case .browse(let g): BrowseStep(calls: g)
                }
            }
            .padding(.bottom, last ? 6 : 14)
        }
    }
}

// MARK: 深度思考

struct ThinkStep: View {
    let text: String
    let secs: Double
    let live: Bool
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                Haptic.select()
                withAnimation(.snappy(duration: 0.3)) { open.toggle() }
            } label: {
                HStack(spacing: 6) {
                    if live {
                        Text("深度思考中…").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text).modifier(Shimmer())
                    } else {
                        Text("深度思考").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
                        if secs > 0 { Text("(\(String(format: "%.1f", secs))s)").font(.system(size: 15)).foregroundStyle(Theme.secondary) }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .frame(minHeight: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(text).font(.system(size: 14)).foregroundStyle(Theme.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else if live, !text.isEmpty {
                Text(String(text.suffix(140))).font(.system(size: 13)).foregroundStyle(Theme.secondary.opacity(0.85)).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct Shimmer: ViewModifier {
    @State private var on = false
    func body(content: Content) -> some View {
        content
            .opacity(on ? 0.45 : 1)
            .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: on)
            .onAppear { on = true }
    }
}

// MARK: 单个工具

struct ToolStep: View {
    let call: ToolCall
    @State private var sheet = false

    private var isShell: Bool { call.name == "run_shell" }

    private var status: String {
        guard let r = call.result else { return "运行中" }
        if isShell, let c = ToolMeta.exitCode(r) { return "exit \(c) · \(ToolMeta.duration(call.ms))" }
        return (call.isError ? "失败" : "完成") + (call.ms == nil ? "" : " · \(ToolMeta.duration(call.ms))")
    }

    private var output: String {
        guard let r = call.result else { return "" }
        var t = r
        if let m = t.range(of: "\\n?\\[退出码 -?\\d+\\]\\s*$", options: .regularExpression) { t.removeSubrange(m) }
        return t.split(separator: "\n", omittingEmptySubsequences: false).prefix(4).joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { Haptic.tap(); sheet = true } label: {
                HStack(spacing: 6) {
                    Text(ToolMeta.info(call.name).title).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
                    Spacer(minLength: 8)
                    Text(status).font(.system(size: 13)).foregroundStyle(call.isError ? Color.red : Theme.secondary).lineLimit(1)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
                }
                .frame(minHeight: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            let p = ToolMeta.preview(call)
            if !p.isEmpty {
                Text(p).font(.system(size: 13, design: isShell ? .monospaced : .default)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            if isShell, !output.isEmpty {
                Text(output).font(.system(size: 12, design: .monospaced)).foregroundStyle(call.isError ? Color.red.opacity(0.85) : Theme.secondary)
                    .lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
            } else if !isShell, let r = call.result, !r.isEmpty {
                Text(String(r.prefix(140))).font(.system(size: 12)).foregroundStyle(Theme.secondary.opacity(0.85)).lineLimit(2)
            }
        }
        .sheet(isPresented: $sheet) { ToolDetailSheet(call: call) }
    }
}

struct ToolDetailSheet: View {
    let call: ToolCall
    @Environment(\.dismiss) private var dismiss

    private var prettyArgs: String {
        guard let d = call.arguments.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d),
              let p = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let s = String(data: p, encoding: .utf8) else { return call.arguments }
        return s
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        Image(systemName: ToolMeta.info(call.name).icon).font(.system(size: 18)).foregroundStyle(Theme.accent)
                        Text(call.name).font(.system(size: 14, design: .monospaced)).foregroundStyle(Theme.secondary)
                        Spacer()
                        if call.ms != nil { Text(ToolMeta.duration(call.ms)).font(.system(size: 13)).foregroundStyle(Theme.secondary) }
                    }
                    block("参数", prettyArgs)
                    if let r = call.result { block(call.isError ? "错误" : "结果", r, error: call.isError) }
                }
                .padding(18)
            }
            .background(Theme.bg)
            .navigationTitle(ToolMeta.info(call.name).title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func block(_ title: String, _ text: String, error: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.secondary)
                Spacer()
                Button { UIPasteboard.general.string = text; Haptic.tap() } label: {
                    Image(systemName: "doc.on.doc").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }.buttonStyle(.plain)
            }
            Text(String(text.prefix(20000))).font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(error ? Color.red : Theme.text).textSelection(.enabled)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

// MARK: 浏览网页

struct BrowseStep: View {
    let calls: [ToolCall]
    @Environment(AppStore.self) private var store
    @State private var open = true

    private var pages: [ToolCall] {
        var seen = Set<String>(); var out: [ToolCall] = []
        for c in calls.reversed() {
            guard let u = c.pageURL, !seen.contains(u) else { continue }
            seen.insert(u); out.insert(c, at: 0)
        }
        return Array(out.suffix(3))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Haptic.select()
                withAnimation(.snappy(duration: 0.3)) { open.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("浏览网页").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
                    Text("\(calls.count) 步").font(.system(size: 15)).foregroundStyle(Theme.secondary)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .frame(minHeight: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(pages, id: \.id) { PageCard(call: $0) }
                    if let running = calls.last(where: { $0.result == nil }) {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(ToolMeta.browseLabel(running)).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(1)
                        }
                    } else if pages.isEmpty, let l = calls.last {
                        Text(ToolMeta.browseLabel(l)).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

struct PageCard: View {
    let call: ToolCall
    @Environment(AppStore.self) private var store

    private var host: String { URL(string: call.pageURL ?? "")?.host() ?? "" }

    var body: some View {
        Button {
            Haptic.tap()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.88)) { store.showBrowser = true }
        } label: {
            HStack(spacing: 10) {
                if let img = ThumbCache.image(call.thumb) {
                    Image(uiImage: img).resizable().scaledToFill().frame(width: 56, height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Image(systemName: "globe").font(.system(size: 18)).foregroundStyle(Theme.secondary)
                        .frame(width: 46, height: 46).background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text((call.pageTitle ?? "").isEmpty ? host : call.pageTitle!).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 10)).foregroundStyle(.green)
                        Text(host).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    Text("打开").font(.system(size: 13, weight: .medium))
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                }.foregroundStyle(Theme.accent)
            }
            .padding(8)
            .background(Theme.bg.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
        }
        .buttonStyle(PressStyle(scale: 0.97))
    }
}
