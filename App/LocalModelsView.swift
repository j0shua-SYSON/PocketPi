import SwiftUI

struct LocalModelsLink:View {
    let book:Notebook
    var body:some View {
        NavigationLink {
            LocalModelsView(book:book)
        } label: {
            Label("On-Device Models",systemImage:"cpu")
        }.accessibilityIdentifier("local-models")
    }
}

struct LocalModelsView:View {
    let book:Notebook
    @State private var library = LocalLibrary.shared
    @State private var filter = Filter.all
    @State private var query = ""
    @State private var removing:LocalModel?
    @State private var showOlder = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss

    private enum Filter:String,CaseIterable {
        case all = "All", coding = "Coding", tools = "Pi Tools"
    }
    struct Family:Identifiable {
        let id:String
        let options:[LocalModel]
        var first:LocalModel { options[0] }
    }

    static func groups(_ entries:[LocalModel]) -> [Family] {
        let variants = Dictionary(grouping:entries,by:\.name)
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard seen.insert(entry.name).inserted, let options = variants[entry.name] else { return nil }
            let sorted = options.sorted { a,b in
                if a.quantization == b.quantization { return a.bytes < b.bytes }
                if a.quantization == "4-bit" { return true }
                if b.quantization == "4-bit" { return false }
                return a.bytes < b.bytes
            }
            return Family(id:entry.name,options:sorted)
        }
    }

    var body:some View {
        let eligible = LocalModel.all.filter { entry in
            library.capacity.canRun(entry) &&
            (filter != .tools || entry.tools) &&
            (filter != .coding || entry.coding || (entry.current && entry.tools)) &&
            (query.isEmpty || entry.title.localizedStandardContains(query) || entry.id.localizedStandardContains(query))
        }
        let families = Self.groups(eligible)
        let latest = families.filter { $0.first.current }
        let older = families.filter { !$0.first.current }
        List {
            if let current = library.downloading {
                Section {
                    VStack(alignment:.leading,spacing:8) {
                        HStack {
                            Text(verbatim:current.title).font(.headline)
                            Spacer()
                            Button("Cancel",role:.cancel) { library.cancel() }.buttonStyle(.borderless)
                        }
                        ProgressView(value:library.progress)
                        Text("\(library.progress.formatted(.percent.precision(.fractionLength(0)))) of \(current.size)")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                } header: { Text("Downloading") }
            }
            if !library.installed.isEmpty && query.isEmpty {
                Section("Installed") {
                    ForEach(library.installed) { entry in
                        installedRow(entry)
                    }
                }
            }
            Section {
                Picker("Filter models",selection:$filter) {
                    ForEach(Filter.allCases,id:\.rawValue) { option in Text(LocalizedStringKey(option.rawValue)).tag(option) }
                }.pickerStyle(.segmented)
            } header: {
                Text(library.capacity.tablet ? "For this iPad" : "For this iPhone")
            } footer: {
                Text("Only models estimated to fit your device are shown. Larger conversations need more memory. Inference uses Apple MLX while PocketPi is open. Pi tools and extensions can still use the network.")
            }
            if !latest.isEmpty {
                Section(filter == .coding ? "Recent models with Pi tools" : "Recent Models") {
                    ForEach(latest) { family in link(family) }
                }
            }
            if !older.isEmpty {
                Section {
                    if latest.isEmpty || !query.isEmpty {
                        ForEach(older) { family in link(family) }
                    } else {
                        DisclosureGroup("More Models (\(older.count))",isExpanded:$showOlder) {
                            ForEach(older) { family in link(family) }
                        }
                    }
                }
            }
            if families.isEmpty {
                if !query.isEmpty { ContentUnavailableView.search(text:query) }
                else {
                    Section {
                        if library.capacity.weightLimit == 0 {
                            Text("On-device generation needs a supported iPhone or iPad with an Apple GPU. It’s unavailable in Simulator.")
                        } else {
                            Text("No models match this filter and the available memory. Try closing other work and refreshing.")
                        }
                    }
                }
            }
        }
        .navigationTitle("On-Device Models").navigationBarTitleDisplayMode(.inline)
        .searchable(text:$query,prompt:"Find a model")
        .onAppear { library.refresh() }
        .onChange(of:phase) { if phase == .active { library.refresh() } }
        .refreshable { library.refresh() }
        .alert("On-Device Models",isPresented:Binding(get:{ library.issue != nil },set:{ if !$0 { library.issue = nil } })) {
            Button("OK",role:.cancel) {}
        } message: { Text(verbatim:library.issue ?? "") }
        .confirmationDialog("Remove this download?",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),
                            titleVisibility:.visible,presenting:removing) { item in
            Button("Remove \(item.title)",role:.destructive) { Task { await library.remove(item,book:book) } }
        } message: { item in Text("This frees \(item.size). Your chats stay on this device.") }
    }

    private func installedRow(_ entry:LocalModel) -> some View {
        let choice = book.models.first { $0.provider == LocalModel.provider && $0.model == entry.id }
        let selected = choice?.id == book.model?.id && choice != nil
        return HStack {
            Button {
                if let choice { book.select(choice); dismiss() }
            } label: {
                VStack(alignment:.leading,spacing:4) {
                    Text(verbatim:entry.title).font(.body.weight(.medium))
                    Text(selected ? "Selected" : choice == nil || !book.ready ? "Waiting for Pi" : "Use This Model").font(.caption)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.buttonStyle(.borderless).disabled(!book.ready || book.busy || choice == nil || book.selectingModel)
            Button("Remove",systemImage:"trash",role:.destructive) { removing = entry }
                .buttonStyle(.borderless).labelStyle(.iconOnly).frame(width:44,height:44)
                .disabled(library.running != nil || library.downloading != nil || !book.canEditProviders)
        }
    }

    private func link(_ family:Family) -> some View {
        NavigationLink {
            ModelDownloadView(book:book,family:family)
        } label: {
            VStack(alignment:.leading,spacing:5) {
                Text(verbatim:family.id).font(.body.weight(.medium))
                HStack(spacing:6) {
                    if family.first.tools { Label("Pi tools",systemImage:"wrench.and.screwdriver").foregroundStyle(.tint) }
                    else { Text("Text only") }
                    Text("·")
                    Text(verbatim:family.first.quantization)
                    Spacer()
                    Text(verbatim:family.first.size).monospacedDigit()
                }.font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical,3)
        }
    }
}

private struct ModelDownloadView:View {
    let book:Notebook
    let family:LocalModelsView.Family
    @State private var selected:String?
    @Environment(\.dismiss) private var dismiss
    private let library = LocalLibrary.shared
    var body:some View {
        let choice = family.options.first(where:{ $0.id == selected }) ?? family.first
        List {
            Section {
                Label(choice.tools ? "Pi tools and text" : "Text only",systemImage:choice.tools ? "wrench.and.screwdriver" : "text.bubble")
                Link("Model Card and License",destination:choice.repository)
            } footer: {
                Text(choice.tools ? "Pi can call tools with this model. Smaller models may need extra guidance. Review sensitive changes." : "This model can explain and draft code in Pi. Tool use and image input are unavailable.")
            }
            Section {
                ForEach(family.options) { entry in
                    Button { selected = entry.id } label: {
                        HStack {
                            Image(systemName:choice.id == entry.id ? "checkmark.circle.fill" : "circle")
                            Text(verbatim:entry.quantization).foregroundStyle(.primary)
                            Spacer()
                            Text(verbatim:entry.size).foregroundStyle(.secondary).monospacedDigit()
                        }.contentShape(Rectangle())
                    }.accessibilityAddTraits(choice.id == entry.id ? .isSelected : [])
                }
            } header: { Text("Quantization") } footer: {
                Text("4-bit is the default when available. Higher precision needs more memory and storage.")
            }
            Section {
                if library.installed.contains(where:{ $0.id == choice.id }) {
                    Label("Installed",systemImage:"checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button {
                        library.install(choice,book:book)
                        dismiss()
                    } label: {
                        Label("Download \(choice.size)",systemImage:"arrow.down.circle").frame(maxWidth:.infinity,minHeight:36)
                    }.buttonStyle(.borderedProminent).disabled(library.downloading != nil || !book.canEditProviders)
                }
            } footer: { Text("Downloads from Hugging Face. Keep PocketPi open. Weights stay on this device and are excluded from workstation backups.") }
        }.navigationTitle(family.id).navigationBarTitleDisplayMode(.inline)
    }
}
