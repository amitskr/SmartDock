import Cocoa
import ApplicationServices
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

/// Monitors visible application windows on the current Space, ensures Dock autohide
/// is enabled only when the configured window condition is met, and optionally expands
/// maximized windows that stopped at the old Dock boundary so no blank strip remains.
@MainActor
final class DockAutohideController {
    static let shared = DockAutohideController()

    private(set) var isEnabled: Bool = true
    private(set) var onlyWhenOverlappingDock: Bool = true
    private(set) var autoExpandMaximizedWindows: Bool = true
    private(set) var conditionMet: Bool = false
    private(set) var currentAutoHide: Bool = false

    var isAccessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    var onStateChange: (() -> Void)?

    private var timer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []

    private var cachedDockThickness: CGFloat?
    private var cachedDockScreenID: CGDirectDisplayID?

    private let overlapDefaultsKey = "SmartDock.onlyWhenOverlappingDock"
    private let autoExpandDefaultsKey = "SmartDock.autoExpandMaximizedWindows"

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
        if UserDefaults.standard.object(forKey: autoExpandDefaultsKey) != nil {
            autoExpandMaximizedWindows = UserDefaults.standard.bool(forKey: autoExpandDefaultsKey)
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

    func setAutoExpandMaximizedWindows(_ expand: Bool) {
        autoExpandMaximizedWindows = expand
        UserDefaults.standard.set(expand, forKey: autoExpandDefaultsKey)
        if expand && !AXIsProcessTrusted() {
            requestAccessibilityPermission()
        }
        evaluateNow()
    }

    func requestAccessibilityPermission() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        onStateChange?()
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

            if shouldAutoHide && autoExpandMaximizedWindows && AXIsProcessTrusted() {
                expandWindowsStoppingAtDock()
            }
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

    private func dockScreenMetrics() -> (cgScreen: CGRect, thickness: CGFloat, orientation: DockOrientation)? {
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
        return (cgScreen, thickness, orientation)
    }

    /// Computes the Dock's bounding rect in Quartz (top-left origin) coordinates to match CGWindowBounds.
    private func dockRectInQuartzCoordinates() -> CGRect? {
        guard let (cgScreen, thickness, orientation) = dockScreenMetrics() else { return nil }

        // Expand inward by a few points so windows maximized to visibleFrame (touching the Dock edge) also trigger autohide.
        let edgeTolerance: CGFloat = 4

        switch orientation {
        case .bottom:
            return CGRect(
                x: cgScreen.minX,
                y: cgScreen.maxY - thickness - edgeTolerance,
                width: cgScreen.width,
                height: thickness + edgeTolerance
            )
        case .left:
            return CGRect(
                x: cgScreen.minX,
                y: cgScreen.minY,
                width: thickness + edgeTolerance,
                height: cgScreen.height
            )
        case .right:
            return CGRect(
                x: cgScreen.maxX - thickness - edgeTolerance,
                y: cgScreen.minY,
                width: thickness + edgeTolerance,
                height: cgScreen.height
            )
        case .top:
            return CGRect(
                x: cgScreen.minX,
                y: cgScreen.minY,
                width: cgScreen.width,
                height: thickness + edgeTolerance
            )
        }
    }

    private func visibleNormalWindows() -> [(pid: pid_t, rect: CGRect)] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windowList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        var results: [(pid: pid_t, rect: CGRect)] = []

        for info in windowList {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID else { continue }
            if let owner = info[kCGWindowOwnerName as String] as? String, ignoredOwners.contains(owner) {
                continue
            }

            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1.0
            if alpha <= 0.01 { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }

            if rect.width < 50 || rect.height < 50 { continue }
            results.append((pid: pid, rect: rect))
        }

        return results
    }

    private func checkWindowCondition() -> Bool {
        let windows = visibleNormalWindows()
        if !onlyWhenOverlappingDock {
            return !windows.isEmpty
        }

        guard let dockRect = dockRectInQuartzCoordinates() else {
            return !windows.isEmpty
        }

        return windows.contains { $0.rect.intersects(dockRect) }
    }

    /// Expands full-height / full-width windows that were constrained to `visibleFrame` (stopping at the Dock boundary)
    /// so they fill the newly-freed Dock area cleanly without leaving a blank strip.
    private func expandWindowsStoppingAtDock() {
        guard let (cgScreen, thickness, orientation) = dockScreenMetrics() else { return }

        let windows = visibleNormalWindows()
        let boundaryTolerance: CGFloat = 8
        let menuBarAllowance: CGFloat = 45

        for entry in windows {
            let rect = entry.rect
            var targetRect: CGRect?

            switch orientation {
            case .bottom:
                let dockTop = cgScreen.maxY - thickness
                let startsNearTop = rect.minY <= cgScreen.minY + menuBarAllowance
                let stopsAtDock = abs(rect.maxY - dockTop) <= boundaryTolerance
                let hasGapToBottom = rect.maxY < cgScreen.maxY - boundaryTolerance
                if startsNearTop && stopsAtDock && hasGapToBottom && rect.intersects(cgScreen) {
                    targetRect = CGRect(
                        x: rect.origin.x,
                        y: rect.origin.y,
                        width: rect.width,
                        height: cgScreen.maxY - rect.origin.y
                    )
                }
            case .left:
                let dockRight = cgScreen.minX + thickness
                let stopsAtDock = abs(rect.minX - dockRight) <= boundaryTolerance
                let spansToRight = rect.maxX >= cgScreen.maxX - boundaryTolerance
                let hasGapToLeft = rect.minX > cgScreen.minX + boundaryTolerance
                if stopsAtDock && spansToRight && hasGapToLeft && rect.intersects(cgScreen) {
                    targetRect = CGRect(
                        x: cgScreen.minX,
                        y: rect.origin.y,
                        width: rect.maxX - cgScreen.minX,
                        height: rect.height
                    )
                }
            case .right:
                let dockLeft = cgScreen.maxX - thickness
                let startsAtLeft = rect.minX <= cgScreen.minX + boundaryTolerance
                let stopsAtDock = abs(rect.maxX - dockLeft) <= boundaryTolerance
                let hasGapToRight = rect.maxX < cgScreen.maxX - boundaryTolerance
                if startsAtLeft && stopsAtDock && hasGapToRight && rect.intersects(cgScreen) {
                    targetRect = CGRect(
                        x: rect.origin.x,
                        y: rect.origin.y,
                        width: cgScreen.maxX - rect.origin.x,
                        height: rect.height
                    )
                }
            case .top:
                break
            }

            if let targetRect {
                resizeAXWindow(pid: entry.pid, matching: rect, to: targetRect)
            }
        }
    }

    private func resizeAXWindow(pid: pid_t, matching currentRect: CGRect, to targetRect: CGRect) {
        let appElement = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
              let axWindows = value as? [AXUIElement] else {
            return
        }

        for axWindow in axWindows {
            var posRef: CFTypeRef?
            var sizeRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axWindow, kAXPositionAttribute as CFString, &posRef) == .success,
                  AXUIElementCopyAttributeValue(axWindow, kAXSizeAttribute as CFString, &sizeRef) == .success,
                  let posVal = posRef,
                  let sizeVal = sizeRef else {
                continue
            }

            var origin = CGPoint.zero
            var size = CGSize.zero
            AXValueGetValue(posVal as! AXValue, .cgPoint, &origin)
            AXValueGetValue(sizeVal as! AXValue, .cgSize, &size)

            let matchesOrigin = abs(origin.x - currentRect.origin.x) <= 4 && abs(origin.y - currentRect.origin.y) <= 4
            let matchesSize = abs(size.width - currentRect.width) <= 4 && abs(size.height - currentRect.height) <= 4
            guard matchesOrigin && matchesSize else { continue }

            var newOrigin = targetRect.origin
            var newSize = targetRect.size
            if newOrigin != origin, let axPos = AXValueCreate(.cgPoint, &newOrigin) {
                AXUIElementSetAttributeValue(axWindow, kAXPositionAttribute as CFString, axPos)
            }
            if let axSize = AXValueCreate(.cgSize, &newSize) {
                AXUIElementSetAttributeValue(axWindow, kAXSizeAttribute as CFString, axSize)
            }
            return
        }
    }
}
