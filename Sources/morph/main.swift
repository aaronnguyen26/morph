import Cocoa
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: MorphController?
    private var menuBarManager: MenuBarManager?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        MorphNotificationManager.shared.configureDelegate()

        let axTrusted = MorphEnvironment.isTestingEnvironment ? false : AXIsProcessTrusted()

        let model = NotchModel()
        let controller = MorphController(model: model)
        self.controller = controller
        self.menuBarManager = MenuBarManager(model: model, controller: controller)
        ShortcutManager.shared.configure(model: model, controller: controller)

        if !MorphEnvironment.isTestingEnvironment {
            Task { @MainActor in
                await model.agentRunner.refreshModels(autoStartIfNeeded: true)
            }
        }

        print("Morph Spotlight agent launched silently in menu bar (accessibilityTrusted: \(axTrusted)).")
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.teardown()
        ShortcutManager.shared.removeMonitors()
        print("Morph terminating.")
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
