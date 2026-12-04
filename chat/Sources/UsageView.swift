import SwiftUI
import Charts

// MARK: 统计口径

enum UsageMetric: String, CaseIterable, Identifiable {
    case requests = "请求", tokens = "Token", time = "耗时"
    var id: String { rawValue }
}

struct DayStat {
    var count = 0
    var input = 0
    var output = 0
    var ms = 0
    var fails = 0

    mutating func add(_ r: UsageRecord) {
        count += 1; input += r.input; output += r.output; ms += r.ms
        if !r.ok { fails += 1 }
    }

    func value(_ m: UsageMetric) -> Double {
        switch m {
        case .requests: return Double(count)
        case .tokens: return Double(input + output)
        case .time: return Double(ms) / 1000
        }
    }
}

struct UsageAgg {
    var perDay: [Date: DayStat] = [:]
    /// 星期行 × 24 + 小时
    var perCell: [Int: DayStat] = [:]

    static func make(_ recs: [UsageRecord], since: Date) -> UsageAgg {
        let cal = Calendar.current
        var a = UsageAgg()
        var curDay = Date.distantPast
        var curEnd = Date.distantPast
        var row = 0
        for r in recs {
            if r.date < curDay || r.date >= curEnd {
                curDay = cal.startOfDay(for: r.date)
                curEnd = cal.date(byAdding: .day, value: 1, to: curDay) ?? curDay.addingTimeInterval(86400)
                let wd = cal.component(.weekday, from: curDay)
                row = (wd - cal.firstWeekday + 7) % 7
            }
            a.perDay[curDay, default: DayStat()].add(r)
            if r.date >= since {
                let h = cal.component(.hour, from: r.date)
                a.perCell[row * 24 + h, default: DayStat()].add(r)
            }
        }
        return a
    }
}

struct UsageSummary {
    var count = 0
    var input = 0
    var output = 0
    var ok = 0
    var failed = 0
    var stopped = 0
    var tools = 0
    var estimated = 0
    var avgMs = 0
    var avgFirst = 0
    var tps = 0.0

    init(_ recs: [UsageRecord]) {
        count = recs.count
        var ms = 0, msN = 0, fm = 0, fN = 0, tp = 0.0, tpN = 0
        for r in recs {
            input += r.input; output += r.output; tools += r.tools
            if r.estimated { estimated += 1 }
            if r.stopped { stopped += 1 } else if r.ok { ok += 1 } else { failed += 1 }
            if r.ms > 0 && r.ok { ms += r.ms; msN += 1 }
            if r.firstMs > 0 { fm += r.firstMs; fN += 1 }
            if r.tps > 0 { tp += r.tps; tpN += 1 }
        }
        avgMs = msN > 0 ? ms / msN : 0
        avgFirst = fN > 0 ? fm / fN : 0
        tps = tpN > 0 ? tp / Double(tpN) : 0
    }
}

struct UsageGroup: Identifiable {
    let key: String
    var stat = DayStat()
    var id: String { key }
}

enum HeatMath {
    static func thresholds(_ vals: [Double]) -> [Double] {
        let nz = vals.filter { $0 > 0 }.sorted()
        guard !nz.isEmpty else { return [0, 0, 0] }
        func q(_ p: Double) -> Double { nz[min(nz.count - 1, Int(Double(nz.count) * p))] }
        return [q(0.25), q(0.5), q(0.75)]
    }

    static func level(_ v: Double, _ t: [Double]) -> Int {
        if v <= 0 { return 0 }
        if v < t[0] { return 1 }
        if v < t[1] { return 2 }
        if v < t[2] { return 3 }
        return 4
    }

    static func color(_ level: Int) -> Color {
        switch level {
        case 0: return Theme.hairline.opacity(0.7)
        case 1: return Theme.accent.opacity(0.28)
        case 2: return Theme.accent.opacity(0.5)
        case 3: return Theme.accent.opacity(0.75)
        default: return Theme.accent
        }
    }
}

enum UF {
    static func tok(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.2fM", Double(n) / 1_000_000) }
        if n >= 10_000 { return String(format: "%.1fK", Double(n) / 1000) }
        return "\(n)"
    }

    static func dur(_ ms: Int) -> String {
        if ms <= 0 { return "—" }
        if ms < 1000 { return "\(ms) 毫秒" }
        let s = Double(ms) / 1000
        if s < 60 { return String(format: "%.1f 秒", s) }
        return "\(Int(s) / 60) 分 \(Int(s) % 60) 秒"
    }

    static func secs(_ s: Double) -> String {
        if s < 60 { return String(format: "%.0f 秒", s) }
        if s < 3600 { return String(format: "%.1f 分钟", s / 60) }
        return String(format: "%.1f 小时", s / 3600)
    }

    static func metric(_ m: UsageMetric, _ v: Double) -> String {
        switch m {
        case .requests: return "\(Int(v)) 次"
        case .tokens: return tok(Int(v)) + " tokens"
        case .time: return secs(v)
        }
    }

    private static func fmt(_ f: String) -> DateFormatter {
        let d = DateFormatter()
        d.locale = Locale(identifier: "zh_CN"); d.dateFormat = f
        return d
    }
    private static let dayF = fmt("M月d日 EEEE")
    private static let fullF = fmt("yyyy年M月d日 HH:mm:ss")
    private static let shortF = fmt("M/d HH:mm")

    static func day(_ d: Date) -> String { dayF.string(from: d) }
    static func full(_ d: Date) -> String { fullF.string(from: d) }
    static func short(_ d: Date) -> String { shortF.string(from: d) }

    static func ago(_ d: Date?) -> String {
        guard let d else { return "" }
        let s = Date().timeIntervalSince(d)
        if s < 60 { return "刚刚" }
        if s < 3600 { return "\(Int(s / 60)) 分钟前" }
        return "\(Int(s / 3600)) 小时前"
    }
}

struct DetailSpec: Identifiable {
    let id = UUID()
    var title: String
    var subtitle: String = ""
    var records: [UsageRecord]
    var day: Date? = nil
    var hourly = false
}

private struct WidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: 主页面

struct UsageView: View {
    @Environment(AppStore.self) private var store
    @State private var metric: UsageMetric = .requests
    @State private var weeks = 26
    @State private var provFilter: String?
    @State private var agg = UsageAgg()
    @State private var rangeRecs: [UsageRecord] = []
    @State private var detail: DetailSpec?
    @State private var picked: UsageRecord?
    @State private var groupKind = 0
    @State private var confirmClear = false

    private var log: UsageLog { UsageLog.shared }
    private var quota: QuotaCenter { QuotaCenter.shared }

    private var rangeStart: Date {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let back = cal.date(byAdding: .day, value: -(weeks - 1) * 7, to: today) ?? today
        let off = (cal.component(.weekday, from: back) - cal.firstWeekday + 7) % 7
        return cal.date(byAdding: .day, value: -off, to: back) ?? back
    }

    private var providerNames: [String] {
        Array(Set(log.records.map { $0.provider })).filter { !$0.isEmpty }.sorted()
    }

    private func recompute() {
        let start = rangeStart
        let base = provFilter == nil ? log.records : log.records.filter { $0.provider == provFilter }
        agg = UsageAgg.make(base, since: start)
        rangeRecs = base.filter { $0.date >= start }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                summaryCards
                quotaSection
                heatSection
                hourSection
                groupSection
                recentSection
                footer
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: Theme.maxWidth)
        }
        .frame(maxWidth: .infinity)
        .background(Theme.bg)
        .navigationTitle("用量").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { Haptic.tap(); Task { await quota.refresh(store.providers) } } label: { Label("刷新服务商额度", systemImage: "arrow.clockwise") }
                    Button(role: .destructive) { confirmClear = true } label: { Label("清除请求记录", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .confirmationDialog("清除所有请求记录？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除", role: .destructive) { Haptic.warning(); log.clear(); recompute() }
        } message: { Text("只清除用量统计，不影响聊天记录。") }
        .task {
            await log.load()
            recompute()
            await quota.refresh(store.providers)
        }
        .onChange(of: log.records.count) { recompute() }
        .onChange(of: provFilter) { recompute() }
        .onChange(of: weeks) { recompute() }
        .sheet(item: $detail) { spec in DetailSheet(spec: spec).popup() }
        .sheet(item: $picked) { r in
            NavigationStack { RequestDetailView(r: r) }
                .presentationDetents([.medium, .large])
        }
    }

    // MARK: 概览

    private var summaryCards: some View {
        let s = UsageSummary(rangeRecs)
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                StatTile(title: "请求", value: "\(s.count)")
                StatTile(title: "总 token", value: UF.tok(s.input + s.output))
            }
            HStack(spacing: 10) {
                StatTile(title: "输入 token", value: UF.tok(s.input))
                StatTile(title: "输出 token", value: UF.tok(s.output))
            }
        }
    }

    // MARK: 服务商额度

    private var quotaSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("服务商额度").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                if quota.busy {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Haptic.tap(); Task { await quota.refresh(store.providers) } } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .medium))
                    }.buttonStyle(PressStyle())
                }
            }
            if store.providers.isEmpty {
                Text("还没有添加服务商").font(.system(size: 14)).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            ForEach(store.providers) { p in
                QuotaCard(name: p.name.isEmpty ? "未命名" : p.name, info: quota.infos[p.id],
                          activity: { let r = UsageLog.shared.records.filter { $0.providerID == p.id && !$0.local }; return (r.count, r.reduce(0) { $0 + $1.input + $1.output }) }())
            }
        }
    }

    // MARK: 热力图

    private var heatSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("热力图").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                Menu {
                    Picker("范围", selection: $weeks) {
                        Text("近 3 个月").tag(13)
                        Text("近半年").tag(26)
                        Text("近 1 年").tag(52)
                    }
                    Picker("服务商", selection: $provFilter) {
                        Text("全部服务商").tag(String?.none)
                        ForEach(providerNames, id: \.self) { n in Text(n).tag(Optional(n)) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(weeks == 13 ? "3 个月" : (weeks == 26 ? "半年" : "1 年"))
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 10))
                    }
                    .font(.system(size: 13)).foregroundStyle(Theme.accent)
                }
            }
            Picker("指标", selection: $metric) {
                ForEach(UsageMetric.allCases) { m in Text(m.rawValue).tag(m) }
            }
            .pickerStyle(.segmented)
            .onChange(of: metric) { Haptic.select() }
            VStack(alignment: .leading, spacing: 8) {
                HeatGrid(perDay: agg.perDay, metric: metric, weeks: weeks, selected: detail?.day) { day in openDay(day) }
                legend
            }
            .padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var legend: some View {
        HStack(spacing: 4) {
            Text("点方块看当天明细").font(.system(size: 11)).foregroundStyle(Theme.secondary)
            Spacer()
            Text("少").font(.system(size: 11)).foregroundStyle(Theme.secondary)
            ForEach(0..<5, id: \.self) { l in
                RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(HeatMath.color(l)).frame(width: 11, height: 11)
            }
            Text("多").font(.system(size: 11)).foregroundStyle(Theme.secondary)
        }
    }

    private func openDay(_ day: Date) {
        let cal = Calendar.current
        let recs = log.records.filter { r in
            cal.isDate(r.date, inSameDayAs: day) && (provFilter == nil || r.provider == provFilter)
        }
        let title = UF.day(day)
        let sub = recs.isEmpty ? "这一天没有请求" : ""
        detail = DetailSpec(title: title, subtitle: sub, records: recs, day: day, hourly: true)
    }

    // MARK: 时段分布

    private var hourSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("时段分布").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
            VStack(alignment: .leading, spacing: 8) {
                HourGrid(perCell: agg.perCell, metric: metric) { row, hour in openCell(row, hour) }
                Text("按星期和小时汇总，颜色越深越忙").font(.system(size: 11)).foregroundStyle(Theme.secondary)
            }
            .padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func openCell(_ row: Int, _ hour: Int) {
        let cal = Calendar.current
        let recs = rangeRecs.filter { r in
            let wd = cal.component(.weekday, from: r.date)
            return (wd - cal.firstWeekday + 7) % 7 == row && cal.component(.hour, from: r.date) == hour
        }
        let names = cal.weekdaySymbols
        let name = names[(cal.firstWeekday - 1 + row) % 7]
        let title = "\(name) \(hour):00–\(hour + 1):00"
        detail = DetailSpec(title: title, subtitle: "统计范围内的所有\(name)", records: recs)
    }

    // MARK: 分组

    private var groups: [UsageGroup] {
        var d: [String: DayStat] = [:]
        for r in rangeRecs { d[groupKey(r), default: DayStat()].add(r) }
        let m = metric
        return d.map { UsageGroup(key: $0.key, stat: $0.value) }.sorted { $0.stat.value(m) > $1.stat.value(m) }
    }

    private func groupKey(_ r: UsageRecord) -> String {
        switch groupKind {
        case 0: return r.model.isEmpty ? "未知模型" : r.model
        case 1: return r.provider.isEmpty ? "未知服务商" : r.provider
        default: return r.kind
        }
    }

    private var groupSection: some View {
        let gs = groups
        let top = gs.first?.stat.value(metric) ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            Text("分布").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
            Picker("分组", selection: $groupKind) {
                Text("模型").tag(0); Text("服务商").tag(1); Text("类型").tag(2)
            }
            .pickerStyle(.segmented)
            .onChange(of: groupKind) { Haptic.select() }
            VStack(spacing: 0) {
                if gs.isEmpty {
                    Text("范围内还没有请求").font(.system(size: 14)).foregroundStyle(Theme.secondary).padding(16)
                }
                ForEach(Array(gs.prefix(10))) { g in
                    GroupRowView(g: g, metric: metric, top: top) { openGroup(g.key) }
                    if g.key != gs.prefix(10).last?.key { Divider().padding(.leading, 14) }
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func openGroup(_ key: String) {
        Haptic.tap()
        let recs = rangeRecs.filter { groupKey($0) == key }
        detail = DetailSpec(title: key, subtitle: "统计范围内", records: recs)
    }

    // MARK: 最近请求

    private var recentSection: some View {
        let recent = Array(rangeRecs.suffix(30).reversed())
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近请求").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                NavigationLink { RecordListPage(records: rangeRecs) } label: {
                    Text("全部 \(rangeRecs.count)").font(.system(size: 13)).foregroundStyle(Theme.accent)
                }
            }
            VStack(spacing: 0) {
                if recent.isEmpty {
                    Text("还没有请求记录。聊天、翻译、绘图等每次请求都会记在这里。")
                        .font(.system(size: 14)).foregroundStyle(Theme.secondary).padding(16)
                }
                ForEach(recent) { r in
                    Button { Haptic.tap(); picked = r } label: { RecordRow(r: r).padding(.horizontal, 14).padding(.vertical, 10) }
                        .buttonStyle(.plain)
                    if r.id != recent.last?.id { Divider().padding(.leading, 32) }
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var footer: some View {
        Text("token 数优先取服务商返回的用量；服务商没有返回时按字数估算，明细里会标“估算”。额度会自动识别各家的查询接口（官方、中转站、自定义 API 都行），识别不了的会注明原因。")
            .font(.system(size: 12)).foregroundStyle(Theme.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
    }
}

// MARK: 小组件

struct StatTile: View {
    let title: String
    let value: String
    var sub: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13)).foregroundStyle(Theme.secondary)
            Text(value).font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.text)
                .lineLimit(1).minimumScaleFactor(0.6)
            if !sub.isEmpty { Text(sub).font(.system(size: 11)).foregroundStyle(Theme.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct GroupRowView: View {
    let g: UsageGroup
    let metric: UsageMetric
    let top: Double
    let onTap: () -> Void

    private var line: String {
        var t = "\(g.stat.count) 次 · ↑\(UF.tok(g.stat.input)) ↓\(UF.tok(g.stat.output))"
        if g.stat.fails > 0 { t += " · 失败 \(g.stat.fails)" }
        return t
    }

    var body: some View {
        let v = g.stat.value(metric)
        let frac: Double = top > 0 ? min(1, v / top) : 0
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(g.key).font(.system(size: 15)).foregroundStyle(Theme.text).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(UF.metric(metric, v)).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.hairline.opacity(0.6))
                        Capsule().fill(Theme.accent).frame(width: max(4, geo.size.width * frac))
                    }
                }
                .frame(height: 5)
                Text(line).font(.system(size: 11)).foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct RecordRow: View {
    let r: UsageRecord

    private var dot: Color {
        if r.stopped { return .orange }
        return r.ok ? Theme.accent : .red
    }

    private var tokText: String {
        if r.total == 0 { return "—" }
        var t = "↑\(UF.tok(r.input)) ↓\(UF.tok(r.output))"
        if r.estimated { t += " ≈" }
        return t
    }

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(dot).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.model.isEmpty ? "未知模型" : r.model)
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                Text("\(r.provider) · \(r.kind) · \(UF.short(r.date))")
                    .font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(tokText).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                Text(UF.dur(r.ms)).font(.system(size: 12)).foregroundStyle(Theme.secondary)
            }
        }
    }
}

// MARK: 额度卡片

struct QuotaCard: View {
    let name: String
    let info: QuotaInfo?
    /// 本机对这家服务商的请求次数和 token 数
    var activity: (count: Int, tokens: Int) = (0, 0)

    /// 站点说“已用 0”，但本机明明发过请求：多半是接口不统计，或每次花费不到 1 分钱
    private func staleHint(_ rows: [QuotaRow]) -> String? {
        guard activity.count > 0,
              let used = rows.first(where: { $0.label.hasSuffix("已用") }),
              used.value.filter({ $0.isNumber }).allSatisfy({ $0 == "0" }) else { return nil }
        return "本机已向这家发了 \(activity.count) 次请求、约 \(UF.tok(activity.tokens)) token，但站点的账单接口返回“已用 0”：它不统计用量（很多中转站如此），或每次花费不到 0.01。真实余额要在 服务商设置 › 获取账户余额 里填系统访问令牌和用户 ID 才能看到。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                if let v = info?.vendor, !v.isEmpty { tag(v) }
                if let p = info?.plan, !p.isEmpty { tag(p) }
                Spacer()
                if info?.loading == true { ProgressView().controlSize(.small) }
                else if let u = info?.updated { Text(UF.ago(u)).font(.system(size: 11)).foregroundStyle(Theme.secondary) }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func tag(_ s: String) -> some View {
        Text(s).font(.system(size: 11)).foregroundStyle(Theme.accent)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Theme.accent.opacity(0.12), in: Capsule())
    }

    @ViewBuilder private var content: some View {
        if let i = info {
            switch i.status {
            case .ok:
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(i.rows) { row in QuotaRowView(row: row) }
                    if let h = staleHint(i.rows) {
                        Label(h, systemImage: "info.circle").font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    if !i.source.isEmpty {
                        Text("来源 \(i.source)").font(.system(size: 10)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                }
            case .unsupported:
                Label(i.message.isEmpty ? "这个服务商不提供额度查询" : i.message, systemImage: "info.circle")
                    .font(.system(size: 13)).foregroundStyle(Theme.secondary)
            case .failed:
                Label(i.message, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 13)).foregroundStyle(.orange)
            case .idle:
                if i.loading { Text("正在查询…").font(.system(size: 13)).foregroundStyle(Theme.secondary) }
            }
        } else {
            Text("正在查询…").font(.system(size: 13)).foregroundStyle(Theme.secondary)
        }
    }
}

struct QuotaRowView: View {
    let row: QuotaRow

    private var barColor: Color {
        guard let f = row.fraction else { return Theme.accent }
        if f > 0.9 { return .red }
        if f > 0.7 { return .orange }
        return Theme.accent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(row.label).font(.system(size: 14)).foregroundStyle(Theme.secondary)
                Spacer(minLength: 8)
                Text(row.value).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
            }
            if let f = row.fraction {
                ProgressView(value: f).tint(barColor)
            }
            if !row.note.isEmpty {
                Text(row.note).font(.system(size: 11)).foregroundStyle(Theme.secondary)
            }
        }
    }
}

// MARK: 日历热力图

struct HeatGrid: View {
    let perDay: [Date: DayStat]
    let metric: UsageMetric
    let weeks: Int
    let selected: Date?
    let onTap: (Date) -> Void

    @State private var avail: CGFloat = 300
    private let gap: CGFloat = 3
    private let labelW: CGFloat = 22

    private var cell: CGFloat {
        let w = avail - labelW - 6
        let c = (w - gap * CGFloat(weeks - 1)) / CGFloat(weeks)
        return min(24, max(7, c.rounded(.down)))
    }

    private func gridStart(_ cal: Calendar, _ today: Date) -> Date {
        let back = cal.date(byAdding: .day, value: -(weeks - 1) * 7, to: today) ?? today
        let off = (cal.component(.weekday, from: back) - cal.firstWeekday + 7) % 7
        return cal.date(byAdding: .day, value: -off, to: back) ?? back
    }

    private func day(_ start: Date, _ col: Int, _ row: Int, _ cal: Calendar) -> Date {
        cal.date(byAdding: .day, value: col * 7 + row, to: start) ?? start
    }

    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let start = gridStart(cal, today)
        let c = cell
        let vals = (0..<(weeks * 7)).compactMap { i -> Double? in
            let d = cal.date(byAdding: .day, value: i, to: start) ?? start
            return d > today ? nil : (perDay[d]?.value(metric) ?? 0)
        }
        let th = HeatMath.thresholds(vals)
        return HStack(alignment: .top, spacing: 6) {
            weekdayLabels(cal, c)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 4) {
                        monthRow(start, c, cal)
                        HStack(alignment: .top, spacing: gap) {
                            ForEach(0..<weeks, id: \.self) { col in
                                column(col, start, today, c, th, cal)
                            }
                            Color.clear.frame(width: 1, height: 1).id("heat-end")
                        }
                    }
                }
                .onAppear { scrollEnd(proxy) }
                .onChange(of: weeks) { scrollEnd(proxy) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GeometryReader { g in Color.clear.preference(key: WidthKey.self, value: g.size.width) })
        .onPreferenceChange(WidthKey.self) { w in if w > 0 { avail = w } }
    }

    private func scrollEnd(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async { proxy.scrollTo("heat-end", anchor: .trailing) }
    }

    private func weekdayLabels(_ cal: Calendar, _ c: CGFloat) -> some View {
        let syms = cal.veryShortWeekdaySymbols
        return VStack(alignment: .trailing, spacing: 0) {
            Color.clear.frame(width: labelW, height: 18)
            VStack(alignment: .trailing, spacing: gap) {
                ForEach(0..<7, id: \.self) { row in
                    Text(row % 2 == 1 ? syms[(cal.firstWeekday - 1 + row) % 7] : "")
                        .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                        .frame(width: labelW, height: c, alignment: .trailing)
                }
            }
        }
    }

    private func monthRow(_ start: Date, _ c: CGFloat, _ cal: Calendar) -> some View {
        HStack(spacing: gap) {
            ForEach(0..<weeks, id: \.self) { col in
                Text(monthLabel(start, col, cal))
                    .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                    .fixedSize()
                    .frame(width: c, height: 14, alignment: .leading)
            }
        }
    }

    private func monthLabel(_ start: Date, _ col: Int, _ cal: Calendar) -> String {
        let d = day(start, col, 0, cal)
        let m = cal.component(.month, from: d)
        if col == 0 { return "\(m)月" }
        let prev = cal.component(.month, from: day(start, col - 1, 0, cal))
        return prev == m ? "" : "\(m)月"
    }

    private func column(_ col: Int, _ start: Date, _ today: Date, _ c: CGFloat, _ th: [Double], _ cal: Calendar) -> some View {
        VStack(spacing: gap) {
            ForEach(0..<7, id: \.self) { row in
                cellView(day(start, col, row, cal), today, c, th)
            }
        }
    }

    @ViewBuilder
    private func cellView(_ d: Date, _ today: Date, _ c: CGFloat, _ th: [Double]) -> some View {
        if d > today {
            Color.clear.frame(width: c, height: c)
        } else {
            let v = perDay[d]?.value(metric) ?? 0
            let shape = RoundedRectangle(cornerRadius: max(2, c * 0.24), style: .continuous)
            shape.fill(HeatMath.color(HeatMath.level(v, th)))
                .frame(width: c, height: c)
                .overlay { if selected == d { shape.stroke(Theme.text, lineWidth: 1.5) } }
                .contentShape(Rectangle())
                .onTapGesture { Haptic.select(); onTap(d) }
        }
    }
}

// MARK: 星期 × 小时

struct HourGrid: View {
    let perCell: [Int: DayStat]
    let metric: UsageMetric
    let onTap: (Int, Int) -> Void

    @State private var avail: CGFloat = 300
    private let gap: CGFloat = 2
    private let labelW: CGFloat = 22

    private var cw: CGFloat {
        let w = avail - labelW - 6
        return max(6, ((w - gap * 23) / 24).rounded(.down))
    }

    var body: some View {
        let cal = Calendar.current
        let syms = cal.shortWeekdaySymbols
        let vals = (0..<168).map { perCell[$0]?.value(metric) ?? 0 }
        let th = HeatMath.thresholds(vals)
        let w = cw
        return HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .trailing, spacing: gap) {
                Color.clear.frame(width: labelW, height: 12)
                ForEach(0..<7, id: \.self) { row in
                    Text(syms[(cal.firstWeekday - 1 + row) % 7])
                        .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .frame(width: labelW, height: 16, alignment: .trailing)
                }
            }
            VStack(alignment: .leading, spacing: gap) {
                HStack(spacing: gap) {
                    ForEach(0..<24, id: \.self) { h in
                        Text(h % 6 == 0 ? "\(h)" : "")
                            .font(.system(size: 9)).foregroundStyle(Theme.secondary)
                            .fixedSize().frame(width: w, height: 12, alignment: .leading)
                    }
                }
                ForEach(0..<7, id: \.self) { row in
                    HStack(spacing: gap) {
                        ForEach(0..<24, id: \.self) { h in
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(HeatMath.color(HeatMath.level(vals[row * 24 + h], th)))
                                .frame(width: w, height: 16)
                                .contentShape(Rectangle())
                                .onTapGesture { Haptic.select(); onTap(row, h) }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GeometryReader { g in Color.clear.preference(key: WidthKey.self, value: g.size.width) })
        .onPreferenceChange(WidthKey.self) { v in if v > 0 { avail = v } }
    }
}

// MARK: 点开方块后的明细

struct DetailSheet: View {
    let spec: DetailSpec
    @Environment(\.dismiss) private var dismiss
    @State private var picked: UsageRecord?

    private struct Hour: Identifiable { let id: Int; let n: Int }

    private var hourly: [Hour] {
        let cal = Calendar.current
        var counts = [Int](repeating: 0, count: 24)
        for r in spec.records { counts[cal.component(.hour, from: r.date)] += 1 }
        return (0..<24).map { Hour(id: $0, n: counts[$0]) }
    }

    private var models: [UsageGroup] {
        var d: [String: DayStat] = [:]
        for r in spec.records { d[r.model.isEmpty ? "未知模型" : r.model, default: DayStat()].add(r) }
        return d.map { UsageGroup(key: $0.key, stat: $0.value) }.sorted { $0.stat.count > $1.stat.count }
    }

    private var sorted: [UsageRecord] { spec.records.sorted { $0.date > $1.date } }

    var body: some View {
        let s = UsageSummary(spec.records)
        NavigationStack {
            List {
                if spec.records.isEmpty {
                    Section {
                        Text(spec.subtitle.isEmpty ? "没有请求" : spec.subtitle)
                            .foregroundStyle(Theme.secondary)
                    }
                } else {
                    Section { tiles(s) }
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                    if spec.hourly {
                        Section("每小时请求数") {
                            Chart(hourly) { h in
                                BarMark(x: .value("小时", h.id), y: .value("请求", h.n))
                                    .foregroundStyle(Theme.accent.gradient).cornerRadius(2)
                            }
                            .chartXScale(domain: -0.5...23.5)
                            .chartXAxis { AxisMarks(values: [0, 6, 12, 18, 23]) { _ in AxisGridLine(); AxisValueLabel() } }
                            .frame(height: 120).padding(.vertical, 4)
                        }
                    }
                    if models.count > 1 {
                        Section("按模型") {
                            ForEach(models.prefix(8)) { g in
                                HStack {
                                    Text(g.key).lineLimit(1)
                                    Spacer()
                                    Text("\(g.stat.count) 次 · \(UF.tok(g.stat.input + g.stat.output))")
                                        .font(.system(size: 13)).foregroundStyle(Theme.secondary)
                                }
                            }
                        }
                    }
                    Section("请求（\(spec.records.count)）") {
                        ForEach(sorted.prefix(200)) { r in
                            Button { Haptic.tap(); picked = r } label: { RecordRow(r: r) }
                                .buttonStyle(.plain)
                        }
                        if spec.records.count > 200 {
                            Text("只显示最近 200 条").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Theme.bg)
            .navigationTitle(spec.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            .navigationDestination(item: $picked) { r in RequestDetailView(r: r) }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func tiles(_ s: UsageSummary) -> some View {
        let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        let okText = s.failed > 0 ? "\(s.ok) 成功 · \(s.failed) 失败" : "\(s.ok) 成功"
        return LazyVGrid(columns: cols, spacing: 10) {
            StatTile(title: "请求", value: "\(s.count)", sub: okText)
            StatTile(title: "总 token", value: UF.tok(s.input + s.output), sub: s.estimated > 0 ? "含 \(s.estimated) 次估算" : "")
            StatTile(title: "输入", value: UF.tok(s.input))
            StatTile(title: "输出", value: UF.tok(s.output))
            StatTile(title: "平均耗时", value: UF.dur(s.avgMs))
            StatTile(title: "平均首字", value: UF.dur(s.avgFirst))
            StatTile(title: "生成速度", value: s.tps > 0 ? String(format: "%.1f tok/s", s.tps) : "—")
            StatTile(title: "工具调用", value: "\(s.tools)")
        }
        .padding(.vertical, 4)
    }
}

// MARK: 单次请求的完整信息

struct RequestDetailView: View {
    let r: UsageRecord
    @Environment(AppStore.self) private var store

    private var status: String {
        if r.stopped { return "已停止" }
        return r.ok ? "成功" : "失败"
    }

    private var convExists: Bool {
        guard let id = r.convID else { return false }
        return store.conversations.contains { $0.id == id }
    }

    private var convTitle: String {
        if let id = r.convID, let c = store.conversations.first(where: { $0.id == id }) { return c.title }
        return r.convTitle
    }

    var body: some View {
        List {
            Section("概况") {
                LabeledContent("时间", value: UF.full(r.date))
                LabeledContent("服务商", value: r.provider.isEmpty ? "—" : r.provider)
                LabeledContent("模型", value: r.model.isEmpty ? "—" : r.model)
                LabeledContent("类型", value: r.kind + (r.local ? "（本地）" : ""))
                LabeledContent("状态", value: status)
            }
            Section {
                LabeledContent("输入", value: "\(r.input)")
                LabeledContent("输出", value: "\(r.output)")
                LabeledContent("合计", value: "\(r.total)")
            } header: { Text("Token") } footer: {
                if r.estimated { Text("这次的 token 数是按字数估算的（服务商没有返回用量）。") }
            }
            Section("耗时") {
                LabeledContent("总耗时", value: UF.dur(r.ms))
                LabeledContent("首字延迟", value: UF.dur(r.firstMs))
                LabeledContent("生成速度", value: r.tps > 0 ? String(format: "%.1f tok/s", r.tps) : "—")
                LabeledContent("工具调用", value: "\(r.tools) 次")
            }
            if r.convID != nil {
                Section("对话") {
                    LabeledContent("标题", value: convTitle.isEmpty ? "—" : convTitle)
                    if convExists {
                        Button {
                            if let id = r.convID { Haptic.confirm(); store.open(id); store.showSettings = false }
                        } label: { Label("打开这个对话", systemImage: "bubble.left") }
                    }
                }
            }
            if !r.error.isEmpty {
                Section("错误信息") {
                    Text(r.error).font(.system(size: 13)).textSelection(.enabled)
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("请求详情").navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 全部请求

struct RecordListPage: View {
    let records: [UsageRecord]
    @State private var query = ""

    private var shown: [UsageRecord] {
        let all = records.reversed()
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return Array(all.prefix(500)) }
        let hit = all.filter { r in
            r.model.lowercased().contains(q) || r.provider.lowercased().contains(q)
                || r.kind.lowercased().contains(q) || r.convTitle.lowercased().contains(q)
        }
        return Array(hit.prefix(500))
    }

    var body: some View {
        List {
            ForEach(shown) { r in
                NavigationLink { RequestDetailView(r: r) } label: { RecordRow(r: r) }
            }
            if shown.count >= 500 {
                Text("只显示最近 500 条，可以用搜索缩小范围").font(.system(size: 12)).foregroundStyle(Theme.secondary)
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("全部请求").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索模型、服务商、对话")
    }
}
