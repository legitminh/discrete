import Foundation

/// Pure selection policy for an arrangement's exclusive destination. Native
/// fullscreen Spaces are removed by the caller; the first empty desktop in
/// Mission Control order is reused.
enum WindowArrangementSpacePolicy {
    struct Window: Equatable {
        let spaces: Set<UInt64>
        let isMinimized: Bool
    }

    static func occupiedSpaces(windows: [Window]) -> Set<UInt64> {
        windows.reduce(into: Set<UInt64>()) { occupied, window in
            if !window.isMinimized { occupied.formUnion(window.spaces) }
        }
    }

    static func emptySpace(normalSpaces: [UInt64], occupiedSpaces: Set<UInt64>) -> UInt64? {
        normalSpaces.first { !occupiedSpaces.contains($0) }
    }
}
