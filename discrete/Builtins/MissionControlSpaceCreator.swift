import AppKit
import ApplicationServices

/// Creates a normal desktop through Mission Control's own Accessibility tree.
/// macOS exposes no public Space-creation API, and direct SkyLight creation is
/// rejected with SIP enabled. Mission Control briefly appears only when every
/// existing normal desktop on the target display is occupied.
enum MissionControlSpaceCreator {
    private static var generation = 0

    static func createDesktop(on screen: NSScreen, displayID: String,
                              completion: @escaping (UInt64?) -> Void) {
        generation += 1
        let request = generation
        let before = Set(ApplicationSpaces.displays()?.first(where: { $0.id == displayID })?.spaces ?? [])
        guard AXIsProcessTrusted(),
              let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            completion(nil)
            return
        }
        if addDesktopButton(displayNumber: screenNumber.uint32Value) != nil {
            findAndPressAdd(displayNumber: screenNumber.uint32Value, request: request,
                            attempts: 1, before: before, displayID: displayID,
                            completion: completion)
            return
        }

        let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            DispatchQueue.main.async {
                guard request == generation, error == nil else {
                    completion(nil)
                    return
                }
                findAndPressAdd(displayNumber: screenNumber.uint32Value, request: request,
                                attempts: 30, before: before, displayID: displayID,
                                completion: completion)
            }
        }
    }

    private static func findAndPressAdd(displayNumber: CGDirectDisplayID, request: Int, attempts: Int,
                                        before: Set<UInt64>, displayID: String,
                                        completion: @escaping (UInt64?) -> Void) {
        guard request == generation else { completion(nil); return }
        if let button = addDesktopButton(displayNumber: displayNumber),
           AXUIElementPerformAction(button, kAXPressAction as CFString) == .success {
            waitForDesktop(request: request, attempts: 30, before: before,
                           displayID: displayID, completion: completion)
            return
        }
        guard attempts > 0 else {
            closeMissionControl()
            print("🪟 Couldn't find Mission Control's add desktop control")
            completion(nil)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            findAndPressAdd(displayNumber: displayNumber, request: request, attempts: attempts - 1,
                            before: before, displayID: displayID, completion: completion)
        }
    }

    private static func waitForDesktop(request: Int, attempts: Int, before: Set<UInt64>,
                                       displayID: String, completion: @escaping (UInt64?) -> Void) {
        guard request == generation else { completion(nil); return }
        if let display = ApplicationSpaces.displays()?.first(where: { $0.id == displayID }),
           let created = display.spaces.first(where: {
               !before.contains($0) && !display.fullscreenSpaces.contains($0)
           }) {
            // Keep Mission Control open. The controller focuses the created
            // desktop by pressing its own AX button, which also closes Mission
            // Control reliably; Escape did not guarantee either outcome.
            completion(created)
            return
        }
        guard attempts > 0 else {
            closeMissionControl()
            print("🪟 Mission Control didn't publish the new desktop")
            completion(nil)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            waitForDesktop(request: request, attempts: attempts - 1, before: before,
                           displayID: displayID, completion: completion)
        }
    }

    /// Presses the specified desktop in Mission Control. Unlike a synthetic
    /// Escape followed by a Space gesture, AXPress atomically selects the new
    /// desktop and dismisses Mission Control.
    static func focusDesktop(_ spaceID: UInt64, on screen: NSScreen, displayID: String,
                             completion: @escaping (Bool) -> Void) {
        guard let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            closeMissionControl()
            completion(false)
            return
        }
        focusDesktop(spaceID, displayNumber: screenNumber.uint32Value, displayID: displayID,
                     attempts: 30, completion: completion)
    }

    private static func focusDesktop(_ spaceID: UInt64, displayNumber: CGDirectDisplayID,
                                     displayID: String, attempts: Int,
                                     completion: @escaping (Bool) -> Void) {
        if let button = desktopButton(spaceID: spaceID, displayNumber: displayNumber),
           AXUIElementPerformAction(button, kAXPressAction as CFString) == .success {
            waitForFocus(spaceID, displayNumber: displayNumber, displayID: displayID,
                         attempts: 40, completion: completion)
            return
        }
        guard attempts > 0 else {
            closeMissionControl()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { completion(false) }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            focusDesktop(spaceID, displayNumber: displayNumber, displayID: displayID,
                         attempts: attempts - 1, completion: completion)
        }
    }

    private static func waitForFocus(_ spaceID: UInt64, displayNumber: CGDirectDisplayID,
                                     displayID: String, attempts: Int,
                                     completion: @escaping (Bool) -> Void) {
        let isCurrent = ApplicationSpaces.displays()?.first(where: { $0.id == displayID })?.currentSpace == spaceID
        let missionControlClosed = addDesktopButton(displayNumber: displayNumber) == nil
        if isCurrent && missionControlClosed {
            completion(true)
        } else if attempts > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                waitForFocus(spaceID, displayNumber: displayNumber, displayID: displayID,
                             attempts: attempts - 1, completion: completion)
            }
        } else {
            closeMissionControl()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { completion(false) }
        }
    }

    /// On macOS 26 Mission Control lives in Dock's AX tree. macOS 27 moved it
    /// to WindowManager, so probe both hosts and follow stable mc.* identifiers.
    private static func addDesktopButton(displayNumber: CGDirectDisplayID) -> AXUIElement? {
        missionControlElement(displayNumber: displayNumber, identifier: "mc.spaces.add")
    }

    private static func desktopButton(spaceID: UInt64,
                                      displayNumber: CGDirectDisplayID) -> AXUIElement? {
        guard let display = ApplicationSpaces.displays()?.first(where: { display in
            display.spaces.contains(spaceID) && screenNumber(for: display.id) == displayNumber
        }),
              let index = display.spaces.firstIndex(of: spaceID),
              let list = missionControlElement(displayNumber: displayNumber,
                                               identifier: "mc.spaces.list") else { return nil }
        let buttons = children(of: list)
        return buttons.indices.contains(index) ? buttons[index] : nil
    }

    private static func missionControlElement(displayNumber: CGDirectDisplayID,
                                              identifier target: String) -> AXUIElement? {
        let bundleIDs = ["com.apple.dock", "com.apple.WindowManager"]
        for bundleID in bundleIDs {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
                let root = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(root, 0.25)
                guard let missionControl = descendant(of: root, identifier: "mc"),
                      let display = displayGroup(of: missionControl, displayNumber: displayNumber),
                      let element = descendant(of: display, identifier: target) else { continue }
                return element
            }
        }
        return nil
    }

    private static func screenNumber(for displayID: String) -> CGDirectDisplayID? {
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue(),
                  CFUUIDCreateString(nil, uuid) as String == displayID else { continue }
            return number.uint32Value
        }
        return nil
    }

    private static func displayGroup(of root: AXUIElement,
                                     displayNumber: CGDirectDisplayID) -> AXUIElement? {
        var queue = children(of: root)
        var index = 0
        while index < queue.count, index < 400 {
            let element = queue[index]
            if identifier(of: element) == "mc.display", displayID(of: element) == displayNumber {
                return element
            }
            queue.append(contentsOf: children(of: element))
            index += 1
        }
        return nil
    }

    private static func descendant(of root: AXUIElement, identifier target: String) -> AXUIElement? {
        var queue = children(of: root)
        var index = 0
        while index < queue.count, index < 400 {
            let element = queue[index]
            if identifier(of: element) == target { return element }
            queue.append(contentsOf: children(of: element))
            index += 1
        }
        return nil
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &raw) == .success else {
            return []
        }
        return raw as? [AXUIElement] ?? []
    }

    private static func identifier(of element: AXUIElement) -> String? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &raw) == .success else {
            return nil
        }
        return raw as? String
    }

    private static func displayID(of element: AXUIElement) -> CGDirectDisplayID? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXDisplayID" as CFString, &raw) == .success else {
            return nil
        }
        return (raw as? NSNumber)?.uint32Value
    }

    private static func closeMissionControl() {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: KeyCode.escape, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: KeyCode.escape, keyDown: false) else { return }
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }
}
