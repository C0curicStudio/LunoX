import SwiftUI

// 云电脑的“平台列表”：名称 + 登录网址，由用户自己增删。
// 登录全部发生在云桌面里（账号、验证码、扫码都由用户自己完成），这里不保存任何密码，只记录“是否已登录”。

struct DesktopPlatform: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = ""
    var url = ""
    var loggedIn = false
}

@MainActor @Observable
final class DesktopPlatforms {
    static let shared = DesktopPlatforms()
    var items: [DesktopPlatform] { didSet { save() } }

    init() {
        if let d = UserDefaults.standard.data(forKey: "desktop.platforms"), let l = try? JSONDecoder().decode([DesktopPlatform].self, from: d) { items = l }
        else { items = [] }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: "desktop.platforms") }
    }
}

struct PlatformsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model = DesktopPlatforms.shared
    @State private var name = ""
    @State private var url = ""
    /// 点平台：让云桌面的浏览器打开它的登录页
    let open: (DesktopPlatform) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($model.items) { $p in
                        HStack(spacing: 12) {
                            Button { Haptic.tap(); open(p); dismiss() } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(p.name).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text)
                                    Text(p.url).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                                }
                            }.buttonStyle(.plain)
                            Spacer(minLength: 0)
                            Button { p.loggedIn.toggle(); Haptic.select() } label: {
                                Label(p.loggedIn ? "已登录" : "未登录", systemImage: p.loggedIn ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 12)).foregroundStyle(p.loggedIn ? Color.green : Theme.secondary)
                            }.buttonStyle(.plain)
                        }
                    }
                    .onDelete { model.items.remove(atOffsets: $0) }
                    if model.items.isEmpty { Text("还没有平台。在下面添加名称和登录网址。").font(.footnote).foregroundStyle(Theme.secondary) }
                } footer: { Text("点平台会让云桌面的浏览器打开登录页（需要先点右上角手势图标接管，没接管时只会复制网址）。登录由你在云桌面里自己完成，登录一次后 agent 直接复用；过期了再登一次。这里不保存任何密码。") }
                Section("添加平台") {
                    TextField("名称，如 微信网页版", text: $name)
                    TextField("登录网址，如 https://example.com/login", text: $url).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("添加") {
                        var u = url.trimmingCharacters(in: .whitespaces)
                        if !u.isEmpty, !u.contains("://") { u = "https://" + u }
                        model.items.append(DesktopPlatform(name: name.trimmingCharacters(in: .whitespaces), url: u))
                        name = ""; url = ""
                    }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || url.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle("登录平台").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { Image(systemName: "xmark") } } }
        }
        .presentationDetents([.medium, .large])
    }
}
