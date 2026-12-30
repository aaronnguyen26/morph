import SwiftUI
import AppKit
import ApplicationServices

/// Minimal, monochrome Apple System Settings-style preferences view for Morph.
public struct ConnectorsSettingsView: View {
    @ObservedObject private var theme = MorphTheme.shared
    @ObservedObject private var sandboxBrowser = MorphSandboxBrowser.shared
    @ObservedObject private var agentRunner: AgentRunner
    @AppStorage("morph.autoHideOnSubmit") private var autoHideOnSubmit: Bool = false
    @AppStorage("morph.completionNotificationsEnabled") private var completionNotificationsEnabled: Bool = true

    public init(agentRunner: AgentRunner? = nil) {
        let resolvedRunner = agentRunner ?? MorphController.shared?.model.agentRunner ?? AgentRunner()
        self._agentRunner = ObservedObject(wrappedValue: resolvedRunner)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            morphStatusSection
            virtualComputerSection
            appearanceSection

            Spacer(minLength: 0)

            shortcutsFooter
        }
        .padding(20)
        .frame(minWidth: 460, idealWidth: 480, minHeight: 450, idealHeight: 470)
        .background(theme.canvasBackground)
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
                    .strokeBorder(theme.hairlineBorder, lineWidth: 1)
            )
        }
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

                Toggle("Auto-hide into Notch when running", isOn: $autoHideOnSubmit)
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
                    Text("Notify when a background task finishes")
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Toggle("Completion Notifications", isOn: $completionNotificationsEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityIdentifier("settings-notifications-toggle")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
    }

    // MARK: - 3. Appearance Section

    private var appearanceSection: some View {
        settingsSection(title: "Appearance") {
            HStack(spacing: 10) {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .frame(width: 20)

                Text("Appearance")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(theme.textPrimary)

                Spacer()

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
                .frame(width: 200)
                .accessibilityLabel("Appearance")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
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
            Text("⌘⇧M  ·  ⌘,  ·  ⌘W")
                .font(.system(size: 11, weight: .regular))
                .foregroundColor(theme.textTertiary)
            Spacer()
        }
        .padding(.top, 2)
    }
}
