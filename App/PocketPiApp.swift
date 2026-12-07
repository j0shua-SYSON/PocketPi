import SwiftUI

@main
struct PocketPiApp: App {
    @UIApplicationDelegateAdaptor(PocketAppDelegate.self) private var delegate
    init() {
        _ = BackgroundActivity.shared
        WorkstationBackups.shared.registerBackgroundDelivery()
        NightShift.shared.registerBackgroundTask()
        #if DEBUG && targetEnvironment(simulator)
        FileHandle.standardError.write(Data("PocketPi entered SwiftUI\n".utf8))
        #endif
    }
    var body: some Scene {
        WindowGroup { WorkstationLaunch() }.commands { PocketCommands() }
    }
}
