import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Collapsed / idle HUD view implementing the Hybrid Notch Cockpit (Candidate C):
/// - Physical notch displays (`hasPhysicalNotch == true`):
///   - 0 features: flush inside physical notch
///   - 1 feature: purpose-split Left & Right flanking ears around `notchBlindWidth`
///   - 2 features: semantic Left & Right flanking ears around `notchBlindWidth`
///   - 3+ features: top 2 in flanking ears + slim 24 pt Under-Notch Overflow Chin
/// - Non-notch displays (`hasPhysicalNotch == false`): compact pill + optional overflow chin
struct CollapsedNotchView: View {
    @ObservedObject var model: NotchModel
    let notchBlindWidth: CGFloat

    var body: some View {
        if model.hasPhysicalNotch {
            PhysicalNotchIdleView(model: model, notchBlindWidth: notchBlindWidth)
        } else {
            NonNotchIdleView(model: model)
        }
    }
}

private struct PhysicalNotchIdleView: View {
    @ObservedObject var model: NotchModel
    let notchBlindWidth: CGFloat

    var body: some View {
        let earHeight = max(model.idleHeight, 36)
        let active = model.activeIdleFeatures
        let assignment = model.idleEarAssignment

        if active.isEmpty && !model.dropShelf.isDraggingOverNotch {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 2) {
                HStack(spacing: 0) {
                    leftEar(active: active, assignment: assignment)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

                    Color.clear
                        .frame(width: notchBlindWidth, height: earHeight)
                        .fixedSize()
                        .contentShape(Rectangle())

                    rightEar(active: active, assignment: assignment)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                }
                .frame(height: earHeight)

                if !model.dropShelf.isDraggingOverNotch && !assignment.overflow.isEmpty {
                    OverflowChinRow(model: model, features: assignment.overflow)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private func leftEar(
        active: [MorphGlassFeature],
        assignment: (left: MorphGlassFeature?, right: MorphGlassFeature?, overflow: [MorphGlassFeature])
    ) -> some View {
        if model.dropShelf.isDraggingOverNotch {
            HStack(spacing: 5) {
                Image(systemName: "arrow.down.to.line.compact")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(Color(hex: model.featureTintColorHex(.drops)))
                Text("Drop")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
            }
            .padding(.leading, 10)
        } else if active.count == 1 {
            SingleFeatureLeftEar(model: model, feature: active[0])
        } else if let leftFeature = assignment.left {
            CompactFeatureEar(model: model, feature: leftFeature, isLeft: true)
        }
    }

    @ViewBuilder
    private func rightEar(
        active: [MorphGlassFeature],
        assignment: (left: MorphGlassFeature?, right: MorphGlassFeature?, overflow: [MorphGlassFeature])
    ) -> some View {
        if model.dropShelf.isDraggingOverNotch {
            Text("to Stash")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundColor(.white.opacity(0.92))
                .padding(.trailing, 10)
        } else if active.count == 1 {
            SingleFeatureRightEar(model: model, feature: active[0])
        } else if let rightFeature = assignment.right {
            CompactFeatureEar(model: model, feature: rightFeature, isLeft: false)
        }
    }
}

private struct NonNotchIdleView: View {
    @ObservedObject var model: NotchModel

    var body: some View {
        if model.dropShelf.isDraggingOverNotch {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.to.line.compact")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(Color(hex: model.featureTintColorHex(.drops)))
                Text("Drop to Stash")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        } else {
            let active = model.activeIdleFeatures
            let assignment = model.idleEarAssignment
            VStack(spacing: 2) {
                HStack(spacing: 8) {
                    if active.isEmpty {
                        Image(systemName: "sparkles")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Color(hex: "#cfd8ff").opacity(0.85))
                            .frame(maxWidth: .infinity, alignment: .center)
                    } else if active.count == 1 {
                        CompactFeaturePillContent(model: model, feature: active[0])
                    } else if let left = assignment.left, let right = assignment.right {
                        CompactFeaturePillContent(model: model, feature: left)
                        Rectangle()
                            .fill(Color.white.opacity(0.18))
                            .frame(width: 1, height: 14)
                        CompactFeaturePillContent(model: model, feature: right)
                    }
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !assignment.overflow.isEmpty {
                    OverflowChinRow(model: model, features: assignment.overflow)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
    }
}

private struct SingleFeatureLeftEar: View {
    @ObservedObject var model: NotchModel
    let feature: MorphGlassFeature

    var body: some View {
        Group {
            switch feature {
            case .timer:
                HStack(spacing: 6) {
                    IdleTimerRing(progress: model.glassTimerProgress, tintHex: model.featureTintColorHex(.timer), size: 15)
                    Text(model.glassTimerStatus == .paused ? "Paused" : "Focus")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.92))
                        .lineLimit(1)
                }
            case .music:
                HStack(spacing: 6) {
                    IdleMusicArtwork(urlString: model.media.albumArtURL, size: 18)
                    Text(IdleFeatureFormatters.musicTitle(model: model))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.94))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            case .calendar:
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(Color(hex: model.featureTintColorHex(.calendar)))
                    Text(IdleFeatureFormatters.calendarTitle(model: model))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.94))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            case .notes:
                HStack(spacing: 6) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Color(hex: model.featureTintColorHex(.notes)))
                    Text(IdleFeatureFormatters.noteTitle(model: model))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.94))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            case .forms:
                HStack(spacing: 6) {
                    Image(systemName: "list.bullet.clipboard.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(Color(hex: model.featureTintColorHex(.forms)))
                    Text(IdleFeatureFormatters.formStatus(model: model))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundColor(.white.opacity(0.94))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            case .drops:
                HStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(Color(hex: model.featureTintColorHex(.drops)))
                    Text("\(model.dropShelf.count) \(model.dropShelf.count == 1 ? "file" : "files")")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.94))
                        .lineLimit(1)
                }
            }
        }
        .padding(.leading, 10)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { IdleFeatureActions.updateHover($0, state: feature.state, model: model) }
        .onTapGesture { IdleFeatureActions.openFeature(feature, model: model) }
    }
}

private struct SingleFeatureRightEar: View {
    @ObservedObject var model: NotchModel
    let feature: MorphGlassFeature

    var body: some View {
        Group {
            switch feature {
            case .timer:
                Text(model.formattedGlassTimerTime)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .opacity(model.glassTimerStatus == .paused ? 0.6 : 1.0)
                    .contentShape(Rectangle())
                    .onTapGesture { IdleFeatureActions.openFeature(.timer, model: model) }
            case .music:
                HStack(spacing: 6) {
                    if model.isGlassMusicLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                            .tint(.white)
                    } else if model.isGlassMusicErrored {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(Color(hex: "#FF9F0A"))
                    } else {
                        GlassIslandEqualizerView(
                            isPlaying: model.isGlassMusicPlaying,
                            height: 12,
                            barColor: Color(hex: model.featureTintColorHex(.music)),
                            animateContinuously: true
                        )
                    }
                    Button(action: {
                        MorphHaptics.generic()
                        model.toggleGlassMusicPlay()
                    }) {
                        Image(systemName: model.isGlassMusicPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(.white.opacity(0.86))
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
                .contentShape(Rectangle())
                .onTapGesture { IdleFeatureActions.openFeature(.music, model: model) }
            case .calendar:
                HStack(spacing: 6) {
                    Text(IdleFeatureFormatters.calendarTime(model: model))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(Color(hex: model.featureTintColorHex(.calendar)))
                    if let link = model.calendar.activeAlertEvent?.meetLink, let url = URL(string: link) {
                        Button(action: {
                            MorphHaptics.levelChange()
                            NSWorkspace.shared.open(url)
                        }) {
                            Text("Join")
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                .foregroundColor(Color(hex: "#08080a"))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(Color(hex: model.featureTintColorHex(.calendar))))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { IdleFeatureActions.openFeature(.calendar, model: model) }
            case .notes:
                Text(IdleFeatureFormatters.noteSnippet(model: model))
                    .font(.system(size: 10.5, weight: .regular, design: .rounded))
                    .foregroundColor(.white.opacity(0.68))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .contentShape(Rectangle())
                    .onTapGesture { IdleFeatureActions.openFeature(.notes, model: model) }
            case .forms:
                let formsGreen = Color(hex: model.featureTintColorHex(.forms))
                let isAutofillReady = IdleFeatureFormatters.isFormAutofillReady(model: model)
                Button(action: {
                    MorphHaptics.levelChange()
                    if isAutofillReady {
                        _ = model.formTracker.autofillActiveForm()
                    } else {
                        IdleFeatureActions.openFeature(.forms, model: model)
                    }
                }) {
                    Text(IdleFeatureFormatters.formActionLabel(model: model))
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundColor(isAutofillReady ? Color(hex: "#08080a") : .white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(isAutofillReady ? formsGreen : Color.white.opacity(0.14)))
                        .overlay(
                            Capsule().stroke(isAutofillReady ? formsGreen.opacity(0.65) : Color.white.opacity(0.26), lineWidth: 0.7)
                        )
                }
                .buttonStyle(.plain)
            case .drops:
                HStack(spacing: 4) {
                    if model.dropShelf.isHoldModeActive {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(Color(hex: model.featureTintColorHex(.drops)))
                    }
                    Text("Ready")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.86))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .contentShape(Rectangle())
                .onTapGesture { IdleFeatureActions.openFeature(.drops, model: model) }
            }
        }
        .padding(.trailing, 10)
        .frame(maxHeight: .infinity)
        .onHover { IdleFeatureActions.updateHover($0, state: feature.state, model: model) }
    }
}

private struct CompactFeatureEar: View {
    @ObservedObject var model: NotchModel
    let feature: MorphGlassFeature
    let isLeft: Bool

    var body: some View {
        CompactFeaturePillContent(model: model, feature: feature)
            .padding(.leading, isLeft ? 10 : 4)
            .padding(.trailing, isLeft ? 4 : 10)
            .frame(maxHeight: .infinity)
    }
}

private struct CompactFeaturePillContent: View {
    @ObservedObject var model: NotchModel
    let feature: MorphGlassFeature

    var body: some View {
        Group {
            switch feature {
            case .timer:
                HStack(spacing: 6) {
                    IdleTimerRing(progress: model.glassTimerProgress, tintHex: model.featureTintColorHex(.timer), size: 15)
                    Text(model.formattedGlassTimerTime)
                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                        .opacity(model.glassTimerStatus == .paused ? 0.6 : 1.0)
                }
            case .music:
                HStack(spacing: 6) {
                    IdleMusicArtwork(urlString: model.media.albumArtURL, size: 16)
                    Text(IdleFeatureFormatters.musicTitle(model: model))
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundColor(.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if model.isGlassMusicLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.7)
                            .tint(.white)
                    } else if model.isGlassMusicErrored {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(Color(hex: "#FF9F0A"))
                    } else {
                        GlassIslandEqualizerView(
                            isPlaying: model.isGlassMusicPlaying,
                            height: 11,
                            barColor: Color(hex: model.featureTintColorHex(.music)),
                            animateContinuously: true
                        )
                    }
                }
            case .calendar:
                HStack(spacing: 5) {
                    Image(systemName: "calendar")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color(hex: model.featureTintColorHex(.calendar)))
                    Text(IdleFeatureFormatters.calendarTitle(model: model))
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundColor(.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(IdleFeatureFormatters.calendarTime(model: model))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(Color(hex: model.featureTintColorHex(.calendar)))
                }
            case .notes:
                HStack(spacing: 5) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color(hex: model.featureTintColorHex(.notes)))
                    Text(IdleFeatureFormatters.noteSnippet(model: model))
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundColor(.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            case .forms:
                let formsGreen = Color(hex: model.featureTintColorHex(.forms))
                let isAutofillReady = IdleFeatureFormatters.isFormAutofillReady(model: model)
                HStack(spacing: 6) {
                    Image(systemName: "list.bullet.clipboard.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(formsGreen)
                    Text(IdleFeatureFormatters.formStatus(model: model))
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Button(action: {
                        MorphHaptics.levelChange()
                        if isAutofillReady {
                            _ = model.formTracker.autofillActiveForm()
                        } else {
                            IdleFeatureActions.openFeature(.forms, model: model)
                        }
                    }) {
                        Text(IdleFeatureFormatters.formActionLabel(model: model))
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .foregroundColor(isAutofillReady ? Color(hex: "#08080a") : .white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(isAutofillReady ? formsGreen : Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                }
            case .drops:
                HStack(spacing: 5) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color(hex: model.featureTintColorHex(.drops)))
                    Text("\(model.dropShelf.count) \(model.dropShelf.count == 1 ? "file" : "files")")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { IdleFeatureActions.updateHover($0, state: feature.state, model: model) }
        .onTapGesture { IdleFeatureActions.openFeature(feature, model: model) }
    }
}

private struct OverflowChinRow: View {
    @ObservedObject var model: NotchModel
    let features: [MorphGlassFeature]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(features) { feature in
                OverflowChinChip(model: model, feature: feature)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 22)
        .padding(.horizontal, 10)
        .padding(.bottom, 2)
    }
}

private struct OverflowChinChip: View {
    @ObservedObject var model: NotchModel
    let feature: MorphGlassFeature

    var body: some View {
        Button(action: { IdleFeatureActions.openFeature(feature, model: model) }) {
            HStack(spacing: 5) {
                chipContent
            }
            .foregroundColor(.white.opacity(0.92))
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .onHover { IdleFeatureActions.updateHover($0, state: feature.state, model: model) }
    }

    @ViewBuilder
    private var chipContent: some View {
        switch feature {
        case .timer:
            IdleTimerRing(progress: model.glassTimerProgress, tintHex: model.featureTintColorHex(.timer), size: 10)
            Text(model.formattedGlassTimerTime)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
        case .music:
            Image(systemName: "music.note")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(Color(hex: model.featureTintColorHex(.music)))
            Text(IdleFeatureFormatters.musicTitle(model: model))
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .lineLimit(1)
        case .calendar:
            Image(systemName: "calendar")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(Color(hex: model.featureTintColorHex(.calendar)))
            Text("\(IdleFeatureFormatters.calendarTitle(model: model)) · \(IdleFeatureFormatters.calendarTime(model: model))")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .lineLimit(1)
        case .notes:
            Image(systemName: "pin.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(Color(hex: model.featureTintColorHex(.notes)))
            Text(IdleFeatureFormatters.noteSnippet(model: model))
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .lineLimit(1)
        case .forms:
            Image(systemName: "list.bullet.clipboard.fill")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(Color(hex: model.featureTintColorHex(.forms)))
            Text(IdleFeatureFormatters.isFormAutofillReady(model: model) ? "Autofill" : IdleFeatureFormatters.formActionLabel(model: model))
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .lineLimit(1)
        case .drops:
            Image(systemName: "tray.and.arrow.down.fill")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(Color(hex: model.featureTintColorHex(.drops)))
            Text("\(model.dropShelf.count) \(model.dropShelf.count == 1 ? "file" : "files")")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .lineLimit(1)
        }
    }
}

private struct IdleTimerRing: View {
    let progress: CGFloat
    let tintHex: String
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.28), lineWidth: max(1.8, size * 0.15))
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color(hex: tintHex), style: StrokeStyle(lineWidth: max(1.8, size * 0.15), lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }
}

private struct IdleMusicArtwork: View {
    let urlString: String?
    let size: CGFloat

    var body: some View {
        ZStack {
            if let artUrl = urlString, let url = URL(string: artUrl) {
                AsyncImage(url: url) { phase in
                    if let img = phase.image {
                        img.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        fallback
                    }
                }
                .id(artUrl)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            } else {
                fallback
                    .frame(width: size, height: size)
            }
        }
        .frame(width: size, height: size)
        .overlay(
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .stroke(Color.white.opacity(0.30), lineWidth: 0.8)
        )
    }

    private var fallback: some View {
        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [Color(hex: "#ff5fa8"), Color(hex: "#6a5cff")],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                Image(systemName: "music.note")
                    .font(.system(size: max(7, size * 0.44), weight: .bold))
                    .foregroundColor(.white.opacity(0.9))
            )
    }
}

@MainActor
private enum IdleFeatureActions {
    static func updateHover(_ hovering: Bool, state: GlassIslandState, model: NotchModel) {
        if hovering {
            model.targetedHoverGlassState = state
        } else if model.targetedHoverGlassState == state {
            model.targetedHoverGlassState = nil
        }
    }

    static func openFeature(_ feature: MorphGlassFeature, model: NotchModel) {
        guard model.isFeatureEnabled(feature) else { return }
        MorphHaptics.levelChange()
        withAnimation(MorphUniversalAnimation.stateExpansion) {
            model.setGlassIslandState(feature.state)
        }
    }
}

@MainActor
private enum IdleFeatureFormatters {
    static func musicTitle(model: NotchModel) -> String {
        if let pending = model.media.pendingTargetTrack {
            let pendingTitle = pending.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pendingTitle.isEmpty { return pendingTitle }
        }
        let live = model.media.trackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !live.isEmpty { return live }
        return model.currentGlassTrack?.title ?? "Music"
    }

    static func calendarTitle(model: NotchModel) -> String {
        let raw = model.calendar.activeAlertEvent?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? "Upcoming" : raw
    }

    static func calendarTime(model: NotchModel) -> String {
        guard let ev = model.calendar.activeAlertEvent else { return "Soon" }
        let mins = ev.minutesUntilStart
        return mins <= 0 ? "Now" : "in \(mins)m"
    }

    static func noteTitle(model: NotchModel) -> String {
        if let id = model.glassActiveNoteId,
           let note = model.glassNotes.first(where: { $0.id == id }) {
            let t = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        return "Pinned Note"
    }

    static func noteSnippet(model: NotchModel) -> String {
        let scratch = model.scratchpad.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !scratch.isEmpty {
            return scratch.components(separatedBy: .newlines).first ?? scratch
        }
        if let id = model.glassActiveNoteId,
           let note = model.glassNotes.first(where: { $0.id == id }) {
            let body = note.body.trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty {
                return body.components(separatedBy: .newlines).first ?? body
            }
        }
        return "Pinned"
    }

    static func formStatus(model: NotchModel) -> String {
        if let toast = model.formTracker.deliveryToastMessage, !toast.isEmpty {
            return toast
        }
        if let session = model.formTracker.activeSession {
            let title = DefaultApplicationFormDetector.stripServiceSuffixes(
                DefaultApplicationFormDetector.cleanTitle(session.formTitle)
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { return title }
        }
        let detected = DefaultApplicationFormDetector.stripServiceSuffixes(
            DefaultApplicationFormDetector.cleanTitle(model.formTracker.detectedFormTitle)
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return detected.isEmpty ? "Google Form" : detected
    }

    static func isFormAutofillReady(model: NotchModel) -> Bool {
        guard let session = model.formTracker.activeSession else { return false }
        let ready = model.formTracker.readyToAutofillCount
        let answered = session.fields.filter { $0.isActionableQuestion && $0.isAnswered }.count
        let total = session.totalQuestions
        return ready > 0 && (answered < 3 || answered < total)
    }

    static func formActionLabel(model: NotchModel) -> String {
        if isFormAutofillReady(model: model) { return "Autofill" }
        if let session = model.formTracker.activeSession {
            let answered = session.fields.filter { $0.isActionableQuestion && $0.isAnswered }.count
            let total = session.totalQuestions
            if answered > 0 && total > 0 { return "\(answered)/\(total)" }
        }
        return "Active"
    }
}
