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
        // A provider may advertise a folder but only vend a temporary copy.
        // Try that representation before falling back to raw file URLs.
        let attempts = representations.count * 2
        let progress = Progress(totalUnitCount:Int64(attempts + (offersURL ? 1 : 0)))
        func attempt(_ index:Int,previousError:Error?) {
            guard !progress.isCancelled else { completion(.failure(CancellationError())); return }
            if index < attempts {
                let identifier = representations[index / 2]
                func receive(_ url:URL?,_ error:Error?) {
                    do {
                        guard let url else {
                            if let error { throw error }
                            throw PocketError(String(localized:"Files did not supply this item."))
                        }
                        guard !progress.isCancelled else { throw CancellationError() }
                        completion(.success(try stage(url,name:provider.suggestedName,type:type,progress:progress)))
                    } catch { attempt(index+1,previousError:error) }
                }
                let child:Progress
                if index.isMultiple(of:2) {
                    child = provider.loadInPlaceFileRepresentation(forTypeIdentifier:identifier) { url,_,error in receive(url,error) }
                } else {
                    child = provider.loadFileRepresentation(forTypeIdentifier:identifier) { url,error in receive(url,error) }
                }
                progress.addChild(child,withPendingUnitCount:1)
            } else if offersURL {
                let child = provider.loadDataRepresentation(forTypeIdentifier:UTType.fileURL.identifier) { bytes,error in
                    completion(Result {
                        if let error { throw error }
                        guard !progress.isCancelled else { throw CancellationError() }
                        guard let bytes, let url = URL(dataRepresentation:bytes,relativeTo:nil), url.isFileURL else {
                            throw PocketError(String(localized:"Files did not supply a readable file URL."))
                        }
                        return try stage(url,name:nil,type:type,progress:progress)
                    })
                }
                progress.addChild(child,withPendingUnitCount:1)
            } else {
                completion(.failure(previousError ?? PocketError(String(localized:"Copy one file or folder in Files, then paste it here."))))
            }
        }
        attempt(0,previousError:nil)
        return progress
    }

    // A provider can revoke its temporary URL as soon as its callback returns.
    // Finish the coordinated copy before handing the result to SwiftUI.
    static func stage(_ source:URL,name:String?,type:UTType,progress:Progress? = nil) throws -> PickedDocument {
        let fm = FileManager.default
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let filename = (name.flatMap { $0.isEmpty ? nil : $0 } ?? source.lastPathComponent) as NSString
        let leaf = filename.lastPathComponent
        guard !["",".","..","/"].contains(leaf) else { throw PocketError(String(localized:"Files returned an invalid name.")) }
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
                        throw PocketError(String(localized:"Choose a JSON file to import models."))
                    }
                    try copy(url,to:local,folder:values.isDirectory == true,progress:progress)
                }
            }
            if let coordination { throw coordination }
            guard let result else { throw PocketError(String(localized:"Files did not grant access to the item.")) }
            try result.get()
            return PickedDocument(local,temporaryDirectory:staging)
        } catch {
            try? fm.removeItem(at:staging)
            throw error
        }
    }

    private static func copy(_ source:URL,to destination:URL,folder:Bool,progress parent:Progress?) throws {
        let fm = FileManager.default
        let progress = Progress(totalUnitCount:1)
        if let parent { parent.totalUnitCount += 100; parent.addChild(progress,withPendingUnitCount:100) }
        func check() throws { if parent?.isCancelled == true || progress.isCancelled { throw CancellationError() } }
        struct Entry { let from:URL; let to:URL; let directory:Bool }
        var entries:[Entry] = [], bytes:Int64 = 0
        func add(_ url:URL,_ target:URL) throws {
            try check()
            let info = try url.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey,.fileSizeKey])
            guard info.isSymbolicLink != true,info.isRegularFile == true || info.isDirectory == true else { throw PocketError(String(localized:"This item contains a link or a special file that can’t be imported.")) }
            entries.append(Entry(from:url,to:target,directory:info.isDirectory == true))
            if info.isRegularFile == true { bytes += Int64(info.fileSize ?? 0) }
        }
        try add(source,destination)
        if folder {
            var failure:Error?
            let walk = fm.enumerator(at:source,includingPropertiesForKeys:[.fileSizeKey,.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey],errorHandler:{ _,error in failure = error; return false })
            guard let walk else { throw CocoaError(.fileReadUnknown) }
            while let url = walk.nextObject() as? URL {
                let path = String(url.path.dropFirst(source.path.count+1))
                try add(url,destination.appendingPathComponent(path))
            }
            if let failure { throw failure }
        }
        progress.totalUnitCount = max(1,bytes)
        if let capacity = try destination.deletingLastPathComponent().resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, bytes > capacity { throw PocketError(String(localized:"Free some storage on this device before importing this item.")) }
        for entry in entries {
            try check()
            if entry.directory { try fm.createDirectory(at:entry.to,withIntermediateDirectories:false); continue }
            guard fm.createFile(atPath:entry.to.path,contents:nil) else { throw PocketError(String(localized:"Couldn’t create a copy in PocketPi.")) }
            let input = try FileHandle(forReadingFrom:entry.from), output = try FileHandle(forWritingTo:entry.to)
            defer { try? input.close(); try? output.close() }
            while let chunk = try input.read(upToCount:262144), !chunk.isEmpty {
                try check(); try output.write(contentsOf:chunk); progress.completedUnitCount += Int64(chunk.count)
            }
        }
        try check()
        progress.completedUnitCount = progress.totalUnitCount
    }

    static func installFolder(_ document:PickedDocument,in workspace:URL) throws -> PickedDocument {
        let leaf = document.url.lastPathComponent
        guard !leaf.isEmpty, leaf != ".", leaf != ".." else { throw CocoaError(.fileReadInvalidFileName) }
        var suffix = leaf.lowercased() == "attachments" ? 2 : 1
        while true {
            let target = workspace.appendingPathComponent(suffix == 1 ? leaf : "\(leaf) \(suffix)",isDirectory:true)
            do { try FileManager.default.moveItem(at:document.url,to:target) }
            catch let error as CocoaError where error.code == .fileWriteFileExists { suffix += 1; continue }
            return PickedDocument(target)
        }
    }
}
