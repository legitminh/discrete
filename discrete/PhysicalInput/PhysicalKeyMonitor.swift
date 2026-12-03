import AppKit
import CoreGraphics
import Foundation
import IOKit.hid

/// Watches the raw HID input-report stream for down/up transitions of a
/// single key (identified by USB HID usage page/usage) and reports them as
/// `PhysicalKeyEvent`s.
///
/// This deliberately uses `IOHIDManager` rather than `CGEventTap`: macOS
/// debounces the Caps Lock key above the raw HID layer, to stop an
/// accidental bump from toggling it — a hold survives that filter and
/// reaches a `CGEventTap`, but a genuine quick tap is swallowed before any
/// `CGEvent` is ever generated, so it's invisible no matter what event
/// types a `CGEventTap` listens for. Reading raw HID input reports observes
/// every physical press/release below that debounce, so both register.
final class PhysicalKeyMonitor {
    private let usagePage: Int
    private let usage: Int
    private var manager: IOHIDManager?
    private var wakeObserver: NSObjectProtocol?
    private var pendingRecovery: DispatchWorkItem?
    private var isRunning = false
    private var isClosingManager = false

    var onEvent: ((PhysicalKeyEvent) -> Void)?
    /// A transport rebuild invalidates any unmatched key-down held by the
    /// signal layer and any activation buffer armed by it.
    var onReset: (() -> Void)?

    init(usagePage: Int, usage: Int) {
        self.usagePage = usagePage
        self.usage = usage
    }

    deinit {
        stop()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Let the HID stack finish restoring devices before reopening.
            self?.scheduleRecovery(reason: "system wake", after: 0.5)
        }
        openManager()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        pendingRecovery?.cancel()
        pendingRecovery = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        closeManager()
    }

    private func openManager() {
        guard isRunning, manager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager

        let matching: [String: Any] = [
            kIOHIDDeviceUsagePageKey as String: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey as String: kHIDUsage_GD_Keyboard
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)

        IOHIDManagerRegisterInputValueCallback(manager, { context, _, _, value in
            guard let context else { return }
            Unmanaged<PhysicalKeyMonitor>.fromOpaque(context).takeUnretainedValue().handle(value)
        }, Unmanaged.passUnretained(self).toOpaque())

        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<PhysicalKeyMonitor>.fromOpaque(context).takeUnretainedValue().deviceMatched(device)
        }, Unmanaged.passUnretained(self).toOpaque())

        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<PhysicalKeyMonitor>.fromOpaque(context).takeUnretainedValue().deviceRemoved(device)
        }, Unmanaged.passUnretained(self).toOpaque())

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)

        let status = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if status == kIOReturnSuccess {
            print("✅ Physical key monitor listening for HID usage page \(usagePage) usage \(usage)")
        } else {
            print("❌ Failed to open HID manager (status \(status)) — check System Settings > Privacy & Security > Input Monitoring")
            closeManager()
        }
    }

    private func closeManager() {
        guard let manager else { return }
        isClosingManager = true
        IOHIDManagerRegisterInputValueCallback(manager, nil, nil)
        IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        self.manager = nil
        isClosingManager = false
    }

    private func deviceMatched(_ device: IOHIDDevice) {
        let name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "keyboard"
        print("⌨️ Physical key monitor attached to \(name)")
    }

    private func deviceRemoved(_ device: IOHIDDevice) {
        guard !isClosingManager else { return }
        let name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "keyboard"
        scheduleRecovery(reason: "\(name) disconnected", after: 0.25)
    }

    private func scheduleRecovery(reason: String, after delay: TimeInterval) {
        guard isRunning else { return }
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.scheduleRecovery(reason: reason, after: delay) }
            return
        }
        pendingRecovery?.cancel()
        let recovery = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            self.pendingRecovery = nil
            print("♻️ Rebuilding physical key monitor after \(reason)")
            self.onReset?()
            self.closeManager()
            self.openManager()
        }
        pendingRecovery = recovery
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: recovery)
    }

    private func handle(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        guard IOHIDElementGetUsagePage(element) == usagePage,
              IOHIDElementGetUsage(element) == usage else { return }

        let phase: PhysicalKeyEvent.Phase = IOHIDValueGetIntegerValue(value) != 0 ? .down : .up
        let timestamp = ProcessInfo.processInfo.systemUptime
        let physicalEvent = PhysicalKeyEvent(keyCode: CGKeyCode(usage), phase: phase, timestamp: timestamp)

        print("⌨️ Physical \(phase) — HID usage \(usage) at \(timestamp)")

        // This manager runs on main. Deliver immediately there: deferring the
        // CapsLock-down callback can let the next key reach the event tap before
        // activation buffering is armed. Preserve main delivery for other uses.
        if Thread.isMainThread {
            onEvent?(physicalEvent)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.onEvent?(physicalEvent)
            }
        }
    }
}
