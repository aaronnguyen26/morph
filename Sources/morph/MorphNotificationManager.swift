import Cocoa
import UserNotifications

/// Manages native macOS notifications for background Morph tasks and sign-in handoffs.
///
/// Every `UNUserNotificationCenter.current()` access is strictly guarded against the
/// `xctest` / unbundled test harness (`!MorphEnvironment.isTestingEnvironment &&
/// Bundle.main.bundleIdentifier != nil`) because `UNUserNotificationCenter.current()`
/// throws an uncatchable assertion when called without a bundle identifier.
@MainActor
public final class MorphNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    public static let shared = MorphNotificationManager()

    public static let completionNotificationsEnabledKey = "morph.completionNotificationsEnabled"

    nonisolated private static let userInfoIsSignInKey = "isSignIn"

    /// Whether completion / sign-in notifications are enabled in Morph Settings (defaults to `true`).
    public static var isCompletionNotificationsEnabled: Bool {
        (UserDefaults.standard.object(forKey: completionNotificationsEnabledKey) as? Bool) ?? true
    }

    /// Called when the user clicks a delivered Morph notification.
    /// `isSignIn` is `true` when the notification was for a sign-in handoff.
    public var onNotificationActivated: ((_ isSignIn: Bool) -> Void)?

    private var hasRequestedAuthorization = false

    private static var canUseUserNotifications: Bool {
        !MorphEnvironment.isTestingEnvironment && Bundle.main.bundleIdentifier != nil
    }

    private override init() {
        super.init()
    }

    /// Registers `MorphNotificationManager.shared` as the `UNUserNotificationCenter` delegate.
    /// Safe to call in tests (no-op when unbundled or inside `xctest`).
    public func configureDelegate() {
        guard Self.canUseUserNotifications else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    /// Lazily requests notification authorization on first task submit.
    public func requestAuthorizationIfNeeded() {
        guard !hasRequestedAuthorization else { return }
        hasRequestedAuthorization = true
        guard Self.canUseUserNotifications else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
            // Best-effort authorization; never block background execution.
        }
    }

    public func notifyTaskCompleted(summary: String) {
        guard Self.isCompletionNotificationsEnabled else { return }
        let body = Self.formattedBody(summary, fallback: "Your task is ready to view.")
        postNotification(
            identifier: "morph.task.completed.\(UUID().uuidString)",
            title: "Morph Finished",
            body: body,
            isSignIn: false
        )
    }

    public func notifyTaskFailed(error: String) {
        guard Self.isCompletionNotificationsEnabled else { return }
        let body = Self.formattedBody(error, fallback: "Open Morph to review what happened.")
        postNotification(
            identifier: "morph.task.failed.\(UUID().uuidString)",
            title: "Morph Couldn't Complete",
            body: body,
            isSignIn: false
        )
    }

    public func notifySignInRequired() {
        guard Self.isCompletionNotificationsEnabled else { return }
        postNotification(
            identifier: "morph.signin.required",
            title: "Morph Needs Sign-In",
            body: "Open Virtual Computer to sign in and continue your task.",
            isSignIn: true
        )
    }

    private func postNotification(identifier: String, title: String, body: String, isSignIn: Bool) {
        guard Self.canUseUserNotifications else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = [Self.userInfoIsSignInKey: isSignIn]

        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    static func formattedBody(_ raw: String, fallback: String) -> String {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return fallback }
        if collapsed.count <= 160 {
            return collapsed
        }
        let endIndex = collapsed.index(collapsed.startIndex, offsetBy: 157)
        return String(collapsed[..<endIndex]) + "..."
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let isSignIn = (response.notification.request.content.userInfo[Self.userInfoIsSignInKey] as? Bool) ?? false
        Task { @MainActor [weak self] in
            self?.onNotificationActivated?(isSignIn)
        }
        completionHandler()
    }
}
