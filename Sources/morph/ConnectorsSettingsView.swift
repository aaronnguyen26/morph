import SwiftUI
import AppKit
import ApplicationServices

/// Minimal, monochrome macOS Settings view for Morph.
public struct ConnectorsSettingsView: View {
    @ObservedObject private var theme = MorphTheme.shared
    @ObservedObject private var sandboxBrowser = MorphSandboxBrowser.shared
    @ObservedObject private var agentRunner: AgentRunner

    public init(agentRunner: AgentRunner? = nil) {
        let resolvedRunner = agentRunner ?? MorphController.shared?.model.agentRunner ?? AgentRunner()
        self._agentRunner = ObservedObject(wrappedValue: resolvedRunner)
    }

    public var body: some View {
        VStack(spacing: 12) {
            morphStatusCard
            virtualComputerCard
            appearanceCard

            Spacer(minLength: 0)

            shortcutsFooter
        }
        .padding(18)
        .frame(minWidth: 440, idealWidth: 460, minHeight: 360, idealHeight: 380)
        .background(theme.canvasBackground)
        .preferredColorScheme(theme.mode == .system ? nil : (theme.isDark ? .dark : .light))
    }

    // MARK: - 1. Morph Status Card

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

    private var morphStatusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.textPrimary)

                Text("Morph Status")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)

                HStack(spacing: 4) {
                    if isBusyConnecting {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: statusIcon)
                            .font(.system(size: 10, weight: .medium))
                    }
                    Text(statusLabel)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundColor(agentRunner.backendState.isReady ? theme.badgeText : theme.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(agentRunner.backendState.isReady ? theme.badgeBackground : theme.inactivePillBackground)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                )

                Spacer()

                Button {
                    Task { await agentRunner.refreshModels(autoStartIfNeeded: true) }
                } label: {
                    HStack(spacing: 5) {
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
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(theme.inactivePillBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isBusyConnecting)
                .accessibilityIdentifier("settings-reconnect-button")
            }

            Text("Morph runs privately on your Mac.")
                .font(.system(size: 12))
                .foregroundColor(theme.textSecondary)

            if !hasFullMacPermissions {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                    Text("Grant Accessibility & Screen Recording in System Settings for full Mac control")
                        .font(.system(size: 11))
                        .foregroundColor(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Open Settings") {
                        openPrivacySettings()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(theme.inactivePillBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                    )
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(theme.hairlineBorder, lineWidth: 1)
        )
    }

    // MARK: - 2. Virtual Computer Card

    private var virtualComputerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.textPrimary)

                Text("Virtual Computer")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)

                Spacer()

                Button {
                    sandboxBrowser.setVirtualComputerVisible(!sandboxBrowser.isVirtualComputerVisible)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: sandboxBrowser.isVirtualComputerVisible ? "eye.slash" : "eye")
                            .font(.system(size: 10.5, weight: .medium))
                        Text(sandboxBrowser.isVirtualComputerVisible ? "Hide Virtual Computer" : "Open Virtual Computer")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundColor(theme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(theme.inactivePillBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings-open-virtual-computer")
            }

            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                Text("Isolated Virtual Computer")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(theme.textPrimary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.cardBackgroundSubtle)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
            )

            Text("Morph runs all browser and UI tasks inside its private Virtual Computer so your screen stays uninterrupted. Signing into an account once inside the Virtual Computer keeps it ready for future tasks.")
                .font(.system(size: 12))
                .foregroundColor(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(theme.hairlineBorder, lineWidth: 1)
        )
    }

    // MARK: - 3. Appearance Card

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.textPrimary)

                Text("Appearance")
                    .font(.system(size: 13.5, weight: .semibold))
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
                .frame(width: 210)
                .accessibilityLabel("Appearance")
            }
        }
        .padding(14)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(theme.hairlineBorder, lineWidth: 1)
        )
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
            Text("⌘⇧M Open Morph  ·  ⌘, Settings  ·  ⌘W Close")
                .font(.system(size: 11, weight: .regular))
                .foregroundColor(theme.textTertiary)
            Spacer()
        }
        .padding(.top, 2)
    }
}
