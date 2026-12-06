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
    static func load(_ provider:NSItemProvider,type:UTType,completion:@escaping (Result<PickedDocument,Error>) -> Void) -> Progress? {
        let representations = provider.registeredTypeIdentifiers.filter { identifier in
            guard let offered = UTType(identifier) else { return false }
            return !offered.conforms(to:.url) && offered.conforms(to:type)
        }
        let offersURL = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        let progress = Progress(totalUnitCount:Int64(representations.count + (offersURL ? 1 : 0)))
        func attempt(_ index:Int,previousError:Error?) {
            guard !progress.isCancelled else { completion(.failure(CancellationError())); return }
            if index < representations.count {
                let child = provider.loadInPlaceFileRepresentation(forTypeIdentifier:representations[index]) { url,_,error in
                    do {
                        if let error { throw error }
                        guard let url else { throw PocketError("Files did not supply this item.") }
                        guard !progress.isCancelled else { throw CancellationError() }
                        completion(.success(try stage(url,name:provider.suggestedName,type:type)))
                    } catch { attempt(index+1,previousError:error) }
                }
                progress.addChild(child,withPendingUnitCount:1)
            } else if offersURL {
                let child = provider.loadDataRepresentation(forTypeIdentifier:UTType.fileURL.identifier) { bytes,error in
                    completion(Result {
                        if let error { throw error }
                        guard !progress.isCancelled else { throw CancellationError() }
                        guard let bytes, let url = URL(dataRepresentation:bytes,relativeTo:nil), url.isFileURL else {
                            throw PocketError("Files did not supply a readable file URL.")
                        }
                        return try stage(url,name:nil,type:type)
                    })
                }
                progress.addChild(child,withPendingUnitCount:1)
            } else {
                completion(.failure(previousError ?? PocketError("Copy one file or folder in Files, then paste it here.")))
            }
        }
        attempt(0,previousError:nil)
        return progress
    }

    // A provider can revoke its temporary URL as soon as its callback returns.
    // Finish the coordinated copy before handing the result to SwiftUI.
    static func stage(_ source:URL,name:String?,type:UTType) throws -> PickedDocument {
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
            return PickedDocument(local,temporaryDirectory:staging)
        } catch {
            try? fm.removeItem(at:staging)
            throw error
        }
    }

    static func installFolder(_ document:PickedDocument,in workspace:URL) throws -> PickedDocument {
        let leaf = document.url.lastPathComponent
        var suffix = 1
        while true {
            let target = workspace.appendingPathComponent(suffix == 1 ? leaf : "\(leaf) \(suffix)",isDirectory:true)
            do { try FileManager.default.moveItem(at:document.url,to:target) }
            catch let error as CocoaError where error.code == .fileWriteFileExists { suffix += 1; continue }
            return PickedDocument(target)
        }
    }
}
