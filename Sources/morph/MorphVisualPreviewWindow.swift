import AppKit
import Charts
import SwiftUI

@MainActor
public final class MorphVisualPreviewController: NSObject, ObservableObject, NSWindowDelegate {
    public static let shared = MorphVisualPreviewController()

    @Published public private(set) var isPresented: Bool = false
    public private(set) var window: NSWindow?

    private override init() {
        super.init()
    }

    public func showChart(_ spec: MarkdownFormatting.ChartSpec) {
        present(.chart(spec))
    }

    public func showImage(alt: String, source: String) {
        present(.image(alt: alt, source: source))
    }

    public func close() {
        window?.orderOut(nil)
        if isPresented {
            isPresented = false
            MorphController.shared?.restoreAfterVisualPreview()
        }
    }

    public func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        if isPresented {
            isPresented = false
            MorphController.shared?.restoreAfterVisualPreview()
        }
    }

    private func present(_ content: MorphVisualPreviewContent) {
        let previewWindow: NSWindow
        if let existing = window {
            previewWindow = existing
        } else {
            let rect = NSRect(x: 0, y: 0, width: 780, height: 520)
            let created = NSWindow(
                contentRect: rect,
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            created.minSize = NSSize(width: 520, height: 380)
            created.titlebarAppearsTransparent = true
            created.titleVisibility = .hidden
            created.isReleasedWhenClosed = false
            created.isMovableByWindowBackground = true
            created.delegate = self
            created.center()
            self.window = created
            previewWindow = created
        }

        if !isPresented {
            isPresented = true
            MorphController.shared?.prepareForVisualPreview()
        }

        let theme = MorphTheme.shared
        previewWindow.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        previewWindow.contentViewController = NSHostingController(
            rootView: MorphVisualPreviewContentView(
                content: content,
                theme: theme,
                onClose: { [weak self] in
                    self?.close()
                }
            )
        )

        if !previewWindow.isVisible {
            previewWindow.setContentSize(NSSize(width: 780, height: 520))
            previewWindow.center()
        }
        previewWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private enum MorphVisualPreviewContent {
    case chart(MarkdownFormatting.ChartSpec)
    case image(alt: String, source: String)

    var title: String {
        switch self {
        case let .chart(spec):
            if let title = spec.title, !title.isEmpty {
                return title
            }
            return "Chart Preview"
        case let .image(alt, _):
            return alt.isEmpty ? "Image Preview" : alt
        }
    }
}

private struct MorphVisualPreviewContentView: View {
    let content: MorphVisualPreviewContent
    @ObservedObject var theme: MorphTheme
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text(content.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 0)

                Button(action: onClose) {
                    Text("Close")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(theme.surfaceInset)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(theme.hairlineSubtle, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }

            Rectangle()
                .fill(theme.hairlineSubtle)
                .frame(height: 1)

            ScrollView {
                VStack(alignment: .center, spacing: 0) {
                    switch content {
                    case let .chart(spec):
                        MarkdownChartView(
                            spec: spec,
                            theme: theme,
                            chartHeight: 360,
                            isInteractive: false
                        )
                    case let .image(alt, source):
                        MarkdownImageView(
                            alt: alt,
                            source: source,
                            theme: theme,
                            maxHeight: 420,
                            isInteractive: false
                        )
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 34)
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.canvasBackground)
        .onExitCommand {
            onClose()
        }
    }
}
