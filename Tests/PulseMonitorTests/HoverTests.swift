import XCTest
import SidePulseCore
@testable import PulseMonitor

final class HoverTests: XCTestCase {
    private let now = Date()
    private func makeRow(_ id: String, _ mode: AgentMode, event: String = "test", tool: String? = nil) -> AgentStatus {
        AgentStatus(provider: "codex", agentID: "codex:session:" + id, displayName: "Codex",
                    mode: mode, updatedAt: now, eventName: event, sessionID: id, cwd: "/private/project",
                    toolName: tool, message: "private hook payload")
    }

    private func board(_ statuses: [AgentStatus], slots: Int = 0) -> DotBoard {
        var board = DotBoard()
        let snapshot = SnapshotBuilder.build(statuses: statuses, config: MonitorConfig(), now: now, sources: [])
        board.update(snapshot, requested: slots, pixels: 10, group: .local)
        return board
    }

    func testOnlyVisibleSessionsAndActualSlotNumbers() throws {
        var b = board([makeRow("a", .working), makeRow("b", .working)])
        let remaining = try XCTUnwrap(b.dots[1].sessions.first)
        let snapshot = SnapshotBuilder.build(statuses: [remaining], config: MonitorConfig(), now: now, sources: [])
        b.update(snapshot, requested: 0, pixels: 10, group: .local)
        let hover = HoverSummary(group: .local, board: b)
        XCTAssertEqual(hover.rows.map(\.slot), [2])
        XCTAssertEqual(hover.rows.first?.name, "project")
        XCTAssertEqual(hover.count, 1)
        XCTAssertTrue(HoverSummary(group: .local, board: board([])).rows.isEmpty)
    }

    func testGroupedRowsStayBoundedAndIncludeRequests() {
        let sessions = (0..<10).map { makeRow(String($0), .working) } +
            [makeRow("request", .waitingForInput, event: "PermissionRequest")]
        let hover = HoverSummary(group: .local, board: board(sessions, slots: 1))
        XCTAssertEqual(hover.rows.count, 6)
        XCTAssertEqual(hover.count, 11)
        XCTAssertTrue(hover.rows.allSatisfy { $0.slot == 1 })
        XCTAssertTrue(hover.rows.contains { $0.reason == "Approval needed" })
    }

    func testReasonUsesOnlyRecognizedMetadata() {
        let reasons = [("PermissionRequest", "exec_command", "Approve command"),
                       ("PermissionRequest", "apply_patch", "Approve file changes"),
                       ("PermissionRequest", "private-tool", "Approval needed"),
                       ("Stop", "", "Review plan"),
                       ("PreToolUse", "request_user_input", "Answer needed"),
                       ("Notification", "", "Waiting for input")]
        for (event, tool, expected) in reasons {
            var s = makeRow("a", .waitingForInput, event: event, tool: tool)
            s.desktopThread = DesktopThread(hostID: "local", title: "  Example\nproject  ")
            let hover = HoverSummary(group: .local, board: board([s]))
            XCTAssertEqual(hover.rows.first?.reason, expected)
            XCTAssertEqual(hover.rows.first?.name, "Example project")
            XCTAssertFalse(String(describing: hover).contains("private"))
        }
    }

    func testSparseEventsAreFastAndContinuousOutputIsBounded() {
        var cadence = WriteCadence()
        XCTAssertLessThan(cadence.delay(at: 100), 0.03)
        cadence.recordRead(at: 100)
        XCTAssertEqual(cadence.delay(at: 100.005), 0.055, accuracy: 0.001)
        for i in 1...20 { cadence.recordRead(at: 100 + 0.06 * Double(i)) }
        XCTAssertEqual(cadence.delay(at: 101.2), 0.18, accuracy: 0.001)
        XCTAssertLessThan(cadence.delay(at: 102), 0.03)
        cadence.recordRead(at: 102)
        XCTAssertEqual(cadence.delay(at: 102), 0.06, accuracy: 0.001)
    }
}
