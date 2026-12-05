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
    static func photo(_ bytes: Data) throws -> Data {
        guard let src = CGImageSourceCreateWithData(bytes as CFData,nil) else { throw PocketError("This photo could not be opened.") }
        let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:1600,
            kCGImageSourceShouldCacheImmediately:true]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src,0,options as CFDictionary),
              let data = UIImage(cgImage:thumb).jpegData(compressionQuality:0.82) else { throw PocketError("This photo could not be resized.") }
        return data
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
