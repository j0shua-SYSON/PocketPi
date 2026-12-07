import SwiftUI

@main
struct PocketPiApp: App {
    @UIApplicationDelegateAdaptor(PocketAppDelegate.self) private var delegate
    @State private var notebook = Notebook()
    init() {
        #if DEBUG && targetEnvironment(simulator)
        FileHandle.standardError.write(Data("PocketPi entered SwiftUI\n".utf8))
        #endif
    }
    var body: some Scene {
        WindowGroup { PocketView().environment(notebook) }.commands { PocketCommands() }
    }
}
