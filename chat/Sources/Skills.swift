import Foundation

// 技能：内置技能、GitHub / 网址导入并自动适配、按模型匹配。

extension Skill {
    private static func b(_ id: String, _ icon: String, _ name: String, _ summary: String, _ content: String) -> Skill {
        var s = Skill()
        s.id = UUID(uuidString: id) ?? UUID()
        s.name = name; s.summary = summary; s.content = content; s.icon = "sf:" + icon; s.builtin = true
        return s
    }

    /// 内置技能：不占用对话上下文，模型需要时才读取。
    static let builtins: [Skill] = [
        b("A0000000-0000-0000-0000-000000000001", "binoculars", "深度研究", "多轮搜索、交叉验证、带引用的结论",
          "1. 先拆成 3–5 个子问题。\n2. 每个子问题用 web_search 搜 1–2 次，关键页面用 fetch_url 读全文；子问题互不依赖时用 delegate 并行。\n3. 至少两个独立来源交叉验证，数字和日期以原始来源为准。\n4. 结论先行，再分点论述，引用处标 [编号]；不确定的明说不确定。\n5. 搜不到就说搜不到，不要编造。"),
        b("A0000000-0000-0000-0000-000000000002", "safari", "浏览器操作", "用 browser 工具稳定地操作网页",
          "1. open 网址或关键词 → snapshot 拿到带编号的元素 → 用 ref 执行 click / type / select_option / press / scroll；每次操作后重新 snapshot。\n2. 只想读内容用 extract，更省。\n3. 页面没变化先 wait 再 snapshot；先关掉弹窗和 Cookie 横幅。\n4. 登录、付款、发消息等不可逆操作，先向用户确认。\n5. 同一做法失败两次就换思路（换关键词 / 换站点），不要原地重试。"),
        b("A0000000-0000-0000-0000-000000000003", "terminal", "沙盒开发", "在手机里的 Linux 沙盒写代码、跑脚本",
          "run_shell 运行在手机内的 Alpine Linux（ARM）。\n1. 先 `uname -a; ls` 看环境。\n2. 装软件用 `apk add --no-cache python3 nodejs git`；pip / npm 可用但较慢。\n3. 长任务分步做，输出很多时用 head / tail 截断。\n4. 写文件用 heredoc：`cat > a.py <<'EOF'`。\n5. 运行后检查退出码和输出再汇报；不要执行删除系统文件的命令。"),
        b("A0000000-0000-0000-0000-000000000004", "checkmark.seal", "代码审查", "按严重程度给出可操作的审查意见",
          "按顺序检查：①正确性（边界、空值、并发、错误处理）②安全（注入、密钥、权限）③可读性与命名 ④性能（明显的重复计算、N+1）⑤测试。\n输出：先一句总评，再按严重程度列问题，每条写 位置 + 原因 + 修改建议（带代码）。没问题的地方不要凑数。"),
        b("A0000000-0000-0000-0000-000000000005", "checklist", "任务规划", "复杂任务拆步骤、并行、汇报",
          "复杂任务先 update_plan 列 3–7 步（每步一个可验证的结果），做完一步更新一步；互不依赖的步骤用 delegate 并行；遇到阻塞立刻告诉用户，不要悄悄换方案；结束时汇报：完成了什么、没做什么、下一步建议。"),
        b("A0000000-0000-0000-0000-000000000006", "pencil.and.outline", "写作润色", "保持原意，改结构、改句子、留语气",
          "保持原意。\n1. 先改结构：结论前置，每段只讲一件事。\n2. 再改句子：删赘词、被动改主动、长句拆短。\n3. 保留作者的语气，不要写成模板腔。\n输出：润色后的全文 + 3 条主要改动说明；用户只要求改错字时，只标出改动。"),
        b("A0000000-0000-0000-0000-000000000007", "graduationcap", "学习辅导", "初中各科讲题、错题归因、外语学习",
          "面向初中生：先判断学生卡在哪，再讲。\n1. 先给一句话思路，再分步推导；不要直接甩答案。\n2. 讲完出 1 道同类变式题让学生自己做，做完再批改。\n3. 错题记录：错因（概念 / 计算 / 审题）+ 对应考点。\n4. 外语（如法语）：例句 + 中文翻译 + 语法点，一次不超过 5 个新词。\n5. 鼓励要具体：说清楚哪一步做得好。"),
        b("A0000000-0000-0000-0000-000000000008", "chart.bar", "数据分析", "用沙盒里的 Python 做统计和画图",
          "用沙盒的 python3：\n1. 先看前几行和字段类型，说明样本量与缺失。\n2. 先看分布和异常值，再下结论。\n3. 图用 matplotlib 存成文件并说明；结论里给数字和口径。\n4. 区分相关与因果；样本小就明说。"),
    ]
}

extension AppStore {
    /// 内置 + 自己安装的所有技能（内置的启用状态来自设置）
    var allSkills: [Skill] {
        Skill.builtins.map { var s = $0; s.enabled = !prefs.disabledBuiltin.contains($0.name); return s } + prefs.skills
    }

    /// 当前模型可用的技能
    func activeSkills(model: String) -> [Skill] {
        allSkills.filter { $0.enabled && $0.fits(model: model) }
    }

    func setBuiltin(_ s: Skill, enabled: Bool) {
        prefs.disabledBuiltin.removeAll { $0 == s.name }
        if !enabled { prefs.disabledBuiltin.append(s.name) }
        save()
    }

    /// 安装技能；同名的会被更新
    func installSkills(_ list: [Skill]) {
        for var s in list {
            if let i = prefs.skills.firstIndex(where: { $0.name == s.name }) { s.id = prefs.skills[i].id; prefs.skills[i] = s } else { prefs.skills.append(s) }
        }
        save()
    }
}

// MARK: 从 GitHub / 网址导入并适配

enum SkillImporter {
    struct Repo: Identifiable, Hashable {
        var id: String { fullName }
        let fullName: String
        let desc: String
        let stars: Int
        var owner: String { String(fullName.split(separator: "/").first ?? "") }
    }

    struct Candidate: Identifiable, Hashable {
        var id: String { path }
        let path: String         // SKILL.md 的完整路径
        var dir: String { path.split(separator: "/").dropLast().joined(separator: "/") }
        var title: String { dir.split(separator: "/").last.map(String.init) ?? "" }
    }

    struct Discovery {
        var owner: String
        var repo: String
        var ref: String
        var candidates: [Candidate]
        var files: [(path: String, size: Int)]
        var mcpPath: String?
    }

    struct Registry: Identifiable, Hashable {
        var id: String { name }
        let name: String
        let desc: String
        let url: String
    }

    private static func get(_ s: String) async -> Data? {
        guard let u = URL(string: s) else { return nil }
        var r = URLRequest(url: u); r.timeoutInterval = 15
        r.setValue("LunoX", forHTTPHeaderField: "User-Agent")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return d
    }

    private static func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }

    // MARK: 解析链接

    static func parse(_ input: String) -> (owner: String, repo: String, ref: String?, path: String)? {
        var t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasSuffix(".git") { t.removeLast(4) }
        if !t.hasPrefix("http") {
            let parts = t.split(separator: "/").map(String.init)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && !$0.contains(" ") && !$0.contains(".com") }) else { return nil }
            return (parts[0], parts[1], nil, "")
        }
        guard let u = URL(string: t), let host = u.host?.lowercased() else { return nil }
        let p = u.path.split(separator: "/").map(String.init)
        if host == "raw.githubusercontent.com", p.count >= 4 { return (p[0], p[1], p[2], p.dropFirst(3).joined(separator: "/")) }
        guard host == "github.com" || host == "www.github.com", p.count >= 2 else { return nil }
        if p.count >= 5, p[2] == "tree" || p[2] == "blob" { return (p[0], p[1], p[3], p.dropFirst(4).joined(separator: "/")) }
        return (p[0], p[1], nil, "")
    }

    // MARK: 搜索

    static func search(_ q: String) async -> [Repo] {
        let query = q.trimmingCharacters(in: .whitespaces)
        let qs = query.isEmpty ? ["topic:agent-skills"] : ["\(query) topic:agent-skills", "\(query) skill in:name,description"]
        var out: [Repo] = []
        for x in qs {
            guard let d = await get("https://api.github.com/search/repositories?q=\(enc(x))&sort=stars&per_page=15"),
                  let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let items = o["items"] as? [[String: Any]] else { continue }
            for i in items {
                guard let n = i["full_name"] as? String, !out.contains(where: { $0.fullName == n }) else { continue }
                out.append(Repo(fullName: n, desc: (i["description"] as? String) ?? "", stars: (i["stargazers_count"] as? Int) ?? 0))
            }
        }
        return out
    }

    /// 官方 MCP 注册表：搜索可远程连接的服务
    static func searchRegistry(_ q: String) async -> [Registry] {
        guard let d = await get("https://registry.modelcontextprotocol.io/v0/servers?search=\(enc(q))&limit=30"),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let list = o["servers"] as? [[String: Any]] else { return [] }
        var out: [Registry] = []
        for e in list {
            let s = (e["server"] as? [String: Any]) ?? e
            guard let name = s["name"] as? String,
                  let remotes = s["remotes"] as? [[String: Any]],
                  let url = remotes.compactMap({ r -> String? in
                      let t = ((r["type"] as? String) ?? "").lowercased()
                      return t.contains("http") ? r["url"] as? String : nil
                  }).first, !url.contains("{") else { continue }
            if !out.contains(where: { $0.name == name }) { out.append(Registry(name: name, desc: (s["description"] as? String) ?? "", url: url)) }
        }
        return out
    }

    // MARK: 发现与下载

    static func discover(_ input: String) async throws -> Discovery {
        guard let p = parse(input) else { throw LLMError(message: "不是有效的 GitHub 链接。可以粘贴仓库地址，或写成 用户名/仓库名") }
        let ref = p.ref ?? "HEAD"
        guard let d = await get("https://api.github.com/repos/\(p.owner)/\(p.repo)/git/trees/\(ref)?recursive=1"),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let tree = o["tree"] as? [[String: Any]] else {
            throw LLMError(message: "读取不到这个仓库（可能是私有仓库，或访问太频繁，稍后再试）")
        }
        let blobs: [(String, Int)] = tree.compactMap { e in
            guard (e["type"] as? String) == "blob", let path = e["path"] as? String else { return nil }
            return (path, (e["size"] as? Int) ?? 0)
        }
        let scope = p.path
        var cands = blobs.map(\.0).filter { path in
            guard path.split(separator: "/").last?.lowercased() == "skill.md" else { return false }
            return scope.isEmpty || path == scope || path.hasPrefix(scope.hasSuffix("/") ? scope : scope + "/")
        }.map { Candidate(path: $0) }
        cands.sort { $0.path < $1.path }
        return Discovery(owner: p.owner, repo: p.repo, ref: ref, candidates: Array(cands.prefix(60)),
                         files: blobs.map { (path: $0.0, size: $0.1) }, mcpPath: blobs.map(\.0).first { $0 == ".mcp.json" })
    }

    private static let textExts: Set<String> = ["md", "txt", "py", "sh", "js", "json", "yaml", "yml", "csv", "html", "css", "ts", "toml"]

    static func fetch(_ c: Candidate, in dis: Discovery) async throws -> Skill {
        let base = "https://raw.githubusercontent.com/\(dis.owner)/\(dis.repo)/\(dis.ref)/"
        guard let d = await get(base + c.path.split(separator: "/").map { enc(String($0)) }.joined(separator: "/")),
              let text = String(data: d, encoding: .utf8) else { throw LLMError(message: "下载失败：\(c.path)") }
        let (meta, body) = frontmatter(text)
        var s = Skill()
        s.name = (meta["name"]?.isEmpty == false ? meta["name"]! : (c.title.isEmpty ? dis.repo : c.title))
        s.summary = meta["description"] ?? String(body.prefix(60)).replacingOccurrences(of: "\n", with: " ")
        s.content = body.trimmingCharacters(in: .whitespacesAndNewlines)
        s.icon = "gh:" + dis.owner
        s.source = "https://github.com/\(dis.owner)/\(dis.repo)" + (c.dir.isEmpty ? "" : "/tree/\(dis.ref)/\(c.dir)")
        // 同目录下的参考文件（文本，单个 ≤ 40KB，最多 12 个）
        let prefix = c.dir.isEmpty ? "" : c.dir + "/"
        let extra = dis.files.filter { f in
            f.path.hasPrefix(prefix) && f.path != c.path && f.size <= 40_000 && f.size > 0
                && textExts.contains((f.path as NSString).pathExtension.lowercased())
        }.prefix(12)
        await withTaskGroup(of: (String, String)?.self) { g in
            for f in extra {
                g.addTask {
                    guard let d = await get(base + f.path.split(separator: "/").map { enc(String($0)) }.joined(separator: "/")),
                          let t = String(data: d, encoding: .utf8) else { return nil }
                    return (String(f.path.dropFirst(prefix.count)), t)
                }
            }
            for await r in g { if let r { s.files[r.0] = r.1 } }
        }
        return s
    }

    /// 仓库根目录的 .mcp.json → 连接器
    static func fetchMCP(_ dis: Discovery) async -> [MCPServer] {
        guard let p = dis.mcpPath,
              let d = await get("https://raw.githubusercontent.com/\(dis.owner)/\(dis.repo)/\(dis.ref)/\(p)"),
              let t = String(data: d, encoding: .utf8) else { return [] }
        return MCPImport.parse(t).servers
    }

    /// 解析 SKILL.md 开头的 --- 元数据
    static func frontmatter(_ text: String) -> (meta: [String: String], body: String) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---", let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else {
            return ([:], text)
        }
        var meta: [String: String] = [:]
        var key: String?
        for l in lines[1..<end] {
            if let r = l.firstIndex(of: ":"), !l.hasPrefix(" "), !l.hasPrefix("\t") {
                let k = String(l[..<r]).trimmingCharacters(in: .whitespaces)
                var v = String(l[l.index(after: r)...]).trimmingCharacters(in: .whitespaces)
                if v == ">" || v == "|" || v == ">-" || v == "|-" { v = "" }
                if v.count >= 2, (v.hasPrefix("\"") && v.hasSuffix("\"")) || (v.hasPrefix("'") && v.hasSuffix("'")) { v = String(v.dropFirst().dropLast()) }
                meta[k] = v; key = k
            } else if let k = key {
                let add = l.trimmingCharacters(in: .whitespaces)
                if !add.isEmpty { meta[k] = ((meta[k] ?? "").isEmpty ? "" : meta[k]! + " ") + add }
            }
        }
        return (meta, lines[(end + 1)...].joined(separator: "\n"))
    }
}
