import Foundation

@main
struct SignalGeneratorTests {
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }

    static func event(_ phase: PhysicalKeyEvent.Phase, at timestamp: TimeInterval) -> PhysicalKeyEvent {
        PhysicalKeyEvent(keyCode: 57, phase: phase, timestamp: timestamp)
    }

    static func main() {
        let settings = UserSettings()
        settings.clickHoldThreshold = 0.25
        let generator = DiscreteSignalGenerator(settings: settings)
        var signals: [DiscreteSignal] = []
        generator.onSignal = { signals.append($0) }

        generator.ingest(event(.down, at: 1))
        generator.ingest(event(.up, at: 1.1))
        expect(signals == [.tap], "A short completed press must remain a tap")

        generator.ingest(event(.down, at: 2))
        generator.reset()
        generator.ingest(event(.up, at: 2.1))
        expect(signals == [.tap], "Recovery must discard a press interrupted by a transport rebuild")

        generator.ingest(event(.down, at: 3))
        generator.ingest(event(.up, at: 3.3))
        expect(signals == [.tap, .hold], "A fresh press after recovery must classify normally")

        print("Signal generator: tap, recovery reset, and post-recovery hold passed")
    }
}
