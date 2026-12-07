import Foundation
import Security
import WebKit
import CoreSpotlight
import UserNotifications
import BackgroundTasks

/// Settings → Storage → Erase All PocketPi Data. iOS keeps an app's Keychain items after the app is deleted, so
/// provider sign-ins, Secrets, the web search key and the MCP token would come back on a reinstall. This removes
/// them with every file and setting. Files go on the next launch, before anything opens them.
enum EraseAll {
    private static let marker = "pocketpi.eraseAllPending"
    static var pending: Bool { UserDefaults.standard.bool(forKey:marker) }

    /// Removes what can go now, marks the rest for the next launch, and closes PocketPi.
    @MainActor static func begin() async {
        removeKeychainItems()
        await clearWebsiteData()
        try? await CSSearchableIndex.default().deleteAllSearchableItems()
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        BGTaskScheduler.shared.cancelAllTaskRequests()
        UserDefaults.standard.set(true,forKey:marker)
        UserDefaults.standard.synchronize()
        exit(0)
    }

    /// Pi's page and the personal browser keep separate website data: cookies, sign-ins, storage and caches.
    /// The personal store is cleared and then deleted; deleting fails while a page still uses it, so its folder in
    /// Library/WebKit is also moved aside on the next launch.
    @MainActor private static func clearWebsiteData() async {
        let types:Set<String> = WKWebsiteDataStore.allWebsiteDataTypes()
        await WKWebsiteDataStore.default().removeData(ofTypes:types,modifiedSince:.distantPast)
        let identifier:UUID = PocketBrowser.personalStoreID
        await clearStore(identifier,types:types)
        do { try await WKWebsiteDataStore.remove(forIdentifier:identifier) } catch {}
    }
    /// A separate function so the store is released before PocketPi asks WebKit to delete it.
    @MainActor private static func clearStore(_ identifier:UUID,types:Set<String>) async {
        let store = WKWebsiteDataStore(forIdentifier:identifier)
        await store.removeData(ofTypes:types,modifiedSince:.distantPast)
    }

    /// Every Keychain item this app can reach: passwords, keys and certificates.
    static func removeKeychainItems() {
        for kind in [kSecClassGenericPassword,kSecClassInternetPassword,kSecClassKey,kSecClassCertificate,kSecClassIdentity] {
            SecItemDelete([kSecClass as String:kind] as CFDictionary)
        }
    }

    /// Runs first at launch. Moving the folders aside is instant; deleting them (the Linux workstation can be
    /// large) happens in the background so launch isn't held up.
    static func performIfPending() {
        let manager = FileManager.default
        let temporary = manager.temporaryDirectory
        if pending {
            removeKeychainItems()
            let trash = temporary.appendingPathComponent("Erased-" + UUID().uuidString,isDirectory:true)
            try? manager.createDirectory(at:trash,withIntermediateDirectories:true)
            var places = [FileManager.SearchPathDirectory.documentDirectory,.applicationSupportDirectory,.cachesDirectory]
                .compactMap { manager.urls(for:$0,in:.userDomainMask).first }
            if let group = manager.containerURL(forSecurityApplicationGroupIdentifier:ShareInbox.group) { places.append(group) }
            // Website data and cookies live in Library/WebKit and Library/Cookies, outside the folders above.
            if let library = manager.urls(for:.libraryDirectory,in:.userDomainMask).first {
                places.append(library.appendingPathComponent("WebKit",isDirectory:true))
                places.append(library.appendingPathComponent("Cookies",isDirectory:true))
            }
            for place in places {
                for item in (try? manager.contentsOfDirectory(at:place,includingPropertiesForKeys:nil)) ?? [] {
                    if (try? manager.moveItem(at:item,to:trash.appendingPathComponent(UUID().uuidString))) == nil {
                        try? manager.removeItem(at:item)
                    }
                }
            }
            if let domain = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName:domain) }
            UserDefaults(suiteName:ShareInbox.group)?.removePersistentDomain(forName:ShareInbox.group)
            UserDefaults.standard.synchronize()
        }
        // Finish any earlier erase that was interrupted.
        let leftovers = ((try? manager.contentsOfDirectory(at:temporary,includingPropertiesForKeys:nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("Erased-") }
        guard !leftovers.isEmpty else { return }
        DispatchQueue.global(qos:.utility).async {
            for folder in leftovers { try? FileManager.default.removeItem(at:folder) }
        }
    }
}
