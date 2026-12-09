import Foundation
import UserNotifications

/// Tells the user why a secret didn't expand. Messages never contain secret values.
protocol SecretNotifying: AnyObject {
    func notify(_ message: String)
}

/// Posts a user notification. Authorization is requested lazily on the first notification;
/// every failure (denied, unavailable) is ignored silently.
final class SecretNotifier: SecretNotifying, @unchecked Sendable {
    private let lock = NSLock()
    private var authorizationRequested = false

    func notify(_ message: String) {
        let center = UNUserNotificationCenter.current()
        lock.lock()
        let firstTime = !authorizationRequested
        authorizationRequested = true
        lock.unlock()

        if firstTime {
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                if granted { Self.post(message, to: UNUserNotificationCenter.current()) }
            }
        } else {
            Self.post(message, to: center)
        }
    }

    private static func post(_ message: String, to center: UNUserNotificationCenter) {
        let content = UNMutableNotificationContent()
        content.title = "macspanso"
        content.body = message
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        center.add(request) { _ in }
    }
}
