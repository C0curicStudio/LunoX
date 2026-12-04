import SwiftUI

// 分享：把回答排成一张 LunoX 风格的卡片（可预览），再用系统分享面板发出去。

struct ShareCard: View {
    let text: String
    let full: Bool
    private let cap = 520

    var body: some View {
        let clipped = !full && text.count > cap
        VStack(alignment: .leading, spacing: 18) {
            MarkdownView(text: full ? text : String(text.prefix(cap)), live: true)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(maxHeight: full ? nil : 400, alignment: .top)
                .clipped()
                .mask {
                    if clipped {
                        LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.78), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                    } else { Color.black }
                }
            HStack {
                SparkLogo(size: 30, spinning: false)
                Spacer()
                Text("LunoX").font(.system(size: 21, weight: .bold)).foregroundStyle(Theme.text)
            }
        }
        .padding(22)
        .frame(width: 360)
        .background(Color(red: 0.965, green: 0.965, blue: 0.975))
        .environment(\.colorScheme, .light)
    }
}

struct ShareCardSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let text: String
    let title: String
    @State private var full = false
    @State private var image: UIImage?
    @State private var saved = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Picker("范围", selection: $full) { Text("摘要卡片").tag(false); Text("完整长图").tag(true) }
                        .pickerStyle(.segmented)
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .shadow(color: .black.opacity(0.12), radius: 14, y: 4)
                            .transition(.opacity)
                    } else { ProgressView().padding(.top, 60) }
                }
                .padding(18)
            }
            .background(Theme.bg)
            .navigationTitle("分享").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 10) {
                    if let image {
                        ShareLink(item: Image(uiImage: image), preview: SharePreview(title, image: Image(uiImage: image))) {
                            Label("分享图片", systemImage: "square.and.arrow.up").font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.onAccent).frame(maxWidth: .infinity).frame(height: 48)
                                .background(Theme.accent, in: Capsule())
                        }
                        Button {
                            UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                            Haptic.success(); withAnimation { saved = true }
                        } label: {
                            Image(systemName: saved ? "checkmark" : "arrow.down.to.line").font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(Theme.text).frame(width: 48, height: 48).glass(Circle(), interactive: true)
                        }.buttonStyle(.plain)
                    }
                    ShareLink(item: text) {
                        Image(systemName: "text.alignleft").font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Theme.text).frame(width: 48, height: 48).glass(Circle(), interactive: true)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 10)
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { render() }
        .onChange(of: full) { _, _ in render() }
    }

    private func render() {
        let r = ImageRenderer(content: ShareCard(text: text, full: full).environment(store))
        r.scale = 3
        withAnimation(.snappy) { image = r.uiImage; saved = false }
    }
}
