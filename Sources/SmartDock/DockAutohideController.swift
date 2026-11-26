import Cocoa
import ServiceManagement

// Private CoreGraphics/HIServices APIs to read & toggle Dock autohide and orientation smoothly without restarting the Dock.
@_silgen_name("CoreDockGetAutoHideEnabled")
private func CoreDockGetAutoHideEnabled() -> Bool

@_silgen_name("CoreDockSetAutoHideEnabled")
private func CoreDockSetAutoHideEnabled(_ enabled: Bool)

@_silgen_name("CoreDockGetOrientationAndPinning")
private func CoreDockGetOrientationAndPinning(
    _ outOrientation: UnsafeMutablePointer<Int32>,
    _ outPinning: UnsafeMutablePointer<Int32>
)

private enum DockOrientation: Int32 {
    case top = 1
    case bottom = 2
    case left = 3
    case right = 4
}

/// Monitors visible application windows on the current Space and ensures
/// Dock autohide is enabled only when the configured window condition is met.
@MainActor
final class DockAutohideController {
    static let shared = DockAutohideController()

    private(set) var isEnabled: Bool = true
    private(set) var onlyWhenOverlappingDock: Bool = true
    private(set) var conditionMet: Bool = false
    private(set) var currentAutoHide: Bool = false

    var onStateChange: (() -> Void)?

    private var timer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []

    private var cachedDockThickness: CGFloat?
    private var cachedDockScreenID: CGDirectDisplayID?

    private let overlapDefaultsKey = "SmartDock.onlyWhenOverlappingDock"

    private let ignoredOwners: Set<String> = [
        "Dock",
        "Window Server",
        "WindowManager",
        "Spotlight",
        "NotificationCenter",
        "ControlCenter",
        "SystemUIServer"
    ]

    private init() {
        if UserDefaults.standard.object(forKey: overlapDefaultsKey) != nil {
            onlyWhenOverlappingDock = UserDefaults.standard.bool(forKey: overlapDefaultsKey)
        }
    }

    func start() {
        setupWorkspaceObservers()
        startPollingTimer()
        evaluateNow()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if enabled {
            evaluateNow()
        } else {
            currentAutoHide = CoreDockGetAutoHideEnabled()
            onStateChange?()
        }
    }

    func setOnlyWhenOverlappingDock(_ overlapOnly: Bool) {
        onlyWhenOverlappingDock = overlapOnly
        UserDefaults.standard.set(overlapOnly, forKey: overlapDefaultsKey)
        evaluateNow()
    }

    func evaluateNow() {
        updateCachedDockMetricsIfVisible()

        let shouldAutoHide = checkWindowCondition()
        conditionMet = shouldAutoHide

        if isEnabled {
            let currentlyAutoHidden = CoreDockGetAutoHideEnabled()
            if currentlyAutoHidden != shouldAutoHide {
                CoreDockSetAutoHideEnabled(shouldAutoHide)
            }
            currentAutoHide = shouldAutoHide
        } else {
            currentAutoHide = CoreDockGetAutoHideEnabled()
        }

        onStateChange?()
    }

    private func setupWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        let notifications: [Notification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification
        ]

        for name in notifications {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.evaluateNow()
                }
            }
            workspaceObservers.append(observer)
        }
    }

    private func startPollingTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evaluateNow()
            }
        }
        timer?.tolerance = 0.05
    }

    private func currentDockOrientation() -> DockOrientation {
        var rawOrientation: Int32 = 0
        var pinning: Int32 = 0
        CoreDockGetOrientationAndPinning(&rawOrientation, &pinning)
        return DockOrientation(rawValue: rawOrientation) ?? .bottom
    }

    /// When Dock autohide is off, NSScreen.visibleFrame directly reveals the exact Dock thickness and screen.
    private func updateCachedDockMetricsIfVisible() {
        guard !CoreDockGetAutoHideEnabled() else { return }

        let orientation = currentDockOrientation()
        for screen in NSScreen.screens {
            let inset: CGFloat
            switch orientation {
            case .bottom:
                inset = screen.visibleFrame.minY - screen.frame.minY
            case .left:
                inset = screen.visibleFrame.minX - screen.frame.minX
            case .right:
                inset = screen.frame.maxX - screen.visibleFrame.maxX
            case .top:
                inset = 0
            }

            if inset > 4 {
                cachedDockThickness = inset
                cachedDockScreenID = screenID(for: screen)
                return
            }
        }
    }

    private func screenID(for screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// Computes the Dock's bounding rect in Quartz (top-left origin) coordinates to match CGWindowBounds.
    private func dockRectInQuartzCoordinates() -> CGRect? {
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else { return nil }

        let targetScreen: NSScreen?
        if let cachedID = cachedDockScreenID {
            targetScreen = screens.first { screenID(for: $0) == cachedID } ?? NSScreen.main ?? screens.first
        } else {
            targetScreen = NSScreen.main ?? screens.first
        }

        guard let screen = targetScreen else { return nil }

        let orientation = currentDockOrientation()
        let fallbackTileSize = CGFloat(UserDefaults(suiteName: "com.apple.dock")?.integer(forKey: "tilesize") ?? 0)
        let defaultThickness = (fallbackTileSize > 0 ? fallbackTileSize : 48) + 18
        let thickness = cachedDockThickness ?? defaultThickness

        let cgScreenX = screen.frame.origin.x
        let cgScreenY = primaryHeight - (screen.frame.origin.y + screen.frame.height)
        let cgScreen = CGRect(x: cgScreenX, y: cgScreenY, width: screen.frame.width, height: screen.frame.height)

        switch orientation {
        case .bottom:
            return CGRect(x: cgScreen.minX, y: cgScreen.maxY - thickness, width: cgScreen.width, height: thickness)
        case .left:
            return CGRect(x: cgScreen.minX, y: cgScreen.minY, width: thickness, height: cgScreen.height)
        case .right:
            return CGRect(x: cgScreen.maxX - thickness, y: cgScreen.minY, width: thickness, height: cgScreen.height)
        case .top:
            return CGRect(x: cgScreen.minX, y: cgScreen.minY, width: cgScreen.width, height: thickness)
        }
    }

    private func checkWindowCondition() -> Bool {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windowList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return false
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let dockRect = onlyWhenOverlappingDock ? dockRectInQuartzCoordinates() : nil

        for info in windowList {
            // Normal application windows live on layer 0; desktop icons/wallpaper are negative,
            // and system overlays (menu bar, Dock, Spotlight, Control Center) are positive.
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else {
                continue
            }

            if let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid == ownPID {
                continue
            }

            if let owner = info[kCGWindowOwnerName as String] as? String, ignoredOwners.contains(owner) {
                continue
            }

            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1.0
            if alpha <= 0.01 {
                continue
            }

            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }

            // Ignore tiny invisible 1x1 helper windows created by background processes.
            if rect.width < 50 || rect.height < 50 {
                continue
            }

            if onlyWhenOverlappingDock {
                if let dockRect, rect.intersects(dockRect) {
                    return true
                }
            } else {
                return true
            }
        }

        return false
    }
}
