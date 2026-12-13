import SwiftUI
import UniformTypeIdentifiers
import GameController

enum ProviderRoute: Hashable {
    case providers, add, preset(String), endpoint(String, Bool)
    case models(String), more(String)
}

struct ModelResults {
    let groups:[String:[ModelChoice]]
    let providers:[String]
    let matches:[ModelChoice]

    init(models:[ModelChoice],configured:Set<String>,query:String,photosOnly:Bool,name:(String) -> String) {
        let choices = models.filter { model in
            (!photosOnly || model.acceptsImages) && (query.isEmpty || model.id.localizedStandardContains(query)
                || model.name.localizedStandardContains(query) || name(model.provider).localizedStandardContains(query))
        }
        let grouped = Dictionary(grouping:choices,by:\.provider)
        let keys = query.isEmpty && !photosOnly ? Set(grouped.keys).union(configured) : Set(grouped.keys)
        let sorted = keys.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
        groups = grouped
        providers = sorted
        matches = query.isEmpty ? [] : sorted.flatMap { grouped[$0] ?? [] }
    }
}

private struct ModelKeyboardNavigation:ViewModifier {
    let query:String
    let rows:[ModelChoice]
    @Binding var selection:Int
    let choose:(ModelChoice) -> Void

    func body(content:Content) -> some View {
        ScrollViewReader { proxy in
            content
                .onChange(of:query) { selection = 0 }
                .onChange(of:rows.map(\.id)) { selection = 0 }
                .onChange(of:selection) {
                    if !query.isEmpty, rows.indices.contains(selection) { proxy.scrollTo(rows[selection].id) }
                }
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onSubmit(of:.search) {
                    if !query.isEmpty, rows.indices.contains(selection) { choose(rows[selection]) }
                }
        }
    }
    private func move(_ delta:Int) -> KeyPress.Result {
        guard !query.isEmpty, !rows.isEmpty else { return .ignored }
        selection = max(0,min(rows.count - 1,selection + delta))
        return .handled
    }
}

struct ModelsView: View {
    @Bindable var book:Notebook
    var photosOnly = false
    @State private var navigateToProvider:String?
    @State private var searchSelection = 0
    @Environment(\.dismiss) private var dismiss
    @State private var path = [ProviderRoute]()
    @State private var query = ""
    @State private var manage = false

    var body: some View {
        NavigationStack(path:$path) {
            let results = ModelResults(models:book.models,configured:Set(book.configuredProviders),query:query,
                                       photosOnly:photosOnly,name:{ book.providers.name($0) })
            let groups = results.groups
            let highlighted = results.matches.indices.contains(searchSelection) ? results.matches[searchSelection].id : nil
            List {
                if query.isEmpty { Button { manage = true } label: {
                    Label(book.configuredProviders.isEmpty ? "Connect a Provider" : "Manage Providers",systemImage:"key")
                }.accessibilityIdentifier("manage-providers") }
            if query.isEmpty && !results.providers.isEmpty {
                    Section("Providers") {
                        ForEach(results.providers,id:\.self) { provider in
                            NavigationLink(value:ProviderRoute.models(provider)) {
                                HStack(spacing:PocketSpacing.control) {

                                    PocketRow(title:book.providers.name(provider),detail:book.model?.provider == provider && (!photosOnly || book.model?.acceptsImages == true) ? book.model?.name ?? "" : "")
                                    Spacer()
                                     // Counts come from the last known list while Pi starts, so they show right away.
                                     if (!book.loadingProviders || groups[provider] != nil) && book.modelCatalogError == nil && book.runtimeFailure == nil {
                                         Text("\(groups[provider]?.count ?? 0) models").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                     }
                                }
                            }.accessibilityIdentifier("models-provider-" + provider)
                        }
                    }
                }
                if query.isEmpty && !photosOnly { LocalModelsLink(book:book) }
                if query.isEmpty {
                    let recent = book.recentModels.compactMap { id in book.models.first { $0.id == id && (!photosOnly || $0.acceptsImages) } }
                    if !recent.isEmpty {
                        Section("Recently Used") { ForEach(recent.prefix(3)) { choice in modelRow(choice) } }
                    }
                }
                if query.isEmpty, let id = book.model?.provider {
                    let ids = Set(book.featuredModels[id] ?? [])
                    let items = book.models.filter { $0.provider == id && ids.contains($0.model) && (!photosOnly || $0.acceptsImages) && !book.recentModels.contains($0.id) }
                    if !items.isEmpty { Section { ForEach(items.prefix(3)) { choice in modelRow(choice) } } header: { Text(book.providers.name(id)).textCase(nil) } }
                }
                if query.isEmpty, let missing = book.unavailableModel {
                    Text(verbatim:unavailableNotice(missing)).font(.footnote).foregroundStyle(.secondary)
                }
                if query.isEmpty && book.effortLevels.count > 1 {
                    Section {
                        Picker("Thinking Effort",selection:Binding(get:{book.effort},set:{book.changeEffort($0)})) {
                            ForEach(book.effortLevels,id:\.self) { Text(verbatim:$0 == "xhigh" ? String(localized:"Extra High") : $0.capitalized).tag($0) }
                        }.disabled(book.busy || !book.ready)
                    } footer: { Text("Applies to this chat, and new chats start with it.") }
                }
                if book.busy { Text("Model changes are available when the current task finishes.").font(.footnote).foregroundStyle(.secondary) }
                if !query.isEmpty {
                    ForEach(results.providers,id:\.self) { provider in
                        Section { ForEach(groups[provider] ?? []) { choice in modelRow(choice,highlighted:highlighted == choice.id).id(choice.id) } } header: { Text(book.providers.name(provider)).textCase(nil) }
                    }
                }
                if book.loadingProviders || book.modelCatalogError != nil || book.runtimeFailure != nil {
                    ModelCatalogStatus(book:book)
                } else if groups.isEmpty && photosOnly && query.isEmpty {
                    Text("None of your available models accept photos. Connect a provider with image support.")
                } else if groups.isEmpty && !query.isEmpty {
                    ContentUnavailableView.search(text:query)
                }
            }.listSectionSpacing(.compact).navigationTitle("Models").navigationBarTitleDisplayMode(.inline)
             .pickerSearch("Search models",text:$query)
             .modifier(ModelKeyboardNavigation(query:query,rows:results.matches,selection:$searchSelection) { model in
                 if book.ready && !book.busy { book.select(model); dismiss() }
             })
             .toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { dismiss() } } }
             .navigationDestination(for:ProviderRoute.self) { route in
                 switch route {
                 case let .models(provider): ProviderModelsView(book:book,provider:provider,photosOnly:photosOnly,showMore:false,choose:{ book.select($0); dismiss() })
                 case let .more(provider): ProviderModelsView(book:book,provider:provider,photosOnly:photosOnly,showMore:true,choose:{ book.select($0); dismiss() })
                 case .providers: ProvidersView(book:book,path:$path)
                 case .add: AddProviderView(book:book,path:$path)
                 case let .preset(id):
                     if let preset = book.providers.presets.first(where:{ $0.id == id }) {
                         ProviderEditor(book:book,preset:preset,endpoint:nil,existing:book.configuredProviders.contains(id)) { path = [.providers] }
                     }
                 case let .endpoint(id,existing):
                     ProviderEditor(book:book,preset:nil,endpoint:id,existing:existing) { path = [.providers] }
                 }
             }
        }.sheet(isPresented:$manage,onDismiss:{
            book.applyProviderChanges()
            if let id = navigateToProvider { path = [.models(id)]; navigateToProvider = nil }
        }) {
            ProviderManagement(book:book,connected:{ id in navigateToProvider = id; manage = false })
        }.onAppear { if book.configuredProviders.isEmpty && book.providerError == nil && book.models.isEmpty { manage = true } }
    }
    /// The saved model stays saved while Pi uses a stand-in, so it comes back when its provider does.
    private func unavailableNotice(_ missing:String) -> String {
        if let current = book.model?.name {
            return String(localized:"Your selected model, \(missing), is unavailable, so Pi is using \(current) for now. Choose a model, or reconnect its provider to use \(missing) again.")
        }
        return String(localized:"Your selected model, \(missing), is unavailable. Choose a model to continue.")
    }
    private func modelRow(_ model:ModelChoice,highlighted:Bool = false) -> some View {
        Button {
            book.select(model)
            dismiss()
        } label: {
            ModelRowLabel(model:model,detail:model.name != model.model ? model.model : nil,selected:book.model?.id == model.id,
                          highlighted:highlighted)
        }.buttonStyle(.plain).disabled(book.busy || !book.ready).accessibilityAddTraits(book.model?.id == model.id ? .isSelected : [])
         .accessibilityIdentifier("model-" + model.id)
    }
}

private struct ModelCatalogStatus: View {
    @Bindable var book:Notebook
    var body: some View {
        if let failure = book.modelCatalogError {
            Section {
                IssueLabel(failure)
                if let detail = book.modelCatalogDetail { ErrorDetails(detail:detail) }
                Button("Try Again") { book.retryModelCatalog() }.disabled(!book.ready)
            }
        } else if book.runtimeFailure != nil {
            Text("The model list is unavailable.").foregroundStyle(.secondary)
            if book.runtimeFailure?.canRetry == true { Button("Restart Pi",action:book.retryRuntime) }
        } else {
            if book.models.isEmpty {
                VStack(spacing:PocketSpacing.small) {
                    ProgressView().accessibilityIdentifier("provider-spinner").accessibilityHidden(true)
                    Text("Loading models…").font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("provider-status")
                    Text("Pi is starting. This can take a little while the first time.").font(.footnote).foregroundStyle(.tertiary)
                }.frame(maxWidth:.infinity,minHeight:86,alignment:.center)
                 .multilineTextAlignment(.center)
                 .listRowInsets(EdgeInsets(top:4,leading:12,bottom:4,trailing:12))
            } else {
                // The list above is from last time; it refreshes when Pi answers.
                HStack(spacing:PocketSpacing.small) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text("Updating models…").font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth:.infinity,alignment:.center)
                .accessibilityElement(children:.combine)
                .accessibilityIdentifier("provider-updating")
            }
        }
    }
}

private struct ProviderModelsView:View {
    @Bindable var book:Notebook
    let provider:String
    var photosOnly = false
    let showMore:Bool
    @State private var selectionIndex = 0
    @State private var addingModel = false
    @State private var newModel = ""
    @State private var failure:String?
    let choose:(ModelChoice) -> Void
    @State private var query = ""
    @State private var checking = false
    @State private var checkResult:String?
    @State private var foundModels:[String] = []
    /// Pi's list for a built-in provider is fixed; only a custom endpoint's server can be asked for its models.
    private var isEndpoint:Bool { book.customProviderIDs.contains(provider) }
    var body:some View {
        let items = book.models.filter { $0.provider == provider && (!photosOnly || $0.acceptsImages) }
        let byID = Dictionary(items.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
        let active = book.model.flatMap { byID[$0.id] }
        let featured = provider == LocalModel.provider ? items.map(\.id) : (book.featuredModels[provider] ?? []).map { provider + "/" + $0 }
        let first = featured.compactMap { byID[$0] }
        let dates = ProviderLibrary.releases[provider] ?? []
        let defaultID = book.providers.presets.first { $0.id == provider }?.defaultModel
        let promoted = first.filter { book.recentModels.contains($0.id) || $0.model == defaultID || (provider == "openrouter" && first.prefix(3).contains($0)) }
        let updates = first.filter { !promoted.contains($0) }
        let more = items.filter { !featured.contains($0.id) && $0.id != active?.id }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let rows = query.isEmpty ? (showMore ? more : promoted + updates) : items.filter { $0.name.localizedStandardContains(query) || $0.model.localizedStandardContains(query) }
        return List {
            if !showMore && query.isEmpty {
                if !promoted.isEmpty {
                    Section("Suggested") {
                        ForEach(promoted) { item in row(item,date:nil) }
                    }
                }
                if !updates.isEmpty {
                    Section(dates.isEmpty ? "Featured Models" : "Recent Releases") {
                        ForEach(updates) { item in row(item,date:dates.first(where:{ $0.id == item.model })?.date) }
                    }
                }
            } else {
                ForEach(rows) { item in
                    row(item,date:dates.first(where:{ $0.id == item.model })?.date)
                        .id(item.id)
                        .listRowBackground(!query.isEmpty && rows.indices.contains(selectionIndex) && item.id == rows[selectionIndex].id ? PocketFill.inset : nil)
                }
            }
            if !showMore && query.isEmpty, let active, !featured.contains(active.id) {
                Section("Selected") { row(active,date:nil) }
            }
            if !showMore && !more.isEmpty && query.isEmpty {
                NavigationLink(value:ProviderRoute.more(provider)) {
                    LabeledContent("More Models",value:String(more.count))
                }.accessibilityIdentifier("more-models")
            }
            if provider == LocalModel.provider {
                Section { LocalModelsLink(book:book) }
            } else if !showMore && query.isEmpty {
                Section {
                    Button("Add Model ID",systemImage:"plus") { newModel = ""; addingModel = true }.disabled(!book.canEditProviders)
                    if isEndpoint {
                        if checking {
                            StatusLabel(String(localized:"Checking the server…"),status:.running)
                        } else {
                            Button("Check for New Models",systemImage:"arrow.clockwise") { Task { await checkServer() } }
                                .disabled(!book.canEditProviders).accessibilityIdentifier("check-new-models")
                        }
                    }
                } footer: {
                    if isEndpoint { Text(verbatim:checkResult ?? String(localized:"Asks the server which models it has, so you can add new ones.")) }
                }
            }
            if let failure { IssueLabel(failure) }
            if book.loadingProviders || book.modelCatalogError != nil || book.runtimeFailure != nil { ModelCatalogStatus(book:book) }
            else if items.isEmpty && photosOnly { Text("No available models here accept photos.").foregroundStyle(.secondary) }
            else if items.isEmpty { Text("Pi has no available models for this provider. Check its credentials and configuration.").foregroundStyle(.secondary) }
            else if !query.isEmpty && rows.isEmpty { ContentUnavailableView.search(text:query) }
        }.navigationTitle(showMore ? String(localized:"More Models") : book.providers.name(provider)).navigationBarTitleDisplayMode(.inline)
         .pickerSearch("Search models",text:$query)
         .modifier(ModelKeyboardNavigation(query:query,rows:rows,selection:$selectionIndex) { model in
             if book.ready && !book.busy { choose(model) }
         })
         .alert("Add Model ID",isPresented:$addingModel) {
             TextField("Model ID",text:$newModel).textInputAutocapitalization(.never).autocorrectionDisabled()
             Button("Add") { do { try book.changeProviders { try $0.addModel(newModel,provider:provider) }; book.applyProviderChanges() } catch { failure = error.localizedDescription } }
             Button("Cancel",role:.cancel) {}
         }
         .confirmationDialog("Add models from the server?",isPresented:Binding(get:{ !foundModels.isEmpty },set:{ if !$0 { foundModels = [] } }),
                             titleVisibility:.visible,presenting:foundModels) { ids in
             Button(Self.addTitle(ids.count)) { addFound(ids) }
             Button("Cancel",role:.cancel) {}
         } message: { ids in Text(verbatim:Self.foundSummary(ids)) }
    }
    private func checkServer() async {
        guard !checking else { return }
        checking = true; failure = nil; checkResult = nil
        do {
            let found = try await book.newEndpointModels(provider)
            if found.isEmpty { checkResult = String(localized:"The server has no new models.") }
            else { foundModels = found }
        } catch { failure = error.localizedDescription }
        checking = false
    }
    private func addFound(_ ids:[String]) {
        do {
            try book.addModels(ids,provider:provider)
            checkResult = ids.count == 1 ? String(localized:"Added 1 model. Pi restarts to load it.") : String(localized:"Added \(ids.count) models. Pi restarts to load them.")
        } catch { failure = error.localizedDescription }
    }
    private static func addTitle(_ count:Int) -> String {
        count == 1 ? String(localized:"Add Model") : String(localized:"Add \(count) Models")
    }
    private static func foundSummary(_ ids:[String]) -> String {
        let shown = ids.prefix(12).joined(separator:", ")
        let rest = ids.count - min(ids.count,12)
        let list = rest > 0 ? String(localized:"\(shown) and \(rest) more") : shown
        if ids.count == 1 { return String(localized:"The server also has \(list). Pi restarts to load it.") }
        return String(localized:"The server also has \(list). Pi restarts to load them.")
    }
    private func row(_ item:ModelChoice,date:String?) -> some View {
        Button { choose(item) } label: {
            let released = date.flatMap { try? Date($0 + "T00:00:00Z",strategy:.iso8601) }
            ModelRowLabel(model:item,
                          detail:released.map { String(localized:"Released \($0.formatted(date:.abbreviated,time:.omitted))") } ?? (item.name != item.model ? item.model : nil),
                          selected:book.model?.id == item.id,showsDetails:true)
        }.buttonStyle(.plain).disabled(book.busy || !book.ready).accessibilityAddTraits(book.model?.id == item.id ? .isSelected : [])
         .accessibilityIdentifier("model-" + item.id)
    }
}

/// One model row everywhere: the whole row is the target, capabilities are small secondary badges,
/// and the current model has the same accent checkmark on every screen.
private struct ModelRowLabel:View {
    let model:ModelChoice
    var detail:String?
    let selected:Bool
    var highlighted = false
    var showsDetails = false
    var body:some View {
        HStack(spacing:PocketSpacing.small) {
            VStack(alignment:.leading,spacing:2) {
                Text(verbatim:model.name).foregroundStyle(Color.primary)
                if let detail { Text(verbatim:detail).font(.caption).foregroundStyle(Color.primary.opacity(0.74)).lineLimit(1).truncationMode(.middle) }
            }
            Spacer(minLength:PocketSpacing.small)
            HStack(spacing:6) {
                if model.acceptsImages { Image(systemName:"photo").accessibilityLabel("Supports photos") }
                if model.supportsReasoning { Image(systemName:"brain").accessibilityLabel("Reasoning") }
                if showsDetails && model.contextWindow > 0 {
                    Text(model.contextWindow.formatted(.number.notation(.compactName))).monospacedDigit()
                        .accessibilityLabel(String(localized:"\(model.contextWindow) token context"))
                }
                if showsDetails && model.inputPrice > 0 {
                    Text(verbatim:model.inputPrice < 1 ? "$" : model.inputPrice < 5 ? "$$" : "$$$")
                        .accessibilityLabel(String(localized:"Input price \(model.inputPrice.formatted(.currency(code:"USD"))) per million tokens"))
                }
            }.font(.caption).imageScale(.small).foregroundStyle(Color.secondary)
            if highlighted { Image(systemName:"return").font(.caption).foregroundStyle(Color.secondary).accessibilityHidden(true) }
            if selected { Image(systemName:"checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor).accessibilityHidden(true) }
        }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
    }
}

struct SettingsProviderRoute:View {
    let route:ProviderRoute
    @Bindable var book:Notebook
    @Binding var path:[ProviderRoute]
    var body:some View {
        switch route {
        case .providers: ProvidersView(book:book,path:$path)
        case .add: AddProviderView(book:book,path:$path)
        case .preset(let id):
            if let preset = book.providers.presets.first(where:{ $0.id == id }) {
                ProviderEditor(book:book,preset:preset,endpoint:nil,existing:book.configuredProviders.contains(id)) { path = [.providers] }
            }
        case let .endpoint(id,existing):
            ProviderEditor(book:book,preset:nil,endpoint:id,existing:existing) { path = [.providers] }
        default: EmptyView()
        }
    }
}

struct ProviderManagement:View {
    var connected:(String) -> Void = { _ in }
    init(book:Notebook,connected:@escaping (String) -> Void = { _ in }) { self.book = book; self.connected = connected }
    @State private var startedEmpty = false
    @Bindable var book:Notebook
    @State private var path:[ProviderRoute] = []
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack(path:$path) {
            ProvidersView(book:book,path:$path)
                .toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { dismiss() } } }
                .navigationDestination(for:ProviderRoute.self) { route in
                    switch route {
                    case .add: AddProviderView(book:book,path:$path)
                    case let .preset(id):
                        if let preset = book.providers.presets.first(where:{ $0.id == id }) {
                            ProviderEditor(book:book,preset:preset,endpoint:nil,existing:book.configuredProviders.contains(id)) { if startedEmpty { connected(id) } else { path = [] } }
                        }
                    case let .endpoint(id,existing): ProviderEditor(book:book,preset:nil,endpoint:id,existing:existing) { if startedEmpty, let first = book.configuredProviders.first { connected(first) } else { path = [] } }
                    default: EmptyView()
                    }
                }
        }.onAppear { if book.configuredProviders.isEmpty && book.providerError == nil && path.isEmpty { startedEmpty = true; path = [.add] } }
         .modifier(ProviderFormPresentation())
    }
}
private struct ProviderFormPresentation:ViewModifier {
    func body(content:Content) -> some View {
        if #available(iOS 18.0,*) { content.presentationSizing(.form) } else { content.presentationDetents([.large]) }
    }
}

private struct ProvidersView: View {
    @Bindable var book:Notebook
    @Binding var path:[ProviderRoute]
    @State private var importing = false
    @State private var removing:String?
    @State private var confirmReset = false
    @State private var notice = ""
    @State private var error = ""
    var body: some View {
        List {
            Section {
                Button("Add Provider",systemImage:"plus") { path.append(.add) }
                    .disabled(!book.canEditProviders).accessibilityIdentifier("add-provider")
                LocalModelsLink(book:book)
                Button("Import Provider File…",systemImage:"square.and.arrow.down") { importing = true }
                    .disabled(!book.canEditProviders)
            } footer: { Text("Choose a Pi models.json file.") }
            if !book.providersToReconnect.isEmpty {
                Section {
                    ForEach(book.providersToReconnect,id:\.self) { id in
                        Button(book.providers.name(id)) { path.append(.preset(id)) }.disabled(!book.canEditProviders)
                            .swipeActions(edge:.trailing,allowsFullSwipe:false) {
                                Button("Remove",systemImage:"minus.circle") { book.forgetRestoredProvider(id) }.tint(.red)
                            }
                    }
                } header: { Text("Reconnect After Restore") } footer: {
                    Text("Backups don’t include credentials. Connect these providers again, or swipe to remove one you no longer use.")
                }
            }
            if book.configuredProviders.contains(where:{ $0 != LocalModel.provider }) {
                Section("Configured") {
                    ForEach(book.configuredProviders.filter { $0 != LocalModel.provider },id:\.self) { id in
                        NavigationLink(value:book.customProviderIDs.contains(id) ? ProviderRoute.endpoint(id,true) : .preset(id)) {
                            PocketRow(title:book.providers.name(id),detail:book.providerStatus[id] ?? "")
                        }.accessibilityIdentifier("provider-" + id)
                         .swipeActions(edge:.trailing,allowsFullSwipe:false) { Button("Remove",systemImage:"minus.circle") { removing = id }.tint(.red) }
                         .contextMenu { Button("Remove Provider",role:.destructive) { removing = id } }
                    }
                }
            }
            if !notice.isEmpty { Text(notice) }
            if let issue = book.providerError { IssueLabel(issue); Button("Reset Provider Settings",role:.destructive) { confirmReset = true } }
        }.alert("Couldn’t import or update providers",isPresented:Binding(get:{ !error.isEmpty },set:{ if !$0 { error = "" } })) { Button("OK") { error = "" } } message: { Text(error) }
         .confirmationDialog("Reset damaged provider files?",isPresented:$confirmReset,titleVisibility:.visible) {
             Button("Reset Damaged Files",role:.destructive) { do { try book.providers.resetDamagedFiles(); book.refreshProviders() } catch { self.error = error.localizedDescription } }
         } message: { Text("PocketPi keeps a protected copy of each damaged file before restoring settings.") }
         .confirmationDialog("Remove " + (removing.map(book.providers.name) ?? "provider") + "?",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { id in
             Button("Remove",role:.destructive) { do { try book.removeProvider(id) } catch { self.error = error.localizedDescription } }
         } message: { id in Text(book.model?.provider == id ? "Pi will switch from " + (book.model?.name ?? id) + " to another available model." : "Remove this connection and its credentials from the device.") }
         .navigationTitle("Providers").navigationBarTitleDisplayMode(.inline)
         .workspacePicker(isPresented:$importing,kind:.models,root:book.rpc.workspace.documents) { document in
             do {
                 let data = try withExtendedLifetime(document) { try Data(contentsOf:document.url) }
                 try book.changeProviders { notice = try $0.importProviders(data) }
                 error = ""
             } catch { self.error = error.localizedDescription }
         }
    }
}

private struct AddProviderView: View {
    @Bindable var book:Notebook
    @Binding var path:[ProviderRoute]
    @State private var query = ""
    private let common = ["anthropic","openai","google","openrouter","deepseek"]
    private let endpoints = [("compatible","OpenAI-compatible endpoint"),("ollama","Ollama"),("lm-studio","LM Studio"),("cliproxyapi","CLIProxyAPI")]
    var body: some View {
        List {
            let choices = book.providers.presets.filter { matches($0.name) || matches($0.id) || ($0.oauth.map(matches) ?? false) || ($0.families ?? []).contains(where:matches) || $0.fields.contains { matches($0.label) } }
            let commonProviders = choices.filter { common.contains($0.id) }
            let otherProviders = choices.filter { !common.contains($0.id) }
            let customEndpoints = endpoints.filter { matches($0.1) }
            let showLocal = matches("On-Device Models") || matches("MLX") || LocalModel.all.contains { matches($0.name) }
            if showLocal { Section { LocalModelsLink(book:book) } }
            if !commonProviders.isEmpty {
                Section("Common Providers") { ForEach(commonProviders) { preset in row(preset) } }
            }
            if !customEndpoints.isEmpty {
                Section("Custom Endpoints") {
                    ForEach(customEndpoints,id:\.0) { entry in
                        NavigationLink(entry.1,value:ProviderRoute.endpoint(entry.0,false))
                    }
                }
            }
            if !otherProviders.isEmpty {
                Section("More Pi Providers") { ForEach(otherProviders) { preset in row(preset) } }
            }
            if !query.isEmpty && !showLocal && choices.isEmpty && customEndpoints.isEmpty {
                ContentUnavailableView.search(text:query).accessibilityIdentifier("provider-no-matches")
            }
        }.navigationTitle("Add Provider").navigationBarTitleDisplayMode(.inline)
            .pickerSearch("Search providers",text:$query)
    }
    private func matches(_ value:String) -> Bool { query.isEmpty || value.localizedStandardContains(query) }
    private func row(_ preset:ProviderPreset) -> some View {
        NavigationLink(value:ProviderRoute.preset(preset.id)) {
            HStack { PocketRow(title:preset.name,detail:preset.oauth == nil ? String(localized:"API key") : preset.fields.isEmpty ? String(localized:"Sign in") : String(localized:"Sign in or API key")); if book.configuredProviders.contains(preset.id) { Image(systemName:"checkmark").accessibilityHidden(true) } }
        }.accessibilityValue(book.configuredProviders.contains(preset.id) ? "Configured" : "")
         .accessibilityIdentifier("preset-" + preset.id)
    }
}

private struct ProviderEditor: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Bindable var book:Notebook
    let preset:ProviderPreset?
    let existing:Bool
    let saved:() -> Void
    @State private var savedFieldKeys = Set<String>()
    @State private var masks:[String:String] = [:]
    @State private var original:EndpointDraft
    @State private var originalFields:[String:String] = [:]
    @State private var credentialKind:String?
    private let endpoint:String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @FocusState private var focused:String?
    @State private var discard = false
    @State private var reveal = false
    @State private var loaded = false
    @State private var testing = false
    @State private var connection:String?
    @State private var discovered = [String]()
    @State private var localFailure = false
    @State private var validated = false
    @State private var unverified = false
    private var dirty:Bool { draft != original || values != originalFields }
    private var valid:Bool {
        if let preset { return !preset.fields.isEmpty && preset.fields.allSatisfy { savedFieldKeys.contains($0.key) || !(values[$0.key] ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty } }
        return ProviderProbe.endpoint(draft.baseURL) != nil && draft.id.range(of:"^[a-zA-Z0-9][a-zA-Z0-9._-]*$",options:.regularExpression) != nil && (!validated || !draft.modelIDs.isEmpty)
    }
    @State private var draft:EndpointDraft
    @State private var values = [String:String]()
    @State private var error = ""
    @State private var confirmRemove = false
    @State private var login:ProviderSignIn?
    /// Model IDs added to a built-in provider with Add Model ID.
    @State private var addedModels:[String] = []
    init(book:Notebook,preset:ProviderPreset?,endpoint:String?,existing:Bool,saved:@escaping () -> Void) {
        self.book = book; self.preset = preset; self.existing = existing; self.saved = saved; self.endpoint = endpoint
        let id = preset?.id ?? endpoint ?? ""
        let initial = EndpointDraft(id:!existing && endpoint == "compatible" ? "" : id,baseURL:"",api:"openai-completions",models:"",
            name:endpoint == "ollama" ? "Ollama" : endpoint == "lm-studio" ? "LM Studio" : endpoint == "cliproxyapi" ? "CLIProxyAPI" : "")
        _original = State(initialValue:initial); _draft = State(initialValue:initial)
    }
    private func load() {
        guard !loaded else { return }
        do {
            let auth = try book.providers.credential(draft.id)
            credentialKind = auth["type"] as? String
            if let preset {
                savedFieldKeys = try book.providers.savedFields(for:preset)
                let env = auth["env"] as? [String:String] ?? [:]
                for field in preset.fields {
                    if let value = field.key == "key" ? auth["key"] as? String : env[field.key] {
                        if field.secret { masks[field.key] = "•••• " + String(value.suffix(4)) }
                        else { values[field.key] = value }
                    }
                }
                originalFields = values
                addedModels = try book.providers.addedModels(preset.id)
            }
            if let config = try book.providers.custom(draft.id) {
                let entries = config["models"] as? [ProviderLibrary.Object] ?? []
                draft.models = entries.compactMap { $0["id"] as? String }.joined(separator:"\n")
                draft.visionModels = Set(entries.compactMap { ($0["input"] as? [String])?.contains("image") == true ? $0["id"] as? String : nil })
                draft.baseURL = config["baseUrl"] as? String ?? draft.baseURL
                draft.api = config["api"] as? String ?? draft.api
                draft.name = config["name"] as? String ?? draft.name
            }
            original = draft; loaded = true
        } catch { self.error = error.localizedDescription }
    }
    /// One Save: check the connection where PocketPi can, then save. A failed check offers Save Without Checking
    /// instead of blocking, since servers can be offline or providers can reject the probe but work for Pi.
    private func saveOrCheck(force:Bool = false) async {
        guard !testing,valid else { return }
        focused = nil
        error = ""; localFailure = false; unverified = false
        if !validated && !force {
            let api = preset?.protocolID ?? draft.api
            var raw = preset?.baseURL ?? draft.baseURL
            // Saving drops a trailing /v1 for Anthropic Messages, so check the address Pi will use.
            if preset == nil && api == "anthropic-messages", let trimmed = EndpointDraft.withoutVersionSuffix(raw) { raw = trimmed }
            let compatible = api.hasPrefix("openai") || api == "anthropic-messages" || api == "google-generative-ai"
            if !raw.contains("{"), let base = ProviderProbe.endpoint(raw), compatible {
                testing = true
                defer { testing = false }
                do {
                    let auth = try book.providers.credential(draft.id)
                    let replacement = (values["key"] ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                    let saved = auth["key"] as? String ?? ""
                    if preset == nil, !saved.isEmpty, replacement.isEmpty, original.baseURL != draft.baseURL { throw PocketError(String(localized:"Enter a new key to test the changed server address.")) }
                    let result = try await ProviderProbe.models(base:base,api:api,key:replacement.isEmpty ? saved : replacement,provider:preset?.id)
                    connection = result.message
                    discovered = preset == nil ? result.ids : []
                    if preset == nil && draft.modelIDs.isEmpty && result.ids.count == 1 { draft.models = result.ids[0] }
                    validated = true
                    PocketFeedback.announce(result.message)
                    if preset == nil && draft.modelIDs.isEmpty {
                        error = String(localized:"Connected. Choose the models you want to use, then save.")
                        return
                    }
                } catch {
                    self.error = error.localizedDescription
                    localFailure = base.host.map(BrowserAddress.isLocal) == true && error is URLError
                    unverified = true
                    return
                }
            }
        }
        do {
            try book.changeProviders { library in
                if let preset { try library.savePreset(preset,values:values) }
                else { try library.saveEndpoint(draft,key:values["key"] ?? "",new:!existing) }
            }
            saved()
        } catch { self.error = error.localizedDescription }
    }
    private func invalidateCheck() { validated = false; discovered = []; connection = nil }
    private func removeAddedModel(_ id:String,from provider:String) {
        do {
            try book.changeProviders { try $0.removeModel(id,provider:provider) }
            addedModels.removeAll { $0 == id }
        } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        editor
        .sheet(item:$login) { flow in
            ProviderSignInSheet(book:book,flow:flow,close:{
                login = nil
                if flow.outcome == "connected" { saved() } else { book.cancelSignIn(flow) }
            },retry:{
                do { login = try book.startSignIn(flow.provider) }
                catch { self.error = error.localizedDescription; login = nil }
            })
        }
        .task {
            load()
            if !existing && GCKeyboard.coalesced != nil { focused = preset?.fields.first?.key ?? "endpoint-id" }
        }
         .onChange(of:values) { _,_ in invalidateCheck() }
         .onChange(of:draft.baseURL) { _,_ in invalidateCheck() }
         .onChange(of:draft.api) { _,_ in invalidateCheck() }
         .interactiveDismissDisabled(login != nil || testing)
         .onSheetDismissAttempt(while:dirty && login == nil && !testing) { discard = true }
         .navigationBarBackButtonHidden(dirty || login != nil)
         .toolbar {
             if login == nil && preset?.fields.isEmpty != true {
                 ToolbarItem(placement:.confirmationAction) {
                     if testing { ProgressView().accessibilityLabel("Checking connection") }
                     else {
                         Button("Save") { Task { await saveOrCheck() } }.keyboardShortcut("s")
                             .disabled(!book.canEditProviders || !loaded || !valid || !dirty).accessibilityIdentifier("save-provider")
                     }
                 }
             }
             if dirty && login == nil {
                 ToolbarItem(placement:.cancellationAction) { Button("Cancel") { discard = true }.keyboardShortcut(.cancelAction) }
             }
         }
         .confirmationDialog("Discard provider changes?",isPresented:$discard,titleVisibility:.visible) {
             Button("Discard Changes",role:.destructive) { dismiss() }
             Button("Keep Editing",role:.cancel) {}
         }
    }
    private var editor:some View {
        Form {
            if !error.isEmpty {
                Section { IssueLabel(error).accessibilityElement(children:.combine).accessibilityIdentifier("provider-error") }
            }
            if let credentialKind { Label(credentialKind == "oauth" ? "Signed in" : "API key saved",systemImage:"checkmark.circle") }
            if let preset {
                if let label = preset.oauth {
                    Section {
                        Button(label,systemImage:"person.crop.circle.badge.checkmark") {
                            do {
                                login = try book.startSignIn(preset)
                            } catch { self.error = error.localizedDescription }
                        }.disabled(!book.canChangeConfiguration).accessibilityIdentifier("sign-in-provider")
                    }
                }
                if !preset.fields.isEmpty { Section {
                    ForEach(preset.fields) { field in
                        VStack(alignment:.leading,spacing:PocketSpacing.tight) {
                            Text(field.label).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                            let hasSavedValue = savedFieldKeys.contains(field.key)
                            let placeholder = Text(masks[field.key] ?? (field.secret ? "New API key" : ""))
                            Group {
                                if field.secret && !reveal { SecureField(field.label,text:binding(field.key),prompt:placeholder) }
                                else { TextField(field.label,text:binding(field.key),prompt:placeholder) }
                            }
                            .focused($focused,equals:field.key)
                            .submitLabel(field.key == preset.fields.last?.key ? .done : .next)
                            .onSubmit {
                                if let index = preset.fields.firstIndex(where:{ $0.key == field.key }), index+1 < preset.fields.count { focused = preset.fields[index+1].key }
                                else { focused = nil }
                            }
                            .accessibilityLabel(field.label)
                            .accessibilityHint(hasSavedValue ? "Keeps the saved value if left blank." : "")
                            .accessibilityIdentifier("field-" + field.key)
                        }
                    }
                    if let field = preset.fields.first(where:{ $0.secret }) {
                        HStack { Toggle("Show Credentials",isOn:$reveal); PasteButton(payloadType:String.self) { if let key = $0.first { values[field.key] = key } }.labelStyle(.iconOnly).accessibilityLabel("Paste " + field.label) }
                    }
                    if let page = preset.keyPage.flatMap(URL.init(string:)) { Link("Get an API key",destination:page) }
                } footer: { Text("Pi sends chats and tool results to the model provider you select.") } }
                if !addedModels.isEmpty {
                    Section {
                        ForEach(addedModels,id:\.self) { id in
                            Text(verbatim:id).font(.body.monospaced())
                                .swipeActions(edge:.trailing,allowsFullSwipe:false) {
                                    Button("Remove",systemImage:"minus.circle") { removeAddedModel(id,from:preset.id) }
                                        .tint(.red).disabled(!book.canEditProviders)
                                }
                                .contextMenu {
                                    Button("Remove Model ID",systemImage:"minus.circle") { removeAddedModel(id,from:preset.id) }
                                        .disabled(!book.canEditProviders)
                                }
                        }
                    } header: { Text("Added Model IDs") } footer: { Text("Pi lists these with \(preset.name)’s own models. Swipe to remove one.") }
                }
            } else {
                if existing, let account = book.providers.presets.first(where:{ $0.id == draft.id }) {
                    Section {
                        NavigationLink(value:ProviderRoute.preset(account.id)) {
                            Label(account.name + " account and credentials",systemImage:"person.crop.circle")
                        }
                    }
                }
                Section {
                    LabeledContent("Provider Name") { TextField("Name",text:$draft.name).textInputAutocapitalization(.words).onChange(of:draft.name) { old,new in if !existing && (draft.id.isEmpty || draft.id == Self.identifier(old)) { draft.id = Self.identifier(new) } } }
                    LabeledContent("Provider ID") { TextField("Identifier",text:$draft.id).disabled(existing).focused($focused,equals:"endpoint-id").submitLabel(.next).onSubmit { focused = "endpoint-url" }.accessibilityIdentifier("endpoint-id") }
                    LabeledContent("Base URL") { TextField("https://",text:$draft.baseURL).keyboardType(.URL).focused($focused,equals:"endpoint-url").submitLabel(.next).onSubmit { focused = "endpoint-key" }.accessibilityIdentifier("endpoint-base-url") }
                    Picker("Protocol",selection:$draft.api) {
                        ForEach(Array(Set(["openai-completions","openai-responses","anthropic-messages",draft.api])).sorted(),id:\.self) { Text(["openai-completions":"OpenAI Chat Completions","openai-responses":"OpenAI Responses","anthropic-messages":"Anthropic Messages"][$0] ?? $0).tag($0) }
                    }
                    if draft.api == "anthropic-messages", let trimmed = EndpointDraft.withoutVersionSuffix(draft.baseURL) {
                        IssueLabel(String(localized:"Pi adds /v1 itself for Anthropic Messages, so leave it off the base URL. PocketPi removes it when you save."),warning:true)
                        Button("Remove /v1") { draft.baseURL = trimmed }
                    }
                    let keyLayout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading)) : AnyLayout(HStackLayout())
                    keyLayout {
                        Text("API Key").fixedSize(horizontal:false,vertical:true)
                        Group {
                            if reveal { TextField("New API key",text:binding("key")) }
                            else { SecureField("New API key",text:binding("key")) }
                        }.focused($focused,equals:"endpoint-key").submitLabel(.done).onSubmit { focused = nil }
                            .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("endpoint-key")
                        if !(values["key"] ?? "").isEmpty {
                            Button { values["key"] = "" } label: {
                                Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)
                                    .frame(width:44,height:44).contentShape(Rectangle())
                            }.buttonStyle(.borderless).accessibilityLabel("Clear Entered Key")
                                .accessibilityIdentifier("clear-entered-key")
                        }
                    }
                    Toggle("Show API Key",isOn:$reveal)
                    PasteButton(payloadType:String.self) { if let key = $0.first { values["key"] = key } }
                        .accessibilityLabel("Paste API Key")
                } header: { Text("Endpoint") } footer: { Text(draft.id == "ollama" ? "Use your server’s address, for example http://192.168.1.10:11434/v1." : draft.id == "lm-studio" ? "Use your server’s address, for example http://192.168.1.10:1234/v1." : draft.id == "cliproxyapi" ? "Use your server’s address, for example http://192.168.1.10:8317/v1, and one of the api-keys from its config.yaml." : "Enter the base URL used by your model server.") }
                Section {
                    LocalServerFinder { server in
                        draft.baseURL = server.baseURL
                        if draft.name.isEmpty { draft.name = server.kind }
                        draft.api = "openai-completions"
                        // CLIProxyAPI lists its models only with one of its keys.
                        if server.models == nil && !reveal { focused = "endpoint-key" }
                    }
                } footer: { Text("Looks for Ollama, LM Studio and CLIProxyAPI on the same Wi-Fi network.") }
                Section("Model IDs") {
                    TextEditor(text:$draft.models).frame(minHeight:60).accessibilityLabel("Model IDs separated by spaces, commas or new lines")
                    ForEach(discovered,id:\.self) { id in
                        Toggle(id,isOn:Binding(get:{ draft.modelIDs.contains(id) },set:{ selected in
                            var ids = draft.modelIDs.filter { $0 != id }; if selected { ids.append(id) }; draft.models = ids.joined(separator:"\n")
                        }))
                    }
                    if !draft.modelIDs.isEmpty {
                        DisclosureGroup("Models That Support Photos") {
                            ForEach(Set(draft.modelIDs).sorted(),id:\.self) { id in
                                Toggle(id,isOn:Binding(get:{ draft.visionModels.contains(id) },set:{ enabled in
                                    if enabled { draft.visionModels.insert(id) } else { draft.visionModels.remove(id) }
                                }))
                            }
                        }
                    }
                }
            }
            if let connection { Label(connection,systemImage:"checkmark.circle").accessibilityIdentifier("provider-connection") }
            if !error.isEmpty && unverified {
                Section {
                    Button("Save Without Checking") { Task { await saveOrCheck(force:true) } }
                        .disabled(!book.canEditProviders || !valid).accessibilityIdentifier("save-unverified")
                } footer: { Text("Pi will use these details anyway and report any problem when you send a message.") }
            }
            if localFailure { Section { Button("Open Settings") { if let url = URL(string:UIApplication.openSettingsURLString) { openURL(url) } } } footer: { Text("Allow Local Network access for PocketPi and check that the server is on this network.") } }
            Section {
                if existing {
                    Button("Remove Provider",role:.destructive) { confirmRemove = true }
                        .disabled(!book.canEditProviders).accessibilityIdentifier("remove-provider")
                }
            }
        }.disabled(testing).autocorrectionDisabled().textInputAutocapitalization(.never)
         .navigationTitle(preset?.name ?? (existing ? book.providers.name(draft.id) : draft.name.isEmpty ? "Custom endpoint" : draft.name)).navigationBarTitleDisplayMode(.inline)
         .confirmationDialog("Remove provider?",isPresented:$confirmRemove,titleVisibility:.visible) {
             Button("Remove",role:.destructive) {
                 do { try book.removeProvider(draft.id); saved() } catch { self.error = error.localizedDescription }
             }
             Button("Cancel",role:.cancel) {}
         } message: { if book.model?.provider == draft.id { Text("Pi will switch from " + (book.model?.name ?? draft.id) + " to another available model.") } else { Text("PocketPi will remove this provider’s credentials and configuration from this device. Your chats stay available.") } }
    }
    private static func identifier(_ name:String) -> String {
        name.lowercased().split(whereSeparator:{ !$0.isASCII || !$0.isLetter && !$0.isNumber }).joined(separator:"-")
    }
    private func binding(_ key:String) -> Binding<String> {
        Binding(get:{ values[key] ?? "" },set:{ values[key] = $0 })
    }
}

/// The sign-in sheet. It reads Pi's state in its own body, so Try Again turns on as soon as Pi can be configured
/// again after a failed attempt, rather than failing while Pi restarts.
private struct ProviderSignInSheet:View {
    @Bindable var book:Notebook
    @ObservedObject var flow:ProviderSignIn
    let close:() -> Void
    let retry:() -> Void
    var body:some View {
        NavigationStack {
            ProviderSignInView(flow:flow,answer:{ book.rpc.answerLogin(flow.id,prompt:$0,value:$1) },close:close,retry:retry,
                               canRetry:book.canChangeConfiguration)
        }.interactiveDismissDisabled(flow.outcome == nil)
    }
}
