import Foundation

@main struct WindowArrangementSpacePolicyTests {
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }

    static func main() {
        let occupied = WindowArrangementSpacePolicy.occupiedSpaces(windows: [
            .init(spaces: [10], isMinimized: false),
            .init(spaces: [20], isMinimized: true),
            .init(spaces: [10, 30], isMinimized: false)
        ])
        expect(occupied == [10, 30],
               "Only non-minimized windows may make their desktops occupied")
        expect(WindowArrangementSpacePolicy.emptySpace(
            normalSpaces: [10, 20, 30], occupiedSpaces: occupied
        ) == 20, "The first empty normal desktop must be reused")
        expect(WindowArrangementSpacePolicy.emptySpace(
            normalSpaces: [10, 20], occupiedSpaces: [10, 20]
        ) == nil, "A new desktop is required when all normal desktops are occupied")
        expect(WindowArrangementSpacePolicy.emptySpace(
            normalSpaces: [], occupiedSpaces: []
        ) == nil, "No normal desktop requires creation")
        print("Exclusive arrangement desktops: empty-space selection passed")
    }
}
