import CoreGraphics

/// The five fixed arrangements exposed by the builtin toolkit. Rectangles are
/// returned in assignment order: largest divisions first, then text-stream
/// order (top-to-bottom, left-to-right) when divisions have the same size.
enum WindowArrangementLayout: String, CaseIterable {
    case verticalSplit
    case horizontalSplit
    case fourSplit
    case threeSplitRight
    case threeSplitLeft

    var windowCount: Int {
        switch self {
        case .verticalSplit, .horizontalSplit: return 2
        case .fourSplit: return 4
        case .threeSplitRight, .threeSplitLeft: return 3
        }
    }

    var name: String {
        switch self {
        case .verticalSplit: return "vertical split"
        case .horizontalSplit: return "horizontal split"
        case .fourSplit: return "4 split"
        case .threeSplitRight: return "3 split right"
        case .threeSplitLeft: return "3 split left"
        }
    }

    /// Unit rectangles use AppKit coordinates (origin at bottom-left). The
    /// array order is also the order in which focused windows are assigned.
    var unitFrames: [CGRect] {
        switch self {
        case .verticalSplit:
            return [CGRect(x: 0, y: 0, width: 0.5, height: 1),
                    CGRect(x: 0.5, y: 0, width: 0.5, height: 1)]
        case .horizontalSplit:
            return [CGRect(x: 0, y: 0.5, width: 1, height: 0.5),
                    CGRect(x: 0, y: 0, width: 1, height: 0.5)]
        case .fourSplit:
            return [CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5),
                    CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
                    CGRect(x: 0, y: 0, width: 0.5, height: 0.5),
                    CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)]
        case .threeSplitRight:
            return [CGRect(x: 0.5, y: 0, width: 0.5, height: 1),
                    CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5),
                    CGRect(x: 0, y: 0, width: 0.5, height: 0.5)]
        case .threeSplitLeft:
            return [CGRect(x: 0, y: 0, width: 0.5, height: 1),
                    CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
                    CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)]
        }
    }

    func frames(in visibleFrame: CGRect) -> [CGRect] {
        unitFrames.map { unit in
            CGRect(x: visibleFrame.minX + unit.minX * visibleFrame.width,
                   y: visibleFrame.minY + unit.minY * visibleFrame.height,
                   width: unit.width * visibleFrame.width,
                   height: unit.height * visibleFrame.height)
        }
    }
}
