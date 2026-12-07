import SwiftUI

struct CommandsView: View {
    let commands: [PiCommand]
    let loaded: Bool
    let popover: Bool
    let choose: (PiCommand) -> Void
    @State private var search = ""
    @State private var highlighted: String?
    @Environment(\.dismiss) private var dismiss
    private let groups = PiCommand.Group.allCases
    private var matches: [PiCommand] {
        groups.flatMap { group in commands.filter { $0.group == group && (search.isEmpty ||
            [$0.name, $0.title, $0.detail].contains { $0.localizedStandardContains(search) }) } }
    }
    var body: some View {
        NavigationStack {
            let rows = matches
            List {
                ForEach(groups, id: \.self) { group in
                    let entries = rows.filter { $0.group == group }
                    if !entries.isEmpty {
                        Section(group.title) {
                            ForEach(entries) { command in
                                Button { choose(command) } label: {
                                    VStack(alignment: .leading, spacing:PocketSpacing.tight) {
                                        Text(command.title).foregroundStyle(.primary)
                                        Text("/" + command.name).font(.caption.monospaced()).foregroundStyle(.secondary)
                                        if !command.detail.isEmpty { Text(command.detail).font(.footnote).foregroundStyle(.secondary).adaptiveLines(2) }
                                    }
                                }.buttonStyle(.plain).accessibilityIdentifier("pi-command-" + command.name)
                                 .listRowBackground(highlighted == command.id ? Color.accentColor.opacity(0.12) : nil)
                            }
                        }
                    }
                }
            }
            .overlay {
                if !loaded { DelayedProgress("Loading commands…") }
                else if rows.isEmpty && !search.isEmpty { ContentUnavailableView.search(text:search) }
                else if rows.isEmpty { ContentUnavailableView("No commands yet", systemImage:"sparkles",description:Text("Install a package with a skill, extension or prompt template.")) }
            }
            .navigationTitle("Skills and Commands").navigationBarTitleDisplayMode(.inline)
            .pickerSearch("Search commands",text:$search)
            .onSubmit(of: .search) { if let command = rows.first(where: { $0.id == highlighted }) ?? rows.first { choose(command) } }
            .onChange(of: search) { highlighted = nil }
            .onKeyPress(.downArrow) { move(1, rows: rows) }
            .onKeyPress(.upArrow) { move(-1, rows: rows) }
            .toolbar { if !popover { SheetClose { dismiss() } } }
        }
    }
    private func move(_ offset: Int, rows: [PiCommand]) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        let current = rows.firstIndex(where: { $0.id == highlighted }) ?? (offset > 0 ? -1 : rows.count)
        highlighted = rows[min(rows.count - 1, max(0, current + offset))].id
        return .handled
    }
}
