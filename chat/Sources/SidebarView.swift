import SwiftUI

struct SidebarView: View {
    @Environment(AppStore.self) private var store
    @Environment(HubModel.self) private var hub
    let close: () -> Void
    @State private var query = ""
    @State private var tagFilter = ""
    @State private var tagTarget: UUID?
    @State private var tagText = ""
    @State private var renameTarget: UUID?
    @State private var renameText = ""

    private var filtered: [Conversation] {
        var all = store.conversations.filter { $0.cloud == store.cloudMode }.sorted { $0.updated > $1.updated }
        if !tagFilter.isEmpty { all = all.filter { $0.tag == tagFilter } }
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return all }
        return all.filter { c in
            c.title.localizedCaseInsensitiveContains(q) || c.messages.contains { $0.text.localizedCaseInsensitiveContains(q) }
        }
    }

    private enum SideItem: Identifiable {
        case conv(Conversation), lunos(LunosChat)
        var id: UUID { switch self { case .conv(let c): return c.id; case .lunos(let l): return l.id } }
        var updated: Date { switch self { case .conv(let c): return c.updated; case .lunos(let l): return l.updated } }
    }

    /// 云端侧边栏：Lunos 对话和云端 Agent 对话放在一起，只是图标不同
    private var lunosFiltered: [LunosChat] {
        guard store.cloudMode, tagFilter.isEmpty else { return [] }
        let q = query.trimmingCharacters(in: .whitespaces)
        return hub.chat.chats.filter { c in
            q.isEmpty || c.title.localizedCaseInsensitiveContains(q) || c.messages.contains { $0.text.localizedCaseInsensitiveContains(q) }
        }
    }

    private var groups: [(String, [SideItem])] {
        let items = filtered
        var out: [(String, [SideItem])] = []
        let pinned = items.filter { $0.pinned }
        if !pinned.isEmpty { out.append(("置顶", pinned.map { .conv($0) })) }
        let rest: [SideItem] = (items.filter { !$0.pinned }.map { SideItem.conv($0) } + lunosFiltered.map { SideItem.lunos($0) })
            .sorted { $0.updated > $1.updated }
        if !rest.isEmpty { out.append(("最近", rest)) }
        return out
    }

    private var tags: [String] { Array(Set(store.conversations.filter { $0.cloud == store.cloudMode }.map { $0.tag }.filter { !$0.isEmpty })).sorted() }

    @State private var searching = false
    @Namespace private var modeNS

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                modeSwitch.padding(.horizontal, 16).padding(.top, 12)
                HStack {
                    Text("LunoX").font(.system(size: 30, weight: .semibold, design: .serif)).foregroundStyle(Theme.text)
                    Spacer()
                    Button { Haptic.tap(); withAnimation(.snappy) { searching.toggle(); if !searching { query = "" } } } label: {
                        Image(systemName: searching ? "xmark" : "magnifyingglass").font(.system(size: 19)).foregroundStyle(Theme.text)
                            .frame(width: 48, height: 48).glass(Circle(), interactive: true).contentShape(Circle())
                    }.buttonStyle(PressStyle(scale: 0.92))
                }
                .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 10)

                if searching {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary)
                        TextField("搜索标题和内容", text: $query)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .background(Theme.userBubble.opacity(0.7), in: Capsule())
                    .padding(.horizontal, 16).padding(.bottom, 8)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if !tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            chip("全部", tagFilter.isEmpty) { tagFilter = "" }
                            ForEach(tags, id: \.self) { t in chip(t, tagFilter == t) { tagFilter = t } }
                        }.padding(.horizontal, 16)
                    }.padding(.bottom, 6)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        navRows
                        ForEach(groups, id: \.0) { name, list in
                            Text(name).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.secondary)
                                .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 4)
                            ForEach(list) { it in
                                Group {
                                    switch it {
                                    case .conv(let c): row(c)
                                    case .lunos(let l): lunosRow(l)
                                    }
                                }.transition(.opacity.combined(with: .move(edge: .leading)))
                            }
                        }
                        Color.clear.frame(height: 110)
                    }
                    .padding(.horizontal, 12)
                    .animation(.snappy, value: groups.flatMap { $0.1.map(\.id) })
                }
            }

            // 底部：左边头像（进设置），右边“新建会话”药丸
            HStack {
                Button {
                    Haptic.tap(); close(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { store.showSettings = true }
                } label: {
                    ZStack {
                        Circle().fill(Theme.surface)
                        Image(systemName: "gearshape").font(.system(size: 24, weight: .regular)).foregroundStyle(Theme.text)
                    }
                    .frame(width: 54, height: 54)
                    .overlay(Circle().stroke(Theme.hairline, lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    .contentShape(Circle())
                }.buttonStyle(PressStyle(scale: 0.92))
                Spacer()
                Button {
                    Haptic.confirm()
                    if store.cloudMode && store.showLunos { hub.chat.newChat() } else { store.newChat() }
                    close()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus").font(.system(size: 18, weight: .medium))
                        Text("新建会话").font(.system(size: 17, weight: .medium))
                    }
                    .foregroundStyle(Theme.bg)
                    .padding(.horizontal, 22).frame(height: 54)
                    .background(Theme.text, in: Capsule())
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                    .contentShape(Capsule())
                }.buttonStyle(PressStyle(scale: 0.95))
            }
            .padding(.horizontal, 20).padding(.bottom, 14).padding(.top, 30)
            .background(alignment: .bottom) {
                LinearGradient(colors: [Theme.bg.opacity(0), Theme.bg.opacity(0.92), Theme.bg], startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .alert("设置标签", isPresented: Binding(get: { tagTarget != nil }, set: { if !$0 { tagTarget = nil } })) {
            TextField("标签（留空清除）", text: $tagText)
            Button("好") { if let id = tagTarget { store.setTag(id, tagText.trimmingCharacters(in: .whitespaces)) }; tagTarget = nil }
            Button("取消", role: .cancel) { tagTarget = nil }
        }
        .alert("重命名", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("标题", text: $renameText)
            Button("好") {
                let t = renameText.trimmingCharacters(in: .whitespaces)
                if let id = renameTarget, !t.isEmpty { store.rename(id, t); hub.chat.rename(id, t) }
                renameTarget = nil
            }
            Button("取消", role: .cancel) { renameTarget = nil }
        }
    }

    /// 顶部通栏切换：本地（App 里的对话）/ 云端（Agent 中枢，遥控服务器上的 Claude Code / Hermes）。
    private var modeSwitch: some View {
        let cloud = store.cloudMode
        return HStack(spacing: 4) {
            modeSeg("iphone", "本地", on: !cloud) { Haptic.select(); withAnimation(.snappy) { store.setCloudMode(false); store.showLunos = false; hub.update { $0.cloud = false } } }
            modeSeg("cloud", "云端", on: cloud) { Haptic.select(); withAnimation(.snappy) { store.setCloudMode(true); hub.update { $0.cloud = true } } }
        }
        .padding(4)
        .background(Theme.userBubble.opacity(0.75), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(.snappy, value: cloud)
    }

    private func modeSeg(_ icon: String, _ title: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 18, weight: .regular))
                Text(title).font(.system(size: 18, weight: .medium))
            }
            .foregroundStyle(on ? Theme.text : Theme.secondary)
            .frame(maxWidth: .infinity).frame(height: 46)
            .background(on ? Theme.surface : Color.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(on ? 0.08 : 0), radius: 4, y: 1)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var navRows: some View {
        let n = store.prefs.scheduled.filter { $0.active }.count
        return VStack(alignment: .leading, spacing: 0) {
            if store.cloudMode {
                navRow(AnyView(AgentMark(size: 30, active: hub.chat.busy)), "Lunos", nil) { close(); store.showLunos = true }
                nav("server.rack", "Agent 中枢", nil) { close(); store.hub = .agentHub }
            }
            nav("clock.badge.checkmark", "定时任务", n > 0 ? "\(n)" : nil) { close(); store.hub = .schedule }
            if !store.cloudMode {
                nav("folder", "项目", store.prefs.projects.isEmpty ? nil : "\(store.prefs.projects.count)") { close(); store.hub = .projects }
            }
            Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.horizontal, 14).padding(.top, 8)
        }
    }

    private func nav(_ icon: String, _ title: String, _ badge: String?, _ action: @escaping () -> Void) -> some View {
        navRow(AnyView(Image(systemName: icon).font(.system(size: 21)).foregroundStyle(Theme.text)), title, badge, action)
    }

    private func navRow(_ icon: AnyView, _ title: String, _ badge: String?, _ action: @escaping () -> Void) -> some View {
        Button { Haptic.select(); action() } label: {
            HStack(spacing: 14) {
                icon.frame(width: 30)
                Text(title).font(.system(size: 19)).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                if let badge { Text(badge).font(.system(size: 13)).foregroundStyle(Theme.secondary) }
            }
            .padding(.horizontal, 14).padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.98))
    }

    private func chip(_ t: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(.system(size: 13, weight: .medium))
                .foregroundStyle(on ? Theme.onAccent : Theme.text)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(on ? Theme.accent : Theme.userBubble, in: Capsule())
        }.buttonStyle(.plain)
    }

    /// 长按预览：宽高固定且不大于系统给长按预览留的空间，否则系统会把内容裁掉一块。
    private func preview(_ c: Conversation) -> some View {
        let last = c.messages.last(where: { $0.role == .assistant && !ThinkSplit.split($0.text).body.isEmpty })
        var body = ThinkSplit.split(last?.text ?? "").body
        // 去掉块级标记，列表符号换成圆点，预览里只看文字
        body = body.split(separator: "\n", omittingEmptySubsequences: false).map { l -> String in
            var t = String(l)
            if let r = t.range(of: "^\\s*#{1,6}\\s+", options: .regularExpression) { t.removeSubrange(r) }
            if let r = t.range(of: "^\\s*[-*+]\\s+", options: .regularExpression) { t.replaceSubrange(r, with: "• ") }
            return t
        }.joined(separator: "\n").replacingOccurrences(of: "```", with: "")
        body = String(body.prefix(500))
        let attr = (try? AttributedString(markdown: body, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(body)
        return VStack(alignment: .leading, spacing: 10) {
            Text(c.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(2)
            Text(body.isEmpty ? AttributedString("还没有回复") : attr).font(.system(size: 14)).foregroundStyle(Theme.text).lineSpacing(3)
                .lineLimit(11).multilineTextAlignment(.leading)
        }
        .padding(16)
        .frame(width: 270, height: 300, alignment: .topLeading)
        .clipped()
        .background(Theme.surface)
    }

    private func lunosRow(_ l: LunosChat) -> some View {
        let on = store.cloudMode && store.showLunos && l.id == hub.chat.currentID
        return Button {
            Haptic.select(); hub.chat.select(l.id); store.showLunos = true; close()
        } label: {
            HStack(spacing: 14) {
                AgentMark(size: 28, active: on && hub.chat.busy).frame(width: 30)
                Text(l.title).font(.system(size: 18)).lineLimit(1).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                if on && hub.chat.busy { ProgressView().controlSize(.mini) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 13)
            .background(on ? Theme.userBubble : .clear, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .contextMenu {
            Button { renameText = l.title; renameTarget = l.id } label: { Label("重命名", systemImage: "pencil") }
            Button(role: .destructive) { hub.chat.delete(l.id) } label: { Label("删除", systemImage: "trash") }
        }
    }

    private func row(_ c: Conversation) -> some View {
        Button {
            Haptic.select(); store.open(c.id); close()
        } label: {
            HStack(spacing: 14) {
                if c.cloud { CloudGlyph(pinned: c.pinned) }
                else if !c.seats.isEmpty { CollabGlyph(seats: c.seats) }
                else { Image(systemName: c.pinned ? "pin" : "bubble.left").font(.system(size: 19)).foregroundStyle(Theme.text).frame(width: 30) }
                Text(c.title).font(.system(size: 18)).lineLimit(1).foregroundStyle(Theme.text)
                if c.unread { Circle().fill(Theme.accent).frame(width: 8, height: 8) }
                Spacer(minLength: 0)
                if store.streamingIDs.contains(c.id) { ProgressView().controlSize(.mini) }
                if !c.tag.isEmpty { Text(c.tag).font(.system(size: 11)).foregroundStyle(Theme.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 13)
            .background(c.id == store.currentID && !(store.cloudMode && store.showLunos) ? Theme.userBubble : .clear,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .contextMenu {
            Button { store.togglePin(c.id) } label: { Label(c.pinned ? "取消置顶" : "置顶", systemImage: c.pinned ? "pin.slash" : "pin") }
            Divider()
            Button { store.mutate(c.id) { $0.unread.toggle() }; store.save() } label: { Label(c.unread ? "标为已读" : "标为未读", systemImage: "circle") }
            Button { renameText = c.title; renameTarget = c.id } label: { Label("重命名", systemImage: "pencil") }
            Menu {
                ForEach(store.prefs.projects) { p in
                    Button { store.mutate(c.id) { $0.projectID = p.id }; store.save() } label: { Label(p.name.isEmpty ? "未命名项目" : p.name, systemImage: c.projectID == p.id ? "checkmark" : "folder") }
                }
                if c.projectID != nil { Button(role: .destructive) { store.mutate(c.id) { $0.projectID = nil }; store.save() } label: { Label("移出项目", systemImage: "minus.circle") } }
                if store.prefs.projects.isEmpty { Button { close(); store.hub = .projects } label: { Label("先新建一个项目", systemImage: "plus") } }
            } label: { Label("添加到项目", systemImage: "folder.badge.plus") }
            Button { tagText = c.tag; tagTarget = c.id } label: { Label("设置标签", systemImage: "tag") }
            ShareLink(item: store.markdown(c)) { Label("导出为 Markdown", systemImage: "square.and.arrow.up") }
            Divider()
            Button(role: .destructive) { Haptic.warning(); withAnimation(.snappy) { store.delete(c.id) } } label: { Label("删除", systemImage: "trash") }
        } preview: {
            preview(c)
        }
    }
}
