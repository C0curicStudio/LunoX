import SwiftUI
import Charts

// MARK: 使用统计

struct StatsView: View {
    @Environment(AppStore.self) private var store

    private var msgs: [ChatMessage] { store.conversations.flatMap { $0.messages }.filter { !$0.hidden && $0.role != .system } }

    /// 从“↑123 ↓456 tokens”里累计输入 / 输出。
    private var tokens: (input: Int, output: Int) {
        var i = 0, o = 0
        for m in msgs where m.role == .assistant {
            guard let a = m.info.range(of: "↑"), let b = m.info.range(of: "↓"), a.upperBound <= b.lowerBound else { continue }
            i += Int(m.info[a.upperBound..<b.lowerBound].filter(\.isNumber)) ?? 0
            o += Int(m.info[b.upperBound...].prefix(while: { $0.isNumber })) ?? 0
        }
        return (i, o)
    }

    private struct Day: Identifiable { let id: Date; let n: Int }

    private var days: [Day] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let all = msgs
        return (0..<14).reversed().map { k in
            let d = cal.date(byAdding: .day, value: -k, to: today)!
            return Day(id: d, n: all.filter { cal.isDate($0.date, inSameDayAs: d) }.count)
        }
    }

    var body: some View {
        let t = tokens
        List {
            Section {
                HStack(spacing: 12) {
                    card("对话", "\(store.conversations.count)")
                    card("消息", "\(msgs.count)")
                }
                HStack(spacing: 12) {
                    card("输入 tokens", Self.short(t.input))
                    card("输出 tokens", Self.short(t.output))
                }
            }
            .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            Section("近 14 天消息数") {
                Chart(days) { d in
                    BarMark(x: .value("日期", d.id, unit: .day), y: .value("消息", d.n))
                        .foregroundStyle(Theme.accent.gradient).cornerRadius(4)
                }
                .chartXAxis { AxisMarks(values: .stride(by: .day, count: 3)) { _ in AxisValueLabel(format: .dateTime.month().day()) } }
                .frame(height: 180).padding(.vertical, 6)
            }
            Section(footer: Text("token 数取自服务商返回的用量信息，部分服务商不提供。")) { EmptyView() }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("统计").navigationBarTitleDisplayMode(.inline)
    }

    private func card(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13)).foregroundStyle(Theme.secondary)
            Text(value).font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.text).contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    static func short(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000) : (n >= 1000 ? String(format: "%.1fK", Double(n) / 1000) : "\(n)")
    }
}

// MARK: 存储空间

struct StorageView: View {
    @Environment(AppStore.self) private var store
    @State private var rows: [(String, Int64)] = []
    @State private var note = ""

    private static func size(of url: URL) -> Int64 {
        var total: Int64 = 0
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let f as URL in e { total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        }
        return total
    }

    private func reload() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let json = (try? FileManager.default.attributesOfItem(atPath: support.appendingPathComponent("lunochat.json").path)[.size] as? Int64) ?? 0
        rows = [("图片与截图", Self.size(of: Attachments.dir)),
                ("对话数据", json),
                ("本地模型", store.localModels.reduce(0) { $0 + Int64((try? $1.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }),
                ("Linux 沙盒", Self.size(of: support.appendingPathComponent("sandbox")))]
    }

    private func clean() {
        var keep = Set<String>()
        for c in store.conversations {
            for m in c.messages {
                m.attachments.forEach { keep.insert($0.id.uuidString) }
                m.toolCalls.forEach { if let t = $0.thumb { keep.insert(t) } }
            }
        }
        var freed: Int64 = 0
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: Attachments.dir, includingPropertiesForKeys: [.fileSizeKey])) ?? [] {
            let id = f.deletingPathExtension().lastPathComponent
            guard f.pathExtension == "jpg", !keep.contains(id) else { continue }
            freed += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            try? fm.removeItem(at: f)
        }
        Haptic.success()
        note = "已清理 \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file))"
        reload()
    }

    var body: some View {
        List {
            Section {
                ForEach(rows, id: \.0) { r in
                    HStack { Text(r.0); Spacer(); Text(ByteCountFormatter.string(fromByteCount: r.1, countStyle: .file)).foregroundStyle(Theme.secondary) }
                }
            }
            Section(footer: Text(note.isEmpty ? "删除对话后遗留的图片和网页缩略图会被清理，正在使用的不会动。" : note)) {
                Button("清理未使用的附件") { clean() }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("存储空间").navigationBarTitleDisplayMode(.inline)
        .task { reload() }
    }
}
