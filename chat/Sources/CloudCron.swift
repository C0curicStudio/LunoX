import SwiftUI

// 云端定时任务：Hermes 的任务走 /api/hermes/cron，Claude Code 的任务写在服务器 crontab（经 SSH）。
// 可以选 agent、模型、时间和提示词。

struct CloudJob: Identifiable, Hashable {
    var id: String
    var agent: String          // "hermes" / "cc"
    var name: String
    var schedule: String
    var prompt: String
    var model: String
    var enabled: Bool
    var next: String
}

@MainActor @Observable
final class CloudCronModel {
    var jobs: [CloudJob] = []
    var loading = false
    var error: String?

    private static func schedText(_ v: Any?) -> String {
        if let s = J.str(v) { return s }
        if let d = v as? [String: Any] { return J.pick(d, ["expr", "cron", "display", "text", "value"]) ?? "" }
        return ""
    }

    private static func nextText(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        guard let d = J.date(raw) else { return raw }
        let f = DateFormatter(); f.dateFormat = "M月d日 HH:mm"
        return f.string(from: d)
    }

    /// only: "hermes"（Lunos）或 "cc"（普通聊天窗口里的 Claude Code），nil 两种都列
    var only: String?

    func refresh(_ store: AppStore) async {
        loading = true; defer { loading = false }
        var out: [CloudJob] = []
        var errs: [String] = []
        if only != "cc", let c = store.hubClient {
            do {
                let d = try await c.ok("GET", "/api/hermes/cron")
                let root = J.parse(d)
                for (i, r) in J.list(root, keys: ["jobs", "items", "data", "list"]).enumerated() {
                    let st = (J.pick(r, ["state", "status"]) ?? "").lowercased()
                    let on: Bool = (r["enabled"] as? Bool) ?? (r["paused"] as? Bool).map { !$0 } ?? !(st.contains("pause") || st == "disabled")
                    out.append(CloudJob(id: J.pick(r, ["id", "job_id"]) ?? "h\(i)", agent: "hermes",
                                        name: J.pick(r, ["name", "title"]) ?? "任务", schedule: Self.schedText(r["schedule"]),
                                        prompt: J.pick(r, ["prompt", "instruction", "task"]) ?? "", model: J.pick(r, ["model", "provider"]) ?? "",
                                        enabled: on, next: Self.nextText(J.pick(r, ["nextRunAt", "next_run_at", "nextRun", "next_run", "next"]) ?? "")))
                }
            } catch { errs.append("Hermes：" + HubClient.explain(error)) }
        }
        if only != "hermes", DevServer.shared.configured {
            do {
                await Tailscale.shared.ensureRunning()
                let r = try await DevServer.shared.run(["op": "cc_cron_list"])
                for j in r["jobs"] as? [[String: Any]] ?? [] {
                    out.append(CloudJob(id: j["id"] as? String ?? "", agent: "cc", name: j["name"] as? String ?? "任务",
                                        schedule: j["schedule"] as? String ?? "", prompt: j["prompt"] as? String ?? "",
                                        model: j["model"] as? String ?? "", enabled: j["enabled"] as? Bool ?? false, next: ""))
                }
            } catch { errs.append("Claude Code：" + error.localizedDescription) }
        }
        jobs = out
        error = errs.isEmpty ? nil : errs.joined(separator: "\n")
    }

    /// 新建 / 修改。新建默认暂停，回到列表后自己打开。
    func save(_ store: AppStore, _ j: CloudJob, isNew: Bool, providerID: String?) async {
        do {
            if j.agent == "hermes" {
                guard let c = store.hubClient else { throw HubError("还没连接云端") }
                var body: [String: Any] = ["schedule": j.schedule, "name": j.name]
                if !j.prompt.isEmpty { body["prompt"] = j.prompt }
                if isNew {
                    if let providerID { body["provider"] = providerID }
                    if !j.model.isEmpty { body["model"] = j.model }
                    _ = try await c.ok("POST", "/api/hermes/cron", body: body)
                } else {
                    body["timezone"] = "Asia/Shanghai"
                    _ = try await c.ok("POST", "/api/hermes/cron/\(j.id)/edit", body: body)
                }
            } else {
                await Tailscale.shared.ensureRunning()
                var p: [String: Any] = ["op": "cc_cron_set", "name": j.name, "schedule": j.schedule, "prompt": j.prompt, "model": j.model, "enabled": false]
                if !isNew { p["id"] = j.id }
                let r = try await DevServer.shared.run(p)
                if let e = r["error"] as? String { throw HubError(e) }
            }
            error = nil
        } catch { self.error = HubClient.explain(error) }
        await refresh(store)
    }

    func act(_ store: AppStore, _ j: CloudJob, _ action: String) async {
        do {
            if j.agent == "hermes" {
                guard let c = store.hubClient else { return }
                _ = try await c.ok("POST", "/api/hermes/cron/\(j.id)/\(action)", body: [String: String]())
            } else {
                await Tailscale.shared.ensureRunning()
                let r = try await DevServer.shared.run(["op": "cc_cron_act", "id": j.id, "action": action])
                if let e = r["error"] as? String { throw HubError(e) }
            }
            Haptic.success(); error = nil
        } catch { self.error = HubClient.explain(error) }
        await refresh(store)
    }
}

struct CloudCronHub: View {
    @Environment(AppStore.self) private var store
    var only: String? = nil
    @State private var model = CloudCronModel()
    @State private var editing: CloudJob?
    @State private var isNew = false

    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 6) {
                Text("云端定时任务").font(.system(size: 28, weight: .bold)).foregroundStyle(Theme.text)
                Text(only == "hermes" ? "到点由服务器上的 Hermes 自己执行，不需要 App 在前台，结果发到 Lunos 收件箱。" : (only == "cc" ? "到点由服务器上的 Claude Code 自己执行，不需要 App 在前台，输出保存在服务器上。" : "到点由服务器上的 Hermes 或 Claude Code 自己执行，不需要 App 在前台。Hermes 的结果发到 Lunos 收件箱。"))
                    .font(.system(size: 15)).foregroundStyle(Theme.secondary)
            }.listRowBackground(Color.clear)
            if let e = model.error { Text(e).font(.footnote).foregroundStyle(.red).listRowBackground(Color.clear) }
            if model.jobs.isEmpty && !model.loading {
                Text("还没有云端定时任务。点下面的“新建任务”。新建的任务默认是暂停的，建好后在列表里打开。")
                    .font(.system(size: 14)).foregroundStyle(Theme.secondary).listRowBackground(Color.clear)
            }
            ForEach(model.jobs) { j in row(j) }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
        .overlay { if model.loading && model.jobs.isEmpty { ProgressView() } }
        .safeAreaInset(edge: .bottom) {
            BottomButton(title: "新建任务", icon: "plus") {
                isNew = true
                editing = CloudJob(id: "", agent: only ?? (store.hubClient != nil ? "hermes" : "cc"), name: "", schedule: "0 8 * * *", prompt: "", model: "", enabled: false, next: "")
            }
        }
        .sheet(item: $editing) { j in
            CloudJobEditor(job: j, isNew: isNew, only: only) { saved, pid in
                Task { await model.save(store, saved, isNew: isNew, providerID: pid) }
            }.presentationDetents([.large])
        }
        .task { model.only = only; await model.refresh(store) }
        .refreshable { await model.refresh(store) }
    }

    private func row(_ j: CloudJob) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(j.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(j.agent == "hermes" ? "Hermes" : "Claude Code").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.accent)
                        .padding(.horizontal, 6).padding(.vertical, 1).background(Theme.accent.opacity(0.14), in: Capsule())
                }
                Text(j.schedule + (j.model.isEmpty ? "" : " · " + j.model)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.secondary).lineLimit(1)
                if !j.next.isEmpty { Text("下次：" + j.next).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            Toggle("", isOn: Binding(get: { j.enabled }, set: { v in Task { await model.act(store, j, v ? "resume" : "pause") } })).labelsHidden()
        }
        .contentShape(Rectangle())
        .onTapGesture { isNew = false; editing = j }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { Task { await model.act(store, j, "remove") } } label: { Label("删除", systemImage: "trash") }
            Button { Task { await model.act(store, j, "run") } } label: { Label("立即运行", systemImage: "play.fill") }.tint(.green)
        }
    }
}

struct CloudJobEditor: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var job: CloudJob
    let isNew: Bool
    var only: String? = nil
    let onSave: (CloudJob, String?) -> Void
    @State private var providerID: String?
    @State private var hub = HubModel.shared
    @State private var spec: CronSpec

    init(job: CloudJob, isNew: Bool, only: String? = nil, onSave: @escaping (CloudJob, String?) -> Void) {
        _job = State(initialValue: job)
        self.isNew = isNew
        self.only = only
        self.onSave = onSave
        _spec = State(initialValue: CronSpec.parse(job.schedule))
    }

    private var timeBinding: Binding<Date> {
        Binding(get: { Calendar.current.date(from: DateComponents(hour: spec.hour, minute: spec.minute)) ?? Date() },
                set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); spec.hour = c.hour ?? 0; spec.minute = c.minute ?? 0 })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $job.name)
                    Picker("Agent", selection: $job.agent) {
                        if only != "cc", store.hubClient != nil { Text("Hermes").tag("hermes") }
                        if only != "hermes", DevServer.shared.configured { Text("Claude Code").tag("cc") }
                    }.disabled(!isNew)
                    if job.agent == "hermes" {
                        Picker("模型（云端供应商）", selection: Binding(get: { providerID ?? "" }, set: { providerID = $0.isEmpty ? nil : $0 })) {
                            Text("默认").tag("")
                            ForEach(hub.rows) { Text($0.name).tag($0.id) }
                        }.disabled(!isNew)
                    } else {
                        TextField("模型（留空用默认，如 sonnet / opus）", text: $job.model).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(!isNew)
                    }
                } footer: {
                    Text(job.agent == "hermes" ? "模型在新建时指定；已有任务只能改时间、名称和提示词。" : "Claude Code 的任务由服务器 crontab 执行，输出保存在服务器 ~/.luno/cron/ 下。")
                }
                Section {
                    Picker("重复", selection: $spec.kind) {
                        Text("每天").tag(0); Text("工作日").tag(1); Text("每周").tag(2); Text("每小时").tag(3); Text("自定义").tag(4)
                    }
                    if spec.kind <= 2 {
                        DatePicker("时间", selection: timeBinding, displayedComponents: .hourAndMinute).datePickerStyle(.wheel).labelsHidden().frame(maxWidth: .infinity)
                    }
                    if spec.kind == 2 {
                        HStack(spacing: 6) {
                            ForEach(0..<7, id: \.self) { d in
                                let on = spec.weekdays.contains(d)
                                Button {
                                    if on, spec.weekdays.count > 1 { spec.weekdays.remove(d) } else { spec.weekdays.insert(d) }
                                } label: {
                                    Text(CronSpec.dayNames[d]).font(.system(size: 15, weight: .medium))
                                        .frame(maxWidth: .infinity).frame(height: 40)
                                        .foregroundStyle(on ? Theme.onAccent : Theme.text)
                                        .background(on ? Theme.accent : Theme.userBubble, in: Circle())
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    if spec.kind == 3 { Stepper("每小时的第 \(spec.minute) 分", value: $spec.minute, in: 0...59) }
                    if spec.kind == 4 {
                        TextField("cron 表达式，如 40 19 * * *", text: $spec.raw).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                    }
                } header: { Text("时间（上海时区）") } footer: { Text("将生成：" + spec.expr) }
                Section("提示词") {
                    TextEditor(text: $job.prompt).frame(minHeight: 140)
                }
            }
            .navigationTitle(isNew ? "新建云端任务" : "编辑任务").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        job.name = job.name.trimmingCharacters(in: .whitespaces).isEmpty ? "任务" : job.name
                        job.schedule = spec.expr
                        onSave(job, providerID); dismiss()
                    }.disabled(spec.expr.split(separator: " ").count != 5 || (isNew && job.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
            .task { await hub.refresh(store.hubProvider) }
        }
    }
}

/// 时间选择器 ⇄ cron 表达式
struct CronSpec: Equatable {
    static let dayNames = ["日", "一", "二", "三", "四", "五", "六"]
    var kind = 0              // 0 每天  1 工作日  2 每周  3 每小时  4 自定义
    var hour = 8
    var minute = 0
    var weekdays: Set<Int> = [1]
    var raw = ""

    var expr: String {
        switch kind {
        case 0: return "\(minute) \(hour) * * *"
        case 1: return "\(minute) \(hour) * * 1-5"
        case 2: return "\(minute) \(hour) * * " + weekdays.sorted().map(String.init).joined(separator: ",")
        case 3: return "\(minute) * * * *"
        default: return raw.trimmingCharacters(in: .whitespaces)
        }
    }

    static func parse(_ s: String) -> CronSpec {
        var c = CronSpec(); c.raw = s
        let p = s.split(separator: " ").map(String.init)
        guard p.count == 5, let m = Int(p[0]), p[2] == "*", p[3] == "*" else { c.kind = 4; return c }
        c.minute = m
        if p[1] == "*", p[4] == "*" { c.kind = 3; return c }
        guard let h = Int(p[1]) else { c.kind = 4; return c }
        c.hour = h
        if p[4] == "*" { c.kind = 0 }
        else if p[4] == "1-5" { c.kind = 1 }
        else {
            let ds = p[4].split(separator: ",").compactMap { Int($0) }
            if !ds.isEmpty, ds.count == p[4].split(separator: ",").count, ds.allSatisfy({ (0...6).contains($0) }) { c.kind = 2; c.weekdays = Set(ds) }
            else { c.kind = 4 }
        }
        return c
    }
}
