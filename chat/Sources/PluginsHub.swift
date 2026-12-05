import SwiftUI

// 插件：技能 + 连接器的统一管理页（＋ 面板里进入）。

/// 统一的真实图标：gh:用户名（GitHub 头像）/ domain:域名（网站图标）/ sf:系统符号
struct PluginIcon: View {
    let spec: String
    var size: CGFloat = 48

    var body: some View {
        if spec.hasPrefix("gh:") {
            AsyncImage(url: URL(string: "https://github.com/\(spec.dropFirst(3)).png?size=160")) { ph in
                if let i = ph.image { i.resizable().scaledToFill() } else { Theme.surface }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).stroke(Theme.hairline, lineWidth: 0.5))
        } else if spec.hasPrefix("domain:") {
            SiteLogo(domain: String(spec.dropFirst(7)), size: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(Theme.accent.opacity(0.13))
                .frame(width: size, height: size)
                .overlay(Image(systemName: spec.hasPrefix("sf:") ? String(spec.dropFirst(3)) : "sparkles")
                    .font(.system(size: size * 0.44, weight: .medium)).foregroundStyle(Theme.accent))
        }
    }
}

extension Skill {
    var iconSpec: String { icon.isEmpty ? "sf:sparkles" : icon }
}

extension MCPServer {
    var iconSpec: String { "domain:" + (logo ?? SiteLogo.domain(of: url)) }
}

enum PluginRoute: Hashable {
    case skill(UUID), builtin(String), connector(UUID), installed
}

struct ImportTarget: Identifiable { let id = UUID(); let url: String }

private struct PluginRowView<T: View>: View {
    let icon: String
    let title: String
    let sub: String
    var tap: () -> Void
    @ViewBuilder var trailing: () -> T

    var body: some View {
        HStack(spacing: 14) {
            Button(action: tap) {
                HStack(spacing: 14) {
                    PluginIcon(spec: icon, size: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                        Text(sub).font(.system(size: 14)).foregroundStyle(Theme.secondary).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
            trailing()
        }
        .padding(.horizontal, 20).padding(.vertical, 9)
    }
}

private struct RoundAction: View {
    let icon: String
    var on = false
    let action: () -> Void
    var body: some View {
        Button { Haptic.select(); action() } label: {
            Image(systemName: icon).font(.system(size: on ? 20 : 18, weight: .medium))
                .foregroundStyle(on ? Theme.accent : Theme.secondary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct PluginsHub: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var popular: [SkillImporter.Repo] = []
    @State private var hits: [SkillImporter.Repo] = []
    @State private var regHits: [SkillImporter.Registry] = []
    @State private var searchedFor = ""
    @State private var searching = false
    @State private var route: PluginRoute?
    @State private var importTarget: ImportTarget?
    @State private var askURL = false
    @State private var urlText = ""
    @State private var tokenFor: MCPCatalogEntry?
    @State private var showJSON = false
    @State private var loginError: String?
    @State private var syncMsg: String?

    private var q: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        @Bindable var store = store
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if q.isEmpty { home } else { results }
            }
            .padding(.top, 8).padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.bg)
        .navigationTitle("插件").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Button { urlText = ""; askURL = true } label: { Label("从 GitHub 链接导入技能", systemImage: "arrow.down.circle") }
                    Button { showJSON = true } label: { Label("导入 MCP 配置（JSON）", systemImage: "curlybraces") }
                    if DevServer.shared.configured || store.hubProvider != nil {
                        Button {
                            Task {
                                await CloudSync.shared.run(store, force: true)
                                syncMsg = CloudSync.shared.note.isEmpty ? "已是最新" : CloudSync.shared.note
                            }
                        } label: { Label("同步到云端（连接器 / 技能 / API）", systemImage: "icloud.and.arrow.up") }
                    }
                    Button {
                        var s = MCPServer(); s.custom = true; store.mcpServers.append(s); route = .connector(s.id)
                    } label: { Label("自定义连接器", systemImage: "link") }
                    Button {
                        let s = Skill(); store.prefs.skills.append(s); route = .skill(s.id)
                    } label: { Label("新建技能", systemImage: "square.and.pencil") }
                } label: { Image(systemName: "plus").frame(width: 40, height: 36).contentShape(Rectangle()) }
            }
        }
        .safeAreaInset(edge: .bottom) { searchBar }
        .task { if popular.isEmpty { popular = await SkillImporter.search("") } }
        .onChange(of: store.prefs) { _, _ in store.save() }
        .onChange(of: store.mcpServers) { _, _ in store.save() }
        .onChange(of: store.pendingImport, initial: true) { _, u in
            if let u { importTarget = ImportTarget(url: u); store.pendingImport = nil }
        }
        .navigationDestination(item: $route) { r in
            switch r {
            case .skill(let id):
                if let i = store.prefs.skills.firstIndex(where: { $0.id == id }) { SkillDetail(skill: $store.prefs.skills[i]) }
            case .builtin(let name):
                if let s = Skill.builtins.first(where: { $0.name == name }) { BuiltinSkillDetail(skill: s) }
            case .connector(let id):
                if let i = store.mcpServers.firstIndex(where: { $0.id == id }) { ConnectorDetail(server: $store.mcpServers[i]) }
            case .installed:
                InstalledPage()
            }
        }
        .sheet(item: $importTarget) { t in SkillImportSheet(url: t.url).popup() }
        .sheet(item: $tokenFor) { e in
            TokenSheet(entry: e) { token in addConnector(e.make(token: token), login: false) }.presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showJSON) {
            ImportSheet { servers in for var s in servers { s.custom = true; addConnector(s, login: false) } }.popup()
        }
        .alert("从 GitHub 导入", isPresented: $askURL) {
            TextField("仓库链接或 用户名/仓库名", text: $urlText).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("下一步") { if !urlText.isEmpty { importTarget = ImportTarget(url: urlText) } }
            Button("取消", role: .cancel) {}
        } message: { Text("会自动找出仓库里的技能（SKILL.md），转换成 LunoX 能用的格式。") }
        .alert("云端同步", isPresented: Binding(get: { syncMsg != nil }, set: { if !$0 { syncMsg = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text((syncMsg ?? "") + "\n本地和云端共用同一份：连接器（含自定义）、技能、API 都会同步给云端的 Claude Code 和 Hermes，之后有改动会自动同步。") }
        .alert("登录失败", isPresented: Binding(get: { loginError != nil }, set: { if !$0 { loginError = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(loginError ?? "") }
    }

    // MARK: 首页

    private var installedCount: Int { store.activeSkills(model: "").count + store.mcpServers.count }

    @ViewBuilder private var home: some View {
        header("已安装", count: installedCount) { route = .installed }
        installedStrip

        header("内置技能", count: nil, action: nil)
        ForEach(Skill.builtins) { b in
            let on = !store.prefs.disabledBuiltin.contains(b.name)
            PluginRowView(icon: b.iconSpec, title: b.name, sub: b.summary, tap: { route = .builtin(b.name) }) {
                RoundAction(icon: on ? "checkmark.circle.fill" : "plus", on: on) { store.setBuiltin(b, enabled: !on) }
            }
        }

        let cat = MCPCatalogEntry.all.filter { e in !store.mcpServers.contains { $0.name == e.name } }
        if !cat.isEmpty {
            header("热门连接器", count: nil, action: nil)
            ForEach(cat) { e in catalogRow(e) }
        }

        if !popular.isEmpty {
            header("GitHub 热门技能", count: nil, action: nil)
            ForEach(popular.prefix(10)) { r in repoRow(r) }
        }
    }

    private var installedStrip: some View {
        let skills = store.allSkills.filter { $0.enabled }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(store.mcpServers) { s in
                    Button { route = .connector(s.id) } label: { PluginIcon(spec: s.iconSpec, size: 52).opacity(s.enabled ? 1 : 0.4) }.buttonStyle(.plain)
                }
                ForEach(skills) { k in
                    Button { route = k.builtin ? .builtin(k.name) : .skill(k.id) } label: { PluginIcon(spec: k.iconSpec, size: 52) }.buttonStyle(.plain)
                }
                if store.mcpServers.isEmpty && skills.isEmpty { Text("还没有安装任何插件").font(.system(size: 14)).foregroundStyle(Theme.secondary) }
            }
            .padding(.horizontal, 20).padding(.vertical, 6)
        }
    }

    private func header(_ t: String, count: Int?, action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            HStack(spacing: 6) {
                Text(t).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.secondary)
                if let count { Text("\(count)").font(.system(size: 13)).foregroundStyle(Theme.secondary.opacity(0.7)) }
                if action != nil { Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary) }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 8).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(action == nil)
    }

    // MARK: 搜索结果

    @ViewBuilder private var results: some View {
        let k = q.lowercased()
        let skills = store.allSkills.filter { $0.name.lowercased().contains(k) || $0.summary.lowercased().contains(k) }
        let servers = store.mcpServers.filter { $0.name.lowercased().contains(k) }
        let cat = MCPCatalogEntry.all.filter { e in
            !store.mcpServers.contains { $0.name == e.name } && (e.name.lowercased().contains(k) || e.summary.lowercased().contains(k))
        }
        if !skills.isEmpty || !servers.isEmpty {
            header("已安装 / 内置", count: nil, action: nil)
            ForEach(servers) { s in
                PluginRowView(icon: s.iconSpec, title: s.name, sub: SiteLogo.domain(of: s.url), tap: { route = .connector(s.id) }) { EmptyView() }
            }
            ForEach(skills) { s in
                PluginRowView(icon: s.iconSpec, title: s.name, sub: s.summary, tap: { route = s.builtin ? .builtin(s.name) : .skill(s.id) }) {
                    if s.builtin && !s.enabled { RoundAction(icon: "plus") { store.setBuiltin(s, enabled: true) } }
                }
            }
        }
        if !cat.isEmpty {
            header("连接器", count: nil, action: nil)
            ForEach(cat) { e in catalogRow(e) }
        }

        header("联网搜索", count: nil, action: nil)
        Button { Task { await remoteSearch() } } label: {
            HStack(spacing: 10) {
                if searching { ProgressView() } else { Image(systemName: "globe") }
                Text("在 GitHub 和 MCP 注册表搜索「\(q)」").font(.system(size: 15)).foregroundStyle(Theme.accent)
                Spacer()
            }
            .padding(.horizontal, 20).padding(.vertical, 12).contentShape(Rectangle())
        }.buttonStyle(.plain)

        if searchedFor == q {
            if !hits.isEmpty {
                header("GitHub 技能", count: nil, action: nil)
                ForEach(hits) { r in repoRow(r) }
            }
            if !regHits.isEmpty {
                header("MCP 连接器", count: nil, action: nil)
                ForEach(regHits) { r in
                    let added = store.mcpServers.contains { $0.url == r.url }
                    PluginRowView(icon: "domain:" + SiteLogo.domain(of: r.url), title: r.name.split(separator: "/").last.map(String.init) ?? r.name,
                                  sub: r.desc, tap: {}) {
                        RoundAction(icon: added ? "checkmark.circle.fill" : "plus", on: added) { if !added { addRegistry(r) } }
                    }
                }
            }
            if hits.isEmpty && regHits.isEmpty && !searching {
                Text("没有搜到").font(.system(size: 14)).foregroundStyle(Theme.secondary).padding(.horizontal, 20).padding(.top, 8)
            }
        }
    }

    // MARK: 行

    private func catalogRow(_ e: MCPCatalogEntry) -> some View {
        PluginRowView(icon: "domain:" + e.domain, title: e.name, sub: e.summary, tap: { addCatalog(e) }) {
            RoundAction(icon: e.login ? "person.crop.circle.badge.plus" : "plus") { addCatalog(e) }
        }
    }

    private func repoRow(_ r: SkillImporter.Repo) -> some View {
        PluginRowView(icon: "gh:" + r.owner, title: r.fullName.split(separator: "/").last.map(String.init) ?? r.fullName,
                      sub: (r.desc.isEmpty ? r.owner : r.desc) + "  ★\(r.stars)", tap: { importTarget = ImportTarget(url: r.fullName) }) {
            RoundAction(icon: "plus") { importTarget = ImportTarget(url: r.fullName) }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary)
            TextField("搜索插件", text: $query)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { Task { await remoteSearch() } }
            if !query.isEmpty {
                Button { query = ""; hits = []; regHits = [] } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.secondary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .glass(Capsule(), interactive: true)
        .padding(.horizontal, 24).padding(.bottom, 6)
    }

    // MARK: 动作

    private func remoteSearch() async {
        let text = q
        guard !text.isEmpty, !searching else { return }
        searching = true
        async let r = SkillImporter.search(text)
        async let g = SkillImporter.searchRegistry(text)
        let (a, b) = await (r, g)
        hits = a; regHits = b; searchedFor = text
        searching = false
    }

    private func addCatalog(_ e: MCPCatalogEntry) {
        Haptic.select()
        if e.login { addConnector(e.make(token: ""), login: true) }
        else if e.tokenHint != nil { tokenFor = e }
        else { addConnector(e.make(token: ""), login: false) }
    }

    private func addRegistry(_ r: SkillImporter.Registry) {
        var s = MCPServer(name: r.name.split(separator: "/").last.map(String.init) ?? r.name, url: r.url, headers: "", enabled: true)
        s.logo = SiteLogo.domain(of: r.url)
        addConnector(s, login: false)
    }

    private func addConnector(_ s: MCPServer, login: Bool) {
        store.mcpServers.append(s)
        store.toolsEnabled = true
        store.save()
        if login { Task { await signIn(s.id) } }
    }

    private func signIn(_ id: UUID) async {
        guard let i = store.mcpServers.firstIndex(where: { $0.id == id }) else { return }
        do {
            let n = try await MCPOAuth.login(store.mcpServers[i])
            if let j = store.mcpServers.firstIndex(where: { $0.id == id }) { store.mcpServers[j] = n }
            store.save(); Haptic.success()
        } catch {
            loginError = error.localizedDescription
        }
    }
}

// MARK: 已安装

struct InstalledPage: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        List {
            Section("内置技能") {
                ForEach(Skill.builtins) { b in
                    Toggle(isOn: Binding(get: { !store.prefs.disabledBuiltin.contains(b.name) }, set: { store.setBuiltin(b, enabled: $0) })) {
                        HStack(spacing: 12) { PluginIcon(spec: b.iconSpec, size: 34); Text(b.name) }
                    }.listRowBackground(Theme.surface)
                }
            }
            if !store.prefs.skills.isEmpty {
                Section("我的技能") {
                    ForEach($store.prefs.skills) { $k in
                        Toggle(isOn: $k.enabled) {
                            HStack(spacing: 12) { PluginIcon(spec: k.iconSpec, size: 34); Text(k.name.isEmpty ? "未命名" : k.name) }
                        }.listRowBackground(Theme.surface)
                    }
                    .onDelete { store.prefs.skills.remove(atOffsets: $0) }
                }
            }
            if !store.mcpServers.isEmpty {
                Section("连接器") {
                    ForEach($store.mcpServers) { $s in
                        Toggle(isOn: $s.enabled) {
                            HStack(spacing: 12) { PluginIcon(spec: s.iconSpec, size: 34); Text(s.name.isEmpty ? "未命名" : s.name) }
                        }.listRowBackground(Theme.surface)
                    }
                    .onDelete { store.mcpServers.remove(atOffsets: $0) }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("已安装").navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.prefs) { _, _ in store.save() }
        .onChange(of: store.mcpServers) { _, _ in store.save() }
    }
}

// MARK: 技能详情

struct BuiltinSkillDetail: View {
    @Environment(AppStore.self) private var store
    let skill: Skill

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    PluginIcon(spec: skill.iconSpec, size: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(skill.name).font(.system(size: 19, weight: .semibold))
                        Text(skill.summary).font(.system(size: 14)).foregroundStyle(Theme.secondary)
                    }
                }
                Toggle("启用", isOn: Binding(get: { !store.prefs.disabledBuiltin.contains(skill.name) }, set: { store.setBuiltin(skill, enabled: $0) }))
            } footer: { Text("内置技能不占用对话上下文；模型判断用得上时才会读取下面的内容。") }
            Section("说明") { Text(skill.content).font(.system(size: 15)).textSelection(.enabled) }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SkillDetail: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppStore.self) private var store
    @Binding var skill: Skill

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    PluginIcon(spec: skill.iconSpec, size: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(skill.name.isEmpty ? "新技能" : skill.name).font(.system(size: 19, weight: .semibold))
                        if let u = URL(string: skill.source), !skill.source.isEmpty {
                            Link(skill.source.replacingOccurrences(of: "https://github.com/", with: ""), destination: u)
                                .font(.system(size: 13)).lineLimit(1)
                        } else {
                            Text("自建技能").font(.system(size: 14)).foregroundStyle(Theme.secondary)
                        }
                    }
                }
                Toggle("启用", isOn: $skill.enabled)
            }
            Section {
                TextField("名称", text: $skill.name)
                TextField("一句话简介", text: $skill.summary)
                TextField("适用模型（留空 = 全部），如 gpt, claude", text: $skill.models)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } footer: { Text("只有当前模型名包含这些关键词时，才会提供这个技能。") }
            Section("完整说明") { TextEditor(text: $skill.content).frame(minHeight: 220) }
            if !skill.files.isEmpty {
                Section("附带文件") {
                    ForEach(skill.files.keys.sorted(), id: \.self) { f in
                        NavigationLink(f) {
                            ScrollView { Text(skill.files[f] ?? "").font(.system(size: 13, design: .monospaced)).textSelection(.enabled).padding() }
                                .navigationTitle(f).navigationBarTitleDisplayMode(.inline)
                        }
                    }
                }
            }
            Section {
                Button("删除这个技能", role: .destructive) {
                    let id = skill.id
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { store.prefs.skills.removeAll { $0.id == id } }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 从 GitHub 导入

struct SkillImportSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let url: String
    @State private var dis: SkillImporter.Discovery?
    @State private var mcp: [MCPServer] = []
    @State private var picked = Set<String>()
    @State private var withMCP = true
    @State private var loading = true
    @State private var installing = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    VStack(spacing: 12) { ProgressView(); Text("正在读取仓库…").font(.footnote).foregroundStyle(.secondary) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let d = dis {
                    List {
                        Section {
                            HStack(spacing: 12) {
                                PluginIcon(spec: "gh:" + d.owner, size: 44)
                                VStack(alignment: .leading) {
                                    Text(d.repo).font(.system(size: 17, weight: .semibold))
                                    Text(d.owner).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                                }
                            }.listRowBackground(Theme.surface)
                        }
                        if d.candidates.isEmpty && mcp.isEmpty {
                            Text("这个仓库里没有找到技能（SKILL.md）。").foregroundStyle(Theme.secondary).listRowBackground(Theme.surface)
                        }
                        if !d.candidates.isEmpty {
                            Section {
                                ForEach(d.candidates) { c in
                                    Button {
                                        Haptic.select()
                                        if picked.contains(c.id) { picked.remove(c.id) } else { picked.insert(c.id) }
                                    } label: {
                                        HStack {
                                            Image(systemName: picked.contains(c.id) ? "checkmark.circle.fill" : "circle")
                                                .foregroundStyle(picked.contains(c.id) ? Theme.accent : Theme.secondary)
                                            Text(c.title.isEmpty ? d.repo : c.title).foregroundStyle(Theme.text)
                                            Spacer()
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain).listRowBackground(Theme.surface)
                                }
                            } header: { Text("发现 \(d.candidates.count) 个技能") }
                        }
                        if !mcp.isEmpty {
                            Section {
                                Toggle("同时添加仓库里的连接器（\(mcp.map(\.name).joined(separator: "、"))）", isOn: $withMCP)
                                    .listRowBackground(Theme.surface)
                            }
                        }
                        if let error { Text(error).foregroundStyle(.red).font(.footnote).listRowBackground(Theme.surface) }
                    }
                    .scrollContentBackground(.hidden).background(Theme.bg)
                } else {
                    Text(error ?? "读取失败").foregroundStyle(Theme.secondary).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("导入技能").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await install() } } label: { if installing { ProgressView() } else { Text("安装") } }
                        .disabled(installing || dis == nil || (picked.isEmpty && !(withMCP && !mcp.isEmpty)))
                }
            }
            .task { await load() }
        }
        .presentationDetents([.medium, .large])
    }

    private func load() async {
        do {
            let d = try await SkillImporter.discover(url)
            dis = d
            mcp = await SkillImporter.fetchMCP(d)
            // 只有一个时默认选中；很多时不默认全选，免得一次装太多
            if d.candidates.count <= 6 { picked = Set(d.candidates.map(\.id)) }
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func install() async {
        guard let d = dis else { return }
        installing = true; error = nil
        var skills: [Skill] = []
        for c in d.candidates where picked.contains(c.id) {
            do { skills.append(try await SkillImporter.fetch(c, in: d)) } catch { self.error = error.localizedDescription }
        }
        if !skills.isEmpty { store.installSkills(skills) }
        if withMCP {
            for var s in mcp where !store.mcpServers.contains(where: { $0.url == s.url }) {
                s.logo = SiteLogo.domain(of: s.url)
                store.mcpServers.append(s)
            }
            if !mcp.isEmpty { store.toolsEnabled = true; store.save() }
        }
        installing = false
        if self.error == nil { Haptic.success(); dismiss() }
    }
}
