import CoreGraphics
import Foundation

/// Listens for a "click" of the Caps Lock key — a tap, not a hold — by
/// wiring a `PhysicalKeyMonitor` for that key into a `DiscreteSignalGenerator`
/// and surfacing only the `.tap` signal as `onClick`. Callers never see
/// key codes. Press start/hold callbacks let the coordinator prepare or cancel
/// the short activation buffer before a click has been classified.
final class CapsLockClickListener {
    private let physicalInput: PhysicalKeyMonitor
    private let signalGenerator: DiscreteSignalGenerator

    var onClick: (() -> Void)?
    /// Includes the Caps Lock state that existed before this press. Reading
    /// it here, at raw-HID key-down, distinguishes a request to turn Caps
    /// Lock off from a request to activate Discrete.
    var onPressBegan: ((TimeInterval, Bool) -> Void)?
    var onHold: (() -> Void)?

    init(settings: UserSettings) {
        physicalInput = PhysicalKeyMonitor(usagePage: HIDUsage.keyboardOrKeypadPage, usage: HIDUsage.capsLock)
        signalGenerator = DiscreteSignalGenerator(settings: settings)

        physicalInput.onEvent = { [weak self] event in
            if event.phase == .down {
                let wasCapsLockOn = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
                self?.onPressBegan?(event.timestamp, wasCapsLockOn)
            }
            self?.signalGenerator.ingest(event)
        }
        physicalInput.onReset = { [weak self] in
            self?.signalGenerator.reset()
            self?.onHold?()
        }
        signalGenerator.onSignal = { [weak self] signal in
            guard signal == .tap else { self?.onHold?(); return }
            print("🖱️ Caps Lock click detected — notifying listener")
            self?.onClick?()
        }
    }

    func start() {
        physicalInput.start()
    }

    func stop() {
        physicalInput.stop()
    }
}
