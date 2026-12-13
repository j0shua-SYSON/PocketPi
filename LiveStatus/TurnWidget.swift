import SwiftUI
import WidgetKit
import ActivityKit

@main struct PocketPiWidgets: WidgetBundle {
    var body: some Widget {
        TurnWidget()
        QuickActionsWidget()
    }
}

struct TurnWidget: Widget {
    private func stop(_ id:String) -> some View {
        Button(intent:StopPiTurn(id)) { Label("Stop",systemImage:"stop.fill") }
            .buttonStyle(.bordered).accessibilityLabel("Stop this Pi task")
    }
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TurnActivity.self) { context in
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Label(context.state.status,systemImage:context.state.symbol ?? "terminal").font(.headline).lineLimit(1).layoutPriority(1)
                    Spacer()
                    Text(context.attributes.started,style:.timer).font(.caption.monospacedDigit())
                }
                if let detail = context.state.detail { Text(detail).font(.subheadline).lineLimit(1).privacySensitive() }
                if let recent = context.state.recent?.first { Text(recent).font(.caption).foregroundStyle(.secondary).lineLimit(1).privacySensitive() }
                HStack {
                    if context.isStale { Text("Last update").font(.caption) }
                    else { Text("\(context.state.completed ?? 0) of \(context.state.steps) actions finished").font(.caption.monospacedDigit()) }
                    Spacer(); if let id = context.attributes.identifier { stop(id) }
                }
            }.padding().widgetURL(URL(string:"pocketpi://chat"))
        } dynamicIsland: { context in
            DynamicIsland(expanded: {
                DynamicIslandExpandedRegion(.leading) { Label("PocketPi",systemImage:"terminal") }
                DynamicIslandExpandedRegion(.trailing) { Text(context.attributes.started,style:.timer).monospacedDigit() }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        VStack(alignment:.leading) {
                            Label(context.state.status,systemImage:context.state.symbol ?? "terminal")
                            Text("\(context.state.completed ?? 0) of \(context.state.steps) actions finished").font(.caption)
                        }
                        Spacer(); if let id = context.attributes.identifier { stop(id) }
                    }
                }
            }, compactLeading: { Image(systemName:"terminal") },
               compactTrailing: { Text(context.state.steps.formatted()).monospacedDigit() },
               minimal: { Image(systemName:"terminal") })
              .widgetURL(URL(string:"pocketpi://chat"))
        }
    }
}
