import AppKit
import ApplicationServices
import ObjectiveC

/// A small, optional bridge to WindowServer's Spaces information and movement.
/// macOS has no public API for moving another app's window between Spaces.
/// Symbols and Objective-C selectors are checked at runtime, and a move only
/// succeeds once WindowServer confirms the destination. Native full-screen
/// destinations are deliberately excluded; those windows require leaving full
/// screen before they can be moved. No SIP changes or helper process are needed.
///
/// The bridged operation follows DockDoor's PrivateApis.swift implementation:
/// https://github.com/ejbills/DockDoor/blob/main/DockDoor/Utilities/PrivateApis.swift
/// Read-side signatures and Space dictionaries follow yabai's misc/extern.h
/// and display.c: https://github.com/asmvik/yabai/tree/master/src
enum ApplicationSpaces {
    struct Display {
        let id: String
        let currentSpace: UInt64
        /// Mission Control order, including native full-screen Spaces.
        let spaces: [UInt64]
        /// Native fullscreen Spaces, including those whose AX windows are
        /// omitted by the app while their Space is inactive.
        let fullscreenSpaces: Set<UInt64>
        /// Actual document windows, excluding fullscreen toolbar/compositor
        /// surfaces which can also have layer zero and Space membership.
        let fullscreenWindowIDs: Set<CGWindowID>
    }

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopyDisplays = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopyWindowSpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias GetWindowID = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> Int32
    private typealias CreateAXElement = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    private typealias GetProcessSerialNumber = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32
    private typealias SetFrontProcess = @convention(c) (UnsafeMutableRawPointer, CGWindowID, UInt32) -> Int32
    private typealias PostProcessEvent = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt8>) -> Int32

    // Keep framework handles open for the lifetime of any resolved pointers.
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    nonisolated(unsafe) private static let accessibility = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
    private static let mainConnection: MainConnection? = symbol(["SLSMainConnectionID", "CGSMainConnectionID"], from: skyLight)
    private static let copyDisplays: CopyDisplays? = symbol(["SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces"], from: skyLight)
    private static let copyWindowSpaces: CopyWindowSpaces? = symbol(["SLSCopySpacesForWindows", "CGSCopySpacesForWindows"], from: skyLight)
    nonisolated private static let getWindowID: GetWindowID? = symbol(["_AXUIElementGetWindow"], from: accessibility)
    private static let createAXElement: CreateAXElement? = symbol(["_AXUIElementCreateWithRemoteToken"], from: accessibility)
    private static let getProcessSerialNumber: GetProcessSerialNumber? = symbol(["GetProcessForPID"], from: accessibility)
    private static let setFrontProcess: SetFrontProcess? = symbol(["_SLPSSetFrontProcessWithOptions"], from: skyLight)
    private static let postProcessEvent: PostProcessEvent? = symbol(["SLPSPostEventRecordTo"], from: skyLight)
    private static var recoveredAccessibilityWindows: [pid_t: [CGWindowID: AXUIElement]] = [:]

    static func displays() -> [Display]? {
        guard let raw = rawDisplays() else { return nil }
        let result = raw.compactMap { display -> Display? in
            guard let id = display["Display Identifier"] as? String,
                  let current = display["Current Space"] as? [String: Any],
                  let currentID = spaceID(current),
                  let spaces = display["Spaces"] as? [[String: Any]] else { return nil }
            let fullscreenSpaces = spaces.filter { ($0["type"] as? NSNumber)?.intValue == 4 }
            let fullscreenWindows = fullscreenSpaces.flatMap { space -> [CGWindowID] in
                let tiles = (space["TileLayoutManager"] as? [String: Any])?["TileSpaces"] as? [[String: Any]] ?? []
                return ([space] + tiles).compactMap {
                    ($0["fs_wid"] as? NSNumber ?? $0["TileWindowID"] as? NSNumber)?.uint32Value
                }.filter { $0 != 0 }
            }
            return Display(id: id, currentSpace: currentID, spaces: spaces.compactMap { spaceID($0) },
                           fullscreenSpaces: Set(fullscreenSpaces.compactMap { spaceID($0) }),
                           fullscreenWindowIDs: Set(fullscreenWindows))
        }
        return result.isEmpty ? nil : result
    }

    static func spaces(for windowID: CGWindowID) -> [UInt64]? {
        guard let mainConnection, let copyWindowSpaces,
              let copied = copyWindowSpaces(mainConnection(), 7, [NSNumber(value: windowID)] as CFArray) else { return nil }
        let array = copied.takeRetainedValue() as NSArray
        return array.compactMap { ($0 as? NSNumber)?.uint64Value }
    }

    nonisolated static func windowID(of window: AXUIElement) -> CGWindowID? {
        guard let getWindowID else { return nil }
        var id: CGWindowID = 0
        return getWindowID(window, &id) == AXError.success.rawValue && id != 0 ? id : nil
    }

    /// Some apps publish only their current-Space windows through AXWindows.
    /// Resolve known WindowServer IDs back to live AX window roots so inactive
    /// normal windows can still participate in focused-app cycling. The scan is
    /// bounded and cached; a CG surface is admitted only after AX confirms its
    /// standard-window or dialog subrole.
    static func recoverAccessibilityWindows(pid: pid_t, matching candidates: Set<CGWindowID>) -> [CGWindowID: AXUIElement] {
        guard !candidates.isEmpty, let createAXElement else { return [:] }
        recoveredAccessibilityWindows = recoveredAccessibilityWindows.filter {
            NSRunningApplication(processIdentifier: $0.key) != nil
        }
        var result: [CGWindowID: AXUIElement] = [:]
        for (id, element) in recoveredAccessibilityWindows[pid] ?? [:]
            where candidates.contains(id) && isActivationWindow(element, id: id) {
            result[id] = element
        }
        var remaining = candidates.subtracting(result.keys)
        guard !remaining.isEmpty,
              let token = CFDataCreateMutable(kCFAllocatorDefault, 20) else { return result }
        CFDataSetLength(token, 20)
        guard let bytes = CFDataGetMutableBytePtr(token) else { return result }
        memset(bytes, 0, 20)
        var pidField = pid
        memcpy(bytes, &pidField, 4)
        var magic = Int32(0x636f636f) // "coco"
        memcpy(bytes.advanced(by: 8), &magic, 4)

        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        var elementID: UInt64 = 0
        while !remaining.isEmpty {
            if elementID.isMultiple(of: 64), ProcessInfo.processInfo.systemUptime >= deadline { break }
            memcpy(bytes.advanced(by: 12), &elementID, 8)
            if let element = createAXElement(token)?.takeRetainedValue(),
               let id = windowID(of: element), remaining.contains(id),
               isActivationWindow(element, id: id) {
                result[id] = element
                remaining.remove(id)
            }
            elementID += 1
        }
        recoveredAccessibilityWindows[pid, default: [:]].merge(result) { _, recovered in recovered }
        return result
    }

    private static func isActivationWindow(_ element: AXUIElement, id: CGWindowID) -> Bool {
        guard windowID(of: element) == id else { return false }
        AXUIElementSetMessagingTimeout(element, 0.05)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value) == .success,
              let subrole = value as? String else { return false }
        return subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole
    }

    /// Targets one window rather than letting application activation choose its
    /// most recent window. This does not switch desktops: callers must use
    /// switchToSpace first for an inactive Space. The return value only means
    /// the focus request was accepted.
    ///
    /// Event layout and user-generated mode follow yabai's
    /// window_manager_focus_window_with_raise / window_manager_make_key_window:
    /// https://github.com/asmvik/yabai/blob/master/src/window_manager.c
    static func focus(windowID: CGWindowID, pid: pid_t) -> Bool {
        guard let getProcessSerialNumber, let setFrontProcess, let postProcessEvent else { return false }
        // ProcessSerialNumber is a pair of UInt32s. Raw storage keeps the
        // obsolete Carbon type out of the rest of the application.
        var serialNumber = [UInt32](repeating: 0, count: 2)
        return serialNumber.withUnsafeMutableBytes { serial in
            guard let address = serial.baseAddress,
                  getProcessSerialNumber(pid, address) == 0,
                  setFrontProcess(address, windowID, 0x200) == 0 else { return false }
            var event = [UInt8](repeating: 0, count: 0xf8)
            event[0x04] = 0xf8
            event[0x3a] = 0x10
            for index in 0x20..<0x30 { event[index] = 0xff }
            withUnsafeBytes(of: windowID) { bytes in
                for index in bytes.indices { event[0x3c + index] = bytes[index] }
            }
            event[0x08] = 0x01
            let first = event.withUnsafeMutableBufferPointer { postProcessEvent(address, $0.baseAddress!) }
            event[0x08] = 0x02
            let second = event.withUnsafeMutableBufferPointer { postProcessEvent(address, $0.baseAddress!) }
            return first == 0 && second == 0
        }
    }

    /// Let Dock perform the complete native transition. Directly setting the
    /// active-Space pointer and hiding the origin bypasses fullscreen lifecycle
    /// bookkeeping and can leave subsequent native transitions snapping back.
    static func switchToSpace(_ target: UInt64, onDisplay displayID: String,
                              isCurrent: @escaping () -> Bool = { true },
                              completion: @escaping (Bool) -> Void) {
        NativeSpaceSwitcher.switchToSpace(target, onDisplay: displayID, isCurrent: isCurrent, completion: completion)
    }

    /// Completion runs on the main queue. An accepted operation is asynchronous;
    /// membership is checked for up to one second before reporting success.
    static func move(windowID: CGWindowID, toSpace destination: UInt64, completion: @escaping (Bool) -> Void) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { move(windowID: windowID, toSpace: destination, completion: completion) }
            return
        }
        guard isUserSpace(destination) else {
            completion(false)
            return
        }
        if spaces(for: windowID)?.contains(destination) == true {
            completion(true)
            return
        }
        guard skyLight != nil,
              let operationClass = NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation") else {
            completion(false)
            return
        }
        let initialize = NSSelectorFromString("initWithWindows:spaceID:")
        let perform = NSSelectorFromString("performWithWMBridgeDelegate")
        guard let allocated = (operationClass as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              allocated.responds(to: initialize) else {
            completion(false)
            return
        }
        typealias Initialize = @convention(c) (AnyObject, Selector, NSArray, UInt64) -> Unmanaged<AnyObject>?
        let initializer = unsafeBitCast(allocated.method(for: initialize), to: Initialize.self)
        guard let operation = initializer(allocated, initialize, [NSNumber(value: windowID)] as NSArray, destination)?.takeRetainedValue(),
              operation.responds(to: perform) else {
            completion(false)
            return
        }
        typealias Perform = @convention(c) (AnyObject, Selector) -> Void
        let execute = unsafeBitCast(operation.method(for: perform), to: Perform.self)
        execute(operation, perform)
        verifyMove(windowID: windowID, destination: destination, attempts: 20, completion: completion)
    }

    private static func verifyMove(windowID: CGWindowID, destination: UInt64, attempts: Int, completion: @escaping (Bool) -> Void) {
        if spaces(for: windowID)?.contains(destination) == true {
            completion(true)
        } else if attempts > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                verifyMove(windowID: windowID, destination: destination, attempts: attempts - 1, completion: completion)
            }
        } else {
            completion(false)
        }
    }

    private static func isUserSpace(_ id: UInt64) -> Bool {
        guard let displays = rawDisplays() else { return false }
        return displays.contains { display in
            (display["Spaces"] as? [[String: Any]] ?? []).contains {
                spaceID($0) == id && ($0["type"] as? NSNumber)?.intValue == 0
            }
        }
    }

    private static func rawDisplays() -> [[String: Any]]? {
        guard let mainConnection, let copyDisplays,
              let copied = copyDisplays(mainConnection()) else { return nil }
        return copied.takeRetainedValue() as? [[String: Any]]
    }

    private static func spaceID(_ dictionary: [String: Any]) -> UInt64? {
        (dictionary["id64"] as? NSNumber)?.uint64Value
            ?? (dictionary["ManagedSpaceID"] as? NSNumber)?.uint64Value
    }

    nonisolated private static func symbol<T>(_ names: [String], from handle: UnsafeMutableRawPointer?) -> T? {
        guard let handle else { return nil }
        for name in names {
            if let address = dlsym(handle, name) { return unsafeBitCast(address, to: T.self) }
        }
        return nil
    }
}
