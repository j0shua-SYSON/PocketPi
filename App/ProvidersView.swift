import SwiftUI
import UniformTypeIdentifiers

private enum ProviderRoute: Hashable {
    case providers, add, preset(String), endpoint(String, Bool)
}

struct ModelsView: View {
    @ObservedObject var book: Notebook
    @Environment(\.dismiss) private var dismiss
    @State private var path = [ProviderRoute]()
    @State private var query = ""
    @State private var expanded = Set<String>()

    var body: some View {
        NavigationStack(path:$path) {
            List {
                Button { path.append(.providers) } label: {
                    Label(book.configuredProviders.isEmpty ? "Connect a provider" : "Manage providers",systemImage:"key")
                }.accessibilityIdentifier("manage-providers")
                if book.effortLevels.count > 1 {
                    Picker("Thinking effort",selection:Binding(get:{book.effort},set:{book.send("set_thinking_level",["level":$0])})) {
                        ForEach(book.effortLevels,id:\.self) { Text($0.capitalized).tag($0) }
                    }.disabled(book.busy)
                }
                let filtered = book.models.filter { model in
                    query.isEmpty || [model.id,model.name,book.providers.name(model.provider)].contains { $0.localizedCaseInsensitiveContains(query) }
                }
                let groups = Dictionary(grouping:filtered,by:\.provider)
                let recent = book.recentModels.compactMap { id in book.models.first { $0.id == id } }
                if groups.count > 1 && query.isEmpty && !recent.isEmpty {
                    Section("Recently used") { ForEach(recent) { choice in modelRow(choice) } }
                }
                ForEach(groups.keys.sorted(),id:\.self) { provider in
                    let items = groups[provider] ?? []
                    if groups.count == 1 || !query.isEmpty {
                        Section(book.providers.name(provider)) { ForEach(items) { choice in modelRow(choice) } }
                    } else {
                        DisclosureGroup(isExpanded:Binding(get:{ expanded.contains(provider) },set:{ open in
                            if open { expanded.insert(provider) } else { expanded.remove(provider) }
                        })) {
                            ForEach(items) { choice in modelRow(choice) }
                        } label: { LabeledContent(book.providers.name(provider),value:String(items.count)) }
                    }
                }
                if filtered.isEmpty && !query.isEmpty { ContentUnavailableView.search(text:query) }
                if book.models.isEmpty && !book.canConfigure { ProgressView("Loading providers") }
            }.navigationTitle("Models").navigationBarTitleDisplayMode(.inline)
             .searchable(text:$query,prompt:"Search models")
             .toolbar { Button("Done") { dismiss() } }
             .navigationDestination(for:ProviderRoute.self) { route in
                 switch route {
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
        }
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
                if book.model?.id == model.id { Image(systemName:"checkmark").accessibilityLabel("Selected") }
            }
        }.disabled(book.busy).accessibilityIdentifier("model-" + model.id)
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
                    .disabled(!book.canConfigure || book.busy).accessibilityIdentifier("add-provider")
                Button("Import models.json",systemImage:"square.and.arrow.down") { importing = true }
                    .disabled(!book.canConfigure || book.busy)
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
         .fileImporter(isPresented:$importing,allowedContentTypes:[.json]) { result in
             do {
                 let url = try result.get()
                 let scoped = url.startAccessingSecurityScopedResource()
                 defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                 try book.changeProviders { try $0.importProviders(Data(contentsOf:url)) }
                 error = ""
             } catch { if (error as NSError).code != NSUserCancelledError { self.error = error.localizedDescription } }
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
            let choices = book.providers.presets.filter { matches($0.name) || matches($0.id) }
            if !choices.isEmpty {
                Section("Common providers") { ForEach(choices.filter { common.contains($0.id) }) { preset in row(preset) } }
            }
            Section("Custom endpoints") {
                ForEach(endpoints.filter { matches($0.1) },id:\.0) { entry in
                    Button(entry.1) { path.append(.endpoint(entry.0,false)) }
                }
            }
            Section("More Pi providers") { ForEach(choices.filter { !common.contains($0.id) }) { preset in row(preset) } }
        }.navigationTitle("Add provider").navigationBarTitleDisplayMode(.inline).searchable(text:$query,prompt:"Find a provider")
    }
    private func matches(_ value:String) -> Bool { query.isEmpty || value.localizedCaseInsensitiveContains(query) }
    private func row(_ preset:ProviderPreset) -> some View {
        Button {
            path.append(.preset(preset.id))
        } label: {
            HStack { Text(preset.name); Spacer(); if book.configuredProviders.contains(preset.id) { Image(systemName:"checkmark") } }
        }.accessibilityIdentifier("preset-" + preset.id)
    }
}

private struct ProviderEditor: View {
    @ObservedObject var book:Notebook
    let preset:ProviderPreset?
    let existing:Bool
    let saved:() -> Void
    @State private var draft:EndpointDraft
    @State private var values = [String:String]()
    @State private var error = ""
    @State private var confirmRemove = false
    init(book:Notebook,preset:ProviderPreset?,endpoint:String?,existing:Bool,saved:@escaping () -> Void) {
        self.book = book; self.preset = preset; self.existing = existing; self.saved = saved
        let id = preset?.id ?? endpoint ?? ""
        let config = (try? book.providers.custom(id)) ?? [:]
        let entries = config["models"] as? [ProviderLibrary.Object] ?? []
        let presetModel = endpoint == "ollama" ? "qwen2.5-coder:7b" : ""
        _draft = State(initialValue:EndpointDraft(id:!existing && endpoint == "compatible" ? "" : id,
            baseURL:config["baseUrl"] as? String ?? "",api:config["api"] as? String ?? "openai-completions",
            models:existing ? entries.compactMap { $0["id"] as? String }.joined(separator:"\n") : presetModel,
            visionModels:Set(entries.compactMap { entry in
                (entry["input"] as? [String])?.contains("image") == true ? entry["id"] as? String : nil
            })))
    }
    var body: some View {
        Form {
            if let preset {
                Section {
                    ForEach(preset.fields) { field in
                        VStack(alignment:.leading,spacing:3) {
                            Text(field.label).font(.caption).foregroundStyle(.secondary)
                            if field.secret { SecureField(existing ? "Leave blank to keep saved value" : field.label,text:binding(field.key))
                                .accessibilityIdentifier("field-" + field.key) }
                            else { TextField(existing ? "Leave blank to keep saved value" : field.label,text:binding(field.key))
                                .accessibilityIdentifier("field-" + field.key) }
                        }
                    }
                } footer: { Text("Pi sends conversations and tool results to the model provider you select.") }
            } else {
                Section {
                    TextField("Provider ID",text:$draft.id).disabled(existing)
                    TextField("Base URL",text:$draft.baseURL).keyboardType(.URL)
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
                Button("Save provider") {
                    do {
                        try book.changeProviders { library in
                            if let preset { try library.savePreset(preset,values:values) }
                            else { try library.saveEndpoint(draft,key:values["key"] ?? "",new:!existing) }
                        }
                        saved()
                    } catch { self.error = error.localizedDescription }
                }.disabled(!book.canConfigure || book.busy).accessibilityIdentifier("save-provider")
                if existing {
                    Button("Remove provider",role:.destructive) { confirmRemove = true }
                        .disabled(!book.canConfigure || book.busy).accessibilityIdentifier("remove-provider")
                }
            }
        }.autocorrectionDisabled().textInputAutocapitalization(.never)
         .navigationTitle(preset?.name ?? (existing ? draft.id : "Custom endpoint")).navigationBarTitleDisplayMode(.inline)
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
