import Foundation
import CoreGraphics

/// Run without launching apps or changing the user's desktops:
/// swiftc discrete/Builtins/ApplicationOpenPolicy.swift discrete/Builtins/ApplicationWindowSnapshot.swift tests/ApplicationOpenPolicyTests.swift -o /tmp/discrete-open-policy-tests
/// /tmp/discrete-open-policy-tests
@main
struct ApplicationOpenPolicyTests {
    typealias Window = ApplicationOpenPolicy.Window

    static func main() {
        // Desktop indices 0, 1, 5 have arbitrary WindowServer IDs, deliberately
        // not numerically sorted. Window IDs deliberately differ from z-order.
        let spaces: [UInt64] = [90, 40, 80, 30, 60, 10]
        func choose(_ windows: [Window], current: UInt64 = 40, monitors: Int = 1,
                    ordered: [UInt64] = spaces) -> ApplicationOpenPolicy.Action {
            ApplicationOpenPolicy.choose(windows: windows, display: "left", currentSpace: current,
                                         orderedSpaces: ordered, monitorCount: monitors)
        }
        func window(_ id: UInt32, _ space: UInt64, display: String = "left", shown: Bool = false,
                    fullscreen: Bool = false) -> Window {
            Window(id: id, spaces: [space], display: display, isDisplayed: shown, isFullscreen: fullscreen)
        }
        let projects = [window(300, 90), window(100, 40, shown: true), window(200, 10)]
        assert(choose(projects) == .focus(200), "Desktop 1 must advance to desktop 5")
        let afterFirstOpen = [window(300, 90), window(100, 40), window(200, 10, shown: true)]
        assert(choose(afterFirstOpen, current: 10) == .focus(300), "Desktop 5 must wrap to desktop 0")
        assert(choose([window(100, 40, shown: true)]) == .focus(100), "One local window stays put")
        assert(choose([window(100, 40, shown: true), window(101, 40, shown: true)]) == .focus(100),
               "Two windows on one Space must not create an extra desktop stop")
        let pinned = Window(id: 500, spaces: spaces, display: "left", isDisplayed: true)
        assert(choose([pinned, window(200, 10)]) == .focus(200), "An all-desktops window must not block cycling")
        assert(choose([pinned]) == .focus(500), "All-desktops window must not create artificial stops")
        assert(choose([window(300, 90)], current: 40) == .focus(300), "One monitor activates an existing Space")
        assert(choose([window(300, 90, display: "right", shown: true), window(200, 10)], monitors: 2) == .bring(200),
               "Prefer a hidden-Space window over one displayed on another monitor")
        assert(choose([window(300, 90, display: "right", shown: true), window(200, 10, display: "right", shown: true)],
                      monitors: 2) == .bring(300), "If all windows are displayed, bring the first")
        assert(choose([window(300, 90, display: "right", shown: true), window(100, 40)], monitors: 2) == .bring(100),
               "A minimized or hidden current-Space window should be restored locally")
        assert(choose([window(100, 40, shown: true), window(200, 10, display: "right")], monitors: 2) == .focus(100),
               "Cycling a local desktop must leave the other monitor's desktops alone")
        assert(choose([], monitors: 2) == .launch, "No app windows should launch/reopen the app")
        assert(choose([window(100, 40, shown: true), window(200, 10)], ordered: [40, 10]) == .focus(200),
               "Native fullscreen Spaces participate in the supplied desktop order")
        // Regression: the actual .optionAll response on macOS 27 has no
        // kCGWindowIsOnscreen key, even for the current Chrome window.
        let records: [[String: Any]] = [
            [kCGWindowNumber as String: NSNumber(value: 100)],
            [kCGWindowNumber as String: NSNumber(value: 200)]
        ]
        let snapshot = ApplicationWindowSnapshot(allWindows: records, onScreenWindows: [records[0]])!
        assert(snapshot.onScreenIDs.contains(100), "Missing all-windows visibility flags must not hide a displayed window")
        assert(!snapshot.onScreenIDs.contains(200), "An inactive-Space window must stay undisplayed")
        assert(ApplicationWindowSnapshot(allWindows: records, onScreenWindows: nil) == nil,
               "Failed metadata queries must fall back, not report every app window as hidden")
        let recoveryRecords: [[String: Any]] = [
            [kCGWindowNumber as String: NSNumber(value: 300), kCGWindowOwnerPID as String: NSNumber(value: 42),
             kCGWindowLayer as String: NSNumber(value: 0), kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 900, "Height": 700]],
            [kCGWindowNumber as String: NSNumber(value: 301), kCGWindowOwnerPID as String: NSNumber(value: 42),
             kCGWindowLayer as String: NSNumber(value: 0), kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 900, "Height": 700]],
            [kCGWindowNumber as String: NSNumber(value: 302), kCGWindowOwnerPID as String: NSNumber(value: 42),
             kCGWindowLayer as String: NSNumber(value: 0), kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 80, "Height": 80]]
        ]
        let recoverySnapshot = ApplicationWindowSnapshot(allWindows: recoveryRecords, onScreenWindows: [])!
        let memberships: [UInt32: [UInt64]] = [300: [90], 301: [40], 302: [90]]
        assert(recoverySnapshot.inactiveNormalCandidateIDs(pid: 42, fullscreenSpaces: [40]) { memberships[$0] } == [300],
               "Only substantial normal-Space surfaces should enter remote Accessibility recovery")
        let sharedDesktop = [window(100, 40, shown: true), window(200, 40, shown: true)]
        assert(ApplicationOpenPolicy.choose(windows: sharedDesktop, display: "left", currentSpace: 40,
                                            orderedSpaces: spaces, monitorCount: 1, focusedWindowID: 100) == .focus(200),
               "Without another app desktop, opening should switch focus to the next window on this desktop")
        assert(ApplicationOpenPolicy.choose(windows: sharedDesktop, display: "left", currentSpace: 40,
                                            orderedSpaces: spaces, monitorCount: 1, focusedWindowID: 200) == .focus(100),
               "Window focus on the same desktop must wrap back to the first")
        let mixedDesktops = sharedDesktop + [window(300, 10)]
        assert(ApplicationOpenPolicy.choose(windows: mixedDesktops, display: "left", currentSpace: 40,
                                            orderedSpaces: spaces, monitorCount: 1, focusedWindowID: 100) == .focus(200),
               "Sharing a Space changes window focus even when another app desktop exists")
        assert(ApplicationOpenPolicy.choose(windows: mixedDesktops, display: "left", currentSpace: 40,
                                            orderedSpaces: spaces, monitorCount: 1, focusedWindowID: 200) == .focus(300),
               "After the final window on this Space, advance to the next app Space")
        let fullscreenAndNormal = [window(100, 40, shown: true, fullscreen: true),
                                   window(200, 10, fullscreen: true),
                                   window(300, 90, display: "right")]
        assert(ApplicationOpenPolicy.choose(windows: fullscreenAndNormal, display: "left", currentSpace: 10,
                                            orderedSpaces: spaces, monitorCount: 2, focusedWindowID: 200) == .focus(300),
               "A focused fullscreen window must advance to the next normal app window, even on another monitor")
        assert(ApplicationOpenPolicy.choose(windows: fullscreenAndNormal, display: "right", currentSpace: 90,
                                            orderedSpaces: spaces, monitorCount: 2, focusedWindowID: 300) == .focus(100),
               "The focused app window cycle must wrap across normal and fullscreen windows")
        // Dual-monitor activation must never tear down a fullscreen Space,
        // whether that window is currently visible or on an inactive Space.
        assert(choose([window(300, 90, fullscreen: true)], monitors: 2) == .focus(300),
               "An inactive fullscreen window on the pointer monitor must retain its Space")
        assert(choose([window(300, 90, display: "right", fullscreen: true)], monitors: 2) == .focus(300),
               "An inactive fullscreen window on another monitor must be focused in place")
        assert(choose([window(300, 90, display: "right", shown: true, fullscreen: true)], monitors: 2) == .focus(300),
               "A visible fullscreen window on another monitor must stay there")
        assert(choose([window(300, 90, display: "right", shown: true, fullscreen: true), window(200, 10)],
                      monitors: 2) == .bring(200), "An undisplayed normal window still takes priority")
        assert(choose([window(300, 90, display: "right", shown: true), window(200, 10, fullscreen: true)],
                      monitors: 2) == .focus(200), "An undisplayed fullscreen selection is focused, never moved")
        assert(choose([window(100, 40, shown: true, fullscreen: true), window(200, 10, fullscreen: true)],
                      monitors: 2) == .focus(200), "Fullscreen windows still cycle in local desktop order")
        assert(choose([window(100, 40, shown: true, fullscreen: true)], monitors: 2) == .focus(100),
               "An already displayed local fullscreen window stays fullscreen")
        assert(choose([window(300, 90, fullscreen: true)]) == .focus(300),
               "Single-monitor fullscreen activation continues to focus in place")
        // Mail's inactive fullscreen window can be missing from AXWindows.
        // Its retained Junk Mail panel is on an unrelated monitor's desktop;
        // choosing it first used to navigate that monitor before opening Mail.
        func record(_ id: UInt32, pid: Int32 = 8831, layer: Int = 0) -> [String: Any] {
            [kCGWindowNumber as String: NSNumber(value: id),
             kCGWindowOwnerPID as String: NSNumber(value: pid),
             kCGWindowLayer as String: NSNumber(value: layer)]
        }
        let mailSnapshot = ApplicationWindowSnapshot(allWindows: [
            record(26640), // retained panel on monitor desktop 3
            record(542),   // fullscreen document on laptop desktop 245
            record(9157),  // fullscreen toolbar sharing desktop 245
            record(900, pid: 2316), // another app's fullscreen window
            record(901, layer: 3)
        ], onScreenWindows: [])!
        let mailWindows = [window(26640, 3), window(542, 245, display: "right", fullscreen: true),
                           window(9157, 245, display: "right", fullscreen: true)]
        let fullscreenIDs: Set<UInt32> = [542, 900, 901]
        let omittedAX = mailSnapshot.activationWindowIDs(pid: 8831, accessibilityDocuments: [],
                                                        fullscreenWindowIDs: fullscreenIDs)
        assert(omittedAX == [542], "Dock's actual fullscreen document survives omitted AX; panels, toolbars and other apps do not")
        assert(choose(mailWindows.filter { omittedAX.contains($0.id) }, current: 680, monitors: 2,
                      ordered: [3, 770, 680, 22]) == .focus(542),
               "Opening Mail must focus its laptop Space without visiting the monitor's retained panel")
        let recoveredAX = mailSnapshot.activationWindowIDs(pid: 8831, accessibilityDocuments: [542],
                                                          fullscreenWindowIDs: fullscreenIDs)
        assert(recoveredAX == omittedAX, "Recovering AXMainWindow must neither duplicate it nor admit retained panels")
        let realNormalWindow = mailSnapshot.activationWindowIDs(pid: 8831, accessibilityDocuments: [26640, 542],
                                                               fullscreenWindowIDs: fullscreenIDs)
        assert(realNormalWindow == [26640, 542], "An AX-confirmed normal window remains eligible, including hidden/minimized windows")
        assert(choose(mailWindows.filter { realNormalWindow.contains($0.id) }, current: 680, monitors: 2,
                      ordered: [3, 770, 680, 22]) == .bring(26640),
               "Confirmed normal windows retain the existing summon policy")
        print("Application opening policy and window metadata: 36 scenarios passed")
    }
}
