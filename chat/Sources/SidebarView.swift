import SwiftUI

struct SidebarView: View {
    @Environment(AppStore.self) private var store
    let close: () -> Void
    @State private var query = ""

    private var items: [Conversation] {
        let all = store.conversations.sorted { $0.updated > $1.updated }
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? all : all.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("LunoChat")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 20).padding(.top, 14)

            Button {
                haptic(); store.newChat(); close()
            } label: {
                Label("新对话", systemImage: "square.and.pencil")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .glass(Capsule(), interactive: true)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary)
                TextField("搜索对话", text: $query)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.userBubble.opacity(0.6), in: Capsule())
            .padding(.horizontal, 16)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(items) { c in
                        Button {
                            store.open(c.id); close()
                        } label: {
                            Text(c.title)
                                .lineLimit(1)
                                .foregroundStyle(Theme.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14).padding(.vertical, 11)
                                .background(c.id == store.currentID ? Theme.userBubble : .clear,
                                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            ShareLink(item: store.markdown(c)) { Label("导出为 Markdown", systemImage: "square.and.arrow.up") }
                            Button(role: .destructive) { store.delete(c.id) } label: { Label("删除", systemImage: "trash") }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .animation(.snappy, value: items.map(\.id))
            }

            Button {
                close(); store.showSettings = true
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
    }
}
