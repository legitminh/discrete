import AppKit
import ApplicationServices

/// Runs the arrangement builtins and remembers actual per-window focus order.
/// Normal Spaces are automatic. Native-fullscreen starts become an inactive
/// selection session: Enter adds the focused window without consuming the key.
final class WindowArrangementController {
    struct Prompt: Equatable {
        let chosenCount: Int
        let requiredCount: Int
    }

    private struct WindowKey: Hashable {
        let id: CGWindowID
        let processID: pid_t
    }

    private struct WindowReference {
        let key: WindowKey
        let element: AXUIElement
    }

    private struct Session {
        let layout: WindowArrangementLayout
        let targetScreen: NSScreen
        var windows: [WindowReference]
    }

    private var history: [WindowKey] = []
    private var observationTimer: Timer?
    private var session: Session?

    var isDiscreteActive: (() -> Bool)?
    var onPromptChanged: ((Prompt?) -> Void)?

    func startObserving() {
        guard observationTimer == nil else { return }
        sampleFocusedWindow()
        observationTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.sampleFocusedWindow()
        }
        if let observationTimer { RunLoop.main.add(observationTimer, forMode: .common) }
    }

    func run(_ layout: WindowArrangementLayout) {
        // A newly invoked arrangement replaces any unfinished selection.
        session = nil
        guard let current = focusedWindow(), let targetScreen = screen(for: current.element) else {
            onPromptChanged?(nil)
            print("🪟 No focused window to arrange")
            return
        }
        record(current.key)

        if isFullScreen(current.element) {
            session = Session(layout: layout, targetScreen: targetScreen, windows: [current])
            onPromptChanged?(Prompt(chosenCount: 1, requiredCount: layout.windowCount))
            return
        }

        let candidates = recentWindows(onCurrentSpaceWith: current)
        guard candidates.count >= layout.windowCount else {
            onPromptChanged?(nil)
            print("🪟 \(layout.name) needs \(layout.windowCount) windows on this Space; found \(candidates.count)")
            return
        }
        onPromptChanged?(nil)
        arrange(Array(candidates.prefix(layout.windowCount)), layout: layout, targetScreen: targetScreen)
    }

    /// Called by Discrete's already-installed keyboard tap. It observes Enter
    /// only while Discrete itself is inactive and never swallows the event.
    func handleInactiveKeyDown(_ keyCode: CGKeyCode) {
        guard keyCode == KeyCode.enter, isDiscreteActive?() != true,
              var session, let focused = focusedWindow() else { return }
        guard !session.windows.contains(where: { $0.key == focused.key }) else { return }
        session.windows.append(focused)
        record(focused.key)
        if session.windows.count < session.layout.windowCount {
            self.session = session
            onPromptChanged?(Prompt(chosenCount: session.windows.count,
                                    requiredCount: session.layout.windowCount))
        } else {
            self.session = nil
            onPromptChanged?(nil)
            arrange(session.windows, layout: session.layout, targetScreen: session.targetScreen)
        }
    }

    var prompt: Prompt? {
        session.map { Prompt(chosenCount: $0.windows.count, requiredCount: $0.layout.windowCount) }
    }

    private func sampleFocusedWindow() {
        guard isDiscreteActive?() != true, let focused = focusedWindow() else { return }
        record(focused.key)
    }

    private func record(_ key: WindowKey) {
        history.removeAll { $0 == key }
        history.insert(key, at: 0)
        if history.count > 80 { history.removeLast(history.count - 80) }
    }

    private func recentWindows(onCurrentSpaceWith current: WindowReference) -> [WindowReference] {
        let currentSpaces = Set(ApplicationSpaces.spaces(for: current.key.id) ?? [])
        let activeSpaces = Set(ApplicationSpaces.displays()?.map(\.currentSpace) ?? [])
        let currentSpace = currentSpaces.first(where: activeSpaces.contains) ?? currentSpaces.first

        var ordered = [current.key]
        ordered += history.filter { $0 != current.key }
        ordered += onScreenWindowKeys().filter { !ordered.contains($0) }

        return ordered.compactMap { key -> WindowReference? in
            if let currentSpace,
               ApplicationSpaces.spaces(for: key.id)?.contains(currentSpace) != true { return nil }
            return resolve(key)
        }
    }

    /// WindowServer returns front-to-back order, a useful fallback until a
    /// window has appeared in the focus history during this app run.
    private func onScreenWindowKeys() -> [WindowKey] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return records.compactMap { record in
            guard (record[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let id = (record[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (record[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid != ownPID else { return nil }
            return WindowKey(id: id, processID: pid)
        }
    }

    private func focusedWindow() -> WindowReference? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.25)
        guard let id = ApplicationSpaces.windowID(of: element) else { return nil }
        return WindowReference(key: WindowKey(id: id, processID: app.processIdentifier), element: element)
    }

    private func resolve(_ key: WindowKey) -> WindowReference? {
        guard NSRunningApplication(processIdentifier: key.processID) != nil else { return nil }
        let application = AXUIElementCreateApplication(key.processID)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &raw) == .success,
              let windows = raw as? [AXUIElement] else { return nil }
        for window in windows {
            AXUIElementSetMessagingTimeout(window, 0.25)
            var subrole: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subrole)
            let isDocument = (subrole as? String).map {
                $0 == kAXStandardWindowSubrole || $0 == kAXDialogSubrole
            } ?? false
            if isDocument, ApplicationSpaces.windowID(of: window) == key.id {
                return WindowReference(key: key, element: window)
            }
        }
        return nil
    }

    private func arrange(_ windows: [WindowReference], layout: WindowArrangementLayout, targetScreen: NSScreen) {
        let fullscreen = windows.filter { isFullScreen($0.element) }
        guard !fullscreen.isEmpty else {
            place(windows, layout: layout, targetScreen: targetScreen)
            return
        }
        for window in fullscreen { setFullScreen(false, window.element) }
        waitUntilWindowed(fullscreen, attempts: 26) { [weak self] in
            guard let self else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.gatherAndPlace(windows, layout: layout, targetScreen: targetScreen)
            }
        }
    }

    private func waitUntilWindowed(_ windows: [WindowReference], attempts: Int, completion: @escaping () -> Void) {
        if windows.allSatisfy({ !isFullScreen($0.element) }) {
            completion()
        } else if attempts > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.waitUntilWindowed(windows, attempts: attempts - 1, completion: completion)
            }
        } else {
            print("🪟 Timed out leaving full screen for arrangement")
        }
    }

    private func gatherAndPlace(_ windows: [WindowReference], layout: WindowArrangementLayout, targetScreen: NSScreen) {
        let firstSpaces = ApplicationSpaces.spaces(for: windows[0].key.id) ?? []
        let fullscreenSpaces = Set(ApplicationSpaces.displays()?.flatMap(\.fullscreenSpaces) ?? [])
        guard let destination = firstSpaces.first(where: { !fullscreenSpaces.contains($0) }) ?? firstSpaces.first else {
            place(windows, layout: layout, targetScreen: targetScreen)
            return
        }
        let group = DispatchGroup()
        for window in windows.dropFirst() where ApplicationSpaces.spaces(for: window.key.id)?.contains(destination) != true {
            group.enter()
            ApplicationSpaces.move(windowID: window.key.id, toSpace: destination) { _ in group.leave() }
        }
        group.notify(queue: .main) { [weak self] in
            self?.place(windows, layout: layout, targetScreen: targetScreen)
        }
    }

    private func place(_ windows: [WindowReference], layout: WindowArrangementLayout, targetScreen: NSScreen) {
        let frames = layout.frames(in: targetScreen.visibleFrame)
        for (window, frame) in zip(windows, frames) {
            AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            setSize(frame.size, window.element)
            setPosition(frame.origin, window.element)
            setSize(frame.size, window.element)
        }
        if let first = windows.first,
           let app = NSRunningApplication(processIdentifier: first.key.processID) {
            ApplicationOpener.focusWindow(id: first.key.id, app: app, followPointer: false) {}
        }
        print("🪟 Arranged \(windows.count) windows as \(layout.name)")
    }

    private func screen(for window: AXUIElement) -> NSScreen? {
        guard let frame = frame(window) else { return NSScreen.main }
        return NSScreen.screens.max { overlap($0.frame, frame) < overlap($1.frame, frame) }
    }

    private func overlap(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }

    private let fullScreenAttribute = "AXFullScreen" as CFString

    private func isFullScreen(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(window, fullScreenAttribute, &value) == .success
            && ((value as? Bool) ?? false)
    }

    private func setFullScreen(_ value: Bool, _ window: AXUIElement) {
        AXUIElementSetAttributeValue(window, fullScreenAttribute,
                                     (value ? kCFBooleanTrue : kCFBooleanFalse)!)
    }

    private func frame(_ window: AXUIElement) -> CGRect? {
        guard let position = pointAttribute(window, kAXPositionAttribute),
              let size = sizeAttribute(window, kAXSizeAttribute) else { return nil }
        return CGRect(x: position.x, y: primaryScreenTop - position.y - size.height,
                      width: size.width, height: size.height)
    }

    private func setPosition(_ origin: CGPoint, _ window: AXUIElement) {
        let size = sizeAttribute(window, kAXSizeAttribute) ?? .zero
        var value = CGPoint(x: origin.x, y: primaryScreenTop - origin.y - size.height)
        if let axValue = AXValueCreate(.cgPoint, &value) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axValue)
        }
    }

    private func setSize(_ size: CGSize, _ window: AXUIElement) {
        var value = size
        if let axValue = AXValueCreate(.cgSize, &value) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, axValue)
        }
    }

    private func pointAttribute(_ element: AXUIElement, _ name: String) -> CGPoint? {
        guard let value = axValue(element, name) else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value, .cgPoint, &point) ? point : nil
    }

    private func sizeAttribute(_ element: AXUIElement, _ name: String) -> CGSize? {
        guard let value = axValue(element, name) else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value, .cgSize, &size) ? size : nil
    }

    private func axValue(_ element: AXUIElement, _ name: String) -> AXValue? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        return raw as! AXValue
    }

    private var primaryScreenTop: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }
}
