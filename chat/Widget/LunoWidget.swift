import WidgetKit
import SwiftUI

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

    var body: some View {
        Group {
            if family == .systemSmall {
                VStack(alignment: .leading, spacing: 8) {
                    Text("LunoChat").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text("有什么可以帮忙的？").font(.system(size: 14)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .widgetURL(URL(string: "lunochat://new"))
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text("LunoChat").font(.system(size: 17, weight: .semibold))
                    Text("有什么可以帮忙的？").font(.system(size: 14)).foregroundStyle(.secondary)
                    Spacer()
                    HStack(spacing: 12) {
                        Link(destination: URL(string: "lunochat://new")!) {
                            Label("新对话", systemImage: "square.and.pencil").font(.system(size: 14, weight: .medium))
                                .padding(.horizontal, 14).padding(.vertical, 9).background(.quaternary, in: Capsule())
                        }
                        Link(destination: URL(string: "lunochat://voice")!) {
                            Label("语音", systemImage: "mic").font(.system(size: 14, weight: .medium))
                                .padding(.horizontal, 14).padding(.vertical, 9).background(.quaternary, in: Capsule())
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .containerBackground(.background, for: .widget)
    }
}

@main
struct LunoWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LunoWidget", provider: LunoTimeline()) { _ in LunoWidgetView() }
            .configurationDisplayName("LunoChat")
            .description("一键开始新对话或语音提问")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}
