import SwiftUI

struct SandboxView: View {
    private let sb = SandboxManager.shared
    @AppStorage("sandboxURL") private var url = ""
    @State private var showImporter = false
    @State private var command = "uname -a && cat /etc/alpine-release"
    @State private var output = ""
    @State private var running = false

    private var statusText: String {
        switch sb.status {
        case .notInstalled: return "未安装"
        case .installing(let s): return s
        case .installed: return "已安装（首次使用时启动）"
        case .booting: return "正在启动…"
        case .ready: return "运行中"
        case .failed(let m): return m
        }
    }

    var body: some View {
        List {
            Section {
                HStack { Text("状态"); Spacer(); Text(statusText).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
            } footer: {
                Text("在手机里运行一个 Alpine Linux（ARM64，基于 iSH）。开启“工具调用”后，模型可以用 run_shell 在里面执行命令、装软件、跑脚本。沙盒不随 App 打包，需要单独安装；这部分代码使用 GPL-3.0 协议。")
            }
            if !sb.installed {
                Section {
                    if SandboxManager.bundledZip != nil {
                        Button("安装 Linux 沙盒") { Task { await sb.installBundled() } }
                    }
                } footer: { Text("系统包已经在 App 里（约 4MB，安装后约 10MB），按需安装；不需要时不会占用空间或内存。安装后在“工具与 MCP”里开启工具调用，模型就能用 run_shell 在里面执行命令。") }
                Section {
                    Button("导入 rootfs 压缩包（.zip）") { showImporter = true }
                    TextField("或填写下载地址", text: $url)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("从地址下载并安装") { Task { await sb.install(fromURL: url) } }
                        .disabled(url.isEmpty)
                } header: { Text("其他安装方式") } footer: {
                    Text("也可以导入自己的 rootfs 压缩包。")
                }
            } else {
                Section("终端") {
                    TextField("命令", text: $command, axis: .vertical)
                        .font(.system(size: 14, design: .monospaced))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button {
                        Task {
                            running = true; output = ""
                            let r = await sb.runTool(command, timeout: 60)
                            output = r.text; running = false
                        }
                    } label: {
                        HStack { Text("运行"); if running { Spacer(); ProgressView() } }
                    }
                    .disabled(running || command.isEmpty)
                    if !output.isEmpty {
                        Text(output).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    }
                }
                Section {
                    Button("卸载沙盒", role: .destructive) { sb.uninstall() }
                } footer: { Text("卸载后需要重启 App 才能完全释放内存。") }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Linux 沙盒")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.zip]) { r in
            if case .success(let u) = r { Task { await sb.install(from: u) } }
        }
    }
}
