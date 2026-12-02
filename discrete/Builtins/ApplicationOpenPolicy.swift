import Foundation

/// Pure selection rules. Space order comes from Mission Control, never from
/// window z-order (which changes every time a window is activated).
enum ApplicationOpenPolicy {
    struct Window {
        let id: UInt32
        let spaces: [UInt64]
        let display: String?
        let isDisplayed: Bool
        var isFullscreen: Bool = false
    }

    enum Action: Equatable {
        case launch
        case focus(UInt32)
        case bring(UInt32)
    }

    /// `windows` is in desktop order, with stable window IDs breaking ties.
    static func choose(windows: [Window], display: String, currentSpace: UInt64,
                       orderedSpaces: [UInt64], monitorCount: Int, focusedWindowID: UInt32? = nil) -> Action {
        guard let first = windows.first else { return .launch }
        if let focusedWindowID, let focusedIndex = windows.firstIndex(where: { $0.id == focusedWindowID }) {
            // Once the app itself is focused, cycle its complete stable window
            // order. A normal window on another desktop or monitor is just as
            // eligible as a native-fullscreen window.
            return .focus(windows[(focusedIndex + 1) % windows.count].id)
        }
        let local = windows.filter { $0.display == display }
        let currentWindows = local.filter { $0.isDisplayed && $0.spaces.contains(currentSpace) }
        let current = currentWindows.first
        if let current {
            let start = orderedSpaces.firstIndex(of: currentSpace) ?? 0
            let following = Array(orderedSpaces.dropFirst(start + 1)) + Array(orderedSpaces.prefix(start))
            for space in following {
                // An all-desktops window is already present; it isn't a new stop.
                if let next = local.first(where: { $0.spaces.contains(space) && !$0.spaces.contains(currentSpace) }) {
                    return .focus(next.id)
                }
            }
            return .focus(current.id)
        }
        guard monitorCount > 1 else { return .focus(first.id) }
        let selected = windows.first { !$0.isDisplayed } ?? first
        // Activation must preserve a native fullscreen window's Space and
        // monitor. Only the explicit monitor-move builtin may relocate it.
        return selected.isFullscreen ? .focus(selected.id) : .bring(selected.id)
    }
}
