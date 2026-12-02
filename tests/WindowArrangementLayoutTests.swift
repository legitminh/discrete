import CoreGraphics
import Foundation

@main struct WindowArrangementLayoutTests {
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }

    static func main() {
        let screen = CGRect(x: 100, y: 50, width: 1200, height: 800)

        let vertical = WindowArrangementLayout.verticalSplit.frames(in: screen)
        expect(vertical == [CGRect(x: 100, y: 50, width: 600, height: 800),
                            CGRect(x: 700, y: 50, width: 600, height: 800)],
               "Vertical split must assign left, then right")

        let horizontal = WindowArrangementLayout.horizontalSplit.frames(in: screen)
        expect(horizontal == [CGRect(x: 100, y: 450, width: 1200, height: 400),
                              CGRect(x: 100, y: 50, width: 1200, height: 400)],
               "Horizontal split must assign top, then bottom")

        let four = WindowArrangementLayout.fourSplit.frames(in: screen)
        expect(four == [CGRect(x: 100, y: 450, width: 600, height: 400),
                        CGRect(x: 700, y: 450, width: 600, height: 400),
                        CGRect(x: 100, y: 50, width: 600, height: 400),
                        CGRect(x: 700, y: 50, width: 600, height: 400)],
               "Four split must use text-stream order")

        let right = WindowArrangementLayout.threeSplitRight.frames(in: screen)
        expect(right[0] == CGRect(x: 700, y: 50, width: 600, height: 800),
               "Three split right must assign the most recent window to the large right division")
        expect(right[1].minY > right[2].minY, "Equal left divisions must be top-to-bottom")

        let left = WindowArrangementLayout.threeSplitLeft.frames(in: screen)
        expect(left[0] == CGRect(x: 100, y: 50, width: 600, height: 800),
               "Three split left must assign the most recent window to the large left division")
        expect(left[1].minY > left[2].minY, "Equal right divisions must be top-to-bottom")

        expect(WindowArrangementLayout.allCases.map(\.windowCount) == [2, 2, 4, 3, 3],
               "Every layout must request its exact split count")
        print("Window arrangements: counts, geometry, largest-first assignment, and text-stream order passed")
    }
}
