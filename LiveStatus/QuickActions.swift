import SwiftUI
import WidgetKit

/// Home Screen and Lock Screen shortcuts into PocketPi. They only open the app, so they need no shared data.
struct QuickActionsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind:"PocketPiQuickActions",provider:QuickActionsTimeline()) { _ in
            QuickActionsView()
        }
        .configurationDisplayName("PocketPi")
        .description("Start a chat with Pi or jump to your terminal, browser or canvas.")
        .supportedFamilies([.systemSmall,.systemMedium,.accessoryCircular,.accessoryRectangular])
    }
}

struct QuickActionsEntry: TimelineEntry { let date: Date }

struct QuickActionsTimeline: TimelineProvider {
    func placeholder(in context: Context) -> QuickActionsEntry { QuickActionsEntry(date:.now) }
    func getSnapshot(in context: Context, completion: @escaping (QuickActionsEntry) -> Void) { completion(QuickActionsEntry(date:.now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickActionsEntry>) -> Void) {
        completion(Timeline(entries:[QuickActionsEntry(date:.now)],policy:.never))
    }
}

private struct QuickActionsView: View {
    @Environment(\.widgetFamily) private var family
    private static let newChat = URL(string:"pocketpi://new-chat")!
    var body: some View {
        content.containerBackground(.fill.tertiary,for:.widget)
    }
    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName:"square.and.pencil").font(.title2.weight(.semibold))
            }
            .widgetURL(Self.newChat)
            .accessibilityLabel("New chat with Pi")
        case .accessoryRectangular:
            VStack(alignment:.leading,spacing:2) {
                Label("PocketPi",systemImage:"terminal").font(.headline)
                Text("Ask Pi").font(.body)
            }
            .frame(maxWidth:.infinity,alignment:.leading)
            .widgetURL(Self.newChat)
        case .systemMedium:
            VStack(alignment:.leading,spacing:10) {
                Link(destination:Self.newChat) {
                    Label("Ask Pi",systemImage:"square.and.pencil").font(.headline)
                        .frame(maxWidth:.infinity,minHeight:44,alignment:.leading).padding(.horizontal,12)
                        .background(.tint.opacity(0.18),in:RoundedRectangle(cornerRadius:12,style:.continuous))
                }
                HStack(spacing:8) {
                    shortcut("Terminal",symbol:"terminal",host:"terminal")
                    shortcut("Browser",symbol:"globe",host:"browser")
                    shortcut("Canvas",symbol:"rectangle.on.rectangle",host:"canvas")
                    shortcut("Go To",symbol:"magnifyingglass",host:"palette")
                }
            }
        default:
            VStack(alignment:.leading,spacing:6) {
                Image(systemName:"terminal").font(.title2.weight(.semibold)).foregroundStyle(.tint)
                Spacer(minLength:0)
                Text("PocketPi").font(.headline)
                Text("Ask Pi").font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
            .widgetURL(Self.newChat)
        }
    }
    private func shortcut(_ title: LocalizedStringKey, symbol: String, host: String) -> some View {
        Link(destination:URL(string:"pocketpi://" + host)!) {
            VStack(spacing:4) {
                Image(systemName:symbol).font(.title3)
                Text(title).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth:.infinity,minHeight:52)
            .background(.fill.secondary,in:RoundedRectangle(cornerRadius:12,style:.continuous))
        }
    }
}
