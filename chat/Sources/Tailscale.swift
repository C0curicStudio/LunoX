import SwiftUI
import UIKit

/// 内置 Tailscale：登录后常驻，云端 Agent 的请求自动走 tailnet。
/// 原理：Go 的 tsnet 在 App 进程内以“用户态网络”加入 tailnet（不需要 VPN 权限），
/// 并在本机 127.0.0.1 提供一个 SOCKS5 代理，只有指向 tailnet 的地址才会走它。
@MainActor @Observable
final class Tailscale {
    static let shared = Tailscale()

    struct Status: Decodable {
        var state = "off"; var authURL = ""; var ips: [String]? = nil; var name = ""; var port = 0; var error = ""
    }

    var status = Status()
    var starting = false
    private var startedAt = Date.distantPast
    var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: "ts.enabled") } }
    var authKey: String { didSet { UserDefaults.standard.set(authKey, forKey: "ts.authKey") } }
    var hostname: String { didSet { UserDefaults.standard.set(hostname, forKey: "ts.host") } }

    /// 网络层读取（可在任意线程）：本机 SOCKS5 端口，0 表示没连上
    nonisolated(unsafe) static var socksPort = 0
    private var poller: Task<Void, Never>?

    init() {
        let ud = UserDefaults.standard
        enabled = ud.bool(forKey: "ts.enabled")
        authKey = ud.string(forKey: "ts.authKey") ?? ""
        hostname = ud.string(forKey: "ts.host") ?? "lunox-" + String(UIDevice.current.name.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(12))
    }

    var stateText: String {
        switch status.state {
        case "running": return "已连接 " + (status.ips?.first ?? "")
        case "needsLogin": return "等待登录"
        case "starting": return "连接中…"
        case "error": return "出错：" + status.error
        default: return "未开启"
        }
    }
    var running: Bool { status.state == "running" }

    /// 登录后常驻：打开 App / 回到前台时自动拉起
    /// 已连接时让 tailscale 重新探测网络（从后台回来、换 Wi-Fi 后常常需要，否则看起来连着其实不通）。
    func resume() {
        guard enabled else { return }
        if running { Task.detached { LunoTSKick() }; poll(); return }
        start()
    }

    /// 一次完整的重连：先停（最多等 5 秒），再起。整个过程串行在后台，不会和“断开”互相卡住。
    func reconnect() {
        poller?.cancel(); poller = nil
        Tailscale.socksPort = 0; status = Status(state: "starting"); starting = false
        Task.detached {
            LunoTSStop()
            await MainActor.run { Tailscale.shared.start() }
        }
    }

    func start() {
        enabled = true
        // 正在启动就不重复；但超过 30 秒还没返回，视为卡住，允许再发起一次
        guard !starting || Date().timeIntervalSince(startedAt) > 30 else { return }
        startedAt = Date()
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("tailscale").path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let host = hostname.isEmpty ? "lunox" : hostname, key = authKey.trimmingCharacters(in: .whitespaces)
        starting = true
        Task.detached {
            let err = Tailscale.call { LunoTSStart(strdup(dir), strdup(host), strdup(key)) }
            await MainActor.run { Tailscale.shared.starting = false
                if !err.isEmpty { Tailscale.shared.status = Status(state: "error", error: err) }
                Tailscale.shared.poll() }
        }
    }

    func stop() {
        enabled = false; poller?.cancel(); poller = nil
        Tailscale.socksPort = 0; status = Status()
        Task.detached { LunoTSStop() }
    }

    /// 退出账号（清掉登录状态）
    func logout() {
        enabled = false; poller?.cancel(); poller = nil
        Tailscale.socksPort = 0; status = Status()
        Task.detached {
            LunoTSLogout()
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("tailscale")
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func poll() {
        poller?.cancel()
        poller = Task { [weak self] in
            var fast = 0
            while !Task.isCancelled {
                let json = await Task.detached { Tailscale.call { LunoTSStatus() } }.value
                if let d = json.data(using: .utf8), let s = try? JSONDecoder().decode(Status.self, from: d) {
                    self?.status = s
                    Tailscale.socksPort = s.state == "running" ? s.port : 0
                }
                fast += 1
                try? await Task.sleep(nanoseconds: fast < 40 ? 1_500_000_000 : 8_000_000_000)
            }
        }
    }

    nonisolated private static func call(_ f: () -> UnsafeMutablePointer<CChar>?) -> String {
        guard let p = f() else { return "" }
        defer { LunoTSFree(p) }
        return String(cString: p)
    }

    /// 给原始 TCP（VNC 等）在本机开一个转发端口，返回端口号字符串；失败以 ! 开头
    nonisolated static func forward(_ addr: String) -> String {
        call { LunoTSForward(strdup(addr)) }
    }

    /// SSH 执行一条命令（走 Go 的 x/crypto/ssh，tailnet 地址经内置 Tailscale），返回 JSON 字符串
    nonisolated static func ssh(addr: String, user: String, key: String, cmd: String, stdin: String) -> String {
        let a = strdup(addr), u = strdup(user), k = strdup(key), c = strdup(cmd), i = strdup(stdin)
        defer { free(a); free(u); free(k); free(c); free(i) }
        return call { LunoSSHExec(a, u, k, c, i) }
    }

    /// 这个地址要不要走 tailnet：100.64.0.0/10、*.ts.net、没有点的 MagicDNS 短名
    nonisolated static func routes(host: String) -> Bool {
        let h = host.lowercased()
        if h.hasSuffix(".ts.net") { return true }
        if !h.contains(".") && !h.contains(":") && h != "localhost" { return true }
        let p = h.split(separator: ".").compactMap { Int($0) }
        return p.count == 4 && p[0] == 100 && (64...127).contains(p[1])
    }
}

struct TailscaleView: View {
    @State private var ts = Tailscale.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                HStack {
                    Image(systemName: ts.running ? "checkmark.circle.fill" : "network").foregroundStyle(ts.running ? .green : Theme.secondary)
                    Text(ts.stateText).foregroundStyle(Theme.text)
                    Spacer()
                    if ts.starting || ts.status.state == "starting" { ProgressView().controlSize(.small) }
                }
                if ts.status.state == "needsLogin", let u = URL(string: ts.status.authURL), !ts.status.authURL.isEmpty {
                    Button("打开网页登录 Tailscale") { openURL(u) }
                }
                if let ips = ts.status.ips, !ips.isEmpty { LabeledContent("本机 tailnet 地址", value: ips.joined(separator: "  ")) }
            } footer: { Text("在 App 内直接加入你的 tailnet，不占用系统 VPN。登录一次后会常驻，回到 App 时自动重连。") }

            Section {
                HStack { Text("设备名"); TextField("lunox", text: $ts.hostname).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled() }
                HStack { Text("Auth Key"); SecureField("可选，tskey-…", text: $ts.authKey).multilineTextAlignment(.trailing) }
            } header: { Text("设置") } footer: { Text("填 Auth Key 可免网页登录；不填就点“连接”后用上面的按钮网页登录。") }

            Section {
                if ts.enabled {
                    Button("重新连接") { Tailscale.shared.reconnect() }
                    Button("断开") { ts.stop() }
                } else {
                    Button("连接") { ts.start() }
                }
                Button("退出账号", role: .destructive) { ts.logout() }
            } footer: { Text("云端 Agent 的地址写 tailnet 里的 IP（100.x）、MagicDNS 名或 xxx.ts.net 即可，这类地址会自动走 Tailscale，其它地址不受影响。iOS 会在 App 退到后台一段时间后挂起网络，回到前台会自动恢复。") }
        }
        .navigationTitle("Tailscale").navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden).background(Theme.bg)
    }
}
