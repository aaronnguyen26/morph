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
                            agentRunner.clear()
                            model.islandMode = .conversation
                            isPromptFocused = true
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
                            model.conversationStore.startNewConversation()
                            agentRunner.clear()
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
                    onCreateNewBot: {
                        model.activeMentionQuery = nil
                        previousModeBeforeSheet = model.islandMode
                        model.islandMode = .createBot
                    }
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

                BotSwitcherPopover(model: model) {
                    previousModeBeforeSheet = model.islandMode
                    model.islandMode = .createBot
                }
                .padding(.top, 46)
                .padding(.leading, model.islandMode == .conversation ? 70 : 10)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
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
                    model.isBotSwitcherPresented = false
                    model.activeMentionQuery = nil
                    model.islandMode = .history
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
        let activeBot = model.conversationStore.activeBot
        let title = model.conversationStore.activeConversation?.title ?? "New Chat"

        return HStack(spacing: 10) {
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
                    previousModeBeforeSheet = .conversation
                    model.isBotSwitcherPresented = false
                    model.islandMode = .settings
                } label: {
                    Circle()
                        .fill(Color(red: 0.15, green: 0.79, blue: 0.25))
                        .frame(width: 11, height: 11)
                }
                .buttonStyle(.plain)
                .help("Settings")
            }
            .padding(.leading, 4)

            BotSwitcherPillButton(
                bot: activeBot,
                isExpanded: model.isBotSwitcherPresented,
                showAvatar: false
            ) {
                withAnimation(.easeInOut(duration: 0.16)) {
                    model.isBotSwitcherPresented.toggle()
                }
            }

            Spacer(minLength: 4)

            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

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
                    model.isBotSwitcherPresented = false
                    model.islandMode = .history
                }
                .help("Conversations")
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
        let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !agentRunner.isRunning else { return }
        submitConversationMessage(trimmed)
    }

    private func submitConversationMessage(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !agentRunner.isRunning else { return }

        let (resolvedBot, cleanPrompt) = model.conversationStore.resolveMentionedBotAndPrompt(from: trimmed)
        model.conversationStore.selectBot(resolvedBot.id)
        let contextualGoal = model.conversationStore.buildContextualGoal(for: cleanPrompt, bot: resolvedBot)
        model.conversationStore.appendUserTurn(cleanPrompt, botID: resolvedBot.id)
        model.isBotSwitcherPresented = false
        model.activeMentionQuery = nil
        model.islandMode = .conversation
        lastSubmittedGoal = contextualGoal
        promptText = ""
        _ = agentRunner.submit(goal: contextualGoal)
        if UserDefaults.standard.bool(forKey: "morph.autoHideOnSubmit") {
            dismissPopup()
        }
    }

    private func startNewChat() {
        agentRunner.clear()
        MorphSandboxBrowser.shared.clearPreview()
        model.conversationStore.startNewConversation()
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
        let hasPromptText = !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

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
                        } else if model.shouldShowDirectAnswerRunningRow {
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

                Image(systemName: "paperclip")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(theme.textTertiary)

                Image(systemName: "mic")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(theme.textTertiary)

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

                    Text(turn.text)
                        .font(.system(size: 13.5))
                        .foregroundColor(theme.textPrimary)
                        .lineSpacing(3.5)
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
                if hasAnswer {
                    Divider().overlay(theme.hairlineSubtle)
                }
            } else if model.shouldShowDirectAnswerRunningRow {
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
