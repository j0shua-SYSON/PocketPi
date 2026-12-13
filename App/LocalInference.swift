import Foundation
import UIKit
import MLX
import MLXLLM
import MLXLMCommon
import Tokenizers

/// Adapt a local tokenizer to MLX without installing a Hub downloader or enabling remote code.
private struct DiskTokenizer:MLXLMCommon.Tokenizer {
    let backend:any Tokenizers.Tokenizer
    var bosToken:String? { backend.bosToken }
    var eosToken:String? { backend.eosToken }
    var unknownToken:String? { backend.unknownToken }
    func encode(text:String,addSpecialTokens:Bool) -> [Int] { backend.encode(text:text,addSpecialTokens:addSpecialTokens) }
    func decode(tokenIds:[Int],skipSpecialTokens:Bool) -> String { backend.decode(tokens:tokenIds,skipSpecialTokens:skipSpecialTokens) }
    func convertTokenToId(_ token:String) -> Int? { backend.convertTokenToId(token) }
    func convertIdToToken(_ id:Int) -> String? { backend.convertIdToToken(id) }
    func applyChatTemplate(messages:[[String:any Sendable]],tools:[[String:any Sendable]]?,
                           additionalContext:[String:any Sendable]?) throws -> [Int] {
        try backend.applyChatTemplate(messages:messages,tools:tools,additionalContext:additionalContext)
    }
}

private struct DiskTokenizerLoader:MLXLMCommon.TokenizerLoader {
    func load(from directory:URL) async throws -> any MLXLMCommon.Tokenizer {
        let backend = try await Tokenizers.AutoTokenizer.from(modelFolder:directory)
        return DiskTokenizer(backend:backend)
    }
}

/// Models and Metal buffers stay in the native process. Pi receives text, structured calls
/// and token counts through the same ephemeral directory as the other native tools.
actor LocalInference {
    static let shared = LocalInference()
    private var loaded:(id:String,model:MLXLMCommon.ModelContainer)?
    private var expiry:Task<Void,Never>?
    private var generating = false

    private func unload() {
        expiry?.cancel()
        expiry = nil
        if loaded != nil {
            loaded = nil
            MLX.Memory.clearCache()
        }
    }

    func release() { if !generating { unload() } }

    private func prepare(_ entry:LocalModel) async throws -> MLXLMCommon.ModelContainer {
        expiry?.cancel()
        if let loaded, loaded.id == entry.id { return loaded.model }
        unload()
        let capacity = await LocalCapacity.current()
        guard capacity.canRun(entry) else {
            throw PocketError(String(localized:"There isn’t enough free memory for this model. Close other work or select a smaller download."))
        }
        MLX.Memory.cacheLimit = 20 * 1024 * 1024
        let model = try await LLMModelFactory.shared.loadContainer(from:entry.directory,using:DiskTokenizerLoader())
        loaded = (entry.id,model)
        return model
    }

    private func checkActive(_ request:URL,deadline:Date) async throws {
        try Task.checkCancellation()
        guard Date() < deadline, FileManager.default.fileExists(atPath:request.path) else { throw CancellationError() }
        guard await MainActor.run(body:{ UIApplication.shared.applicationState == .active }) else {
            throw PocketError(String(localized:"Keep PocketPi open during on-device generation."))
        }
    }

    private static func value(_ raw:Any) throws -> any Sendable {
        switch raw {
        case let text as String: return text
        case let number as NSNumber: return number
        case let array as [Any]: return try array.map(value)
        case let object as [String:Any]: return try object.mapValues(value)
        case is NSNull: return NSNull()
        default: throw PocketError(String(localized:"Invalid model input."))
        }
    }

    func generate(_ data:Data,request:URL,deadline:Date) async throws -> Data {
        guard !generating else { throw PocketError(String(localized:"Another on-device task is busy.")) }
        generating = true
        defer {
            generating = false
            if Task.isCancelled { unload() }
            else {
                expiry = Task { [weak self] in
                    do { try await Task.sleep(for:.seconds(40)) } catch { return }
                    await self?.release()
                }
            }
        }
        try await checkActive(request,deadline:deadline)
        guard let args = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let id = args["id"] as? String, let entry = LocalModel.all.first(where:{ $0.id == id }), entry.installed,
              let chat = args["messages"] as? [[String:Any]], !chat.isEmpty, chat.count <= 2000,
              let definitions = args["tools"] as? [[String:Any]], definitions.count <= 256 else {
            throw PocketError(String(localized:"The on-device model is missing or the request is invalid. Check On-Device Models."))
        }
        let model = try await prepare(entry)
        try await checkActive(request,deadline:deadline)
        let tools:[[String:any Sendable]]? = entry.tools && !definitions.isEmpty ? try definitions.map { try $0.mapValues(Self.value) } : nil
        let messages = try chat.map { try $0.mapValues(Self.value) }
        let input = try await model.prepare(input:UserInput(messages:messages,tools:tools,additionalContext:["enable_thinking":false]))
        let count = input.text.tokens.size
        let limit = min(24576-count,min(2048,max(1,args["maxTokens"] as? Int ?? 2048)))
        guard limit > 0 else { throw PocketError("context_length_exceeded: Compact the conversation or start a new chat.") }
        let capacity = await LocalCapacity.current()
        guard capacity.canRun(entry,tokens:Int64(count+limit),resident:true) else {
            throw PocketError(String(localized:"This conversation needs more memory. Compact it or use a smaller model."))
        }
        try await checkActive(request,deadline:deadline)
        let parameters = GenerateParameters(maxTokens:limit,temperature:0.35,topP:0.9,prefill:.init(stepSize:128))
        let events = try await model.generate(input:input,parameters:parameters,tools:tools)
        let partial = request.deletingPathExtension().appendingPathExtension("partial")
        var text = "", calls:[MLXLMCommon.ToolCall] = []
        var last = Date.distantPast
        var result:GenerateCompletionInfo?
        for await event in events {
            try Task.checkCancellation()
            switch event {
            case .chunk(let delta): text += delta
            case .toolCall(let call):
                guard entry.tools, calls.count < 32 else {
                    throw PocketError(String(localized:"This model returned an unsupported tool request."))
                }
                calls.append(call)
            case .rejectedToolCall:
                throw PocketError(String(localized:"This model returned a tool request Pi couldn’t use. Try another model."))
            case .info(let info): result = info
            default: break
            }
            if Date().timeIntervalSince(last) >= 0.12 {
                try await checkActive(request,deadline:deadline)
                last = Date()
                if !text.isEmpty { try JSONEncoder().encode(["text":text]).write(to:partial,options:.atomic) }
            }
        }
        try await checkActive(request,deadline:deadline)
        guard let result else { throw PocketError(String(localized:"On-device generation was interrupted.")) }
        let truncated:Bool
        switch result.stopReason {
        case .length: truncated = true
        case .stop: truncated = false
        default: throw CancellationError()
        }
        struct Reply:Encodable {
            let done:Bool
            let text:String
            let calls:[MLXLMCommon.ToolCall]
            let input,output:Int
            let length:Bool
        }
        return try JSONEncoder().encode(Reply(done:true,text:text,calls:calls,input:result.promptTokenCount,
                                               output:result.generationTokenCount,length:truncated))
    }
}
