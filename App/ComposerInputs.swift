import Foundation
import ImageIO
import UniformTypeIdentifiers
import UIKit

struct PiCommand: Identifiable {
    var id: String { name }
    let name: String
    let detail: String
    init?(_ data: [String:Any]) {
        guard let name = data["name"] as? String else { return nil }
        self.name = name; detail = data["description"] as? String ?? ""
    }
}

enum ComposerInputs {
    static func photo(_ provider:NSItemProvider,maxDimension:Int,maxBytes:Int) async throws -> Data {
        guard let type = provider.registeredTypeIdentifiers.first(where:{ UTType($0)?.conforms(to:.image) == true }) else { throw PocketError("Choose a photo or screenshot.") }
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier:type) { url,error in
                do {
                    if let error { throw error }
                    guard let url, let src = CGImageSourceCreateWithURL(url as CFURL,nil) else { throw PocketError("This photo could not be opened.") }
                    continuation.resume(returning:try encode(src,maxDimension:maxDimension,maxBytes:maxBytes))
                } catch { continuation.resume(throwing:error) }
            }
        }
    }
    private static func encode(_ src:CGImageSource,maxDimension:Int,maxBytes:Int) throws -> Data {
        var side = maxDimension
        while side >= 1 {
            let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:side,
                kCGImageSourceShouldCacheImmediately:true]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(src,0,options as CFDictionary),
                  let data = UIImage(cgImage:thumb).jpegData(compressionQuality:0.82) else { throw PocketError("This photo could not be resized.") }
            if ((data.count+2)/3)*4 <= maxBytes { return data }
            side = Int(Double(side)*0.7)
        }
        throw PocketError("The selected photo exceeds this model’s image limit.")
    }

    static func importFile(_ file: URL) throws -> String {
        let reading = file.startAccessingSecurityScopedResource()
        defer { if reading { file.stopAccessingSecurityScopedResource() } }
        let relative = "Attachments/" + UUID().uuidString + "/" + file.lastPathComponent
        let target = Workspace().documents.appendingPathComponent(relative)
        let fm = FileManager.default
        try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt:file, options:[], error:&coordinationError) { resolved in
            do { try fm.copyItem(at:resolved,to:target) } catch { copyError = error }
        }
        if let error = coordinationError ?? (copyError as NSError?) {
            try? fm.removeItem(at:target.deletingLastPathComponent())
            throw error
        }
        return "/workspace/" + relative
    }
}
