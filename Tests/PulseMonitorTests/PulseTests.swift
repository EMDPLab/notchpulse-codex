import XCTest
import SidePulseCore
@testable import PulseMonitor

final class PulseTests: XCTestCase {
    private var dir: URL!
    private var paths: SidePulsePaths!
    private var codex: URL!
    private var claude: URL!
    private var store: ActivityStore!
    private let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        paths = SidePulsePaths(environment: [:], home: dir)
        codex = paths.codexDir.appendingPathComponent("sessions/2026/12/01/rollout-abc.jsonl")
        claude = paths.claudeDir.appendingPathComponent("projects/Example/session.jsonl")
        for url in [codex!, claude!, paths.logFile(for: "codex")] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        store = ActivityStore(paths: paths)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    private func append(_ row: [String: Any], to url: URL, dt: Double = 0) throws {
        var row = row
        row["timestamp"] = TimeFormat.iso8601Millis(now.addingTimeInterval(dt))
        let data = try JSONSerialization.data(withJSONObject: row) + Data([10])
        if !FileManager.default.fileExists(atPath: url.path) { try data.write(to: url); return }
        let f = try FileHandle(forWritingTo: url)
        defer { try? f.close() }
        try f.seekToEnd()
        try f.write(contentsOf: data)
    }

    private func codexEvent(_ type: String, _ dt: Double) throws {
        try append(["type": "event_msg", "payload": ["type": type]], to: codex, dt: dt)
    }

    func testPhysicalPixelSizeAndPlacement() throws {
        let left = CGRect(x: 0, y: 950, width: 663.5, height: 32)
        let right = CGRect(x: 848.5, y: 950, width: 663.5, height: 32)
        for scale in [1.0, 2.0] {
            for placement in [Placement.left, .right] {
                let area = try XCTUnwrap(placement.hitFrame(left: left, right: right))
                XCTAssertTrue((placement == .left ? left : right).contains(area))
                let light = BarLayout(count: 1, pixels: 10, scale: scale).geometry(in: area).bars[0]
                XCTAssertEqual(light.width, 16)
                XCTAssertEqual(light.height * scale, 10)
                XCTAssertEqual(light.minX * scale, (light.minX * scale).rounded())
                XCTAssertTrue(area.contains(light))
            }
        }
        XCTAssertNil(Placement.standard.hitFrame(left: left, right: right))
        XCTAssertNil(Placement.right.hitFrame(left: nil, right: nil))
    }

    func testHitTargetReachesScreenEdgeAndKeepsItsWidthWhenSessionsChange() throws {
        let left = CGRect(x: 0, y: 950, width: 663.5, height: 32)
        let right = CGRect(x: 848.5, y: 950, width: 663.5, height: 32)
        for count in [1, 2, 3, 4, 6] {
            let size = BarLayout(count: count, pixels: 10).size
            XCTAssertEqual(Placement.right.hitFrame(left: left, right: right, size: size),
                           CGRect(x: 849, y: 950, width: 22, height: 32))
            XCTAssertEqual(Placement.left.hitFrame(left: left, right: right, size: size),
                           CGRect(x: 641, y: 950, width: 22, height: 32))
        }
        let wide = CGSize(width: 27, height: 22)
        XCTAssertEqual(Placement.right.hitFrame(left: nil, right: right, size: wide)?.width, 27)
        XCTAssertNil(Placement.right.hitFrame(left: nil, right: CGRect(x: 0, y: 0, width: 21, height: 32)))
        XCTAssertNil(Placement.left.hitFrame(left: left, right: nil, size: CGSize(width: 22, height: 33)))
    }

    func testNotchHasNoSeamAtFractionalCameraEdges() throws {
        let left = CGRect(x: 0, y: 950, width: 663.5, height: 32)
        let right = CGRect(x: 848.5, y: 950, width: 663.5, height: 32)
        for side in [Placement.right, .left] {
            let button = try XCTUnwrap(side.hitFrame(left: left, right: right))
            let outline = try XCTUnwrap(NotchOutline(left: left, right: right, button: button))
            XCTAssertEqual(outline.frame.maxY, button.maxY)
            XCTAssertEqual(outline.frame.minY, button.minY)
            XCTAssertFalse(button.contains(CGPoint(x: 756, y: 966)))
            let join = side == .right ? right.minX : left.maxX
            for y in stride(from: 0.25, to: button.height, by: 0.5) {
                for dx in [-1.0, 0.0, 1.0] {
                    XCTAssertTrue(outline.path.contains(CGPoint(x: join - outline.frame.minX + dx, y: y)))
                }
            }
            XCTAssertFalse(outline.path.contains(CGPoint(x: 1, y: 1)))
            XCTAssertNil(NotchOutline(left: nil, right: right, button: button))
        }
    }

    func testRoundedTipsOverlapCutoutWithoutNarrowingClickTarget() throws {
        let left = CGRect(x: 0, y: 950, width: 663.5, height: 32)
        let right = CGRect(x: 848.5, y: 950, width: 663.5, height: 32)
        let grid = BarLayout(count: 3, pixels: 10)
        XCTAssertNil(NotchLayout(grid: grid, side: .standard, left: left, right: right))
        XCTAssertNil(NotchLayout(grid: grid, side: .left, left: left, right: nil))
        for side in [Placement.left, .right] {
            let tabs = try XCTUnwrap(NotchLayout(grid: grid, side: side, left: left, right: right))
            let target = try XCTUnwrap(side.hitFrame(left: left, right: right))
            let edge = side == .right ? right.minX : left.maxX
            XCTAssertTrue(tabs.panel.contains(target))
            XCTAssertFalse(tabs.panel.contains(CGPoint(x: 756, y: 966)))
            for local in tabs.bars {
                let bar = local.offsetBy(dx: tabs.panel.minX, dy: tabs.panel.minY)
                XCTAssertLessThan(bar.minX, edge)
                XCTAssertGreaterThan(bar.maxX, edge)
                XCTAssertEqual(bar.intersection(target).size, CGSize(width: 5, height: 5))
            }
            let outerX = side == .right ? target.minX + 8 : target.maxX - 8
            let point = CGPoint(x: outerX - tabs.outline.frame.minX, y: 16)
            let step: CGFloat = side == .right ? 0.25 : -0.25
            XCTAssertTrue(tabs.outline.path.contains(CGPoint(x: point.x - step, y: point.y)))
            XCTAssertFalse(tabs.outline.path.contains(CGPoint(x: point.x + step, y: point.y)))
        }
    }

    func testBarsStayInsideBothNotchCurves() throws {
        let left = CGRect(x: 0, y: 950, width: 663.5, height: 32)
        let right = CGRect(x: 848.5, y: 950, width: 663.5, height: 32)
        for side in [Placement.right, .left] {
            for pixels in [10, 14, 20] {
                for count in [1, 2, 3, 4, 6] where pixels < 20 || count <= 4 {
                    for direction in DotDirection.allCases {
                        let grid = BarLayout(count: count, pixels: pixels, direction: direction)
                        let button = try XCTUnwrap(side.hitFrame(left: left, right: right, size: grid.size))
                        let layout = try XCTUnwrap(NotchLayout(grid: grid, side: side, left: left, right: right))
                        let outline = layout.outline
                        XCTAssertTrue(layout.panel.contains(button))
                        XCTAssertEqual(layout.bars.count, count)
                        for (index, local) in layout.bars.enumerated() {
                            let bar = local.offsetBy(dx: layout.panel.minX, dy: layout.panel.minY)
                            XCTAssertTrue(layout.panel.contains(bar))
                            XCTAssertTrue(button.intersects(bar))
                            XCTAssertFalse(layout.bars.prefix(index).contains(where: local.intersects))
                            for x in [bar.minX, bar.maxX] {
                                for y in [bar.minY, bar.maxY] {
                                    XCTAssertTrue(outline.path.contains(CGPoint(x: x - outline.frame.minX,
                                                                               y: y - outline.frame.minY)))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func testCodexTurnLifecycleAndTimeOut() throws {
        try append(["type": "session_meta", "payload": ["id": "test", "cwd": "/work/demo"]], to: codex)
        try codexEvent("task_started", 1)
        let start = store.refresh(now: now + 1)
        XCTAssertEqual(start.aggregate.mode, .working)
        XCTAssertEqual(start.statuses.first?.cwd, "/work/demo")
        try append(["type": "response_item", "payload": ["type": "custom_tool_call", "name": "exec"]], to: codex, dt: 2)
        XCTAssertEqual(store.refresh(now: now + 2).aggregate.mode, .toolRunning)
        try codexEvent("task_complete", 3)
        XCTAssertEqual(store.refresh(now: now + 3).aggregate.mode, .completed)
        XCTAssertEqual(store.refresh(now: now + 1204).aggregate.mode, .idleReady)
    }

    func testQuestionsAndInterruption() throws {
        try codexEvent("task_started", 0)
        try append(["type":"response_item","payload":["type":"function_call","call_id":"q","name":"functions.request_user_input"]], to: codex, dt: 1)
        try append(["type":"response_item","payload":["type":"function_call_output","call_id":"other"]], to: codex, dt: 2)
        XCTAssertEqual(store.refresh(now: now + 2).aggregate.mode, .waitingForInput)
        try append(["type":"response_item","payload":["type":"function_call_output","call_id":"q"]], to: codex, dt: 3)
        XCTAssertEqual(store.refresh(now: now + 3).aggregate.mode, .working)
        try codexEvent("turn_aborted", 4)
        XCTAssertEqual(store.refresh(now: now + 5).aggregate.mode, .idleReady)
    }

    func testClaudePriorityAndClearCompleted() throws {
        try codexEvent("task_started", 0)
        try append(["type":"assistant","sessionId":"claude","message":["content":[["type":"tool_use","name":"AskUserQuestion","id":"q"]]]], to: claude, dt: 1)
        XCTAssertEqual(store.refresh(now: now + 1).aggregate.mode, .waitingForInput)
        try append(["type":"user","sessionId":"claude","message":["content":[["type":"tool_result","tool_use_id":"q"]]]], to: claude, dt: 2)
        XCTAssertEqual(store.refresh(now: now + 2).aggregate.activeCount, 2)
        try append(["type":"assistant","sessionId":"claude","message":["stop_reason":"end_turn"]], to: claude, dt: 3)
        XCTAssertEqual(store.refresh(now: now + 3).aggregate.mode, .working)
        try codexEvent("task_complete", 4)
        let finished = store.refresh(now: now + 4)
        XCTAssertEqual(finished.aggregate.mode, .completed)
        store.acknowledge(finished.statuses)
        XCTAssertEqual(store.refresh(now: now + 5, forceScan: true).aggregate.mode, .idleReady)
    }

    func testPartialLineInvalidRowAndLogReplacement() throws {
        let line = #"{"type":"event_msg","timestamp":"\#(TimeFormat.iso8601Millis(now))","payload":{"type":"task_started"}}"#
        try Data(("bad line\n" + line).utf8).write(to: codex)
        XCTAssertEqual(store.refresh(now: now).aggregate.mode, .idleReady)
        let f = try FileHandle(forWritingTo: codex)
        try f.seekToEnd()
        try f.write(contentsOf: Data([10]))
        try f.close()
        XCTAssertEqual(store.refresh(now: now).aggregate.mode, .working)
        let done = line.replacingOccurrences(of: "task_started", with: "task_complete")
        try Data((done + "\n").utf8).write(to: codex, options: .atomic)
        XCTAssertEqual(store.refresh(now: now).aggregate.mode, .completed)
    }

    func testNoBackgroundTasksOrSidechains() throws {
        try append(["type":"session_meta","payload":["source":["internal":"memory_consolidation"]]], to: codex)
        try codexEvent("task_started", 1)
        try append(["type":"user","isSidechain":true], to: claude)
        XCTAssertEqual(store.refresh(now: now + 2).aggregate.mode, .idleReady)
    }

    func testHookLogPrivacyAndPriority() throws {
        try codexEvent("task_started", 0)
        let secret = "private-value"
        let payload = try JSONSerialization.data(withJSONObject: ["session_id":"side","hook_event_name":"PermissionRequest",
            "prompt": secret,"last_assistant_message":secret,"tool_name":"Bash","tool_input":["command":secret],
            "tool_response":secret,"message":secret])
        XCTAssertEqual(HookRuntime.run(arguments: ["--provider","claude"], stdin: payload, environment: [:], paths: paths, now: now + 1), 0)
        let log = try String(contentsOf: paths.logFile(for: "claude"), encoding: .utf8)
        XCTAssertFalse(log.contains(secret))
        let snapshot = store.refresh(now: now + 1)
        XCTAssertEqual(snapshot.aggregate.mode, .waitingForInput)
        XCTAssertEqual(snapshot.aggregate.activeCount, 2)
    }

    func testNewHookDirectoryAfterLaunch() throws {
        try FileManager.default.removeItem(at: paths.root)
        let idle = expectation(description: "Ready")
        let approval = expectation(description: "Approval request")
        let monitor = ActivityMonitor(paths: paths) { snapshot in
            if snapshot.aggregate.mode == .idleReady { idle.fulfill() }
            if snapshot.aggregate.mode == .waitingForInput { approval.fulfill() }
        }
        defer { monitor.stop() }
        monitor.start()
        wait(for: [idle], timeout: 3)
        let input = Data(#"{"hook_event_name":"PermissionRequest","session_id":"test"}"#.utf8)
        _ = HookRuntime.run(arguments: ["--provider", "opencode"], stdin: input, environment: [:], paths: paths)
        wait(for: [approval], timeout: 3)
    }

    func testEventStreamFindsNewFile() throws {
        let idle = expectation(description: "Ready")
        let active = expectation(description: "New session")
        let done = expectation(description: "Session finished")
        let monitor = ActivityMonitor(paths: paths) { snapshot in
            switch snapshot.aggregate.mode {
            case .idleReady: idle.fulfill()
            case .working: active.fulfill()
            case .completed: done.fulfill()
            default: break
            }
        }
        defer { monitor.stop() }
        monitor.start()
        wait(for: [idle], timeout: 3)
        try codexEvent("task_started", 0)
        wait(for: [active], timeout: 3)
        try codexEvent("task_complete", 1)
        wait(for: [done], timeout: 3)
    }

    func testTimeOnlyUpdateDoesNotReadSessionOrLoseQuietCompletion() throws {
        try append(["type":"response_item", "payload":["type":"function_call_output","call_id":"a"]], to: codex)
        XCTAssertEqual(store.refresh(now: now).aggregate.mode, .working)
        XCTAssertEqual(store.nextDeadline, now + 120)
        // Without a notification even the new interrupt must not enter a timer refresh.
        try codexEvent("turn_aborted", 121)
        XCTAssertEqual(store.refresh(changed: [], now: now + 121).aggregate.mode, .completed)
        XCTAssertEqual(store.nextDeadline, now + 1200)
        XCTAssertEqual(store.refresh(changed: [ActivityStore.physicalRoot(codex)], now: now + 122).aggregate.mode, .idleReady)
        XCTAssertNil(store.nextDeadline)
    }

    func testOpenLocalWorkMutesProgressButKeepsNewQuestionAndResult() throws {
        let id = UUID().uuidString.lowercased()
        try append(["type": "session_meta", "payload": ["id": id]], to: codex)
        try codexEvent("task_started", 0)
        let started = try XCTUnwrap(store.refresh(now: now).statuses.first)
        store.didOpen(started)
        XCTAssertEqual(store.refresh(changed: [], now: now).aggregate.mode, .idleReady)
        try append(["type":"response_item","payload":["type":"function_call","name":"exec","call_id":"x"]], to: codex, dt: 1)
        XCTAssertEqual(store.refresh(now: now + 1).aggregate.mode, .idleReady)
        try codexEvent("exec_approval_request", 2)
        let waiting = try XCTUnwrap(store.refresh(now: now + 2).statuses.first)
        XCTAssertEqual(waiting.mode, .waitingForInput)
        store.didOpen(waiting)
        XCTAssertEqual(store.refresh(changed: [], now: now + 3).aggregate.mode, .idleReady)
        try codexEvent("task_complete", 4)
        let done = try XCTUnwrap(store.refresh(now: now + 4).statuses.first)
        XCTAssertEqual(done.mode, .completed)
        store.didOpen(done)
        XCTAssertEqual(store.refresh(changed: [], now: now + 5).aggregate.mode, .idleReady)
        try codexEvent("task_started", 6)
        XCTAssertEqual(store.refresh(now: now + 6).aggregate.mode, .working)
    }

    func testOpenFileReceivesWritesWhileWriterStaysOpenAndAfterReplacement() throws {
        try codexEvent("task_started", 0)
        let writer = try FileHandle(forWritingTo: codex)
        defer { try? writer.close() }
        try writer.seekToEnd()
        let active = expectation(description: "Initial scan")
        let done = expectation(description: "Completion while file is open")
        let replacement = expectation(description: "Atomic replacement")
        let monitor = ActivityMonitor(paths: paths) { snapshot in
            switch snapshot.aggregate.mode {
            case .working: active.fulfill()
            case .completed: done.fulfill()
            case .waitingForInput: replacement.fulfill()
            default: break
            }
        }
        monitor.start()
        defer { monitor.stop() }
        wait(for: [active], timeout: 3)
        func line(_ type: String, _ offset: TimeInterval) -> Data {
            let s = #"{"type":"event_msg","timestamp":"\#(TimeFormat.iso8601Millis(now + offset))","payload":{"type":"\#(type)"}}"#
            return Data((s + "\n").utf8)
        }
        try writer.write(contentsOf: line("task_complete", 1))
        wait(for: [done], timeout: 3)
        try line("request_user_input", 2).write(to: codex, options: .atomic)
        wait(for: [replacement], timeout: 3)
    }

    func testOneShotDeadlineExpiresWithoutAnotherWrite() throws {
        try codexEvent("task_complete", Date().timeIntervalSince(now) - 1198)
        let green = expectation(description: "Visible for remaining two seconds")
        let idle = expectation(description: "Expired without a write")
        let monitor = ActivityMonitor(paths: paths) { snapshot in
            if snapshot.aggregate.mode == .completed { green.fulfill() }
            if snapshot.aggregate.mode == .idleReady { idle.fulfill() }
        }
        monitor.start()
        defer { monitor.stop() }
        wait(for: [green, idle], timeout: 4, enforceOrder: true)
    }

    func testApprovalPreviewDoesNotNeedTheCommandOrFileContents() throws {
        for (offset, kind) in ["exec_approval_request", "apply_patch_approval_request"].enumerated() {
            try codexEvent("task_started", Double(3 * offset))
            try codexEvent(kind, Double(3 * offset + 1))
            var board = DotBoard()
            board.update(store.refresh(now: now + Double(3 * offset + 2)), requested: 0, pixels: 10)
            XCTAssertEqual(HoverSummary(group: .local, board: board).rows.first?.reason,
                           offset == 0 ? "Approve command" : "Approve file changes")
        }
    }
}
