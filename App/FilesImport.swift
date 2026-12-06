import Foundation
import UniformTypeIdentifiers

final class PickedDocument {
    let url:URL
    private let scoped:Bool
    private let temporaryDirectory:URL?
    init(_ url:URL,inPlace:Bool = false,temporaryDirectory:URL? = nil) {
        self.url = url
        self.temporaryDirectory = temporaryDirectory
        scoped = inPlace && url.startAccessingSecurityScopedResource()
    }
    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
        if let temporaryDirectory { try? FileManager.default.removeItem(at:temporaryDirectory) }
    }
}

enum FilesImport {
    static func copy(_ provider:NSItemProvider,type:UTType,workspace:URL) async throws -> PickedDocument {
        let representation = provider.registeredTypeIdentifiers.first { identifier in
            guard let offered = UTType(identifier) else { return false }
            return !offered.conforms(to:.url) && offered.conforms(to:type)
        }
        if let representation {
            return try await withCheckedThrowingContinuation { continuation in
                provider.loadInPlaceFileRepresentation(forTypeIdentifier:representation) { url,_,error in
                    continuation.resume(with:Result {
                        if let error { throw error }
                        guard let url else { throw PocketError("Files did not supply this item.") }
                        return try stage(url,name:provider.suggestedName,type:type,workspace:workspace)
                    })
                }
            }
        }
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else {
            throw PocketError("Copy one file or folder in Files, then paste it here.")
        }
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier:UTType.fileURL.identifier,options:nil) { item,error in
                continuation.resume(with:Result {
                    if let error { throw error }
                    let url:URL?
                    if let location = item as? URL { url = location }
                    else if let bytes = item as? Data { url = URL(dataRepresentation:bytes,relativeTo:nil) }
                    else if let string = item as? String { url = URL(string:string) }
                    else { url = nil }
                    guard let url, url.isFileURL else { throw PocketError("Files did not supply a readable file URL.") }
                    return try stage(url,name:nil,type:type,workspace:workspace)
                })
            }
        }
    }

    // A provider can revoke its temporary URL as soon as its callback returns.
    // Finish the coordinated copy before handing the result to SwiftUI.
    static func stage(_ source:URL,name:String?,type:UTType,workspace:URL) throws -> PickedDocument {
        let fm = FileManager.default
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let filename = (name.flatMap { $0.isEmpty ? nil : $0 } ?? source.lastPathComponent) as NSString
        let leaf = filename.lastPathComponent
        guard !["",".","..","/"].contains(leaf) else { throw PocketError("Files returned an invalid name.") }
        let staging = fm.temporaryDirectory.appendingPathComponent("PocketPi-import-" + UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:staging,withIntermediateDirectories:false)
        let local = staging.appendingPathComponent(leaf)
        do {
            var coordination:NSError?
            var result:Result<Void,Error>?
            NSFileCoordinator().coordinate(readingItemAt:source,options:[],error:&coordination) { url in
                result = Result {
                    let values = try url.resourceValues(forKeys:[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.contentTypeKey])
                    guard values.isSymbolicLink != true,
                          type == .folder ? values.isDirectory == true : values.isRegularFile == true else {
                        throw PocketError(type == .folder ? "Copy a folder in Files first." : "Copy a file in Files first.")
                    }
                    if type == .json && values.contentType?.conforms(to:.json) != true && filename.pathExtension.lowercased() != "json" {
                        throw PocketError("Choose a JSON file to import models.")
                    }
                    try fm.copyItem(at:url,to:local)
                }
            }
            if let coordination { throw coordination }
            guard let result else { throw PocketError("Files did not grant access to the item.") }
            try result.get()
            if type != .folder { return PickedDocument(local,temporaryDirectory:staging) }
            var suffix = 1
            while true {
                let target = workspace.appendingPathComponent(suffix == 1 ? leaf : "\(leaf) \(suffix)",isDirectory:true)
                do { try fm.moveItem(at:local,to:target) }
                catch let error as CocoaError where error.code == .fileWriteFileExists { suffix += 1; continue }
                try? fm.removeItem(at:staging)
                return PickedDocument(target)
            }
        } catch {
            try? fm.removeItem(at:staging)
            throw error
        }
    }
}
