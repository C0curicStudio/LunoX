import SwiftUI
import CoreImage.CIFilterBuiltins

// 连接器与账号（客户端文档补充 A）。接口：
//   GET    /api/hermes/connectors                          目录（推荐的排前面）
//   POST   /api/hermes/accounts/connector/start {id}       → {sessionId, authUrl…}
//   POST   /api/hermes/accounts/connector/complete {sessionId, redirectUrl}
//   GET    /api/hermes/accounts                            已连接
//   DELETE /api/hermes/accounts?id=                        断开
//   POST   /api/hermes/accounts/email {address, authCode, provider?}
//   POST   /api/hermes/accounts/wechat/qr  → {qrContent, session}；GET …/wechat/qr/status?session=
//   POST   /api/hermes/accounts/platform {platform, fields}   飞书 / QQ 机器人
// 凭据（授权码、Secret）只写不读：提交后立刻清空，界面上不再出现。

private struct ConnErr: View {
    let text: String?
    var body: some View {
        if let text, !text.isEmpty { Text(text).font(.system(size: 13)).foregroundStyle(.red).textSelection(.enabled) }
    }
}

private func openHTTPS(_ s: String) -> Bool {
    guard let u = URL(string: s), u.scheme?.lowercased() == "https" else { return false }
    UIApplication.shared.open(u)
    return true
}

private func qrImage(_ s: String) -> UIImage? {
    let f = CIFilter.qrCodeGenerator()
    f.message = Data(s.utf8)
    f.correctionLevel = "M"
    guard let o = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
          let cg = CIContext().createCGImage(o, from: o.extent) else { return nil }
    return UIImage(cgImage: cg)
}

// MARK: 入口

struct HubConnectorsView: View {
    @Environment(HubModel.self) private var hub
    @State private var err: String?

    private var accounts: [JObj] { hub.lists["accounts"] ?? [] }

    var body: some View {
        List {
            Section("已连接") {
                if accounts.isEmpty { Text("还没有连接任何账号").foregroundStyle(Theme.secondary) }
                ForEach(Array(accounts.enumerated()), id: \.offset) { _, a in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.s("label", "name", "title", "address", "id") ?? "（未命名）").font(.system(size: 16))
                        let sub = [a.s("kind", "type", "provider"), a.s("address", "email"), a.s("status")].compactMap { $0 }.joined(separator: " · ")
                        if !sub.isEmpty { Text(sub).font(.system(size: 12)).foregroundStyle(Theme.secondary) }
                    }
                    .swipeActions {
                        Button(role: .destructive) { Task { await remove(a) } } label: { Label("断开", systemImage: "trash") }
                    }
                    .contextMenu {
                        if a.s("kind") == "email", let id = a.s("id") {
                            Button { Task { await testEmail(id) } } label: { Label("测试连接", systemImage: "checkmark.arrow.trianglehead.counterclockwise") }
                        }
                        Button(role: .destructive) { Task { await remove(a) } } label: { Label("断开", systemImage: "trash") }
                    }
                }
                ConnErr(text: err ?? hub.errors["accounts"])
            }
            Section("添加") {
                NavigationLink { HubConnectorCatalog() } label: { Label("目录里的服务", systemImage: "square.grid.2x2") }
                NavigationLink { HubEmailConnect() } label: { Label("邮箱", systemImage: "envelope") }
                NavigationLink { HubWeChatConnect() } label: { Label("微信（扫码）", systemImage: "qrcode") }
                NavigationLink { HubPlatformConnect() } label: { Label("飞书 / QQ 机器人", systemImage: "bubble.left.and.bubble.right") }
                NavigationLink { HubCustomConnect() } label: { Label("自定义地址（如 GitHub）", systemImage: "link") }
            }
            Section {
                EmptyView()
            } footer: {
                Text("目录里的服务点“连接”后在手机浏览器登录授权，不用申请令牌。邮箱要填“授权码”（邮箱设置里点一下生成），不是登录密码。密码、授权码、Secret 只写不读，提交后不会再显示。购买类只交接商品链接，由你自己付款。")
            }
        }
        .hubPage("连接器与账号")
        .task { await reload() }
        .refreshable { await reload() }
    }

    private func reload() async { await hub.load("accounts", HubPath.accounts, keys: ["items", "accounts", "data"]) }

    private func testEmail(_ id: String) async {
        do {
            _ = try await hub.request("POST", HubPath.accounts + "/email/test", body: ["id": id] as JObj, timeout: 40)
            err = nil; Haptic.success()
        } catch { err = error.localizedDescription }
        await reload()
    }

    private func remove(_ a: JObj) async {
        guard let id = a.s("id") else { err = "这条账号没有 id，无法断开"; return }
        do {
            _ = try await hub.request("DELETE", HubPath.accounts, query: ["id": id])
            err = nil
            Haptic.success()
        } catch { err = error.localizedDescription }
        await reload()
    }
}

// MARK: 目录

struct HubConnectorCatalog: View {
    @Environment(HubModel.self) private var hub
    @State private var items: [JObj] = []
    @State private var q = ""
    @State private var loading = true
    @State private var err: String?

    private var shown: [JObj] {
        let t = q.trimmingCharacters(in: .whitespaces).lowercased()
        if t.isEmpty { return items }
        return items.filter { (hubName($0) + " " + ($0.s("description", "desc", "summary") ?? "")).lowercased().contains(t) }
    }

    var body: some View {
        List {
            if loading && items.isEmpty { HStack { ProgressView(); Text("加载中…").foregroundStyle(Theme.secondary) } }
            ConnErr(text: err)
            ForEach(Array(shown.enumerated()), id: \.offset) { _, c in
                NavigationLink { HubConnectFlow(connector: c) } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hubName(c)).font(.system(size: 16))
                            if let d = c.s("description", "desc", "summary") {
                                Text(d).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(2)
                            }
                        }
                        Spacer(minLength: 0)
                        if c.b("connected") == true || (c.s("status") ?? "").hasPrefix("installed") {
                            Text(c.s("status") == "installed_disabled" ? "已安装·未启用" : "已连接").font(.system(size: 12)).foregroundStyle(.green)
                        }
                    }
                }
            }
        }
        .hubPage("目录")
        .searchable(text: $q, prompt: "搜索")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        defer { loading = false }
        do {
            let v = try await hub.request("GET", HubPath.connectors).value
            items = hubItems(v, ["items", "connectors", "data"])
            if let o = v as? JObj { items += hubItems(o["custom"]) }
            err = nil
        } catch { err = error.localizedDescription }
    }
}

// MARK: 连接流程（开始 → 浏览器授权 → 把地址贴回来）

struct HubConnectFlow: View {
    @Environment(HubModel.self) private var hub
    @Environment(\.dismiss) private var dismiss
    let connector: JObj
    @State private var session: String?
    @State private var authURL: String?
    @State private var pasted = ""
    @State private var busy = false
    @State private var err: String?
    @State private var done = false

    var body: some View {
        List {
            Section {
                Text("1. 点“开始连接”，在手机浏览器里登录并授权。\n2. 授权完成后，复制浏览器地址栏里的完整地址，贴到下面。")
                    .font(.system(size: 14)).foregroundStyle(Theme.secondary)
            }
            Section("第一步") {
                if connector.s("status") == "installed_disabled" { Text("已安装但还没启用，连接后会自动启用").font(.system(size: 12)).foregroundStyle(Theme.secondary) }
                Button { Task { await start() } } label: { Text(busy && session == nil ? "请求中…" : (session == nil ? "开始连接" : "重新开始")) }
                    .disabled(busy)
                if let u = authURL {
                    Button("再次打开授权页") { if !openHTTPS(u) { err = "授权地址不是 https，已拦截：" + u } }
                }
            }
            if session != nil {
                Section("第二步") {
                    TextField("粘贴授权后地址栏的完整地址", text: $pasted, axis: .vertical)
                        .lineLimit(2...6).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("授权后浏览器会跳到一个打不开的 http://127.0.0.1:27890/callback?code=… 页面，这是正常的，复制整个地址即可。")
                        .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    Button("从剪贴板粘贴") { if let s = UIPasteboard.general.string { pasted = s } }
                    Button { Task { await complete() } } label: { Text(busy ? "处理中…" : "完成连接") }
                        .disabled(busy || pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if done { Section { Label("已连接", systemImage: "checkmark.circle.fill").foregroundStyle(.green) } }
            ConnErr(text: err)
        }
        .hubPage(hubName(connector))
    }

    private func start() async {
        busy = true; defer { busy = false }
        err = nil
        var body: JObj = [:]
        if let id = connector.s("id") { body["id"] = id }
        else { body["name"] = connector.s("name") ?? ""; body["url"] = connector.s("url") ?? "" }
        do {
            let r = try await hub.request("POST", HubPath.accounts + "/connector/start", body: body).value
            let j = (r as? JObj) ?? [:]
            if j.b("connected") == true {   // 之前已授权过
                done = true; Haptic.success()
                await hub.load("accounts", HubPath.accounts, keys: ["items", "accounts", "data"])
                return
            }
            guard let sid = j.s("sessionId", "session_id", "session") else { err = "后端没有返回 sessionId：" + hubPretty(r); return }
            session = sid
            if let u = j.s("authUrl", "authorizeUrl", "authorizationUrl", "auth_url", "url") {
                authURL = u
                if !openHTTPS(u) { err = "授权地址不是 https，已拦截：" + u }
            } else { err = "后端没有返回授权地址：" + hubPretty(r) }
        } catch { err = error.localizedDescription }
    }

    private func complete() async {
        guard let sid = session else { return }
        busy = true; defer { busy = false }
        err = nil
        do {
            _ = try await hub.request("POST", HubPath.accounts + "/connector/complete",
                                      body: ["sessionId": sid, "redirectUrl": pasted.trimmingCharacters(in: .whitespacesAndNewlines)] as JObj)
            pasted = ""
            done = true
            Haptic.success()
            await hub.load("accounts", HubPath.accounts, keys: ["items", "accounts", "data"])
            try? await Task.sleep(nanoseconds: 900_000_000)
            dismiss()
        } catch { err = error.localizedDescription }
    }
}

// MARK: 自定义地址

struct HubCustomConnect: View {
    @State private var name = ""
    @State private var url = ""

    var body: some View {
        List {
            Section {
                TextField("名称（如 GitHub）", text: $name)
                TextField("MCP 地址（https://…）", text: $url).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            } footer: { Text("先尝试直接登录授权；服务不支持时需要访问令牌，那种连接请到 Agent 中枢里的“MCP 连接器”添加。") }
            Section {
                NavigationLink { HubConnectFlow(connector: ["name": name, "url": url] as JObj) } label: { Text("下一步") }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || !url.lowercased().hasPrefix("https://"))
            }
        }
        .hubPage("自定义地址")
    }
}

// MARK: 邮箱

struct HubEmailConnect: View {
    @Environment(HubModel.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var code = ""
    @State private var provider = "auto"
    @State private var host = ""
    @State private var smtp = ""
    @State private var busy = false
    @State private var err: String?

    private static let providers: [(String, String)] = [
        ("auto", "自动识别"), ("qq", "QQ 邮箱"), ("163", "163 邮箱"), ("126", "126 邮箱"),
        ("gmail", "Gmail"), ("outlook", "Outlook"), ("imap", "自定义 IMAP"),
    ]

    var body: some View {
        List {
            Section {
                TextField("邮箱地址", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress)
                SecureField("授权码（不是登录密码）", text: $code).textInputAutocapitalization(.never).autocorrectionDisabled()
                Picker("服务商", selection: $provider) {
                    ForEach(Self.providers, id: \.0) { Text($0.1).tag($0.0) }
                }
                if provider == "imap" {
                    TextField("IMAP 服务器（如 imap.example.com）", text: $host).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("SMTP 服务器（如 smtp.example.com）", text: $smtp).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            } footer: { Text("授权码在邮箱设置里开启 IMAP/SMTP 后点一下生成，不是登录密码。提交后不会再显示。Gmail 需要“应用专用密码”，国内网络可能连不上。") }
            Section {
                Button { Task { await submit() } } label: { Text(busy ? "连接中…" : "连接邮箱") }
                    .disabled(busy || address.isEmpty || code.isEmpty || (provider == "imap" && (host.isEmpty || smtp.isEmpty)))
                ConnErr(text: err)
            }
        }
        .hubPage("邮箱")
    }

    private func submit() async {
        busy = true; defer { busy = false }
        err = nil
        var body: JObj = ["address": address.trimmingCharacters(in: .whitespaces), "authCode": code]
        if provider != "auto" { body["provider"] = provider }
        if provider == "imap" { body["imapHost"] = host; body["smtpHost"] = smtp }
        do {
            _ = try await hub.request("POST", HubPath.accounts + "/email", body: body, timeout: 40)
            code = ""
            Haptic.success()
            await hub.load("accounts", HubPath.accounts, keys: ["items", "accounts", "data"])
            dismiss()
        } catch { err = error.localizedDescription }
    }
}

// MARK: 微信（扫码）

struct HubWeChatConnect: View {
    @Environment(HubModel.self) private var hub
    @State private var qr: UIImage?
    @State private var status = ""
    @State private var err: String?
    @State private var busy = false
    @State private var poll: Task<Void, Never>?
    @State private var ok = false

    var body: some View {
        List {
            Section {
                if let qr {
                    Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                        .frame(width: 230, height: 230).padding(12).background(.white, in: RoundedRectangle(cornerRadius: 12))
                        .frame(maxWidth: .infinity)
                }
                if ok { Label("已连接", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                else if !status.isEmpty { Text(status).font(.system(size: 14)).foregroundStyle(Theme.secondary) }
                Button { Task { await start() } } label: { Text(busy ? "获取中…" : (qr == nil ? "获取二维码" : "重新获取")) }.disabled(busy)
                ConnErr(text: err)
            } footer: { Text("用微信“扫一扫”扫上面的码并确认。只有扫码的这个微信能和助手对话。") }
        }
        .hubPage("微信")
        .onDisappear { poll?.cancel() }
    }

    private func start() async {
        poll?.cancel()
        busy = true; defer { busy = false }
        err = nil; ok = false; status = ""
        do {
            let r = try await hub.request("POST", HubPath.accounts + "/wechat/qr", body: [:] as JObj).value
            let j = (r as? JObj) ?? [:]
            guard let content = j.s("qrContent", "qr_content", "qr"), let img = qrImage(content) else {
                err = "后端没有返回二维码内容：" + hubPretty(r); return
            }
            qr = img
            status = "等待扫码…"
            let sid = j.s("session", "sessionId", "session_id") ?? ""
            poll = Task { await watch(sid) }
        } catch { err = error.localizedDescription }
    }

    private func watch(_ sid: String) async {
        for _ in 0..<90 {
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            do {
                let v = try await hub.request("GET", HubPath.accounts + "/wechat/qr/status", query: ["session": sid]).value
                let j = (v as? JObj) ?? [:]
                let st = (j.s("status", "state") ?? "").lowercased()
                if st == "refreshed", let c = j.s("qrContent", "qr_content"), let img = qrImage(c) { qr = img; status = "二维码已刷新，请重新扫"; continue }
                if j.b("connected") == true || st == "connected" {
                    ok = true; status = ""; Haptic.success()
                    await hub.load("accounts", HubPath.accounts, keys: ["items", "accounts", "data"])
                    return
                }
                if st == "expired" { status = "二维码已过期，请重新获取"; return }
                status = st == "scanned" ? "已扫码，请在微信里确认" : "等待扫码…"
            } catch { err = error.localizedDescription; return }
        }
        status = "等待超时，请重新获取二维码"
    }
}

// MARK: 飞书 / QQ 机器人

struct HubPlatformConnect: View {
    @Environment(HubModel.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @State private var platform = "feishu"
    @State private var appId = ""
    @State private var secret = ""
    @State private var allowed = ""
    @State private var busy = false
    @State private var err: String?

    var body: some View {
        List {
            Section {
                Picker("平台", selection: $platform) {
                    Text("飞书").tag("feishu")
                    Text("QQ 机器人").tag("qqbot")
                }.pickerStyle(.segmented)
                TextField("App ID", text: $appId).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("App Secret", text: $secret).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("允许对话的用户（可不填：首次对话会先让你确认配对）", text: $allowed).textInputAutocapitalization(.never).autocorrectionDisabled()
            } footer: { Text("先在对应开放平台创建应用，把 App ID 和 Secret 填在这里（只有这一种方式，没有扫码）。Secret 提交后不会再显示。") }
            Section {
                Button { Task { await submit() } } label: { Text(busy ? "连接中…" : "连接") }.disabled(busy || appId.isEmpty || secret.isEmpty)
                ConnErr(text: err)
            }
        }
        .hubPage("飞书 / QQ")
    }

    private func submit() async {
        busy = true; defer { busy = false }
        err = nil
        var fields: JObj = ["appId": appId.trimmingCharacters(in: .whitespaces), "appSecret": secret]
        if !allowed.trimmingCharacters(in: .whitespaces).isEmpty { fields["allowedUsers"] = allowed.trimmingCharacters(in: .whitespaces) }
        let body: JObj = ["platform": platform, "fields": fields]
        do {
            _ = try await hub.request("POST", HubPath.accounts + "/platform", body: body, timeout: 40)
            secret = ""
            Haptic.success()
            await hub.load("accounts", HubPath.accounts, keys: ["items", "accounts", "data"])
            dismiss()
        } catch { err = error.localizedDescription }
    }
}
