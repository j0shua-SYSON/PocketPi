import SwiftUI
import UserNotifications

@main
struct PocketPiApp: App {
    @UIApplicationDelegateAdaptor(PocketAppDelegate.self) private var delegate
    init() {
        // Before anything reads settings or files: finish an Erase All PocketPi Data.
        EraseAll.performIfPending()
        guard !EraseAll.pending else { return }
        _ = BackgroundActivity.shared
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        WorkstationBackups.shared.registerBackgroundDelivery()
        NightShift.shared.registerBackgroundTask()
        #if DEBUG && targetEnvironment(simulator)
        FileHandle.standardError.write(Data("PocketPi entered SwiftUI\n".utf8))
        #endif
    }
    var body: some Scene {
        WindowGroup {
            if EraseAll.pending {
                ContentUnavailableView("Erase incomplete",systemImage:"lock",description:Text("Unlock this device and reopen PocketPi to finish erasing its data."))
            } else { WorkstationLaunch() }
        }.commands { PocketCommands() }
    }
}
