import SwiftUI

// Claude Code 的“仓库与环境”：连上 GitHub 后选仓库、分支，再选一个环境（环境变量 + 设置脚本）。
// 仓库在你自己的服务器上克隆（~/work/<owner>__<repo>），Claude Code 就在那个目录里干活。

struct CloudEnv: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = ""
    var vars = ""      // KEY=value，每行一个
    var script = ""    // 第一次进入仓库时，在服务器后台跑一次
}

struct GHRepo: Identifiable, Hashable {
    var full: String
    var priv: Bool
    var branch: String
    var id: String { full }
    var owner: String { String(full.split(separator: "/").first ?? "") }
    var name: String { String(full.split(separator: "/").last ?? "") }
}

@MainActor @Observable
final class Workspace {
    static let shared = Workspace()

    var token: String { didSet { UserDefaults.standard.set(token, forKey: "ws.token") } }
    var repo: String { didSet { UserDefaults.standard.set(repo, forKey: "ws.repo") } }
    var branch: String { didSet { UserDefaults.standard.set(branch, forKey: "ws.branch") } }
    var envID: String { didSet { UserDefaults.standard.set(envID, forKey: "ws.env") } }
    var envs: [CloudEnv] {
        didSet { if let d = try? JSONEncoder().encode(envs) { UserDefaults.standard.set(d, forKey: "ws.envs") } }
    }
    var repos: [GHRepo] = []
    var branches: [String] = []
    var loading = false
    var error: String?
    private var preparedKey = ""
    private var preparedCwd: String?

    private init() {
        let ud = UserDefaults.standard
        token = ud.string(forKey: "ws.token") ?? ""
        repo = ud.string(forKey: "ws.repo") ?? ""
        branch = ud.string(forKey: "ws.branch") ?? ""
        envID = ud.string(forKey: "ws.env") ?? ""
        envs = ud.data(forKey: "ws.envs").flatMap { try? JSONDecoder().decode([CloudEnv].self, from: $0) } ?? []
    }

    var env: CloudEnv? { envs.first { $0.id.uuidString == envID } }

    /// 环境变量（KEY=value 每行一个）
    var envVars: [String: String] {
        var out: [String: String] = [:]
        for line in (env?.vars ?? "").components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, !t.hasPrefix("#"), let i = t.firstIndex(of: "=") else { continue }
            out[String(t[..<i]).trimmingCharacters(in: .whitespaces)] = String(t[t.index(after: i)...]).trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    var summary: String { repo.isEmpty ? "未选择" : repo + (branch.isEmpty ? "" : " · " + branch) }

    // MARK: GitHub（经服务器请求，不依赖手机的网络）

    private func gh(_ path: String) async throws -> Any? {
        guard DevServer.shared.configured else { throw HubError("先在 设置 › 云端连接 填好服务器地址") }
        await Tailscale.shared.ensureRunning()
        let r = try await DevServer.shared.run(["op": "gh_api", "path": path, "token": token])
        if let e = r["error"] as? String { throw HubError(e) }
        guard let s = r["body"] as? String, let d = s.data(using: .utf8) else { return nil }
        return J.parse(d)
    }

    func loadRepos() async {
        loading = true; defer { loading = false }
        do {
            let j = try await gh("/user/repos?per_page=100&sort=pushed")
            repos = (j as? [[String: Any]] ?? []).compactMap { d in
                guard let f = d["full_name"] as? String else { return nil }
                return GHRepo(full: f, priv: d["private"] as? Bool ?? false, branch: d["default_branch"] as? String ?? "main")
            }
            error = repos.isEmpty ? "没有读到仓库。检查一下令牌，需要有读取仓库的权限。" : nil
        } catch { self.error = error.localizedDescription }
    }

    func loadBranches() async {
        guard !repo.isEmpty else { return }
        loading = true; defer { loading = false }
        do {
            let j = try await gh("/repos/\(repo)/branches?per_page=100")
            branches = (j as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            error = branches.isEmpty ? "没有读到分支" : nil
        } catch { self.error = error.localizedDescription }
    }

    // MARK: 服务器上准备仓库

    /// 克隆 / 更新仓库、切到分支、后台跑一次设置脚本；返回服务器上的工作目录。没选仓库就返回 nil。
    func prepare() async throws -> String? {
        guard !repo.isEmpty else { return nil }
        let e = env
        let key = [repo, branch, e?.id.uuidString ?? "", String((e?.script ?? "").count)].joined(separator: "|")
        if key == preparedKey, let c = preparedCwd { return c }
        await Tailscale.shared.ensureRunning()
        let r = try await DevServer.shared.run(["op": "repo_prepare", "repo": repo, "branch": branch, "token": token,
                                                "script": e?.script ?? "", "vars": envVars])
        if let err = r["error"] as? String { throw HubError(err) }
        preparedKey = key
        preparedCwd = r["cwd"] as? String
        return preparedCwd
    }
}

// MARK: 页面（在“＋”抽屉里推出来）

struct WorkspacePage: View {
    @Bindable private var ws = Workspace.shared
    @State private var editing: CloudEnv?
    @State private var isNew = false

    var body: some View {
        Form {
            Section {
                SecureField("GitHub 令牌（ghp_… / github_pat_…）", text: $ws.token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("GitHub") } footer: {
                Text("用来列出你的仓库，并在服务器上克隆私有仓库。令牌需要读取仓库的权限，只保存在这台手机上。")
            }
            Section("仓库") {
                NavigationLink { RepoPicker() } label: {
                    HStack { Text("仓库"); Spacer(); Text(ws.repo.isEmpty ? "未选择" : ws.repo).foregroundStyle(Theme.secondary).lineLimit(1) }
                }
                if !ws.repo.isEmpty {
                    NavigationLink { BranchPicker() } label: {
                        HStack { Text("基础分支"); Spacer(); Text(ws.branch.isEmpty ? "默认" : ws.branch).foregroundStyle(Theme.secondary) }
                    }
                    Button("不使用仓库（用默认目录）", role: .destructive) { ws.repo = ""; ws.branch = "" }
                }
            }
            Section {
                envRow(nil)
                ForEach(ws.envs) { envRow($0) }
                    .onDelete { ws.envs.remove(atOffsets: $0) }
                Button { isNew = true; editing = CloudEnv() } label: { Label("新建环境", systemImage: "plus") }
            } header: { Text("环境") } footer: {
                Text("环境变量会带进每次 Claude Code 运行；设置脚本在第一次进入某个仓库时，于服务器后台跑一次（日志在 ~/.luno/setup.log）。")
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("仓库与环境").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { e in
            EnvEditor(env: e, isNew: isNew) { saved in
                if let i = ws.envs.firstIndex(where: { $0.id == saved.id }) { ws.envs[i] = saved }
                else { ws.envs.append(saved); ws.envID = saved.id.uuidString }
            }.presentationDetents([.large])
        }
    }

    private func envRow(_ e: CloudEnv?) -> some View {
        let selected = (e?.id.uuidString ?? "") == ws.envID
        return HStack(spacing: 12) {
            Button { Haptic.select(); ws.envID = e?.id.uuidString ?? "" } label: {
                HStack(spacing: 12) {
                    Image(systemName: "cloud").foregroundStyle(Theme.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e?.name ?? "默认").foregroundStyle(Theme.text)
                        if e == nil { Text("不带环境变量，不跑脚本").font(.system(size: 12)).foregroundStyle(Theme.secondary) }
                    }
                    Spacer()
                    if selected { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let e {
                Button { isNew = false; editing = e } label: { Image(systemName: "gearshape").foregroundStyle(Theme.secondary).frame(width: 36, height: 36) }
                    .buttonStyle(.borderless)
            }
        }
    }
}

struct RepoPicker: View {
    @Bindable private var ws = Workspace.shared
    @Environment(\.dismiss) private var dismiss
    @State private var q = ""

    private var list: [GHRepo] {
        let t = q.trimmingCharacters(in: .whitespaces).lowercased()
        return t.isEmpty ? ws.repos : ws.repos.filter { $0.full.lowercased().contains(t) }
    }

    var body: some View {
        List {
            if let e = ws.error { Text(e).font(.footnote).foregroundStyle(.red).listRowBackground(Color.clear) }
            if !ws.repo.isEmpty {
                Section("已选择") { row(ws.repo, ws.branch.isEmpty ? "" : ws.branch, selected: true) {} }
            }
            Section("仓库") {
                ForEach(list) { r in
                    row(r.full, r.priv ? "私有" : "", selected: false) { ws.repo = r.full; ws.branch = r.branch; dismiss() }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("仓库（\(ws.repos.count)）").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $q, prompt: "搜索")
        .overlay { if ws.loading && ws.repos.isEmpty { ProgressView() } }
        .task { if ws.repos.isEmpty { await ws.loadRepos() } }
        .refreshable { await ws.loadRepos() }
    }

    private func row(_ t: String, _ sub: String, selected: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.split(separator: "/").first.map(String.init) ?? "").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    Text(t.split(separator: "/").last.map(String.init) ?? t).font(.system(size: 17)).foregroundStyle(Theme.text)
                }
                Spacer()
                if !sub.isEmpty { Text(sub).font(.system(size: 12)).foregroundStyle(Theme.secondary) }
                if selected { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct BranchPicker: View {
    @Bindable private var ws = Workspace.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if let e = ws.error { Text(e).font(.footnote).foregroundStyle(.red).listRowBackground(Color.clear) }
            ForEach(ws.branches, id: \.self) { b in
                Button { ws.branch = b; dismiss() } label: {
                    HStack { Text(b).foregroundStyle(Theme.text); Spacer(); if b == ws.branch { Image(systemName: "checkmark").foregroundStyle(Theme.accent) } }
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("选择基础分支").navigationBarTitleDisplayMode(.inline)
        .overlay { if ws.loading && ws.branches.isEmpty { ProgressView() } }
        .task { await ws.loadBranches() }
    }
}

struct EnvEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var env: CloudEnv
    let isNew: Bool
    let onSave: (CloudEnv) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("名称") { TextField("例如：前端项目", text: $env.name) }
                Section {
                    TextEditor(text: $env.vars).frame(minHeight: 100)
                        .font(.system(.body, design: .monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("环境变量") } footer: { Text("每行一个：KEY=value。不要放密钥。") }
                Section {
                    TextEditor(text: $env.script).frame(minHeight: 140)
                        .font(.system(.body, design: .monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("设置脚本") } footer: { Text("例如 npm install。第一次进入仓库时在服务器后台跑一次。") }
            }
            .navigationTitle(isNew ? "新建环境" : "编辑环境").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        if env.name.trimmingCharacters(in: .whitespaces).isEmpty { env.name = "未命名环境" }
                        onSave(env); dismiss()
                    }
                }
            }
        }
    }
}
