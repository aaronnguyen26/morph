import SwiftUI
import AppKit

/// Clean macOS Settings view for toggling Morph's native and Google Workspace connectors.
public struct ConnectorsSettingsView: View {
    @ObservedObject private var store = ConnectorsStore.shared
    @ObservedObject private var theme = MorphTheme.shared
    @ObservedObject private var extBridge = MorphExtensionBridge.shared
    @ObservedObject private var nocaStore = NOCAStore.shared

    @State private var nocaBaseURL: String = ""
    @State private var nocaPlannerModel: String = ""
    @State private var nocaExecutorModel: String = ""
    @State private var nocaBridgeURL: String = ""

    @State private var isOAuthAdvancedExpanded: Bool = false
    @State private var isOAuthSetupExpanded: Bool = false
    @State private var copiedExtensionPath: Bool = false
    @State private var clientIdInput: String = ""
    @State private var clientSecretInput: String = ""
    @State private var oauthFeedback: String?
    @State private var oauthFeedbackIsError: Bool = false

    private static let zeroKeyConnectors: [ConnectorID] = [
        .browserExtension,
        .calendar,
        .reminders,
        .browserData,
        .localMacData,
        .screenVision
    ]

    private static let oauthConnectors: [ConnectorID] = [
        .gmail,
        .googleDrive
    ]

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            headerSection
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 14)

            Divider()
                .overlay(theme.hairlineBorder)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    connectorsSection
                    nocaSection
                    googleOAuthAdvancedSection
                }
                .padding(20)
            }
        }
        .frame(minWidth: 520, idealWidth: 540, minHeight: 500, idealHeight: 560)
        .background(theme.canvasBackground)
        .preferredColorScheme(theme.mode == .system ? nil : (theme.isDark ? .dark : .light))
        .onAppear {
            store.refreshStatuses()
            loadExistingClientID()
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(theme.textPrimary)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(theme.cardBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("Connectors & Settings")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                Text("Switch on direct integrations so Morph acts without browser login walls.")
                    .font(.system(size: 12))
                    .foregroundColor(theme.textSecondary)
            }

            Spacer()

            if let email = store.googleAccountEmail, !email.isEmpty {
                HStack(spacing: 8) {
                    Text(email)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundColor(theme.textSecondary)
                        .lineLimit(1)
                    Button("Sign Out") {
                        store.signOutGoogle()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .continuous)
                            .fill(theme.inactivePillBackground)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                    )
                }
            }
        }
    }

    // MARK: - Connectors List

    private var connectorsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Zero-Key Integrations")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(theme.textTertiary)
                .padding(.horizontal, 2)

            VStack(spacing: 0) {
                ForEach(Array(Self.zeroKeyConnectors.enumerated()), id: \.element.id) { index, connector in
                    connectorRow(for: connector)
                    if index < Self.zeroKeyConnectors.count - 1 {
                        Divider()
                            .overlay(theme.hairlineSubtle)
                            .padding(.leading, 54)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(theme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(theme.hairlineBorder, lineWidth: 1)
            )
        }
    }

    private func connectorRow(for connector: ConnectorID) -> some View {
        let status = store.status(for: connector)
        let isEnabled = store.isEnabled(connector)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Image(systemName: connector.systemImage)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(isEnabled ? theme.textPrimary : theme.textTertiary)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(theme.cardBackgroundSubtle)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(connector.displayName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme.textPrimary)
                    Text(connector.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if case .connecting = status {
                    ProgressView()
                        .controlSize(.mini)
                }

                Toggle("", isOn: toggleBinding(for: connector))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }

            if connector == .browserExtension {
                HStack(spacing: 8) {
                    Text(extBridge.isConnected
                         ? "Live in \(extBridge.connectedBrowser ?? "browser") — background tabs ready."
                         : "Load unpacked extension folder in Chrome Extensions (Developer mode).")
                        .font(.system(size: 11))
                        .foregroundColor(extBridge.isConnected ? theme.textSecondary : theme.semanticWarning)
                        .lineLimit(2)

                    Spacer()

                    Button(copiedExtensionPath ? "Copied" : "Copy Extension Folder") {
                        copyExtensionFolderPath()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(theme.inactivePillBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                    )
                }
                .padding(.leading, 40)
            } else if let detailMessage = actionDetailMessage(for: status) {
                HStack(spacing: 8) {
                    Text(detailMessage)
                        .font(.system(size: 11))
                        .foregroundColor(detailColor(for: status))
                        .lineLimit(2)

                    Spacer()

                    if shouldShowConnectButton(for: status) {
                        Button(actionButtonTitle(for: status)) {
                            Task { await store.connect(connector) }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(theme.textPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(theme.inactivePillBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                        )
                    }
                }
                .padding(.leading, 40)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func toggleBinding(for connector: ConnectorID) -> Binding<Bool> {
        Binding(
            get: { store.isEnabled(connector) },
            set: { newValue in
                Task {
                    await store.setEnabled(connector, enabled: newValue)
                }
            }
        )
    }

    private func actionDetailMessage(for status: ConnectorStatus) -> String? {
        switch status {
        case .connected(let detail):
            return detail.isEmpty ? nil : detail
        case .needsSetup(let reason):
            return reason.isEmpty ? nil : reason
        case .error(let message):
            return message.isEmpty ? nil : message
        case .off, .connecting:
            return nil
        }
    }

    private func detailColor(for status: ConnectorStatus) -> Color {
        switch status {
        case .needsSetup:
            return theme.semanticWarning
        case .error:
            return theme.semanticError
        default:
            return theme.textSecondary
        }
    }

    private func shouldShowConnectButton(for status: ConnectorStatus) -> Bool {
        switch status {
        case .needsSetup, .error:
            return true
        case .off, .connecting, .connected:
            return false
        }
    }

    private func actionButtonTitle(for status: ConnectorStatus) -> String {
        switch status {
        case .needsSetup:
            return "Connect"
        case .error:
            return "Retry"
        default:
            return "Connect"
        }
    }

    // MARK: - Google OAuth (Optional API Key)

    // MARK: - NOCA Computer Use

    private var nocaSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("NOCA Computer Use")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(theme.textPrimary)
            Text("NVIDIA Open Computer Agent style grounded GUI actions, adapted for macOS: a planner proposes one JSON action per turn and Morph executes it in the isolated mini-computer first. Desktop actions stay off and approval-gated unless you enable them. The API key is read from MORPH_NOCA_API_KEY / NVIDIA_API_KEY — never stored here.")
                .font(.system(size: 11.5))
                .foregroundColor(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("Enable NOCA tools (noca_observe / noca_click / noca_type / noca_key / noca_scroll / noca_drag / noca_wait)",
                   isOn: Binding(
                       get: { nocaStore.config.enabled },
                       set: { value in nocaStore.update { $0.enabled = value } }
                   ))
                .font(.system(size: 12))
                .foregroundColor(theme.textPrimary)

            Toggle("Allow user-desktop NOCA actions (Accessibility / Screen Recording)",
                   isOn: Binding(
                       get: { nocaStore.config.allowUserDesktop },
                       set: { value in nocaStore.update { $0.allowUserDesktop = value } }
                   ))
                .font(.system(size: 12))
                .foregroundColor(theme.textPrimary)

            Toggle("Require approval for desktop NOCA actions",
                   isOn: Binding(
                       get: { nocaStore.config.requireApprovalForDesktopActions },
                       set: { value in nocaStore.update { $0.requireApprovalForDesktopActions = value } }
                   ))
                .font(.system(size: 12))
                .foregroundColor(theme.textPrimary)

            VStack(alignment: .leading, spacing: 6) {
                nocaField(label: "Planner endpoint (OpenAI-compatible base URL)", text: $nocaBaseURL,
                          placeholder: "http://localhost:11434/v1",
                          commit: { value in nocaStore.update { $0.baseURLString = value } })
                nocaField(label: "Planner model (OpenAI-compatible, optional)", text: $nocaPlannerModel,
                          placeholder: "Leave empty to plan with the local Claude (Magnitude) model",
                          commit: { value in nocaStore.update { $0.plannerModel = value } })
                nocaField(label: "Executor model (optional)", text: $nocaExecutorModel,
                          placeholder: "Defaults to the planner model",
                          commit: { value in nocaStore.update { $0.executorModel = value } })
                nocaField(label: "External NOCA bridge URL (optional)", text: $nocaBridgeURL,
                          placeholder: "http://127.0.0.1:8080 — your own NVIDIA NOCA service",
                          commit: { value in nocaStore.update { $0.externalBridgeURLString = value } })
            }
        }
        .padding(14)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(theme.hairlineBorder, lineWidth: 1)
        )
        .onAppear {
            nocaBaseURL = nocaStore.config.baseURLString
            nocaPlannerModel = nocaStore.config.plannerModel
            nocaExecutorModel = nocaStore.config.executorModel
            nocaBridgeURL = nocaStore.config.externalBridgeURLString
        }
    }

    private func nocaField(label: String, text: Binding<String>, placeholder: String, commit: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(theme.textSecondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(theme.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(theme.canvasSecondary)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                )
                .onSubmit { commit(text.wrappedValue) }
        }
    }

    private var googleOAuthAdvancedSection: some View {
        DisclosureGroup(isExpanded: $isOAuthAdvancedExpanded) {
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                    .overlay(theme.hairlineSubtle)
                    .padding(.top, 8)

                ForEach(Array(Self.oauthConnectors.enumerated()), id: \.element.id) { index, connector in
                    connectorRow(for: connector)
                    if index < Self.oauthConnectors.count - 1 {
                        Divider()
                            .overlay(theme.hairlineSubtle)
                            .padding(.leading, 54)
                    }
                }

                Divider()
                    .overlay(theme.hairlineSubtle)

                oauthSetupSection
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.textSecondary)
                Text("Google OAuth (Optional API Key)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                Spacer()
                Text(store.googleAccountEmail ?? (GoogleOAuthConnector.shared.hasClientCredentials() ? "Configured" : "Optional"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(store.googleAccountEmail != nil ? theme.textPrimary : theme.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(theme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(theme.hairlineBorder, lineWidth: 1)
        )
    }

    private func copyExtensionFolderPath() {
        let path = extBridge.extensionBundlePath
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        copiedExtensionPath = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            copiedExtensionPath = false
        }
    }

    private var oauthSetupSection: some View {
        DisclosureGroup(isExpanded: $isOAuthSetupExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Store a Google OAuth Desktop Client ID (and optional Client Secret) in macOS Keychain so Gmail, Google Drive, and Google Calendar connect in one click.")
                    .font(.system(size: 11.5))
                    .foregroundColor(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Client ID")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                    TextField("1234567890-abc.apps.googleusercontent.com", text: $clientIdInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Client Secret (Optional)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                    SecureField("Optional for Desktop PKCE clients", text: $clientSecretInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                }

                HStack(spacing: 10) {
                    Button("Save to Keychain") {
                        saveOAuthClientConfig()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(theme.activePillText)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(theme.activePillBackground.opacity(clientIdInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.35 : 1.0))
                    )
                    .disabled(clientIdInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if GoogleOAuthConnector.shared.hasClientCredentials() {
                        Button("Clear Saved Client") {
                            clearOAuthClientConfig()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(theme.inactivePillBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                        )
                    }

                    Spacer()
                }

                if let feedback = oauthFeedback, !feedback.isEmpty {
                    Text(feedback)
                        .font(.system(size: 11))
                        .foregroundColor(oauthFeedbackIsError ? theme.semanticError : theme.textSecondary)
                }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.textSecondary)
                Text("Google OAuth Client Setup")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                Spacer()
                Text(GoogleOAuthConnector.shared.hasClientCredentials() ? "Configured" : "Not Set")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(GoogleOAuthConnector.shared.hasClientCredentials() ? theme.textPrimary : theme.textTertiary)
            }
        }
    }

    private func loadExistingClientID() {
        if clientIdInput.isEmpty, let existing = GoogleOAuthConnector.shared.configuredClientID() {
            clientIdInput = existing
        }
    }

    private func saveOAuthClientConfig() {
        let trimmedID = clientIdInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = clientSecretInput.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try GoogleOAuthConnector.shared.saveClientCredentials(
                clientId: trimmedID,
                clientSecret: trimmedSecret.isEmpty ? nil : trimmedSecret
            )
            oauthFeedback = "Saved Google OAuth client credentials to Keychain."
            oauthFeedbackIsError = false
            store.refreshStatuses()
        } catch {
            oauthFeedback = error.localizedDescription
            oauthFeedbackIsError = true
        }
    }

    private func clearOAuthClientConfig() {
        do {
            try GoogleOAuthConnector.shared.clearClientCredentials()
            clientIdInput = ""
            clientSecretInput = ""
            oauthFeedback = "Cleared saved Google OAuth client credentials."
            oauthFeedbackIsError = false
            store.refreshStatuses()
        } catch {
            oauthFeedback = error.localizedDescription
            oauthFeedbackIsError = true
        }
    }
}
