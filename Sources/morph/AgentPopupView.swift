import SwiftUI
import AppKit

/// Pure macOS Spotlight-style floating command & Second Brain bar (`⌘⇧M`) for Polar.
public struct AgentPopupView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var agentRunner: AgentRunner
    var onClose: () -> Void

    @State private var promptText: String = ""
    @State private var selectedMode: CommandMode = .task
    @State private var expandedStepIDs: Set<UUID> = []
    @State private var isApprovalExpanded: Bool = false
    @State private var isErrorExpanded: Bool = false
    @State private var copiedAnswer: Bool = false
    @State private var brainSnapshot: BrainSnapshot = .empty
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

    // MARK: - Modes

    private enum CommandMode: String, CaseIterable, Identifiable {
        case task = "Task"
        case screen = "Screen"
        case browser = "Browser"
        case brain = "Brain"

        var id: String { rawValue }

        var iconName: String {
            switch self {
            case .task: return "sparkles"
            case .screen: return "eye"
            case .browser: return "globe"
            case .brain: return "brain.head.profile"
            }
        }

        var placeholder: String {
            switch self {
            case .task: return "Ask Polar or assign a task..."
            case .screen: return "Ask Polar about what's on your screen..."
            case .browser: return "Send Polar to browse in the background..."
            case .brain: return "Recall or save a note to Second Brain..."
            }
        }

        func formattedGoal(from input: String) -> String {
            switch self {
            case .task:
                return input
            case .screen:
                return "[Focus: Screen Context / Vision] \(input)"
            case .browser:
                return "[Focus: Background Sandbox Browser] \(input)"
            case .brain:
                return "[Focus: Second Brain Memory] \(input)"
            }
        }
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
                .frame(height: 41)

            Divider()
                .overlay(borderHairline)

            capabilityStrip
                .frame(height: 26)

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
            refreshBrainSnapshot()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                isPromptFocused = true
            }
        }
        .onChange(of: agentRunner.isRunning) { _, running in
            if !running {
                refreshBrainSnapshot()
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

    private var activeChipFill: Color {
        Color.white.opacity(0.16)
    }

    // MARK: - Command Bar

    private var commandBar: some View {
        HStack(spacing: 10) {
            statusLeadingIcon

            TextField(selectedMode.placeholder, text: $promptText)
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
                .help("Stop Polar")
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
            Image(systemName: selectedMode.iconName)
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

    // MARK: - Capability & Second Brain Strip

    private var capabilityStrip: some View {
        HStack(spacing: 6) {
            ForEach(CommandMode.allCases) { mode in
                let isSelected = selectedMode == mode
                Button {
                    selectedMode = mode
                    isPromptFocused = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: mode.iconName)
                            .font(.system(size: 9.5, weight: .medium))
                        Text(mode.rawValue)
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                    }
                    .foregroundColor(isSelected ? primaryText : secondaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(isSelected ? activeChipFill : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 8)

            secondBrainAndBackgroundIndicator
        }
        .padding(.horizontal, 14)
    }

    @ViewBuilder
    private var secondBrainAndBackgroundIndicator: some View {
        if agentRunner.isRunning {
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 5, height: 5)
                Text("Background · Esc to hide")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(secondaryText)
            }
        } else if brainSnapshot.count > 0 {
            HStack(spacing: 5) {
                Image(systemName: "brain")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(tertiaryText)
                Text(brainStatusLabel)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(tertiaryText)
                    .lineLimit(1)
            }
        } else {
            Text("⏎ Run · Esc Hide")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(tertiaryText)
        }
    }

    private var brainStatusLabel: String {
        if let latest = brainSnapshot.recentTopic, !latest.isEmpty {
            return "\(brainSnapshot.count) memories · \(latest)"
        }
        return "\(brainSnapshot.count) \(brainSnapshot.count == 1 ? "memory" : "memories")"
    }

    // MARK: - Actions

    private func submitPrompt() {
        let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !agentRunner.isRunning else { return }
        expandedStepIDs.removeAll()
        let goal = selectedMode.formattedGoal(from: trimmed)
        _ = agentRunner.submit(goal: goal)
    }

    private func clearSession() {
        agentRunner.clear()
        promptText = ""
        expandedStepIDs.removeAll()
        isApprovalExpanded = false
        isErrorExpanded = false
        isPromptFocused = true
        refreshBrainSnapshot()
    }

    /// Dismisses the Spotlight bar without cancelling an active background Polar task.
    private func dismissPopup() {
        if let controller = MorphController.shared {
            controller.dismissAgentPopup()
        } else {
            onClose()
        }
    }

    private func refreshBrainSnapshot() {
        Task.detached(priority: .utility) {
            let snapshot = BrainSnapshot.loadFromDisk()
            await MainActor.run {
                brainSnapshot = snapshot
            }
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
                                Text("Polar is working…")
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
        default:
            return Metadata(label: toolName, icon: "wrench.and.screwdriver")
        }
    }
}

// MARK: - Lightweight Second Brain Status Reader

private struct BrainSnapshot: Sendable {
    let count: Int
    let recentTopic: String?

    static let empty = BrainSnapshot(count: 0, recentTopic: nil)

    static func loadFromDisk() -> BrainSnapshot {
        let brainDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".morph", isDirectory: true)
            .appendingPathComponent("brain", isDirectory: true)

        guard let files = try? FileManager.default.contentsOfDirectory(
            at: brainDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return .empty
        }

        let jsonFiles = files.filter { $0.pathExtension.lowercased() == "json" }
        guard !jsonFiles.isEmpty else { return .empty }

        var totalCount = 0
        var latestDate: Date = .distantPast
        var latestTopic: String?

        for file in jsonFiles {
            guard let data = try? Data(contentsOf: file),
                  let raw = try? JSONSerialization.jsonObject(with: data) else {
                continue
            }

            if let array = raw as? [[String: Any]] {
                totalCount += array.count
                for item in array {
                    if let topic = extractTopic(from: item),
                       let modDate = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate),
                       modDate >= latestDate {
                        latestDate = modDate
                        latestTopic = topic
                    }
                }
            } else if let dict = raw as? [String: Any] {
                if let entries = dict["memories"] as? [[String: Any]] ?? dict["items"] as? [[String: Any]] {
                    totalCount += entries.count
                    if let last = entries.last, let topic = extractTopic(from: last) {
                        latestTopic = topic
                    }
                } else {
                    totalCount += 1
                    if let topic = extractTopic(from: dict),
                       let modDate = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate),
                       modDate >= latestDate {
                        latestDate = modDate
                        latestTopic = topic
                    }
                }
            }
        }

        if let topic = latestTopic, topic.count > 26 {
            latestTopic = String(topic.prefix(23)) + "..."
        }
        return BrainSnapshot(count: totalCount, recentTopic: latestTopic)
    }

    private static func extractTopic(from dict: [String: Any]) -> String? {
        for key in ["topic", "key", "title", "summary", "content"] {
            if let value = dict[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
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
