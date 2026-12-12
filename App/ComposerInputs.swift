import Foundation
import ImageIO
import UniformTypeIdentifiers
import UIKit

struct PiCommand: Identifiable {
    var id: String { name }
    let name: String
    let detail: String
    let source: String
    enum Group:CaseIterable {
        case skill,prompt,extensionCommand
        var title:String {
            switch self {
            case .skill:String(localized:"Skills")
            case .prompt:String(localized:"Prompt Templates")
            case .extensionCommand:String(localized:"Extension Commands")
            }
        }
    }
    var group:Group {
        switch source { case "skill":.skill; case "prompt":.prompt; default:.extensionCommand }
    }
    var title: String { name.replacingOccurrences(of: "skill:", with: "").replacingOccurrences(of: "-", with: " ").capitalized }
    init?(_ data: [String:Any]) {
        guard let name = data["name"] as? String else { return nil }
        source = data["source"] as? String ?? "extension"
        self.name = name; detail = data["description"] as? String ?? ""
    }
}

enum ComposerInputs {
    static func prepare(_ document: PickedDocument, folders: [MountedFolder], id: UUID) throws -> DraftAttachment {
        try withExtendedLifetime(document) {
            let url = document.url
            let name = url.lastPathComponent
            // Files already in the workspace or a connected folder stay paths, so Pi works on the original
            // (and can read images with its own tools). ImageIO opens a source for any readable file, so only
            // decodable images from elsewhere take the photo path; text, code and PDFs stay files.
            let reachable = Folders.workspacePath(url,root:Workspace().documents) != nil
                || folders.contains { folder in folder.resolvedURL.flatMap { Folders.workspacePath(url,root:$0) } != nil }
            // Photos often supplies a suggested name without the extension.
            // Inspect the encoded type rather than guessing from the staged URL.
            if !reachable, let src = CGImageSourceCreateWithURL(url as CFURL,nil),
               let identifier = CGImageSourceGetType(src), let format = UTType(identifier as String),
               format.conforms(to:.image), !format.conforms(to:.pdf), CGImageSourceGetCount(src) > 0 {
                let data = try encode(src, maxDimension: 1600, maxBytes: 4_000_000)
                let item = DraftAttachment(id: id, name: name, path: nil)
                try FileManager.default.createDirectory(at: DraftAttachment.media, withIntermediateDirectories: true)
                try data.write(to: item.photoURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                return item
            }
            let path = try importFile(url, folders: folders, id: id)
            return DraftAttachment(id: id, name: name, path: path)
        }
    }

    static func images(for attachments: [DraftAttachment], model: ModelChoice) throws -> [Data] {
        try attachments.filter(\.isPhoto).map { item in
            guard model.acceptsImages, let src = CGImageSourceCreateWithURL(item.photoURL as CFURL, nil) else {
                throw PocketError(String(localized:"Choose a model with image input or remove the unavailable photo."))
            }
            return try autoreleasepool { try encode(src, maxDimension: model.photoSide, maxBytes: model.photoBytes) }
        }
    }
    private static func encode(_ src:CGImageSource,maxDimension:Int,maxBytes:Int) throws -> Data {
        var side = maxDimension
        while side >= 1 {
            let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:side,
                kCGImageSourceShouldCacheImmediately:true]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(src,0,options as CFDictionary),
                  let data = UIImage(cgImage:thumb).jpegData(compressionQuality:0.82) else { throw PocketError(String(localized:"This photo could not be resized.")) }
            if ((data.count+2)/3)*4 <= maxBytes { return data }
            side = Int(Double(side)*0.7)
        }
        throw PocketError(String(localized:"The selected photo exceeds this model’s image limit."))
    }

    static func importFile(_ file: URL, folders:[MountedFolder] = [], id:UUID = UUID()) throws -> String {
        for folder in folders {
            if let url = folder.resolvedURL, let path = Folders.workspacePath(file,root:url) { return folder.point + "/" + path }
        }
        if let path = Folders.workspacePath(file,root:Workspace().documents) { return "/workspace/" + path }
        let reading = file.startAccessingSecurityScopedResource()
        defer { if reading { file.stopAccessingSecurityScopedResource() } }
        let relative = "Attachments/" + id.uuidString + "/" + file.lastPathComponent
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
        let path = "/workspace/" + relative
        do {
            try fm.createDirectory(at: DraftAttachment.media, withIntermediateDirectories: true)
            try Data(path.utf8).write(to: DraftAttachment(id: id, name: file.lastPathComponent, path: path).receipt, options: .atomic)
        } catch {
            try? fm.removeItem(at: target.deletingLastPathComponent())
            throw error
        }
        return path
    }
}
