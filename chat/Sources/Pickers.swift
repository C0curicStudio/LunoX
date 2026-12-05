import SwiftUI

// MARK: 模型选择

enum ModelTags {
    static func vision(_ n: String) -> Bool {
        let s = n.lowercased()
        return ["vision", "-vl", "vl-", "4o", "gpt-4.1", "gpt-5", "claude", "gemini", "4v", "omni", "kimi-k2.5", "kimi-k3", "qwen3-vl", "pixtral", "llava"].contains { s.contains($0) }
    }
    static func reasoning(_ n: String) -> Bool {
        let s = n.lowercased()
        return ["o1", "o3", "o4", "r1", "reasoner", "thinking", "gpt-5", "claude-3-7", "claude-4", "claude-opus", "claude-sonnet", "gemini-2.5", "gemini-3", "qwq", "kimi-k", "grok-3", "grok-4", "glm-4.5", "glm-5"].contains { s.contains($0) }
    }
}

/// 按名称归“系列”：deepseek-v4-flash / DeepSeek-V4-Pro → DeepSeek
enum ModelSeries {
    static func key(_ name: String) -> String {
        var n = name
        if let i = n.lastIndex(of: "/") { n = String(n[n.index(after: i)...]) }
        let letters = n.prefix(while: { $0.isLetter })
        if letters.count >= 2 { return String(letters).lowercased() }
        // o1-mini、4o 之类：取到第一个分隔符
        let head = n.prefix(while: { $0 != "-" && $0 != "_" && $0 != ":" && $0 != " " })
        return head.isEmpty ? n.lowercased() : String(head).lowercased()
    }

    /// 返回 (系列名, 模型们)，系列按名称排序，系列内保持原顺序。
    static func group(_ models: [String]) -> [(name: String, models: [String])] {
        var order: [String] = []
        var map: [String: [String]] = [:]
        for m in models {
            let k = key(m)
            if map[k] == nil { order.append(k) }
            map[k, default: []].append(m)
        }
        return order.sorted().map { k in
            let list = map[k] ?? []
            // 展示名：用带大写的那种写法（DeepSeek 而不是 deepseek）
            var shown = k
            for m in list {
                var n = m
                if let i = n.lastIndex(of: "/") { n = String(n[n.index(after: i)...]) }
                let l = n.prefix(while: { $0.isLetter })
                if l.count >= 2, l.contains(where: { $0.isUppercase }) { shown = String(l); break }
            }
            if shown == k, let f = k.first { shown = String(f).uppercased() + k.dropFirst() }
            return (shown, list.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        }
    }
}

enum PickerPage: Hashable { case effort, more }

/// 选择模型：常用模型 + 思考强度 + 更多模型（和 Claude App 一样放在一起）。
struct ModelPickerSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var path: [PickerPage] = []

    private struct Item: Identifiable {
        let id: String
        let provider: Provider?
        let model: String
        let local: LocalModel?
    }

    private var items: [Item] {
        var out: [Item] = []
        func add(_ p: Provider, _ m: String) {
            let id = p.id.uuidString + "|" + m
            if !out.contains(where: { $0.id == id }) { out.append(Item(id: id, provider: p, model: m, local: nil)) }
        }
        if let lm = store.localModel { out.append(Item(id: "local|\(lm.id)", provider: nil, model: lm.name, local: lm)) }
        else if let p = store.provider, let m = store.effectiveModel { add(p, m) }
        for k in store.prefs.favModels {
            let parts = k.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let p = store.providers.first(where: { $0.id.uuidString == parts[0] }), p.shownModels.contains(parts[1]) else { continue }
            add(p, parts[1])
        }
        if out.count < 4, let p = store.provider { for m in p.shownModels where out.count < 4 { add(p, m) } }
        return Array(out.prefix(6))
    }

    var body: some View {
        if store.cloudMode { CloudModelPicker() } else { localBody }
    }

    private var localBody: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 14) {
                    if items.isEmpty {
                        Text("还没有模型").font(.system(size: 15)).foregroundStyle(Theme.secondary).frame(maxWidth: .infinity).padding(.top, 30)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(items) { it in quickRow(it) }
                        }
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    }
                    if store.localModel == nil, store.effectiveModel != nil {
                        navRow("思考强度", value: store.currentCaps?.reasoning == true ? EffortInfo.name(ModelCatalog.shared.effective(store.prefs.reasoning, store.provider, store.effectiveModel)) : "未识别") { path.append(.effort) }
                    }
                    navRow("更多模型", value: nil) { path.append(.more) }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .background(Theme.bg)
            .navigationTitle("选择模型").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                }
            }
            .navigationDestination(for: PickerPage.self) { pg in
                switch pg {
                case .effort: EffortPage()
                case .more: AllModelsView(close: { dismiss() })
                }
            }
            .onAppear {
                if store.pickerEffort { store.pickerEffort = false; path = [.effort] }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func quickRow(_ it: Item) -> some View {
        let selected = it.local != nil ? store.localSelectedID == it.local?.id : (store.localSelectedID == nil && store.provider?.id == it.provider?.id && store.effectiveModel == it.model)
        let caps = it.provider.map { ModelCatalog.shared.caps($0, it.model) }
        var sub = it.provider?.name.isEmpty == false ? it.provider!.name : (it.local != nil ? "本地模型" : "")
        if let caps {
            var tags: [String] = []
            if caps.reasoning { tags.append("思考") }
            if caps.vision { tags.append("识图") }
            if caps.context > 0 { tags.append(CapChips.size(caps.context)) }
            if !tags.isEmpty { sub += (sub.isEmpty ? "" : " · ") + tags.joined(separator: " · ") }
        }
        return Button {
            Haptic.select()
            if let lm = it.local { store.selectLocal(lm.id) } else if let p = it.provider { store.select(p, it.model) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { dismiss() }
        } label: {
            HStack(spacing: 12) {
                BrandIcon(name: it.model, fallback: (it.provider?.name ?? "") + " " + (it.provider?.baseURL ?? ""), size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(ModelCatalog.shared.shortName(it.provider, it.model)).font(.system(size: 17)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(sub).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if selected { Image(systemName: "checkmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.accent) }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { if it.id != items.last?.id { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 64) } }
    }

    private func navRow(_ title: String, value: String?, _ action: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); action() } label: {
            HStack {
                Text(title).font(.system(size: 17)).foregroundStyle(Theme.text)
                Spacer()
                if let value { Text(value).font(.system(size: 17)).foregroundStyle(Theme.secondary) }
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.secondary.opacity(0.7))
            }
            .padding(.horizontal, 18).frame(height: 54)
            .background(Theme.surface, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle(scale: 0.98))
    }
}

/// 思考强度：只列出当前模型真正支持的档位（来自服务商返回或按模型系列推断）。
struct EffortPage: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let levels = store.currentCaps?.levels ?? []
        let cur = ModelCatalog.shared.effective(store.prefs.reasoning, store.provider, store.effectiveModel)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if levels.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("这个模型没有被识别为思考模型").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.text)
                        Text("服务商没有返回思考能力，模型名也没认出来。如果它其实支持思考，可以手动打开档位。").font(.system(size: 14)).foregroundStyle(Theme.secondary)
                        Button {
                            Haptic.confirm()
                            if let p = store.provider, let m = store.effectiveModel { withAnimation(.snappy) { ModelCatalog.shared.setForced(p, m, true) } }
                        } label: {
                            Text("按思考模型使用").font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.onAccent)
                                .frame(maxWidth: .infinity).frame(height: 46).background(Theme.accent, in: Capsule())
                        }.buttonStyle(PressStyle(scale: 0.97))
                    }
                    .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                }
                if !levels.isEmpty, let p = store.provider, let m = store.effectiveModel, ModelCatalog.shared.isForced(p, m) {
                    Button("取消手动标记") { ModelCatalog.shared.setForced(p, m, false) }
                        .font(.system(size: 14)).foregroundStyle(Theme.secondary).padding(.horizontal, 6)
                }
                VStack(spacing: 0) {
                    ForEach(levels, id: \.self) { n in
                        Button {
                            Haptic.select()
                            withAnimation(.snappy) { store.prefs.reasoning = n }
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 8) {
                                        Text(EffortInfo.name(n)).font(.system(size: 17)).foregroundStyle(Theme.text)
                                        if n == 3 { Text("推荐").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                                            .padding(.horizontal, 8).frame(height: 22).background(Theme.userBubble, in: Capsule()) }
                                    }
                                    Text(EffortInfo.sub(n)).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                                }
                                Spacer()
                                if n == cur { Image(systemName: "checkmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.accent) }
                            }
                            .padding(.horizontal, 18).padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .overlay(alignment: .bottom) { if n != levels.last { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 18) } }
                    }
                }
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                Text("档位来自服务商返回的模型信息，没有返回时按模型系列推断。投入程度越高，回复越详尽，但耗时越长，也更耗额度。")
                    .font(.system(size: 13)).foregroundStyle(Theme.secondary).padding(.horizontal, 6)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .background(Theme.bg)
        .navigationTitle("思考强度").navigationBarTitleDisplayMode(.inline)
    }
}

/// 全部模型（按服务商、系列折叠），带品牌图标、能力标签和收藏。
struct AllModelsView: View {
    @Environment(AppStore.self) private var store
    let close: () -> Void
    @State private var query = ""
    /// "all" / "local" / 服务商 id
    @State private var tab = "all"
    @State private var open = Set<String>()

    private func match(_ s: String) -> Bool { query.isEmpty || s.localizedCaseInsensitiveContains(query) }

    private var providerTabs: [(id: String, name: String)] {
        store.providers.filter { $0.enabled && $0.cloud == store.cloudMode }.map { ($0.id.uuidString, $0.name.isEmpty ? "未命名" : $0.name) }
    }

    var body: some View {
        Group {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    tabs
                    if tab == "all" || tab == "local" {
                        let locals = store.localModels.filter { match($0.name) }
                        if !locals.isEmpty {
                            group("本地模型", icon: "iphone") {
                                ForEach(locals) { lm in
                                    row(lm.name, p: nil, selected: store.localSelectedID == lm.id, tags: false) {
                                        store.selectLocal(lm.id); done()
                                    }
                                }
                            }
                        }
                    }
                    ForEach(store.providers.filter { $0.enabled && $0.cloud == store.cloudMode }) { p in
                        if tab == "all" || tab == p.id.uuidString { providerSection(p) }
                    }
                    if store.provider == nil && (store.cloudMode || store.localModels.isEmpty) {
                        Text(store.cloudMode ? "还没有云端 Agent（设置 › 服务商 里添加并打开“云端 Agent”）" : "还没有模型").font(.system(size: 15)).foregroundStyle(Theme.secondary).frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    Button {
                        Haptic.tap(); close()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { store.showSettings = true }
                    } label: {
                        Label("管理服务商与模型", systemImage: "slider.horizontal.3")
                            .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.accent)
                            .frame(maxWidth: .infinity).frame(height: 46)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }.buttonStyle(PressStyle(scale: 0.97))
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .background(Theme.bg)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索模型")
            .navigationTitle("更多模型")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { openSelected() }
        }
    }

    // MARK: 服务商标签

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("全部", on: tab == "all") { tab = "all" }
                if !store.localModels.isEmpty { chip("本地", on: tab == "local") { tab = "local" } }
                ForEach(providerTabs, id: \.id) { t in
                    chip(t.name, on: tab == t.id) { tab = t.id }
                }
            }
        }
    }

    // MARK: 服务商分组（按系列折叠）

    @ViewBuilder
    private func providerSection(_ p: Provider) -> some View {
        let ms = p.shownModels.filter { match($0) || match(p.name) }
        if !ms.isEmpty {
            let series = ModelSeries.group(ms)
            let icon = p.kind == .anthropic ? "sparkle" : (p.kind == .gemini ? "diamond" : "cpu")
            VStack(alignment: .leading, spacing: 8) {
                Label("\(p.name.isEmpty ? "未命名" : p.name) · \(ms.count)", systemImage: icon)
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.secondary).padding(.leading, 4)
                VStack(spacing: 0) {
                    ForEach(series, id: \.name) { g in seriesView(p, g.name, g.models) }
                }
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    private func isSelected(_ p: Provider, _ m: String) -> Bool {
        store.localSelectedID == nil && store.provider?.id == p.id && store.effectiveModel == m
    }

    @ViewBuilder
    private func seriesView(_ p: Provider, _ name: String, _ models: [String]) -> some View {
        if models.count == 1, let m = models.first {
            row(m, p: p, selected: isSelected(p, m), tags: true) { store.select(p, m); done() }
        } else {
            let key = p.id.uuidString + "|" + name
            let expanded = !query.isEmpty || open.contains(key)
            let hasSel = models.contains { isSelected(p, $0) }
            Button {
                Haptic.select()
                withAnimation(.snappy(duration: 0.28)) {
                    if open.contains(key) { open.remove(key) } else { open.insert(key) }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text(name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
                    Text("\(models.count)").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    Spacer(minLength: 8)
                    if hasSel && !expanded { Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent) }
                }
                .padding(.horizontal, 14).frame(minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 14) }
            if expanded {
                ForEach(models, id: \.self) { m in
                    row(m, p: p, selected: isSelected(p, m), tags: true, indent: true) { store.select(p, m); done() }
                        .transition(.opacity)
                }
            }
        }
    }

    /// 打开时把当前选中模型所在的系列展开
    private func openSelected() {
        guard store.localSelectedID == nil, let p = store.provider, let m = store.effectiveModel else { return }
        let k = ModelSeries.group(p.shownModels).first(where: { $0.models.contains(m) })?.name
        if let k { open.insert(p.id.uuidString + "|" + k) }
    }

    private func done() {
        Haptic.select()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { close() }
    }

    private func chip(_ t: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button { Haptic.select(); withAnimation(.snappy) { action() } } label: {
            Text(t).font(.system(size: 14, weight: .medium))
                .foregroundStyle(on ? Theme.onAccent : Theme.text)
                .padding(.horizontal, 14).frame(height: 34)
                .background(on ? Theme.accent : Theme.surface, in: Capsule())
                .overlay(Capsule().stroke(Theme.hairline, lineWidth: on ? 0 : 0.5))
        }.buttonStyle(PressStyle(scale: 0.94)).animation(.snappy, value: on)
    }

    private func group<C: View>(_ title: String, icon: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.secondary).padding(.leading, 4)
            VStack(spacing: 0) { content() }
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func row(_ name: String, p: Provider?, selected: Bool, tags: Bool, indent: Bool = false, _ action: @escaping () -> Void) -> some View {
        let caps = p.map { ModelCatalog.shared.caps($0, name) }
        return HStack(spacing: 6) {
            Button(action: action) {
                HStack(spacing: 10) {
                    BrandIcon(name: name, fallback: (p?.name ?? "") + " " + (p?.baseURL ?? ""), size: 30)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                        if tags, let caps { CapChips(caps: caps) }
                    }
                    Spacer(minLength: 8)
                    if selected { Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent).transition(.scale) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let p {
                let fav = store.isFav(p, name)
                Button { Haptic.select(); withAnimation(.snappy) { store.toggleFav(p, name) } } label: {
                    Image(systemName: fav ? "heart.fill" : "heart").font(.system(size: 17))
                        .foregroundStyle(fav ? Theme.accent : Theme.secondary).frame(width: 34, height: 40)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, indent ? 28 : 14).padding(.trailing, 8).padding(.vertical, 8).frame(minHeight: 54)
        .background(selected ? Theme.accent.opacity(0.08) : Color.clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, indent ? 28 : 14) }
    }
}

// MARK: 工具面板

struct ToolsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var localOpen = true
    @State private var mcpOpen = true
    @State private var wsOpen = true
    @State private var sandbox = false

    private var catalog: [String] { ToolMeta.catalog }
    private func enabled(_ n: String) -> Bool { !store.prefs.disabledTools.contains(n) }

    private func binding(_ n: String) -> Binding<Bool> {
        Binding(get: { enabled(n) }, set: { on in
            Haptic.select()
            if on { store.prefs.disabledTools.removeAll { $0 == n } }
            else if !store.prefs.disabledTools.contains(n) { store.prefs.disabledTools.append(n) }
            store.save()
        })
    }

    var body: some View {
        @Bindable var store = store
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("工具").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text).frame(maxWidth: .infinity).padding(.top, 14).padding(.bottom, 8)
                toggleRow("wrench.and.screwdriver", "启用工具调用", "允许模型调用下面的工具、MCP 与沙盒", $store.toolsEnabled)
                toggleRow("sparkles", "智能挑选工具", "只带和问题相关的工具，省 token、少绕弯", Binding(get: { store.prefs.smartTools }, set: { store.prefs.smartTools = $0; store.save() }))

                header("本地工具", "\(catalog.filter(enabled).count)/\(catalog.count)", $localOpen)
                if localOpen {
                    toggleRow("paintpalette", "图像生成", "用服务商的绘图模型出图", Binding(get: { store.imageMode }, set: { store.imageMode = $0; if $0 { store.videoMode = false } }))
                    toggleRow("film", "视频生成", "用服务商的视频模型出片", Binding(get: { store.videoMode }, set: { store.videoMode = $0; if $0 { store.imageMode = false } }))
                    ForEach(catalog, id: \.self) { n in
                        let i = ToolMeta.info(n)
                        toggleRow(i.icon, i.title, nil, binding(n))
                    }
                }

                if !store.mcpServers.isEmpty {
                    header("MCP服务器", "\(store.mcpServers.filter { $0.enabled }.count)/\(store.mcpServers.count)", $mcpOpen)
                    if mcpOpen {
                        ForEach(store.mcpServers.indices, id: \.self) { i in
                            toggleRow("paperclip", store.mcpServers[i].name.isEmpty ? "MCP" : store.mcpServers[i].name,
                                      URL(string: store.mcpServers[i].url)?.host(), Binding(
                                        get: { store.mcpServers[i].enabled },
                                        set: { store.mcpServers[i].enabled = $0; Haptic.select(); store.save() }))
                        }
                    }
                }

                HStack(spacing: 12) {
                    Image(systemName: "text.line.first.and.arrowtriangle.forward").font(.system(size: 18)).foregroundStyle(Theme.text).frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("上下文条数").font(.system(size: 16)).foregroundStyle(Theme.text)
                        Text(store.prefs.contextCount == 0 ? "不限制，带上整段对话" : "只带最近 \(store.prefs.contextCount) 条消息，省 token").font(.system(size: 12.5)).foregroundStyle(Theme.secondary)
                    }
                    Spacer(minLength: 8)
                    Stepper("", value: Binding(get: { store.prefs.contextCount }, set: { store.prefs.contextCount = max(0, $0); Haptic.select(); store.save() }), in: 0...200, step: 2).labelsHidden()
                }
                .frame(minHeight: 58)

                header("工作区", nil, $wsOpen)
                if wsOpen {
                    infoRow("shippingbox", "Linux 沙盒", SandboxManager.shared.installed ? "Alpine ARM64" : "未安装", chevron: true) { sandbox = true }
                    infoRow("folder", "工作目录", "/root", chevron: false) {}
                    infoRow("externaldrive", "环境", SandboxManager.shared.installed ? "就绪" : "去安装", chevron: true) { sandbox = true }
                    permissionRow
                }
                Spacer(minLength: 30)
            }
            .padding(.horizontal, 16)
        }
        .background(Theme.bg)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $sandbox) { NavigationStack { SandboxView() }.popup() }
    }

    private func header(_ t: String, _ count: String?, _ open: Binding<Bool>) -> some View {
        Button {
            Haptic.select()
            withAnimation(.snappy(duration: 0.3)) { open.wrappedValue.toggle() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold))
                    .rotationEffect(.degrees(open.wrappedValue ? 0 : -90)).frame(width: 24)
                Text(t).font(.system(size: 16, weight: .medium))
                Spacer()
                if let count { Text(count).font(.system(size: 15)) }
            }
            .foregroundStyle(Theme.secondary)
            .frame(height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func toggleRow(_ icon: String, _ title: String, _ sub: String?, _ on: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 18)).foregroundStyle(on.wrappedValue ? Theme.accent : Theme.text).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
                if let sub { Text(sub).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: on).labelsHidden().tint(Theme.accent)
        }
        .frame(minHeight: 54)
    }

    private func infoRow(_ icon: String, _ title: String, _ value: String, chevron: Bool, _ action: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); action() } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Theme.text).frame(width: 26)
                Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
                Spacer()
                Text(value).font(.system(size: 15)).foregroundStyle(Theme.secondary)
                if chevron { Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.secondary) }
            }
            .frame(minHeight: 54).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var permissionRow: some View {
        Menu {
            Button { store.prefs.askBeforeRun = true; Haptic.select(); store.save() } label: {
                Label("请求批准", systemImage: store.prefs.askBeforeRun ? "checkmark" : "hand.raised")
            }
            Button { store.prefs.askBeforeRun = false; Haptic.select(); store.save() } label: {
                Label("自动执行", systemImage: store.prefs.askBeforeRun ? "bolt" : "checkmark")
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "shield").font(.system(size: 18)).foregroundStyle(Theme.text).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text("权限").font(.system(size: 16)).foregroundStyle(Theme.text)
                    Text("命令、写日历、写剪切板等敏感工具会在执行前询问").font(.system(size: 12.5)).foregroundStyle(Theme.secondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                Text(store.prefs.askBeforeRun ? "请求批准" : "自动执行").font(.system(size: 15)).foregroundStyle(Theme.secondary)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
            }
            .frame(minHeight: 58)
        }
    }
}

// MARK: 对话导航 / 查找

struct MiniMapSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private struct Item: Identifiable { let id: UUID; let target: UUID; let user: Bool; let text: String; let date: Date }

    private var items: [Item] {
        guard let c = store.current else { return [] }
        var out: [Item] = []
        var head: UUID?
        var prevAssistant = false
        for m in c.messages where !m.hidden && m.role != .system {
            if m.role == .assistant {
                if !prevAssistant { head = m.id }
                prevAssistant = true
            } else { prevAssistant = false }
            let text = (m.role == .assistant ? ThinkSplit.split(m.text).body : m.text).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            if !query.isEmpty && !text.localizedCaseInsensitiveContains(query) { continue }
            out.append(Item(id: m.id, target: m.role == .user ? m.id : (head ?? m.id), user: m.role == .user, text: text, date: m.date))
        }
        return out
    }

    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "M月d日 ahh:mm"; return f
    }()

    private var modelName: String { store.activeModelName ?? "模型" }

    var body: some View {
        let list = items
        VStack(spacing: 14) {
            ZStack {
                Text("对话大纲").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text)
                HStack {
                    Button { Haptic.tap(); dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.text)
                            .frame(width: 46, height: 46).glass(Circle(), interactive: true).contentShape(Circle())
                    }.buttonStyle(PressStyle(scale: 0.92))
                    Spacer()
                    Menu {
                        Button { dismiss(); store.clearContext() } label: { Label("清除上下文", systemImage: "scissors") }
                        if let c = store.current {
                            ShareLink(item: store.markdown(c)) { Label("导出为 Markdown", systemImage: "square.and.arrow.up") }
                        }
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.text)
                            .frame(width: 46, height: 46).glass(Circle(), interactive: true).contentShape(Circle())
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 18)

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 18)).foregroundStyle(Theme.text)
                TextField("消息中的字词", text: $query).font(.system(size: 17))
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.secondary) }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16).frame(height: 48)
            .background(Theme.surface, in: Capsule()).overlay(Capsule().stroke(Theme.hairline, lineWidth: 0.5))
            .padding(.horizontal, 16)

            ScrollView {
                if list.isEmpty {
                    Text(query.isEmpty ? "还没有消息" : "没有找到相关内容").font(.system(size: 15)).foregroundStyle(Theme.secondary).padding(.top, 40)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, it in
                            Button { Haptic.tap(); dismiss(); store.jump(to: it.target) } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    avatar(it.user)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(it.user ? "你" : modelName).font(.system(size: 15)).foregroundStyle(Theme.secondary).lineLimit(1)
                                        Text(snippet(it.text)).font(.system(size: 17)).foregroundStyle(Theme.text)
                                            .lineLimit(3).multilineTextAlignment(.leading)
                                        Text(Self.fmt.string(from: it.date)).font(.system(size: 14)).foregroundStyle(Theme.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 14).padding(.horizontal, 16)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            if i < list.count - 1 { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 64).padding(.trailing, 16) }
                        }
                    }
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .padding(.horizontal, 16).padding(.bottom, 20)
                }
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder private func avatar(_ user: Bool) -> some View {
        if user {
            Image(systemName: "person.fill").font(.system(size: 17)).foregroundStyle(Theme.secondary)
                .frame(width: 38, height: 38).background(Theme.userBubble, in: Circle())
        } else {
            BrandIcon(name: store.activeModelName ?? "", fallback: (store.provider?.name ?? "") + " " + (store.provider?.baseURL ?? ""), size: 38)
        }
    }

    /// 查找时截取命中词附近的片段。
    private func snippet(_ t: String) -> String {
        guard !query.isEmpty, let r = t.range(of: query, options: .caseInsensitive) else { return t }
        let start = t.index(r.lowerBound, offsetBy: -20, limitedBy: t.startIndex) ?? t.startIndex
        return (start == t.startIndex ? "" : "…") + String(t[start...].prefix(90))
    }
}

// MARK: 工具授权卡片

struct ToolApprovalCard: View {
    let req: ApprovalRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: ToolMeta.info(req.tool).icon).foregroundStyle(Theme.accent)
                Text("允许“\(req.title)”？").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
            }
            if !req.detail.isEmpty {
                Text(req.detail).font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.secondary).lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10).background(Theme.bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            HStack(spacing: 8) {
                btn("拒绝", fill: false) { req.reply(0) }
                btn("始终允许", fill: false) { req.reply(2) }
                btn("允许", fill: true) { req.reply(1) }
            }
        }
        .padding(14)
        .glass(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
    }

    private func btn(_ t: String, fill: Bool, _ action: @escaping () -> Void) -> some View {
        Button { Haptic.confirm(); action() } label: {
            Text(t).font(.system(size: 15, weight: .medium))
                .foregroundStyle(fill ? Theme.onAccent : Theme.text)
                .frame(maxWidth: .infinity).frame(height: 40)
                .background(fill ? Theme.accent : Theme.userBubble, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }.buttonStyle(PressStyle(scale: 0.96))
    }
}
