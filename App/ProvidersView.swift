import SwiftUI
import UniformTypeIdentifiers

private enum ProviderRoute: Hashable {
    case providers, add, preset(String), endpoint(String, Bool)
    case models(String), more(String)
}

struct ModelsView: View {
    @ObservedObject var book: Notebook
    var onNavigate:() -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var path = [ProviderRoute]()
    @State private var query = ""

    var body: some View {
        NavigationStack(path:$path) {
            List {
                Button { path.append(.providers) } label: {
                    Label(book.configuredProviders.isEmpty ? "Connect a provider" : "Manage providers",systemImage:"key")
                }.accessibilityIdentifier("manage-providers")
                if let missing = book.unavailableModel {
                    Text("Your selected model, " + missing + ", is unavailable. Choose a model to continue.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if book.effortLevels.count > 1 {
                    Picker("Thinking effort",selection:Binding(get:{book.effort},set:{book.send("set_thinking_level",["level":$0])})) {
                        ForEach(book.effortLevels,id:\.self) { Text($0.capitalized).tag($0) }
                    }.disabled(book.busy)
                }
                let filtered = book.models.filter { model in
                    query.isEmpty || [model.id,model.name,book.providers.name(model.provider)].contains { $0.localizedCaseInsensitiveContains(query) }
                }
                let groups = Dictionary(grouping:filtered,by:\.provider)
                if query.isEmpty && (!groups.isEmpty || !book.configuredProviders.isEmpty) {
                    Section("Providers") {
                        ForEach(Set(groups.keys).union(book.configuredProviders).sorted { book.providers.name($0).localizedStandardCompare(book.providers.name($1)) == .orderedAscending },id:\.self) { provider in
                            NavigationLink(value:ProviderRoute.models(provider)) {
                                HStack(spacing:12) {
                                    Image(systemName:"cpu").foregroundStyle(.secondary)
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(book.providers.name(provider))
                                        if let active = book.model, active.provider == provider {
                                            Text(active.name).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                     if !book.loadingProviders && book.modelCatalogError == nil && book.status != "Pi stopped" {
                                         Text(String(groups[provider]?.count ?? 0)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                     }
                                }
                            }.accessibilityIdentifier("models-provider-" + provider)
                        }
                    }
                } else if !query.isEmpty {
                    ForEach(groups.keys.sorted(),id:\.self) { provider in
                        Section(book.providers.name(provider)) { ForEach(groups[provider] ?? []) { choice in modelRow(choice) } }
                    }
                }
                if book.loadingProviders || book.modelCatalogError != nil || book.status == "Pi stopped" {
                    ModelCatalogStatus(book:book)
                } else if filtered.isEmpty && !query.isEmpty {
                    ContentUnavailableView.search(text:query)
                }
            }.navigationTitle("Models").navigationBarTitleDisplayMode(.inline)
             .pickerSearch("Search models",text:$query)
             .toolbar { Button("Done") { dismiss() } }
             .navigationDestination(for:ProviderRoute.self) { route in
                 switch route {
                 case let .models(provider): ProviderModelsView(book:book,provider:provider,showMore:false,choose:{ book.select($0); dismiss() })
                 case let .more(provider): ProviderModelsView(book:book,provider:provider,showMore:true,choose:{ book.select($0); dismiss() })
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
        }.onChange(of:path) { _,path in if !path.isEmpty { onNavigate() } }
    }
    private func modelRow(_ model:ModelChoice) -> some View {
        Button {
            book.select(model)
            dismiss()
        } label: {
            HStack {
                VStack(alignment:.leading,spacing:3) {
                    Text(model.name).foregroundStyle(.primary)
                    if model.name != model.model { Text(model.model).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if book.model?.id == model.id { Image(systemName:"checkmark").accessibilityHidden(true) }
            }
        }.disabled(book.busy).accessibilityAddTraits(book.model?.id == model.id ? .isSelected : [])
         .accessibilityIdentifier("model-" + model.id)
    }
}

private struct ModelCatalogStatus: View {
    @ObservedObject var book:Notebook
    var body: some View {
        if let failure = book.modelCatalogError {
            Section {
                Text(failure)
                Button("Try again") { book.retryModelCatalog() }.disabled(!book.ready)
            } header: { Text("Couldn’t load models") }
        } else if book.status == "Pi stopped" {
            Text("Pi stopped before it could load the available models.").foregroundStyle(.secondary)
        } else {
            VStack(spacing:9) {
                ProgressView().accessibilityIdentifier("provider-spinner").accessibilityHidden(true)
                Text("Loading providers").font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("provider-status")
            }.frame(maxWidth:.infinity,minHeight:86,alignment:.center)
             .multilineTextAlignment(.center)
             .listRowInsets(EdgeInsets(top:4,leading:12,bottom:4,trailing:12))
        }
    }
}

private struct ProviderModelsView:View {
    @ObservedObject var book:Notebook
    let provider:String
    let showMore:Bool
    let choose:(ModelChoice) -> Void
    @State private var query = ""
    var body:some View {
        let items = book.models.filter { $0.provider == provider }
        let byID = Dictionary(items.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
        let active = book.model.flatMap { $0.provider == provider ? $0 : nil }
        let featured = (book.featuredModels[provider] ?? []).map { provider + "/" + $0 }
        let first = featured.compactMap { byID[$0] }
        let more = items.filter { !featured.contains($0.id) && $0.id != active?.id }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let rows = query.isEmpty ? (showMore ? more : first) : items.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.model.localizedCaseInsensitiveContains(query) }
        let dates = ProviderLibrary.releases[provider] ?? []
        return List {
            Section {
                ForEach(rows) { item in row(item,date:dates.first(where:{ $0.id == item.model })?.date) }
            } header: {
                if !rows.isEmpty && !dates.isEmpty && !showMore && query.isEmpty { Text("Recent releases") }
            }
            if !showMore && query.isEmpty, let active, !featured.contains(active.id) {
                Section("Selected") { row(active,date:nil) }
            }
            if !showMore && !more.isEmpty && query.isEmpty {
                NavigationLink(value:ProviderRoute.more(provider)) {
                    LabeledContent("More models",value:String(more.count))
                }.accessibilityIdentifier("more-models")
            }
            if book.loadingProviders || book.modelCatalogError != nil || book.status == "Pi stopped" { ModelCatalogStatus(book:book) }
            else if items.isEmpty { Text("Pi has no available models for this provider. Check its credentials and configuration.").foregroundStyle(.secondary) }
            else if !query.isEmpty && rows.isEmpty { ContentUnavailableView.search(text:query) }
        }.navigationTitle(showMore ? "More models" : book.providers.name(provider)).navigationBarTitleDisplayMode(.inline)
         .pickerSearch("Search this provider",text:$query)
    }
    private func row(_ item:ModelChoice,date:String?) -> some View {
        Button { choose(item) } label: {
            HStack {
                VStack(alignment:.leading,spacing:3) {
                    Text(item.name).foregroundStyle(.primary)
                    if let date { Text("Released " + date).font(.caption).foregroundStyle(.secondary) }
                    else if item.name != item.model { Text(item.model).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if book.model?.id == item.id { Image(systemName:"checkmark").foregroundStyle(Color.accentColor).accessibilityHidden(true) }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(book.busy).accessibilityAddTraits(book.model?.id == item.id ? .isSelected : [])
         .accessibilityIdentifier("model-" + item.id)
    }
}

private struct ProvidersView: View {
    @ObservedObject var book:Notebook
    @Binding var path:[ProviderRoute]
    @State private var importing = false
    @State private var error = ""
    var body: some View {
        List {
            Section {
                Button("Add provider",systemImage:"plus") { path.append(.add) }
                    .disabled(!book.canChangeConfiguration).accessibilityIdentifier("add-provider")
                Button("Import models.json",systemImage:"square.and.arrow.down") { importing = true }
                    .disabled(!book.canChangeConfiguration)
            }
            if !book.configuredProviders.isEmpty {
                Section("Configured") {
                    ForEach(book.configuredProviders,id:\.self) { id in
                        Button {
                            do {
                                let custom = try book.providers.custom(id)
                                if custom?["models"] != nil || !book.providers.presets.contains(where:{ $0.id == id }) {
                                    path.append(.endpoint(id,true))
                                } else { path.append(.preset(id)) }
                            } catch { self.error = error.localizedDescription }
                        } label: {
                            HStack { Text(book.providers.name(id)); Spacer(); Image(systemName:"chevron.right").font(.caption).foregroundStyle(.tertiary) }
                        }.accessibilityIdentifier("provider-" + id)
                    }
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
        }.navigationTitle("Providers").navigationBarTitleDisplayMode(.inline)
         .workspacePicker(isPresented:$importing,kind:.models,root:book.rpc.workspace.documents) { document in
             do {
                 let data = try withExtendedLifetime(document) { try Data(contentsOf:document.url) }
                 try book.changeProviders { try $0.importProviders(data) }
                 error = ""
             } catch { self.error = error.localizedDescription }
         }
    }
}

private struct AddProviderView: View {
    @ObservedObject var book:Notebook
    @Binding var path:[ProviderRoute]
    @State private var query = ""
    private let common = ["anthropic","openai","google","openrouter","deepseek"]
    private let endpoints = [("compatible","OpenAI-compatible endpoint"),("ollama","Ollama"),("lm-studio","LM Studio")]
    var body: some View {
        List {
            let choices = book.providers.presets.filter { matches($0.name) || matches($0.id) || ($0.oauth.map(matches) ?? false) }
            let commonProviders = choices.filter { common.contains($0.id) }
            let otherProviders = choices.filter { !common.contains($0.id) }
            let customEndpoints = endpoints.filter { matches($0.1) }
            if !commonProviders.isEmpty {
                Section("Common providers") { ForEach(commonProviders) { preset in row(preset) } }
            }
            if !customEndpoints.isEmpty {
                Section("Custom endpoints") {
                    ForEach(customEndpoints,id:\.0) { entry in
                        Button(entry.1) { path.append(.endpoint(entry.0,false)) }
                    }
                }
            }
            if !otherProviders.isEmpty {
                Section("More Pi providers") { ForEach(otherProviders) { preset in row(preset) } }
            }
            if !query.isEmpty && choices.isEmpty && customEndpoints.isEmpty {
                ContentUnavailableView.search(text:query).accessibilityIdentifier("provider-no-matches")
            }
        }.navigationTitle("Add provider").navigationBarTitleDisplayMode(.inline)
            .pickerSearch("Find a provider",text:$query)
    }
    private func matches(_ value:String) -> Bool { query.isEmpty || value.localizedCaseInsensitiveContains(query) }
    private func row(_ preset:ProviderPreset) -> some View {
        Button {
            path.append(.preset(preset.id))
        } label: {
            HStack { Text(preset.name); Spacer(); if book.configuredProviders.contains(preset.id) { Image(systemName:"checkmark").accessibilityHidden(true) } }
        }.accessibilityValue(book.configuredProviders.contains(preset.id) ? "Configured" : "")
         .accessibilityIdentifier("preset-" + preset.id)
    }
}

private struct ProviderEditor: View {
    @ObservedObject var book:Notebook
    let preset:ProviderPreset?
    let existing:Bool
    let saved:() -> Void
    private let savedFieldKeys:Set<String>
    @State private var draft:EndpointDraft
    @State private var values = [String:String]()
    @State private var error = ""
    @State private var confirmRemove = false
    @State private var login:ProviderSignIn?
    init(book:Notebook,preset:ProviderPreset?,endpoint:String?,existing:Bool,saved:@escaping () -> Void) {
        self.book = book; self.preset = preset; self.existing = existing; self.saved = saved
        savedFieldKeys = preset.flatMap { try? book.providers.savedFields(for:$0) } ?? []
        let id = preset?.id ?? endpoint ?? ""
        let config = (try? book.providers.custom(id)) ?? [:]
        let entries = config["models"] as? [ProviderLibrary.Object] ?? []
        let presetModel = endpoint == "ollama" ? "qwen2.5-coder:7b" : ""
        _draft = State(initialValue:EndpointDraft(id:!existing && endpoint == "compatible" ? "" : id,
            baseURL:config["baseUrl"] as? String ?? "",api:config["api"] as? String ?? "openai-completions",
            models:existing ? entries.compactMap { $0["id"] as? String }.joined(separator:"\n") : presetModel,
            visionModels:Set(entries.compactMap { entry in
                (entry["input"] as? [String])?.contains("image") == true ? entry["id"] as? String : nil
            }),name:config["name"] as? String ?? (endpoint == "ollama" ? "Ollama" : endpoint == "lm-studio" ? "LM Studio" : "")))
    }
    var body: some View {
        VStack(spacing:0) {
            if let flow = login {
                ProviderSignInView(flow:flow,answer:{ book.rpc.answerLogin(flow.id,prompt:$0,value:$1) },close:{
                    login = nil
                    if flow.outcome == "connected" { saved() } else { book.cancelSignIn(flow) }
                }).navigationBarBackButtonHidden(true)
            } else {
                editor
            }
        }.onDisappear { if let flow = login { book.cancelSignIn(flow) } }
    }
    private var editor:some View {
        Form {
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
                        VStack(alignment:.leading,spacing:3) {
                            Text(field.label).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                            let hasSavedValue = savedFieldKeys.contains(field.key)
                            let placeholder = Text(hasSavedValue ? "Leave blank to keep saved value" : field.label)
                            Group {
                                if field.secret { SecureField(field.label,text:binding(field.key),prompt:placeholder) }
                                else { TextField(field.label,text:binding(field.key),prompt:placeholder) }
                            }
                            .accessibilityLabel(field.label)
                            .accessibilityHint(hasSavedValue ? "Leave blank to keep the saved value." : "")
                            .accessibilityIdentifier("field-" + field.key)
                        }
                    }
                } footer: { Text("Pi sends conversations and tool results to the model provider you select.") } }
            } else {
                if existing, let account = book.providers.presets.first(where:{ $0.id == draft.id }) {
                    Section {
                        NavigationLink(value:ProviderRoute.preset(account.id)) {
                            Label(account.name + " account and credentials",systemImage:"person.crop.circle")
                        }
                    }
                }
                Section {
                    TextField("Provider name",text:$draft.name)
                    TextField("Provider ID",text:$draft.id).disabled(existing)
                    TextField("Base URL",text:$draft.baseURL).keyboardType(.URL).accessibilityIdentifier("endpoint-base-url")
                    Picker("Protocol",selection:$draft.api) {
                        ForEach(Array(Set(["openai-completions","openai-responses","anthropic-messages",draft.api])).sorted(),id:\.self) { Text($0).tag($0) }
                    }
                    SecureField(existing ? "Replacement API key (optional)" : "API key (optional)",text:binding("key"))
                } header: { Text("Endpoint") } footer: { Text(draft.id == "ollama" ? "Use your server’s address, for example http://ollama.local:11434/v1." : draft.id == "lm-studio" ? "Use your server’s address, for example http://studio.local:1234/v1." : "Enter the base URL used by your model server.") }
                Section("Model IDs") {
                    TextField("One model ID per line",text:$draft.models,axis:.vertical).lineLimit(2...8)
                    if !draft.modelIDs.isEmpty {
                        DisclosureGroup("Models that accept photos") {
                            ForEach(Set(draft.modelIDs).sorted(),id:\.self) { id in
                                Toggle(id,isOn:Binding(get:{ draft.visionModels.contains(id) },set:{ enabled in
                                    if enabled { draft.visionModels.insert(id) } else { draft.visionModels.remove(id) }
                                }))
                            }
                        }
                    }
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            Section {
                if preset?.fields.isEmpty != true { Button("Save provider") {
                    do {
                        try book.changeProviders { library in
                            if let preset { try library.savePreset(preset,values:values) }
                            else { try library.saveEndpoint(draft,key:values["key"] ?? "",new:!existing) }
                        }
                        saved()
                    } catch { self.error = error.localizedDescription }
                }.disabled(!book.canChangeConfiguration).accessibilityIdentifier("save-provider") }
                if existing {
                    Button("Remove provider",role:.destructive) { confirmRemove = true }
                        .disabled(!book.canChangeConfiguration).accessibilityIdentifier("remove-provider")
                }
            }
        }.autocorrectionDisabled().textInputAutocapitalization(.never)
         .navigationTitle(preset?.name ?? (existing ? book.providers.name(draft.id) : "Custom endpoint")).navigationBarTitleDisplayMode(.inline)
         .alert("Remove provider?",isPresented:$confirmRemove) {
             Button("Remove",role:.destructive) {
                 do { try book.changeProviders { try $0.remove(draft.id) }; saved() } catch { self.error = error.localizedDescription }
             }
             Button("Cancel",role:.cancel) {}
         } message: { Text("PocketPi will remove this provider’s credentials and configuration from this device. Your conversations stay available.") }
    }
    private func binding(_ key:String) -> Binding<String> {
        Binding(get:{ values[key] ?? "" },set:{ values[key] = $0 })
    }
}
