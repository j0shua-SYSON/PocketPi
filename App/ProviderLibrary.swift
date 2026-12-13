import Foundation

struct ProviderPreset: Decodable, Identifiable {
    struct Field: Decodable, Identifiable {
        let key: String
        let label: String
        let secret: Bool
        var id: String { key }
    }
    let id: String
    let name: String
    let fields: [Field]
    let defaultModel:String?
    var oauth:String? = nil
    var baseURL:String? = nil
    var protocolID:String? = nil
    var keyPage:String? = nil
    var families:[String]? = nil
}

struct EndpointDraft:Equatable {
    var id: String
    var baseURL: String
    var api: String
    var models: String
    var visionModels = Set<String>()
    var name = ""
    var modelIDs:[String] { models.split(whereSeparator:{ $0.isWhitespace || $0 == "," }).map(String.init) }
    /// Pi's Anthropic Messages client adds /v1 itself, so a base URL ending in /v1 would request /v1/v1/messages.
    /// Returns the address without that suffix, or nil when there isn't one.
    static func withoutVersionSuffix(_ raw:String) -> String? {
        var text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard text.lowercased().hasSuffix("/v1") else { return nil }
        return String(text.dropLast(3))
    }
}

final class ProviderLibrary {
    struct Release:Decodable {
        let id:String
        let date:String
    }
    static let releases = Bundle.main.url(forResource:"FeaturedModels",withExtension:"json")
        .flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode([String:[Release]].self,from:$0) } ?? [:]
    typealias Object = [String:Any]
    let state: URL
    let presets: [ProviderPreset]
    private var importedNames:[String:String] = [:]
    private let deviceCredentials:Bool
    private static let credentialAccount = "pi.provider.credentials"
    private static let lock = NSRecursiveLock()
    init(state:URL,deviceCredentials:Bool = false) {
        self.deviceCredentials = deviceCredentials
        self.state = state
        presets = Bundle.main.url(forResource:"ProviderPresets",withExtension:"json")
            .flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode([ProviderPreset].self,from:$0) } ?? []
    }
    func name(_ id:String) -> String { id == "pocketpi-mlx" ? String(localized:"On Device") : importedNames[id] ?? presets.first { $0.id == id }?.name ?? id }
    private func read(_ name:String) throws -> Object {
        let url = state.appendingPathComponent(name)
        let isCredential = deviceCredentials && name == "auth.json"
        guard FileManager.default.fileExists(atPath:url.path) else {
            if isCredential, let data = try DeviceSecret.get(Self.credentialAccount) {
                let object = try decode(data,name)
                try write(object,name)
                return object
            }
            return [:]
        }
        let object = try decode(Data(contentsOf:url),name)
        if isCredential {
            // Pi refreshes OAuth tokens itself. Mirror its latest complete atomic write.
            let bytes = try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys])
            try protect(url)
            if try DeviceSecret.get(Self.credentialAccount) != bytes {
                try DeviceSecret.set(bytes,account:Self.credentialAccount)
            }
        }
        return object
    }
    private func decode(_ data:Data,_ name:String) throws -> Object {
        guard let parsed = try? JSONSerialization.jsonObject(with:data), let object = parsed as? Object else {
            throw PocketError(String(localized:"PocketPi couldn’t read your saved providers."))
        }
        return object
    }
    private func protect(_ target:URL) throws {
        var url = target
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try url.setResourceValues(attributes)
        try FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:url.path)
    }
    private func write(_ value:Object,_ name:String) throws {
        try FileManager.default.createDirectory(at:state,withIntermediateDirectories:true)
        let data = try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys])
        let url = state.appendingPathComponent(name)
        try data.write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        try protect(url)
        if deviceCredentials && name == "auth.json" { try DeviceSecret.set(data,account:Self.credentialAccount) }
    }
    func resetDamagedFiles() throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        for name in ["auth.json","models.json","provider-change.json"] {
            let url = state.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath:url.path) else { continue }
            let object = try? decode(Data(contentsOf:url),name)
            let invalidModels = name == "models.json" && object?["providers"] != nil && !(object?["providers"] is Object)
            let invalidJournal = name == "provider-change.json" && (!(object?["auth"] is Object) || !(object?["models"] is Object))
            if object == nil || invalidModels || invalidJournal {
                let backup = state.appendingPathComponent(name + "." + UUID().uuidString + ".bak")
                try FileManager.default.moveItem(at:url,to:backup)
                try protect(backup)
            }
        }
        try recover()
    }
    func snapshot() throws -> Data {
        let value:Object = ["auth":try read("auth.json"),"models":try configurations()]
        return try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys])
    }
    func configured() throws -> [String] {
        let auth = try read("auth.json")
        let custom = try configurations()
        importedNames = custom.compactMapValues { value in
            guard let name = (value as? Object)?["name"] as? String, !name.isEmpty else { return nil }
            return name
        }
        return Set(auth.keys).union(custom.keys).sorted { name($0).localizedCaseInsensitiveCompare(name($1)) == .orderedAscending }
    }
    func configurations() throws -> Object {
        let root = try read("models.json")
        if let value = root["providers"] {
            guard let providers = value as? Object else { throw PocketError(String(localized:"Pi’s models.json has an invalid providers object.")) }
            return providers
        }
        return [:]
    }
    func credential(_ id:String) throws -> Object { try read("auth.json")[id] as? Object ?? [:] }
    func custom(_ id:String) throws -> Object? { try configurations()[id] as? Object }
    func savedFields(for preset:ProviderPreset) throws -> Set<String> {
        let record = try credential(preset.id)
        guard record["type"] as? String == "api_key" else { return [] }
        let env = record["env"] as? [String:String] ?? [:]
        return Set(preset.fields.compactMap { field in
            let value = field.key == "key" ? record["key"] as? String : env[field.key]
            return (value ?? "").isEmpty ? nil : field.key
        })
    }
    func savePreset(_ preset:ProviderPreset,values:[String:String]) throws {
        try recover()
        var record = try credential(preset.id)
        var env = record["env"] as? [String:String] ?? [:]
        if record["type"] as? String != "api_key" { record = [:]; env = [:] }
        for field in preset.fields {
            let value = values[field.key]?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
            let existing = field.key == "key" ? record["key"] as? String : env[field.key]
            guard !value.isEmpty || !(existing ?? "").isEmpty else { throw PocketError("Enter " + field.label + ".") }
            if !value.isEmpty {
                if field.key == "key" { record["key"] = value } else { env[field.key] = value }
            }
        }
        record["type"] = "api_key"
        if !env.isEmpty { record["env"] = env }
        try change(auth:[preset.id:record],custom:[:])
    }
    func saveEndpoint(_ draft:EndpointDraft,key:String,new:Bool) throws {
        try recover()
        let id = draft.id.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !id.isEmpty, id.range(of:"^[a-zA-Z0-9][a-zA-Z0-9._-]*$",options:.regularExpression) != nil else { throw PocketError(String(localized:"Use letters, numbers, dots, hyphens or underscores for the provider ID.")) }
        let key = key.trimmingCharacters(in:.whitespacesAndNewlines)
        let existing = try credential(id)
        if new, try configured().contains(id) || presets.contains(where:{ $0.id == id }) { throw PocketError(String(localized:"This provider ID already exists.")) }
        var address = draft.baseURL.trimmingCharacters(in:.whitespacesAndNewlines)
        if draft.api == "anthropic-messages", let trimmed = EndpointDraft.withoutVersionSuffix(address) { address = trimmed }
        guard let url = URL(string:address), ["http","https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { throw PocketError(String(localized:"Enter a complete HTTP or HTTPS base URL.")) }
        let ids = draft.modelIDs
        guard !ids.isEmpty, Set(ids).count == ids.count else { throw PocketError(String(localized:"Enter one unique model ID per line.")) }
        var provider = try custom(id) ?? [:]
        if let raw = provider["baseUrl"] as? String, let previous = URL(string:raw),
           previous.scheme != url.scheme || previous.host != url.host || previous.port != url.port,
           (!existing.isEmpty || provider["apiKey"] as? String != nil && provider["apiKey"] as? String != "local"), key.isEmpty {
            throw PocketError(String(localized:"Enter a new key for the changed server address."))
        }
        let old = provider["models"] as? [Object] ?? []
        provider["models"] = ids.map { id -> Object in
            var entry = old.first(where:{ $0["id"] as? String == id }) ?? ["id":id]
            var input = entry["input"] as? [String] ?? ["text"]
            if draft.visionModels.contains(id) && !input.contains("image") { input.append("image"); entry["input"] = input }
            if !draft.visionModels.contains(id) && input.contains("image") {
                input.removeAll { $0 == "image" }; entry["input"] = input.isEmpty ? ["text"] : input
            }
            return entry
        }
        provider["baseUrl"] = url.absoluteString
        provider["api"] = draft.api
        let displayName = draft.name.trimmingCharacters(in:.whitespacesAndNewlines)
        if displayName.isEmpty { provider.removeValue(forKey:"name") } else { provider["name"] = displayName }
        var auth: Object = [:]
        if !key.isEmpty {
            auth[id] = ["type":"api_key","key":key]
            provider.removeValue(forKey:"apiKey")
            if draft.api.hasPrefix("openai") { provider["authHeader"] = true }
        } else if existing.isEmpty && provider["apiKey"] == nil { provider["apiKey"] = "local" }
        if provider["authHeader"] == nil && draft.api.hasPrefix("openai") { provider["authHeader"] = !existing.isEmpty }
        try change(auth:auth,custom:[id:provider])
    }
    func addModel(_ model:String,provider:String) throws {
        let id = model.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !id.isEmpty else { throw PocketError(String(localized:"Enter a model ID.")) }
        try addModels([id],provider:provider)
    }
    /// Adds model IDs a provider doesn't list yet, in one change.
    func addModels(_ ids:[String],provider:String) throws {
        try recover()
        var config = try custom(provider) ?? [:]
        var models = config["models"] as? [Object] ?? []
        var known = Set(models.compactMap { $0["id"] as? String })
        let additions = ids.filter { !$0.isEmpty && known.insert($0).inserted }
        guard !additions.isEmpty else { return }
        models += additions.map { id -> Object in ["id":id] }
        config["models"] = models
        try change(auth:[:],custom:[provider:config])
    }
    /// Model IDs added to a built-in provider, which Pi lists alongside the provider's own models.
    func addedModels(_ provider:String) throws -> [String] {
        let entries = try custom(provider)?["models"] as? [Object] ?? []
        return entries.compactMap { $0["id"] as? String }
    }
    /// Removes an added model ID. A built-in provider's entry goes once nothing else is set in it, since
    /// Pi rejects an entry with no models and no other settings.
    func removeModel(_ model:String,provider:String) throws {
        try recover()
        guard var config = try custom(provider) else { return }
        let models = (config["models"] as? [Object] ?? []).filter { $0["id"] as? String != model }
        if models.isEmpty { config.removeValue(forKey:"models") } else { config["models"] = models }
        let empty = config.keys.allSatisfy { $0 == "name" }
        var update:Object = [:]
        if empty && presets.contains(where:{ $0.id == provider }) { update[provider] = NSNull() } else { update[provider] = config }
        try change(auth:[:],custom:update)
    }
    func remove(_ id:String) throws { try recover(); try change(auth:[id:NSNull()],custom:[id:NSNull()]) }
    @discardableResult func importProviders(_ data:Data) throws -> String {
        try recover()
        guard let root = try JSONSerialization.jsonObject(with:data) as? Object,
              let values = root["providers"] as? Object, !values.isEmpty, values.values.allSatisfy({ $0 is Object }) else {
            throw PocketError(String(localized:"Choose a Pi models.json file with provider definitions."))
        }
        var updates:Object = [:]
        let current = try configurations()
        for (id,value) in values {
            guard let incoming = value as? Object else { continue }
            let previous = current[id] as? Object ?? [:]
            var merged = previous.merging(incoming) { _,new in new }
            if let raw = incoming["models"] {
                guard let entries = raw as? [Object] else { throw PocketError(String(localized:"The imported models must be a list of model definitions.")) }
                let older = previous["models"] as? [Object] ?? []
                var seen = Set<String>()
                var result = [Object]()
                for model in entries {
                    guard let modelID = model["id"] as? String, !modelID.isEmpty, seen.insert(modelID).inserted else { throw PocketError(String(localized:"Each imported model needs a unique ID.")) }
                    let old = older.first { $0["id"] as? String == modelID } ?? [:]
                    result.append(old.merging(model) { _,new in new })
                }
                merged["models"] = result + older.filter { !seen.contains($0["id"] as? String ?? "") }
            }
            updates[id] = merged
        }
        try change(auth:[:],custom:updates)
        let count = values.values.reduce(0) { $0 + ((($1 as? Object)?["models"] as? [Object])?.count ?? 0) }
        return "Imported " + values.count.formatted() + (values.count == 1 ? " provider, " : " providers, ") + count.formatted() + (count == 1 ? " model." : " models.")
    }
    // Replay only the affected providers if iOS terminates between the two atomic writes.
    private func change(auth:Object,custom:Object) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        _ = try read("auth.json"); _ = try configurations()
        try write(["auth":auth,"models":custom],"provider-change.json")
        try recover()
    }
    func recover() throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        _ = try read("auth.json")
        let journal = state.appendingPathComponent("provider-change.json")
        guard FileManager.default.fileExists(atPath:journal.path) else { return }
        let patch = try read("provider-change.json")
        guard let auth = patch["auth"] as? Object, let models = patch["models"] as? Object else { throw PocketError(String(localized:"The pending provider change could not be read.")) }
        if !auth.isEmpty { try write(merge(try read("auth.json"),auth),"auth.json") }
        if !models.isEmpty {
            var root = try read("models.json")
            root["providers"] = merge(try configurations(),models)
            try write(root,"models.json")
        }
        try FileManager.default.removeItem(at:journal)
    }
    private func merge(_ base:Object,_ changes:Object) -> Object {
        var value = base
        for (id,item) in changes { if item is NSNull { value.removeValue(forKey:id) } else { value[id] = item } }
        return value
    }
}
