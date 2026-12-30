import XCTest
import SidePulseCore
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

    func testCompletionFlashesOnceAcrossGroupsAndIgnoresStartupAndClear() {
        let now = Date()
        func row(_ provider: String, _ mode: AgentMode, _ time: Date) -> AgentStatus {
            AgentStatus(provider: provider, agentID: provider, displayName: provider,
                        mode: mode, updatedAt: time, eventName: "DesktopTurn", sessionID: provider)
        }
        var pulse = CompletionPulse()
        func observe(_ rows: [AgentStatus], at time: Date) -> Bool {
            pulse.consume(SnapshotBuilder.build(statuses: rows, config: MonitorConfig(), now: time, sources: []))
        }
        let initial = row("codex", .completed, now)
        let running = row("codex-remote", .working, now)
        XCTAssertFalse(observe([initial, running], at: now))
        XCTAssertFalse(observe([running], at: now + 1))
        let done = row("codex-remote", .completed, now + 2)
        let other = row("codex", .working, now + 1)
        XCTAssertTrue(observe([other, done], at: now + 2))
        XCTAssertFalse(observe([done, other], at: now + 3))
        XCTAssertFalse(observe([row("codex-remote", .completed, now + 3), other], at: now + 4))
        let next = row("codex", .completed, now + 5)
        XCTAssertTrue(observe([next, done], at: now + 5))
        XCTAssertFalse(observe([], at: now + 6))
        XCTAssertFalse(observe([initial], at: now + 200))
        XCTAssertTrue(observe([row("codex-remote", .completed, now + 201)], at: now + 202))
    }

    func testGreenRimFollowsBothSidesAndBottomOfNotch() throws {
        let notch = try outline()
        let image = try XCTUnwrap(notch.completionHalo(scale: 2))
        let data = try XCTUnwrap(image.dataProvider?.data) as Data
        let y = Int(notch.frame.height * 2)
        let center = image.width / 2
        for (x, y) in [(center, y), (42, y / 2), (image.width - 42, y / 2)] {
            let pixel = y * image.bytesPerRow + x * 4
            XCTAssertGreaterThan(data[pixel + 1], data[pixel])
            XCTAssertGreaterThan(data[pixel + 1], data[pixel + 2])
            XCTAssertGreaterThan(data[pixel + 3], 220)
        }
        XCTAssertEqual(data[center * 4 + 3], 0)
        XCTAssertNil(notch.completionHalo(scale: 0))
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
