import SwiftUI

struct LocalModelsLink:View {
    let book:Notebook
    @State private var showing = false
    var body:some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            Button("On-Device Models",systemImage:"cpu") { showing = true }
                .accessibilityIdentifier("local-models")
                .fullScreenCover(isPresented:$showing) { LocalModelLibrary(book:book) }
        } else {
            NavigationLink {
                LocalModelsView(book:book)
            } label: {
                Label("On-Device Models",systemImage:"cpu")
            }.accessibilityIdentifier("local-models")
        }
    }
}

struct LocalModelLibrary:View {
    let book:Notebook
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            LocalModelsView(book:book)
                .toolbar { ToolbarItem(placement:.cancellationAction) { SheetClose { dismiss() } } }
        }
    }
}

struct LocalModelsView:View {
    let book:Notebook
    @State private var library = LocalLibrary.shared
    @State private var filter = Filter.all
    @State private var query = ""
    @State private var removing:LocalModel?
    @State private var showOlder = false
    @State private var selection:String?
    @State private var variant:String?
    @Environment(\.dynamicTypeSize) private var typeSize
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
        let active = families.first { $0.id == selection && ($0.first.current || showOlder || !query.isEmpty || latest.isEmpty) }
            ?? latest.first ?? older.first
        GeometryReader { geometry in
            if WorkspaceLayout.columns(width:geometry.size.width,height:geometry.size.height,
                                       minimum:780,largeText:typeSize.isAccessibilitySize), let active {
                HStack(spacing:0) {
                    catalogue(latest:latest,older:older,highlight:active.id)
                        .frame(width:min(460,geometry.size.width * 0.47))
                    Divider()
                    ModelDownloadView(book:book,family:active,selected:$variant,embedded:true)
                        .id(active.id)
                }
            } else {
                catalogue(latest:latest,older:older,highlight:nil)
            }
        }
        .navigationTitle("On-Device Models").navigationBarTitleDisplayMode(.inline)
        .searchable(text:$query,prompt:"Find a model")
        .onAppear { library.refresh() }
        .onChange(of:phase) { if phase == .active { library.refresh() } }
        .alert("On-Device Models",isPresented:Binding(get:{ library.issue != nil },set:{ if !$0 { library.issue = nil } })) {
            Button("OK",role:.cancel) {}
        } message: { Text(verbatim:library.issue ?? "") }
        .confirmationDialog("Remove this download?",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),
                            titleVisibility:.visible,presenting:removing) { item in
            Button("Remove \(item.title)",role:.destructive) { Task { await library.remove(item,book:book) } }
        } message: { item in Text("This frees \(item.size). Your chats stay on this device.") }
    }

    private func catalogue(latest:[Family],older:[Family],highlight:String?) -> some View {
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
                }.modifier(ModelFilterStyle(largeText:typeSize.isAccessibilitySize))
            } header: {
                Text(library.capacity.tablet ? "For this iPad" : "For this iPhone")
            } footer: {
                Text("Only models estimated to fit your device are shown. Larger conversations need more memory. Inference uses Apple MLX while PocketPi is open. Pi tools and extensions can still use the network.")
            }
            if !latest.isEmpty {
                Section(filter == .coding ? "Recent models with Pi tools" : "Recent Models") {
                    ForEach(latest) { family in link(family,highlight:highlight) }
                }
            }
            if !older.isEmpty {
                Section {
                    if latest.isEmpty || !query.isEmpty {
                        ForEach(older) { family in link(family,highlight:highlight) }
                    } else {
                        DisclosureGroup("More Models (\(older.count))",isExpanded:$showOlder) {
                            ForEach(older) { family in link(family,highlight:highlight) }
                        }
                    }
                }
            }
            if latest.isEmpty && older.isEmpty {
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
        .refreshable { library.refresh() }
        .scrollDismissesKeyboard(.interactively)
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

    @ViewBuilder private func link(_ family:Family,highlight:String?) -> some View {
        if let highlight {
            let current = highlight == family.id
            Button { selection = family.id } label: {
                summary(family).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .listRowBackground(current ? Color.accentColor.opacity(0.16) : Color(uiColor:.secondarySystemGroupedBackground))
                .accessibilityAddTraits(current ? .isSelected : [])
        } else {
            NavigationLink {
                ModelDownloadView(book:book,family:family,selected:$variant,embedded:false)
            } label: { summary(family) }
        }
    }

    private func summary(_ family:Family) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(verbatim:family.id).font(.body.weight(.medium))
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:4))
                                                       : AnyLayout(HStackLayout(spacing:8))
            layout {
                if family.first.tools { Label("Pi tools",systemImage:"wrench.and.screwdriver").foregroundStyle(.tint) }
                else { Text("Text only") }
                Text(verbatim:family.first.quantization)
                Text(verbatim:family.first.size).monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical,3).frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
    }
}

private struct ModelFilterStyle:ViewModifier {
    let largeText:Bool
    func body(content:Content) -> some View {
        if largeText { content.pickerStyle(.menu) } else { content.pickerStyle(.segmented) }
    }
}

private struct ModelDownloadView:View {
    let book:Notebook
    let family:LocalModelsView.Family
    @Binding var selected:String?
    let embedded:Bool
    @Environment(\.dismiss) private var dismiss
    private let library = LocalLibrary.shared
    var body:some View {
        let choice = family.options.first(where:{ $0.id == selected }) ?? family.first
        List {
            if embedded {
                Section {
                    Text(verbatim:family.id).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("local-detail")
                }
            }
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
                } else if library.downloading?.id == choice.id {
                    ProgressView(value:library.progress) { Text("Downloading") }
                    Button("Cancel Download",role:.cancel) { library.cancel() }
                } else {
                    Button {
                        library.install(choice,book:book)
                        if !embedded { dismiss() }
                    } label: {
                        Label("Download \(choice.size)",systemImage:"arrow.down.circle").frame(maxWidth:.infinity,minHeight:36)
                    }.buttonStyle(.borderedProminent).disabled(library.downloading != nil || !book.canEditProviders)
                }
            } footer: { Text("Downloads from Hugging Face. Keep PocketPi open. Weights stay on this device and are excluded from workstation backups.") }
        }.navigationTitle(embedded ? String(localized:"On-Device Models") : family.id)
            .navigationBarTitleDisplayMode(.inline)
    }
}
