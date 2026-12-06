import SwiftUI
import UniformTypeIdentifiers

// Separate simulator app so Files hands PocketPi an actual cross-container selection.
@main
struct FilesFixture:App {
    private let documents = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
    @State private var guestFile = ""
    var body:some Scene {
        WindowGroup {
            VStack {
                Button("Read guest file") {
                    do {
                        guestFile = try String(contentsOf:documents.appendingPathComponent("guest-proof.txt"),encoding:.utf8)
                            .trimmingCharacters(in:.whitespacesAndNewlines)
                    } catch { guestFile = error.localizedDescription }
                }
                Text(verbatim:guestFile).accessibilityIdentifier("guest-file-content")
                Button("Copy project folder") {
                    let folder = documents.appendingPathComponent("Clipboard project",isDirectory:true)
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
}
