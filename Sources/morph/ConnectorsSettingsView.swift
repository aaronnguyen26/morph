import SwiftUI
import AppKit
import ApplicationServices
import UserNotifications

/// Minimal, monochrome Apple System Settings-style preferences view for Morph.
public struct ConnectorsSettingsView: View {
    @ObservedObject private var theme = MorphTheme.shared
    @ObservedObject private var sandboxBrowser = MorphSandboxBrowser.shared
    @ObservedObject private var notificationManager = MorphNotificationManager.shared
    @ObservedObject private var profileStore = MorphProfileStore.shared
    @ObservedObject private var agentRunner: AgentRunner
    private var model: NotchModel?
    @AppStorage("morph.autoHideOnSubmit") private var autoHideOnSubmit: Bool = false
    @AppStorage("morph.completionNotificationsEnabled") private var completionNotificationsEnabled: Bool = true

    internal var boundAgentRunner: AgentRunner { agentRunner }

    public init(agentRunner: AgentRunner? = nil, model: NotchModel? = nil) {
        let resolvedModel = model ?? MorphController.shared?.model
        let resolvedRunner = agentRunner ?? resolvedModel?.agentRunner ?? AgentRunner()
        self.model = resolvedModel
        self._agentRunner = ObservedObject(wrappedValue: resolvedRunner)
    }

    private var autoHideBinding: Binding<Bool> {
        if let targetModel = model ?? MorphController.shared?.model {
            return Binding(
                get: { targetModel.autoHideOnSubmit },
                set: { newValue in
                    targetModel.autoHideOnSubmit = newValue
                    if !MorphEnvironment.isTestingEnvironment {
                        autoHideOnSubmit = newValue
                    }
                }
            )
        }
        return $autoHideOnSubmit
    }

    public var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                profileSection
                morphStatusSection
                virtualComputerSection
                appearanceSection
                shortcutsFooter
            }
            .padding(20)
        }
        .frame(minWidth: 460, idealWidth: 480, minHeight: 520, idealHeight: 620)
        .background(
            ZStack {
                theme.islandSurfaceColor.opacity(theme.islandBlurOpacity)
                theme.islandTopSheen
            }
            .allowsHitTesting(false)
        )
        .onExitCommand {
            MorphController.shared?.settingsWindow?.performClose(nil)
        }
        .preferredColorScheme(theme.mode == .system ? nil : (theme.isDark ? .dark : .light))
    }

    // MARK: - Section Container

    private func settingsSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(theme.textSecondary)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                content()
            }
            .background(theme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
            )
        }
    }

    // MARK: - 0. Profile Section

    private var profileSection: some View {
        let signedInAccounts = profileStore.accounts.filter(\.isSignedIn)
        return settingsSection(title: "Profile") {
            if signedInAccounts.isEmpty {
                googleSignInPromptRow
            } else {
                ForEach(Array(signedInAccounts.enumerated()), id: \.element.id) { index, account in
                    if index > 0 {
                        Divider().overlay(theme.hairlineSubtle).padding(.leading, 44)
                    }
                    profileAccountRow(account, totalCount: signedInAccounts.count)
                }

                Divider().overlay(theme.hairlineSubtle).padding(.leading, 44)

                HStack(spacing: 10) {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                        .frame(width: 20)

                    Text("Add another Google account")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(theme.textPrimary)

                    Spacer(minLength: 8)

                    Button {
                        profileStore.beginGoogleBrowserSignIn()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Add Account")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundColor(theme.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(theme.inactivePillBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings-profile-add-account")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }

            if profileStore.isSigningInInBrowser {
                Divider().overlay(theme.hairlineSubtle).padding(.leading, 44)
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 20)
                    Text("Complete Google Sign-In in your browser tab — Morph will update automatically.")
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Cancel") {
                        profileStore.cancelPendingBrowserSignIn()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(theme.textSecondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }

            if let error = profileStore.lastErrorMessage, !error.isEmpty {
                Divider().overlay(theme.hairlineSubtle).padding(.leading, 44)
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundColor(theme.semanticWarning)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        }
    }

    private func profileAccountRow(_ account: MorphProfileAccount, totalCount: Int) -> some View {
        let isActive = profileStore.activeAccount?.id == account.id
        let primaryLabel = (account.displayName?.isEmpty == false) ? account.displayName! : account.email

        return HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(isActive ? theme.activePillBackground : theme.inactivePillBackground)
                    .frame(width: 26, height: 26)
                Text(String(primaryLabel.prefix(1)).uppercased())
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(isActive ? theme.activePillText : theme.textPrimary)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(primaryLabel)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if isActive && totalCount > 1 {
                        Text("Active")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(theme.badgeText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(theme.badgeBackground)
                            )
                    }
                }

                Text(
                    account.googleAccessToken?.isEmpty == false
                        ? (account.displayName?.isEmpty == false ? "\(account.email) · Google" : "Signed in · Google")
                        : "\(account.email) · Needs Sync"
                )
                .font(.system(size: 11.5))
                .foregroundColor(account.googleAccessToken?.isEmpty == false ? theme.textSecondary : theme.semanticWarning)
                .lineLimit(1)
                .truncationMode(.middle)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                profileStore.setActiveAccount(account.id)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if account.googleAccessToken?.isEmpty != false {
                    Button("Sync") {
                        profileStore.reauthorizeAccount(account.id)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(theme.activePillText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(theme.activePillBackground)
                    )
                    .help("Grant Calendar, Gmail, and Drive access in your browser")
                    .accessibilityIdentifier("settings-profile-sync-account")
                }

                if !isActive && totalCount > 1 {
                    Button("Use") {
                        profileStore.setActiveAccount(account.id)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(theme.inactivePillBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
                    )
                }

                Button {
                    profileStore.openBrowserForAccount(account.id)
                } label: {
                    HStack(spacing: 4) {
                        Text("Open")
                            .font(.system(size: 11.5, weight: .medium))
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundColor(theme.textPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(theme.inactivePillBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("Open Google account in browser")
                .accessibilityIdentifier("settings-profile-open-browser")

                Button {
                    profileStore.removeAccount(account.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(theme.textSecondary)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(theme.inactivePillBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .help("Sign out & remove account")
                .accessibilityLabel("Remove account")
                .accessibilityIdentifier("settings-profile-remove-account")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var googleSignInPromptRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(theme.textPrimary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text("Connect Google Account")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                Text("Open your browser to sign in so Morph can run tasks on your behalf")
                    .font(.system(size: 11.5))
                    .foregroundColor(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button {
                profileStore.beginGoogleBrowserSignIn()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "globe")
                        .font(.system(size: 11, weight: .medium))
                    Text("Sign in with Google")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundColor(theme.activePillText)
                .padding(.horizontal, 11)
                .padding(.vertical, 5.5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.activePillBackground)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings-profile-signin-button")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    // MARK: - 1. Morph Status Section

    private var isBusyConnecting: Bool {
        agentRunner.backendState == .checking || agentRunner.backendState == .starting
    }

    private var statusLabel: String {
        switch agentRunner.backendState {
        case .ready:
            return "Ready"
        case .checking, .starting:
            return "Starting..."
        case .offline:
            return "Offline"
        case .unknown:
            return agentRunner.isOllamaReachable ? "Ready" : "Offline"
        }
    }

    private var statusIcon: String {
        switch agentRunner.backendState {
        case .ready:
            return "checkmark.circle"
        case .checking, .starting:
            return "clock"
        case .offline, .unknown:
            return agentRunner.isOllamaReachable ? "checkmark.circle" : "bolt.horizontal.circle"
        }
    }

    private var reconnectButtonLabel: String {
        agentRunner.backendState.isReady ? "Reconnect" : "Retry"
    }

    private var morphStatusSection: some View {
        settingsSection(title: "General") {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Morph")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme.textPrimary)
                    Text("Runs privately on your Mac")
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.textSecondary)
                }

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    if isBusyConnecting {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: statusIcon)
                            .font(.system(size: 10, weight: .medium))
                    }
                    Text(statusLabel)
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundColor(agentRunner.backendState.isReady ? theme.badgeText : theme.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(agentRunner.backendState.isReady ? theme.badgeBackground : theme.inactivePillBackground)
                )

                Button {
                    Task { await agentRunner.refreshModels(autoStartIfNeeded: true) }
                } label: {
                    HStack(spacing: 4) {
                        if isBusyConnecting {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        Text(reconnectButtonLabel)
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundColor(theme.textPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(theme.inactivePillBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isBusyConnecting)
                .accessibilityIdentifier("settings-reconnect-button")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            if !hasFullMacPermissions {
                Divider().overlay(theme.hairlineSubtle).padding(.leading, 44)

                HStack(spacing: 10) {
                    Image(systemName: "hand.raised")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                        .frame(width: 20)

                    Text("Grant Accessibility & Screen Recording for full Mac control")
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 6)

                    Button("Open Settings") {
                        openPrivacySettings()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(theme.inactivePillBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
                    )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    // MARK: - 2. Virtual Computer Section

    private var virtualComputerSection: some View {
        settingsSection(title: "Virtual Computer") {
            HStack(spacing: 10) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Isolated Workspace")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme.textPrimary)
                    Text("Browser & UI tasks run privately here so your screen stays uninterrupted")
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Button {
                    sandboxBrowser.setVirtualComputerVisible(!sandboxBrowser.isVirtualComputerVisible)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: sandboxBrowser.isVirtualComputerVisible ? "eye.slash" : "eye")
                            .font(.system(size: 10.5, weight: .medium))
                        Text(sandboxBrowser.isVirtualComputerVisible ? "Hide" : "Open")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundColor(theme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(theme.inactivePillBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings-open-virtual-computer")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            Divider().overlay(theme.hairlineSubtle).padding(.leading, 44)

            HStack(spacing: 10) {
                Image(systemName: "rectangle.and.hand.point.up.left")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto-hide into Notch when running")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme.textPrimary)
                    Text("Dismiss into the Notch on submit and continue tasks in the background")
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Toggle("Auto-hide into Notch when running", isOn: autoHideBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityIdentifier("settings-autohide-toggle")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            Divider().overlay(theme.hairlineSubtle).padding(.leading, 44)

            HStack(spacing: 10) {
                Image(systemName: "bell.badge")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Completion Notifications")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme.textPrimary)
                    Text(notificationSubtitle)
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if completionNotificationsEnabled {
                    notificationActionButton
                }

                Toggle("Completion Notifications", isOn: $completionNotificationsEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityIdentifier("settings-notifications-toggle")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .onAppear {
                notificationManager.refreshAuthorizationStatus()
            }
        }
    }

    private var notificationSubtitle: String {
        guard completionNotificationsEnabled else {
            return "Notify when a background task finishes"
        }
        if let status = notificationManager.lastDeliveryStatus {
            return "Notify when a background task finishes · \(status)"
        }
        switch notificationManager.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return "Notify when a background task finishes · Allowed"
        case .denied:
            return "Denied in System Settings"
        case .notDetermined:
            return "Notify when a background task finishes · Permission not requested"
        @unknown default:
            return "Notify when a background task finishes"
        }
    }

    @ViewBuilder
    private var notificationActionButton: some View {
        if notificationManager.authorizationStatus == .denied {
            Button("System Settings") {
                notificationManager.openSystemNotificationSettings()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundColor(theme.textSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(theme.inactivePillBackground)
            )
            .accessibilityIdentifier("settings-notifications-action")
        }
    }

    // MARK: - 3. Appearance & Personalization Studio

    private var appearanceSection: some View {
        settingsSection(title: "Appearance") {
            miniIslandPreview
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

            Divider().overlay(theme.hairlineSubtle)

            settingsPickerRow(
                icon: "circle.lefthalf.filled",
                title: "Appearance"
            ) {
                Picker(
                    "Appearance",
                    selection: Binding(
                        get: { theme.mode },
                        set: { theme.setMode($0) }
                    )
                ) {
                    ForEach(MorphThemeMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
                .accessibilityLabel("Appearance")
            }

            Divider().overlay(theme.hairlineSubtle).padding(.leading, 44)

            HStack(spacing: 10) {
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Spotlight Position")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme.textPrimary)
                    Text("Recenter the floating bar on your active display")
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.textSecondary)
                }

                Spacer(minLength: 8)

                Button("Reset Bar Position") {
                    MorphController.shared?.recenterSpotlight()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(theme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.inactivePillBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
                )
                .accessibilityIdentifier("settings-reset-bar-position")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private func settingsPickerRow<Control: View>(
        icon: String,
        title: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(theme.textPrimary)
                .frame(width: 20)

            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(theme.textPrimary)

            Spacer()

            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var miniIslandPreview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.cardBackgroundSubtle)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(theme.hairlineSubtle, lineWidth: 0.5)
                )

            HStack(spacing: 8) {
                Text("Ask Morph...")
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundColor(theme.textTertiary)

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(theme.textTertiary)
                        .frame(width: 22, height: 22)
                        .background(
                            Circle()
                                .fill(theme.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.07))
                        )

                    Image(systemName: "gearshape")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                        .frame(width: 22, height: 22)
                        .background(
                            Circle()
                                .fill(theme.isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                        )
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                ZStack {
                    theme.islandSurfaceColor.opacity(theme.isDark ? 0.55 : 0.72)
                    theme.islandTopSheen
                }
                .allowsHitTesting(false)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
            )
            .shadow(color: theme.windowShadow.opacity(0.35), radius: 10, y: 4)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .accessibilityIdentifier("settings-island-preview")
    }

    private var hasFullMacPermissions: Bool {
        AXIsProcessTrusted() && CGPreflightScreenCaptureAccess()
    }

    private func openPrivacySettings() {
        let targetString = !AXIsProcessTrusted()
            ? "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            : "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        if let url = URL(string: targetString) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Footer

    private var shortcutsFooter: some View {
        HStack(spacing: 0) {
            Spacer()
            Text("⌘J  ·  ⌘,  ·  ⌘W")
                .font(.system(size: 11, weight: .regular))
                .foregroundColor(theme.textTertiary)
            Spacer()
        }
        .padding(.top, 2)
    }
}
