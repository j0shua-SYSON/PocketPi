import SwiftUI

struct CommandsView: View {
    let commands: [PiCommand]
    let loaded: Bool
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
            ScrollViewReader { proxy in
                List {
                    ForEach(groups, id: \.self) { group in
                        let entries = rows.filter { $0.group == group }
                        if !entries.isEmpty {
                            Section(group.title) {
                                ForEach(entries) { command in
                                    Button { choose(command) } label: {
                                        // The whole row is the target, not just the text.
                                        VStack(alignment: .leading, spacing:PocketSpacing.tight) {
                                            Text(verbatim:command.title).foregroundStyle(Color.primary)
                                            Text(verbatim:"/" + command.name).font(.caption.monospaced()).foregroundStyle(Color.secondary)
                                            if !command.detail.isEmpty { Text(verbatim:command.detail).font(.footnote).foregroundStyle(Color.secondary).adaptiveLines(2) }
                                        }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityIdentifier("pi-command-" + command.name).id(command.id)
                                     .listRowBackground(highlighted == command.id ? Color.accentColor.opacity(0.12) : nil)
                                }
                            }
                        }
                    }
                }
                .onChange(of:highlighted) { if let highlighted { proxy.scrollTo(highlighted,anchor:.center) } }
            }
            .overlay {
                if !loaded { DelayedProgress("Loading commands…") }
                else if rows.isEmpty && !search.isEmpty { ContentUnavailableView.search(text:search) }
                else if rows.isEmpty { ContentUnavailableView("No Commands Yet", systemImage:"sparkles",description:Text("Install a package with a skill, extension or prompt template.")) }
            }
            .navigationTitle("Skills and Commands").navigationBarTitleDisplayMode(.inline)
            .pickerSearch("Search commands",text:$search)
            .onSubmit(of: .search) { if let command = rows.first(where: { $0.id == highlighted }) ?? rows.first { choose(command) } }
            .onChange(of: search) { highlighted = nil }
            .onKeyPress(.downArrow) { move(1, rows: rows) }
            .onKeyPress(.upArrow) { move(-1, rows: rows) }
            .toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { dismiss() } } }
        }
    }
    private func move(_ offset: Int, rows: [PiCommand]) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        let current = rows.firstIndex(where: { $0.id == highlighted }) ?? (offset > 0 ? -1 : rows.count)
        highlighted = rows[min(rows.count - 1, max(0, current + offset))].id
        return .handled
    }
}
