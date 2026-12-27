import SwiftUI
import AppKit

/// Pure macOS Spotlight-style floating command bar (`⌘⇧M`) for Morph.
public struct AgentPopupView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var agentRunner: AgentRunner
    @ObservedObject private var sandboxBrowser = MorphSandboxBrowser.shared
    @ObservedObject private var theme = MorphTheme.shared
    var onClose: () -> Void

    @State private var promptText: String = ""
    @State private var lastSubmittedGoal: String = ""
    @State private var expandedStepIDs: Set<UUID> = []
    @State private var isApprovalExpanded: Bool = false
    @State private var isErrorExpanded: Bool = false
    @State private var copiedAnswer: Bool = false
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

                museOfflineStrip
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
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(theme.hairlineBorder, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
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
            // agent works and Spotlight is visible.
            sandboxBrowser.setLivePreviewEnabled(isRunning && model.isCommandBarPresented)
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
                Task { await agentRunner.refreshModels() }
            }
            sandboxBrowser.setLivePreviewEnabled(agentRunner.isRunning)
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
            VisualEffectBlur(
                material: theme.isDark ? .hudWindow : .popover,
                blendingMode: .behindWindow,
                isDark: theme.isDark
            )
            theme.canvasBackground.opacity(theme.isDark ? 0.84 : 0.90)
        }
    }

    // MARK: - Command Bar

    private var commandBar: some View {
        HStack(spacing: 10) {
            statusLeadingIcon

            TextField("Ask Morph to do anything...", text: $promptText)
                .textFieldStyle(.plain)
                .font(.system(size: 15.5, weight: .regular))
                .foregroundColor(theme.textPrimary)
                .focused($isPromptFocused)
                .accessibilityIdentifier("spotlight-prompt-field")
                .onSubmit {
                    if !agentRunner.isRunning {
                        submitPrompt()
                    }
                }

            if agentRunner.isRunning {
                Text("Esc to hide")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(theme.textTertiary)

                Button {
                    agentRunner.cancel()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text("Stop")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(theme.textPrimary)
                    .padding(.horizontal, 9)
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
                .buttonStyle(.plain)
                .help("Stop Morph (⌘.)")
                .accessibilityIdentifier("spotlight-stop-button")
            } else if !isIdle {
                Button {
                    clearSession()
                } label: {
                    Text("Clear")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.inactivePillBackground)
                        )
                }
                .buttonStyle(.plain)
                .help("Clear results")
                .accessibilityIdentifier("spotlight-clear-button")
            }

            virtualComputerButton

            settingsButton
        }
        .padding(.horizontal, 16)
        // Drag the bar by its chrome: this sits behind the text field and
        // buttons, so only empty padding / the status icon start a drag.
        .background(SpotlightDragHandle())
    }

    // MARK: - Muse Offline Strip

    private var museOfflineStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "bolt.horizontal.circle")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(theme.textSecondary)

            Text("Muse is not running — start Muse (muse-fast or Magnitude) to run tasks")
                .font(.system(size: 11.5, weight: .regular))
                .foregroundColor(theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 6)

            Button("Retry") {
                Task { await agentRunner.refreshModels() }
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
            .help("Check Muse connection")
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
        .padding(.horizontal, 16)
        .background(theme.cardBackgroundSubtle)
    }

    @ViewBuilder
    private var statusLeadingIcon: some View {
        if agentRunner.pendingApproval != nil {
            Image(systemName: "exclamationmark.shield")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(theme.semanticWarning)
                .frame(width: 16, height: 16)
        } else if agentRunner.isRunning {
            ProgressView()
                .controlSize(.small)
                .frame(width: 16, height: 16)
        } else {
            Image(systemName: "sparkles")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(theme.textSecondary)
                .frame(width: 16, height: 16)
        }
    }

    /// Eye toggle for Morph's virtual computer: opens the isolated
    /// mini-computer (`MorphSandboxBrowser`) live in its own window so
    /// the user can watch the agent work without the agent ever
    /// touching their real screen or browser.
    private var virtualComputerButton: some View {
        Button {
            sandboxBrowser.setVirtualComputerVisible(!sandboxBrowser.isVirtualComputerVisible)
        } label: {
            Image(systemName: sandboxBrowser.isVirtualComputerVisible ? "eye.fill" : "eye")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(sandboxBrowser.isVirtualComputerVisible ? theme.textPrimary : theme.textTertiary)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
                .background(
                    Circle()
                        .fill(sandboxBrowser.isVirtualComputerVisible ? theme.cardBackgroundElevated : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(sandboxBrowser.isVirtualComputerVisible
              ? "Hide Morph's virtual computer"
              : "Watch Morph's virtual computer")
        .accessibilityLabel("Virtual computer")
        .accessibilityIdentifier("spotlight-virtual-computer-toggle")
    }

    private var settingsButton: some View {
        Button {
            MorphController.shared?.presentConnectorsSettings()
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(theme.textTertiary)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Settings (⌘,)")
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("spotlight-settings-button")
    }

    // MARK: - Actions

    private func submitPrompt() {
        let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !agentRunner.isRunning else { return }
        lastSubmittedGoal = trimmed
        expandedStepIDs.removeAll()
        _ = agentRunner.submit(goal: trimmed)
    }

    private func retryFromError() {
        Task { @MainActor in
            if agentRunner.backendState.isOffline || agentRunner.availableModels.isEmpty {
                await agentRunner.refreshModels()
            }
            guard agentRunner.backendState.isReady else { return }
            let goalToRun = lastSubmittedGoal.isEmpty
                ? promptText.trimmingCharacters(in: .whitespacesAndNewlines)
                : lastSubmittedGoal
            if !goalToRun.isEmpty && !agentRunner.isRunning {
                expandedStepIDs.removeAll()
                _ = agentRunner.submit(goal: goalToRun)
            }
        }
    }

    private func clearSession() {
        agentRunner.clear()
        promptText = ""
        lastSubmittedGoal = ""
        expandedStepIDs.removeAll()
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
        VStack(spacing: 0) {
            if let approval = agentRunner.pendingApproval {
                inlineApprovalRow(approval)
                Divider().overlay(theme.hairlineSubtle)
            }

            if let error = agentRunner.errorMessage, !error.isEmpty {
                inlineErrorRow(error)
                Divider().overlay(theme.hairlineSubtle)
            }

            if shouldShowMiniBrowserBar {
                miniBrowserCard
                Divider().overlay(theme.hairlineSubtle)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if agentRunner.isRunning && agentRunner.steps.isEmpty {
                            planningRow
                                .id("planning-row")
                        }

                        ForEach(agentRunner.steps) { step in
                            stepRow(step)
                                .id(step.id)
                        }

                        if let answer = agentRunner.finalAnswer, !answer.isEmpty {
                            finalAnswerView(answer)
                                .id("final-answer")
                        }
                    }
                    .padding(.vertical, 6)
                }
                .onChange(of: agentRunner.steps.count) { _, _ in
                    if let last = agentRunner.steps.last {
                        withAnimation(.easeOut(duration: 0.16)) {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: agentRunner.finalAnswer) { _, newValue in
                    if newValue != nil {
                        withAnimation(.easeOut(duration: 0.16)) {
                            proxy.scrollTo("final-answer", anchor: .bottom)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var planningRow: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.mini)
                .frame(width: 14, height: 14)

            Text("Planning in Virtual Computer...")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(theme.textSecondary)

            Spacer(minLength: 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityIdentifier("spotlight-planning-row")
    }

    private var shouldShowMiniBrowserBar: Bool {
        model.hasVirtualComputerPreview
    }

    private var miniBrowserCard: some View {
        let titleText: String = {
            if !sandboxBrowser.isShowingHomeScreen,
               let title = sandboxBrowser.pageTitle,
               !title.isEmpty {
                return title
            }
            return "Morph Virtual Computer"
        }()

        let displayURL = sandboxBrowser.displayURLString
        let hasValidURL = !displayURL.isEmpty
        let showSignInBanner = sandboxBrowser.isSignInHandoffPending
            || (sandboxBrowser.needsUserSignIn && hasValidURL)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 9.5, weight: .medium))
                    Text("Virtual Computer")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundColor(theme.badgeText)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.badgeBackground)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                )

                Text(titleText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .lineLimit(1)

                if hasValidURL {
                    Text(displayURL)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                if sandboxBrowser.isBusy {
                    ProgressView()
                        .controlSize(.mini)
                }

                if sandboxBrowser.isLivePreviewActive {
                    Text("LIVE")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(theme.textPrimary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.inactivePillBackground)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                        )
                }

                Button {
                    sandboxBrowser.setVirtualComputerVisible(!sandboxBrowser.isVirtualComputerVisible)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: sandboxBrowser.isVirtualComputerVisible ? "eye.fill" : "eye")
                            .font(.system(size: 9.5, weight: .medium))
                        Text(sandboxBrowser.isVirtualComputerVisible ? "Hide" : "Watch")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundColor(sandboxBrowser.isVirtualComputerVisible ? theme.textPrimary : theme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(sandboxBrowser.isVirtualComputerVisible ? theme.cardBackgroundElevated : theme.inactivePillBackground)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("Watch the agent work live inside Morph's virtual computer")

                if (sandboxBrowser.lastSnapshotImage != nil && !sandboxBrowser.isShowingHomeScreen) || sandboxBrowser.isBusy {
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

            // Full-width 1-step sign-in sub-banner below the header so buttons never clip at 560pt width.
            if showSignInBanner {
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.exclamationmark")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.semanticWarning)

                    Text(sandboxBrowser.isSignInHandoffPending
                         ? "Finish signing in inside the Virtual Computer window, then confirm."
                         : "Sign in required inside Morph's isolated Virtual Computer.")
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundColor(theme.textPrimary)
                        .lineLimit(2)

                    Spacer(minLength: 8)

                    if sandboxBrowser.isSignInHandoffPending {
                        Button {
                            Task { _ = await sandboxBrowser.completeSignInHandoff() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle")
                                    .font(.system(size: 10, weight: .medium))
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
                        .help("Confirm sign-in inside Morph's Virtual Computer")
                        .accessibilityIdentifier("spotlight-signin-done")
                    } else {
                        Button {
                            sandboxBrowser.beginSignInHandoff()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "desktopcomputer")
                                    .font(.system(size: 10, weight: .medium))
                                Text("Sign In in Virtual Computer")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundColor(theme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(theme.cardBackgroundElevated)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(theme.semanticWarning.opacity(0.65), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .help("Open this page in Morph's isolated Virtual Computer to sign in")
                        .accessibilityIdentifier("spotlight-signin-begin")
                    }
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

            if model.isBrowserPreviewExpanded {
                if let snapshot = sandboxBrowser.lastSnapshotImage, !sandboxBrowser.isShowingHomeScreen {
                    ZStack {
                        theme.canvasSecondary

                        Image(nsImage: snapshot)
                            .resizable()
                            .aspectRatio(16.0 / 10.0, contentMode: .fit)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else if sandboxBrowser.isBusy {
                    ZStack {
                        theme.canvasSecondary

                        VStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Loading Morph Virtual Computer...")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(theme.textSecondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Approval Bar

    private func inlineApprovalRow(_ approval: AgentApprovalRequest) -> some View {
        let details = approval.argumentsSummary.isEmpty ? approval.reason : approval.argumentsSummary
        let meta = ToolPresentation.metadata(for: approval.toolName)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(meta.label)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)

                Text(approval.toolName)
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundColor(theme.textTertiary)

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

    // MARK: - Step Row

    private func stepRow(_ step: AgentStepReceipt) -> some View {
        let isExpanded = expandedStepIDs.contains(step.id)
        let summaryText = step.summary.isEmpty ? step.argumentsSummary : step.summary
        let hasDetails = !step.output.isEmpty || (!step.argumentsSummary.isEmpty && !step.summary.isEmpty)
        let meta = ToolPresentation.metadata(for: step.toolName)

        return VStack(alignment: .leading, spacing: 4) {
            Button {
                guard hasDetails else { return }
                if isExpanded {
                    expandedStepIDs.remove(step.id)
                } else {
                    expandedStepIDs.insert(step.id)
                }
            } label: {
                HStack(spacing: 8) {
                    stepIndicator(step.status, toolIcon: meta.icon)
                        .frame(width: 14, height: 14)

                    Text(meta.label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(theme.textPrimary)

                    if !summaryText.isEmpty {
                        Text(summaryText)
                            .font(.system(size: 12))
                            .foregroundColor(theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 8)

                    if step.verified {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(theme.textSecondary)
                            .help("Verified in Virtual Computer")
                            .accessibilityLabel("Verified")
                    }

                    if let durationMs = step.durationMs {
                        Text(formatDuration(durationMs))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(theme.textTertiary)
                    }

                    if hasDetails {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundColor(theme.textTertiary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("spotlight-step-\(step.stepNumber)")

            if isExpanded && hasDetails {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(step.toolName)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundColor(theme.textTertiary)
                        if !step.argumentsSummary.isEmpty && !step.summary.isEmpty {
                            Text(step.argumentsSummary)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(theme.textSecondary)
                                .textSelection(.enabled)
                        }
                        if !step.output.isEmpty {
                            Text(step.output)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(step.status == .failed ? theme.semanticError : theme.textPrimary.opacity(0.84))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                .padding(.leading, 38)
                .padding(.trailing, 16)
                .padding(.bottom, 6)
            }
        }
    }

    @ViewBuilder
    private func stepIndicator(_ status: AgentStepStatus, toolIcon: String) -> some View {
        switch status {
        case .running:
            ProgressView()
                .controlSize(.mini)
        case .pendingApproval:
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(theme.semanticWarning)
        case .succeeded:
            Image(systemName: toolIcon)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(theme.textSecondary)
        case .failed:
            Image(systemName: "xmark")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(theme.semanticError)
        case .denied:
            Image(systemName: "nosign")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(theme.semanticWarning)
        }
    }

    // MARK: - Final Answer

    private func finalAnswerView(_ answer: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !agentRunner.steps.isEmpty {
                Divider()
                    .overlay(theme.hairlineSubtle)
                    .padding(.bottom, 4)
            }

            HStack(alignment: .top, spacing: 10) {
                Text(answer)
                    .font(.system(size: 13.5, weight: .regular))
                    .lineSpacing(3.5)
                    .foregroundColor(theme.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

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
                    Text(copiedAnswer ? "Copied" : "Copy")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.inactivePillBackground)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("spotlight-copy-answer")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, agentRunner.steps.isEmpty ? 6 : 8)
        .padding(.bottom, 10)
    }

    private func formatDuration(_ ms: Int) -> String {
        if ms < 1000 {
            return "\(ms)ms"
        }
        return String(format: "%.1fs", Double(ms) / 1000.0)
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
        // Primary NVIDIA NOCA Virtual Computer tools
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

        // Legacy / connector / host tools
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
        case "brain_remember":
            return Metadata(label: "Save Memory", icon: "brain.head.profile")
        case "brain_recall":
            return Metadata(label: "Recall Memory", icon: "magnifyingglass")
        case "brain_forget":
            return Metadata(label: "Forget Memory", icon: "trash")
        case "brain_list":
            return Metadata(label: "List Memories", icon: "list.bullet.rectangle")
        case "find_files":
            return Metadata(label: "Find Files", icon: "folder")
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
        case "delegate_subtask":
            return Metadata(label: "Subtask", icon: "arrow.triangle.branch")
        case "calendar_list":
            return Metadata(label: "List Calendar", icon: "calendar")
        case "calendar_create":
            return Metadata(label: "Create Event", icon: "calendar.badge.plus")
        case "reminders_list":
            return Metadata(label: "List Reminders", icon: "checklist")
        case "reminders_create":
            return Metadata(label: "Create Reminder", icon: "bell.badge")
        case "gmail_search":
            return Metadata(label: "Search Gmail", icon: "envelope")
        case "gmail_read":
            return Metadata(label: "Read Email", icon: "envelope.open")
        case "drive_search":
            return Metadata(label: "Search Drive", icon: "externaldrive")
        case "ext_list_tabs":
            return Metadata(label: "List Browser Tabs", icon: "puzzlepiece.extension")
        case "ext_open_tab":
            return Metadata(label: "Open Background Tab", icon: "plus.square.on.square")
        case "ext_read_tab":
            return Metadata(label: "Read Extension Tab", icon: "doc.text.magnifyingglass")
        case "ext_click":
            return Metadata(label: "Extension Click", icon: "cursorarrow.click")
        case "ext_type":
            return Metadata(label: "Extension Type", icon: "keyboard")
        case "ext_close_tab":
            return Metadata(label: "Close Browser Tab", icon: "xmark.square")
        case "notes_search":
            return Metadata(label: "Search Notes", icon: "note.text")
        case "notes_create":
            return Metadata(label: "Create Note", icon: "square.and.pencil")
        case "contacts_search":
            return Metadata(label: "Search Contacts", icon: "person.crop.circle")
        default:
            if toolName.hasPrefix("noca_") {
                return Metadata(label: "Virtual Computer", icon: "desktopcomputer")
            }
            if toolName.hasPrefix("ext_") {
                return Metadata(label: "Browser Bridge", icon: "puzzlepiece.extension")
            }
            if toolName.hasPrefix("notes_") {
                return Metadata(label: "Apple Notes", icon: "note.text")
            }
            if toolName.hasPrefix("contacts_") {
                return Metadata(label: "Apple Contacts", icon: "person.crop.circle")
            }
            if toolName.hasPrefix("calendar_") {
                return Metadata(label: "Calendar", icon: "calendar")
            }
            if toolName.hasPrefix("reminders_") {
                return Metadata(label: "Reminders", icon: "checklist")
            }
            if toolName.hasPrefix("gmail_") {
                return Metadata(label: "Gmail", icon: "envelope")
            }
            if toolName.hasPrefix("drive_") {
                return Metadata(label: "Google Drive", icon: "externaldrive")
            }
            return Metadata(label: toolName, icon: "wrench.and.screwdriver")
        }
    }
}

// MARK: - HUD Blur Backdrop

private struct VisualEffectBlur: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    let isDark: Bool

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    }
}
