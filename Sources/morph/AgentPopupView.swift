import SwiftUI
import AppKit

/// Pure macOS Spotlight-style floating command bar (`⌘J`) for Morph.
public struct AgentPopupView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var agentRunner: AgentRunner
    @ObservedObject private var sandboxBrowser = MorphSandboxBrowser.shared
    @ObservedObject private var theme = MorphTheme.shared
    var onClose: () -> Void

    @State private var promptText: String = ""
    @State private var lastSubmittedGoal: String = ""
    @State private var isHoveringMiniComputer: Bool = false
    @State private var isHoveringLiveBar: Bool = false
    @State private var isHoveringSettingsButton: Bool = false
    @State private var isHoveringBackgroundButton: Bool = false
    @State private var isHoveringStopButton: Bool = false
    @State private var isHoveringSubmitButton: Bool = false
    @State private var isApprovalExpanded: Bool = false
    @State private var isErrorExpanded: Bool = false
    @State private var copiedAnswer: Bool = false
    @State private var isPulseActive: Bool = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var focusTask: Task<Void, Never>?
    @FocusState private var isPromptFocused: Bool

    public init(
        model: NotchModel,
        agentRunner: AgentRunner,
        onClose: @escaping () -> Void = {}
    ) {
        self.model = model
        self.agentRunner = agentRunner
        self.onClose = onClose
    }

    // MARK: - State Helpers

    private var isIdle: Bool {
        model.isAgentPopupIdle
    }

    public var body: some View {
        VStack(spacing: 0) {
            commandBar
                .frame(height: MorphController.agentPopupCompactHeight)

            if model.shouldShowOfflineBanner {
                Divider()
                    .overlay(theme.hairlineSubtle)

                backendStatusStrip
                    .frame(height: MorphController.agentPopupOfflineBannerHeight)
            }

            if !isIdle {
                Divider()
                    .overlay(theme.hairlineSubtle)

                activeContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(popupBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
        )
        .overlay(
            quickWorkflowShortcuts
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .preferredColorScheme(theme.mode == .system ? nil : (theme.isDark ? .dark : .light))
        .onAppear {
            handlePresentationChange(isPresented: model.isCommandBarPresented)
        }
        .onChange(of: model.isCommandBarPresented) { _, isPresented in
            handlePresentationChange(isPresented: isPresented)
        }
        .onChange(of: agentRunner.pendingApproval?.id) { _, _ in
            isApprovalExpanded = false
        }
        .onChange(of: agentRunner.isRunning) { _, isRunning in
            // Refresh the virtual-computer preview continuously while the
            // agent works (or awaits sign-in) and Spotlight is visible.
            sandboxBrowser.setLivePreviewEnabled((isRunning || agentRunner.isAwaitingSignIn) && model.isCommandBarPresented)
        }
        .onChange(of: agentRunner.isAwaitingSignIn) { _, isAwaiting in
            sandboxBrowser.setLivePreviewEnabled((agentRunner.isRunning || isAwaiting) && model.isCommandBarPresented)
        }
        .onExitCommand {
            dismissPopup()
        }
    }

    private func handlePresentationChange(isPresented: Bool) {
        if isPresented {
            if agentRunner.backendState.isOffline
                || agentRunner.backendState == .unknown
                || agentRunner.availableModels.isEmpty {
                Task { await agentRunner.refreshModels(autoStartIfNeeded: true) }
            } else if agentRunner.backendState.isReady {
                agentRunner.touchLauncherActivity()
            }
            sandboxBrowser.setLivePreviewEnabled(agentRunner.isRunning || agentRunner.isAwaitingSignIn)
            focusTask?.cancel()
            focusTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled, model.isCommandBarPresented else { return }
                isPromptFocused = true
            }
        } else {
            focusTask?.cancel()
            focusTask = nil
            copyResetTask?.cancel()
            copyResetTask = nil
            sandboxBrowser.setLivePreviewEnabled(false)
        }
    }

    // MARK: - Styling

    private var popupBackground: some View {
        ZStack {
            MorphVisualEffectBlur(
                material: .popover,
                blendingMode: .behindWindow,
                isDark: theme.isDark
            )
            theme.islandSurfaceColor.opacity(theme.islandBlurOpacity)
            theme.islandTopSheen
        }
    }

    @ViewBuilder
    private var quickWorkflowShortcuts: some View {
        if isIdle {
            HStack(spacing: 0) {
                ForEach(Array(NotchModel.defaultQuickWorkflows.enumerated()), id: \.element.id) { index, workflow in
                    if let key = KeyEquivalent(String(index + 1).first ?? "1") as KeyEquivalent? {
                        Button("") {
                            selectQuickWorkflow(workflow)
                        }
                        .keyboardShortcut(key, modifiers: .command)
                        .opacity(0)
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                    }
                }
            }
            .frame(width: 0, height: 0)
            .clipped()
        }
    }

    private func selectQuickWorkflow(_ workflow: QuickWorkflow) {
        promptText = model.applyQuickWorkflow(workflow)
        isPromptFocused = true
    }

    // MARK: - Command Bar

    @ViewBuilder
    private var commandBar: some View {
        if agentRunner.isRunning
            && agentRunner.pendingApproval == nil
            && !agentRunner.isAwaitingSignIn
            && (agentRunner.errorMessage?.isEmpty ?? true) {
            liveActivityCommandBar
        } else {
            promptCommandBar
        }
    }

    private var liveStatusSummary: String {
        if let activeStep = agentRunner.steps.last(where: { $0.status == .running }) {
            let label = AgentToolRegistry.humanReadableLabel(for: activeStep.toolName)
            let summary = activeStep.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            return summary.isEmpty ? "\(label)..." : "\(label) — \(summary)"
        }
        let phase = agentRunner.currentPhaseLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !phase.isEmpty {
            return phase.hasSuffix("...") ? phase : "\(phase)..."
        }
        return "Working..."
    }

    private var liveActivityCommandBar: some View {
        let primaryTextColor = theme.isDark
            ? Color(red: 0.961, green: 0.961, blue: 0.969)
            : theme.textPrimary

        return HStack(spacing: 10) {
            Circle()
                .fill(theme.liveActivityPulseColor)
                .frame(width: 6, height: 6)
                .shadow(color: theme.liveActivityPulseColor.opacity(0.65), radius: 5, x: 0, y: 0)
                .scaleEffect(isPulseActive ? 1.15 : 0.82)
                .opacity(isPulseActive ? 1.0 : 0.55)
                .onAppear {
                    isPulseActive = false
                    withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
                        isPulseActive = true
                    }
                }

            Text(liveStatusSummary)
                .font(.system(size: 14.5, weight: .regular))
                .foregroundColor(primaryTextColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if isHoveringLiveBar {
                    backgroundPillButton
                    stopButton(primaryTextColor: primaryTextColor)
                }

                settingsButton
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHoveringLiveBar = hovering
            }
        }
        .background(SpotlightDragHandle())
        .accessibilityIdentifier("spotlight-live-activity-pill")
    }

    private var promptCommandBar: some View {
        let hasPromptText = !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let primaryTextColor = theme.isDark
            ? Color(red: 0.961, green: 0.961, blue: 0.969)
            : theme.textPrimary

        return HStack(spacing: 0) {
            if let leadingIcon = statusLeadingIcon {
                leadingIcon
                    .padding(.trailing, 10)
            }

            TextField(
                "",
                text: $promptText,
                prompt: Text(isIdle ? "Ask Morph..." : "Ask Morph to do anything...")
                    .foregroundColor(theme.textTertiary)
            )
            .textFieldStyle(.plain)
            .font(.system(size: 14.5, weight: .regular))
            .foregroundColor(primaryTextColor)
            .focused($isPromptFocused)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("spotlight-prompt-field")
            .onSubmit {
                if !agentRunner.isRunning {
                    submitPrompt()
                }
            }

            HStack(spacing: 6) {
                if !isIdle {
                    backgroundPillButton
                }

                if agentRunner.isRunning {
                    stopButton(primaryTextColor: primaryTextColor)
                } else if !isIdle && !hasPromptText {
                    Button {
                        clearSession()
                    } label: {
                        Text("Clear")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(theme.textSecondary)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(theme.isDark ? Color.white.opacity(0.13) : theme.inactivePillBackground)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Clear results")
                    .accessibilityIdentifier("spotlight-clear-button")
                } else {
                    submitButton(hasPromptText: hasPromptText)
                }

                settingsButton
            }
            .padding(.leading, 8)
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        // Drag the bar by its chrome: this sits behind the text field and
        // buttons, so only empty padding / non-interactive chrome start a drag.
        .background(SpotlightDragHandle())
    }

    private func stopButton(primaryTextColor: Color) -> some View {
        Button {
            agentRunner.cancel()
        } label: {
            Image(systemName: "stop.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(primaryTextColor)
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(
                            theme.isDark
                            ? (isHoveringStopButton ? Color.white.opacity(0.24) : Color.white.opacity(0.16))
                            : (isHoveringStopButton ? theme.semanticError.opacity(0.28) : theme.semanticError.opacity(0.16))
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHoveringStopButton = hovering
            }
        }
        .help("Stop Morph (⌘.)")
        .accessibilityIdentifier("spotlight-stop-button")
    }

    private func submitButton(hasPromptText: Bool) -> some View {
        Button {
            submitPrompt()
        } label: {
            let activeFill = theme.isDark
                ? Color.white.opacity(isHoveringSubmitButton ? 1.0 : 0.92)
                : (isHoveringSubmitButton ? theme.activePillBackground.opacity(0.88) : theme.activePillBackground)
            let activeArrow = theme.isDark
                ? Color(red: 0.03, green: 0.03, blue: 0.04)
                : theme.activePillText
            let emptyFill = theme.isDark
                ? Color.white.opacity(0.14)
                : Color.black.opacity(0.10)
            let emptyArrow = theme.isDark
                ? Color.white.opacity(0.85)
                : theme.textPrimary

            Image(systemName: "arrow.up")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(hasPromptText ? activeArrow : emptyArrow)
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(hasPromptText ? activeFill : emptyFill)
                )
                .opacity(hasPromptText ? 1.0 : 0.35)
                .animation(.easeInOut(duration: 0.16), value: hasPromptText)
        }
        .buttonStyle(.plain)
        .disabled(!hasPromptText)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHoveringSubmitButton = hovering
            }
        }
        .help("Run Morph (Return)")
        .accessibilityLabel("Submit")
        .accessibilityIdentifier("spotlight-submit-button")
    }

    private var settingsButton: some View {
        Button {
            MorphController.shared?.presentConnectorsSettings()
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(
                    theme.isDark
                    ? (isHoveringSettingsButton ? Color.white.opacity(0.92) : Color.white.opacity(0.58))
                    : (isHoveringSettingsButton ? theme.textPrimary : theme.textSecondary)
                )
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(
                            isHoveringSettingsButton
                            ? theme.elevatedHoverBackground
                            : theme.inactivePillBackground
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHoveringSettingsButton = hovering
            }
        }
        .help("Settings (⌘,)")
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("spotlight-settings-button")
    }

    private var backgroundPillButton: some View {
        Button {
            dismissPopup()
        } label: {
            Text("Background")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(theme.isDark ? Color(red: 0.961, green: 0.961, blue: 0.969) : theme.textPrimary)
                .padding(.horizontal, 11)
                .frame(height: 26)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            theme.isDark
                            ? (isHoveringBackgroundButton ? Color.white.opacity(0.20) : Color.white.opacity(0.13))
                            : (isHoveringBackgroundButton ? theme.elevatedHoverBackground : theme.inactivePillBackground)
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHoveringBackgroundButton = hovering
            }
        }
        .help("Continue in background (Esc)")
        .accessibilityIdentifier("spotlight-background-button")
    }

    // MARK: - Backend Status Strip

    private var backendStatusStrip: some View {
        HStack(spacing: 8) {
            if agentRunner.backendState == .starting {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 12, height: 12)

                Text("Starting Morph...")
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundColor(theme.textSecondary)
                    .lineLimit(1)

                Spacer(minLength: 6)
            } else {
                Image(systemName: "bolt.horizontal.circle")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(theme.textSecondary)

                Text("Morph is offline")
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundColor(theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                Button("Retry") {
                    Task { await agentRunner.refreshModels(autoStartIfNeeded: true) }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(theme.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.inactivePillBackground)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                )
                .help("Retry connection")
                .accessibilityIdentifier("spotlight-offline-retry")

                Button("Settings") {
                    MorphController.shared?.presentConnectorsSettings()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(theme.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.inactivePillBackground)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                )
                .help("Open Settings (⌘,)")
                .accessibilityIdentifier("spotlight-offline-settings")
            }
        }
        .padding(.horizontal, 16)
        .background(theme.cardBackgroundSubtle)
    }

    private var statusLeadingIcon: AnyView? {
        if agentRunner.pendingApproval != nil {
            return AnyView(
                Image(systemName: "exclamationmark.shield")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(theme.semanticWarning)
                    .frame(width: 16, height: 16)
            )
        } else if agentRunner.isAwaitingSignIn {
            return AnyView(
                Image(systemName: "lock.circle")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .frame(width: 16, height: 16)
                    .help("Paused — sign in inside Virtual Computer to continue")
                    .accessibilityIdentifier("spotlight-awaiting-signin-icon")
            )
        }
        return nil
    }

    // MARK: - Actions

    private func submitPrompt() {
        let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !agentRunner.isRunning else { return }
        lastSubmittedGoal = trimmed
        _ = agentRunner.submit(goal: trimmed)
        if UserDefaults.standard.bool(forKey: "morph.autoHideOnSubmit") {
            dismissPopup()
        }
    }

    private func retryFromError() {
        Task { @MainActor in
            if agentRunner.backendState.isOffline || agentRunner.availableModels.isEmpty {
                await agentRunner.refreshModels(autoStartIfNeeded: true)
            }
            guard agentRunner.backendState.isReady else { return }
            let goalToRun = lastSubmittedGoal.isEmpty
                ? promptText.trimmingCharacters(in: .whitespacesAndNewlines)
                : lastSubmittedGoal
            if !goalToRun.isEmpty && !agentRunner.isRunning {
                _ = agentRunner.submit(goal: goalToRun)
            }
        }
    }

    private func clearSession() {
        agentRunner.clear()
        promptText = ""
        lastSubmittedGoal = ""
        isApprovalExpanded = false
        isErrorExpanded = false
        isPromptFocused = true
    }

    /// Dismisses the Spotlight bar without cancelling an active background Morph task.
    private func dismissPopup() {
        if let controller = MorphController.shared {
            controller.dismissAgentPopup()
        } else {
            onClose()
        }
    }

    // MARK: - Active Execution View

    private var activeContent: some View {
        let hasAnswer = !(agentRunner.finalAnswer?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return VStack(spacing: 0) {
            if !agentRunner.steps.isEmpty && (agentRunner.isRunning || !hasAnswer) {
                stepReceiptsRow
                if agentRunner.pendingApproval != nil || agentRunner.errorMessage != nil || shouldShowMiniBrowserBar || hasAnswer {
                    Divider().overlay(theme.hairlineSubtle)
                }
            }

            if let approval = agentRunner.pendingApproval {
                inlineApprovalRow(approval)
                if agentRunner.errorMessage != nil || shouldShowMiniBrowserBar || hasAnswer {
                    Divider().overlay(theme.hairlineSubtle)
                }
            }

            if let error = agentRunner.errorMessage, !error.isEmpty {
                inlineErrorRow(error)
                if shouldShowMiniBrowserBar || hasAnswer {
                    Divider().overlay(theme.hairlineSubtle)
                }
            }

            if shouldShowMiniBrowserBar {
                miniBrowserCard
                if hasAnswer {
                    Divider().overlay(theme.hairlineSubtle)
                }
            }

            if let answer = agentRunner.finalAnswer,
               !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ScrollView {
                    finalAnswerView(answer)
                        .id("final-answer")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var stepReceiptsRow: some View {
        let recentSteps = Array(agentRunner.steps.suffix(3))
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(recentSteps) { step in
                HStack(spacing: 8) {
                    stepStatusIcon(step.status)
                    Text(AgentToolRegistry.humanReadableLabel(for: step.toolName))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.textPrimary)
                        .lineLimit(1)

                    if !step.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(step.summary)
                            .font(.system(size: 11.5))
                            .foregroundColor(theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 6)

                    if let ms = step.durationMs, ms > 0 {
                        Text(ms >= 1000 ? String(format: "%.1fs", Double(ms) / 1000.0) : "\(ms)ms")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundColor(theme.textTertiary)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, theme.rowVerticalPadding)
        .accessibilityIdentifier("spotlight-step-receipts")
    }

    @ViewBuilder
    private func stepStatusIcon(_ status: AgentStepStatus) -> some View {
        switch status {
        case .running:
            ProgressView()
                .controlSize(.mini)
                .frame(width: 12, height: 12)
        case .succeeded:
            Image(systemName: "checkmark")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(theme.textSecondary)
                .frame(width: 12, height: 12)
        case .failed, .denied:
            Image(systemName: "xmark")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(theme.semanticError)
                .frame(width: 12, height: 12)
        case .pendingApproval:
            Image(systemName: "exclamationmark.shield")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(theme.semanticWarning)
                .frame(width: 12, height: 12)
        }
    }

    private var shouldShowMiniBrowserBar: Bool {
        model.hasVirtualComputerPreview
    }

    private var miniBrowserCard: some View {
        let displayURL = sandboxBrowser.displayURLString
        let cleanHost: String? = {
            guard !sandboxBrowser.isShowingHomeScreen,
                  let raw = sandboxBrowser.currentURL,
                  let host = URL(string: raw)?.host?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !host.isEmpty else {
                return nil
            }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }()

        let titleText: String = {
            if !sandboxBrowser.isShowingHomeScreen,
               let title = sandboxBrowser.pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty,
               title != "Morph Virtual Computer" {
                return title
            }
            if let cleanHost {
                return cleanHost
            }
            return "Virtual Computer"
        }()

        let subtitleDomain: String? = {
            guard let cleanHost,
                  cleanHost.caseInsensitiveCompare(titleText) != .orderedSame else {
                return nil
            }
            return cleanHost
        }()

        let isPausedForSignIn = agentRunner.isAwaitingSignIn
            || sandboxBrowser.needsUserSignIn
            || sandboxBrowser.isSignInHandoffPending

        let liveTickerText: String = {
            if isPausedForSignIn {
                return "Sign in to continue"
            }
            let status = sandboxBrowser.liveStatusText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !status.isEmpty {
                return status
            }
            if sandboxBrowser.isBusy {
                return displayURL.isEmpty ? "Working in Virtual Computer..." : "Open \(displayURL)"
            }
            return ""
        }()

        let isLiveActive = sandboxBrowser.isLivePreviewActive || sandboxBrowser.isBusy || (agentRunner.isRunning && !isPausedForSignIn)
        let hasPreviewFrame = (sandboxBrowser.lastSnapshotImage != nil && !sandboxBrowser.isShowingHomeScreen)
            || agentRunner.isRunning
            || sandboxBrowser.isBusy
            || isPausedForSignIn
            || sandboxBrowser.isVirtualComputerVisible

        return VStack(alignment: .leading, spacing: 8) {
            // Clean Dots / Claude Duet header: live status indicator + page title/domain + prominent Eye toggle + collapse chevron.
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    if sandboxBrowser.isBusy && !isPausedForSignIn {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 10, height: 10)
                    } else {
                        Circle()
                            .fill(isLiveActive ? theme.textPrimary : theme.textTertiary)
                            .frame(width: 6, height: 6)
                    }

                    Text(titleText)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(theme.textPrimary)
                        .lineLimit(1)

                    if let subtitleDomain {
                        Text(subtitleDomain)
                            .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                            .foregroundColor(theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 8)

                Button {
                    sandboxBrowser.setVirtualComputerVisible(!sandboxBrowser.isVirtualComputerVisible)
                } label: {
                    Image(systemName: sandboxBrowser.isVirtualComputerVisible ? "eye.fill" : "eye")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(sandboxBrowser.isVirtualComputerVisible ? theme.activePillText : theme.textSecondary)
                        .frame(width: 22, height: 22)
                        .background(
                            Circle()
                                .fill(sandboxBrowser.isVirtualComputerVisible ? theme.activePillBackground : theme.inactivePillBackground)
                        )
                }
                .buttonStyle(.plain)
                .help(sandboxBrowser.isVirtualComputerVisible
                      ? "Minimize Virtual Computer"
                      : "Expand Virtual Computer")
                .accessibilityLabel(sandboxBrowser.isVirtualComputerVisible
                                    ? "Minimize Virtual Computer"
                                    : "Expand Virtual Computer")
                .accessibilityIdentifier("miniComputerEyeButton")

                if hasPreviewFrame {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            model.isBrowserPreviewExpanded.toggle()
                        }
                    } label: {
                        Image(systemName: model.isBrowserPreviewExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(theme.textSecondary)
                            .frame(width: 22, height: 22)
                            .background(
                                Circle()
                                    .fill(theme.inactivePillBackground)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(model.isBrowserPreviewExpanded ? "Collapse Virtual Computer preview" : "Expand Virtual Computer preview")
                }
            }
            .frame(height: 24)

            // Framed 16:10 live miniature Virtual Computer screen viewport.
            // Only hovering and clicking the Eye symbol opens the larger Virtual Computer window.
            if model.isBrowserPreviewExpanded && hasPreviewFrame {
                ZStack {
                    theme.canvasSecondary

                    if let snapshot = sandboxBrowser.lastSnapshotImage, !sandboxBrowser.isShowingHomeScreen {
                        Image(nsImage: snapshot)
                            .resizable()
                            .aspectRatio(16.0 / 10.0, contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if sandboxBrowser.isVirtualComputerVisible {
                        VStack(spacing: 6) {
                            Image(systemName: "macwindow")
                                .font(.system(size: 18, weight: .regular))
                                .foregroundColor(theme.textSecondary)
                            Text("Viewing in larger Virtual Computer")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(theme.textSecondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        VStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(liveTickerText.isEmpty ? "Starting Virtual Computer..." : liveTickerText)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(theme.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    if !liveTickerText.isEmpty {
                        VStack {
                            Spacer()
                            HStack {
                                HStack(spacing: 6) {
                                    if isPausedForSignIn {
                                        Image(systemName: "lock.circle")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundColor(theme.textPrimary)
                                    } else {
                                        Circle()
                                            .fill(theme.textPrimary)
                                            .frame(width: 5, height: 5)
                                    }

                                    Text(liveTickerText)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundColor(theme.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(.ultraThinMaterial, in: Capsule(style: .continuous))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                                )
                                .padding(8)
                                Spacer()
                            }
                        }
                    }

                    if isHoveringMiniComputer {
                        Button {
                            sandboxBrowser.setVirtualComputerVisible(!sandboxBrowser.isVirtualComputerVisible)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: sandboxBrowser.isVirtualComputerVisible ? "eye.fill" : "eye")
                                    .font(.system(size: 12, weight: .semibold))
                                Text(sandboxBrowser.isVirtualComputerVisible ? "Minimize" : "Expand")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .foregroundColor(theme.activePillText)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(theme.activePillBackground.opacity(0.92))
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                            )
                            .shadow(color: theme.windowShadow.opacity(0.35), radius: 8, y: 3)
                        }
                        .buttonStyle(.plain)
                        .help(sandboxBrowser.isVirtualComputerVisible
                              ? "Minimize Virtual Computer"
                              : "Expand Virtual Computer")
                        .accessibilityIdentifier("miniComputerHoverEyeButton")
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 208)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                )
                .onHover { hovering in
                    withAnimation(.easeInOut(duration: 0.14)) {
                        isHoveringMiniComputer = hovering
                    }
                }
                .accessibilityIdentifier("miniComputerViewport")
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }

            // Full-width monochrome sign-in pause/resume sub-banner directly below the mini-computer frame.
            if isPausedForSignIn {
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.exclamationmark")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.textPrimary)

                    Text("Sign in required to continue")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(theme.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    Button {
                        sandboxBrowser.beginSignInHandoff()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "eye")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("Open & Sign In")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundColor(theme.textPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.cardBackgroundElevated)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Open the larger Virtual Computer window on the login page")
                    .accessibilityIdentifier("spotlight-signin-begin")

                    Button {
                        Task { _ = await sandboxBrowser.completeSignInHandoff() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Done Signing In")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundColor(theme.activePillText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.activePillBackground)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Resume Morph after signing in inside the Virtual Computer")
                    .accessibilityIdentifier("spotlight-signin-done")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.cardBackgroundSubtle)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .clipped()
        .animation(.easeOut(duration: 0.20), value: model.isBrowserPreviewExpanded)
    }

    // MARK: - Approval Bar

    private func inlineApprovalRow(_ approval: AgentApprovalRequest) -> some View {
        let details = approval.argumentsSummary.isEmpty ? approval.reason : approval.argumentsSummary
        let label = AgentToolRegistry.humanReadableLabel(for: approval.toolName)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(label)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)

                Spacer(minLength: 8)

                if !details.isEmpty {
                    Button {
                        isApprovalExpanded.toggle()
                    } label: {
                        Image(systemName: isApprovalExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(theme.textSecondary)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 10) {
                if !details.isEmpty {
                    Text(details)
                        .font(.system(size: 11.5))
                        .foregroundColor(theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 8)

                Button("Deny") {
                    agentRunner.denyPending()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(theme.inactivePillText)
                .padding(.horizontal, 11)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.inactivePillBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                )
                .accessibilityIdentifier("spotlight-deny-button")

                Button("Approve") {
                    agentRunner.approvePending()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(theme.activePillText)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.activePillBackground)
                )
                .accessibilityIdentifier("spotlight-approve-button")
            }

            if isApprovalExpanded && !details.isEmpty {
                ScrollView {
                    Text(details)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(theme.textPrimary.opacity(0.86))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 100)
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(theme.cardBackgroundSubtle)
    }

    // MARK: - Error Row

    private func inlineErrorRow(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Button {
                isErrorExpanded.toggle()
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Circle()
                        .fill(theme.semanticError)
                        .frame(width: 6, height: 6)
                        .padding(.top, 5)
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundColor(theme.textPrimary)
                        .textSelection(.enabled)
                        .lineLimit(isErrorExpanded ? nil : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                Button("Retry") {
                    retryFromError()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(theme.textPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.inactivePillBackground)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                )
                .accessibilityIdentifier("spotlight-error-retry")

                Button("Settings") {
                    MorphController.shared?.presentConnectorsSettings()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(theme.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.inactivePillBackground)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                )
                .accessibilityIdentifier("spotlight-error-settings")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    // MARK: - Final Answer

    private func finalAnswerView(_ answer: String) -> some View {
        let elapsed = agentRunner.formattedElapsedTime
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Answer")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(theme.textTertiary)

                if !elapsed.isEmpty && !agentRunner.isRunning {
                    Text("· \(elapsed)")
                        .font(.system(size: 11, weight: .regular))
                        .monospacedDigit()
                        .foregroundColor(theme.textTertiary)
                }

                Spacer()

                Button {
                    if promptText.trimmingCharacters(in: .whitespacesAndNewlines) == lastSubmittedGoal {
                        promptText = ""
                    }
                    isPromptFocused = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.turn.down.left")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Follow up")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(theme.textSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(
                        Capsule(style: .continuous)
                            .fill(theme.inactivePillBackground)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("Ask a follow-up question")
                .accessibilityIdentifier("spotlight-followup-answer")

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(answer, forType: .string)
                    copiedAnswer = true
                    copyResetTask?.cancel()
                    copyResetTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        guard !Task.isCancelled else { return }
                        copiedAnswer = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copiedAnswer ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(copiedAnswer ? "Copied" : "Copy")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(copiedAnswer ? theme.textPrimary : theme.textSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(
                        Capsule(style: .continuous)
                            .fill(theme.inactivePillBackground)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("spotlight-copy-answer")
            }

            MarkdownAnswerView(markdown: answer, theme: theme)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, theme.rowVerticalPadding + 3)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(theme.cardBackgroundSubtle)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(theme.hairlineSubtle, lineWidth: 0.75)
        )
        .padding(.horizontal, 12)
        .padding(.vertical, theme.rowVerticalPadding)
    }
}

// MARK: - Block Markdown Renderer

private struct MarkdownAnswerView: View {
    let markdown: String
    @ObservedObject var theme: MorphTheme

    private enum Block {
        case heading(level: Int, text: String)
        case bullet(text: String)
        case numbered(prefix: String, text: String)
        case code(String)
        case paragraph(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(parseBlocks(markdown).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: Block) -> some View {
        switch block {
        case let .heading(level, text):
            inlineText(text)
                .font(.system(size: level <= 1 ? 15 : (level == 2 ? 14 : 13.5), weight: .semibold))
                .foregroundColor(theme.textPrimary)
                .padding(.top, 2)
        case let .bullet(text):
            HStack(alignment: .top, spacing: 8) {
                Text("•")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(theme.textSecondary)
                inlineText(text)
                    .font(.system(size: 13.5, weight: .regular))
                    .lineSpacing(3.5)
                    .foregroundColor(theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case let .numbered(prefix, text):
            HStack(alignment: .top, spacing: 6) {
                Text(prefix)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(theme.textSecondary)
                    .monospacedDigit()
                inlineText(text)
                    .font(.system(size: 13.5, weight: .regular))
                    .lineSpacing(3.5)
                    .foregroundColor(theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case let .code(code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(theme.textPrimary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(theme.surfaceInset)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
            )
        case let .paragraph(text):
            inlineText(text)
                .font(.system(size: 13.5, weight: .regular))
                .lineSpacing(4)
                .foregroundColor(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func inlineText(_ raw: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: raw,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(raw)
    }

    private func parseBlocks(_ input: String) -> [Block] {
        let lines = input.components(separatedBy: .newlines)
        var blocks: [Block] = []
        var paragraphBuffer: [String] = []
        var codeBuffer: [String] = []
        var inCodeBlock = false

        func flushParagraph() {
            let joined = paragraphBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.paragraph(joined))
            }
            paragraphBuffer.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCodeBlock {
                    blocks.append(.code(codeBuffer.joined(separator: "\n")))
                    codeBuffer.removeAll()
                    inCodeBlock = false
                } else {
                    flushParagraph()
                    inCodeBlock = true
                }
                continue
            }

            if inCodeBlock {
                codeBuffer.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if trimmed.hasPrefix("### ") {
                flushParagraph()
                blocks.append(.heading(level: 3, text: String(trimmed.dropFirst(4))))
            } else if trimmed.hasPrefix("## ") {
                flushParagraph()
                blocks.append(.heading(level: 2, text: String(trimmed.dropFirst(3))))
            } else if trimmed.hasPrefix("# ") {
                flushParagraph()
                blocks.append(.heading(level: 1, text: String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                flushParagraph()
                blocks.append(.bullet(text: String(trimmed.dropFirst(2))))
            } else if let dotRange = trimmed.range(of: ". "),
                      dotRange.lowerBound > trimmed.startIndex,
                      trimmed[..<dotRange.lowerBound].allSatisfy(\.isNumber) {
                flushParagraph()
                let prefix = String(trimmed[..<dotRange.upperBound]).trimmingCharacters(in: .whitespaces)
                let body = String(trimmed[dotRange.upperBound...])
                blocks.append(.numbered(prefix: prefix, text: body))
            } else {
                paragraphBuffer.append(line)
            }
        }

        if inCodeBlock && !codeBuffer.isEmpty {
            blocks.append(.code(codeBuffer.joined(separator: "\n")))
        }
        flushParagraph()
        return blocks
    }
}

// MARK: - Tool Presentation Metadata

enum ToolPresentation {
    struct Metadata: Equatable {
        let label: String
        let icon: String
    }

    static func metadata(for toolName: String) -> Metadata {
        switch toolName {
        // Primary Virtual Computer tools
        case "noca_open":
            return Metadata(label: "Open Page", icon: "globe")
        case "noca_observe":
            return Metadata(label: "Observe", icon: "eye")
        case "noca_click":
            return Metadata(label: "Click", icon: "cursorarrow.click")
        case "noca_type":
            return Metadata(label: "Type", icon: "keyboard")
        case "noca_key":
            return Metadata(label: "Press Key", icon: "command")
        case "noca_scroll":
            return Metadata(label: "Scroll", icon: "arrow.up.arrow.down")
        case "noca_back":
            return Metadata(label: "Go Back", icon: "chevron.backward")
        case "noca_forward":
            return Metadata(label: "Go Forward", icon: "chevron.forward")
        case "noca_wait":
            return Metadata(label: "Wait", icon: "clock")
        case "noca_snapshot":
            return Metadata(label: "Snapshot", icon: "camera.viewfinder")
        case "noca_terminal":
            return Metadata(label: "Terminal", icon: "terminal")
        case "noca_file_read":
            return Metadata(label: "Read File", icon: "doc.text")
        case "noca_file_write":
            return Metadata(label: "Write File", icon: "square.and.pencil")
        case "noca_file_list":
            return Metadata(label: "List Files", icon: "folder")
        case "noca_clipboard_read":
            return Metadata(label: "Read Clipboard", icon: "doc.on.clipboard")
        case "noca_clipboard_write":
            return Metadata(label: "Write Clipboard", icon: "doc.on.clipboard.fill")
        case "noca_drag":
            return Metadata(label: "Drag", icon: "hand.draw")

        // Second Brain & subtask tools
        case "brain_remember":
            return Metadata(label: "Save Memory", icon: "brain.head.profile")
        case "brain_recall":
            return Metadata(label: "Recall Memory", icon: "magnifyingglass")
        case "brain_forget":
            return Metadata(label: "Forget Memory", icon: "trash")
        case "brain_list":
            return Metadata(label: "List Memories", icon: "list.bullet.rectangle")
        case "delegate_subtask":
            return Metadata(label: "Subtask", icon: "arrow.triangle.branch")

        // Legacy browser & isolation-gated host tools
        case "read_screen_vision":
            return Metadata(label: "Screen Vision", icon: "eye")
        case "get_screen_context":
            return Metadata(label: "Screen Context", icon: "macwindow")
        case "inspect_ui_elements":
            return Metadata(label: "Inspect UI", icon: "square.dashed")
        case "read_browser_page":
            return Metadata(label: "Active Browser", icon: "safari")
        case "main_browser_click":
            return Metadata(label: "Main Browser Click", icon: "cursorarrow.click")
        case "main_browser_type":
            return Metadata(label: "Main Browser Type", icon: "keyboard")
        case "browser_open":
            return Metadata(label: "Open Page", icon: "globe")
        case "browser_read":
            return Metadata(label: "Read Page", icon: "doc.text.magnifyingglass")
        case "browser_click":
            return Metadata(label: "Browser Click", icon: "cursorarrow.click")
        case "browser_type":
            return Metadata(label: "Browser Type", icon: "keyboard")
        case "browser_scroll":
            return Metadata(label: "Browser Scroll", icon: "arrow.up.arrow.down")
        case "browser_back":
            return Metadata(label: "Browser Back", icon: "chevron.backward")
        case "browser_press_key":
            return Metadata(label: "Browser Key", icon: "keyboard")
        case "browser_wait":
            return Metadata(label: "Browser Wait", icon: "clock")
        case "browser_snapshot":
            return Metadata(label: "Browser Snapshot", icon: "camera.viewfinder")
        case "run_shell":
            return Metadata(label: "Run Shell", icon: "terminal")
        case "clipboard_read":
            return Metadata(label: "Read Clipboard", icon: "doc.on.clipboard")
        case "clipboard_write":
            return Metadata(label: "Write Clipboard", icon: "doc.on.clipboard.fill")
        case "open_app":
            return Metadata(label: "Open App", icon: "app.badge")
        case "open_url":
            return Metadata(label: "Open URL", icon: "link")
        case "compose_email":
            return Metadata(label: "Compose Email", icon: "envelope")
        case "mouse_move", "mouse_click", "mouse_drag":
            return Metadata(label: "Mouse Action", icon: "cursorarrow")
        case "scroll":
            return Metadata(label: "Scroll", icon: "arrow.up.arrow.down")
        case "type_text":
            return Metadata(label: "Type Text", icon: "keyboard")
        case "press_key":
            return Metadata(label: "Press Key", icon: "command")
        default:
            if toolName.hasPrefix("noca_") {
                return Metadata(label: "Virtual Computer", icon: "desktopcomputer")
            }
            return Metadata(label: toolName, icon: "wrench.and.screwdriver")
        }
    }
}
