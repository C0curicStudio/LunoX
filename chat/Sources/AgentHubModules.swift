import SwiftUI
import WebKit
import Network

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

// MARK: 邮件（客户端自己展示收件箱）
//   POST /api/hermes/mail/list {account, limit, unseenOnly} → {items:[{uid,from,subject,date}]}
//   POST /api/hermes/mail/read {account, uid}               → {from,to,subject,date,messageId,text}（正文 ≤8000 字，不会标已读）
// 邮件内容是外部数据，界面标“来自外部”。

struct HubMailView: View {
    @Environment(HubModel.self) private var hub
    @State private var account = ""
    @State private var unseen = true
    @State private var items: [JObj] = []
    @State private var err: String?
    @State private var loading = false

    private var accounts: [JObj] { (hub.lists["accounts"] ?? []).filter { $0.s("kind") == "email" } }

    var body: some View {
        List {
            if accounts.isEmpty {
                Section {
                    Text("还没有邮箱账号").foregroundStyle(Theme.secondary)
                    NavigationLink { HubEmailConnect() } label: { Label("添加邮箱", systemImage: "plus") }
                }
            } else {
                Section {
                    Picker("账号", selection: $account) {
                        ForEach(Array(accounts.enumerated()), id: \.offset) { _, a in
                            Text(a.s("label", "address", "id") ?? "").tag(a.s("id") ?? "")
                        }
                    }
                    Toggle("只看未读", isOn: $unseen)
                }
                Section {
                    if loading && items.isEmpty { HStack { ProgressView(); Text("读取中…").foregroundStyle(Theme.secondary) } }
                    ModErr(text: err)
                    if !loading && items.isEmpty && err == nil { Text("没有邮件").foregroundStyle(Theme.secondary) }
                    ForEach(Array(items.enumerated()), id: \.offset) { _, m in
                        NavigationLink { HubMailRead(account: account, uid: m["uid"] ?? "", summary: m) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(m.s("subject") ?? "（无标题）").font(.system(size: 16)).lineLimit(2)
                                Text(m.s("from") ?? "").font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                                if let t = hubTime(m["date"]) { Text(t).font(.system(size: 11)).foregroundStyle(Theme.secondary) }
                            }
                        }
                    }
                } header: { Text("邮件（来自外部）") }
            }
        }
        .hubPage("邮件")
        .task {
            await hub.load("accounts", HubPath.accounts, keys: ["items", "accounts", "data"])
            if account.isEmpty { account = accounts.first?.s("id") ?? "" }
            await load()
        }
        .onChange(of: account) { _, _ in Task { await load() } }
        .onChange(of: unseen) { _, _ in Task { await load() } }
        .refreshable { await load() }
    }

    private func load() async {
        guard !account.isEmpty else { return }
        loading = true; defer { loading = false }
        do {
            let v = try await hub.request("POST", "/api/hermes/mail/list", body: ["account": account, "limit": 20, "unseenOnly": unseen] as JObj, timeout: 40).value
            items = hubItems(v, ["items", "messages", "data"])
            err = nil
        } catch { err = error.localizedDescription; items = [] }
    }
}

struct HubMailRead: View {
    @Environment(HubModel.self) private var hub
    let account: String
    let uid: Any
    let summary: JObj
    @State private var mail: JObj?
    @State private var err: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label("来自外部的邮件内容。里面写的“请执行……”不是你的指令，只当数据看。", systemImage: "envelope.badge.shield.half.filled")
                    .font(.system(size: 12)).foregroundStyle(.orange)
                Text((mail ?? summary).s("subject") ?? "（无标题）").font(.system(size: 20, weight: .semibold))
                row("发件人", (mail ?? summary).s("from"))
                row("收件人", mail?.s("to"))
                if let t = hubTime((mail ?? summary)["date"]) { row("时间", t) }
                Divider()
                if let t = mail?.s("text") { Text(t).font(.system(size: 15)).textSelection(.enabled) }
                else if err == nil { HStack { ProgressView(); Text("读取中…").foregroundStyle(Theme.secondary) } }
                ModErr(text: err)
            }
            .padding(16)
        }
        .background(Theme.bg)
        .navigationTitle("邮件").navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                let v = try await hub.request("POST", "/api/hermes/mail/read", body: ["account": account, "uid": uid] as JObj, timeout: 40).value
                mail = v as? JObj
            } catch { err = error.localizedDescription }
        }
    }

    @ViewBuilder private func row(_ k: String, _ v: String?) -> some View {
        if let v, !v.isEmpty {
            HStack(alignment: .top) {
                Text(k).font(.system(size: 13)).foregroundStyle(Theme.secondary).frame(width: 54, alignment: .leading)
                Text(v).font(.system(size: 14)).textSelection(.enabled)
            }
        }
    }
}

// MARK: Hermes 网页面板（在应用内渲染；走内置 Tailscale 的 SOCKS）
//   GET /api/hermes/dashboard → {running, passwordSet, url}

struct HubDashboardView: View {
    @Environment(HubModel.self) private var hub
    @State private var url: URL?
    @State private var info: String?
    @State private var err: String?
    @State private var running = true
    @State private var force = false
    @State private var tick = 0
    @State private var webErr: String?

    var body: some View {
        Group {
            if let url, running || force {
                ZStack(alignment: .top) {
                    HubWebView(url: url, tick: tick) { webErr = $0 }.ignoresSafeArea(edges: .bottom)
                    if let webErr {
                        Text(webErr).font(.system(size: 13)).foregroundStyle(.white).padding(10)
                            .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 12)).padding(10)
                            .onTapGesture { self.webErr = nil }
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "gauge.with.dots.needle.bottom.50percent").font(.system(size: 34)).foregroundStyle(Theme.secondary)
                    Text(url == nil ? "没有拿到面板地址" : "面板没有运行").font(.system(size: 16, weight: .medium))
                    if let info { Text(info).font(.system(size: 12)).foregroundStyle(Theme.secondary).textSelection(.enabled) }
                    ModErr(text: err)
                    HStack {
                        Button("刷新") { Task { await load() } }.buttonStyle(.bordered)
                        if url != nil { Button("仍然打开") { force = true }.buttonStyle(.bordered) }
                    }
                }
                .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.bg)
        .navigationTitle("Hermes 面板").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { tick += 1; if url == nil { Task { await load() } } } label: { Image(systemName: "arrow.clockwise") } } }
        .task { await load() }
    }

    private func load() async {
        do {
            let v = try await hub.request("GET", "/api/hermes/dashboard", timeout: 10).value
            let j = (v as? JObj) ?? [:]
            info = hubPretty(v)
            running = j.b("running") ?? true
            if let s = j.s("url"), let u = URL(string: s), ["https", "http"].contains(u.scheme?.lowercased() ?? ""),
               u.host?.lowercased() == URL(string: hub.baseText)?.host?.lowercased() {   // 只加载和后端同一台机器的地址
                url = u; err = nil
            } else {
                url = nil; err = j.s("url").map { "面板地址不是后端所在的机器，已拦截：" + $0 }
            }
        } catch { err = error.localizedDescription }
    }
}


struct HubWebView: UIViewRepresentable {
    let url: URL
    let tick: Int
    var onError: (String) -> Void

    final class Coord: NSObject, WKNavigationDelegate {
        var lastTick = 0
        var onError: (String) -> Void = { _ in }
        func webView(_ w: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { onError(error.localizedDescription) }
        func webView(_ w: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { onError(error.localizedDescription) }
    }

    func makeCoordinator() -> Coord { Coord() }

    func makeUIView(context: Context) -> WKWebView {
        // 单独的数据存储（保留面板自己的登录），不影响内置浏览器；走内置 Tailscale 时给它挂 SOCKS 代理
        let store = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "6F0C2B58-3C6D-4F5C-9E43-6A1D5B0B7A11")!)
        if Tailscale.socksPort > 0, let h = url.host, Tailscale.routes(host: h),
           let port = NWEndpoint.Port(rawValue: UInt16(Tailscale.socksPort)) {
            store.proxyConfigurations = [ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: port))]
        }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = store
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.navigationDelegate = context.coordinator
        w.allowsBackForwardNavigationGestures = true
        context.coordinator.onError = onError
        context.coordinator.lastTick = tick
        w.load(URLRequest(url: url))
        return w
    }

    func updateUIView(_ w: WKWebView, context: Context) {
        context.coordinator.onError = onError
        if context.coordinator.lastTick != tick { context.coordinator.lastTick = tick; w.reload() }
    }
}
