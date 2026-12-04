import SwiftUI

// “/” 指令：和 Claude Code 同名同义。输入 “/” 弹出列表，继续输入逐步缩小范围。

struct SlashEnv {
    var export: () -> Void
    var setText: (String) -> Void
}

struct SlashCommand: Identifiable {
    var id: String { name }
    let name: String
    let desc: String
    var alias: [String] = []
    /// 需要参数的指令：点选后只补全，不直接执行
    var arg: String? = nil
    let run: @MainActor (AppStore, String, SlashEnv) -> Void
}

@MainActor
enum Slash {
    static let all: [SlashCommand] = [
        SlashCommand(name: "clear", desc: "清除上下文：之后的提问不再带上之前的对话", alias: ["reset", "清除"]) { s, _, _ in
            if s.current?.messages.isEmpty ?? true { s.notice = "当前没有可清除的内容" } else { s.clearContext(); s.notice = "上下文已清除" }
        },
        SlashCommand(name: "compact", desc: "让模型把此前的对话压缩成摘要，释放上下文（可附说明）", alias: ["压缩", "summarize"], arg: "[保留重点]") { s, a, _ in
            s.compressContext(focus: a)
        },
        SlashCommand(name: "context", desc: "查看当前上下文用量", alias: ["用量", "tokens"]) { s, _, _ in s.notice = s.contextSummary() },
        SlashCommand(name: "model", desc: "选择模型和思考强度", alias: ["effort", "think", "模型", "思考"]) { s, _, _ in s.showModelPicker = true },
        SlashCommand(name: "new", desc: "开始新对话", alias: ["新对话"]) { s, _, _ in s.newChat() },
        SlashCommand(name: "resume", desc: "打开历史对话列表", alias: ["history", "历史", "会话"]) { s, _, _ in s.sidebarTick += 1 },
        SlashCommand(name: "rename", desc: "重命名当前对话", alias: ["重命名"], arg: "新标题") { s, a, _ in
            let t = a.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id = s.currentID, !t.isEmpty else { s.notice = "用法：/rename 新标题"; return }
            s.rename(id, t); s.notice = "已重命名"
        },
        SlashCommand(name: "export", desc: "导出或分享此对话", alias: ["share", "导出", "分享"]) { _, _, e in e.export() },
        SlashCommand(name: "copy", desc: "复制最近一条回复", alias: ["复制"]) { s, _, _ in
            if let t = s.current?.messages.last(where: { $0.role == .assistant && !$0.text.isEmpty })?.text {
                UIPasteboard.general.string = ThinkSplit.split(t).body; s.notice = "已复制"
            } else { s.notice = "还没有回复可复制" }
        },
        SlashCommand(name: "retry", desc: "重新生成上一条回复", alias: ["regenerate", "重试"]) { s, _, _ in
            if s.isStreaming || (s.current?.messages.isEmpty ?? true) { s.notice = "现在不能重试" } else { s.regenerate() }
        },
        SlashCommand(name: "stop", desc: "停止正在生成的回复", alias: ["停止"]) { s, _, _ in s.stop() },
        SlashCommand(name: "voice", desc: "开始语音通话", alias: ["call", "语音", "通话"]) { s, _, _ in s.showVoiceCall = true },
        SlashCommand(name: "map", desc: "对话大纲：快速跳到某条消息", alias: ["outline", "大纲"]) { s, _, _ in s.showMiniMap = true },
        SlashCommand(name: "tools", desc: "工具开关：联网、浏览器、沙盒等", alias: ["工具", "mcp"]) { s, _, _ in s.showTools = true },
        SlashCommand(name: "plugins", desc: "插件、技能与连接器", alias: ["skills", "插件", "技能"]) { s, _, _ in s.hub = .plugins },
        SlashCommand(name: "collab", desc: "多模型协作：几个模型在同一对话里讨论", alias: ["agents", "协作"]) { s, _, _ in s.hub = .collab },
        SlashCommand(name: "workflows", desc: "工作流与定时任务", alias: ["schedule", "工作流", "定时"]) { s, _, _ in s.hub = .workflows },
        SlashCommand(name: "config", desc: "打开设置", alias: ["settings", "设置"]) { s, _, _ in s.showSettings = true },
        SlashCommand(name: "help", desc: "列出所有指令", alias: ["帮助", "?"]) { _, _, e in e.setText("/") },
    ]

    /// 输入 “/xx”（没有空格）时的候选：名称前缀 → 别名前缀 → 名称包含 → 说明包含。
    static func match(_ q: String) -> [SlashCommand] {
        let q = q.lowercased()
        guard !q.isEmpty else { return all }
        func rank(_ c: SlashCommand) -> Int? {
            if c.name.hasPrefix(q) { return 0 }
            if c.alias.contains(where: { $0.lowercased().hasPrefix(q) }) { return 1 }
            if c.name.contains(q) { return 2 }
            if c.alias.contains(where: { $0.lowercased().contains(q) }) || c.desc.lowercased().contains(q) { return 3 }
            return nil
        }
        return all.compactMap { c in rank(c).map { ($0, c) } }.sorted { $0.0 < $1.0 }.map { $0.1 }
    }

    /// “/名称 参数” → 指令和参数（名称必须完全匹配，普通以 / 开头的文字不会被误当成指令）。
    static func parse(_ text: String) -> (SlashCommand, String)? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("/") else { return nil }
        let body = t.dropFirst()
        let name = String(body.prefix { !$0.isWhitespace }).lowercased()
        let arg = String(body.dropFirst(name.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = all.first(where: { $0.name == name || $0.alias.contains { $0.lowercased() == name } }) else { return nil }
        return (c, arg)
    }
}

extension AppStore {
    func contextSummary() -> String {
        guard let c = current else { return "还没有对话" }
        var msgs = c.messages
        if let k = msgs.lastIndex(where: { $0.role == .system }) { msgs = Array(msgs[(k + 1)...]) }
        let tokens = Int(msgs.reduce(0) { $0 + UsageProbe.weight($1.text) + 4 }.rounded())
        func fmt(_ n: Int) -> String { n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)" }
        let ctx = effectiveModel.map { ModelCatalog.shared.caps(provider, $0).context } ?? 0
        if ctx > 0 { return "上下文约 \(fmt(tokens)) / \(fmt(ctx)) tokens（\(min(100, tokens * 100 / ctx))%）" }
        return "上下文约 \(fmt(tokens)) tokens（\(msgs.count) 条消息）"
    }
}

/// 输入栏上方的指令面板
struct SlashPanel: View {
    let items: [SlashCommand]
    let pick: (SlashCommand) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(items) { c in
                    Button { pick(c) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("/" + c.name).font(.system(size: 17, design: .monospaced)).foregroundStyle(Color.blue.opacity(0.85))
                                if let a = c.arg { Text(a).font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.secondary.opacity(0.7)) }
                            }
                            Text(c.desc).font(.system(size: 14)).foregroundStyle(Theme.secondary).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxHeight: 300).fixedSize(horizontal: false, vertical: true)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 14, y: 4)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }
}
