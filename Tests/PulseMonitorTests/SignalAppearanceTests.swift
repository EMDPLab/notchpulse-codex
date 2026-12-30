import XCTest
import PulseMonitor

final class SignalAppearanceTests: XCTestCase {
    private func luminance(_ signal: Signal) -> Double {
        func linear(_ channel: CGFloat) -> Double {
            let x = Double(channel)
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        let rgb = signal.sRGB
        return 0.2126 * linear(rgb.red) + 0.7152 * linear(rgb.green) + 0.0722 * linear(rgb.blue)
    }

    func testIdleIsNeutralVisibleOnBlackAndDarkerThanDone() {
        let idle = Signal.idle.sRGB
        XCTAssertEqual(idle.red, idle.green)
        XCTAssertEqual(idle.blue, idle.green)
        XCTAssertGreaterThan((luminance(.idle) + 0.05) / 0.05, 3)
        XCTAssertGreaterThan((luminance(.done) + 0.05) / (luminance(.idle) + 0.05), 4.25)
        XCTAssertGreaterThan(luminance(.done), luminance(.working))
        XCTAssertGreaterThan(Signal.done.sRGB.green, Signal.done.sRGB.blue)
        XCTAssertGreaterThan(Signal.working.sRGB.red, Signal.working.sRGB.green)
        XCTAssertGreaterThan(Signal.working.sRGB.green, Signal.waiting.sRGB.green)
    }

    func testDefaultIdleDashStaysAttachedAtBothNotchEdges() throws {
        let left = CGRect(x: 0, y: 950, width: 672, height: 32)
        let right = CGRect(x: 840, y: 950, width: 672, height: 32)
        for side in [Placement.left, .right] {
            let layout = try XCTUnwrap(NotchLayout(grid: BarLayout(count: 3, pixels: 10), side: side,
                                                   left: left, right: right))
            for slot in layout.bars {
                let dash = Signal.idle.barFrame(in: slot, scale: 2)
                XCTAssertEqual(dash.height * 2, 4)
                XCTAssertEqual(Signal.done.barFrame(in: slot, scale: 2).height * 2, 10)
                XCTAssertEqual(dash.minX, slot.minX)
                XCTAssertEqual(dash.maxX, slot.maxX)
                XCTAssertEqual(dash.midY, slot.midY)
            }
        }
    }

    func testOnlyIdleShrinksAndStaysPixelAligned() {
        for scale: CGFloat in [1, 2] {
            for direction in [DotDirection.vertical, .horizontal] {
                for pixels in [10, 14, 20] {
                    let grid = BarLayout(count: 6, pixels: pixels, direction: direction,
                                         heightPixels: Int(24 * scale), scale: scale, standardBar: true)
                    let bounds = CGRect(origin: .zero, size: grid.size)
                    for slot in grid.geometry(in: bounds).bars {
                        let dash = Signal.idle.barFrame(in: slot, scale: scale)
                        XCTAssertGreaterThanOrEqual(dash.height * scale, 1)
                        XCTAssertLessThan(dash.height, slot.height)
                        XCTAssertEqual(dash.minY * scale, (dash.minY * scale).rounded())
                        XCTAssertTrue(slot.contains(dash))
                        for signal in Signal.allCases where signal != .idle {
                            XCTAssertEqual(signal.barFrame(in: slot, scale: scale), slot)
                        }
                    }
                }
            }
        }
    }
}
