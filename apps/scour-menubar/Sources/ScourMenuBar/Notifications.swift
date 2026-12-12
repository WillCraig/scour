import Foundation
import UserNotifications

/// At most one notification per completed clean (S5). Abstracted so
/// tests can count posts with a fake instead of touching Notification
/// Center.
protocol CleanNotifier: Sendable {
    func notifyCleanCompleted(freedBytes: UInt64) async
}

/// Real notifier: asks for authorization lazily at the first completed
/// clean (never at launch), then posts exactly one notification per
/// completed clean. Denied permission simply means no banner; the
/// audit log remains the record.
final class UserNotificationCleanNotifier: CleanNotifier, @unchecked Sendable {
    func notifyCleanCompleted(freedBytes: UInt64) async {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        guard granted else { return }
        let content = UNMutableNotificationContent()
        content.title = "Scour clean complete"
        content.body = "Freed \(ScourFormat.bytes(freedBytes))."
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "scour-clean-completed-\(UUID().uuidString)",
            content: content,
            trigger: nil)
        try? await center.add(request)
    }
}
