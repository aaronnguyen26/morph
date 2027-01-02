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
    var onCreateBot: (() -> Void)? = nil
    var onManageBots: (() -> Void)? = nil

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

            if onCreateBot != nil || onManageBots != nil {
                Divider()
                    .overlay(theme.hairlineSubtle)
                    .padding(.vertical, 4)

                HStack(spacing: 6) {
                    if let onCreateBot {
                        Button(action: onCreateBot) {
                            HStack(spacing: 5) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("New Bot")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundColor(theme.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(theme.cardBackgroundSubtle)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("mention-create-bot-button")
                    }

                    if let onManageBots {
                        Button(action: onManageBots) {
                            Text("Manage Bots")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(theme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(theme.cardBackgroundSubtle.opacity(0.65))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("mention-manage-bots-button")
                    }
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
        case bots = "Bots"
    }

    private static let emeraldDot = Color(red: 0.28, green: 0.78, blue: 0.58)

    @ObservedObject var model: NotchModel
    @ObservedObject private var theme = MorphTheme.shared
    @ObservedObject private var scheduleStore = MorphScheduleStore.shared
    @State private var selectedTab: HubTab
    @State private var searchQuery: String = ""
    @State private var hoveredConversationID: UUID?
    @State private var schedulePromptText: String = ""
    @State private var pendingScheduleAttachments: [MorphPendingAttachment] = []
    @State private var expandedScheduleID: UUID? = nil
    @State private var editingBot: MorphBot? = nil
    @StateObject private var scheduleVoiceInput = MorphVoiceInputController()
    @FocusState private var isScheduleInputFocused: Bool

    let onBack: () -> Void
    let onNewChat: () -> Void
    let onSelectConversation: (MorphConversation) -> Void
    var onCreateBot: () -> Void = {}

    init(
        model: NotchModel,
        onBack: @escaping () -> Void,
        onNewChat: @escaping () -> Void,
        onSelectConversation: @escaping (MorphConversation) -> Void,
        onCreateBot: @escaping () -> Void = {},
        initialTab: HubTab? = nil
    ) {
        self.model = model
        self.onBack = onBack
        self.onNewChat = onNewChat
        self.onSelectConversation = onSelectConversation
        self.onCreateBot = onCreateBot
        let resolvedTab = initialTab ?? HubTab(rawValue: model.preferredHistoryTab) ?? .chats
        self._selectedTab = State(initialValue: resolvedTab)
    }

    var body: some View {
        Group {
            if let botToEdit = editingBot {
                FluidEditBotView(
                    model: model,
                    bot: botToEdit,
                    onBack: {
                        editingBot = nil
                    },
                    onClose: onBack
                )
            } else {
                mainHubContent
            }
        }
        .onChange(of: model.preferredHistoryTab) { _, newValue in
            if let tab = HubTab(rawValue: newValue) {
                selectedTab = tab
            }
        }
    }

    private var mainHubContent: some View {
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
                    } else if selectedTab == .schedules {
                        Button {
                            isScheduleInputFocused = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 13, weight: .light))
                                .foregroundColor(theme.textSecondary)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("schedules-new-button")
                        .help("New Schedule")
                    } else {
                        Button(action: onCreateBot) {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("New Bot")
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
                        .accessibilityIdentifier("hub-new-bot-button")
                    }
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(SpotlightDragHandle())

            Divider().overlay(theme.hairlineSubtle)

            switch selectedTab {
            case .chats:
                chatsContent
            case .schedules:
                schedulesContent
            case .bots:
                botsContent
            }
        }
        .background(SpotlightDragHandle())
        .background(theme.isDark ? Color(red: 0.078, green: 0.078, blue: 0.090) : theme.cardBackground)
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
                .accessibilityIdentifier(
                    tab == .chats ? "hub-tab-chats" : (tab == .schedules ? "hub-tab-schedules" : "hub-tab-bots")
                )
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
    private var botsContent: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                Text("CLICK ANY BOT TO EDIT")
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(1.1)
                    .foregroundColor(theme.textTertiary)
                    .padding(.bottom, 2)

                ForEach(model.conversationStore.bots) { bot in
                    Button {
                        editingBot = bot
                    } label: {
                        HStack(spacing: 12) {
                            BotAvatarBadge(bot: bot, size: 32)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(bot.name)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundColor(theme.textPrimary)
                                    Text("@\(bot.mentionHandle)")
                                        .font(.system(size: 12, weight: .regular))
                                        .foregroundColor(theme.textTertiary)
                                }
                                Text(bot.subtitle)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(theme.textSecondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 8)

                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(theme.textTertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(theme.cardBackgroundSubtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hub-bot-row-\(bot.id)")
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    if scheduleStore.items.isEmpty {
                        VStack(spacing: 6) {
                            Text("No schedules yet")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundColor(theme.textSecondary)
                            Text("Type below in plain English to schedule anything")
                                .font(.system(size: 12))
                                .foregroundColor(theme.textTertiary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 88)
                    } else {
                        ForEach(MorphScheduleStore.DailyBucket.allCases, id: \.self) { bucket in
                            let bucketItems = scheduleStore.items
                                .filter { MorphScheduleStore.dailyBucket(for: $0.nextRunAt) == bucket }
                                .sorted { $0.nextRunAt < $1.nextRunAt }
                            if !bucketItems.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(bucket.rawValue)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .tracking(1.1)
                                        .foregroundColor(theme.textTertiary)

                                    VStack(spacing: 8) {
                                        ForEach(bucketItems) { item in
                                            scheduleRow(item)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            conversationalScheduleInputBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var hasSchedulePromptInput: Bool {
        !schedulePromptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingScheduleAttachments.isEmpty
    }

    private var conversationalScheduleInputBar: some View {
        VStack(spacing: 0) {
            if !pendingScheduleAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(pendingScheduleAttachments) { item in
                            HStack(spacing: 6) {
                                Image(systemName: scheduleAttachmentIconName(for: item.kind))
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
                                    pendingScheduleAttachments.removeAll { $0.id == item.id }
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

            if let voiceError = scheduleVoiceInput.statusError, !voiceError.isEmpty {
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
                        scheduleVoiceInput.statusError = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            } else if scheduleVoiceInput.isRecording {
                HStack(spacing: 6) {
                    Circle()
                        .fill(theme.semanticError)
                        .frame(width: 6, height: 6)
                    Text("Listening… speak your schedule")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(theme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            }

            HStack(spacing: 8) {
                TextField(
                    "",
                    text: $schedulePromptText,
                    prompt: Text("Schedule something...").foregroundColor(theme.textTertiary)
                )
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .foregroundColor(theme.textPrimary)
                .frame(maxWidth: .infinity, maxHeight: 22)
                .focused($isScheduleInputFocused)
                .onSubmit {
                    submitSchedulePrompt()
                }
                .accessibilityIdentifier("schedules-conversational-input")

                Button {
                    openScheduleAttachmentPicker()
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(pendingScheduleAttachments.isEmpty ? theme.textTertiary : theme.textPrimary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Attach file or image")
                .accessibilityIdentifier("schedules-attach-button")

                Button {
                    scheduleVoiceInput.toggleRecording(currentText: schedulePromptText) { updated in
                        schedulePromptText = updated
                    }
                } label: {
                    Image(systemName: scheduleVoiceInput.isRecording ? "mic.fill" : "mic")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(scheduleVoiceInput.isRecording ? theme.semanticError : theme.textTertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(scheduleVoiceInput.isRecording ? "Stop voice input" : "Voice input")
                .accessibilityIdentifier("schedules-mic-button")

                Button {
                    submitSchedulePrompt()
                } label: {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(hasSchedulePromptInput ? (theme.isDark ? Color(red: 0.05, green: 0.05, blue: 0.07) : .white) : theme.textTertiary)
                        .frame(width: 26, height: 26)
                        .background(
                            Circle()
                                .fill(hasSchedulePromptInput ? (theme.isDark ? Color.white.opacity(0.92) : theme.activePillBackground) : theme.cardBackgroundElevated)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!hasSchedulePromptInput)
                .accessibilityIdentifier("schedules-submit-button")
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
        .padding(.top, 4)
    }

    private func openScheduleAttachmentPicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "Attach"
        panel.message = "Choose documents, code files, PDFs, or images to attach to your schedule"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK {
            for url in panel.urls {
                let loaded = MorphAttachmentProcessor.loadAttachment(from: url)
                if !pendingScheduleAttachments.contains(where: { $0.url.standardizedFileURL == loaded.url.standardizedFileURL }) {
                    pendingScheduleAttachments.append(loaded)
                }
            }
            isScheduleInputFocused = true
        }
    }

    private func scheduleAttachmentIconName(for kind: MorphChatAttachment.Kind) -> String {
        switch kind {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .text: return "doc.text"
        case .other: return "doc"
        }
    }

    private func submitSchedulePrompt() {
        if scheduleVoiceInput.isRecording {
            scheduleVoiceInput.stopRecording()
        }
        let trimmed = schedulePromptText.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentAttachments = pendingScheduleAttachments
        guard !trimmed.isEmpty || !currentAttachments.isEmpty else { return }

        let displayPrompt = trimmed.isEmpty
            ? (currentAttachments.count == 1 ? "Analyze \(currentAttachments[0].fileName)" : "Analyze \(currentAttachments.count) attached files")
            : trimmed
        let attachmentContext = MorphAttachmentProcessor.formatAttachmentsPromptContext(currentAttachments)
        let goalPrompt = attachmentContext.isEmpty ? displayPrompt : "\(displayPrompt)\n\n\(attachmentContext)"

        let recentTitles = model.conversationStore.conversations.map(\.title)
        let created = scheduleStore.scheduleFromNaturalLanguage(
            displayPrompt,
            goalOverride: goalPrompt,
            recentConversationTitles: recentTitles
        )
        schedulePromptText = ""
        pendingScheduleAttachments.removeAll()

        if let created {
            refineScheduleTitleWithModelIfAvailable(itemID: created.id, prompt: displayPrompt)
        }
    }

    private func refineScheduleTitleWithModelIfAvailable(itemID: UUID, prompt: String) {
        guard !MorphEnvironment.isTestingEnvironment,
              model.agentRunner.backendState.isReady,
              !model.agentRunner.selectedModel.isEmpty else {
            return
        }
        let selectedModel = model.agentRunner.selectedModel
        let recentContext = model.conversationStore.conversations
            .prefix(3)
            .map { conv -> String in
                let lastText = conv.turns.last?.text.prefix(120) ?? ""
                return "- \(conv.title): \(lastText)"
            }
            .joined(separator: "\n")

        Task {
            let systemPrompt = "Generate a concise 2-4 word title (max 28 chars) for a scheduled task. Return ONLY the title, no quotes or punctuation."
            let userPrompt = """
            Schedule request: \(prompt)
            Recent conversations:
            \(recentContext)
            """
            let client = OllamaClient()
            guard let response = try? await client.chat(
                model: selectedModel,
                messages: [
                    OllamaChatMessage(role: "system", content: systemPrompt),
                    OllamaChatMessage(role: "user", content: userPrompt)
                ],
                options: ["num_predict": .int(20)],
                think: false
            ) else {
                return
            }
            let raw = response.message.content
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard !raw.isEmpty, raw.count <= 36 else { return }
            await MainActor.run {
                scheduleStore.updateTitle(raw, id: itemID)
            }
        }
    }

    private func scheduleRow(_ item: MorphScheduleStore.ScheduledItem) -> some View {
        let isExpanded = expandedScheduleID == item.id
        let cadenceLabel = MorphScheduleStore.intervalLabel(for: item.intervalSeconds) ?? "One-shot"
        let nextRunLabel = MorphScheduleStore.relativeNextRunLabel(for: item.nextRunAt)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text(MorphScheduleStore.clockTimeLabel(for: item.nextRunAt))
                    .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                    .foregroundColor(theme.textTertiary)
                    .frame(width: 68, alignment: .leading)

                Text(item.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(item.isEnabled ? theme.textPrimary : theme.textSecondary)
                    .lineLimit(1)

                Spacer(minLength: 10)

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        scheduleStore.setEnabled(!item.isEnabled, id: item.id)
                    }
                } label: {
                    ZStack(alignment: item.isEnabled ? .trailing : .leading) {
                        Capsule(style: .continuous)
                            .fill(item.isEnabled ? Color(red: 0.78, green: 0.82, blue: 0.88) : Color.white.opacity(0.14))
                            .frame(width: 38, height: 22)

                        Circle()
                            .fill(item.isEnabled ? Color.white : Color.white.opacity(0.32))
                            .frame(width: 16, height: 16)
                            .padding(3)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("schedule-toggle-\(item.id.uuidString)")
                .help(item.isEnabled ? "Pause schedule" : "Resume schedule")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.18)) {
                    expandedScheduleID = isExpanded ? nil : item.id
                }
            }

            if isExpanded {
                Divider()
                    .overlay(theme.hairlineSubtle)
                    .padding(.horizontal, 14)

                VStack(alignment: .leading, spacing: 8) {
                    Text(item.goalOrMessage)
                        .font(.system(size: 12))
                        .foregroundColor(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        Text("\(cadenceLabel) · \(nextRunLabel)")
                            .font(.system(size: 11))
                            .foregroundColor(theme.textTertiary)

                        Spacer()

                        Button("Run Now") {
                            Task {
                                await scheduleStore.runNow(id: item.id)
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(theme.textPrimary)

                        Button("Delete") {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                if expandedScheduleID == item.id {
                                    expandedScheduleID = nil
                                }
                                _ = scheduleStore.cancel(id: item.id)
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(theme.semanticError)
                    }

                    if let summary = item.lastResultSummary, !summary.isEmpty {
                        Text("Last run: \(summary)")
                            .font(.system(size: 11))
                            .foregroundColor(theme.textTertiary)
                            .lineLimit(2)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isExpanded ? theme.cardBackground : theme.cardBackgroundSubtle)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(theme.islandSpecularRim, lineWidth: isExpanded ? 0.8 : 0.5)
        )
        .contextMenu {
            Button(item.isEnabled ? "Pause" : "Resume") {
                scheduleStore.setEnabled(!item.isEnabled, id: item.id)
            }
            Button("Delete", role: .destructive) {
                scheduleStore.cancel(id: item.id)
            }
        }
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
    @State private var roleSummary: String = ""
    @State private var instructions: String = ""
    @State private var selectedStyle: PlushBudStyle = .peachSprout

    let onBack: () -> Void
    let onClose: () -> Void
    let onCreated: (MorphBot) -> Void

    private var derivedMentionHandle: String {
        let cleaned = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "@", with: "")
            .replacingOccurrences(of: " ", with: "")
        return cleaned.isEmpty ? "" : "@\(cleaned)"
    }

    private var canSubmit: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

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
                Text("Create New Bot")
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
            .background(SpotlightDragHandle())

            Divider().overlay(theme.hairlineSubtle)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 15) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("AVATAR")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundColor(theme.textTertiary)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(PlushBudStyle.allCases, id: \.self) { style in
                                    let isSelected = selectedStyle == style
                                    Button {
                                        selectedStyle = style
                                        MorphHaptics.alignment()
                                    } label: {
                                        PlushBudAvatarView(style: style, size: 36)
                                            .opacity(isSelected ? 1.0 : 0.72)
                                            .padding(3)
                                            .overlay(
                                                Circle()
                                                    .strokeBorder(Color.white, lineWidth: isSelected ? 2 : 0)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("create-bot-style-\(style.rawValue)")
                                }
                            }
                            .padding(.vertical, 2)
                            .padding(.horizontal, 2)
                        }
                    }

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("BOT NAME")
                                .font(.system(size: 10.5, weight: .semibold))
                                .tracking(0.8)
                                .foregroundColor(theme.textTertiary)

                            TextField(
                                "",
                                text: $name,
                                prompt: Text("e.g. Travel Planner").foregroundColor(theme.textTertiary)
                            )
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .foregroundColor(theme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(theme.cardBackgroundSubtle)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                            )
                            .accessibilityIdentifier("create-bot-name-field")
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("MENTION HANDLE")
                                .font(.system(size: 10.5, weight: .semibold))
                                .tracking(0.8)
                                .foregroundColor(theme.textTertiary)

                            Text(derivedMentionHandle.isEmpty ? "@travel" : derivedMentionHandle)
                                .font(.system(size: 13))
                                .foregroundColor(derivedMentionHandle.isEmpty ? theme.textTertiary : theme.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(theme.cardBackgroundSubtle)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                                )
                                .accessibilityIdentifier("create-bot-handle-preview")
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("ROLE SUMMARY")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundColor(theme.textTertiary)

                        TextField(
                            "",
                            text: $roleSummary,
                            prompt: Text("Short description shown in @ mentions...").foregroundColor(theme.textTertiary)
                        )
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundColor(theme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.cardBackgroundSubtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                        )
                        .accessibilityIdentifier("create-bot-role-field")
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("INSTRUCTIONS")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundColor(theme.textTertiary)

                        ZStack(alignment: .topLeading) {
                            if instructions.isEmpty {
                                Text("How should this bot behave, what tools should it prioritize, and what tone should it use?")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(theme.textTertiary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .allowsHitTesting(false)
                            }
                            TextEditor(text: $instructions)
                                .font(.system(size: 12.5))
                                .foregroundColor(theme.textPrimary)
                                .scrollContentBackground(.hidden)
                                .padding(7)
                                .frame(height: 88)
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
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }

            Divider().overlay(theme.hairlineSubtle)

            HStack(spacing: 12) {
                Spacer()

                Button("Cancel", action: onBack)
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(theme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)

                Button {
                    let trimmedRole = roleSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                    let created = model.conversationStore.createBot(
                        name: name,
                        subtitle: trimmedRole.isEmpty ? "Custom bot" : trimmedRole,
                        instructions: instructions,
                        accent: selectedStyle.defaultAccent,
                        budStyle: selectedStyle,
                        tools: MorphBotTool.allCases,
                        keepOngoingConversation: true
                    )
                    onCreated(created)
                } label: {
                    Text("Create Bot")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(canSubmit ? (theme.isDark ? Color(red: 0.05, green: 0.05, blue: 0.07) : .white) : theme.textTertiary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(
                            Capsule(style: .continuous)
                                .fill(canSubmit ? (theme.isDark ? Color.white.opacity(0.92) : theme.activePillBackground) : theme.cardBackgroundElevated)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
                .accessibilityIdentifier("create-bot-submit-button")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(theme.isDark ? Color(red: 0.078, green: 0.078, blue: 0.090) : theme.cardBackground)
    }
}

struct FluidEditBotView: View {
    @ObservedObject var model: NotchModel
    let bot: MorphBot
    let onBack: () -> Void
    let onClose: () -> Void

    @ObservedObject private var theme = MorphTheme.shared
    @State private var name: String
    @State private var roleSummary: String
    @State private var instructions: String

    init(
        model: NotchModel,
        bot: MorphBot,
        onBack: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.model = model
        self.bot = bot
        self.onBack = onBack
        self.onClose = onClose
        self._name = State(initialValue: bot.name)
        self._roleSummary = State(initialValue: bot.subtitle)
        self._instructions = State(initialValue: bot.instructions)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                IslandCircleIconButton(
                    systemName: "chevron.left",
                    accessibilityLabelText: "Back",
                    identifier: "edit-bot-back",
                    action: onBack
                )
                Spacer()
                Text("Edit @\(bot.mentionHandle)")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                Spacer()
                IslandCircleIconButton(
                    systemName: "xmark",
                    accessibilityLabelText: "Close",
                    identifier: "edit-bot-close",
                    action: onClose
                )
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(SpotlightDragHandle())

            Divider().overlay(theme.hairlineSubtle)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("BOT NAME")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundColor(theme.textTertiary)

                        TextField("", text: $name)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .foregroundColor(theme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(theme.cardBackgroundSubtle)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                            )
                            .accessibilityIdentifier("edit-bot-name-field")
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("ROLE SUMMARY")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundColor(theme.textTertiary)

                        TextField("", text: $roleSummary)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .foregroundColor(theme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(theme.cardBackgroundSubtle)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                            )
                            .accessibilityIdentifier("edit-bot-role-field")
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("INSTRUCTIONS & DESCRIPTION")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundColor(theme.textTertiary)

                        TextEditor(text: $instructions)
                            .font(.system(size: 12.5))
                            .foregroundColor(theme.textPrimary)
                            .scrollContentBackground(.hidden)
                            .padding(7)
                            .frame(height: 112)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(theme.cardBackgroundSubtle)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(theme.islandSpecularRim, lineWidth: 0.5)
                            )
                            .accessibilityIdentifier("edit-bot-instructions-field")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }

            Divider().overlay(theme.hairlineSubtle)

            HStack {
                if !bot.isBuiltIn {
                    Button("Delete Bot") {
                        model.conversationStore.deleteBot(id: bot.id)
                        onBack()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(theme.semanticError)
                    .accessibilityIdentifier("edit-bot-delete-button")
                }

                Spacer()

                Button {
                    model.conversationStore.updateBot(
                        id: bot.id,
                        name: name,
                        subtitle: roleSummary,
                        instructions: instructions
                    )
                    onBack()
                } label: {
                    Text("Save Changes")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(theme.isDark ? Color(red: 0.05, green: 0.05, blue: 0.07) : .white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.isDark ? Color.white.opacity(0.92) : theme.activePillBackground)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("edit-bot-save-button")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(theme.isDark ? Color(red: 0.078, green: 0.078, blue: 0.090) : theme.cardBackground)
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
            .background(SpotlightDragHandle())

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
