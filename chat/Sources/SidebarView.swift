import SwiftUI

struct SidebarView: View {
    @Environment(AppStore.self) private var store
    let close: () -> Void
    @State private var query = ""
    @State private var tagFilter = ""
    @State private var tagTarget: UUID?
    @State private var tagText = ""
    @State private var renameTarget: UUID?
    @State private var renameText = ""

    private var filtered: [Conversation] {
        var all = store.conversations.sorted { $0.updated > $1.updated }
        if !tagFilter.isEmpty { all = all.filter { $0.tag == tagFilter } }
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return all }
        return all.filter { c in
            c.title.localizedCaseInsensitiveContains(q) || c.messages.contains { $0.text.localizedCaseInsensitiveContains(q) }
        }
    }

    private var groups: [(String, [Conversation])] {
        let items = filtered
        var out: [(String, [Conversation])] = []
        let pinned = items.filter { $0.pinned }
        if !pinned.isEmpty { out.append(("置顶", pinned)) }
        let rest = items.filter { !$0.pinned }
        let cal = Calendar.current
        func bucket(_ d: Date) -> String {
            if cal.isDateInToday(d) { return "今天" }
            if cal.isDateInYesterday(d) { return "昨天" }
            if let days = cal.dateComponents([.day], from: d, to: Date()).day, days <= 7 { return "最近 7 天" }
            return "更早"
        }
        for name in ["今天", "昨天", "最近 7 天", "更早"] {
            let g = rest.filter { bucket($0.updated) == name }
            if !g.isEmpty { out.append((name, g)) }
        }
        return out
    }

    private var tags: [String] { Array(Set(store.conversations.map { $0.tag }.filter { !$0.isEmpty })).sorted() }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("LunoX")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 20).padding(.top, 14)

            Button {
                Haptic.confirm(); store.newChat(); close()
            } label: {
                Label("新对话", systemImage: "square.and.pencil")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .glass(Capsule(), interactive: true)
            }
            .buttonStyle(PressStyle(scale: 0.97))
            .padding(.horizontal, 16)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary)
                TextField("搜索标题和内容", text: $query)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.userBubble.opacity(0.6), in: Capsule())
            .padding(.horizontal, 16)

            if !tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip("全部", tagFilter.isEmpty) { tagFilter = "" }
                        ForEach(tags, id: \.self) { t in chip(t, tagFilter == t) { tagFilter = t } }
                    }.padding(.horizontal, 16)
                }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    navRows
                    ForEach(groups, id: \.0) { name, list in
                        Text(name).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 2)
                        ForEach(list) { c in row(c).transition(.opacity.combined(with: .move(edge: .leading))) }
                    }
                }
                .padding(.horizontal, 10)
                .animation(.snappy, value: filtered.map(\.id))
            }

            Button {
                Haptic.tap(); close(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { store.showSettings = true }
            } label: {
                Label("设置", systemImage: "gearshape")
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .glass(Capsule(), interactive: true)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16).padding(.bottom, 8)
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
                if let id = renameTarget, !t.isEmpty { store.rename(id, t) }
                renameTarget = nil
            }
            Button("取消", role: .cancel) { renameTarget = nil }
        }
    }

    private var navRows: some View {
        let n = store.prefs.scheduled.filter { $0.active }.count
        return VStack(alignment: .leading, spacing: 0) {
            nav("clock.badge.checkmark", "定时任务", n > 0 ? "\(n)" : nil) { close(); store.hub = .schedule }
            nav("folder", "项目", store.prefs.projects.isEmpty ? nil : "\(store.prefs.projects.count)") { close(); store.hub = .projects }
            Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.horizontal, 14).padding(.top, 8)
        }
    }

    private func nav(_ icon: String, _ title: String, _ badge: String?, _ action: @escaping () -> Void) -> some View {
        Button { Haptic.select(); action() } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Theme.text).frame(width: 24)
                Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                if let badge { Text(badge).font(.system(size: 13)).foregroundStyle(Theme.secondary) }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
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

    private func preview(_ c: Conversation) -> some View {
        let last = c.messages.last(where: { $0.role == .assistant && !ThinkSplit.split($0.text).body.isEmpty })
        let body = String(ThinkSplit.split(last?.text ?? "").body.prefix(700))
        let attr = (try? AttributedString(markdown: body, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(body)
        return VStack(alignment: .leading, spacing: 12) {
            Text(c.title).font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text)
            Text(body.isEmpty ? AttributedString("还没有回复") : attr).font(.system(size: 15)).foregroundStyle(Theme.text).lineSpacing(3)
        }
        .padding(20)
        .frame(width: 340, alignment: .topLeading)
        .background(Theme.surface)
    }

    private func row(_ c: Conversation) -> some View {
        Button {
            Haptic.select(); store.open(c.id); close()
        } label: {
            HStack(spacing: 6) {
                if c.unread { Circle().fill(Theme.accent).frame(width: 7, height: 7) }
                if c.pinned { Image(systemName: "pin.fill").font(.system(size: 11)).foregroundStyle(Theme.secondary) }
                Text(c.title).lineLimit(1).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                if store.streamingIDs.contains(c.id) { ProgressView().controlSize(.mini) }
                if !c.tag.isEmpty { Text(c.tag).font(.system(size: 11)).foregroundStyle(Theme.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(c.id == store.currentID ? Theme.userBubble : .clear,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
