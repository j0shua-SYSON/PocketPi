import Foundation
import UserNotifications

/// Shows PocketPi's notifications while the app is open (such as reminders Pi scheduled) and opens the right
/// chat when a "Pi finished" notification is tapped.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationRouter()

    func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification) async -> UNNotificationPresentationOptions {
        [.banner,.list,.sound]
    }

    func userNotificationCenter(_ center:UNUserNotificationCenter,didReceive response:UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let session = response.notification.request.content.userInfo["session"] as? String else { return }
        await MainActor.run { AppRoutes.shared.append(.conversation(session)) }
    }

    /// Plain text for a notification: Markdown markers and code blocks removed, whitespace collapsed.
    static func preview(_ markdown:String) -> String {
        var text = markdown
        // Code blocks become a short placeholder; the rest keeps its words.
        text = text.replacingOccurrences(of:"```[\\s\\S]*?(```|$)",with:" [code] ",options:.regularExpression)
        text = text.replacingOccurrences(of:"!?\\[([^\\]]*)\\]\\([^)]*\\)",with:"$1",options:.regularExpression)
        text = text.replacingOccurrences(of:"(?m)^\\s{0,3}(#{1,6}|>|[-*+]|\\d+[.)])\\s+",with:"",options:.regularExpression)
        text = text.replacingOccurrences(of:"[*_`~]{1,3}",with:"",options:.regularExpression)
        text = text.replacingOccurrences(of:"\\s+",with:" ",options:.regularExpression)
        return text.trimmingCharacters(in:.whitespacesAndNewlines)
    }
}
