import Foundation
import CryptoKit
import Metal
import UIKit
import os

/// The manifest contains only pinned, data-only MLX community snapshots.
struct LocalModel:Decodable,Identifiable,Sendable {
    struct Asset:Decodable,Sendable {
        let file:String
        let bytes:Int64
        let digest:String
    }
    let id,name,architecture,revision:String
    let kv:Int64
    let tools,coding,current:Bool
    let files:[Asset]
    var bytes:Int64 { files.reduce(0) { $0 + $1.bytes } }
    var size:String { ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file) }
    var quantization:String { String(id.split(separator:"-").last ?? "").lowercased().replacingOccurrences(of:"bit",with:"-bit") }
    var title:String { name + " · " + quantization }
    var repository:URL { URL(string:"https://huggingface.co/mlx-community/" + id)! }
    var directory:URL { Self.root.appendingPathComponent(id,isDirectory:true) }
    var manifestEntry:[String:Any] {
        ["id":id,"name":title,"tools":tools,"mergeSystem":architecture.hasPrefix("gemma3")]
    }
    static let provider = "pocketpi-mlx"
    static let root = Workspace().support.appendingPathComponent("LocalModels",isDirectory:true)
    static let all:[LocalModel] = {
        guard let url = Bundle.main.url(forResource:"LocalModels",withExtension:"json"),
              let data = try? Data(contentsOf:url),
              let result = try? JSONDecoder().decode([LocalModel].self,from:data) else { return [] }
        return result
    }()
    var installed:Bool {
        guard (try? String(contentsOf:directory.appendingPathComponent(".verified"),encoding:.utf8)) == revision else { return false }
        return files.allSatisfy { asset in
            let url = directory.appendingPathComponent(asset.file)
            let resource = try? url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
            return resource?.isRegularFile == true && resource?.isSymbolicLink == false && resource?.fileSize == Int(asset.bytes)
        }
    }
}

/// Conservative budgets for simultaneous Linux, WebKit, Metal, tokenizer and KV allocations.
/// Check actual process headroom independently. The same iPad generation can ship with different RAM.
struct LocalCapacity:Sendable {
    static let mb:Int64 = 1_048_576
    let tablet:Bool
    let ram:Int64
    let available:Int64
    let gpu:Int64
    var weightLimit:Int64 {
        guard gpu > 0 else { return 0 }
        let gib = (ram + 512*Self.mb) / (1024*Self.mb)
        let cap:Int64
        switch gib {
        case ..<4: cap = 0
        case 4...5: cap = 720
        case 6...7: cap = 1400
        case 8...9: cap = tablet ? 3150 : 2300
        case 10...13: cap = tablet ? 5700 : 3550
        default: cap = tablet ? 8400 : 4300
        }
        return min(cap*Self.mb,gpu * 3 / 4)
    }
    func fits(_ model:LocalModel) -> Bool { model.bytes <= weightLimit }
    func canRun(_ model:LocalModel,tokens:Int64 = 6144,resident:Bool = false) -> Bool {
        let weights:Int64 = resident ? 0 : model.bytes
        let overhead = max(550*Self.mb,model.bytes/6)
        return fits(model) && available > weights + overhead + model.kv * tokens
            && gpu > model.bytes + model.kv * tokens + 256*Self.mb
    }
    @MainActor static func current() -> Self {
        let ram = Int64(ProcessInfo.processInfo.physicalMemory)
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        var gpu:Int64 = 0
        #if !targetEnvironment(simulator)
        if let metal = MTLCreateSystemDefaultDevice(), metal.supportsFamily(.apple7) {
            let recommended = Int64(metal.recommendedMaxWorkingSetSize)
            gpu = recommended > 0 ? recommended : ram*3/4
        }
        #endif
        return Self(tablet:tablet,ram:ram,available:Int64(os_proc_available_memory()),gpu:gpu)
    }
}

enum LocalModelDownload {
    static func verify(_ url:URL,asset:LocalModel.Asset) throws {
        guard try url.resourceValues(forKeys:[.fileSizeKey]).fileSize == Int(asset.bytes) else {
            throw PocketError(String(localized:"The download was incomplete. Try again."))
        }
        let input = try FileHandle(forReadingFrom:url)
        defer { try? input.close() }
        // The Hub publishes SHA-256 for LFS files and Git blob IDs for small text assets.
        let lfs = asset.digest.count == 64
        var sha = SHA256()
        var git = Insecure.SHA1()
        if !lfs { git.update(data:Data("blob \(asset.bytes)\0".utf8)) }
        while true {
            try Task.checkCancellation()
            guard let data = try autoreleasepool(invoking:{ try input.read(upToCount:1_048_576) }), !data.isEmpty else { break }
            if lfs { sha.update(data:data) } else { git.update(data:data) }
        }
        let bytes = lfs ? Array(sha.finalize()) : Array(git.finalize())
        guard bytes.map({ String(format:"%02x",$0) }).joined() == asset.digest else {
            throw PocketError(String(localized:"The model file didn’t match its published checksum. Download it again."))
        }
    }

    static func install(_ model:LocalModel,progress:@escaping @Sendable (Double) -> Void) async throws {
        let files = FileManager.default
        var root = LocalModel.root
        try files.createDirectory(at:root,withIntermediateDirectories:true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try root.setResourceValues(attributes)
        let space = try root.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey])
        if let free = space.volumeAvailableCapacityForImportantUsage, free < model.bytes + 512*LocalCapacity.mb {
            throw PocketError(String(localized:"Free up space for \(model.size) of model files, plus 512 MB of working space."))
        }
        let stage = root.appendingPathComponent(".download-" + UUID().uuidString,isDirectory:true)
        try files.createDirectory(at:stage,withIntermediateDirectories:false)
        defer { try? files.removeItem(at:stage) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 7200
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration:config)
        defer { session.invalidateAndCancel() }
        var complete:Int64 = 0
        for asset in model.files.sorted(by:{ $0.bytes < $1.bytes }) {
            try Task.checkCancellation()
            let source = model.repository.appendingPathComponent("resolve").appendingPathComponent(model.revision).appendingPathComponent(asset.file)
            let target = stage.appendingPathComponent(asset.file)
            let delegate = Transfer(previous:complete,total:model.bytes,progress:progress)
            let (file,response) = try await session.download(from:source,delegate:delegate)
            defer { try? files.removeItem(at:file) }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.scheme == "https" else {
                throw PocketError(String(localized:"The model host couldn’t provide \(asset.file). Check its model card or try again later."))
            }
            try verify(file,asset:asset)
            try files.moveItem(at:file,to:target)
            complete += asset.bytes
            progress(Double(complete)/Double(model.bytes))
        }
        try Task.checkCancellation()
        try Data(model.revision.utf8).write(to:stage.appendingPathComponent(".verified"),options:.atomic)
        if files.fileExists(atPath:model.directory.path) {
            _ = try files.replaceItemAt(model.directory,withItemAt:stage)
        } else { try files.moveItem(at:stage,to:model.directory) }
    }

    private final class Transfer:NSObject,URLSessionDownloadDelegate {
        let previous,total:Int64
        let progress:@Sendable (Double) -> Void
        private let ticks = Progress(totalUnitCount:500)
        init(previous:Int64,total:Int64,progress:@escaping @Sendable (Double) -> Void) {
            self.previous = previous; self.total = total; self.progress = progress
        }
        func urlSession(_ session:URLSession,downloadTask:URLSessionDownloadTask,didFinishDownloadingTo location:URL) {}
        func urlSession(_ session:URLSession,downloadTask:URLSessionDownloadTask,didWriteData bytesWritten:Int64,totalBytesWritten:Int64,totalBytesExpectedToWrite:Int64) {
            let fraction = min(1,Double(previous+totalBytesWritten)/Double(total))
            let tick = Int64(fraction*500)
            guard tick > ticks.completedUnitCount else { return }
            ticks.completedUnitCount = tick
            progress(fraction)
        }
    }
}
