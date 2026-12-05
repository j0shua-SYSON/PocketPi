import SwiftUI

@main
struct PocketPiApp: App {
    @StateObject private var notebook = Notebook()
    var body: some Scene {
        WindowGroup { PocketView().environmentObject(notebook) }
    }
}
