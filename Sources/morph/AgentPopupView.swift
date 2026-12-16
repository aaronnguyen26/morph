import SwiftUI
import AppKit

/// Pure macOS Spotlight-style floating command bar (`⌘⇧M`) for Morph.
public struct AgentPopupView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var agentRunner: AgentRunner
    @ObservedObject private var sandboxBrowser = MorphSandboxBrowser.shared
    var onClose: () -> Void

    @State private var promptText: String = ""
    @State private var expandedStepIDs: Set<UUID> = []
    @State private var isApprovalExpanded: Bool = false
    @State private var isErrorExpanded: Bool = false
    @State private var isBrowserScreenExpanded: Bool = true
    @State private var copiedAnswer: Bool = false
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
        agentRunner.steps.isEmpty
            && agentRunner.pendingApproval == nil
            && agentRunner.finalAnswer == nil
            && (agentRunner.errorMessage?.isEmpty ?? true)
            && !agentRunner.isRunning
    }

    public var body: some View {
        VStack(spacing: 0) {
            commandBar
                .frame(height: isIdle ? MorphController.agentPopupCompactHeight : 54)

            if !isIdle {
                Divider()
                    .overlay(borderHairline)

                activeContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(popupBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(borderHairline, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear {
            if agentRunner.availableModels.isEmpty {
                Task { await agentRunner.refreshModels() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                isPromptFocused = true
            }
        }
        .onChange(of: agentRunner.pendingApproval?.id) { _, _ in
            isApprovalExpanded = false
        }
        .onExitCommand {
            dismissPopup()
        }
    }

    // MARK: - Styling (pinned to darkAqua HUD appearance for consistent legibility)

    private var popupBackground: some View {
        VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow)
    }

    private var borderHairline: Color {
        Color.white.opacity(0.12)
    }

    private var primaryText: Color {
        Color.white.opacity(0.94)
    }

    private var secondaryText: Color {
        Color.white.opacity(0.56)
    }

    private var tertiaryText: Color {
        Color.white.opacity(0.38)
    }

    private var subtleHoverFill: Color {
        Color.white.opacity(0.08)
    }

    // MARK: - Command Bar

    private var commandBar: some View {
        HStack(spacing: 10) {
            statusLeadingIcon

            TextField("Ask Morph to do anything...", text: $promptText)
                .textFieldStyle(.plain)
                .font(.system(size: 15.5, weight: .regular))
                .foregroundColor(primaryText)
                .focused($isPromptFocused)
                .onSubmit {
                    if !agentRunner.isRunning {
                        submitPrompt()
                    }
                }

            if agentRunner.isRunning {
                Button {
                    agentRunner.cancel()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 9, weight: .semibold))
                        Text("Stop")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(primaryText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .continuous)
                            .fill(subtleHoverFill)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(borderHairline, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("Stop Morph")
            } else if !isIdle {
                Button {
                    clearSession()
                } label: {
                    Text("Clear")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(subtleHoverFill.opacity(0.6))
                        )
                }
                .buttonStyle(.plain)
                .help("Clear results")
            } else {
                modelBadge
            }

            settingsButton
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var statusLeadingIcon: some View {
        if agentRunner.pendingApproval != nil {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.orange)
                .frame(width: 18, height: 18)
        } else if agentRunner.isRunning {
            ProgressView()
                .controlSize(.small)
                .frame(width: 18, height: 18)
        } else {
            Image(systemName: "sparkles")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(secondaryText)
                .frame(width: 18, height: 18)
        }
    }

    private var modelBadge: some View {
        let label: String = {
            if !agentRunner.selectedModel.isEmpty {
                return agentRunner.selectedModel
            }
            return agentRunner.isOllamaReachable ? "No model" : "Offline"
        }()

        return HStack(spacing: 5) {
            Circle()
                .fill(agentRunner.isOllamaReachable ? Color.green.opacity(0.85) : Color.white.opacity(0.28))
                .frame(width: 5, height: 5)
            Text(label)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundColor(tertiaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.05))
        )
    }

    private var settingsButton: some View {
        Button {
            MorphController.shared?.presentConnectorsSettings()
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(tertiaryText)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(Color.white.opacity(0.05))
                )
        }
        .buttonStyle(.plain)
        .help("Connectors & Settings (⌘,)")
    }

    // MARK: - Actions

    private func submitPrompt() {
        let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !agentRunner.isRunning else { return }
        expandedStepIDs.removeAll()
        _ = agentRunner.submit(goal: trimmed)
    }

    private func clearSession() {
        agentRunner.clear()
        promptText = ""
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
                Divider().overlay(borderHairline)
            }

            if let error = agentRunner.errorMessage, !error.isEmpty {
                inlineErrorRow(error)
                Divider().overlay(borderHairline)
            }

            if shouldShowMiniBrowserBar {
                miniBrowserCard
                Divider().overlay(borderHairline)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !agentRunner.steps.isEmpty {
                            executionHeader
                        }

                        ForEach(agentRunner.steps) { step in
                            stepRow(step)
                                .id(step.id)
                        }

                        if agentRunner.isRunning && agentRunner.pendingApproval == nil {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("Morph is working · Esc to hide")
                                    .font(.system(size: 12))
                                    .foregroundColor(secondaryText)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .id("running-indicator")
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

    private var executionHeader: some View {
        let total = agentRunner.steps.count
        let completed = agentRunner.steps.filter { $0.status == .succeeded }.count
        let label = agentRunner.isRunning
            ? "Plan & Tool Execution · Step \(total)"
            : "Execution Log · \(completed)/\(total) succeeded"

        return HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(tertiaryText)
                .textCase(.uppercase)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .padding(.bottom, 4)
    }

    private var hasActiveBrowserStep: Bool {
        agentRunner.steps.contains { $0.toolName.hasPrefix("browser_") }
    }

    private var shouldShowMiniBrowserBar: Bool {
        if sandboxBrowser.lastSnapshotImage != nil || sandboxBrowser.isBusy || sandboxBrowser.isInteractiveWindowPresented || sandboxBrowser.needsUserSignIn {
            return true
        }
        if hasActiveBrowserStep, let url = sandboxBrowser.currentURL, !url.isEmpty, url != "about:blank" {
            return true
        }
        return false
    }

    private var miniBrowserCard: some View {
        let titleText: String = {
            if let title = sandboxBrowser.pageTitle, !title.isEmpty {
                return title
            }
            return "Morph Local Browser"
        }()

        let hasValidURL = !(sandboxBrowser.currentURL ?? "").isEmpty && sandboxBrowser.currentURL != "about:blank"
        let highlightSignIn = sandboxBrowser.needsUserSignIn && hasValidURL && !sandboxBrowser.isInteractiveWindowPresented

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(secondaryText)
                    .frame(width: 16, height: 16)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(titleText)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(primaryText)
                            .lineLimit(1)

                        Text("Mini-Computer")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(tertiaryText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.white.opacity(0.06))
                            )
                    }

                    if let url = sandboxBrowser.currentURL, !url.isEmpty {
                        Text(url)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(tertiaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 8)

                if sandboxBrowser.isBusy {
                    ProgressView()
                        .controlSize(.mini)
                }

                Button {
                    if sandboxBrowser.isInteractiveWindowPresented {
                        sandboxBrowser.dismissInteractiveWindow()
                    } else {
                        sandboxBrowser.presentInteractiveWindow()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: sandboxBrowser.isInteractiveWindowPresented
                              ? "xmark.circle"
                              : (highlightSignIn ? "person.crop.circle.badge.exclamationmark" : "person.crop.circle.badge.checkmark"))
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(sandboxBrowser.isInteractiveWindowPresented
                             ? "Close Window"
                             : (highlightSignIn ? "Sign In Required" : "Sign In"))
                            .font(.system(size: 10.5, weight: highlightSignIn ? .semibold : .medium))
                    }
                    .foregroundColor((sandboxBrowser.isInteractiveWindowPresented || highlightSignIn) ? primaryText : secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(
                                sandboxBrowser.isInteractiveWindowPresented
                                    ? Color.white.opacity(0.14)
                                    : (highlightSignIn ? Color.orange.opacity(0.26) : subtleHoverFill)
                            )
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                highlightSignIn ? Color.orange.opacity(0.55) : borderHairline,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .help("Open Morph's local browser window to inspect or sign into accounts")

                if sandboxBrowser.lastSnapshotImage != nil || sandboxBrowser.isBusy {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            isBrowserScreenExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isBrowserScreenExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                            Text(isBrowserScreenExpanded ? "Hide Screen" : "Show Screen")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundColor(secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(subtleHoverFill)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(borderHairline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if isBrowserScreenExpanded {
                if let snapshot = sandboxBrowser.lastSnapshotImage {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.black.opacity(0.35))

                        Image(nsImage: snapshot)
                            .resizable()
                            .aspectRatio(16.0 / 10.0, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(borderHairline, lineWidth: 1)
                    )
                } else if sandboxBrowser.isBusy {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.black.opacity(0.28))

                        VStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Loading Morph Local Browser...")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(secondaryText)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 240)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(borderHairline, lineWidth: 1)
                    )
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.03))
    }

    // MARK: - Approval Bar

    private func inlineApprovalRow(_ approval: AgentApprovalRequest) -> some View {
        let details = approval.argumentsSummary.isEmpty ? approval.reason : approval.argumentsSummary
        let meta = ToolPresentation.metadata(for: approval.toolName)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 7, height: 7)

                Text(meta.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(primaryText)

                Text(approval.toolName)
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundColor(tertiaryText)

                if !details.isEmpty {
                    Button {
                        isApprovalExpanded.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Text(details)
                                .font(.system(size: 11.5))
                                .foregroundColor(secondaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Image(systemName: isApprovalExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundColor(secondaryText)
                        }
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 8)

                Button("Deny") {
                    agentRunner.denyPending()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(secondaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                )

                Button("Approve") {
                    agentRunner.approvePending()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(primaryText)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.orange.opacity(0.26))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.55), lineWidth: 1)
                )
            }

            if isApprovalExpanded && !details.isEmpty {
                ScrollView {
                    Text(details)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(primaryText.opacity(0.86))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 100)
                .padding(.leading, 17)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Color.orange.opacity(0.07))
    }

    // MARK: - Error Row

    private func inlineErrorRow(_ message: String) -> some View {
        Button {
            isErrorExpanded.toggle()
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 6, height: 6)
                    .padding(.top, 5)
                Text(message)
                    .font(.system(size: 12))
                    .foregroundColor(primaryText)
                    .textSelection(.enabled)
                    .lineLimit(isErrorExpanded ? nil : 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                    stepIndicator(step.status, verified: step.verified)
                        .frame(width: 12, height: 12)

                    Image(systemName: meta.icon)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(secondaryText)
                        .frame(width: 14)

                    Text(meta.label)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(primaryText)

                    if !summaryText.isEmpty {
                        Text(summaryText)
                            .font(.system(size: 11.5))
                            .foregroundColor(secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 8)

                    if let durationMs = step.durationMs {
                        Text(formatDuration(durationMs))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(tertiaryText)
                    }

                    if hasDetails {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundColor(tertiaryText)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded && hasDetails {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(step.toolName)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundColor(tertiaryText)
                        if !step.argumentsSummary.isEmpty && !step.summary.isEmpty {
                            Text(step.argumentsSummary)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(secondaryText)
                                .textSelection(.enabled)
                        }
                        if !step.output.isEmpty {
                            Text(step.output)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(step.status == .failed ? Color.red.opacity(0.9) : primaryText.opacity(0.84))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                .padding(.leading, 40)
                .padding(.trailing, 16)
                .padding(.bottom, 6)
            }
        }
    }

    @ViewBuilder
    private func stepIndicator(_ status: AgentStepStatus, verified: Bool) -> some View {
        switch status {
        case .running:
            ProgressView()
                .controlSize(.mini)
        case .pendingApproval:
            Circle()
                .fill(Color.orange)
                .frame(width: 5, height: 5)
        case .succeeded:
            Image(systemName: verified ? "checkmark.circle.fill" : "checkmark")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(verified ? Color.green.opacity(0.85) : secondaryText)
        case .failed:
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.red)
        case .denied:
            Image(systemName: "nosign")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.orange)
        }
    }

    // MARK: - Final Answer

    private func finalAnswerView(_ answer: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !agentRunner.steps.isEmpty {
                Divider()
                    .overlay(borderHairline)
                    .padding(.bottom, 4)
            }

            HStack(alignment: .top, spacing: 10) {
                Text(answer)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundColor(primaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(answer, forType: .string)
                    copiedAnswer = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copiedAnswer = false
                    }
                } label: {
                    Text(copiedAnswer ? "Copied" : "Copy")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(secondaryText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(subtleHoverFill)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, agentRunner.steps.isEmpty ? 4 : 6)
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

private enum ToolPresentation {
    struct Metadata {
        let label: String
        let icon: String
    }

    static func metadata(for toolName: String) -> Metadata {
        switch toolName {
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

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.appearance = NSAppearance(named: .darkAqua)
    }
}
