import XCTest
import SidePulseCore
import PulseMonitor

final class DotBoardTests: XCTestCase {
    let now = Date()
    var board = DotBoard()

    func status(_ name: String, _ mode: AgentMode, provider: String = "codex",
                age: Double = 0, child: Bool = false) -> AgentStatus {
        AgentStatus(provider: provider, agentID: "\(provider):\(child ? "agent" : "session"):\(name)",
                    displayName: name, mode: mode, updatedAt: now - age, eventName: "test", sessionID: name)
    }

    func update(_ sessions: [AgentStatus], count: Int = 0, pixels: Int = 10) {
        let snap = SnapshotBuilder.build(statuses: sessions, config: MonitorConfig(), now: now, sources: [])
        board.update(snap, requested: count, pixels: pixels)
    }

    func testAutomaticCapacityAndEmptySlots() {
        update([])
        XCTAssertEqual(board.dots.map(\.signal), [.idle, .idle, .idle])
        update([status("a", .working)])
        XCTAssertEqual(board.dots.map(\.signal), [.working, .idle, .idle])
        let four = (1...4).map { status(String($0), .working) }
        update(four)
        XCTAssertEqual(board.dots.count, 6)
        XCTAssertEqual(board.dots.filter { !$0.sessions.isEmpty }.count, 4)
        update(four, pixels: 20)
        XCTAssertEqual(board.dots.count, 4)
        update([])
        XCTAssertEqual(board.dots.count, 3)
    }

    func testSessionKeepsPositionWhilePriorityChanges() {
        update([status("a",.working)])
        update([status("a",.working),status("b",.waitingForInput)])
        XCTAssertEqual(board.dots.map(\.signal), [.working, .waiting, .idle])
        update([status("a",.completed),status("b",.toolRunning),status("c",.blockedError)])
        XCTAssertEqual(board.dots.map(\.signal), [.done, .working, .error])
        update([status("a",.completed,age:1201),status("b",.toolRunning),status("c",.blockedError)])
        XCTAssertEqual(board.dots.map(\.signal), [.idle, .working, .error])
    }

    func testCoalescedSubagentsAndDistinctProviders() {
        update([status("a",.working),status("a",.waitingForInput,child:true),
                status("a",.working,provider:"claude")])
        XCTAssertEqual(board.dots.map(\.signal), [.waiting,.working,.idle])
        update([status("a",.working),status("a",.completed,provider:"claude")])
        XCTAssertEqual(board.dots.map(\.signal), [.working,.done,.idle])
    }

    func testOverflowAndSingleDot() {
        let first = [status("a",.working),status("b",.working)]
        update(first, count:2)
        let more = first + [status("c",.completed),status("d",.blockedError)]
        update(more, count:2)
        XCTAssertEqual(board.dots.map(\.signal), [.working,.error])
        XCTAssertEqual(board.dots[1].sessions.count, 3)
        update(more, count:1)
        XCTAssertEqual(board.dots.map(\.signal), [.error])
        XCTAssertEqual(board.dots[0].sessions.count, 4)
    }

    func testClearCompletedFreesSlot() {
        var acknowledged = status("finished",.idleReady)
        acknowledged.acknowledged = true
        update([status("finished",.completed)])
        update([acknowledged])
        XCTAssertTrue(board.dots.allSatisfy { $0.sessions.isEmpty })
    }

    func testLocalAndRemoteKeepIndependentSlotsAndSignals() {
        var local = DotBoard()
        var remote = DotBoard()
        func refresh(_ sessions: [AgentStatus], count: Int = 0) {
            let snapshot = SnapshotBuilder.build(statuses: sessions, config: MonitorConfig(), now: now, sources: [])
            local.update(snapshot, requested: count, pixels: 10, group: .local)
            remote.update(snapshot, requested: count, pixels: 10, group: .remote)
        }
        let onMac = status("same", .working)
        let elsewhere = status("same", .waitingForInput, provider: "codex-remote")
        refresh([onMac, elsewhere])
        XCTAssertEqual(local.dots.map(\.signal), [.working, .idle, .idle])
        XCTAssertEqual(remote.dots.map(\.signal), [.waiting, .idle, .idle])
        XCTAssertEqual(local.mode, .working)
        XCTAssertEqual(remote.mode, .waitingForInput)

        let more = (1...3).map { status(String($0), .working, provider: "codex-remote") }
        refresh([onMac, elsewhere] + more)
        XCTAssertEqual(local.dots.count, 3)
        XCTAssertEqual(remote.dots.count, 6)
        XCTAssertEqual(remote.dots[0].signal, .waiting)
        XCTAssertEqual(local.dots[0].signal, .working)

        refresh([onMac, status("same", .completed, provider: "codex-remote")])
        XCTAssertEqual(local.mode, .working)
        XCTAssertEqual(remote.mode, .completed)
        XCTAssertEqual(remote.dots.map(\.signal), [.done, .idle, .idle])
        refresh([onMac])
        XCTAssertEqual(remote.mode, .idleReady)
        XCTAssertEqual(local.mode, .working)
        XCTAssertTrue(remote.dots.allSatisfy { $0.sessions.isEmpty })
    }

    func testSingleCombinedBarAndClearAreScopedToTheirSide() {
        let sessions = [status("a", .working, provider: "claude"), status("b", .completed),
                        status("c", .waitingForInput, provider: "codex-remote"),
                        status("d", .completed, provider: "codex-remote")]
        let snap = SnapshotBuilder.build(statuses: sessions, config: MonitorConfig(), now: now, sources: [])
        for group in Placement.split.groups {
            var side = DotBoard()
            side.update(snap, requested: 1, pixels: 10, group: group)
            XCTAssertEqual(side.dots.count, 1)
            XCTAssertEqual(side.dots[0].sessions.count, 2)
            XCTAssertTrue(side.dots[0].sessions.allSatisfy(group.includes))
            XCTAssertEqual(side.dots[0].signal, group == .local ? .working : .waiting)
            let cleared = sessions.filter { group.includes($0) && $0.mode == .completed }
            XCTAssertEqual(cleared.map(\.sessionID), [group == .local ? "b" : "d"])
        }
        board.update(snap, requested: 1, pixels: 10)
        XCTAssertEqual(board.dots[0].sessions.count, 4)
    }

    func testSplitPlacementKeepsBothClickTargetsAndAContinuousBackground() throws {
        XCTAssertEqual(Placement.split.groups, [.local, .remote])
        XCTAssertEqual(Placement.split.side(for: .local), .left)
        XCTAssertEqual(Placement.split.side(for: .remote), .right)
        for location in [Placement.left, .right, .standard] {
            XCTAssertEqual(location.groups, [.all])
            XCTAssertEqual(location.side(for: .all), location)
        }
        let left = CGRect(x: 0, y: 950, width: 663.5, height: 32)
        let right = CGRect(x: 848.5, y: 950, width: 663.5, height: 32)
        for counts in [[3, 3], [3, 6], [6, 3], [6, 6]] {
            let layouts = try zip(Placement.split.groups, counts).map { group, count in
                try XCTUnwrap(NotchLayout(grid: BarLayout(count: count, pixels: 10),
                                          side: Placement.split.side(for: group), left: left, right: right))
            }
            let shape = try XCTUnwrap(NotchOutline(combining: layouts.map(\.outline)))
            XCTAssertFalse(layouts[0].panel.intersects(layouts[1].panel))
            XCTAssertEqual(layouts[0].panel.minX, 641)
            XCTAssertEqual(layouts[1].panel.maxX, 871)
            if counts == [3, 3] { XCTAssertEqual(shape.frame, CGRect(x: 650, y: 950, width: 212, height: 32)) }
            for layout in layouts {
                XCTAssertTrue(shape.frame.contains(layout.outline.frame))
                for bar in layout.bars {
                    let center = CGPoint(x: layout.panel.minX + bar.midX - shape.frame.minX, y: bar.midY)
                    XCTAssertTrue(shape.path.contains(center))
                }
            }
        }
    }

    func testBarsSplitInPlaceWithoutGrowingButton() {
        let bounds = CGRect(x: 0, y: 0, width: 22, height: 32)
        let one = BarLayout(count: 3, pixels: 10)
        let two = BarLayout(count: 6, pixels: 10)
        let a = one.geometry(in: bounds)
        let b = two.geometry(in: bounds)
        XCTAssertEqual(one.columns, 1)
        XCTAssertEqual(two.columns, 2)
        XCTAssertEqual(one.size, two.size)
        XCTAssertEqual(one.size.width, 22)
        XCTAssertEqual(a.background, CGRect(x: 1, y: 4.5, width: 20, height: 23))
        XCTAssertEqual(a.background, b.background)
        XCTAssertEqual(a.bars.map(\.midY), [23, 16, 9])
        for (i, bar) in a.bars.enumerated() {
            XCTAssertEqual(bar.size, CGSize(width: 16, height: 5))
            XCTAssertEqual(bar, b.bars[i].union(b.bars[i+3]))
            XCTAssertEqual(b.bars[i+3].minX - b.bars[i].maxX, 2)
            XCTAssertEqual(bar.minX - a.background.minX, 2)
        }
    }

    func testOrientationChangesOrderAndBarShape() {
        let v = BarLayout(count: 4, pixels: 20)
        let h = BarLayout(count: 4, pixels: 20, direction: .horizontal)
        let a = v.geometry(in: CGRect(origin: .zero, size: v.size)).bars
        let b = h.geometry(in: CGRect(origin: .zero, size: h.size)).bars
        XCTAssertEqual(v.rows, 2)
        XCTAssertEqual(h.rows, 2)
        XCTAssertEqual(a[1].midX, a[0].midX)
        XCTAssertLessThan(a[1].midY, a[0].midY)
        XCTAssertGreaterThan(b[1].midX, b[0].midX)
        XCTAssertEqual(b[1].midY, b[0].midY)
        XCTAssertGreaterThan(a[0].width, a[0].height)
        XCTAssertLessThan(b[0].width, b[0].height)
    }

    func testRectanglesAndBackingFitEveryMenuBarLayout() {
        for pixels in [10, 14, 20] {
            for count in [1, 2, 3, 4, 6] where pixels < 20 || count <= 4 {
                for scale in [1.0, 2.0] {
                    for height in [22.0, 24.0, 32.0] {
                        for direction in DotDirection.allCases {
                            for standard in [true, false] {
                                let grid = BarLayout(count: count, pixels: pixels, direction: direction,
                                                     heightPixels: Int(scale * height), scale: scale, standardBar: standard)
                                let bounds = CGRect(x: 0, y: 0, width: grid.size.width, height: height)
                                let (background, bars) = grid.geometry(in: bounds)
                                XCTAssertTrue(bounds.contains(background))
                                XCTAssertLessThanOrEqual(grid.size.height, height)
                                XCTAssertEqual(bars.count, count)
                                for (i, rect) in bars.enumerated() {
                                    XCTAssertTrue(background.insetBy(dx: 1 / scale, dy: 1 / scale).contains(rect))
                                    XCTAssertFalse(bars.prefix(i).contains(where: rect.intersects))
                                    XCTAssertEqual(rect.minX * scale, (rect.minX * scale).rounded())
                                    XCTAssertEqual(rect.minY * scale, (rect.minY * scale).rounded())
                                    if direction == .vertical {
                                        XCTAssertEqual(rect.height * scale, CGFloat(pixels))
                                        XCTAssertGreaterThan(rect.width, rect.height)
                                    } else {
                                        XCTAssertLessThan(rect.width, rect.height)
                                        if scale == 2 { XCTAssertEqual(rect.width * scale, CGFloat(pixels)) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
