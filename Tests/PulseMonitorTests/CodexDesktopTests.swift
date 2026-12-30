import XCTest
import SQLite3
import SidePulseCore
@testable import PulseMonitor

final class CodexDesktopTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
    private let remoteID = UUID().uuidString.lowercased()
    private let localID = UUID().uuidString.lowercased()
    private let turn = UUID().uuidString.lowercased()
    private var root: URL!
    private var paths: SidePulsePaths!
    private var store: ActivityStore!
    private var log: URL!
    private var catalog: URL!
    private var session: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        paths = SidePulsePaths(environment: [:], home: root)
        let today = TimeFormat.iso8601Seconds(now).prefix(10).replacingOccurrences(of: "-", with: "/")
        log = root.appendingPathComponent("Library/Logs/com.openai.codex/\(today)/codex-desktop-test.log")
        catalog = paths.codexDir.appendingPathComponent("sqlite/codex.db")
        session = paths.codexDir.appendingPathComponent("sessions/2025/09/12/rollout-\(localID).jsonl")
        for url in [log!, catalog!, session!] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try writeDB(catalog, """
          CREATE TABLE local_thread_catalog_hosts(host_id TEXT PRIMARY KEY,host_kind TEXT);
          CREATE TABLE local_thread_catalog(host_id TEXT,thread_id TEXT,display_title TEXT,missing_candidate INT,thread_source TEXT);
          INSERT INTO local_thread_catalog_hosts VALUES ('remote-control:one','remote-control'),('local','local');
          INSERT INTO local_thread_catalog VALUES ('remote-control:one','\(remoteID)','Research',0,NULL),
              ('local','\(localID)','Local',0,'user');
          """)
        store = ActivityStore(paths: paths)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func writeDB(_ url: URL, _ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(url.path, &db) == SQLITE_OK,
              sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }

    private func emit(_ body: String, _ dt: Double = 0) throws {
        let bytes = Data("\(TimeFormat.iso8601Millis(now + dt)) info \(body)\n".utf8)
        if !FileManager.default.fileExists(atPath: log.path) { try bytes.write(to: log); return }
        let f = try FileHandle(forWritingTo: log)
        defer { try? f.close() }
        try f.seekToEnd()
        try f.write(contentsOf: bytes)
    }

    private func start(_ thread: String, _ dt: Double = 0) throws {
        try emit("[AppServerConnection] response_routed conversationId=\(thread) errorCode=null method=turn/start", dt)
    }

    private func heartbeat(_ thread: String, _ dt: Double) throws {
        try emit("[host-app-server-manager] Reasoning summary item completed itemId=x summary=omitted threadId=\(thread) turnId=\(turn)", dt)
    }

    private func question(_ dt: Double, thread: String? = nil) throws {
        try emit("[electron-message-handler] [desktop-notifications] show notification conversationId=\(thread ?? remoteID) kind=question rendererWebContentsId=1 rendererWindowFocused=false requestId=undefined", dt)
    }

    private func reply(_ dt: Double, thread: String? = nil, error: String = "null") throws {
        try emit("[AppServerConnection] response_routed broadcastFallback=false conversationId=\(thread ?? remoteID) durationMs=430 errorCode=\(error) hadPending=true method=turn/steer", dt)
    }

    func testRemoteQuestionStaysRedDuringProgressUntilSuccessfulSteer() throws {
        try start(remoteID)
        try heartbeat(remoteID, 1)
        var board = DotBoard()
        func signal(_ dt: Double) -> Signal {
            let snap = store.refresh(now: now + dt)
            board.update(snap, requested: 0, pixels: 10)
            return board.dots[0].signal
        }
        XCTAssertEqual(signal(1), .working)
        try question(2)
        try heartbeat(remoteID, 4.4)
        XCTAssertEqual(signal(5), .waiting)
        try emit("[host-app-server-manager] maybe_resume_success conversationId=\(remoteID) latestTurnId=\(turn) latestTurnStatus=inProgress", 6)
        try reply(7, thread: localID)
        try reply(8, error: "15")
        XCTAssertEqual(signal(9), .waiting)
        try reply(10)
        XCTAssertEqual(signal(11), .working)
        try question(12)
        try heartbeat(remoteID, 13)
        XCTAssertEqual(signal(14), .waiting)
        try emit("[electron-message-handler] [desktop-notifications] received turn-complete conversationId=\(remoteID) turnId=\(turn)", 15)
        try reply(16)
        XCTAssertEqual(signal(17), .done)
    }

    func testRemoteQuestionRestoredFromNotificationEnvelope() throws {
        let parts = ["profile", "account", "remote-control:one", remoteID, turn, "request"]
        let envelope = String(decoding: try JSONEncoder().encode(parts), as: UTF8.self)
        try emit("[notifications-service] [desktop-notifications] forward show kind=question notificationId=async-question-\(envelope)")
        try heartbeat(remoteID, 1)
        let row = try XCTUnwrap(store.refresh(now: now + 2).statuses.first)
        XCTAssertEqual(row.mode, .waitingForInput)
        XCTAssertEqual(row.sessionID, remoteID)
        XCTAssertEqual(row.displayName, "Research")
        try emit("[desktop-notifications] show notification actionCount=0 kind=question notificationId=async-question-\(envelope)", 3)
        try emit("[desktop-notifications] received turn-complete conversationId=\(remoteID) turnId=\(UUID().uuidString)", 4)
        XCTAssertEqual(store.refresh(now: now + 5).aggregate.mode, .waitingForInput)
        try start(remoteID, 6)
        XCTAssertEqual(store.refresh(now: now + 7).aggregate.mode, .working)
    }

    func testWaitingSurvivesLateCatalogAndEndsOnInterrupt() throws {
        let id = UUID().uuidString.lowercased()
        try question(0, thread: id)
        try heartbeat(id, 1)
        XCTAssertTrue(store.refresh(now: now + 2).statuses.isEmpty)
        try writeDB(catalog, "INSERT INTO local_thread_catalog VALUES ('remote-control:one','\(id)','Late',0,NULL)")
        XCTAssertEqual(store.refresh(now: now + 13).aggregate.mode, .waitingForInput)
        try emit("[AppServerConnection] response_routed conversationId=\(id) errorCode=null method=turn/interrupt", 14)
        XCTAssertEqual(store.refresh(now: now + 15).aggregate.mode, .idleReady)
    }

    func testRemoteIgnoresUnrelatedNotificationsAndKeepsLocalIndependent() throws {
        try start(remoteID)
        try question(1, thread: localID)
        try emit("[desktop-notifications] show notification conversationId=\(remoteID) kind=agent-message", 2)
        try emit("[desktop-notifications] show notification kind=question notificationId=async-question-bad", 3)
        XCTAssertEqual(store.refresh(now: now + 4).statuses.map(\.mode), [.working])
        try emit("[desktop-notifications] received request-user-input conversationId=\(remoteID) turnId=\(turn)", 5)
        try heartbeat(remoteID, 6)
        XCTAssertEqual(store.refresh(now: now + 7).aggregate.mode, .waitingForInput)
        try emit("[desktop-notifications] received turn-failed conversationId=\(remoteID) turnId=\(turn)", 8)
        XCTAssertEqual(store.refresh(now: now + 9).aggregate.mode, .blockedError)
    }

    func testAnsweredBeforeCatalogSyncAndCompletedOnReconnect() throws {
        let id = UUID().uuidString.lowercased()
        try heartbeat(id, 0)
        try question(1, thread: id)
        try reply(2, thread: id)
        XCTAssertTrue(store.refresh(now: now + 3).statuses.isEmpty)
        try writeDB(catalog, "INSERT INTO local_thread_catalog VALUES ('remote-control:one','\(id)','Late',0,NULL)")
        XCTAssertEqual(store.refresh(now: now + 14).aggregate.mode, .working)
        try emit("[host-app-server-manager] maybe_resume_success conversationId=\(id) latestTurnId=\(turn) latestTurnStatus=completed", 15)
        XCTAssertEqual(store.refresh(now: now + 16).aggregate.mode, .idleReady)
    }

    private var activityState: URL { paths.codexDir.appendingPathComponent(".codex-global-state.sqlite") }

    private func catalogUpdate(_ seconds: Int) throws {
        let t = Int(now.timeIntervalSince1970)
        try writeDB(catalog, """
            ALTER TABLE local_thread_catalog ADD COLUMN source_updated_at REAL;
            ALTER TABLE local_thread_catalog ADD COLUMN source_recency_at REAL;
            UPDATE local_thread_catalog SET source_updated_at=\(t + seconds), source_recency_at=\(t - 30)
                WHERE thread_id='\(remoteID)';
            CREATE TABLE active_chat_turns(thread_id TEXT);
            """)
        try writeDB(activityState, """
            CREATE TABLE settings(key TEXT, value TEXT);
            INSERT INTO settings VALUES ('thread-user-activity-times-v1','{}');
            """)
    }

    func testMissingCompletionWithoutReactivatingOnLateProgress() throws {
        try catalogUpdate(13)
        try heartbeat(remoteID, 0)
        XCTAssertEqual(store.refresh(now: now + 14).aggregate.mode, .working)
        let result = store.refresh(now: now + 20)
        XCTAssertEqual(result.aggregate.mode, .completed)
        XCTAssertEqual(result.aggregate.activeCount, 0)
        XCTAssertEqual(result.statuses.first?.updatedAt, now + 13)
        try heartbeat(remoteID, 21)
        XCTAssertEqual(store.refresh(now: now + 22).aggregate.mode, .completed)
        store.acknowledge(result.statuses)
        try emit("[desktop-notifications] show notification conversationId=\(remoteID) kind=turn-complete", 23)
        XCTAssertEqual(store.refresh(now: now + 24, forceScan: true).aggregate.mode, .idleReady)
        try start(remoteID, 25)
        XCTAssertEqual(store.refresh(now: now + 36).aggregate.mode, .working)
    }

    func testEitherActivitySourceProtectsRunningTurnAndWaitingQuestion() throws {
        try catalogUpdate(4)
        try writeDB(catalog, "INSERT INTO active_chat_turns VALUES ('\(remoteID)')")
        try start(remoteID)
        XCTAssertEqual(store.refresh(now: now + 15).aggregate.mode, .working)
        let key = #"["remote-control:one","\#(remoteID)"]"#
        let map = try JSONSerialization.data(withJSONObject: [key: 1])
        try writeDB(activityState, "UPDATE settings SET value='\(String(decoding: map, as: UTF8.self))'")
        try writeDB(catalog, "DELETE FROM active_chat_turns")
        try question(2)
        XCTAssertEqual(store.refresh(now: now + 20).aggregate.mode, .waitingForInput)
        try heartbeat(remoteID, 21)
        try writeDB(activityState, "UPDATE settings SET value='{}'")
        XCTAssertEqual(store.refresh(now: now + 35).aggregate.mode, .waitingForInput)
    }

    func testNoGuessOnUnavailableActivityOrOldCatalog() throws {
        try catalogUpdate(10)
        try start(remoteID)
        try writeDB(activityState, "UPDATE settings SET value='bad snapshot'")
        XCTAssertEqual(store.refresh(now: now + 30).aggregate.mode, .working)
        try writeDB(activityState, "UPDATE settings SET value='{}'")
        try writeDB(catalog, "DROP TABLE active_chat_turns")
        XCTAssertEqual(store.refresh(now: now + 40).aggregate.mode, .working)
        try writeDB(catalog, "CREATE TABLE active_chat_turns(thread_id TEXT)")
        try heartbeat(remoteID, 43)
        XCTAssertEqual(store.refresh(now: now + 55).aggregate.mode, .working)
    }

    func testCompletionEnvelopeAndMissingTurnID() throws {
        try heartbeat(remoteID, 0)
        let parts = ["profile", "account", "remote-control:one", remoteID, turn]
        let token = String(decoding: try JSONEncoder().encode(parts), as: UTF8.self)
        try emit("[notifications-service] [desktop-notifications] forward show kind=turn-complete notificationId=turn-\(token)", 1)
        try heartbeat(remoteID, 2)
        XCTAssertEqual(store.refresh(now: now + 3).aggregate.mode, .completed)
        try start(remoteID, 4)
        try heartbeat(remoteID, 5)
        try emit("[desktop-notifications] show notification conversationId=\(remoteID) kind=turn-complete", 6)
        try heartbeat(remoteID, 7)
        XCTAssertEqual(store.refresh(now: now + 8).aggregate.mode, .completed)
    }

    func testCompletedLocalAndRemoteOpenExactThreadsEvenWithAnotherTurnRunning() throws {
        let other = UUID().uuidString.lowercased()
        let time = Int(now.timeIntervalSince1970)
        try writeDB(paths.codexDir.appendingPathComponent("state_5.sqlite"), """
          CREATE TABLE threads (id TEXT,rollout_path TEXT,cwd TEXT,updated_at INT,thread_source TEXT,archived INT);
          INSERT INTO threads VALUES ('\(localID)',NULL,'/tmp/Same',\(time),'user',0),
              ('\(other)',NULL,'/tmp/Same',\(time),'user',0);
          """)
        try writeDB(paths.codexDir.appendingPathComponent("thread_history_1.sqlite"), """
          CREATE TABLE thread_turns (thread_id TEXT,rollout_ordinal INT,status TEXT,started_at INT,completed_at INT);
          INSERT INTO thread_turns VALUES ('\(localID)',1,'completed',\(time-20),\(time-10)),
              ('\(other)',1,'inProgress',\(time),NULL);
          """)
        try emit("[desktop-notifications] received turn-complete conversationId=\(remoteID) turnId=\(turn)")
        let snapshot = store.refresh(now: now + 1)
        var board = DotBoard()
        board.update(snapshot, requested: 1, pixels: 10)
        let rows = try XCTUnwrap(board.dots.first).sessions
        XCTAssertEqual(rows.count, 3)
        let local = try XCTUnwrap(rows.first { $0.sessionID == localID })
        XCTAssertEqual(local.mode, .completed)
        XCTAssertEqual(local.sessionLabel, "Local")
        XCTAssertEqual(local.codexThreadURL?.absoluteString, "codex://threads/\(localID)")
        let active = try XCTUnwrap(rows.first { $0.sessionID == other })
        XCTAssertEqual(active.sessionLabel, "Same")
        XCTAssertEqual(active.codexThreadURL?.absoluteString, "codex://threads/\(other)")
        let remote = try XCTUnwrap(rows.first { $0.sessionID == remoteID })
        XCTAssertEqual(remote.mode, .completed)
        let url = try XCTUnwrap(remote.codexThreadURL)
        XCTAssertEqual(url.path, "/\(remoteID)")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "hostId", value: "remote-control:one")])
        XCTAssertEqual(store.refresh(now: now + 2).staleStatuses.filter { $0.mode == .completed }.count, 2)
    }

    func testLinkRejectsUnroutableRowsAndEncodesOnlyOneHostParameter() throws {
        var row = AgentStatus(provider: "codex-remote", agentID: "test", displayName: "Title",
                              mode: .completed, updatedAt: now, eventName: "Stop", sessionID: remoteID)
        XCTAssertNil(row.codexThreadURL)
        for badHost in ["", "local", "unknown", "ssh:", "wsl:\n"] {
            row.desktopThread = DesktopThread(hostID: badHost, title: "")
            XCTAssertNil(row.codexThreadURL)
        }
        for host in ["ssh:user+lab@host&prompt=foo#fragment", "wsl:Ubuntu 24.04", "remote-control:one"] {
            row.desktopThread = DesktopThread(hostID: host, title: "unused")
            let link = try XCTUnwrap(row.codexThreadURL)
            XCTAssertFalse(link.absoluteString.contains("+"))
            let components = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false))
            XCTAssertNil(components.fragment)
            XCTAssertEqual(components.queryItems, [URLQueryItem(name: "hostId", value: host)])
        }
        row.provider = "codex"
        XCTAssertNil(row.codexThreadURL)
        row.desktopThread = nil
        row.provider = "claude"
        XCTAssertNil(row.codexThreadURL)
        row.provider = "codex"
        for badID in ["new", "", localID + "?prompt=foo", "other/../" + localID] {
            row.sessionID = badID
            XCTAssertNil(row.codexThreadURL)
        }
    }

    func testRemoteLifecycleAndClear() throws {
        try start(remoteID)
        let first = store.refresh(now: now)
        XCTAssertEqual(first.aggregate.mode, .working)
        XCTAssertEqual(first.statuses.first?.provider, "codex-remote")
        XCTAssertEqual(first.statuses.first?.sessionLabel, "Research")
        XCTAssertNil(first.statuses.first?.cwd)
        try heartbeat(remoteID, 1)
        XCTAssertEqual(store.refresh(now: now + 2).aggregate.mode, .working)
        try emit("[electron-message-handler] [desktop-notifications] received turn-complete conversationId=\(remoteID) turnId=\(turn)", 3)
        let end = store.refresh(now: now + 4)
        XCTAssertEqual(end.aggregate.mode, .completed)
        store.acknowledge(end.statuses)
        XCTAssertEqual(store.refresh(now: now + 5, forceScan: true).aggregate.mode, .idleReady)
        try start(remoteID, 6)
        XCTAssertEqual(store.refresh(now: now + 6).aggregate.mode, .working)
    }

    func testLocalResumeOutsideInitialDiscoveryAndRemoteTogether() throws {
        try Data().write(to: session)
        try FileManager.default.setAttributes([.modificationDate: now - 30000], ofItemAtPath: session.path)
        try start(localID)
        try start(remoteID)
        XCTAssertEqual(store.refresh(now: now).aggregate.activeCount, 1)
        let state = paths.codexDir.appendingPathComponent("state_5.sqlite")
        let at = Int(now.timeIntervalSince1970)
        try writeDB(state, """
          CREATE TABLE threads (id TEXT, rollout_path TEXT, cwd TEXT, updated_at INT, thread_source TEXT, archived INT);
          INSERT INTO threads VALUES ('\(localID)','\(session.path)','/tmp/Local',\(at),'user',0);
          """)
        let event = #"{"type":"event_msg","timestamp":"\#(TimeFormat.iso8601Millis(now))","payload":{"type":"task_started"}}"#
        try Data((event + "\n").utf8).write(to: session)
        let both = store.refresh(now: now + 11)
        XCTAssertEqual(Set(both.statuses.map(\.provider)), ["codex", "codex-remote"])
        XCTAssertEqual(both.aggregate.activeCount, 2)
        try emit("[AppServerConnection] response_routed conversationId=\(remoteID) errorCode=null method=turn/interrupt", 12)
        XCTAssertEqual(store.refresh(now: now + 12).statuses.map(\.provider), ["codex"])
    }

    func testMissedFileEventCanRecoverFromTurnHistory() throws {
        let t = Int(now.timeIntervalSince1970)
        let history = paths.codexDir.appendingPathComponent("thread_history_1.sqlite")
        try writeDB(paths.codexDir.appendingPathComponent("state_5.sqlite"), """
          CREATE TABLE threads (id TEXT,rollout_path TEXT,cwd TEXT,updated_at INT,thread_source TEXT,archived INT);
          INSERT INTO threads VALUES ('\(localID)',NULL,'/tmp/Local',\(t),'user',0);
          """)
        try writeDB(history, """
          CREATE TABLE thread_turns (thread_id TEXT,rollout_ordinal INT,status TEXT,started_at INT,completed_at INT);
          INSERT INTO thread_turns VALUES ('\(localID)',1,'completed',\(t-20),\(t-10)),
             ('\(localID)',2,'inProgress',\(t),NULL);
          """)
        XCTAssertEqual(store.refresh(now: now).aggregate.mode, .working)
        try writeDB(history, "UPDATE thread_turns SET status='completed',completed_at=\(t+3) WHERE rollout_ordinal=2")
        let done = store.refresh(now: now + 4)
        XCTAssertEqual(done.aggregate.mode, .completed)
        store.acknowledge(done.statuses)
        XCTAssertEqual(store.refresh(now: now + 5).aggregate.mode, .idleReady)
    }

    func testRemoteHeartbeatRecoveryAndExpiry() throws {
        try heartbeat(remoteID, -20)
        XCTAssertEqual(store.refresh(now: now).aggregate.mode, .working)
        XCTAssertEqual(store.refresh(now: now + 601).aggregate.mode, .idleReady)
        try heartbeat(remoteID, 605)
        XCTAssertEqual(store.refresh(now: now + 606, forceScan: true).aggregate.mode, .working)
        try emit("[host-app-server-manager] maybe_resume_success conversationId=\(remoteID) latestTurnId=\(turn) latestTurnStatus=completed", 608)
        XCTAssertEqual(store.refresh(now: now + 609).aggregate.mode, .idleReady)
    }

    func testOldThreadOpenAndFailedRequestNotReported() throws {
        try emit("[host-app-server-manager] maybe_resume_success conversationId=\(remoteID) latestTurnStatus=completed")
        try emit("[AppServerConnection] response_routed conversationId=\(remoteID) errorCode=15 method=turn/start", 1)
        try emit("[host-app-server-manager] thread_stream_view_activity_changed active=true conversationId=\(remoteID)", 2)
        try heartbeat(localID, 3)
        XCTAssertEqual(store.refresh(now: now + 4).aggregate.mode, .idleReady)
    }

    func testNewRemoteBeforeCatalogSync() throws {
        let id = UUID().uuidString.lowercased()
        try start(id)
        XCTAssertEqual(store.refresh(now: now).aggregate.mode, .idleReady)
        let key = #"["remote-control:new","\#(id)"]"#
        let map = try JSONSerialization.data(withJSONObject: [key: 1])
        try writeDB(paths.codexDir.appendingPathComponent(".codex-global-state.sqlite"), """
          CREATE TABLE settings(key TEXT, value TEXT);
          INSERT INTO settings VALUES ('thread-user-activity-times-v1','\(String(decoding: map, as: UTF8.self))');
          """)
        let first = store.refresh(now: now + 11)
        XCTAssertEqual(first.aggregate.mode, .working)
        let link = try XCTUnwrap(first.statuses.first?.codexThreadURL)
        XCTAssertEqual(URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "hostId", value: "remote-control:new")])
    }

    func testEventStreamSeesRemoteWithoutManualRefresh() throws {
        let started = expectation(description: "Started")
        let done = expectation(description: "Completed")
        try start(remoteID)
        let monitor = ActivityMonitor(paths: paths) { s in
            if s.aggregate.mode == .working { started.fulfill() }
            if s.aggregate.mode == .completed { done.fulfill() }
        }
        monitor.start()
        defer { monitor.stop() }
        wait(for: [started], timeout: 4)
        try emit("[electron-message-handler] [desktop-notifications] received turn-complete conversationId=\(remoteID) turnId=\(turn)", 1)
        wait(for: [done], timeout: 5)
    }

    private func physical(_ url: URL) -> URL {
        ActivityStore.physicalRoot(url.deletingLastPathComponent()).appendingPathComponent(url.lastPathComponent)
    }

    func testSelectiveReadsAndDeadlineOnlyRefresh() throws {
        let log = physical(self.log)
        XCTAssertTrue(store.watches(log))
        XCTAssertFalse(store.watches(physical(catalog).appendingPathExtension("unused")))
        for suffix in ["", "-wal", "-journal"] {
            XCTAssertTrue(store.watches(URL(fileURLWithPath: physical(catalog).path + suffix)))
        }
        for path in ["state_5.sqlite-wal", "thread_history_2.sqlite", ".codex-global-state.sqlite"] {
            XCTAssertTrue(store.watches(physical(paths.codexDir.appendingPathComponent(path))))
        }
        for path in ["logs_2.sqlite-wal", "thread_history_1.sqlite-shm", "state_5.sqlite-shm", "memories_2.sqlite"] {
            XCTAssertFalse(store.watches(physical(paths.codexDir.appendingPathComponent(path))))
        }
        _ = store.refresh(now: now)
        XCTAssertNil(store.nextDeadline)
        try start(remoteID)
        XCTAssertEqual(store.refresh(changed: [], now: now).aggregate.mode, .idleReady)
        XCTAssertEqual(store.refresh(changed: [physical(catalog)], now: now).aggregate.mode, .idleReady)
        XCTAssertEqual(store.refresh(changed: [log], now: now).aggregate.mode, .working)
        XCTAssertEqual(store.nextDeadline, now + 600)
        try question(1)
        XCTAssertEqual(store.refresh(changed: [], now: now + 601).aggregate.mode, .idleReady)
        XCTAssertNil(store.nextDeadline)
        XCTAssertEqual(store.refresh(changed: [log], now: now + 602).aggregate.mode, .waitingForInput)
    }

    func testRemoteGracePeriodUsesCachedEvidence() throws {
        try catalogUpdate(2)
        try start(remoteID)
        XCTAssertEqual(store.refresh(now: now + 3).aggregate.mode, .working)
        XCTAssertEqual(store.nextDeadline, now + 8)
        try FileManager.default.removeItem(at: catalog)
        try FileManager.default.removeItem(at: activityState)
        XCTAssertEqual(store.refresh(changed: [], now: now + 7).aggregate.mode, .working)
        XCTAssertEqual(store.refresh(changed: [], now: now + 8).aggregate.mode, .completed)
        XCTAssertEqual(store.nextDeadline, now + 1202)
        XCTAssertEqual(store.refresh(changed: [], now: now + 1203).aggregate.mode, .idleReady)
        XCTAssertNil(store.nextDeadline)
    }

    func testCatalogEventCancelsPendingRemoteCompletion() throws {
        try catalogUpdate(2)
        try start(remoteID)
        _ = store.refresh(now: now + 3)
        try writeDB(catalog, "INSERT INTO active_chat_turns VALUES ('\(remoteID)')")
        let wal = URL(fileURLWithPath: physical(catalog).path + "-wal")
        XCTAssertEqual(store.refresh(changed: [wal], now: now + 4).aggregate.mode, .working)
        XCTAssertEqual(store.nextDeadline, now + 600)
        XCTAssertEqual(store.refresh(changed: [], now: now + 12).aggregate.mode, .working)
        try writeDB(catalog, "DELETE FROM active_chat_turns")
        XCTAssertEqual(store.refresh(changed: [wal], now: now + 13).aggregate.mode, .completed)
    }

    func testOpenWorkingAndWaitingUntilNextPhase() throws {
        try start(remoteID)
        let first = try XCTUnwrap(store.refresh(now: now).statuses.first)
        store.didOpen(first)
        XCTAssertEqual(store.refresh(changed: [], now: now).aggregate.mode, .idleReady)
        try heartbeat(remoteID, 1)
        XCTAssertEqual(store.refresh(changed: [physical(log)], now: now + 1).aggregate.mode, .idleReady)
        try question(2)
        let waiting = try XCTUnwrap(store.refresh(changed: [physical(log)], now: now + 2).statuses.first)
        XCTAssertEqual(waiting.mode, .waitingForInput)
        store.didOpen(waiting)
        try heartbeat(remoteID, 3)
        XCTAssertEqual(store.refresh(changed: [physical(log)], now: now + 3).aggregate.mode, .idleReady)
        try reply(4)
        XCTAssertEqual(store.refresh(changed: [physical(log)], now: now + 4).aggregate.mode, .working)
        try emit("[desktop-notifications] received turn-complete conversationId=\(remoteID) turnId=\(turn)", 5)
        let complete = try XCTUnwrap(store.refresh(changed: [physical(log)], now: now + 5).statuses.first)
        XCTAssertEqual(complete.mode, .completed)
        store.didOpen(complete)
        XCTAssertEqual(store.refresh(changed: [], now: now + 6).aggregate.mode, .idleReady)
        try start(remoteID, 7)
        XCTAssertEqual(store.refresh(changed: [physical(log)], now: now + 7).aggregate.mode, .working)
        store.didOpen(complete)
        XCTAssertEqual(store.refresh(changed: [], now: now + 8).aggregate.mode, .working)
    }

    func testOpenOneCompletedSessionLeavesOtherSideAlone() throws {
        let event = #"{"type":"event_msg","timestamp":"\#(TimeFormat.iso8601Millis(now))","payload":{"type":"task_complete"}}"#
        try Data((event+"\n").utf8).write(to: session)
        try emit("[desktop-notifications] received turn-complete conversationId=\(remoteID) turnId=\(turn)")
        let snapshot = store.refresh(now: now)
        let local = try XCTUnwrap(snapshot.statuses.first(where: { $0.sessionID == localID }))
        let remote = try XCTUnwrap(snapshot.statuses.first(where: { $0.sessionID == remoteID }))
        var left = DotBoard(), right = DotBoard()
        func draw(_ snap: MonitorSnapshot) {
            left.update(snap, requested: 3, pixels: 10, group: .local)
            right.update(snap, requested: 3, pixels: 10, group: .remote)
        }
        draw(snapshot)
        XCTAssertEqual(left.dots[0].signal, .done)
        XCTAssertEqual(right.dots[0].signal, .done)
        store.didOpen(local)
        draw(store.refresh(changed: [], now: now + 1))
        XCTAssertEqual(left.dots[0].signal, .idle)
        XCTAssertEqual(right.dots[0].signal, .done)
        store.didOpen(remote)
        draw(store.refresh(changed: [], now: now + 2))
        XCTAssertEqual(right.dots[0].signal, .idle)
        XCTAssertNil(store.nextDeadline)
    }

    func testEventStreamTracksNewDesktopLogAndLateCatalog() throws {
        let id = UUID().uuidString.lowercased()
        let idle = expectation(description: "Idle")
        let active = expectation(description: "Started")
        let cleared = expectation(description: "Opened")
        let result = expectation(description: "Finished")
        var didStart = false
        var row: AgentStatus?
        let monitor = ActivityMonitor(paths: paths) { snap in
            if snap.aggregate.mode == .working {
                didStart = true
                row = snap.statuses.first
                active.fulfill()
            } else if snap.aggregate.mode == .idleReady {
                (didStart ? cleared : idle).fulfill()
            } else if snap.aggregate.mode == .completed { result.fulfill() }
        }
        monitor.start()
        defer { monitor.stop() }
        wait(for: [idle], timeout: 3)
        try start(id)
        try writeDB(catalog, "INSERT INTO local_thread_catalog VALUES ('remote-control:one','\(id)','Test',0,NULL)")
        wait(for: [active], timeout: 4)
        monitor.didOpen(try XCTUnwrap(row))
        wait(for: [cleared], timeout: 2)
        try emit("[desktop-notifications] received turn-complete conversationId=\(id) turnId=\(turn)", 1)
        wait(for: [result], timeout: 4)
    }

    func testRemoteHoverDistinguishesApprovalFromQuestionThroughProgress() throws {
        func preview(_ time: Double) -> HoverSummary {
            var board = DotBoard()
            board.update(store.refresh(now: now + time), requested: 0, pixels: 10, group: .remote)
            return HoverSummary(group: .remote, board: board)
        }
        try start(remoteID)
        try emit("[desktop-notifications] received approval-request conversationId=\(remoteID) turnId=\(turn)", 1)
        try heartbeat(remoteID, 2)
        XCTAssertEqual(preview(3).rows.first?.reason, "Approval needed")
        try reply(4)
        try question(5)
        try heartbeat(remoteID, 6)
        XCTAssertEqual(preview(7).rows.first?.reason, "Answer needed")
        try emit("[desktop-notifications] show notification conversationId=\(remoteID) kind=approval", 8)
        XCTAssertEqual(preview(9).rows.first?.reason, "Approval needed")
        try reply(10)
        XCTAssertEqual(preview(11).rows.first?.signal, .working)
    }

    func testLateHostAfterTwoMinutesMatchesFreshLaunch() throws {
        let id = UUID().uuidString.lowercased()
        try start(id)
        try question(1, thread: id)
        XCTAssertTrue(store.refresh(now: now + 2).statuses.isEmpty)
        // An unrelated log event arrives before the catalog finally catches up.
        _ = store.refresh(changed: [physical(log)], now: now + 130)
        try writeDB(catalog, "INSERT INTO local_thread_catalog VALUES ('ssh:host','\(id)','Late',0,NULL)")
        try writeDB(catalog, "INSERT INTO local_thread_catalog_hosts VALUES ('ssh:host','ssh')")
        let live = store.refresh(changed: [physical(catalog)], now: now + 150)
        let fresh = ActivityStore(paths: paths).refresh(now: now + 150)
        XCTAssertEqual(fresh.aggregate.mode, .waitingForInput)
        XCTAssertEqual(live.statuses, fresh.statuses)
    }

    func testOpenedRemoteNewTurnAndProgressArriveTogether() throws {
        try start(remoteID)
        try heartbeat(remoteID, 1)
        store.didOpen(try XCTUnwrap(store.refresh(now: now + 2).statuses.first))
        try heartbeat(remoteID, 3)
        XCTAssertEqual(store.refresh(changed: [physical(log)], now: now + 4).aggregate.mode, .idleReady)
        try start(remoteID, 5)
        try emit("[host-app-server-manager] Reasoning summary part added threadId=\(remoteID) turnId=\(UUID().uuidString)", 6)
        let live = store.refresh(changed: [physical(log)], now: now + 7)
        XCTAssertEqual(live.aggregate.mode, .working)
        XCTAssertEqual(live.statuses, ActivityStore(paths: paths).refresh(now: now + 7).statuses)
    }

    func testNotificationHostBeforeCatalogHasAClickableRemoteRow() throws {
        let id = UUID().uuidString.lowercased()
        let parts = ["profile","account","ssh:demo",id,turn,"request"]
        let token = String(decoding: try JSONEncoder().encode(parts), as: UTF8.self)
        try emit("[desktop-notifications] forward show kind=question notificationId=async-question-\(token)")
        let snap = store.refresh(now: now + 1)
        XCTAssertEqual(snap.aggregate.mode, .waitingForInput)
        XCTAssertEqual(snap.statuses.first?.desktopThread?.hostID, "ssh:demo")
        XCTAssertNotNil(snap.statuses.first?.codexThreadURL)
    }

    func testRecentlyObservedRemoteTurnWithoutStartLog() throws {
        try catalogUpdate(0)
        try writeDB(catalog, """
            ALTER TABLE active_chat_turns ADD COLUMN observed_at_ms INTEGER;
            INSERT INTO active_chat_turns VALUES ('\(remoteID)',\(Int(now.timeIntervalSince1970) * 1000)),
               ('\(localID)',\(Int(now.timeIntervalSince1970) * 1000));
            """)
        let snap = store.refresh(now: now + 1)
        XCTAssertEqual(snap.statuses.map(\.sessionID), [remoteID])
        XCTAssertEqual(snap.aggregate.mode, .working)
        try question(2)
        XCTAssertEqual(store.refresh(changed: [physical(log)], now: now + 3).aggregate.mode, .waitingForInput)
        try emit("[desktop-notifications] received turn-complete conversationId=\(remoteID) turnId=\(turn)", 4)
        XCTAssertEqual(store.refresh(changed: [physical(log)], now: now + 5).aggregate.mode, .completed)
        XCTAssertEqual(store.refresh(changed: [physical(catalog)], now: now + 6).aggregate.mode, .completed)
    }

    func testDesktopLogTruncatedAndRefilledBeyondCursor() throws {
        try start(remoteID)
        XCTAssertEqual(store.refresh(now: now).aggregate.mode, .working)
        let file = try FileHandle(forWritingTo: log)
        defer { try? file.close() }
        try file.truncate(atOffset: 0)
        let line = "\(TimeFormat.iso8601Millis(now + 1)) info [desktop-notifications] received turn-complete conversationId=\(remoteID) turnId=\(turn)\n"
        try file.write(contentsOf: Data((line + String(repeating: "extra\n", count: 20)).utf8))
        let live = store.refresh(changed: [physical(log)], now: now + 2)
        XCTAssertEqual(live.aggregate.mode, .completed)
        XCTAssertEqual(live.statuses, ActivityStore(paths: paths).refresh(now: now + 2).statuses)
    }

    func testBusyCatalogRecoversWithoutNewWritesOrManualRefresh() throws {
        try start(remoteID)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(catalog.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "BEGIN EXCLUSIVE", nil, nil, nil), SQLITE_OK)
        let unavailable = expectation(description: "Initial read locked")
        let active = expectation(description: "Recovered after writer unlocks")
        var initial = true
        let monitor = ActivityMonitor(paths: paths) { snap in
            if initial {
                initial = false
                XCTAssertTrue(snap.statuses.isEmpty)
                unavailable.fulfill()
            } else if snap.aggregate.mode == .working {
                active.fulfill()
            }
        }
        monitor.start()
        defer { monitor.stop() }
        wait(for: [unavailable], timeout: 3)
        XCTAssertEqual(sqlite3_exec(db, "COMMIT", nil, nil, nil), SQLITE_OK)
        wait(for: [active], timeout: 3)
    }

    func testActiveCatalogIgnoresExpiredObservationsAndLocalThreads() throws {
        try catalogUpdate(0)
        try writeDB(catalog, """
            ALTER TABLE active_chat_turns ADD COLUMN observed_at_ms INTEGER;
            INSERT INTO active_chat_turns VALUES ('\(remoteID)',\(Int(now.timeIntervalSince1970 - 610) * 1000)),
               ('\(localID)',\(Int(now.timeIntervalSince1970) * 1000));
            """)
        XCTAssertTrue(store.refresh(now: now).statuses.isEmpty)
    }

    func testReplacedCatalogAndSplitDesktopLineWithoutRelaunch() throws {
        let id = UUID().uuidString.lowercased()
        try start(id)
        XCTAssertTrue(store.refresh(now: now).statuses.isEmpty)
        let new = catalog.appendingPathExtension("new")
        try writeDB(new, """
            CREATE TABLE local_thread_catalog_hosts(host_id TEXT PRIMARY KEY,host_kind TEXT);
            CREATE TABLE local_thread_catalog(host_id TEXT,thread_id TEXT,display_title TEXT,missing_candidate INT,thread_source TEXT);
            INSERT INTO local_thread_catalog_hosts VALUES ('ssh:host','ssh');
            INSERT INTO local_thread_catalog VALUES ('ssh:host','\(id)','New',0,NULL);
            """)
        _ = try FileManager.default.replaceItemAt(catalog, withItemAt: new)
        let live = store.refresh(changed: [physical(catalog)], now: now + 1)
        XCTAssertEqual(live.aggregate.mode, .working)
        let f = try FileHandle(forWritingTo: log)
        defer { try? f.close() }
        try f.seekToEnd()
        try f.write(contentsOf: Data("\(TimeFormat.iso8601Millis(now + 2)) info [desktop-notifications] received ".utf8))
        XCTAssertEqual(store.refresh(changed: [physical(log)], now: now + 3).aggregate.mode, .working)
        try f.write(contentsOf: Data("question conversationId=\(id) turnId=\(turn)\n".utf8))
        XCTAssertEqual(store.refresh(changed: [physical(log)], now: now + 4).aggregate.mode, .waitingForInput)
    }
}
