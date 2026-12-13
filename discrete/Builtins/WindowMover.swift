import AppKit
import ApplicationServices

/// The "move window to next monitor" builtin. Moves the frontmost app's
/// focused window to the next monitor, ordered left to right (then top
/// to bottom) and wrapping around, keeping its size (shrunk if it doesn't
/// fit) and its relative place on the screen. A maximized window (one
/// filling the screen) fills the next monitor instead, and a full-screen
/// window leaves full screen, moves, and goes full screen again there.
/// Uses the Accessibility API, which discrete already has permission for.
enum WindowMover {
    /// How far a window's edges may be from the screen's usable area and
    /// still count as filling it.
    private static let fillTolerance: CGFloat = 8

    static func moveFocusedWindowToNextMonitor() {
        guard NSScreen.screens.count > 1,
              let app = NSWorkspace.shared.frontmostApplication,
              let window = focusedWindow(of: app) else {
            print("🪟 No focused window to move, or only one monitor")
            return
        }
        guard isFullScreen(window) else {
            move(window, of: app, fill: false)
            return
        }

        // A full-screen window lives in its own space and can't be moved:
        // leave full screen, move it once the animation is over, then go
        // full screen again, which macOS does on the window's new monitor.
        print("🪟 Leaving full screen to move \(app.localizedName ?? "window")")
        setFullScreen(false, of: window)
        afterLeavingFullScreen(window) {
            move(window, of: app, fill: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                setFullScreen(true, of: window)
            }
        }
    }

    /// Shared by the intelligent app opener. Geometry and full-screen
    /// transitions belong here, rather than in resource-opening code.
    static func move(_ window: AXUIElement, to screen: NSScreen,
                     isCurrent: @escaping () -> Bool = { true },
                     prepare: @escaping (@escaping (Bool) -> Void) -> Void = { $0(true) },
                     completion: @escaping (Bool) -> Void) {
        let wasFullScreen = isFullScreen(window)
        func placeWindow() {
            guard isCurrent() else { completion(false); return }
            guard let frame = frame(of: window),
                  let source = NSScreen.screens.max(by: { overlap($0, frame) < overlap($1, frame) }) else {
                completion(false)
                return
            }
            let destination = wasFullScreen || fills(frame, source.visibleFrame)
                ? screen.visibleFrame : place(frame, from: source.visibleFrame, to: screen.visibleFrame)
            setSize(destination.size, of: window)
            setPosition(destination.origin, of: window)
            setSize(destination.size, of: window)
            if wasFullScreen {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard isCurrent() else { completion(false); return }
                    setFullScreen(true, of: window)
                    completion(true)
                }
            } else {
                // Some apps impose minimum sizes; require the resulting
                // window to belong to the requested screen, not an exact size.
                let actual = self.frame(of: window)
                let owner = actual.flatMap { frame in
                    NSScreen.screens.max(by: { overlap($0, frame) < overlap($1, frame) })
                }
                completion(owner == screen)
            }
        }
        func prepareAndPlace() {
            guard isCurrent() else { completion(false); return }
            // Space reassignment must happen after leaving native full screen
            // and before restoring it on the destination monitor.
            prepare { success in
                guard isCurrent() else { completion(false); return }
                if success {
                    placeWindow()
                } else {
                    if wasFullScreen { setFullScreen(true, of: window) }
                    completion(false)
                }
            }
        }
        if wasFullScreen {
            setFullScreen(false, of: window)
            afterLeavingFullScreen(window, failure: { completion(false) }, then: prepareAndPlace)
        } else {
            prepareAndPlace()
        }
    }

    /// `fill` makes the window fill the next monitor even if it doesn't
    /// fill the current one.
    private static func move(_ window: AXUIElement, of app: NSRunningApplication, fill: Bool) {
        let screens = NSScreen.screens.sorted {
            ($0.frame.minX, -$0.frame.maxY) < ($1.frame.minX, -$1.frame.maxY)
        }
        guard screens.count > 1,
              let frame = frame(of: window),
              let current = screens.max(by: { overlap($0, frame) < overlap($1, frame) }),
              let index = screens.firstIndex(of: current) else {
            print("🪟 Couldn't find the window's monitor")
            return
        }
        let next = screens[(index + 1) % screens.count]
        let maximized = fill || fills(frame, current.visibleFrame)
        let moved = maximized ? next.visibleFrame : place(frame, from: current.visibleFrame, to: next.visibleFrame)
        print("🪟 Moving \(app.localizedName ?? "window") to \(next.localizedName)\(maximized ? ", maximized" : "")")

        // Size, then position, then size again: some apps refuse a size
        // that doesn't fit the screen the window is still on.
        setSize(moved.size, of: window)
        setPosition(moved.origin, of: window)
        setSize(moved.size, of: window)
    }

    private static func fills(_ frame: CGRect, _ visibleFrame: CGRect) -> Bool {
        frame.minX <= visibleFrame.minX + fillTolerance && frame.maxX >= visibleFrame.maxX - fillTolerance
            && frame.minY <= visibleFrame.minY + fillTolerance && frame.maxY >= visibleFrame.maxY - fillTolerance
    }

    /// Calls `then` once the window is out of full screen and its exit
    /// animation has had time to finish, or gives up after two seconds.
    private static func afterLeavingFullScreen(_ window: AXUIElement, attempts: Int = 20,
                                             failure: @escaping () -> Void = {}, then: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if !isFullScreen(window) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: then)
            } else if attempts > 0 {
                afterLeavingFullScreen(window, attempts: attempts - 1, failure: failure, then: then)
            } else {
                print("🪟 Window didn't leave full screen")
                failure()
            }
        }
    }

    /// Keeps the window's size (capped to the target) and its relative
    /// place: a window flush right stays flush right, a centred one stays centred.
    private static func place(_ frame: CGRect, from: CGRect, to: CGRect) -> CGRect {
        let size = CGSize(width: min(frame.width, to.width), height: min(frame.height, to.height))
        func offset(_ position: CGFloat, _ length: CGFloat, _ fromStart: CGFloat, _ fromLength: CGFloat, _ toLength: CGFloat, _ newLength: CGFloat) -> CGFloat {
            let room = fromLength - length
            let fraction = room > 0 ? min(max((position - fromStart) / room, 0), 1) : 0
            return fraction * (toLength - newLength)
        }
        return CGRect(
            x: to.minX + offset(frame.minX, frame.width, from.minX, from.width, to.width, size.width),
            y: to.minY + offset(frame.minY, frame.height, from.minY, from.height, to.height, size.height),
            width: size.width,
            height: size.height
        )
    }

    private static func overlap(_ screen: NSScreen, _ frame: CGRect) -> CGFloat {
        let intersection = screen.frame.intersection(frame)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }

    // MARK: - Accessibility

    private static func focusedWindow(of app: NSRunningApplication) -> AXUIElement? {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        // The default is several seconds, on the thread the keyboard tap uses.
        AXUIElementSetMessagingTimeout(element, 0.3)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.3)
        return window
    }

    /// The window's frame in AppKit coordinates (origin bottom-left of the
    /// primary screen, y up). Accessibility uses top-left, y down.
    private static func frame(of window: AXUIElement) -> CGRect? {
        guard let position = position(of: window), let size = size(of: window) else { return nil }
        return CGRect(x: position.x, y: primaryScreenTop - position.y - size.height, width: size.width, height: size.height)
    }

    private static func setPosition(_ origin: CGPoint, of window: AXUIElement) {
        // `origin` is the bottom-left corner in AppKit coordinates; convert
        // back to the top-left corner Accessibility expects.
        let size = size(of: window) ?? .zero
        var point = CGPoint(x: origin.x, y: primaryScreenTop - origin.y - size.height)
        if let axValue = AXValueCreate(.cgPoint, &point) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axValue)
        }
    }

    /// "AXFullScreen" isn't among the SDK's attribute constants.
    private static let fullScreenAttribute = "AXFullScreen" as CFString

    private static func isFullScreen(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, fullScreenAttribute, &value) == .success else { return false }
        return (value as? Bool) ?? false
    }

    private static func setFullScreen(_ on: Bool, of window: AXUIElement) {
        AXUIElementSetAttributeValue(window, fullScreenAttribute, (on ? kCFBooleanTrue : kCFBooleanFalse)!)
    }

    private static func setSize(_ size: CGSize, of window: AXUIElement) {
        var size = size
        if let axValue = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, axValue)
        }
    }

    private static func position(of window: AXUIElement) -> CGPoint? {
        guard let value = axValue(of: window, kAXPositionAttribute) else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value, .cgPoint, &point) ? point : nil
    }

    private static func size(of window: AXUIElement) -> CGSize? {
        guard let value = axValue(of: window, kAXSizeAttribute) else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value, .cgSize, &size) ? size : nil
    }

    private static func axValue(of window: AXUIElement, _ attribute: String) -> AXValue? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, attribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        return (raw as! AXValue)
    }

    private static var primaryScreenTop: CGFloat {
        NSScreen.screens.first?.frame.maxY ?? 0
    }
}
