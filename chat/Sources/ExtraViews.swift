import SwiftUI
import UniformTypeIdentifiers

// MARK: 工具 / MCP

struct ToolsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        List {
            Section {
                Toggle("启用工具调用", isOn: $store.toolsEnabled)
            } footer: {
                Text("开启后模型可以自己调用工具：获取时间、联网搜索、抓取网页，以及下面添加的 MCP 服务。需要模型支持函数调用，仅对在线模型有效。")
            }
            Section {
                Stepper("连续调用工具最多 \(store.prefs.maxRounds) 轮", value: $store.prefs.maxRounds, in: 2...50)
            } footer: {
                Text("一次回答里模型最多可以连续用几轮工具。复杂任务可以调高；列任务清单、并行子任务也在这个轮数内完成。")
            }
            Section("MCP 服务（HTTP）") {
                ForEach($store.mcpServers) { $s in
                    NavigationLink {
                        MCPEditView(server: $s)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.name.isEmpty ? "未命名" : s.name)
                                Text(s.url).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if !s.enabled { Text("已停用").font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                }
                .onDelete { store.mcpServers.remove(atOffsets: $0) }
                Button {
                    store.mcpServers.append(MCPServer())
                } label: { Label("添加 MCP 服务", systemImage: "plus.circle.fill") }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("工具与 MCP")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.toolsEnabled) { _, _ in store.save() }
        .onChange(of: store.prefs.maxRounds) { _, _ in store.save() }
        .onChange(of: store.mcpServers) { _, _ in store.save() }
    }
}

struct MCPEditView: View {
    @Binding var server: MCPServer
    @State private var testing = false
    @State private var result: String?

    var body: some View {
        Form {
            Section {
                TextField("名称", text: $server.name)
                TextField("地址，如 https://example.com/mcp", text: $server.url)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Toggle("启用", isOn: $server.enabled)
            }
            Section {
                TextEditor(text: $server.headers).frame(minHeight: 80)
                    .font(.system(size: 14, design: .monospaced))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("请求头（每行一个）") } footer: {
                Text("例如：Authorization: Bearer xxxx")
            }
            Section {
                Button {
                    Task {
                        testing = true; result = nil
                        do {
                            let tools = try await MCPClient(server: server).listTools()
                            result = tools.isEmpty ? "连接成功，但没有工具" : "连接成功，共 \(tools.count) 个工具：\n" + tools.map { "• " + $0.name }.joined(separator: "\n")
                        } catch { result = "连接失败：\(error.localizedDescription)" }
                        testing = false
                    }
                } label: {
                    HStack { Text("测试连接"); if testing { Spacer(); ProgressView() } }
                }
                .disabled(testing || server.url.isEmpty)
                if let result { Text(result).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle(server.name.isEmpty ? "MCP 服务" : server.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 世界书

struct WorldBookView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        List {
            Section {
                ForEach($store.worldBook) { $e in
                    NavigationLink {
                        WorldEntryEditView(entry: $e)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.name.isEmpty ? "未命名" : e.name)
                                Text(e.keywords.isEmpty ? "始终生效" : e.keywords).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if !e.enabled { Text("已停用").font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                }
                .onDelete { store.worldBook.remove(atOffsets: $0) }
                Button {
                    store.worldBook.append(WorldEntry())
                } label: { Label("添加条目", systemImage: "plus.circle.fill") }
            } footer: {
                Text("最近几条消息里出现关键词时，条目内容会自动加入提示词；关键词留空则每次都加入。")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("世界书")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.worldBook) { _, _ in store.save() }
    }
}

struct WorldEntryEditView: View {
    @Binding var entry: WorldEntry

    var body: some View {
        Form {
            Section {
                TextField("名称", text: $entry.name)
                TextField("关键词，用逗号分隔", text: $entry.keywords)
                Toggle("启用", isOn: $entry.enabled)
            }
            Section("内容") { TextEditor(text: $entry.content).frame(minHeight: 200) }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle(entry.name.isEmpty ? "条目" : entry.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: 备份

struct BackupDoc: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct BackupView: View {
    @Environment(AppStore.self) private var store
    @State private var includeKeys = false
    @State private var exporting = false
    @State private var importing = false
    @State private var doc = BackupDoc(data: Data())
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle("包含服务商 Key", isOn: $includeKeys)
                Button("导出备份") {
                    doc = BackupDoc(data: store.exportBackup(includeKeys: includeKeys)); exporting = true
                }
                Button("导入备份") { importing = true }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text("备份包含对话、助手预设、世界书和 MCP 配置。图片附件不在备份里。包含 Key 的备份请妥善保管。")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("备份与导入")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exporting, document: doc, contentType: .json, defaultFilename: "LunoChat-备份") { r in
            if case .failure(let e) = r { message = "导出失败：\(e.localizedDescription)" } else { message = "已导出" }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { r in
            guard case .success(let url) = r else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let d = try? Data(contentsOf: url) { message = store.importBackup(d) } else { message = "无法读取文件" }
        }
    }
}

// MARK: 消息里的工具调用卡片

struct ToolCallCard: View {
    let call: ToolCall

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                if !call.arguments.isEmpty {
                    Text(call.arguments).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.secondary)
                }
                if let r = call.result {
                    Text(String(r.prefix(1500))).font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(call.isError ? Color.red : Theme.text)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: call.result == nil ? "hourglass" : (call.isError ? "exclamationmark.triangle" : "wrench.and.screwdriver"))
                    .foregroundStyle(Theme.secondary)
                Text(call.name).font(.system(size: 14, weight: .medium))
                if call.result == nil { ProgressView().controlSize(.small) }
            }
            .foregroundStyle(Theme.text)
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
