import SwiftUI
import AppKit
import Charts

/// Pure macOS Spotlight-style floating command bar (`⌘J`) for Morph.
public struct AgentPopupView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject private var sandboxBrowser = MorphSandboxBrowser.shared
    @ObservedObject private var theme = MorphTheme.shared
    @ObservedObject private var scheduleStore = MorphScheduleStore.shared
    var onClose: () -> Void

    private var agentRunner: AgentRunner {
        model.agentRunner
    }

    @State private var promptText: String = ""
    @State private var lastSubmittedGoal: String = ""
    @State private var isHoveringMiniComputer: Bool = false
    @State private var isHoveringSettingsButton: Bool = false
    @State private var isHoveringSubmitButton: Bool = false
    @State private var isApprovalExpanded: Bool = false
    @State private var isErrorExpanded: Bool = false
    @State private var copiedAnswer: Bool = false
    @State private var copiedTurnID: UUID?
    @State private var expandedStepTurnIDs: Set<UUID> = []
    @State private var previousModeBeforeSheet: MorphIslandMode = .idle
    @State private var copyResetTask: Task<Void, Never>?
    @State private var focusTask: Task<Void, Never>?
    @State private var pendingAttachments: [MorphPendingAttachment] = []
    @StateObject private var voiceInput = MorphVoiceInputController()
    @FocusState private var isPromptFocused: Bool

    public init(
        model: NotchModel,
        agentRunner: AgentRunner? = nil,
        onClose: @escaping () -> Void = {}
    ) {
        self.model = model
        self.onClose = onClose
    }

    // MARK: - State Helpers

    private var isIdle: Bool {
        model.isAgentPopupIdle
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                switch model.islandMode {
                case .history:
                    FluidHistoryView(
                        model: model,
                        onBack: {
                            model.islandMode = previousModeBeforeSheet
                        },
                        onNewChat: {
                            startNewChat()
                        },
                        onSelectConversation: { conv in
                            model.conversationStore.selectConversation(conv.id)
                            model.switchToConversationRunner(for: conv.id)
                            model.islandMode = .conversation
                            isPromptFocused = true
                        },
                        onCreateBot: {
                            model.preferredHistoryTab = "Bots"
                            previousModeBeforeSheet = .history
                            model.islandMode = .createBot
                        }
                    )
                case .createBot:
                    FluidCreateBotView(
                        model: model,
                        onBack: {
                            model.islandMode = previousModeBeforeSheet
                        },
                        onClose: {
                            dismissPopup()
                        },
                        onCreated: { _ in
                            let created = model.conversationStore.startNewConversation()
                            model.switchToConversationRunner(for: created.id)
                            model.islandMode = .conversation
                            isPromptFocused = true
                        }
                    )
                case .settings:
                    FluidSettingsView(
                        model: model,
                        agentRunner: agentRunner,
                        onBack: {
                            model.islandMode = previousModeBeforeSheet
                        },
                        onClose: {
                            dismissPopup()
                        }
                    )
                case .conversation:
                    conversationHeaderBar
                        .frame(height: MorphController.agentPopupCompactHeight)

                    if model.shouldShowOfflineBanner {
                        Divider()
                            .overlay(theme.hairlineSubtle)

                        backendStatusStrip
                            .frame(height: MorphController.agentPopupOfflineBannerHeight)
                    }

                    Divider()
                        .overlay(theme.hairlineSubtle)

                    conversationThreadBody
                case .idle:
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
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            if let mentionQuery = model.activeMentionQuery,
               model.islandMode == .idle || model.islandMode == .conversation {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        model.activeMentionQuery = nil
                    }

                MentionBotPopover(
                    bots: model.conversationStore.botsMatchingMention(mentionQuery),
                    onSelectBot: { bot in
                        promptText = model.conversationStore.applyingMention(bot, to: promptText)
                        model.conversationStore.selectBot(bot.id)
                        model.activeMentionQuery = nil
                        isPromptFocused = true
                    },
                    onCreateBot: model.islandMode == .idle ? {
                        previousModeBeforeSheet = .idle
                        model.activeMentionQuery = nil
                        model.islandMode = .createBot
                    } : nil,
                    onManageBots: model.islandMode == .idle ? {
                        previousModeBeforeSheet = .idle
                        model.activeMentionQuery = nil
                        model.preferredHistoryTab = "Bots"
                        model.islandMode = .history
                    } : nil
                )
                .padding(.top, model.islandMode == .idle ? 48 : 46)
                .padding(.leading, 14)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
            }

            if model.isBotSwitcherPresented {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            model.isBotSwitcherPresented = false
                        }
                    }

                BotSwitcherPopover(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.bottom, 56)
                .padding(.trailing, 54)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
            }
        }
        .background(popupBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .preferredColorScheme(theme.mode == .system ? nil : (theme.isDark ? .dark : .light))
        .onAppear {
            handlePresentationChange(isPresented: model.isCommandBarPresented)
        }
        .onChange(of: promptText) { _, newValue in
            if model.islandMode == .idle || model.islandMode == .conversation {
                model.activeMentionQuery = model.conversationStore.mentionQuery(in: newValue)
            } else {
                model.activeMentionQuery = nil
            }
        }
        .onChange(of: model.isCommandBarPresented) { _, isPresented in
            handlePresentationChange(isPresented: isPresented)
        }
        .onChange(of: agentRunner.pendingApproval?.id) { _, _ in
            isApprovalExpanded = false
        }
        .onChange(of: agentRunner.isRunning) { _, isRunning in
            sandboxBrowser.setLivePreviewEnabled(
                ((isRunning && model.hasVirtualComputerPreview) || agentRunner.isAwaitingSignIn) && model.isCommandBarPresented
            )
            if !isRunning {
                recordCompletedAssistantTurnIfNeeded()
            }
        }
        .onChange(of: agentRunner.finalAnswer) { _, _ in
            if !agentRunner.isRunning {
                recordCompletedAssistantTurnIfNeeded()
            }
        }
        .onChange(of: agentRunner.isAwaitingSignIn) { _, isAwaiting in
            sandboxBrowser.setLivePreviewEnabled(
                ((agentRunner.isRunning && model.hasVirtualComputerPreview) || isAwaiting) && model.isCommandBarPresented
            )
        }
        .onChange(of: model.hasVirtualComputerPreview) { _, hasPreview in
            sandboxBrowser.setLivePreviewEnabled(
                ((agentRunner.isRunning && hasPreview) || agentRunner.isAwaitingSignIn) && model.isCommandBarPresented
            )
        }
        .onExitCommand {
            if let controller = MorphController.shared {
                controller.handleEscapeKey()
            } else if agentRunner.isRunning {
                agentRunner.cancel()
            } else {
                dismissPopup()
            }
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
            sandboxBrowser.setLivePreviewEnabled((agentRunner.isRunning && model.hasVirtualComputerPreview) || agentRunner.isAwaitingSignIn)
            focusTask?.cancel()
            focusTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled, model.isCommandBarPresented else { return }
                isPromptFocused = true
            }
        } else {
            if voiceInput.isRecording {
                voiceInput.stopRecording()
            }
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

    // MARK: - Command Bar

    private var commandBar: some View {
        promptCommandBar
    }

    private var promptCommandBar: some View {
        let hasPromptText = !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return HStack(spacing: 8) {
            if let leadingIcon = statusLeadingIcon {
                leadingIcon
            }

            HighlightedMentionField(
                text: $promptText,
                placeholder: "Ask anything... or @bot",
                bots: model.conversationStore.bots,
                fontSize: 14,
                isDark: theme.isDark
            ) {
                if !agentRunner.isRunning {
                    submitPrompt()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 24)
            .focused($isPromptFocused)
            .accessibilityIdentifier("spotlight-prompt-field")

            HStack(spacing: 6) {
                IslandCircleIconButton(
                    systemName: "plus",
                    accessibilityLabelText: "New Chat",
                    identifier: "spotlight-new-chat-button"
                ) {
                    startNewChat()
                }
                .help("New Chat")

                IslandCircleIconButton(
                    systemName: "clock.arrow.circlepath",
                    accessibilityLabelText: "Conversations",
                    identifier: "spotlight-history-button"
                ) {
                    previousModeBeforeSheet = model.islandMode
                    model.preferredHistoryTab = "Chats"
                    model.isBotSwitcherPresented = false
                    model.activeMentionQuery = nil
                    model.islandMode = .history
                }
                .overlay(alignment: .topTrailing) {
                    if scheduleStore.hasActiveSchedules {
                        Circle()
                            .fill(Color(red: 0.28, green: 0.78, blue: 0.58))
                            .frame(width: 6, height: 6)
                            .offset(x: -1, y: 1)
                    }
                }
                .help("Conversations")

                settingsButton
                submitButton(hasPromptText: hasPromptText)
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .background(SpotlightDragHandle())
    }

    private var conversationHeaderBar: some View {
        let title = model.conversationStore.activeConversation?.title ?? "New Chat"

        return ZStack {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 340)

            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Button {
                        dismissPopup()
                    } label: {
                        Circle()
                            .fill(Color(red: 1.0, green: 0.37, blue: 0.34))
                            .frame(width: 11, height: 11)
                    }
                    .buttonStyle(.plain)
                    .help("Close")

                    Button {
                        MorphController.shared?.resetToCompactDynamicIsland()
                    } label: {
                        Circle()
                            .fill(Color(red: 0.99, green: 0.74, blue: 0.18))
                            .frame(width: 11, height: 11)
                    }
                    .buttonStyle(.plain)
                    .help("Collapse to Island")

                    Button {
                        MorphController.shared?.toggleFullScreen()
                    } label: {
                        Circle()
                            .fill(Color(red: 0.15, green: 0.79, blue: 0.25))
                            .frame(width: 11, height: 11)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("window-fullscreen-button")
                    .help(model.isFullScreenExpanded ? "Exit Full Screen" : "Full Screen")
                }
                .padding(.leading, 4)

                Spacer()

                HStack(spacing: 6) {
                    IslandCircleIconButton(
                        systemName: "plus",
                        accessibilityLabelText: "New Chat",
                        identifier: "conversation-new-chat-button"
                    ) {
                        startNewChat()
                    }
                    .help("New Chat")

                    IslandCircleIconButton(
                        systemName: "clock.arrow.circlepath",
                        accessibilityLabelText: "Conversations",
                        identifier: "conversation-history-button"
                    ) {
                        previousModeBeforeSheet = .conversation
                        model.preferredHistoryTab = "Chats"
                        model.isBotSwitcherPresented = false
                        model.islandMode = .history
                    }
                    .overlay(alignment: .topTrailing) {
                        if scheduleStore.hasActiveSchedules {
                            Circle()
                                .fill(Color(red: 0.28, green: 0.78, blue: 0.58))
                                .frame(width: 6, height: 6)
                                .offset(x: -1, y: 1)
                        }
                    }
                    .help("Conversations")

                    IslandCircleIconButton(
                        systemName: "gearshape",
                        accessibilityLabelText: "Settings",
                        identifier: "conversation-settings-button"
                    ) {
                        previousModeBeforeSheet = .conversation
                        model.isBotSwitcherPresented = false
                        model.islandMode = .settings
                    }
                    .help("Settings")
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .background(SpotlightDragHandle())
    }

    private func submitButton(hasPromptText: Bool) -> some View {
        let isEnabled = hasPromptText && !agentRunner.isRunning
        return Button {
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
                .foregroundColor(isEnabled ? activeArrow : emptyArrow)
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(isEnabled ? activeFill : emptyFill)
                )
                .opacity(isEnabled ? 1.0 : 0.35)
                .animation(.easeInOut(duration: 0.16), value: isEnabled)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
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
            previousModeBeforeSheet = model.islandMode
            model.isBotSwitcherPresented = false
            model.islandMode = .settings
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
        if voiceInput.isRecording {
            voiceInput.stopRecording()
        }
        let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!trimmed.isEmpty || !pendingAttachments.isEmpty), !agentRunner.isRunning else { return }
        submitConversationMessage(trimmed)
    }

    private func submitConversationMessage(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentAttachments = pendingAttachments
        guard (!trimmed.isEmpty || !currentAttachments.isEmpty), !agentRunner.isRunning else { return }

        let displayPrompt = trimmed.isEmpty
            ? (currentAttachments.count == 1 ? "Analyze \(currentAttachments[0].fileName)" : "Analyze \(currentAttachments.count) attached files")
            : trimmed
        let (resolvedBot, cleanPrompt) = model.conversationStore.resolveMentionedBotAndPrompt(from: displayPrompt)
        if model.islandMode == .idle {
            model.conversationStore.clearActiveConversation()
        }
        model.conversationStore.selectBot(resolvedBot.id)

        let attachmentContext = MorphAttachmentProcessor.formatAttachmentsPromptContext(currentAttachments)
        let goalPrompt = attachmentContext.isEmpty ? cleanPrompt : "\(cleanPrompt)\n\n\(attachmentContext)"
        let contextualGoal = model.conversationStore.buildContextualGoal(for: goalPrompt, bot: resolvedBot)

        let savedConversation = model.conversationStore.appendUserTurn(
            cleanPrompt,
            botID: resolvedBot.id,
            attachments: currentAttachments.map(\.chatAttachment)
        )
        model.bindActiveRunner(to: savedConversation.id)
        model.isBotSwitcherPresented = false
        model.activeMentionQuery = nil
        model.islandMode = .conversation
        lastSubmittedGoal = contextualGoal
        promptText = ""
        pendingAttachments.removeAll()
        _ = model.agentRunner.submit(goal: contextualGoal, effortLevel: model.conversationStore.effortLevel)
        if UserDefaults.standard.bool(forKey: "morph.autoHideOnSubmit") {
            dismissPopup()
        }
    }

    private func openAttachmentPicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "Attach"
        panel.message = "Choose documents, code files, PDFs, or images to attach to Morph"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK {
            attachFiles(urls: panel.urls)
        }
    }

    private func attachFiles(urls: [URL]) {
        for url in urls {
            let loaded = MorphAttachmentProcessor.loadAttachment(from: url)
            if !pendingAttachments.contains(where: { $0.url.standardizedFileURL == loaded.url.standardizedFileURL }) {
                pendingAttachments.append(loaded)
            }
        }
        isPromptFocused = true
    }

    private func startNewChat() {
        if voiceInput.isRecording {
            voiceInput.stopRecording()
        }
        pendingAttachments.removeAll()
        MorphSandboxBrowser.shared.clearPreview()
        let newConv = model.conversationStore.startNewConversation()
        model.switchToConversationRunner(for: newConv.id)
        model.isBotSwitcherPresented = false
        model.islandMode = .conversation
        promptText = ""
        isPromptFocused = true
    }

    private func recordCompletedAssistantTurnIfNeeded() {
        guard model.islandMode == .conversation else { return }
        guard let answer = agentRunner.finalAnswer?.trimmingCharacters(in: .whitespacesAndNewlines),
              !answer.isEmpty else {
            return
        }
        let stepCount = agentRunner.steps.count
        let summary: String?
        if stepCount > 0 {
            let durationText = agentRunner.lastDurationSeconds.map { String(format: "%.1fs", $0) }
            summary = durationText.map { "Completed \(stepCount) steps · \($0)" } ?? "Completed \(stepCount) steps"
        } else {
            summary = nil
        }
        model.conversationStore.appendAssistantTurn(answer, stepSummary: summary)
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

    /// Dismisses the Spotlight bar without cancelling an active background Morph task.
    private func dismissPopup() {
        if let controller = MorphController.shared {
            controller.dismissAgentPopup()
        } else {
            onClose()
        }
    }

    // MARK: - Conversation Thread View (Concept 1)

    private var conversationThreadBody: some View {
        let turns = model.conversationStore.activeConversation?.turns ?? []
        let activeBot = model.conversationStore.activeBot
        let latestReplies = turns.last?.role == .assistant ? (turns.last?.quickReplies ?? []) : []
        let hasPromptText = !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingAttachments.isEmpty

        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        if turns.isEmpty && !agentRunner.isRunning && agentRunner.errorMessage == nil {
                            VStack(spacing: 6) {
                                BotAvatarBadge(bot: activeBot, size: 32)
                                Text("Chat with \(activeBot.name)")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(theme.textPrimary)
                                if !activeBot.subtitle.isEmpty {
                                    Text(activeBot.subtitle)
                                        .font(.system(size: 11.5))
                                        .foregroundColor(theme.textSecondary)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                        }

                        ForEach(turns) { turn in
                            chatTurnRow(turn)
                                .id(turn.id)
                        }

                        if let approval = agentRunner.pendingApproval {
                            inlineApprovalRow(approval)
                        }

                        if let error = agentRunner.errorMessage, !error.isEmpty {
                            inlineErrorRow(error)
                        }

                        if shouldShowMiniBrowserBar {
                            miniBrowserCard
                        }
                        if !agentRunner.activeWorkers.isEmpty {
                            subAgentTimelineRow(workers: agentRunner.activeWorkers)
                        } else if !shouldShowMiniBrowserBar && model.shouldShowDirectAnswerRunningRow {
                            directAnswerRunningRow
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("thread-bottom")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .onChange(of: turns.count) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("thread-bottom", anchor: .bottom)
                    }
                }
                .onChange(of: agentRunner.isRunning) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("thread-bottom", anchor: .bottom)
                    }
                }
            }

            if !agentRunner.isRunning && !latestReplies.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(latestReplies, id: \.self) { reply in
                            Button {
                                submitConversationMessage(reply)
                            } label: {
                                Text(reply)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(theme.textPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(theme.cardBackgroundSubtle)
                                    )
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("quick-reply-chip")
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                }
            }

            if !pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(pendingAttachments) { item in
                            HStack(spacing: 6) {
                                Image(systemName: attachmentIconName(for: item.kind))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(theme.textSecondary)
                                Text(item.fileName)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(theme.textPrimary)
                                    .lineLimit(1)
                                Text(MorphAttachmentProcessor.formattedByteCount(item.fileSizeBytes))
                                    .font(.system(size: 10))
                                    .foregroundColor(theme.textTertiary)
                                Button {
                                    pendingAttachments.removeAll { $0.id == item.id }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundColor(theme.textTertiary)
                                }
                                .buttonStyle(.plain)
                                .help("Remove attachment")
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(theme.cardBackgroundSubtle)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                            )
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
                }
            }

            if let voiceError = voiceInput.statusError, !voiceError.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "mic.slash")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(theme.semanticWarning)
                    Text(voiceError)
                        .font(.system(size: 11))
                        .foregroundColor(theme.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        voiceInput.statusError = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            } else if voiceInput.isRecording {
                HStack(spacing: 6) {
                    Circle()
                        .fill(theme.semanticError)
                        .frame(width: 6, height: 6)
                    Text("Listening… speak your prompt")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            }

            HStack(spacing: 8) {
                HighlightedMentionField(
                    text: $promptText,
                    placeholder: "Message \(activeBot.name)... or @bot",
                    bots: model.conversationStore.bots,
                    fontSize: 13.5,
                    isDark: theme.isDark
                ) {
                    if !agentRunner.isRunning {
                        submitPrompt()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: 22)
                .focused($isPromptFocused)
                .accessibilityIdentifier("conversation-reply-field")

                BotSwitcherPillButton(
                    bot: activeBot,
                    effortLevel: model.conversationStore.effortLevel,
                    isExpanded: model.isBotSwitcherPresented,
                    showAvatar: false
                ) {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        model.isBotSwitcherPresented.toggle()
                    }
                }

                Button {
                    openAttachmentPicker()
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(pendingAttachments.isEmpty ? theme.textTertiary : theme.textPrimary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Attach file or image")
                .accessibilityIdentifier("conversation-attach-button")

                Button {
                    voiceInput.toggleRecording(currentText: promptText) { updated in
                        promptText = updated
                    }
                } label: {
                    Image(systemName: voiceInput.isRecording ? "mic.fill" : "mic")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(voiceInput.isRecording ? theme.semanticError : theme.textTertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(voiceInput.isRecording ? "Stop voice input" : "Voice input")
                .accessibilityIdentifier("conversation-mic-button")

                if agentRunner.isRunning {
                    Button {
                        agentRunner.cancel()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(theme.textPrimary)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(theme.cardBackgroundElevated))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("conversation-stop-button")
                } else {
                    Button {
                        submitPrompt()
                    } label: {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(hasPromptText ? (theme.isDark ? Color(red: 0.05, green: 0.05, blue: 0.07) : .white) : theme.textTertiary)
                            .frame(width: 26, height: 26)
                            .background(
                                Circle()
                                    .fill(hasPromptText ? (theme.isDark ? Color.white.opacity(0.92) : theme.activePillBackground) : theme.cardBackgroundElevated)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasPromptText)
                    .accessibilityIdentifier("spotlight-submit-button")
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 7)
            .background(
                Capsule(style: .continuous)
                    .fill(theme.cardBackgroundSubtle)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
            )
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }

    @ViewBuilder
    private func chatTurnRow(_ turn: MorphChatTurn) -> some View {
        if turn.role == .user {
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 6) {
                    if !turn.attachments.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(turn.attachments) { attachment in
                                HStack(spacing: 5) {
                                    Image(systemName: attachmentIconName(for: attachment.kind))
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundColor(theme.textSecondary)
                                    Text(attachment.fileName)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(theme.textPrimary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(theme.cardBackgroundSubtle)
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                                )
                            }
                        }
                    }

                    Text(turn.text)
                        .font(.system(size: 13))
                        .foregroundColor(theme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(theme.cardBackgroundElevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                        )
                        .textSelection(.enabled)
                }
            }
        } else {
            let activeBot = model.conversationStore.activeBot
            HStack(alignment: .top, spacing: 10) {
                BotAvatarBadge(bot: activeBot, size: 22)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 6) {
                    if let stepSummary = turn.stepSummary {
                        let isExpanded = expandedStepTurnIDs.contains(turn.id)
                        Button {
                            if isExpanded {
                                expandedStepTurnIDs.remove(turn.id)
                            } else {
                                expandedStepTurnIDs.insert(turn.id)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text(stepSummary)
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundColor(theme.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(theme.cardBackgroundSubtle)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    MarkdownAnswerView(markdown: turn.text, theme: theme)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(turn.text, forType: .string)
                        copiedTurnID = turn.id
                        MorphHaptics.generic()
                    } label: {
                        Image(systemName: copiedTurnID == turn.id ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Copy reply")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Active Execution View

    private var activeContent: some View {
        let hasAnswer = !(agentRunner.finalAnswer?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return VStack(spacing: 0) {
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
                if hasAnswer || !agentRunner.activeWorkers.isEmpty {
                    Divider().overlay(theme.hairlineSubtle)
                }
            }
            if !agentRunner.activeWorkers.isEmpty {
                subAgentTimelineRow(workers: agentRunner.activeWorkers)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
            } else if !shouldShowMiniBrowserBar && model.shouldShowDirectAnswerRunningRow {
                directAnswerRunningRow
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

    private var shouldShowMiniBrowserBar: Bool {
        model.hasVirtualComputerPreview
    }

    private func subAgentTimelineRow(workers: [SubAgentProgress]) -> some View {
        let activeBot = model.conversationStore.activeBot
        return HStack(alignment: .top, spacing: 10) {
            BotAvatarBadge(bot: activeBot, size: 22)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 8) {
                Text("Working with \(workers.count) sub-agent\(workers.count == 1 ? "" : "s")")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(theme.textSecondary)

                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(workers.enumerated()), id: \.element.id) { index, worker in
                        let isLast = index == workers.count - 1
                        HStack(alignment: .top, spacing: 10) {
                            VStack(spacing: 0) {
                                Circle()
                                    .fill(subAgentStatusColor(for: worker.status))
                                    .frame(width: 8, height: 8)
                                    .padding(.top, 4)

                                if !isLast {
                                    Rectangle()
                                        .fill(theme.hairlineBorder)
                                        .frame(width: 1.5, height: 22)
                                }
                            }

                            HStack(spacing: 4) {
                                Text(worker.role)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(theme.textPrimary)
                                    .lineLimit(1)

                                Text("— \(subAgentDetailText(for: worker))")
                                    .font(.system(size: 12))
                                    .foregroundColor(theme.textSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Spacer(minLength: 8)

                                Text(worker.stepCount > 0 ? "\(worker.stepCount) \(worker.stepCount == 1 ? "step" : "steps")" : "—")
                                    .font(.system(size: 11))
                                    .monospacedDigit()
                                    .foregroundColor(theme.textTertiary)
                            }
                        }
                        .accessibilityIdentifier("subagent-worker-\(worker.id)")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("subagent-timeline-row")
    }

    private func subAgentStatusColor(for status: SubAgentStatus) -> Color {
        switch status {
        case .completed:
            return Color(red: 0.28, green: 0.78, blue: 0.58)
        case .running, .retrying:
            return Color(red: 0.36, green: 0.65, blue: 0.98)
        case .failed:
            return theme.semanticError
        case .queued, .skipped:
            return theme.textTertiary.opacity(0.45)
        }
    }

    private func subAgentDetailText(for worker: SubAgentProgress) -> String {
        let trimmed = worker.lastStepSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        switch worker.status {
        case .queued:
            return "Waiting for Wave \(worker.waveIndex + 1)"
        case .running:
            return "Running…"
        case .retrying:
            return "Retrying (attempt \(max(1, worker.attempt)))…"
        case .completed:
            return "Completed"
        case .failed:
            return "Failed"
        case .skipped:
            return "Skipped"
        }
    }

    private var directAnswerRunningRow: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .frame(width: 14, height: 14)

            Text(model.liveActivityElapsedText.isEmpty ? "Thinking..." : model.liveActivityElapsedText)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundColor(theme.textSecondary)
                .lineLimit(1)

            Spacer()
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
        .accessibilityIdentifier("spotlight-direct-answer-running")
    }

    private var miniBrowserCard: some View {
        let displayURL = sandboxBrowser.displayURLString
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

        let hasPreviewFrame = (sandboxBrowser.lastSnapshotImage != nil && !sandboxBrowser.isShowingHomeScreen)
            || agentRunner.isRunning
            || sandboxBrowser.isBusy
            || isPausedForSignIn
            || sandboxBrowser.isVirtualComputerVisible

        return VStack(alignment: .leading, spacing: 8) {
            if !model.isBrowserPreviewExpanded {
                HStack(spacing: 8) {
                    Circle()
                        .fill(theme.textPrimary)
                        .frame(width: 6, height: 6)
                    Text("Virtual Computer")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(theme.textPrimary)
                    Spacer()
                }
                .frame(height: 26)
                .contentShape(Rectangle())
                .onTapGesture {
                    sandboxBrowser.setVirtualComputerVisible(!sandboxBrowser.isVirtualComputerVisible)
                }
            }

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
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 110, maxHeight: 208)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(theme.hairlineBorder, lineWidth: 1)
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    sandboxBrowser.setVirtualComputerVisible(!sandboxBrowser.isVirtualComputerVisible)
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

    private func attachmentIconName(for kind: MorphChatAttachment.Kind) -> String {
        switch kind {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .text: return "doc.text"
        case .other: return "doc"
        }
    }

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

public enum MarkdownFormatting {
    public struct ChartPoint: Equatable, Codable, Sendable {
        public let label: String
        public let value: Double

        public init(label: String, value: Double) {
            self.label = label
            self.value = value
        }
    }

    public struct ChartSeries: Equatable, Codable, Sendable {
        public let name: String
        public let points: [ChartPoint]

        public init(name: String, points: [ChartPoint]) {
            self.name = name
            self.points = points
        }
    }

    public enum ChartType: String, Equatable, Codable, Sendable {
        case bar
        case line
        case area
        case pie
        case donut
    }

    public struct ChartSpec: Equatable, Codable, Sendable {
        public let type: ChartType
        public let title: String?
        public let xLabel: String?
        public let yLabel: String?
        public let unit: String?
        public let data: [ChartPoint]?
        public let series: [ChartSeries]?

        public init(
            type: ChartType,
            title: String? = nil,
            xLabel: String? = nil,
            yLabel: String? = nil,
            unit: String? = nil,
            data: [ChartPoint]? = nil,
            series: [ChartSeries]? = nil
        ) {
            self.type = type
            self.title = title
            self.xLabel = xLabel
            self.yLabel = yLabel
            self.unit = unit
            self.data = data
            self.series = series
        }

        public var resolvedSeries: [ChartSeries] {
            if let series, !series.isEmpty {
                let nonEmpty = series.filter { !$0.points.isEmpty }
                if !nonEmpty.isEmpty {
                    return nonEmpty
                }
            }
            if let data, !data.isEmpty {
                return [ChartSeries(name: title ?? "Value", points: data)]
            }
            return []
        }
    }

    public enum Block: Equatable {
        case heading(level: Int, text: String)
        case bullet(indent: Int, text: String)
        case numbered(indent: Int, prefix: String, text: String)
        case blockquote(String)
        case code(String)
        case chart(ChartSpec)
        case image(alt: String, source: String)
        case table(headers: [String], rows: [[String]])
        case divider
        case paragraph(String)
    }

    public static func parseBlocks(_ input: String) -> [Block] {
        let lines = input.components(separatedBy: .newlines)
        var blocks: [Block] = []
        var paragraphBuffer: [String] = []
        var codeBuffer: [String] = []
        var inCodeBlock = false
        var isChartFence = false
        var index = 0

        func flushParagraph() {
            let joined = paragraphBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.paragraph(joined))
            }
            paragraphBuffer.removeAll()
        }

        func flushCodeBlock() {
            let rawCode = codeBuffer.joined(separator: "\n")
            if isChartFence, let spec = decodeChartSpec(from: rawCode) {
                blocks.append(.chart(spec))
            } else {
                blocks.append(.code(rawCode))
            }
            codeBuffer.removeAll()
            inCodeBlock = false
            isChartFence = false
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inCodeBlock {
                    flushCodeBlock()
                } else {
                    flushParagraph()
                    inCodeBlock = true
                    isChartFence = isChartFenceHeader(trimmed)
                }
                index += 1
                continue
            }

            if inCodeBlock {
                codeBuffer.append(line)
                index += 1
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                index += 1
                continue
            }

            if isHorizontalRule(trimmed) {
                flushParagraph()
                blocks.append(.divider)
                index += 1
                continue
            }

            if let image = parseImage(trimmed) {
                flushParagraph()
                blocks.append(image)
                index += 1
                continue
            }

            if let heading = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(heading)
                index += 1
                continue
            }

            if index + 1 < lines.count,
               let headers = parseTableRow(trimmed),
               isTableSeparator(lines[index + 1].trimmingCharacters(in: .whitespaces), expectedColumns: headers.count) {
                flushParagraph()
                index += 2
                var rows: [[String]] = []
                while index < lines.count {
                    let rowTrimmed = lines[index].trimmingCharacters(in: .whitespaces)
                    guard let cells = parseTableRow(rowTrimmed) else { break }
                    var normalized = Array(cells.prefix(headers.count))
                    while normalized.count < headers.count {
                        normalized.append("")
                    }
                    rows.append(normalized)
                    index += 1
                }
                blocks.append(.table(headers: headers, rows: rows))
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quoteLines: [String] = []
                while index < lines.count {
                    let qTrimmed = lines[index].trimmingCharacters(in: .whitespaces)
                    guard qTrimmed.hasPrefix(">") else { break }
                    var stripped = String(qTrimmed.dropFirst())
                    if stripped.hasPrefix(" ") {
                        stripped = String(stripped.dropFirst())
                    }
                    quoteLines.append(stripped)
                    index += 1
                }
                let joinedQuote = quoteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !joinedQuote.isEmpty {
                    blocks.append(.blockquote(joinedQuote))
                }
                continue
            }

            let indent = leadingIndentLevel(line)
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") || trimmed.hasPrefix("• ") {
                flushParagraph()
                let body = String(trimmed.dropFirst(2))
                if let img = parseImage(body.trimmingCharacters(in: .whitespaces)) {
                    blocks.append(img)
                } else {
                    blocks.append(.bullet(indent: indent, text: body))
                }
                index += 1
                continue
            }

            if let numbered = parseNumberedListItem(trimmed, indent: indent) {
                flushParagraph()
                if case let .numbered(_, _, body) = numbered,
                   let img = parseImage(body.trimmingCharacters(in: .whitespaces)) {
                    blocks.append(img)
                } else {
                    blocks.append(numbered)
                }
                index += 1
                continue
            }

            paragraphBuffer.append(line)
            index += 1
        }

        if inCodeBlock && !codeBuffer.isEmpty {
            blocks.append(.code(codeBuffer.joined(separator: "\n")))
        }
        flushParagraph()
        return blocks
    }

    public static func plainText(from markdown: String) -> String {
        var resultLines: [String] = []
        var inChartBlock = false
        var chartBuffer: [String] = []

        for line in markdown.components(separatedBy: .newlines) {
            var trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inChartBlock {
                    if let spec = decodeChartSpec(from: chartBuffer.joined(separator: "\n")),
                       let title = spec.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !title.isEmpty {
                        resultLines.append(title)
                    }
                    chartBuffer.removeAll()
                    inChartBlock = false
                } else if isChartFenceHeader(trimmed) {
                    inChartBlock = true
                }
                continue
            }
            if inChartBlock {
                chartBuffer.append(line)
                continue
            }
            if trimmed.isEmpty || isHorizontalRule(trimmed) || isTableSeparator(trimmed, expectedColumns: nil) {
                continue
            }
            if let heading = parseHeading(trimmed), case let .heading(_, text) = heading {
                trimmed = text
            } else if trimmed.hasPrefix(">") {
                trimmed = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") || trimmed.hasPrefix("• ") {
                trimmed = String(trimmed.dropFirst(2))
            } else if trimmed.hasPrefix("|") && trimmed.hasSuffix("|"), let cells = parseTableRow(trimmed) {
                trimmed = cells.joined(separator: " · ")
            }
            trimmed = stripInlineMarkdown(trimmed)
            if !trimmed.isEmpty {
                resultLines.append(trimmed)
            }
        }
        return resultLines
            .joined(separator: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func leadingIndentLevel(_ line: String) -> Int {
        var spaces = 0
        for ch in line {
            if ch == " " {
                spaces += 1
            } else if ch == "\t" {
                spaces += 2
            } else {
                break
            }
        }
        return min(spaces / 2, 3)
    }

    private static func parseHeading(_ trimmed: String) -> Block? {
        var level = 0
        for ch in trimmed {
            if ch == "#" {
                level += 1
            } else {
                break
            }
        }
        guard (1...6).contains(level) else { return nil }
        let afterHashes = trimmed.dropFirst(level)
        guard afterHashes.first == " " else { return nil }
        let text = String(afterHashes.dropFirst()).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return .heading(level: level, text: text)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3 else { return false }
        return compact.allSatisfy { $0 == "-" }
            || compact.allSatisfy { $0 == "*" }
            || compact.allSatisfy { $0 == "_" }
    }

    private static func parseNumberedListItem(_ trimmed: String, indent: Int) -> Block? {
        for sep in [". ", ") "] {
            if let range = trimmed.range(of: sep),
               range.lowerBound > trimmed.startIndex,
               trimmed[..<range.lowerBound].allSatisfy(\.isNumber) {
                let prefix = String(trimmed[..<range.upperBound]).trimmingCharacters(in: .whitespaces)
                let body = String(trimmed[range.upperBound...])
                return .numbered(indent: indent, prefix: prefix, text: body)
            }
        }
        return nil
    }

    private static func parseTableRow(_ trimmed: String) -> [String]? {
        guard trimmed.contains("|") else { return nil }
        var body = trimmed
        if body.hasPrefix("|") { body.removeFirst() }
        if body.hasSuffix("|") { body.removeLast() }
        let cells = body.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard cells.count >= 2 else { return nil }
        return cells
    }

    private static func isTableSeparator(_ trimmed: String, expectedColumns: Int?) -> Bool {
        guard let cells = parseTableRow(trimmed) else { return false }
        if let expectedColumns, cells.count != expectedColumns {
            return false
        }
        return cells.allSatisfy { cell in
            let stripped = cell.replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "")
            return stripped.isEmpty && cell.contains("-")
        }
    }

    private static func isChartFenceHeader(_ trimmed: String) -> Bool {
        guard trimmed.hasPrefix("```") else { return false }
        let lang = String(trimmed.dropFirst(3))
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        return lang == "chart" || lang == "graph"
    }

    private static func decodeChartSpec(from raw: String) -> ChartSpec? {
        guard let data = raw.data(using: .utf8),
              let spec = try? JSONDecoder().decode(ChartSpec.self, from: data),
              !spec.resolvedSeries.isEmpty else {
            return nil
        }
        return spec
    }

    private static func parseImage(_ trimmed: String) -> Block? {
        let pattern = #"^!\[([^\]]*)\]\(([^\)]+)\)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                  in: trimmed,
                  range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
              ),
              let altRange = Range(match.range(at: 1), in: trimmed),
              let sourceRange = Range(match.range(at: 2), in: trimmed) else {
            return nil
        }
        let alt = String(trimmed[altRange]).trimmingCharacters(in: .whitespaces)
        let source = String(trimmed[sourceRange]).trimmingCharacters(in: .whitespaces)
        guard !source.isEmpty else { return nil }
        return .image(alt: alt, source: source)
    }

    private static func stripInlineMarkdown(_ text: String) -> String {
        var result = text
        result = result.replacingOccurrences(
            of: #"!\[([^\]]*)\]\([^\)]+\)"#,
            with: "$1",
            options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: #"\[([^\]]+)\]\([^\)]+\)"#,
            with: "$1",
            options: .regularExpression
        )
        for token in ["***", "___", "**", "__", "~~", "`"] {
            result = result.replacingOccurrences(of: token, with: "")
        }
        result = result.replacingOccurrences(
            of: #"(^|[\s(])\*([^\*\n]+)\*([\s.,;:!?)]|$)"#,
            with: "$1$2$3",
            options: .regularExpression
        )
        return result
    }
}

private struct MarkdownAnswerView: View {
    let markdown: String
    @ObservedObject var theme: MorphTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(MarkdownFormatting.parseBlocks(markdown).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownFormatting.Block) -> some View {
        switch block {
        case let .heading(level, text):
            inlineText(text)
                .font(.system(size: level <= 1 ? 15 : (level == 2 ? 14 : 13.5), weight: .semibold))
                .foregroundColor(theme.textPrimary)
                .padding(.top, 2)
        case let .bullet(indent, text):
            HStack(alignment: .top, spacing: 8) {
                Text(indent > 0 ? "◦" : "•")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(theme.textSecondary)
                inlineText(text)
                    .font(.system(size: 13.5, weight: .regular))
                    .lineSpacing(3.5)
                    .foregroundColor(theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 14)
        case let .numbered(indent, prefix, text):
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
            .padding(.leading, CGFloat(indent) * 14)
        case let .blockquote(text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(theme.hairlineBorder)
                    .frame(width: 2)
                inlineText(text)
                    .font(.system(size: 13, weight: .regular))
                    .lineSpacing(3.5)
                    .foregroundColor(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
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
        case let .chart(spec):
            MarkdownChartView(spec: spec, theme: theme)
        case let .image(alt, source):
            MarkdownImageView(alt: alt, source: source, theme: theme)
        case let .table(headers, rows):
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(Array(headers.enumerated()), id: \.offset) { _, header in
                        inlineText(header)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(theme.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(theme.surfaceInset)

                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Divider().overlay(theme.hairlineSubtle)
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            inlineText(cell)
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundColor(theme.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
            )
        case .divider:
            Divider()
                .overlay(theme.hairlineSubtle)
                .padding(.vertical, 2)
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
        return Text(MarkdownFormatting.plainText(from: raw))
    }
}

struct MarkdownChartView: View {
    let spec: MarkdownFormatting.ChartSpec
    @ObservedObject var theme: MorphTheme
    var chartHeight: CGFloat = 176
    var isInteractive: Bool = true
    @State private var isHovered = false

    private let palette: [Color] = [
        .blue,
        .teal,
        .orange,
        .green,
        .pink,
        .cyan
    ]

    private var series: [MarkdownFormatting.ChartSeries] {
        spec.resolvedSeries
    }

    private var xTitle: String {
        if let xLabel = spec.xLabel, !xLabel.isEmpty {
            return xLabel
        }
        return "Category"
    }

    private var yTitle: String {
        if let yLabel = spec.yLabel, !yLabel.isEmpty {
            return yLabel
        }
        if let unit = spec.unit, !unit.isEmpty {
            return unit
        }
        return "Value"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if hasHeader {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let title = spec.title, !title.isEmpty {
                        Text(title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(theme.textPrimary)
                    }
                    Spacer(minLength: 0)
                    if let unit = spec.unit, !unit.isEmpty {
                        Text(unit)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(theme.textSecondary)
                    }
                }
            }

            chartBody
                .frame(height: chartHeight)
        }
        .padding(12)
        .background(theme.surfaceInset)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
        )
        .overlay(alignment: .topTrailing) {
            if isInteractive && isHovered {
                expandBadge
                    .padding(8)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            if isInteractive {
                isHovered = hovering
            }
        }
        .onTapGesture {
            if isInteractive {
                MorphVisualPreviewController.shared.showChart(spec)
            }
        }
    }

    private var expandBadge: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(theme.textPrimary)
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(theme.canvasBackground.opacity(0.86))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
            )
    }

    private var hasHeader: Bool {
        (spec.title?.isEmpty == false) || (spec.unit?.isEmpty == false)
    }

    @ViewBuilder
    private var chartBody: some View {
        switch spec.type {
        case .bar:
            cartesianChart {
                ForEach(series, id: \.name) { currentSeries in
                    ForEach(Array(currentSeries.points.enumerated()), id: \.offset) { _, point in
                        if series.count > 1 {
                            BarMark(
                                x: .value(xTitle, point.label),
                                y: .value(yTitle, point.value)
                            )
                            .foregroundStyle(by: .value("Series", currentSeries.name))
                            .position(by: .value("Series", currentSeries.name))
                            .cornerRadius(3)
                        } else {
                            BarMark(
                                x: .value(xTitle, point.label),
                                y: .value(yTitle, point.value)
                            )
                            .foregroundStyle(palette[0])
                            .cornerRadius(4)
                        }
                    }
                }
            }
        case .line:
            cartesianChart {
                ForEach(series, id: \.name) { currentSeries in
                    ForEach(Array(currentSeries.points.enumerated()), id: \.offset) { _, point in
                        LineMark(
                            x: .value(xTitle, point.label),
                            y: .value(yTitle, point.value)
                        )
                        .foregroundStyle(by: .value("Series", currentSeries.name))
                        .interpolationMethod(.catmullRom)

                        PointMark(
                            x: .value(xTitle, point.label),
                            y: .value(yTitle, point.value)
                        )
                        .foregroundStyle(by: .value("Series", currentSeries.name))
                    }
                }
            }
        case .area:
            cartesianChart {
                ForEach(series, id: \.name) { currentSeries in
                    ForEach(Array(currentSeries.points.enumerated()), id: \.offset) { _, point in
                        AreaMark(
                            x: .value(xTitle, point.label),
                            y: .value(yTitle, point.value)
                        )
                        .foregroundStyle(by: .value("Series", currentSeries.name))
                        .opacity(0.22)
                        .interpolationMethod(.catmullRom)

                        LineMark(
                            x: .value(xTitle, point.label),
                            y: .value(yTitle, point.value)
                        )
                        .foregroundStyle(by: .value("Series", currentSeries.name))
                        .interpolationMethod(.catmullRom)
                    }
                }
            }
        case .pie, .donut:
            let points = series.first?.points ?? []
            Chart(Array(points.enumerated()), id: \.offset) { _, point in
                SectorMark(
                    angle: .value(yTitle, max(0, point.value)),
                    innerRadius: spec.type == .donut ? .ratio(0.55) : .ratio(0),
                    angularInset: 1.5
                )
                .cornerRadius(3)
                .foregroundStyle(by: .value(xTitle, point.label))
            }
            .chartForegroundStyleScale(range: palette)
            .chartLegend(position: .trailing, alignment: .center, spacing: 8)
        }
    }

    @ViewBuilder
    private func cartesianChart<Content: ChartContent>(@ChartContentBuilder content: () -> Content) -> some View {
        Chart {
            content()
        }
        .chartForegroundStyleScale(range: palette)
        .chartLegend(series.count > 1 ? .visible : .hidden)
        .chartXAxis {
            AxisMarks { _ in
                AxisValueLabel()
                    .font(.system(size: 10.5))
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .chartYAxis {
            AxisMarks { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(theme.hairlineSubtle)
                AxisValueLabel()
                    .font(.system(size: 10.5))
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .modifier(ChartAxisLabelsModifier(xLabel: spec.xLabel, yLabel: spec.yLabel, color: theme.textSecondary))
    }
}

private struct ChartAxisLabelsModifier: ViewModifier {
    let xLabel: String?
    let yLabel: String?
    let color: Color

    func body(content: Content) -> some View {
        content
            .modifier(OptionalXAxisLabel(label: xLabel, color: color))
            .modifier(OptionalYAxisLabel(label: yLabel, color: color))
    }
}

private struct OptionalXAxisLabel: ViewModifier {
    let label: String?
    let color: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        if let label, !label.isEmpty {
            content.chartXAxisLabel(alignment: .center) {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(color)
            }
        } else {
            content
        }
    }
}

private struct OptionalYAxisLabel: ViewModifier {
    let label: String?
    let color: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        if let label, !label.isEmpty {
            content.chartYAxisLabel(position: .leading, alignment: .center) {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(color)
            }
        } else {
            content
        }
    }
}

struct MarkdownImageView: View {
    let alt: String
    let source: String
    @ObservedObject var theme: MorphTheme
    var maxHeight: CGFloat = 240
    var isInteractive: Bool = true
    @State private var isHovered = false

    private enum ImageSource {
        case local(NSImage?)
        case remote(URL)
        case invalid
    }

    private var resolvedSource: ImageSource {
        if source.hasPrefix("http://") || source.hasPrefix("https://"),
           let url = URL(string: source) {
            return .remote(url)
        }
        if source.hasPrefix("file://"),
           let url = URL(string: source) {
            return .local(NSImage(contentsOf: url))
        }
        if source.hasPrefix("~/") {
            let expanded = (source as NSString).expandingTildeInPath
            return .local(NSImage(contentsOfFile: expanded))
        }
        if source.hasPrefix("/") {
            return .local(NSImage(contentsOfFile: source))
        }
        let homeNode = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".morph/node", isDirectory: true)
        let directCandidate = homeNode.appendingPathComponent(source).path
        if FileManager.default.fileExists(atPath: directCandidate) {
            return .local(NSImage(contentsOfFile: directCandidate))
        }
        let workspaceCandidate = homeNode.appendingPathComponent("workspace", isDirectory: true)
            .appendingPathComponent(source).path
        if FileManager.default.fileExists(atPath: workspaceCandidate) {
            return .local(NSImage(contentsOfFile: workspaceCandidate))
        }
        return .invalid
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            imageContent
            if !alt.isEmpty {
                Text(alt)
                    .font(.system(size: 11.5))
                    .foregroundColor(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isInteractive && isHovered {
                expandBadge
                    .padding(8)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            if isInteractive {
                isHovered = hovering
            }
        }
        .onTapGesture {
            if isInteractive {
                MorphVisualPreviewController.shared.showImage(alt: alt, source: source)
            }
        }
    }

    private var expandBadge: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(theme.textPrimary)
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(theme.canvasBackground.opacity(0.86))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
            )
    }

    @ViewBuilder
    private var imageContent: some View {
        switch resolvedSource {
        case let .local(nsImage):
            if let nsImage {
                styledImage(Image(nsImage: nsImage))
            } else {
                fallbackView
            }
        case let .remote(url):
            AsyncImage(url: url) { phase in
                switch phase {
                case let .success(image):
                    styledImage(image)
                case .empty:
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .frame(height: 120)
                        .background(theme.surfaceInset)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
                        )
                case .failure:
                    fallbackView
                @unknown default:
                    fallbackView
                }
            }
        case .invalid:
            fallbackView
        }
    }

    private func styledImage(_ image: Image) -> some View {
        image
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(maxHeight: maxHeight)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
            )
    }

    private var fallbackView: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo")
                .font(.system(size: 13))
                .foregroundColor(theme.textSecondary)
            Text(alt.isEmpty ? source : alt)
                .font(.system(size: 12))
                .foregroundColor(theme.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surfaceInset)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
        )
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
