import SwiftUI
import AppKit

struct HighlightedMentionField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let bots: [MorphBot]
    let fontSize: CGFloat
    let isDark: Bool
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingHead
        field.cell?.isScrollable = true
        field.allowsEditingTextAttributes = true
        field.font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        field.textColor = isDark ? NSColor(white: 0.96, alpha: 1.0) : NSColor.labelColor
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: isDark ? NSColor(white: 1.0, alpha: 0.36) : NSColor.tertiaryLabelColor
            ]
        )
        field.attributedStringValue = attributedText(for: text)
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        nsView.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: isDark ? NSColor(white: 1.0, alpha: 0.36) : NSColor.tertiaryLabelColor
            ]
        )
        if nsView.stringValue != text {
            nsView.attributedStringValue = attributedText(for: text)
        } else if let editor = nsView.currentEditor() as? NSTextView {
            let selected = editor.selectedRange()
            editor.textStorage?.setAttributedString(attributedText(for: text))
            if selected.location <= (text as NSString).length {
                editor.setSelectedRange(selected)
            }
        }
    }

    fileprivate func attributedText(for value: String) -> NSAttributedString {
        let baseColor = isDark ? NSColor(white: 0.96, alpha: 1.0) : NSColor.labelColor
        let attributed = NSMutableAttributedString(
            string: value,
            attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: baseColor
            ]
        )
        let nsValue = value as NSString
        for bot in bots {
            let handle = "@\(bot.mentionHandle)"
            var searchRange = NSRange(location: 0, length: nsValue.length)
            while searchRange.location < nsValue.length {
                let found = nsValue.range(of: handle, options: [.caseInsensitive], range: searchRange)
                guard found.location != NSNotFound else { break }
                let endIndex = found.location + found.length
                let isBoundary = endIndex == nsValue.length ||
                    CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(nsValue.character(at: endIndex)) ?? " ")
                if isBoundary {
                    let mentionColor: NSColor = bot.accent == .pearl
                        ? (isDark ? NSColor(red: 0.56, green: 0.78, blue: 1.0, alpha: 1.0) : NSColor.systemBlue)
                        : NSColor(bot.accent.color)
                    attributed.addAttributes([
                        .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                        .foregroundColor: mentionColor
                    ], range: found)
                }
                searchRange = NSRange(location: endIndex, length: nsValue.length - endIndex)
            }
        }
        return attributed
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: HighlightedMentionField

        init(_ parent: HighlightedMentionField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let updated = field.stringValue
            if parent.text != updated {
                parent.text = updated
            }
            if let editor = field.currentEditor() as? NSTextView {
                let selected = editor.selectedRange()
                editor.textStorage?.setAttributedString(parent.attributedText(for: updated))
                if selected.location <= (updated as NSString).length {
                    editor.setSelectedRange(selected)
                }
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            return false
        }
    }
}

struct MentionBotPopover: View {
    let bots: [MorphBot]
    @ObservedObject private var theme = MorphTheme.shared
    let onSelectBot: (MorphBot) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("MENTION A BOT")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundColor(theme.textTertiary)
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 2)

            if bots.isEmpty {
                Text("No matching bot")
                    .font(.system(size: 12))
                    .foregroundColor(theme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            } else {
                ForEach(bots) { bot in
                    Button {
                        onSelectBot(bot)
                    } label: {
                        HStack(spacing: 10) {
                            BotAvatarBadge(bot: bot, size: 26)

                            VStack(alignment: .leading, spacing: 1) {
                                Text("@\(bot.mentionHandle)")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(theme.textPrimary)
                                Text(bot.subtitle)
                                    .font(.system(size: 10.5, weight: .regular))
                                    .foregroundColor(theme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.cardBackgroundSubtle.opacity(0.5))
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mention-bot-item-\(bot.id)")
                }
            }
        }
        .padding(8)
        .frame(width: 264)
        .background(
            ZStack {
                MorphVisualEffectBlur(material: .popover, blendingMode: .withinWindow, isDark: theme.isDark)
                theme.islandSurfaceColor.opacity(0.94)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.35), radius: 14, x: 0, y: 6)
    }
}

struct PlushBudAvatarView: View {
    let style: PlushBudStyle
    var size: CGFloat = 24

    private var palette: (highlight: Color, mid: Color, shadow: Color) {
        switch style {
        case .cream:
            return (Color(red: 1.0, green: 0.98, blue: 0.95), Color(red: 0.94, green: 0.89, blue: 0.83), Color(red: 0.81, green: 0.72, blue: 0.63))
        case .denim:
            return (Color(red: 0.61, green: 0.77, blue: 0.96), Color(red: 0.35, green: 0.55, blue: 0.82), Color(red: 0.20, green: 0.34, blue: 0.56))
        case .honeyScarf:
            return (Color(red: 1.0, green: 0.88, blue: 0.64), Color(red: 0.92, green: 0.67, blue: 0.29), Color(red: 0.68, green: 0.43, blue: 0.09))
        case .mintBeanie:
            return (Color(red: 0.70, green: 0.94, blue: 0.87), Color(red: 0.37, green: 0.77, blue: 0.65), Color(red: 0.18, green: 0.49, blue: 0.40))
        case .peachSprout:
            return (Color(red: 1.0, green: 0.76, blue: 0.68), Color(red: 0.95, green: 0.51, blue: 0.41), Color(red: 0.72, green: 0.29, blue: 0.21))
        case .berryEarmuffs:
            return (Color(red: 0.97, green: 0.70, blue: 0.78), Color(red: 0.86, green: 0.41, blue: 0.55), Color(red: 0.59, green: 0.20, blue: 0.33))
        case .sunnyShades:
            return (Color(red: 1.0, green: 0.91, blue: 0.55), Color(red: 0.95, green: 0.75, blue: 0.22), Color(red: 0.72, green: 0.50, blue: 0.08))
        case .terracottaBeret:
            return (Color(red: 0.94, green: 0.64, blue: 0.52), Color(red: 0.80, green: 0.42, blue: 0.28), Color(red: 0.56, green: 0.25, blue: 0.15))
        case .cloudSleepy:
            return (Color(red: 0.82, green: 0.89, blue: 0.98), Color(red: 0.58, green: 0.70, blue: 0.88), Color(red: 0.37, green: 0.48, blue: 0.68))
        }
    }

    var body: some View {
        let colors = palette
        ZStack {
            if style == .berryEarmuffs {
                HStack(spacing: size * 0.72) {
                    Circle()
                        .fill(Color(red: 0.98, green: 0.95, blue: 0.91))
                        .frame(width: size * 0.24, height: size * 0.28)
                    Circle()
                        .fill(Color(red: 0.98, green: 0.95, blue: 0.91))
                        .frame(width: size * 0.24, height: size * 0.28)
                }
            }

            RoundedRectangle(cornerRadius: size * 0.44, style: .continuous)
                .fill(
                    RadialGradient(
                        colors: [colors.highlight, colors.mid, colors.shadow],
                        center: UnitPoint(x: 0.35, y: 0.26),
                        startRadius: size * 0.05,
                        endRadius: size * 0.72
                    )
                )
                .frame(width: size, height: size)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.44, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.32), lineWidth: 0.5)
                )

            if style == .mintBeanie {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.24, green: 0.29, blue: 0.36), Color(red: 0.14, green: 0.17, blue: 0.23)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: size * 0.76, height: size * 0.30)
                    .offset(y: -size * 0.36)
            } else if style == .terracottaBeret {
                Capsule()
                    .fill(Color(red: 0.65, green: 0.20, blue: 0.14))
                    .frame(width: size * 0.74, height: size * 0.24)
                    .rotationEffect(.degrees(-8))
                    .offset(y: -size * 0.36)
            } else if style == .peachSprout {
                HStack(spacing: 1) {
                    Ellipse()
                        .fill(Color(red: 0.32, green: 0.74, blue: 0.45))
                        .frame(width: size * 0.22, height: size * 0.13)
                        .rotationEffect(.degrees(-25))
                    Ellipse()
                        .fill(Color(red: 0.42, green: 0.82, blue: 0.52))
                        .frame(width: size * 0.22, height: size * 0.13)
                        .rotationEffect(.degrees(25))
                }
                .offset(y: -size * 0.50)
            }

            VStack(spacing: size * 0.04) {
                if style == .sunnyShades {
                    HStack(spacing: size * 0.06) {
                        RoundedRectangle(cornerRadius: size * 0.08, style: .continuous)
                            .fill(Color(red: 0.12, green: 0.12, blue: 0.15))
                            .frame(width: size * 0.26, height: size * 0.18)
                        RoundedRectangle(cornerRadius: size * 0.08, style: .continuous)
                            .fill(Color(red: 0.12, green: 0.12, blue: 0.15))
                            .frame(width: size * 0.26, height: size * 0.18)
                    }
                } else if style == .cloudSleepy {
                    HStack(spacing: size * 0.18) {
                        Capsule()
                            .fill(Color(red: 0.16, green: 0.18, blue: 0.24))
                            .frame(width: size * 0.13, height: max(1.5, size * 0.05))
                        Capsule()
                            .fill(Color(red: 0.16, green: 0.18, blue: 0.24))
                            .frame(width: size * 0.13, height: max(1.5, size * 0.05))
                    }
                } else {
                    HStack(spacing: size * 0.20) {
                        eyeDot
                        eyeDot
                    }
                }

                HStack(spacing: size * 0.26) {
                    Ellipse()
                        .fill(Color(red: 0.96, green: 0.46, blue: 0.46).opacity(0.45))
                        .frame(width: size * 0.14, height: size * 0.08)
                    Ellipse()
                        .fill(Color(red: 0.96, green: 0.46, blue: 0.46).opacity(0.45))
                        .frame(width: size * 0.14, height: size * 0.08)
                }
            }
            .offset(y: size * 0.04)

            if style == .honeyScarf {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.85, green: 0.36, blue: 0.29), Color(red: 0.65, green: 0.22, blue: 0.15)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: size * 0.80, height: size * 0.20)
                    .offset(y: size * 0.38)
            }
        }
        .frame(width: size, height: size)
    }

    private var eyeDot: some View {
        ZStack(alignment: .topLeading) {
            Circle()
                .fill(Color(red: 0.14, green: 0.12, blue: 0.13))
                .frame(width: max(2.5, size * 0.11), height: max(2.5, size * 0.11))
            Circle()
                .fill(Color.white.opacity(0.9))
                .frame(width: max(1, size * 0.04), height: max(1, size * 0.04))
                .offset(x: size * 0.02, y: size * 0.018)
        }
    }
}

struct BotAvatarBadge: View {
    let bot: MorphBot
    var size: CGFloat = 20

    var body: some View {
        PlushBudAvatarView(style: bot.budStyle, size: size)
    }
}

struct BotSwitcherPillButton: View {
    @ObservedObject private var theme = MorphTheme.shared
    let bot: MorphBot
    var effortLevel: MorphEffortLevel = .medium
    let isExpanded: Bool
    var showAvatar: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if showAvatar {
                    BotAvatarBadge(bot: bot, size: 18)
                }
                Text("\(bot.name) · \(effortLevel.shortLabel)")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(theme.textSecondary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
            }
            .padding(.leading, showAvatar ? 4 : 11)
            .padding(.trailing, 10)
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
        .accessibilityIdentifier("spotlight-bot-switcher-button")
    }
}

struct IslandCircleIconButton: View {
    @ObservedObject private var theme = MorphTheme.shared
    let systemName: String
    let accessibilityLabelText: String
    let identifier: String
    var isActive: Bool = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(isActive || isHovering ? theme.textPrimary : theme.textSecondary)
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(isActive || isHovering ? theme.elevatedHoverBackground : theme.inactivePillBackground)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovering = hovering
            }
        }
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityIdentifier(identifier)
    }
}

struct EffortLevelSliderView: View {
    @Binding var effortLevel: MorphEffortLevel
    @ObservedObject private var theme = MorphTheme.shared

    private let thumbSize: CGFloat = 14
    private let trackHeight: CGFloat = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("EFFORT LEVEL")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.5)
                    .foregroundColor(theme.textTertiary)
                Spacer()
                Text(effortLevel.displayName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
            }

            GeometryReader { geo in
                let usableWidth = max(1, geo.size.width - thumbSize)
                let currentIndex = effortLevel.stepIndex
                let activeFraction = CGFloat(currentIndex) / 3.0
                let thumbCenterX = thumbSize / 2 + usableWidth * activeFraction

                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(theme.cardBackgroundSubtle)
                        .frame(height: trackHeight)
                        .padding(.horizontal, thumbSize / 2)

                    Capsule(style: .continuous)
                        .fill(theme.textPrimary.opacity(0.85))
                        .frame(width: max(0, thumbCenterX - thumbSize / 2), height: trackHeight)
                        .padding(.leading, thumbSize / 2)

                    ForEach(0..<4, id: \.self) { step in
                        let stepX = thumbSize / 2 + usableWidth * CGFloat(step) / 3.0
                        Circle()
                            .fill(step <= currentIndex ? theme.textPrimary : theme.textTertiary.opacity(0.5))
                            .frame(width: 6, height: 6)
                            .position(x: stepX, y: geo.size.height / 2)
                    }

                    Circle()
                        .fill(theme.textPrimary)
                        .overlay(
                            Circle()
                                .strokeBorder(theme.islandSurfaceColor, lineWidth: 1.5)
                        )
                        .frame(width: thumbSize, height: thumbSize)
                        .shadow(color: Color.black.opacity(0.25), radius: 2, x: 0, y: 1)
                        .position(x: thumbCenterX, y: geo.size.height / 2)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let clampedX = min(max(value.location.x - thumbSize / 2, 0), usableWidth)
                            let ratio = usableWidth > 0 ? clampedX / usableWidth : 0
                            let idx = Int((ratio * 3.0).rounded())
                            let nextLevel = MorphEffortLevel.from(stepIndex: idx)
                            if nextLevel != effortLevel {
                                effortLevel = nextLevel
                                MorphHaptics.alignment()
                            }
                        }
                )
            }
            .frame(height: 20)

            HStack(spacing: 0) {
                ForEach(Array(MorphEffortLevel.allCases.enumerated()), id: \.element) { index, level in
                    Button {
                        if effortLevel != level {
                            effortLevel = level
                            MorphHaptics.alignment()
                        }
                    } label: {
                        Text(level.shortLabel)
                            .font(.system(size: 10.5, weight: level == effortLevel ? .semibold : .regular))
                            .foregroundColor(level == effortLevel ? theme.textPrimary : theme.textTertiary)
                    }
                    .buttonStyle(.plain)

                    if index < MorphEffortLevel.allCases.count - 1 {
                        Spacer(minLength: 0)
                    }
                }
            }

            Text(effortLevel.subtitle)
                .font(.system(size: 10.5))
                .foregroundColor(theme.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bot-switcher-effort-slider")
    }
}

struct BotSwitcherPopover: View {
    @ObservedObject var model: NotchModel
    @ObservedObject private var theme = MorphTheme.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(model.conversationStore.bots) { bot in
                let isSelected = bot.id == model.conversationStore.selectedBotID
                Button {
                    model.conversationStore.selectBot(bot.id)
                    withAnimation(.easeInOut(duration: 0.16)) {
                        model.isBotSwitcherPresented = false
                    }
                    MorphHaptics.alignment()
                } label: {
                    HStack(spacing: 10) {
                        BotAvatarBadge(bot: bot, size: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(bot.name)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(theme.textPrimary)
                            Text(bot.subtitle)
                                .font(.system(size: 10.5, weight: .regular))
                                .foregroundColor(theme.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(theme.textPrimary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isSelected ? theme.cardBackgroundSubtle : Color.clear)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("bot-switcher-item-\(bot.id)")
            }

            Divider()
                .overlay(theme.hairlineSubtle)
                .padding(.vertical, 2)

            EffortLevelSliderView(
                effortLevel: Binding(
                    get: { model.conversationStore.effortLevel },
                    set: { model.conversationStore.setEffortLevel($0) }
                )
            )
        }
        .padding(8)
        .frame(width: 268)
        .background(
            ZStack {
                MorphVisualEffectBlur(material: .popover, blendingMode: .withinWindow, isDark: theme.isDark)
                theme.islandSurfaceColor.opacity(0.92)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.35), radius: 14, x: 0, y: 6)
    }
}

struct FluidHistoryView: View {
    enum HubTab: String, CaseIterable {
        case chats = "Chats"
        case schedules = "Schedules"
    }

    private static let emeraldDot = Color(red: 0.28, green: 0.78, blue: 0.58)
    private static let skyBlueDot = Color(red: 0.36, green: 0.68, blue: 0.96)
    private static let schedulePresets: [(label: String, delay: TimeInterval, interval: TimeInterval?)] = [
        ("1m", 60, nil),
        ("15m", 900, nil),
        ("1h", 3600, nil),
        ("Every 4h", 14400, 14400),
        ("Daily", 86400, 86400)
    ]

    @ObservedObject var model: NotchModel
    @ObservedObject private var theme = MorphTheme.shared
    @ObservedObject private var scheduleStore = MorphScheduleStore.shared
    @State private var selectedTab: HubTab
    @State private var searchQuery: String = ""
    @State private var hoveredConversationID: UUID?
    @State private var isCreatingSchedule: Bool = false
    @State private var newScheduleTitle: String = ""
    @State private var newScheduleKind: MorphScheduleStore.ScheduledItem.Kind = .task
    @State private var newScheduleGoal: String = ""
    @State private var newSchedulePresetIndex: Int = 1

    let onBack: () -> Void
    let onNewChat: () -> Void
    let onSelectConversation: (MorphConversation) -> Void

    init(
        model: NotchModel,
        onBack: @escaping () -> Void,
        onNewChat: @escaping () -> Void,
        onSelectConversation: @escaping (MorphConversation) -> Void,
        initialTab: HubTab = .chats
    ) {
        self.model = model
        self.onBack = onBack
        self.onNewChat = onNewChat
        self.onSelectConversation = onSelectConversation
        self._selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                hubTabSegmentedPill

                HStack(spacing: 10) {
                    IslandCircleIconButton(
                        systemName: "chevron.left",
                        accessibilityLabelText: "Back",
                        identifier: "history-back-button",
                        action: onBack
                    )

                    Spacer()

                    if selectedTab == .chats {
                        if !model.conversationStore.conversations.isEmpty {
                            Button {
                                model.conversationStore.clearAllConversations()
                            } label: {
                                Text("Clear")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(theme.textSecondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("history-clear-all-button")
                        }

                        Button(action: onNewChat) {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("New Chat")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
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
                        .accessibilityIdentifier("history-new-chat-button")
                    } else {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                isCreatingSchedule.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("New Schedule")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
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
                        .accessibilityIdentifier("schedules-new-button")
                    }
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)

            Divider().overlay(theme.hairlineSubtle)

            if selectedTab == .chats {
                chatsContent
            } else {
                schedulesContent
            }
        }
    }

    private var hubTabSegmentedPill: some View {
        HStack(spacing: 2) {
            ForEach(HubTab.allCases, id: \.self) { tab in
                let isSelected = selectedTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(tab.rawValue)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                            .foregroundColor(isSelected ? theme.textPrimary : theme.textSecondary)

                        if tab == .schedules && scheduleStore.hasActiveSchedules {
                            Circle()
                                .fill(Self.emeraldDot)
                                .frame(width: 5, height: 5)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .continuous)
                            .fill(isSelected ? theme.cardBackground : Color.clear)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(tab == .chats ? "hub-tab-chats" : "hub-tab-schedules")
            }
        }
        .padding(2)
        .background(
            Capsule(style: .continuous)
                .fill(theme.cardBackgroundSubtle)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private var chatsContent: some View {
        let grouped = model.conversationStore.groupedConversations(matching: searchQuery)

        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(theme.textTertiary)
            TextField(
                "",
                text: $searchQuery,
                prompt: Text("Search past chats...").foregroundColor(theme.textTertiary)
            )
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundColor(theme.textPrimary)
            .accessibilityIdentifier("history-search-field")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.cardBackgroundSubtle)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
        )
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)

        if grouped.today.isEmpty && grouped.yesterday.isEmpty && grouped.earlier.isEmpty {
            VStack(spacing: 6) {
                Spacer()
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 22, weight: .light))
                    .foregroundColor(theme.textTertiary)
                Text(searchQuery.isEmpty ? "No conversations yet" : "No matching chats")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(theme.textSecondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    if !grouped.today.isEmpty {
                        historySection(title: "TODAY", items: grouped.today)
                    }
                    if !grouped.yesterday.isEmpty {
                        historySection(title: "YESTERDAY", items: grouped.yesterday)
                    }
                    if !grouped.earlier.isEmpty {
                        historySection(title: "EARLIER", items: grouped.earlier)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
    }

    @ViewBuilder
    private var schedulesContent: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                if isCreatingSchedule {
                    newScheduleCard
                }

                if scheduleStore.items.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "clock.badge.checkmark")
                            .font(.system(size: 22, weight: .light))
                            .foregroundColor(theme.textTertiary)
                        Text("No autonomous schedules yet")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(theme.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, isCreatingSchedule ? 24 : 72)
                } else {
                    ForEach(scheduleStore.items) { item in
                        scheduleRow(item)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var newScheduleCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField(
                    "",
                    text: $newScheduleTitle,
                    prompt: Text("Title").foregroundColor(theme.textTertiary)
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(theme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.cardBackgroundSubtle)
                )

                HStack(spacing: 2) {
                    scheduleKindButton(label: "Task", kind: .task)
                    scheduleKindButton(label: "Reminder", kind: .reminder)
                }
                .padding(2)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.cardBackgroundSubtle)
                )
            }

            TextField(
                "",
                text: $newScheduleGoal,
                prompt: Text(newScheduleKind == .task ? "Goal for Morph to run..." : "Reminder message...")
                    .foregroundColor(theme.textTertiary)
            )
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundColor(theme.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.cardBackgroundSubtle)
            )

            HStack(spacing: 6) {
                ForEach(Array(Self.schedulePresets.enumerated()), id: \.offset) { index, preset in
                    let isSelected = newSchedulePresetIndex == index
                    Button {
                        newSchedulePresetIndex = index
                    } label: {
                        Text(preset.label)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .foregroundColor(isSelected ? theme.textPrimary : theme.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isSelected ? theme.elevatedHoverBackground : theme.cardBackgroundSubtle)
                            )
                    }
                    .buttonStyle(.plain)
                }

                Spacer()
            }

            HStack(spacing: 8) {
                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        resetScheduleDraft()
                        isCreatingSchedule = false
                    }
                } label: {
                    Text("Cancel")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.plain)

                Button {
                    let safeIndex = Self.schedulePresets.indices.contains(newSchedulePresetIndex) ? newSchedulePresetIndex : 1
                    let preset = Self.schedulePresets[safeIndex]
                    scheduleStore.schedule(
                        title: newScheduleTitle,
                        kind: newScheduleKind,
                        goalOrMessage: newScheduleGoal,
                        delaySeconds: preset.delay,
                        intervalSeconds: preset.interval
                    )
                    withAnimation(.easeInOut(duration: 0.16)) {
                        resetScheduleDraft()
                        isCreatingSchedule = false
                    }
                } label: {
                    Text("Save")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(theme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.elevatedHoverBackground)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("schedules-save-button")
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(theme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
        )
    }

    private func scheduleKindButton(label: String, kind: MorphScheduleStore.ScheduledItem.Kind) -> some View {
        let isSelected = newScheduleKind == kind
        return Button {
            newScheduleKind = kind
        } label: {
            Text(label)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundColor(isSelected ? theme.textPrimary : theme.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? theme.cardBackground : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    private func scheduleRow(_ item: MorphScheduleStore.ScheduledItem) -> some View {
        let dotColor: Color = {
            guard item.isEnabled else { return theme.textTertiary.opacity(0.45) }
            return item.kind == .task ? Self.emeraldDot : Self.skyBlueDot
        }()
        let kindLabel = item.kind == .task ? "Task" : "Reminder"
        let intervalLabel = formattedInterval(item.intervalSeconds)
        let nextRunLabel = formattedNextRun(for: item)

        return HStack(spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(item.isEnabled ? theme.textPrimary : theme.textSecondary)
                    .lineLimit(1)

                Text("\(kindLabel)\(intervalLabel) · \(nextRunLabel)")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(theme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                scheduleStore.setEnabled(!item.isEnabled, id: item.id)
            } label: {
                Image(systemName: item.isEnabled ? "pause.fill" : "play.fill")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(theme.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("schedule-toggle-\(item.id.uuidString)")
            .help(item.isEnabled ? "Pause schedule" : "Resume schedule")

            Button {
                scheduleStore.cancel(id: item.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(theme.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("schedule-delete-\(item.id.uuidString)")
            .help("Delete schedule")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(theme.cardBackgroundSubtle.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                .opacity(item.isEnabled ? 1 : 0.4)
        )
    }

    private func resetScheduleDraft() {
        newScheduleTitle = ""
        newScheduleKind = .task
        newScheduleGoal = ""
        newSchedulePresetIndex = 1
    }

    private func formattedInterval(_ intervalSeconds: TimeInterval?) -> String {
        guard let intervalSeconds, intervalSeconds > 0 else { return "" }
        let totalMinutes = Int(intervalSeconds / 60)
        if totalMinutes >= 1440, totalMinutes % 1440 == 0 {
            let days = totalMinutes / 1440
            return days == 1 ? " · Daily" : " · Every \(days)d"
        }
        if totalMinutes >= 60, totalMinutes % 60 == 0 {
            return " · Every \(totalMinutes / 60)h"
        }
        return " · Every \(max(1, totalMinutes))m"
    }

    private func formattedNextRun(for item: MorphScheduleStore.ScheduledItem) -> String {
        guard item.isEnabled else { return "Paused" }
        let delta = item.nextRunAt.timeIntervalSinceNow
        if delta <= 0 {
            return "Due now"
        }
        if delta < 60 {
            return "in \(max(1, Int(ceil(delta))))s"
        }
        let minutes = Int(ceil(delta / 60))
        if minutes < 60 {
            return "in \(minutes)m"
        }
        let hours = Int(delta / 3600)
        if hours < 24 {
            return "in \(hours)h"
        }
        let days = Int(delta / 86400)
        return "in \(days)d"
    }

    private func historySection(title: String, items: [MorphConversation]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundColor(theme.textTertiary)
                .padding(.horizontal, 4)

            ForEach(items) { conv in
                let bot = model.conversationStore.bot(for: conv.botID)
                let isActive = conv.id == model.conversationStore.activeConversationID
                let isHovered = hoveredConversationID == conv.id
                HStack(spacing: 10) {
                    Button {
                        onSelectConversation(conv)
                    } label: {
                        HStack(spacing: 10) {
                            BotAvatarBadge(bot: bot, size: 26)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(conv.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(theme.textPrimary)
                                    .lineLimit(1)
                                Text(conv.lastSnippet)
                                    .font(.system(size: 11, weight: .regular))
                                    .foregroundColor(theme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("history-item-\(conv.id.uuidString)")

                    if isHovered {
                        Button {
                            model.conversationStore.deleteConversation(conv.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(theme.textSecondary)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("history-delete-\(conv.id.uuidString)")
                        .help("Delete conversation")
                    } else {
                        Text(MorphConversationStore.relativeTimestamp(for: conv.updatedAt))
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundColor(theme.textTertiary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isActive ? theme.cardBackground : theme.cardBackgroundSubtle.opacity(0.65))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                        .opacity(isActive ? 1 : 0)
                )
                .onHover { hovering in
                    if hovering {
                        hoveredConversationID = conv.id
                    } else if hoveredConversationID == conv.id {
                        hoveredConversationID = nil
                    }
                }
                .contextMenu {
                    Button("Delete Conversation", role: .destructive) {
                        model.conversationStore.deleteConversation(conv.id)
                    }
                }
            }
        }
    }
}

struct FluidCreateBotView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject private var theme = MorphTheme.shared

    @State private var name: String = ""
    @State private var instructions: String = ""
    @State private var selectedStyle: PlushBudStyle = .peachSprout
    @State private var selectedTools: Set<MorphBotTool> = [.mail, .calendar]
    @State private var keepOngoingConversation: Bool = true

    let onBack: () -> Void
    let onClose: () -> Void
    let onCreated: (MorphBot) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                IslandCircleIconButton(
                    systemName: "chevron.left",
                    accessibilityLabelText: "Back",
                    identifier: "create-bot-back",
                    action: onBack
                )
                Spacer()
                Text("New Agent")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                Spacer()
                IslandCircleIconButton(
                    systemName: "xmark",
                    accessibilityLabelText: "Close",
                    identifier: "create-bot-close",
                    action: onClose
                )
            }
            .padding(.horizontal, 14)
            .frame(height: 44)

            Divider().overlay(theme.hairlineSubtle)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            PlushBudAvatarView(style: selectedStyle, size: 42)

                            TextField(
                                "",
                                text: $name,
                                prompt: Text("Agent name (e.g. Inbox Triage)").foregroundColor(theme.textTertiary)
                            )
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(theme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(theme.cardBackgroundSubtle)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                            )
                            .accessibilityIdentifier("create-bot-name-field")
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(PlushBudStyle.allCases, id: \.self) { style in
                                    let isSelected = selectedStyle == style
                                    Button {
                                        selectedStyle = style
                                        MorphHaptics.alignment()
                                    } label: {
                                        VStack(spacing: 3) {
                                            PlushBudAvatarView(style: style, size: 28)
                                            Text(style.label)
                                                .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                                                .foregroundColor(isSelected ? theme.textPrimary : theme.textTertiary)
                                        }
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(isSelected ? theme.cardBackgroundElevated : Color.clear)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                                                .opacity(isSelected ? 1 : 0)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("create-bot-style-\(style.rawValue)")
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("What should this agent do?")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(theme.textSecondary)

                        ZStack(alignment: .topLeading) {
                            if instructions.isEmpty {
                                Text("Describe its role, tone, and what you want it to handle...")
                                    .font(.system(size: 12))
                                    .foregroundColor(theme.textTertiary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .allowsHitTesting(false)
                            }
                            TextEditor(text: $instructions)
                                .font(.system(size: 12))
                                .foregroundColor(theme.textPrimary)
                                .scrollContentBackground(.hidden)
                                .padding(6)
                                .frame(height: 76)
                                .accessibilityIdentifier("create-bot-instructions-field")
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.cardBackgroundSubtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                        )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Tools")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(theme.textSecondary)

                        HStack(spacing: 6) {
                            ForEach(MorphBotTool.allCases, id: \.self) { tool in
                                let isOn = selectedTools.contains(tool)
                                Button {
                                    if isOn {
                                        selectedTools.remove(tool)
                                    } else {
                                        selectedTools.insert(tool)
                                    }
                                } label: {
                                    HStack(spacing: 3) {
                                        Text(tool.rawValue)
                                        if isOn {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 9, weight: .bold))
                                        }
                                    }
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(isOn ? theme.textPrimary : theme.textSecondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(isOn ? theme.cardBackgroundElevated : theme.cardBackgroundSubtle)
                                    )
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                                            .opacity(isOn ? 1 : 0)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    HStack {
                        Text("Keep ongoing conversation")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(theme.textPrimary)
                        Spacer()
                        Toggle("", isOn: $keepOngoingConversation)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(theme.cardBackgroundSubtle)
                    )

                    VStack(spacing: 8) {
                        Button {
                            let created = model.conversationStore.createBot(
                                name: name,
                                instructions: instructions,
                                accent: selectedStyle.defaultAccent,
                                budStyle: selectedStyle,
                                tools: Array(selectedTools),
                                keepOngoingConversation: keepOngoingConversation
                            )
                            onCreated(created)
                        } label: {
                            Text("Create Agent")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(theme.isDark ? Color(red: 0.05, green: 0.05, blue: 0.07) : .white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(theme.isDark ? Color.white.opacity(0.94) : theme.activePillBackground)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("create-bot-submit-button")

                        Button("Cancel", action: onBack)
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(theme.textSecondary)
                    }
                }
                .padding(16)
            }
        }
    }
}

struct FluidSettingsView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var agentRunner: AgentRunner
    @ObservedObject private var theme = MorphTheme.shared
    @AppStorage("morph.autoHideOnSubmit") private var autoHideOnSubmit: Bool = false
    @AppStorage("morph.completionNotificationsEnabled") private var completionNotificationsEnabled: Bool = true

    let onBack: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                IslandCircleIconButton(
                    systemName: "chevron.left",
                    accessibilityLabelText: "Back",
                    identifier: "settings-back-button",
                    action: onBack
                )
                Spacer()
                Text("Settings")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                Spacer()
                IslandCircleIconButton(
                    systemName: "xmark",
                    accessibilityLabelText: "Close",
                    identifier: "settings-close-button",
                    action: onClose
                )
            }
            .padding(.horizontal, 14)
            .frame(height: 44)

            Divider().overlay(theme.hairlineSubtle)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    sectionHeader("APPEARANCE & SHORTCUT")
                    VStack(spacing: 8) {
                        HStack(spacing: 4) {
                            ForEach(MorphThemeMode.allCases) { mode in
                                let isSelected = theme.mode == mode
                                Button {
                                    theme.setMode(mode)
                                    MorphHaptics.alignment()
                                } label: {
                                    Text(mode.rawValue)
                                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                                        .foregroundColor(isSelected ? theme.textPrimary : theme.textSecondary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(isSelected ? theme.cardBackgroundElevated : Color.clear)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(3)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.cardBackgroundSubtle)
                        )

                        HStack {
                            Text("Global Shortcut")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(theme.textPrimary)
                            Spacer()
                            HStack(spacing: 4) {
                                keyCap("⌘")
                                keyCap("J")
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.cardBackgroundSubtle)
                        )
                    }

                    sectionHeader("PREFERENCES")
                    VStack(spacing: 6) {
                        toggleRow(
                            icon: "bell.badge",
                            title: "Completion Alerts",
                            subtitle: "Notify when a background run finishes",
                            isOn: $completionNotificationsEnabled
                        )
                        toggleRow(
                            icon: "eye.slash",
                            title: "Auto-Hide on Submit",
                            subtitle: "Collapse island after sending a prompt",
                            isOn: $autoHideOnSubmit
                        )
                    }

                    sectionHeader("ENGINE")
                    HStack(spacing: 8) {
                        Image(systemName: "cpu")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(theme.textSecondary)
                        Text(engineStatusText)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(theme.textPrimary)
                        Spacer()
                        Button("Full Preferences") {
                            MorphController.shared?.presentConnectorsSettings()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(theme.cardBackgroundSubtle)
                    )
                }
                .padding(16)
            }
        }
    }

    private var engineStatusText: String {
        switch agentRunner.backendState {
        case .ready(_, let modelDisplayName, _):
            let label = modelDisplayName.isEmpty ? "Local Engine" : modelDisplayName
            return "\(label) · Ready"
        case .starting, .checking:
            return "Local Engine · Starting"
        case .offline, .unknown:
            return "Local Engine · Offline"
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.6)
            .foregroundColor(theme.textTertiary)
            .padding(.horizontal, 2)
    }

    private func keyCap(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(theme.textPrimary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(theme.cardBackgroundElevated)
            )
    }

    private func toggleRow(icon: String, title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(theme.textSecondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundColor(theme.textSecondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.cardBackgroundSubtle)
        )
    }
}
