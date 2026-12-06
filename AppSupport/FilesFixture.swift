import SwiftUI
import UniformTypeIdentifiers

// Separate simulator app so Files hands PocketPi an actual cross-container selection.
@main
struct FilesFixture:App {
    private let folder = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
        .appendingPathComponent("Clipboard project",isDirectory:true)
    var body:some Scene {
        WindowGroup {
            Button("Copy project folder") {
                let provider = NSItemProvider()
                provider.suggestedName = folder.lastPathComponent
                provider.registerFileRepresentation(forTypeIdentifier:UTType.folder.identifier,fileOptions:.openInPlace,visibility:.all) { complete in
                    complete(folder,true,nil)
                    return nil
                }
                UIPasteboard.general.setItemProviders([provider],localOnly:true,expirationDate:nil)
            }
        }
    }
}
