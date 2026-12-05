import Foundation
import FoundationModels

@available(iOS 26.0, *)
@Generable
struct DeviceReply {
    @Guide(description: "A reply for the user, or an empty string when calling a tool.")
    var text: String
    @Guide(description: "Exact Pi tool name, or an empty string for a final reply.")
    var tool: String
    @Guide(description: "JSON object string containing the arguments required by the chosen tool.")
    var arguments: String
}

enum LocalModel {
    static func respond(_ request: Data) async -> [String: String] {
        guard #available(iOS 26, *) else { return ["error": "Apple Foundation Models requires iOS or iPadOS 26. Choose an API model in Models."] }
        do {
            switch SystemLanguageModel.default.availability {
            case .available: break
            case .unavailable(.appleIntelligenceNotEnabled): throw PocketError("Turn on Apple Intelligence in Settings or choose an API model.")
            case .unavailable(.modelNotReady): throw PocketError("The on-device model is still preparing. Try again later.")
            default: throw PocketError("Apple’s on-device model is unavailable here. Choose an API model in Models.")
            }
            guard let json = try JSONSerialization.jsonObject(with: request) as? [String: Any],
                  let rows = json["rows"] as? [[String: String]], let tools = json["tools"] as? [[String: Any]] else {
                throw PocketError("Pi sent an unreadable model request.")
            }
            let schemas = tools.compactMap { t -> [String: Any]? in
                guard let name = t["name"], let schema = t["parameters"] else { return nil }
                return ["name":name, "parameters":schema]
            }
            let schemaText = String(decoding: try JSONSerialization.data(withJSONObject: schemas), as: UTF8.self)
            let prompt = json["instructions"] as? String ?? ""
            let turns = rows.map { ($0["role"] ?? "") + " " + ($0["body"] ?? "") }.joined(separator:"\n")
            let instructions = prompt + "\nUse these Pi tools when needed. Provide the exact tool name and arguments as JSON.\n" + schemaText
            let session = LanguageModelSession(instructions: instructions)
            let reply = try await session.respond(to: turns, generating: DeviceReply.self).content
            return ["text":reply.text, "tool":reply.tool, "arguments":reply.arguments]
        } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
            return ["error":"Prompt is too long for the on-device model. Compact the Pi session or start a new one."]
        } catch { return ["error":error.localizedDescription] }
    }
}
