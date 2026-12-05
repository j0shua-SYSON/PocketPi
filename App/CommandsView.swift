import SwiftUI

struct CommandsView: View {
    let commands: [PiCommand]
    let choose: (PiCommand) -> Void
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List(commands.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.detail.localizedCaseInsensitiveContains(search) }) { command in
                Button { choose(command) } label: {
                    VStack(alignment:.leading,spacing:4) {
                        Text("/" + command.name).foregroundStyle(.primary)
                        if !command.detail.isEmpty { Text(command.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
                    }
                }.accessibilityIdentifier("pi-command-" + command.name)
            }
            .overlay { if commands.isEmpty { ContentUnavailableView("No installed commands", systemImage:"command",description:Text("Pi lists commands from installed skills, extensions and prompt templates here.")) } }
            .navigationTitle("Skills and commands").navigationBarTitleDisplayMode(.inline)
            .searchable(text:$search,prompt:"Search commands")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
