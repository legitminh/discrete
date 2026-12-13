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
        let generation: Int
        var windows: [WindowReference]
    }

    private var history: [WindowKey] = []
    private var observationTimer: Timer?
    private let observationQueue = DispatchQueue(label: "minh.discrete.focus-history", qos: .utility)
    private var isSampling = false
    private var session: Session?
    private var arrangementGeneration = 0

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
        arrangementGeneration += 1
        let generation = arrangementGeneration
        session = nil
        guard let current = focusedWindow(), let targetScreen = screen(for: current.element) else {
            onPromptChanged?(nil)
            print("🪟 No focused window to arrange")
            return
        }
        record(current.key)

        if isFullScreen(current.element) {
            session = Session(layout: layout, targetScreen: targetScreen,
                              generation: generation, windows: [current])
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
        arrange(Array(candidates.prefix(layout.windowCount)), layout: layout,
                targetScreen: targetScreen, generation: generation)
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
            arrange(session.windows, layout: session.layout, targetScreen: session.targetScreen,
                    generation: session.generation)
        }
    }

    var prompt: Prompt? {
        session.map { Prompt(chosenCount: $0.windows.count, requiredCount: $0.layout.windowCount) }
    }

    private func sampleFocusedWindow() {
        guard !isSampling, isDiscreteActive?() != true, AXIsProcessTrusted(),
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier else { return }
        isSampling = true
        // An unresponsive app makes this query wait for its timeout. The main
        // thread services the keyboard tap, so waiting there several times a
        // second would delay typing in every app.
        observationQueue.async { [weak self] in
            let id = Self.focusedWindowID(processID: pid)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isSampling = false
                guard let id, self.isDiscreteActive?() != true,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                self.record(WindowKey(id: id, processID: pid))
            }
        }
    }

    nonisolated private static func focusedWindowID(processID: pid_t) -> CGWindowID? {
        let application = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return ApplicationSpaces.windowID(of: value as! AXUIElement)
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

    private func arrange(_ windows: [WindowReference], layout: WindowArrangementLayout,
                         targetScreen: NSScreen, generation: Int) {
        let fullscreen = windows.filter { isFullScreen($0.element) }
        guard !fullscreen.isEmpty else {
            moveToExclusiveDesktopAndPlace(windows, layout: layout, targetScreen: targetScreen,
                                           generation: generation)
            return
        }
        for window in fullscreen { setFullScreen(false, window.element) }
        waitUntilWindowed(fullscreen, attempts: 26) { [weak self] in
            guard let self, self.arrangementGeneration == generation else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard self.arrangementGeneration == generation else { return }
                self.moveToExclusiveDesktopAndPlace(windows, layout: layout,
                                                    targetScreen: targetScreen,
                                                    generation: generation)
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

    private func moveToExclusiveDesktopAndPlace(_ windows: [WindowReference],
                                                layout: WindowArrangementLayout,
                                                targetScreen: NSScreen,
                                                generation: Int) {
        guard arrangementGeneration == generation,
              let displayID = displayIdentifier(for: targetScreen),
              let display = ApplicationSpaces.displays()?.first(where: { $0.id == displayID }) else {
            print("🪟 Couldn't resolve the arrangement's target display")
            return
        }
        let normalSpaces = display.spaces.filter { !display.fullscreenSpaces.contains($0) }
        let occupied = occupiedDesktopSpaces()
        if let destination = WindowArrangementSpacePolicy.emptySpace(
            normalSpaces: normalSpaces, occupiedSpaces: occupied
        ) {
            move(windows, toExclusiveSpace: destination, displayID: displayID,
                 layout: layout, targetScreen: targetScreen, generation: generation)
            return
        }

        print("🪟 No empty desktop is available; creating one for \(layout.name)")
        MissionControlSpaceCreator.createDesktop(on: targetScreen, displayID: displayID) { [weak self] created in
            guard let self, self.arrangementGeneration == generation, let created else {
                if created == nil { print("🪟 Couldn't create an exclusive desktop for \(layout.name)") }
                return
            }
            MissionControlSpaceCreator.focusDesktop(
                created, on: targetScreen, displayID: displayID
            ) { [weak self] focused in
                guard let self, self.arrangementGeneration == generation else { return }
                self.move(windows, toExclusiveSpace: created, displayID: displayID,
                          layout: layout, targetScreen: targetScreen,
                          generation: generation, destinationIsFocused: focused)
            }
        }
    }

    private func move(_ windows: [WindowReference], toExclusiveSpace destination: UInt64,
                      displayID: String, layout: WindowArrangementLayout,
                      targetScreen: NSScreen, generation: Int,
                      destinationIsFocused: Bool = false) {
        let group = DispatchGroup()
        var allMoved = true
        for window in windows where ApplicationSpaces.spaces(for: window.key.id)?.contains(destination) != true {
            group.enter()
            ApplicationSpaces.move(windowID: window.key.id, toSpace: destination) { success in
                if !success { allMoved = false }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self, self.arrangementGeneration == generation else { return }
            guard allMoved else {
                print("🪟 Couldn't move every selected window to the exclusive desktop")
                return
            }
            if destinationIsFocused {
                self.place(windows, layout: layout, targetScreen: targetScreen)
                return
            }
            ApplicationSpaces.switchToSpace(
                destination, onDisplay: displayID,
                isCurrent: { [weak self] in self?.arrangementGeneration == generation }
            ) { [weak self] switched in
                guard let self, self.arrangementGeneration == generation else { return }
                guard switched else {
                    print("🪟 Couldn't switch to the arrangement's exclusive desktop")
                    return
                }
                self.place(windows, layout: layout, targetScreen: targetScreen)
            }
        }
    }

    /// A desktop is occupied by any non-minimized standard window or dialog.
    /// Hidden applications still count; a truly minimized window does not.
    private func occupiedDesktopSpaces() -> Set<UInt64> {
        var snapshots: [WindowArrangementSpacePolicy.Window] = []
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for app in NSWorkspace.shared.runningApplications
            where app.processIdentifier != ownPID && app.activationPolicy == .regular {
            let application = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 0.25)
            var windows = attribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
            for name in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
                guard let raw = attribute(application, name),
                      CFGetTypeID(raw) == AXUIElementGetTypeID() else { continue }
                let window = raw as! AXUIElement
                if !windows.contains(where: { CFEqual($0, window) }) { windows.append(window) }
            }
            for window in windows {
                AXUIElementSetMessagingTimeout(window, 0.25)
                let subrole = attribute(window, kAXSubroleAttribute) as? String
                guard subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole,
                      let id = ApplicationSpaces.windowID(of: window) else { continue }
                snapshots.append(.init(
                    spaces: Set(ApplicationSpaces.spaces(for: id) ?? []),
                    isMinimized: (attribute(window, kAXMinimizedAttribute) as? Bool) == true
                ))
            }
        }
        return WindowArrangementSpacePolicy.occupiedSpaces(windows: snapshots)
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private func displayIdentifier(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String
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
