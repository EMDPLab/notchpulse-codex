import XCTest
import PulseMonitor

final class NotchHaloTests: XCTestCase {
    private func outline() throws -> NotchOutline {
        let left = CGRect(x: 0, y: 950, width: 672, height: 32)
        let right = CGRect(x: 840, y: 950, width: 672, height: 32)
        let sides = try [Placement.left, .right].map { side in
            try XCTUnwrap(NotchLayout(grid: BarLayout(count: 3, pixels: 10), side: side,
                                      left: left, right: right)).outline
        }
        return try XCTUnwrap(NotchOutline(combining: sides))
    }

    func testOnlyQuestionsAndErrorsLightTheRim() {
        XCTAssertEqual(Signal.allCases.filter(\.isRedAlert), [.waiting, .error])
    }

    func testSpillFitsBelowTheDisplayEdge() throws {
        let notch = try outline()
        XCTAssertEqual(notch.haloFrame.maxY, notch.frame.maxY)
        XCTAssertEqual(notch.haloFrame.midX, notch.frame.midX)
        XCTAssertLessThan(notch.haloFrame.minY, notch.frame.minY)
        XCTAssertLessThan(notch.haloFrame.minX, notch.frame.minX)
        XCTAssertGreaterThan(notch.haloFrame.maxX, notch.frame.maxX)
    }

    func testHaloLightsBothSidesAndBottomButLeavesCameraAndOuterEdgesClear() throws {
        let notch = try outline()
        for scale in [1, 2] {
            let image = try XCTUnwrap(notch.redHalo(scale: CGFloat(scale)))
            XCTAssertEqual(image.width, Int(notch.haloFrame.width) * scale)
            XCTAssertEqual(image.height, Int(notch.haloFrame.height) * scale)
            let data = try XCTUnwrap(image.dataProvider?.data) as Data
            let middle = image.width / 2
            let bottom = Int(notch.frame.height) * scale
            func alpha(_ x: Int, _ y: Int) -> UInt8 {
                data[y * image.bytesPerRow + 4 * x + 3]
            }
            XCTAssertEqual(alpha(middle, 0), 0)
            XCTAssertEqual(alpha(middle, bottom / 2), 0)
            XCTAssertGreaterThan(alpha(middle, bottom), 235)
            XCTAssertGreaterThan(alpha(middle, bottom + 5 * scale), 25)
            XCTAssertLessThan(alpha(middle, image.height - 1), 5)
            for edge in [0, image.width - 1] {
                XCTAssertLessThan(alpha(edge, bottom / 2), 5)
                let side = (0..<middle).map { alpha(abs(edge - $0), bottom / 2) }
                XCTAssertGreaterThan(side.max() ?? 0, 235)
            }
        }
    }
}
