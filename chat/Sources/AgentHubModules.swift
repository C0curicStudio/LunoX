import SwiftUI

// Hermes 模块（插件）、资料库、助手记忆（客户端文档第 8、9 节）。
//   GET  /api/hermes/modules                      → items[{id,name,version,enabled,status,source,description}]
//   POST /api/hermes/modules/{id}/audit           → {doctor, securityAudit, passed}   启用前先审计
//   POST /api/hermes/modules/{id}/enable {"confirm":true} / disable
//   GET  /api/hermes/library                      → {index, tree[{path,dir,size,children}]}
//   GET/PUT /api/hermes/library/file              只能 .md / .txt，≤200KB；已存在要 overwrite:true，否则 409 exists
//   GET  /api/hermes/memory?q=                    搜索助手的长期记忆

private struct ModErr: View {
    let text: String?
    var body: some View { if let text, !text.isEmpty { Text(text).font(.system(size: 13)).foregroundStyle(.red).textSelection(.enabled) } }
}

// MARK: 模块

struct HubModulesView: View {
    @Environment(HubModel.self) private var hub
    @State private var sel: JObj?

    private var items: [JObj] { hub.lists["hmodules"] ?? [] }

    var body: some View {
        List {
            ModErr(text: hub.errors["hmodules"])
            ForEach(Array(items.enumerated()), id: \.offset) { _, m in
                Button { sel = m } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.s("name", "id") ?? "（未命名）").font(.system(size: 16)).foregroundStyle(Theme.text)
                            if let d = m.s("description") { Text(d).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(2) }
                        }
                        Spacer(minLength: 8)
                        Text(m.b("enabled") == true ? "已启用" : "未启用").font(.system(size: 12))
                            .foregroundStyle(m.b("enabled") == true ? Color.green : Theme.secondary)
                    }
                }.buttonStyle(.plain)
            }
        }
        .hubPage("Hermes 模块")
        .sheet(item: Binding(get: { sel.map { ModSel(m: $0) } }, set: { sel = $0?.m })) { s in
            HubModuleDetail(module: s.m) { sel = nil; Task { await load() } }.presentationDetents([.medium, .large])
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async { await hub.load("hmodules", HubPath.modules, keys: ["items", "modules", "data"]) }
}

private struct ModSel: Identifiable { let m: JObj; var id: String { m.s("id", "name") ?? UUID().uuidString } }

struct HubModuleDetail: View {
    @Environment(HubModel.self) private var hub
    let module: JObj
    var done: () -> Void
    @State private var audit: JObj?
    @State private var busy = false
    @State private var err: String?
    @State private var confirm = false

    private var id: String { module.s("id", "name") ?? "" }
    private var enabled: Bool { module.b("enabled") == true }
    private var forbidden: Bool { id == "mcp-serve" }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(module.s("description") ?? "（没有说明）").font(.system(size: 14))
                    LabeledContent("版本", value: module.s("version") ?? "—")
                    LabeledContent("来源", value: module.s("source") ?? "—")
                }
                if forbidden {
                    Section { Text("这个模块被后端禁止启用：它能让别的程序用你的账号代发消息。").font(.system(size: 13)).foregroundStyle(.orange) }
                } else if enabled {
                    Section { Button("停用", role: .destructive) { Task { await post("disable", nil) } }.disabled(busy) }
                } else {
                    Section("启用前先审计") {
                        Button { Task { await runAudit() } } label: { Text(busy && audit == nil ? "审计中…" : "运行审计") }.disabled(busy)
                        if let a = audit {
                            LabeledContent("结果", value: a.b("passed") == true ? "通过" : "未通过")
                            if let t = a["doctor"] { Text("doctor\n" + hubPretty(t)).font(.system(size: 12, design: .monospaced)).textSelection(.enabled) }
                            if let t = a["securityAudit"] { Text("安全审计\n" + hubPretty(t)).font(.system(size: 12, design: .monospaced)).textSelection(.enabled) }
                        }
                        Button("启用") { confirm = true }.disabled(busy || audit?.b("passed") != true)
                    }
                }
                ModErr(text: err)
            }
            .hubPage(module.s("name", "id") ?? "模块")
            .confirmationDialog("确认启用「\(module.s("name", "id") ?? "")」？", isPresented: $confirm, titleVisibility: .visible) {
                Button("启用") { Task { await post("enable", ["confirm": true]) } }
            } message: { Text("已看过审计结果。") }
        }
    }

    private func runAudit() async {
        busy = true; defer { busy = false }
        do {
            let v = try await hub.request("POST", HubPath.modules + "/" + enc + "/audit", body: [:] as JObj, timeout: 90).value
            audit = (v as? JObj) ?? ["doctor": v]
            err = nil
        } catch { err = error.localizedDescription }
    }

    private var enc: String { id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id }

    private func post(_ action: String, _ body: JObj?) async {
        busy = true; defer { busy = false }
        do {
            _ = try await hub.request("POST", HubPath.modules + "/" + enc + "/" + action, body: body ?? [:] as JObj, timeout: 60)
            Haptic.success(); done()
        } catch { err = error.localizedDescription }
    }
}

// MARK: 助手记忆 + 资料库

struct HubHermesMemoryView: View {
    @Environment(HubModel.self) private var hub
    @State private var q = ""
    @State private var results: [JObj] = []
    @State private var raw: String?
    @State private var err: String?
    @State private var busy = false

    var body: some View {
        List {
            Section("搜索助手的长期记忆") {
                HStack {
                    TextField("关键词", text: $q).submitLabel(.search).onSubmit { Task { await search() } }
                    Button { Task { await search() } } label: { Image(systemName: "magnifyingglass") }.disabled(busy || q.isEmpty)
                }
                ModErr(text: err)
                ForEach(Array(results.enumerated()), id: \.offset) { _, r in
                    Text(r.s("text", "content", "body", "memory", "title") ?? hubPretty(r)).font(.system(size: 14)).textSelection(.enabled)
                }
                if results.isEmpty, let raw { Text(raw).font(.system(size: 13)).foregroundStyle(Theme.secondary).textSelection(.enabled) }
            }
            Section {
                NavigationLink { HubLibraryView() } label: { Label("资料库文件", systemImage: "books.vertical") }
            } header: { Text("资料库") } footer: { Text("资料库只放 .md / .txt。不要放密码、证件号。") }
        }
        .hubPage("助手记忆与资料")
    }

    private func search() async {
        busy = true; defer { busy = false }
        err = nil; raw = nil
        do {
            let v = try await hub.request("GET", HubPath.hermesMemory, query: ["q": q]).value
            results = hubItems(v, ["items", "results", "memories", "data"])
            if results.isEmpty { raw = "没有找到相关记忆" }
        } catch { err = error.localizedDescription }
    }
}

private struct LibRow: Identifiable { let id = UUID(); let path: String; let name: String; let dir: Bool; let depth: Int; let size: Int? }

struct HubLibraryView: View {
    @Environment(HubModel.self) private var hub
    @State private var rows: [LibRow] = []
    @State private var index = ""
    @State private var err: String?
    @State private var newPath = ""
    @State private var creating = false

    var body: some View {
        List {
            ModErr(text: err)
            if !index.isEmpty {
                Section("说明") { Text(index).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(8) }
            }
            Section("文件") {
                if rows.isEmpty { Text("还没有文件").foregroundStyle(Theme.secondary) }
                ForEach(rows) { r in
                    if r.dir {
                        Label(r.name, systemImage: "folder").padding(.leading, CGFloat(r.depth) * 16).foregroundStyle(Theme.secondary)
                    } else {
                        NavigationLink { HubLibraryFile(path: r.path, isNew: false) } label: {
                            Label(r.name, systemImage: "doc.text").padding(.leading, CGFloat(r.depth) * 16)
                        }
                    }
                }
            }
            Section {
                TextField("新文件路径，如 个人资料/课程表.md", text: $newPath).textInputAutocapitalization(.never).autocorrectionDisabled()
                NavigationLink { HubLibraryFile(path: newPath, isNew: true) } label: { Text("新建") }
                    .disabled(!(newPath.hasSuffix(".md") || newPath.hasSuffix(".txt")))
            }
        }
        .hubPage("资料库")
        .task { await load() }
        .refreshable { await load() }
    }

    private func flatten(_ nodes: [JObj], _ depth: Int) -> [LibRow] {
        var out: [LibRow] = []
        for n in nodes {
            let path = n.s("path") ?? ""
            let isDir = n.b("dir") == true
            out.append(LibRow(path: path, name: (path as NSString).lastPathComponent, dir: isDir, depth: depth, size: n.i("size")))
            if let c = n["children"] as? [Any] { out += flatten(c.compactMap { $0 as? JObj }, depth + 1) }
        }
        return out
    }

    private func load() async {
        do {
            let v = try await hub.request("GET", HubPath.library).value
            let j = (v as? JObj) ?? [:]
            index = j.s("index") ?? ""
            rows = flatten((j["tree"] as? [Any])?.compactMap { $0 as? JObj } ?? [], 0)
            err = nil
        } catch { err = error.localizedDescription }
    }
}

struct HubLibraryFile: View {
    @Environment(HubModel.self) private var hub
    @Environment(\.dismiss) private var dismiss
    let path: String
    let isNew: Bool
    @State private var text = ""
    @State private var loaded = false
    @State private var err: String?
    @State private var busy = false
    @State private var overwrite = false
    @State private var askOverwrite = false

    var body: some View {
        VStack(spacing: 10) {
            TextEditor(text: $text).font(.system(size: 15)).padding(8)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
            ModErr(text: err)
        }
        .padding(14).background(Theme.bg)
        .navigationTitle((path as NSString).lastPathComponent).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(busy ? "保存中…" : "保存") { if isNew { Task { await save(false) } } else { askOverwrite = true } }.disabled(busy || text.utf8.count > 200_000) } }
        .confirmationDialog("覆盖这个文件？", isPresented: $askOverwrite, titleVisibility: .visible) {
            Button("覆盖保存", role: .destructive) { Task { await save(true) } }
        }
        .task { await load() }
    }

    private func load() async {
        guard !isNew, !loaded else { return }
        do {
            let v = try await hub.request("GET", HubPath.library + "/file", query: ["path": path]).value
            text = (v as? JObj)?.s("text") ?? ""
            loaded = true
        } catch { err = error.localizedDescription }
    }

    private func save(_ overwrite: Bool) async {
        busy = true; defer { busy = false }
        do {
            _ = try await hub.request("PUT", HubPath.library + "/file", body: ["path": path, "text": text, "overwrite": overwrite] as JObj)
            Haptic.success(); dismiss()
        } catch { err = error.localizedDescription }
    }
}
