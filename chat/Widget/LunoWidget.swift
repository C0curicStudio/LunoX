import WidgetKit
import SwiftUI
import AppIntents

struct LunoEntry: TimelineEntry { let date: Date }

struct LunoTimeline: TimelineProvider {
    func placeholder(in context: Context) -> LunoEntry { LunoEntry(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (LunoEntry) -> Void) { completion(LunoEntry(date: Date())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<LunoEntry>) -> Void) {
        completion(Timeline(entries: [LunoEntry(date: Date())], policy: .never))
    }
}

struct LunoWidgetView: View {
    @Environment(\.widgetFamily) private var family

    private func chip(_ icon: String, _ title: String, _ url: String) -> some View {
        Link(destination: URL(string: url)!) {
            Label(title, systemImage: icon).font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 12).padding(.vertical, 8).background(.quaternary, in: Capsule())
        }
    }

    var body: some View {
        Group {
            if family == .systemSmall {
                VStack(alignment: .leading, spacing: 8) {
                    Text("LunoX").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text("有什么可以帮忙的？").font(.system(size: 14)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .widgetURL(URL(string: "lunox://new"))
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text("LunoX").font(.system(size: 17, weight: .semibold))
                    Text("有什么可以帮忙的？").font(.system(size: 14)).foregroundStyle(.secondary)
                    Spacer()
                    HStack(spacing: 8) {
                        chip("square.and.pencil", "对话", "lunox://new")
                        chip("safari", "浏览器", "lunox://browser")
                        chip("magnifyingglass", "搜索", "lunox://search")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .containerBackground(.background, for: .widget)
    }
}

struct LunoWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LunoWidget", provider: LunoTimeline()) { _ in LunoWidgetView() }
            .configurationDisplayName("LunoX")
            .description("一键开始对话、打开浏览器或语音通话")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: 控制中心（iOS 18）

@available(iOS 18.0, *)
struct VoiceControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.lunox.control.voice") {
            ControlWidgetButton(action: NewChatIntent()) { Label("新对话", systemImage: "square.and.pencil") }
        }
        .displayName("LunoX 新对话")
        .description("一键开始新对话")
    }
}

@available(iOS 18.0, *)
struct BrowserControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.lunox.control.browser") {
            ControlWidgetButton(action: OpenBrowserIntent()) { Label("浏览器", systemImage: "safari") }
        }
        .displayName("LunoX 浏览器")
        .description("打开内置浏览器和网页助手")
    }
}

@available(iOS 18.0, *)
struct ChatControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.lunox.control.chat") {
            ControlWidgetButton(action: NewChatIntent()) { Label("新对话", systemImage: "square.and.pencil") }
        }
        .displayName("LunoX 新对话")
        .description("马上开始一段新对话")
    }
}

@main
struct LunoBundle: WidgetBundle {
    var body: some Widget {
        LunoWidget()
        if #available(iOS 18.0, *) {
            VoiceControl()
            BrowserControl()
            ChatControl()
        }
    }
}
