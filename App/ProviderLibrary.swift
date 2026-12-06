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
}

struct EndpointDraft {
    var id: String
    var baseURL: String
    var api: String
    var models: String
    var visionModels = Set<String>()
    var name = ""
    var modelIDs:[String] { models.split(whereSeparator:{ $0.isWhitespace || $0 == "," }).map(String.init) }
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
    init(state:URL) {
        self.state = state
        presets = Bundle.main.url(forResource:"ProviderPresets",withExtension:"json")
            .flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode([ProviderPreset].self,from:$0) } ?? []
    }
    func name(_ id:String) -> String { importedNames[id] ?? presets.first { $0.id == id }?.name ?? id }
    private func read(_ name:String) throws -> Object {
        let url = state.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath:url.path) else { return [:] }
        guard let object = try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? Object else {
            throw PocketError("Pi could not read " + name + ".")
        }
        return object
    }
    private func write(_ value:Object,_ name:String) throws {
        try FileManager.default.createDirectory(at:state,withIntermediateDirectories:true)
        try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys]).write(to:state.appendingPathComponent(name),options:[.atomic,.completeFileProtection])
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
            guard let providers = value as? Object else { throw PocketError("Pi’s models.json has an invalid providers object.") }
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
        guard !id.isEmpty, id.range(of:"^[a-zA-Z0-9][a-zA-Z0-9._-]*$",options:.regularExpression) != nil else { throw PocketError("Use letters, numbers, dots, hyphens or underscores for the provider ID.") }
        let existing = try credential(id)
        if new, try configured().contains(id) || presets.contains(where:{ $0.id == id }) { throw PocketError("This provider ID already exists.") }
        guard let url = URL(string:draft.baseURL.trimmingCharacters(in:.whitespacesAndNewlines)), ["http","https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { throw PocketError("Enter a complete HTTP or HTTPS base URL.") }
        let ids = draft.modelIDs
        guard !ids.isEmpty, Set(ids).count == ids.count else { throw PocketError("Enter one unique model ID per line.") }
        var provider = try custom(id) ?? [:]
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
    func remove(_ id:String) throws { try recover(); try change(auth:[id:NSNull()],custom:[id:NSNull()]) }
    func importProviders(_ data:Data) throws {
        try recover()
        guard let root = try JSONSerialization.jsonObject(with:data) as? Object,
              let values = root["providers"] as? Object, !values.isEmpty, values.values.allSatisfy({ $0 is Object }) else {
            throw PocketError("Choose a Pi models.json file with provider definitions.")
        }
        var updates:Object = [:]
        let current = try configurations()
        for (id,value) in values {
            guard let incoming = value as? Object else { continue }
            let previous = current[id] as? Object ?? [:]
            var merged = previous.merging(incoming) { _,new in new }
            if let raw = incoming["models"] {
                guard let entries = raw as? [Object] else { throw PocketError("The imported models must be a list of model definitions.") }
                let older = previous["models"] as? [Object] ?? []
                var seen = Set<String>()
                var result = [Object]()
                for model in entries {
                    guard let modelID = model["id"] as? String, !modelID.isEmpty, seen.insert(modelID).inserted else { throw PocketError("Each imported model needs a unique ID.") }
                    let old = older.first { $0["id"] as? String == modelID } ?? [:]
                    result.append(old.merging(model) { _,new in new })
                }
                merged["models"] = result + older.filter { !seen.contains($0["id"] as? String ?? "") }
            }
            updates[id] = merged
        }
        try change(auth:[:],custom:updates)
    }
    // Replay only the affected providers if iOS terminates between the two atomic writes.
    private func change(auth:Object,custom:Object) throws {
        _ = try read("auth.json"); _ = try configurations()
        try write(["auth":auth,"models":custom],"provider-change.json")
        try recover()
    }
    func recover() throws {
        let journal = state.appendingPathComponent("provider-change.json")
        guard FileManager.default.fileExists(atPath:journal.path) else { return }
        let patch = try read("provider-change.json")
        guard let auth = patch["auth"] as? Object, let models = patch["models"] as? Object else { throw PocketError("The pending provider change could not be read.") }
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
