import SwiftUI

/// 上下文记忆（agentmemory）：状态、浏览/搜索、过期、手动操作。
/// 记忆服务只在服务器本机监听；所有请求经 SSH 在服务器上发出，密钥由服务器读取，客户端不保存，也不写日志。
struct MemoryView: View {
    @State private var dev = DevServer.shared
    @State private var online: Bool?
    @State private var counts = ""
    @State private var items: [Mem] = []
    @State private var query = ""
    @State private var project = ""
    @State private var loading = false
    @State private var err: String?
    @State private var showAdd = false
    @State private var showSettings = false
    @State private var detail: Mem?

    struct Mem: Identifiable, Hashable {
        let id: String, title: String, type: String, snippet: String, project: String, agent: String, channel: String, created: String, forgetAfter: String
        var expiry: Date? { forgetAfter.isEmpty ? nil : MemoryView.iso(forgetAfter) }
    }

    nonisolated static func iso(_ s: String) -> Date? {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]; return f.date(from: s)
    }

    private var projects: [String] { Array(Set(items.map(\.project).filter { !$0.isEmpty })).sorted() }

    var body: some View {
        List {
            Section {
                statusRow("记忆服务", online == nil ? "检查中…" : (online == true ? "在线 \(counts)" : "离线"), online)
                statusRow("Claude Code 接入", dev.status.map { $0.amClaude ? "已接入" : "未发现" } ?? "—", dev.status?.amClaude)
                statusRow("Hermes 接入", dev.status.map { $0.amHermes ? "已接入" : "未发现" } ?? "—", dev.status?.amHermes)
            } header: { Text("状态") }

            Section {
                if !projects.isEmpty {
                    Picker("项目", selection: $project) { Text("全部").tag(""); ForEach(projects, id: \.self) { Text($0).tag($0) } }
                }
                if loading { ProgressView() }
                if let e = err { Text(e).font(.footnote).foregroundStyle(.red) }
                ForEach(items) { m in
                    Button { detail = m } label: { row(m) }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { Task { await delete([m.id]) } } label: { Label("删除", systemImage: "trash") }
                            if m.expiry != nil { Button { Task { await permanent(m) } } label: { Label("永久", systemImage: "infinity") }.tint(.blue) }
                        }
                }
            } header: { Text("记忆（\(items.count)）") }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .searchable(text: $query, prompt: "搜索记忆").onSubmit(of: .search) { Task { await load() } }
        .onChange(of: project) { _, _ in Task { await load() } }
        .navigationTitle("上下文记忆").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showAdd = true } label: { Image(systemName: "plus") }
                Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
            }
        }
        .sheet(isPresented: $showAdd) { AddMemorySheet(projects: projects) { await load() }.popup() }
        .sheet(isPresented: $showSettings) { MemorySettingsSheet(projects: projects) { await load() }.popup() }
        .sheet(item: $detail) { m in MemoryDetail(mem: m).popup() }
        .task { await health(); await load() }
        .refreshable { await health(); await load() }
    }

    private func statusRow(_ t: String, _ v: String, _ ok: Bool?) -> some View {
        HStack {
            Text(t)
            Spacer()
            Text(v).foregroundStyle(ok == nil ? Theme.secondary : (ok! ? Color.green : Color.red))
        }
    }

    private func row(_ m: Mem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(m.title).font(.system(size: 16)).foregroundStyle(Theme.text).lineLimit(2)
            HStack(spacing: 8) {
                tag(Self.agentName(m.agent, m.channel))
                if !m.project.isEmpty { tag(m.project) }
                tag(Self.remaining(m.expiry), accent: m.expiry == nil)
            }
        }
    }

    private func tag(_ s: String, accent: Bool = false) -> some View {
        Text(s).font(.system(size: 11)).foregroundStyle(accent ? Theme.accent : Theme.secondary).lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 2).background(Theme.userBubble.opacity(0.7), in: Capsule())
    }

    nonisolated static func agentName(_ id: String, _ channel: String) -> String {
        let l = id.lowercased()
        if l.contains("claude") { return "Claude Code" }
        if l.contains("hermes") { return "Hermes" }
        return id.isEmpty ? (channel.isEmpty ? "未知来源" : channel) : id
    }

    nonisolated static func remaining(_ d: Date?) -> String {
        guard let d else { return "永久保留" }
        let s = d.timeIntervalSinceNow
        if s <= 0 { return "已到期，待清理" }
        let days = Int(s / 86400), hrs = Int(s.truncatingRemainder(dividingBy: 86400) / 3600)
        return days > 0 ? "剩 \(days) 天 \(hrs) 小时" : (hrs > 0 ? "剩 \(hrs) 小时" : "剩不到 1 小时")
    }

    private func health() async {
        do {
            let r = try await dev.run(["op": "am_health"])
            online = (r["code"] as? Int) == 200
            let c = r["counts"] as? [String: Any]
            if let t = c?["total"] as? Int { counts = "· \(t) 条" } else { counts = "" }
        } catch { online = false; err = error.localizedDescription }
    }

    private func load() async {
        loading = true; defer { loading = false }
        do {
            let r = try await dev.run(["op": "am_list", "q": query, "project": project, "limit": 200])
            if let e = r["error"] as? String { err = e; items = []; return }
            err = nil
            items = (r["memories"] as? [[String: Any]] ?? []).map {
                Mem(id: $0["id"] as? String ?? "", title: $0["title"] as? String ?? "", type: $0["type"] as? String ?? "", snippet: $0["snippet"] as? String ?? "",
                    project: $0["project"] as? String ?? "", agent: $0["agent"] as? String ?? "", channel: $0["channel"] as? String ?? "",
                    created: $0["created"] as? String ?? "", forgetAfter: $0["forgetAfter"] as? String ?? "")
            }
        } catch { err = error.localizedDescription }
    }

    private func delete(_ ids: [String]) async {
        do { _ = try await dev.run(["op": "am_delete", "ids": ids]); await load() } catch { err = error.localizedDescription }
    }

    private func permanent(_ m: Mem) async {
        do {
            let r = try await dev.run(["op": "am_permanent", "id": m.id])
            if (r["ok"] as? Bool) != true { err = r["error"] as? String }
            await load()
        } catch { err = error.localizedDescription }
    }
}

private struct MemoryDetail: View {
    let mem: MemoryView.Mem
    var body: some View {
        NavigationStack {
            Form {
                Section { Text(mem.snippet).textSelection(.enabled) } header: { Text(mem.title) }
                Section {
                    LabeledContent("来源", value: MemoryView.agentName(mem.agent, mem.channel))
                    LabeledContent("项目", value: mem.project.isEmpty ? "—" : mem.project)
                    LabeledContent("类型", value: mem.type)
                    LabeledContent("有效期", value: MemoryView.remaining(mem.expiry))
                }
            }.scrollContentBackground(.hidden).background(Theme.bg).navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct AddMemorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var dev = DevServer.shared
    let projects: [String]
    let done: () async -> Void
    @State private var content = ""
    @State private var project = ""
    @State private var forever = false
    @State private var err: String?

    var body: some View {
        NavigationStack {
            Form {
                Section { TextEditor(text: $content).frame(minHeight: 140) } header: { Text("内容") }
                Section {
                    TextField("项目（可选）", text: $project).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Toggle("永久保留", isOn: $forever)
                } footer: { Text(forever ? "不会自动清理。" : "保留 \(dev.ttlDays) 天后自动清理（可在记忆设置里改）。") }
                if let e = err { Text(e).foregroundStyle(.red).font(.footnote) }
            }
            .scrollContentBackground(.hidden).background(Theme.bg).navigationTitle("新增记忆").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        Task {
                            var p: [String: Any] = ["op": "am_remember", "content": content, "agentId": "client"]
                            if !project.isEmpty { p["project"] = project }
                            if !forever { p["ttlDays"] = dev.ttlDays }
                            do {
                                let r = try await dev.run(p)
                                if (r["ok"] as? Bool) == true { await done(); dismiss() } else { err = r["error"] as? String }
                            } catch { err = error.localizedDescription }
                        }
                    }.disabled(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

private struct MemorySettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var dev = DevServer.shared
    let projects: [String]
    let done: () async -> Void
    @State private var msg: String?
    @State private var clearProject = ""
    @State private var pending: Int?
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper("记忆保留 \(dev.ttlDays) 天", value: $dev.ttlDays, in: 1...365)
                    Button("对没有期限的记忆套用 \(dev.ttlDays) 天") {
                        Task {
                            do { let r = try await dev.run(["op": "am_ttl_all", "ttlDays": dev.ttlDays]); msg = "已更新 \(r["updated"] as? Int ?? 0) 条"; await done() }
                            catch { msg = error.localizedDescription }
                        }
                    }
                    Button("现在清理到期记忆") {
                        Task {
                            do { let r = try await dev.run(["op": "am_sweep"]); msg = (r["code"] as? Int) == 200 ? "已执行自动遗忘" : "执行失败"; await done() }
                            catch { msg = error.localizedDescription }
                        }
                    }
                } header: { Text("记忆过期") } footer: { Text("agentmemory 的过期是每条记忆自己的 ttlDays，到期由它的自动遗忘清理（默认每小时扫一次）。这里的天数用于客户端新增和交接时存的记忆；agent 自己自动记的记忆没有期限，可用上面的按钮统一套用。这和 Claude Code 的会话记录保留（cleanupPeriodDays）无关。") }

                Section {
                    Picker("项目", selection: $clearProject) { Text("选择…").tag(""); ForEach(projects, id: \.self) { Text($0).tag($0) } }
                    Button("清空这个项目的记忆…", role: .destructive) {
                        Task {
                            do {
                                let r = try await dev.run(["op": "am_bulk", "project": clearProject, "dryRun": true])
                                let resp = r["resp"] as? [String: Any]
                                pending = (resp?["deleted"] as? Int) ?? (resp?["count"] as? Int) ?? (resp?["wouldDelete"] as? Int) ?? 0
                                confirm = true
                            } catch { msg = error.localizedDescription }
                        }
                    }.disabled(clearProject.isEmpty)
                } header: { Text("清空") }

                if let m = msg { Text(m).font(.footnote).foregroundStyle(Theme.secondary) }
            }
            .scrollContentBackground(.hidden).background(Theme.bg).navigationTitle("记忆设置").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            .alert("确认清空「\(clearProject)」？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) {
                    Task {
                        do { _ = try await dev.run(["op": "am_bulk", "project": clearProject, "dryRun": false]); msg = "已清空"; await done() }
                        catch { msg = error.localizedDescription }
                    }
                }
            } message: { Text("将删除这个项目的全部记忆（预计 \(pending ?? 0) 条），不能撤销。") }
        }
    }
}
