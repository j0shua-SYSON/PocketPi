import AppIntents
import CoreSpotlight
import UIKit
import SwiftUI
import UniformTypeIdentifiers
import Observation

@MainActor @Observable final class AppRoutes {
    /// `draft` puts text in the composer for the person to finish (Ask Pi About This, Ask Pi to Commit).
    enum Action { case newChat, ask(String), conversation(String), canvas, draft(String) }
    static let shared = AppRoutes()
    private(set) var pending:[Action] = []
    var pendingCount:Int { pending.count }
    func append(_ action:Action) { pending.append(action) }
    func take() -> Action? { pending.isEmpty ? nil : pending.removeFirst() }
}

struct ChatEntity:AppEntity {
    static var typeDisplayRepresentation:TypeDisplayRepresentation = "Chat"
    static var defaultQuery = ChatQuery()
    let id:String
    let name:String
    var displayRepresentation:DisplayRepresentation { DisplayRepresentation(title:"\(name)") }
}
struct ChatQuery:EntityStringQuery {
    private func all() async -> [ChatEntity] {
        await Task.detached(priority:.utility) {
            let names = UserDefaults.standard.dictionary(forKey:"sessionTitles") as? [String:String] ?? [:]
            return SessionIndex().sessions(in:Workspace().state.appendingPathComponent("sessions"),cwd:nil).map { ChatEntity(id:$0.id,name:names[$0.id] ?? $0.name) }
        }.value
    }
    func entities(for identifiers:[String]) async throws -> [ChatEntity] { await all().filter { identifiers.contains($0.id) } }
    func entities(matching string:String) async throws -> [ChatEntity] { await all().filter { $0.name.localizedStandardContains(string) } }
    func suggestedEntities() async throws -> [ChatEntity] { Array((await all()).prefix(15)) }
}
struct AskPiIntent:AppIntent {
    static var title:LocalizedStringResource = "Ask Pi"
    static var openAppWhenRun = true
    @Parameter(title:"Message") var message:String
    @MainActor func perform() async throws -> some IntentResult { AppRoutes.shared.append(.ask(message)); return .result() }
}
struct NewChatIntent:AppIntent {
    static var title:LocalizedStringResource = "New Chat"
    static var openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { AppRoutes.shared.append(.newChat); return .result() }
}
struct OpenCanvasIntent:AppIntent {
    static var title:LocalizedStringResource = "Open Canvas"
    static var openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { AppRoutes.shared.append(.canvas); return .result() }
}
struct OpenChatIntent:AppIntent {
    static var title:LocalizedStringResource = "Open chat"
    static var openAppWhenRun = true
    @Parameter(title:"Chat") var conversation:ChatEntity
    @MainActor func perform() async throws -> some IntentResult { AppRoutes.shared.append(.conversation(conversation.id)); return .result() }
}
struct PocketShortcuts:AppShortcutsProvider {
    static var appShortcuts:[AppShortcut] {
        AppShortcut(intent:AskPiIntent(),phrases:["Ask \(.applicationName)"],shortTitle:"Ask Pi",systemImageName:"text.bubble")
        AppShortcut(intent:NewChatIntent(),phrases:["Start a new chat in \(.applicationName)"],shortTitle:"New chat",systemImageName:"square.and.pencil")
        AppShortcut(intent:OpenChatIntent(),phrases:["Open a chat in \(.applicationName)"],shortTitle:"Open chat",systemImageName:"bubble.left.and.text.bubble.right")
        AppShortcut(intent:OpenCanvasIntent(),phrases:["Open the canvas in \(.applicationName)","Show my \(.applicationName) canvas"],shortTitle:"Open canvas",systemImageName:"rectangle.on.rectangle")
    }
}

enum ChatSpotlight {
    static func update(_ sessions:[SavedSession]) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let index = CSSearchableIndex.default()
        let items = sessions.map { session in
            let fields = CSSearchableItemAttributeSet(contentType:.text)
            fields.title = session.name
            fields.contentModificationDate = session.date
            fields.contentDescription = "PocketPi chat"
            return CSSearchableItem(uniqueIdentifier:session.id,domainIdentifier:"conversations",attributeSet:fields)
        }
        index.indexSearchableItems(items,completionHandler:nil)
    }
    static func remove(_ id:String) { CSSearchableIndex.default().deleteSearchableItems(withIdentifiers:[id],completionHandler:nil) }
}

final class PocketAppDelegate:NSObject,UIApplicationDelegate {
    func application(_ application:UIApplication,configurationForConnecting connectingSceneSession:UISceneSession,options:UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name:nil,sessionRole:connectingSceneSession.role)
        config.delegateClass = PocketSceneDelegate.self
        return config
    }
}
final class PocketSceneDelegate:NSObject,UIWindowSceneDelegate {
    func scene(_ scene:UIScene,willConnectTo session:UISceneSession,options:UIScene.ConnectionOptions) {
        if options.shortcutItem?.type == "com.j0shua.PocketPi.newChat" { AppRoutes.shared.append(.newChat) }
    }
    func windowScene(_ windowScene:UIWindowScene,performActionFor shortcutItem:UIApplicationShortcutItem,completionHandler:@escaping (Bool) -> Void) {
        guard shortcutItem.type == "com.j0shua.PocketPi.newChat" else { completionHandler(false); return }
        AppRoutes.shared.append(.newChat); completionHandler(true)
    }
}


struct SceneActions {
    let newChat:(() -> Void)?
    let settings:() -> Void
    let focus:() -> Void
    let stop:(() -> Void)?
    let tab:(Destination) -> Void
    let palette:() -> Void
}
private struct PocketSceneKey:FocusedValueKey { typealias Value = SceneActions }
extension FocusedValues {
    var pocketActions:SceneActions? {
        get { self[PocketSceneKey.self] }
        set { self[PocketSceneKey.self] = newValue }
    }
}
struct PocketCommands:Commands {
    @FocusedValue(\.pocketActions) private var actions
    var body:some Commands {
        CommandGroup(replacing:.newItem) {
            Button("New Chat") { actions?.newChat?() }.keyboardShortcut("n").disabled(actions?.newChat == nil)
        }
        CommandGroup(replacing:.appSettings) {
            Button("Settings…") { actions?.settings() }.keyboardShortcut(",").disabled(actions == nil)
        }
        CommandMenu("PocketPi") {
            Button("Go To…") { actions?.palette() }.keyboardShortcut("k").disabled(actions == nil)
            Button("Focus Composer") { actions?.focus() }.keyboardShortcut("i")
            // Command-period, not a bare Escape: a global Escape stole the key from vim in Terminal and from search fields.
            Button("Stop Task") { actions?.stop?() }.keyboardShortcut(".",modifiers:.command).disabled(actions?.stop == nil)
            Divider()
            ForEach(Array(Destination.allCases.enumerated()),id:\.offset) { index,item in
                Button(String(localized:item.title)) { actions?.tab(item) }.keyboardShortcut(KeyEquivalent(Character(String(index+1))),modifiers:.command)
            }
        }
    }
}
