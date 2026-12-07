import SwiftUI
import WidgetKit
import ActivityKit

@main struct TurnWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TurnActivity.self) { context in
            HStack {
                Image(systemName:"terminal")
                VStack(alignment:.leading) { Text("PocketPi").font(.headline); Text(context.state.status).font(.subheadline) }
                Spacer(); Text(context.attributes.started,style:.timer).monospacedDigit()
            }.padding().widgetURL(URL(string:"pocketpi://chat"))
        } dynamicIsland: { context in
            DynamicIsland(expanded: {
                DynamicIslandExpandedRegion(.leading) { Label("PocketPi",systemImage:"terminal") }
                DynamicIslandExpandedRegion(.trailing) { Text(context.attributes.started,style:.timer).monospacedDigit() }
                DynamicIslandExpandedRegion(.bottom) { Text(context.state.status) }
            }, compactLeading: { Image(systemName:"terminal") },
               compactTrailing: { Text(context.state.steps.formatted()).monospacedDigit() },
               minimal: { Image(systemName:"terminal") })
              .widgetURL(URL(string:"pocketpi://chat"))
        }
    }
}
