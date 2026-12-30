import SwiftUI
import AppKit

/// Clean macOS Settings view for Morph's Muse AI backend, NVIDIA NOCA Virtual Computer,
/// and optional native / Google Workspace connectors.
public struct ConnectorsSettingsView: View {
    @ObservedObject private var store = ConnectorsStore.shared
    @ObservedObject private var theme = MorphTheme.shared
    @ObservedObject private var extBridge = MorphExtensionBridge.shared
    @ObservedObject private var nocaStore = NOCAStore.shared
    @ObservedObject private var sandboxBrowser = MorphSandboxBrowser.shared
    @ObservedObject private var agentRunner: AgentRunner

    @State private var nocaBaseURL: String = ""
    @State private var nocaPlannerModel: String = ""
    @State private var nocaExecutorModel: String = ""
    @State private var nocaBridgeURL: String = ""
    @State private var hasLoadedNOCAFields: Bool = false
    @State private var nocaSaveTask: Task<Void, Never>?

    @State private var isAdvancedEndpointExpanded: Bool = false
    @State private var isOAuthAdvancedExpanded: Bool = false
    @State private var isOAuthSetupExpanded: Bool = false
    @State private var copiedExtensionPath: Bool = false
    @State private var clientIdInput: String = ""
    @State private var clientSecretInput: String = ""
    @State private var oauthFeedback: String?
    @State private var oauthFeedbackIsError: Bool = false

    private static let zeroKeyConnectors: [ConnectorID] = [
        .calendar,
        .reminders,
        .browserData,
        .localMacData,
        .browserExtension,
        .screenVision
    ]

    private static let oauthConnectors: [ConnectorID] = [
        .gmail,
        .googleDrive
    ]

    public init(agentRunner: AgentRunner? = nil) {
        let resolvedRunner = agentRunner ?? MorphController.shared?.model.agentRunner ?? AgentRunner()
        self._agentRunner = ObservedObject(wrappedValue: resolvedRunner)
    }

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
                    museBackendCard
                    nocaVirtualComputerCard
                    connectorsSection
                    googleOAuthAdvancedSection
                }
                .padding(20)
            }
        }
        .frame(minWidth: 520, idealWidth: 540, minHeight: 540, idealHeight: 600)
        .background(theme.canvasBackground)
        .preferredColorScheme(theme.mode == .system ? nil : (theme.isDark ? .dark : .light))
        .onAppear {
            store.refreshStatuses()
            loadExistingClientID()
            loadNOCAFields()
        }
        .onDisappear {
            flushNOCAFieldEdits()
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
                Text("Morph Settings")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                Text("Muse local AI backend, NOCA Virtual Computer isolation, and optional connectors.")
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

    // MARK: - 1. Muse AI Backend Card

    private var museStatusLabel: String {
        switch agentRunner.backendState {
        case .ready:
            return "Ready"
        case .checking:
            return "Checking"
        case .starting:
            return "Starting..."
        case .offline:
            return "Offline"
        case .unknown:
            return agentRunner.isOllamaReachable ? "Ready" : "Offline"
        }
    }

    private var museStatusIcon: String {
        switch agentRunner.backendState {
        case .ready:
            return "checkmark.circle"
        case .checking, .starting:
            return "clock"
        case .offline, .unknown:
            return agentRunner.isOllamaReachable ? "checkmark.circle" : "bolt.horizontal.circle"
        }
    }

    private var museEndpointDisplay: String {
        switch agentRunner.backendState {
        case .ready(_, _, let baseURL), .offline(_, let baseURL, _):
            if let url = URL(string: baseURL) {
                return MuseBackend.displayEndpoint(for: url)
            }
            if !baseURL.isEmpty {
                return baseURL
            }
        case .unknown, .checking, .starting:
            break
        }
        return MuseBackend.displayEndpoint(for: MuseBackend.environmentBaseURL)
    }

    private var museModelDisplay: String {
        if !agentRunner.selectedModelDisplayName.isEmpty {
            return agentRunner.selectedModelDisplayName
        }
        let formatted = MuseBackend.formatDisplayName(agentRunner.selectedModel)
        return formatted.isEmpty ? "No model detected" : formatted
    }

    private var museBackendCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "cpu")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)

                Text("Muse AI Backend")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)

                HStack(spacing: 4) {
                    Image(systemName: museStatusIcon)
                        .font(.system(size: 10, weight: .medium))
                    Text(museStatusLabel)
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
                    Task { await agentRunner.refreshModels() }
                } label: {
                    HStack(spacing: 5) {
                        if agentRunner.backendState == .checking {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        Text("Check Connection")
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
                .disabled(agentRunner.backendState == .checking)
                .accessibilityIdentifier("settings-check-muse-connection")
            }

            VStack(spacing: 6) {
                HStack {
                    Text("Active Model")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                    Spacer()
                    Text(museModelDisplay)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(theme.textPrimary)
                        .lineLimit(1)
                }

                Divider().overlay(theme.hairlineSubtle)

                HStack {
                    Text("Endpoint")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                    Spacer()
                    Text(museEndpointDisplay)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(theme.textPrimary)
                        .textSelection(.enabled)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.cardBackgroundSubtle)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
            )

            Text("Morph checks your local Muse server (muse-fast or Magnitude.app) read-only and never starts or spawns Muse automatically.")
                .font(.system(size: 11))
                .foregroundColor(theme.textTertiary)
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

    // MARK: - 2. NOCA & Virtual Computer Card

    private var nocaVirtualComputerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)

                Text("NOCA & Virtual Computer")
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
                Text("Isolated Virtual Computer · Never touches your real screen")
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

            Text("NVIDIA NOCA runs Morph's browser, terminal, files, and clipboard inside ~/.morph/node. Host-desktop control is locked off so Morph never moves your real cursor, reads your real screen, or uses your real clipboard.")
                .font(.system(size: 11.5))
                .foregroundColor(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Enable NOCA Virtual Computer tools")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.textPrimary)
                    Text("Primary grounded browser, terminal, files, and clipboard tools inside the Virtual Computer.")
                        .font(.system(size: 11))
                        .foregroundColor(theme.textTertiary)
                }
                Spacer(minLength: 8)
                Toggle(
                    "",
                    isOn: Binding(
                        get: { nocaStore.config.enabled },
                        set: { value in nocaStore.update { $0.enabled = value } }
                    )
                )
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("Enable NOCA Virtual Computer tools")
            }

            Divider().overlay(theme.hairlineSubtle)

            DisclosureGroup(isExpanded: $isAdvancedEndpointExpanded) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Leave blank to plan with your default local Muse backend. Optional API keys are read from MORPH_NOCA_API_KEY / NVIDIA_API_KEY and are never saved here.")
                        .font(.system(size: 11))
                        .foregroundColor(theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)

                    nocaField(
                        label: "Planner endpoint (optional OpenAI-compatible URL)",
                        text: $nocaBaseURL,
                        placeholder: "Leave blank for default Muse backend"
                    )
                    nocaField(
                        label: "Planner model (optional)",
                        text: $nocaPlannerModel,
                        placeholder: "Leave blank for default Muse backend"
                    )
                    nocaField(
                        label: "Executor model (optional)",
                        text: $nocaExecutorModel,
                        placeholder: "Defaults to planner model"
                    )
                    nocaField(
                        label: "External NOCA bridge URL (optional)",
                        text: $nocaBridgeURL,
                        placeholder: "Optional NVIDIA NOCA bridge (e.g. http://127.0.0.1:8080)"
                    )
                }
                .padding(.top, 8)
            } label: {
                HStack(spacing: 6) {
                    Text("Advanced Endpoint")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.textPrimary)
                    Spacer()
                    Text(nocaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Default Muse" : "Custom")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(theme.textTertiary)
                }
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

    private func loadNOCAFields() {
        let cfg = nocaStore.snapshotConfig()
        nocaBaseURL = cfg.baseURLString
        nocaPlannerModel = cfg.plannerModel
        nocaExecutorModel = cfg.executorModel
        nocaBridgeURL = cfg.externalBridgeURLString
        hasLoadedNOCAFields = true
    }

    private func scheduleNOCASave() {
        guard hasLoadedNOCAFields else { return }
        nocaSaveTask?.cancel()
        let baseURL = nocaBaseURL
        let plannerModel = nocaPlannerModel
        let executorModel = nocaExecutorModel
        let bridgeURL = nocaBridgeURL
        nocaSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            persistNOCAFields(
                baseURL: baseURL,
                plannerModel: plannerModel,
                executorModel: executorModel,
                bridgeURL: bridgeURL
            )
        }
    }

    private func flushNOCAFieldEdits() {
        guard hasLoadedNOCAFields else { return }
        nocaSaveTask?.cancel()
        nocaSaveTask = nil
        persistNOCAFields(
            baseURL: nocaBaseURL,
            plannerModel: nocaPlannerModel,
            executorModel: nocaExecutorModel,
            bridgeURL: nocaBridgeURL
        )
    }

    private func persistNOCAFields(
        baseURL: String,
        plannerModel: String,
        executorModel: String,
        bridgeURL: String
    ) {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPlanner = plannerModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedExecutor = executorModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBridge = bridgeURL.trimmingCharacters(in: .whitespacesAndNewlines)

        let current = nocaStore.snapshotConfig()
        guard current.baseURLString != trimmedBase
            || current.plannerModel != trimmedPlanner
            || current.executorModel != trimmedExecutor
            || current.externalBridgeURLString != trimmedBridge else {
            return
        }

        nocaStore.update { cfg in
            cfg.baseURLString = trimmedBase
            cfg.plannerModel = trimmedPlanner
            cfg.executorModel = trimmedExecutor
            cfg.externalBridgeURLString = trimmedBridge
        }
    }

    private func nocaField(label: String, text: Binding<String>, placeholder: String) -> some View {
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
                .onChange(of: text.wrappedValue) { _, _ in
                    scheduleNOCASave()
                }
                .onSubmit {
                    flushNOCAFieldEdits()
                }
        }
    }

    // MARK: - 3. Connectors List

    private var connectorsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Connectors")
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
                    .accessibilityLabel(connector.displayName)
            }

            if connector == .browserExtension && isEnabled {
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
            } else if isEnabled, let detailMessage = actionDetailMessage(for: status, connector: connector) {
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

    private func actionDetailMessage(for status: ConnectorStatus, connector: ConnectorID) -> String? {
        switch status {
        case .connected(let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if Self.zeroKeyConnectors.contains(connector) {
                return nil
            }
            if trimmed.caseInsensitiveCompare(connector.displayName) == .orderedSame {
                return nil
            }
            return trimmed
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

    // MARK: - 4. Google OAuth (Optional API Key)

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
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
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
