import SwiftUI

@main
struct PocketPiApp: App {
    @StateObject private var notebook = Notebook()
    init() {
        #if DEBUG && targetEnvironment(simulator)
        FileHandle.standardError.write(Data("PocketPi entered SwiftUI\n".utf8))
        #endif
    }
    var body: some Scene {
        WindowGroup { PocketView().environmentObject(notebook) }
    }
}
