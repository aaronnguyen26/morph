import Cocoa
import SwiftUI
import UserNotifications

/// Manages native macOS notifications for background Morph tasks and sign-in handoffs.
///
/// Every `UNUserNotificationCenter.current()` access is strictly guarded against the
/// `xctest` / unbundled test harness (`!MorphEnvironment.isTestingEnvironment &&
/// Bundle.main.bundleIdentifier != nil`) because `UNUserNotificationCenter.current()`
/// throws an uncatchable assertion when called without a bundle identifier.
@MainActor
public final class MorphNotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    public static let shared = MorphNotificationManager()

    public static let completionNotificationsEnabledKey = "morph.completionNotificationsEnabled"
    public static let taskCategoryIdentifier = "MORPH_TASK_CATEGORY"
    public static let viewResultActionIdentifier = "MORPH_VIEW_RESULT"
    public static let openVirtualComputerActionIdentifier = "MORPH_OPEN_VC"
    public static let runAgainActionIdentifier = "MORPH_RUN_AGAIN"

    nonisolated private static let userInfoIsSignInKey = "isSignIn"

    /// Whether completion / sign-in notifications are enabled in Morph Settings (defaults to `true`).
    public static var isCompletionNotificationsEnabled: Bool {
        (UserDefaults.standard.object(forKey: completionNotificationsEnabledKey) as? Bool) ?? true
    }

    /// Called when the user clicks a delivered Morph notification.
    /// `isSignIn` is `true` when the notification was for a sign-in handoff.
    public var onNotificationActivated: ((_ isSignIn: Bool) -> Void)?

    /// Called when the user selects a notification action (`MORPH_VIEW_RESULT`,
    /// `MORPH_OPEN_VC`, `MORPH_RUN_AGAIN`) or interacts with a notification.
    public var onNotificationAction: ((_ actionIdentifier: String, _ isSignIn: Bool) -> Void)?

    @Published public private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published public private(set) var lastDeliveryStatus: String?
    @Published public private(set) var isFloatingBannerPresented: Bool = false
    @Published public private(set) var lastDeliveredNotificationTitle: String?
    @Published public private(set) var lastDeliveredNotificationBody: String?

    private var hasRequestedAuthorization = false
    private var bannerPanel: NSPanel?
    private var bannerDismissTask: Task<Void, Never>?
    private var isBannerHovered: Bool = false

    public static let bannerWidth: CGFloat = 356
    public static let bannerHeight: CGFloat = 86

    private static var canUseUserNotifications: Bool {
        !MorphEnvironment.isTestingEnvironment && Bundle.main.bundleIdentifier != nil
    }

    private override init() {
        super.init()
    }

    /// Registers `MorphNotificationManager.shared` as the `UNUserNotificationCenter` delegate
    /// and configures notification action categories.
    /// Safe to call in tests (no-op when unbundled or inside `xctest`).
    public func configureDelegate() {
        guard Self.canUseUserNotifications else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let viewResultAction = UNNotificationAction(
            identifier: Self.viewResultActionIdentifier,
            title: "View Result",
            options: [.foreground]
        )
        let openVCAction = UNNotificationAction(
            identifier: Self.openVirtualComputerActionIdentifier,
            title: "Open Virtual Computer",
            options: [.foreground]
        )
        let runAgainAction = UNNotificationAction(
            identifier: Self.runAgainActionIdentifier,
            title: "Run Again",
            options: [.foreground]
        )
        let taskCategory = UNNotificationCategory(
            identifier: Self.taskCategoryIdentifier,
            actions: [viewResultAction, openVCAction, runAgainAction],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([taskCategory])
        refreshAuthorizationStatus()
    }

    public func refreshAuthorizationStatus() {
        guard Self.canUseUserNotifications else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            Task { @MainActor [weak self] in
                self?.authorizationStatus = status
            }
        }
    }

    public func requestAuthorization(completion: (@MainActor (Bool) -> Void)? = nil) {
        hasRequestedAuthorization = true
        guard Self.canUseUserNotifications else {
            completion?(false)
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            Task { @MainActor [weak self] in
                self?.refreshAuthorizationStatus()
                completion?(granted)
            }
        }
    }

    /// Lazily requests notification authorization on first task submit.
    public func requestAuthorizationIfNeeded() {
        guard !hasRequestedAuthorization else { return }
        requestAuthorization()
    }

    public func sendTestNotification() {
        postNotification(
            identifier: "morph.test.\(UUID().uuidString)",
            title: "Morph — Task Completed",
            body: "Your task has been completed. Click to view in Morph.",
            isSignIn: false
        )
    }

    public func openSystemNotificationSettings() {
        guard !MorphEnvironment.isTestingEnvironment else { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.morph.notch"),
           NSWorkspace.shared.open(url) {
            return
        }
        if let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
            NSWorkspace.shared.open(fallback)
        }
    }

    public func notifyTaskCompleted(
        summary: String,
        durationSeconds: TimeInterval? = nil,
        stepCount: Int = 0
    ) {
        guard Self.isCompletionNotificationsEnabled else { return }
        let body = Self.formattedCompletionSummary(
            summary,
            durationSeconds: durationSeconds,
            stepCount: stepCount
        )
        postNotification(
            identifier: "morph.task.completed.\(UUID().uuidString)",
            title: "Morph — Task Completed",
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
        lastDeliveredNotificationTitle = title
        lastDeliveredNotificationBody = body
        guard Self.canUseUserNotifications else {
            isFloatingBannerPresented = true
            lastDeliveryStatus = "Delivered"
            return
        }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.authorizationStatus = status
                if status == .authorized {
                    let content = UNMutableNotificationContent()
                    content.title = title
                    content.body = body
                    content.sound = .default
                    content.categoryIdentifier = Self.taskCategoryIdentifier
                    content.userInfo = [Self.userInfoIsSignInKey: isSignIn]

                    let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
                    UNUserNotificationCenter.current().add(request) { [weak self] error in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            if error != nil {
                                self.lastDeliveryStatus = "Delivered (fallback)"
                                self.showFloatingBanner(title: title, body: body, isSignIn: isSignIn)
                            } else {
                                self.lastDeliveryStatus = "Delivered"
                            }
                        }
                    }
                } else {
                    self.lastDeliveryStatus = "Delivered"
                    self.showFloatingBanner(title: title, body: body, isSignIn: isSignIn)
                }
            }
        }
    }

    public static func bannerFrame(forVisible visible: NSRect) -> NSRect {
        let x = floor(visible.maxX - bannerWidth - 16)
        let y = floor(visible.maxY - bannerHeight - 16)
        return NSRect(x: x, y: y, width: bannerWidth, height: bannerHeight)
    }

    public func showFloatingBanner(title: String, body: String, isSignIn: Bool) {
        lastDeliveredNotificationTitle = title
        lastDeliveredNotificationBody = body
        isFloatingBannerPresented = true

        bannerDismissTask?.cancel()
        bannerDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            self?.dismissFloatingBanner()
        }

        guard !MorphEnvironment.isTestingEnvironment else { return }

        let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen else { return }

        let frame = Self.bannerFrame(forVisible: screen.visibleFrame)
        let panel: NSPanel
        if let existing = bannerPanel {
            panel = existing
        } else {
            let newPanel = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            newPanel.isOpaque = false
            newPanel.backgroundColor = .clear
            newPanel.hasShadow = true
            newPanel.level = .floating
            newPanel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
            newPanel.hidesOnDeactivate = false
            newPanel.ignoresMouseEvents = false
            self.bannerPanel = newPanel
            panel = newPanel
        }

        let bannerView = MorphNotificationBannerView(
            title: title,
            body: body,
            isSignIn: isSignIn,
            isError: title.contains("Couldn't"),
            onHoverChange: { [weak self] hovering in
                self?.setBannerHovered(hovering)
            },
            onActivate: { [weak self] in
                guard let self else { return }
                self.dismissFloatingBanner()
                self.onNotificationActivated?(isSignIn)
            },
            onDismiss: { [weak self] in
                self?.dismissFloatingBanner()
            }
        )
        let hosting = NSHostingView(rootView: bannerView)
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    public func dismissFloatingBanner() {
        bannerDismissTask?.cancel()
        bannerDismissTask = nil
        isBannerHovered = false
        isFloatingBannerPresented = false
        guard !MorphEnvironment.isTestingEnvironment else { return }
        bannerPanel?.orderOut(nil)
    }

    private func setBannerHovered(_ hovering: Bool) {
        isBannerHovered = hovering
        if hovering {
            bannerDismissTask?.cancel()
            bannerDismissTask = nil
        } else if isFloatingBannerPresented {
            bannerDismissTask?.cancel()
            bannerDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled, let self, !self.isBannerHovered else { return }
                self.dismissFloatingBanner()
            }
        }
    }

    public static func formattedCompletionSummary(
        _ raw: String,
        durationSeconds: TimeInterval? = nil,
        stepCount: Int = 0
    ) -> String {
        var metadataParts: [String] = []
        if let durationSeconds, durationSeconds >= 1 {
            metadataParts.append(AgentRunner.formatDuration(durationSeconds))
        }
        if stepCount > 0 {
            metadataParts.append("\(stepCount) \(stepCount == 1 ? "step" : "steps")")
        }
        let body = formattedBody(raw, fallback: "Your task has been completed. Click to view in Morph.")
        guard !metadataParts.isEmpty else { return body }
        let suffix = " (\(metadataParts.joined(separator: " • ")))"
        if body.count + suffix.count <= 160 {
            return body + suffix
        }
        let maxBodyLen = max(24, 160 - suffix.count - 3)
        let truncated = String(body.prefix(maxBodyLen)).trimmingCharacters(in: .whitespacesAndNewlines)
        return truncated + "..." + suffix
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
        let actionIdentifier = response.actionIdentifier
        let isSignIn = (response.notification.request.content.userInfo[Self.userInfoIsSignInKey] as? Bool) ?? false
        Task { @MainActor [weak self] in
            guard let self else { return }
            if actionIdentifier == UNNotificationDefaultActionIdentifier {
                if let onNotificationActivated = self.onNotificationActivated {
                    onNotificationActivated(isSignIn)
                } else {
                    self.onNotificationAction?(actionIdentifier, isSignIn)
                }
            } else if let onNotificationAction = self.onNotificationAction {
                onNotificationAction(actionIdentifier, isSignIn)
            } else {
                let openVC = isSignIn || actionIdentifier == Self.openVirtualComputerActionIdentifier
                self.onNotificationActivated?(openVC)
            }
        }
        completionHandler()
    }
}

public struct MorphNotificationBannerView: View {
    public let title: String
    public let bodyText: String
    public let isSignIn: Bool
    public let isError: Bool
    public let onHoverChange: (Bool) -> Void
    public let onActivate: () -> Void
    public let onDismiss: () -> Void

    @ObservedObject private var theme = MorphTheme.shared
    @State private var isHovering = false
    @State private var isVisible = MorphEnvironment.isTestingEnvironment

    public init(
        title: String,
        body: String,
        isSignIn: Bool = false,
        isError: Bool = false,
        onHoverChange: @escaping (Bool) -> Void = { _ in },
        onActivate: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void = {}
    ) {
        self.title = title
        self.bodyText = body
        self.isSignIn = isSignIn
        self.isError = isError
        self.onHoverChange = onHoverChange
        self.onActivate = onActivate
        self.onDismiss = onDismiss
    }

    private var badgeSymbol: String {
        if isSignIn { return "lock.fill" }
        if isError { return "exclamationmark" }
        return "checkmark"
    }

    private var badgeColor: Color {
        if isSignIn { return theme.semanticWarning }
        if isError { return theme.semanticError }
        return theme.activePillBackground
    }

    private var badgeIconColor: Color {
        if isSignIn || isError { return .white }
        return theme.activePillText
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                theme.isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.08),
                                theme.isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.03)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 38, height: 38)
                    .overlay(
                        Circle()
                            .strokeBorder(theme.hairlineBorder, lineWidth: 0.75)
                    )
                    .overlay(
                        Image(systemName: "sparkles")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(theme.textPrimary)
                    )

                Circle()
                    .fill(badgeColor)
                    .frame(width: 16, height: 16)
                    .overlay(
                        Circle()
                            .strokeBorder(theme.isDark ? Color(red: 0.08, green: 0.08, blue: 0.10) : Color.white, lineWidth: 1.5)
                    )
                    .overlay(
                        Image(systemName: badgeSymbol)
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(badgeIconColor)
                    )
                    .offset(x: 2, y: 2)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text("Morph")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(theme.textSecondary)

                    Spacer(minLength: 4)

                    if isHovering {
                        Button {
                            onDismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(theme.textSecondary)
                                .frame(width: 18, height: 18)
                                .background(
                                    Circle()
                                        .fill(theme.inactivePillBackground)
                                )
                        }
                        .buttonStyle(.plain)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    } else {
                        Text("now")
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundColor(theme.textTertiary)
                    }
                }
                .frame(height: 16)

                Text(title.replacingOccurrences(of: "Morph — ", with: ""))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                    .lineLimit(1)

                Text(bodyText)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundColor(theme.textSecondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: MorphNotificationManager.bannerWidth, height: MorphNotificationManager.bannerHeight)
        .background(
            ZStack {
                MorphVisualEffectBlur(
                    material: .popover,
                    blendingMode: .behindWindow,
                    isDark: theme.isDark
                )
                theme.islandSurfaceColor.opacity(isHovering ? min(0.92, theme.islandBlurOpacity + 0.08) : theme.islandBlurOpacity)
                theme.islandTopSheen
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(theme.islandSpecularRim, lineWidth: isHovering ? 1.0 : 0.6)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .scaleEffect(isVisible ? (isHovering ? 1.01 : 1.0) : 0.96)
        .offset(x: isVisible ? 0 : 18)
        .opacity(isVisible ? 1.0 : 0.0)
        .onAppear {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                isVisible = true
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovering = hovering
            }
            onHoverChange(hovering)
        }
        .onTapGesture {
            onActivate()
        }
    }
}
