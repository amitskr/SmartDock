import Cocoa
import ServiceManagement

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var statusMenuItem: NSMenuItem!
    private var enabledMenuItem: NSMenuItem!
    private var overlapOnlyMenuItem: NSMenuItem!
    private var autoExpandMenuItem: NSMenuItem!
    private var accessibilityMenuItem: NSMenuItem!
    private var launchAtLoginMenuItem: NSMenuItem!

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenuBar()

        let controller = DockAutohideController.shared
        controller.onStateChange = { [weak self] in
            self?.refreshMenuState()
        }
        if controller.autoExpandMaximizedWindows && !controller.isAccessibilityGranted {
            controller.requestAccessibilityPermission()
        }
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        DockAutohideController.shared.stop()
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon(autoHideActive: false, isEnabled: true)

        let menu = NSMenu()

        statusMenuItem = NSMenuItem(title: "Checking windows…", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        menu.addItem(NSMenuItem.separator())

        enabledMenuItem = NSMenuItem(
            title: "Enable Smart Autohide",
            action: #selector(toggleEnabled),
            keyEquivalent: "e"
        )
        enabledMenuItem.target = self
        menu.addItem(enabledMenuItem)

        overlapOnlyMenuItem = NSMenuItem(
            title: "Only When Window Overlaps Dock",
            action: #selector(toggleOverlapOnly),
            keyEquivalent: "o"
        )
        overlapOnlyMenuItem.target = self
        menu.addItem(overlapOnlyMenuItem)

        autoExpandMenuItem = NSMenuItem(
            title: "Expand Maximized Windows Over Dock",
            action: #selector(toggleAutoExpand),
            keyEquivalent: "f"
        )
        autoExpandMenuItem.target = self
        menu.addItem(autoExpandMenuItem)

        accessibilityMenuItem = NSMenuItem(
            title: "Grant Accessibility Permission…",
            action: #selector(requestAccessibility),
            keyEquivalent: ""
        )
        accessibilityMenuItem.target = self
        menu.addItem(accessibilityMenuItem)

        menu.addItem(NSMenuItem.separator())

        launchAtLoginMenuItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        launchAtLoginMenuItem.target = self
        menu.addItem(launchAtLoginMenuItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Quit SmartDock", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        refreshMenuState()
    }

    private func refreshMenuState() {
        let controller = DockAutohideController.shared
        enabledMenuItem.state = controller.isEnabled ? .on : .off
        overlapOnlyMenuItem.state = controller.onlyWhenOverlappingDock ? .on : .off
        overlapOnlyMenuItem.isEnabled = controller.isEnabled
        autoExpandMenuItem.state = controller.autoExpandMaximizedWindows ? .on : .off
        autoExpandMenuItem.isEnabled = controller.isEnabled

        let hasAX = controller.isAccessibilityGranted
        accessibilityMenuItem.isHidden = hasAX || !controller.autoExpandMaximizedWindows

        if !controller.isEnabled {
            statusMenuItem.title = "Paused (Dock Autohide: \(controller.currentAutoHide ? "On" : "Off"))"
        } else if controller.conditionMet {
            let reason = controller.onlyWhenOverlappingDock ? "Dock Overlapped" : "Window Open"
            statusMenuItem.title = "\(reason) — Dock Autohide On"
        } else {
            let reason = controller.onlyWhenOverlappingDock ? "Dock Clear" : "Desktop Clear"
            statusMenuItem.title = "\(reason) — Dock Visible"
        }

        launchAtLoginMenuItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        updateStatusIcon(autoHideActive: controller.currentAutoHide, isEnabled: controller.isEnabled)
    }

    private func updateStatusIcon(autoHideActive: Bool, isEnabled: Bool) {
        guard let button = statusItem.button else { return }
        let symbolName: String
        if !isEnabled {
            symbolName = "dock.rectangle"
        } else if autoHideActive {
            symbolName = "dock.arrow.down.rectangle"
        } else {
            symbolName = "dock.rectangle"
        }

        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "SmartDock")
        image?.isTemplate = true
        button.image = image
        button.appearsDisabled = !isEnabled
    }

    @objc private func toggleEnabled() {
        let controller = DockAutohideController.shared
        controller.setEnabled(!controller.isEnabled)
    }

    @objc private func toggleOverlapOnly() {
        let controller = DockAutohideController.shared
        controller.setOnlyWhenOverlappingDock(!controller.onlyWhenOverlappingDock)
    }

    @objc private func toggleAutoExpand() {
        let controller = DockAutohideController.shared
        controller.setAutoExpandMaximizedWindows(!controller.autoExpandMaximizedWindows)
    }

    @objc private func requestAccessibility() {
        DockAutohideController.shared.requestAccessibilityPermission()
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not update Launch at Login"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
        }
        refreshMenuState()
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
