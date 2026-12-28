import Foundation
import SQLite3
import SidePulseCore

extension AgentStatus {
    /// A remote conversation must always be opened on the host that reported it.
    public var codexThreadURL: URL? {
        guard let sessionID, let id = UUID(uuidString: sessionID),
              id.uuidString.lowercased() == sessionID.lowercased() else { return nil }
        var link = URLComponents()
        link.scheme = "codex"
        link.host = "threads"
        link.path = "/" + id.uuidString.lowercased()
        switch provider {
        case "codex":
            guard desktopThread == nil || desktopThread?.hostID == "local" else { return nil }
        case "codex-remote":
            guard let host = desktopThread?.hostID, DesktopThread.isRemoteHost(host) else { return nil }
            link.queryItems = [URLQueryItem(name: "hostId", value: host)]
            // URLSearchParams in the desktop app treats a literal plus as a space.
            link.percentEncodedQuery = link.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        default: return nil
        }
        return link.url
    }
}

private extension DesktopThread {
    static func isRemoteHost(_ id: String) -> Bool {
        ["remote-control:", "ssh:", "wsl:"].contains { id.hasPrefix($0) && id.count > $0.count }
            && id.rangeOfCharacter(from: .controlCharacters) == nil
    }
}

/// A short read on an existing database. Each statement observes the writer's latest WAL commit.
private struct ReadOnlyDatabase {
    let url: URL

    @discardableResult
    func query(_ sql: String, _ row: (OpaquePointer) -> Void) -> Bool {
        var file = stat()
        guard lstat(url.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG else { return false }
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.path, &connection, flags, nil) == SQLITE_OK else { return false }
        sqlite3_busy_timeout(connection, 25)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            row(statement)
            result = sqlite3_step(statement)
        }
        return result == SQLITE_DONE
    }

    static func text(_ row: OpaquePointer, _ index: Int32) -> String? {
        sqlite3_column_text(row, index).map { String(cString: $0) }
    }
}

struct DesktopEvent {
    enum Kind: Equatable { case start, progress, waiting, reply, done, failed, interrupted, resumeEnd }
    let thread: String
    let turn: String?
    let time: Date
    let kind: Kind

    // Use only event labels and identifiers. An item finishing is a heartbeat within the turn.
    static func parse(_ bytes: Data) -> DesktopEvent? {
        guard bytes.count > 45 else { return nil }
        let prefix = String(decoding: bytes.prefix(160), as: UTF8.self)
        let isResponse = prefix.contains(" [AppServerConnection] response_routed ")
        let isManager = prefix.contains(" [host-app-server-manager] ")
        let received = prefix.contains(" [desktop-notifications] received ")
        let shown = prefix.contains(" [desktop-notifications] show notification ") ||
                    prefix.contains(" [desktop-notifications] forward show ")
        guard isResponse || isManager || received || shown else { return nil }
        let line = String(decoding: bytes, as: UTF8.self)
        func field(_ key: String) -> String? {
            guard let pos = line.range(of: " " + key + "=") else { return nil }
            return String(line[pos.upperBound...].prefix { !$0.isWhitespace })
        }
        func id(_ key: String) -> String? {
            guard let value = field(key), UUID(uuidString: value) != nil else { return nil }
            return value.lowercased()
        }
        let kind: Kind
        var thread = id("threadId") ?? id("conversationId")
        var turn = id("turnId") ?? id("latestTurnId")
        if isResponse {
            if let error = field("errorCode"), error != "null" { return nil }
            switch field("method") {
            case "turn/start": kind = .start
            case "turn/interrupt": kind = .interrupted
            case "turn/steer": kind = .reply
            default: return nil
            }
        } else if isManager && (prefix.contains("] Reasoning summary item completed ") ||
                                prefix.contains("] Reasoning summary part added ")) {
            kind = .progress
        } else if isManager && prefix.contains("] maybe_resume_success ") {
            switch field("latestTurnStatus") {
            case "inProgress": kind = .progress
            case "completed", "interrupted", "failed": kind = .resumeEnd
            default: return nil
            }
        } else if shown {
            switch field("kind") {
            case "turn-complete": kind = .done
            case "turn-interrupted": kind = .interrupted
            case "turn-failed": kind = .failed
            case "question", "request-user-input", "approval-request", "approval": kind = .waiting
            default: return nil
            }
            // Renderer events have conversationId. The notification service may only
            // have a structured ID, including the original thread and turn UUIDs.
            let marker = kind == .waiting ? "async-question-" : "turn-"
            if thread == nil, let token = field("notificationId"), token.hasPrefix(marker),
               token.utf8.count < 4096,
               let parts = try? JSONSerialization.jsonObject(with: Data(token.dropFirst(marker.count).utf8)) as? [String],
               parts.count >= 5, UUID(uuidString: parts[3]) != nil, UUID(uuidString: parts[4]) != nil {
                thread = parts[3].lowercased()
                turn = parts[4].lowercased()
            }
        } else if received {
            if prefix.contains("received turn-complete ") { kind = .done }
            else if prefix.contains("received turn-failed ") { kind = .failed }
            else if prefix.contains("received turn-interrupted ") { kind = .interrupted }
            else if prefix.contains("received approval-request ") || prefix.contains("received request-user-input ") ||
                    prefix.contains("received question ") {
                kind = .waiting
            } else if prefix.contains("received user-input-response ") || prefix.contains("received approval-resolved ") {
                kind = .reply
            } else { return nil }
        } else { return nil }
        guard let thread,
              let time = TimeFormat.parse(String(prefix.prefix { $0 != " " })) else { return nil }
        return DesktopEvent(thread: thread, turn: turn, time: time, kind: kind)
    }
}

/// Remote turns do not have a rollout on this Mac. Only desktop events tied to a remote host count.
final class CodexDesktop {
    private let home: URL
    private let sessions: URL
    private let logs: URL
    private var cursors = [URL: LineTail]()
    private var signals = [String: DesktopEvent]()
    private var acknowledgements = [String: Date]()
    private var remote = [String: DesktopThread]()
    private(set) var localThreads = [String: DesktopThread]()
    private var local = Set<String>()
    private var lastCatalog = Date.distantPast
    private var lastDirectories = Date.distantPast
    private var localState: URL?
    private var history: URL?
    private var logURLs: [URL] = []
    private var pending = [String: DesktopEvent]()
    private(set) var recentPaths = Set<URL>()
    private(set) var localChanges: [HookEvent] = []
    private(set) var remoteStatuses: [AgentStatus] = []
    private let calendar = Calendar(identifier: .gregorian)

    init(paths: SidePulsePaths) {
        home = paths.codexDir
        sessions = ActivityStore.physicalRoot(home.appendingPathComponent("sessions"))
        logs = paths.home.appendingPathComponent("Library/Logs/com.openai.codex")
    }

    func refresh(now: Date, force: Bool) {
        if force || abs(now.timeIntervalSince(lastDirectories)) >= 10 {
            findSources(now: now)
            lastDirectories = now
        }
        readLocal(now: now)
        var events: [DesktopEvent] = []
        for url in logURLs {
            var cursor = cursors.removeValue(forKey: url) ?? LineTail()
            cursor.read(url: url, now: now, limit: 4 << 20) { line in
                guard let event = DesktopEvent.parse(line), (-60...3600).contains(now.timeIntervalSince(event.time))
                else { return }
                events.append(event)
            }
            cursors[url] = cursor
        }
        let observed = Set(events.map(\.thread)).union(signals.keys).union(pending.keys)
            .union(localChanges.compactMap(\.sessionID))
        if !observed.isEmpty && (force || abs(now.timeIntervalSince(lastCatalog)) >= 10 ||
            events.contains(where: { remote[$0.thread] == nil && !local.contains($0.thread) })) {
            readCatalog(observed: observed)
            lastCatalog = now
        }
        events.append(contentsOf: pending.values)
        pending.removeAll(keepingCapacity: true)
        for event in events.sorted(by: { $0.time < $1.time }) {
            guard !local.contains(event.thread) else { continue }
            guard remote[event.thread] != nil else {
                if now.timeIntervalSince(event.time) < 120 { Self.accept(event, into: &pending) }
                continue
            }
            Self.accept(event, into: &signals)
        }
        signals = signals.filter { now.timeIntervalSince($0.value.time) <= 3600 }
        reconcileRemoteCompletions(now: now)
        acknowledgements = acknowledgements.filter { signals[$0.key]?.time == $0.value }
        remoteStatuses = signals.values.compactMap { event in
            guard let thread = remote[event.thread], !local.contains(event.thread),
                  acknowledgements[event.thread] != event.time else { return nil }
            let mode: AgentMode
            switch event.kind {
            case .start, .progress, .reply:
                guard now.timeIntervalSince(event.time) <= 600 else { return nil }
                mode = .working
            case .waiting: mode = .waitingForInput
            case .done: mode = .completed
            case .failed: mode = .blockedError
            case .interrupted, .resumeEnd: return nil
            }
            let label = thread.title.isEmpty ? String(event.thread.prefix(8)) : thread.title
            var status = AgentStatus(provider: "codex-remote", agentID: "codex-remote:session:" + event.thread,
                                     displayName: label, mode: mode, updatedAt: event.time, eventName: "DesktopTurn",
                                     sessionID: event.thread, origin: "Codex Remote")
            status.desktopThread = thread
            return status
        }
    }

    func acknowledge(_ row: AgentStatus) {
        if let id = row.sessionID, row.mode == .completed, signals[id]?.time == row.updatedAt {
            acknowledgements[id] = row.updatedAt
        }
    }

    private static func accept(_ event: DesktopEvent, into signals: inout [String: DesktopEvent]) {
        let old = signals[event.thread]
        // A steer is evidence of a user response only for an outstanding request.
        if event.kind == .reply && old?.kind != .waiting { return }
        if let old {
            guard event.time >= old.time else { return }
            let differentTurn = old.turn != nil && event.turn != nil && old.turn != event.turn
            if differentTurn && [.done, .failed, .interrupted, .resumeEnd, .reply].contains(event.kind) { return }
            if [.done, .interrupted, .failed, .resumeEnd].contains(old.kind) && !differentTurn {
                // Duplicate notifications and delayed progress must not revive a
                // finished turn, reset its completion time or undo Clear Completed.
                if [.progress, .waiting, .reply].contains(event.kind) || old.kind == event.kind { return }
            }
            if [.done, .interrupted, .failed, .resumeEnd].contains(event.kind), event.turn == nil {
                guard event.kind != .resumeEnd || [.start, .progress, .waiting].contains(old.kind) else { return }
                signals[event.thread] = DesktopEvent(thread: event.thread, turn: old.turn,
                                                      time: event.time, kind: event.kind)
                return
            }
            // Async questions allow background reasoning and reconnects while the
            // user is deciding. Neither is an answer, even if both occur in one poll.
            if old.kind == .waiting && event.kind == .progress && !differentTurn {
                signals[event.thread] = DesktopEvent(thread: event.thread, turn: old.turn ?? event.turn,
                                                      time: event.time, kind: .waiting)
                return
            }
            if event.kind == .reply {
                // Store the resulting progress so a delayed host catalog can replay it
                // without needing to see the original question a second time.
                signals[event.thread] = DesktopEvent(thread: event.thread, turn: event.turn ?? old.turn,
                                                      time: event.time, kind: .progress)
                return
            }
            if event.kind == .waiting && event.turn == nil && [.start, .progress, .waiting].contains(old.kind) {
                signals[event.thread] = DesktopEvent(thread: event.thread, turn: old.turn,
                                                      time: event.time, kind: .waiting)
                return
            }
        }
        if event.kind == .resumeEnd {
            // Opening an old, completed conversation must never create a fresh green dot.
            guard let old, [.start, .progress, .waiting].contains(old.kind) else { return }
        }
        signals[event.thread] = event
    }

    /// A foreground conversation may finish without a desktop notification. Only
    /// infer completion when an updated catalog row and both activity sources agree.
    private func reconcileRemoteCompletions(now: Date) {
        let candidates = signals.filter { _, event in
            [.start, .progress, .waiting].contains(event.kind) && now.timeIntervalSince(event.time) >= 6
        }
        guard !candidates.isEmpty else { return }
        let catalog = ReadOnlyDatabase(url: home.appendingPathComponent("sqlite/codex.db"))
        // DesktopEvent.parse validates every thread ID as a UUID.
        let ids = candidates.keys.map { "'\($0)'" }.joined(separator: ",")
        var finished = [String: Date]()
        let read = catalog.query("""
            SELECT thread_id, source_updated_at FROM local_thread_catalog
            WHERE thread_id IN (\(ids)) AND missing_candidate=0 AND host_id != 'local'
              AND source_updated_at > source_recency_at AND source_recency_at > 0
            """) { row in
            guard let id = ReadOnlyDatabase.text(row, 0)?.lowercased(), let event = candidates[id] else { return }
            let stamp = Date(timeIntervalSince1970: sqlite3_column_double(row, 1))
            // Allow the activity lists to catch up with the catalog. Never settle a
            // newer turn using the timestamp of the previous one.
            guard stamp >= event.time, now.timeIntervalSince(stamp) >= 6 else { return }
            finished[id] = stamp
        }
        guard read, !finished.isEmpty else { return }
        guard catalog.query("SELECT thread_id FROM active_chat_turns", { row in
            if let id = ReadOnlyDatabase.text(row, 0) { finished[id.lowercased()] = nil }
        }), !finished.isEmpty, let activity = activityMap() else { return }
        for (id, stamp) in finished where activity[id] == nil {
            guard let event = candidates[id] else { continue }
            signals[id] = DesktopEvent(thread: id, turn: event.turn, time: stamp, kind: .done)
        }
    }

    private func findSources(now: Date) {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: home.path)) ?? []
        func latest(_ prefix: String) -> URL? {
            let versions = names.compactMap { name -> Int? in
                guard name.hasPrefix(prefix), name.hasSuffix(".sqlite") else { return nil }
                return Int(name.dropFirst(prefix.count).dropLast(7))
            }
            return versions.max().map { home.appendingPathComponent("\(prefix)\($0).sqlite") }
        }
        localState = latest("state_")
        history = latest("thread_history_")
        var directories = Set<URL>()
        for zone in [TimeZone.current, TimeZone.gmt] {
            var cal = calendar
            cal.timeZone = zone
            for day in [now, now - 86400] {
                let c = cal.dateComponents([.year, .month, .day], from: day)
                directories.insert(logs.appendingPathComponent(String(format: "%04d/%02d/%02d", c.year!, c.month!, c.day!)))
            }
        }
        logURLs = directories.flatMap { dir -> [URL] in
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []).filter { url in
                guard url.lastPathComponent.hasPrefix("codex-desktop-"), url.pathExtension == "log",
                      let stamp = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
                return now.timeIntervalSince(stamp) <= 3700
            }
        }
        cursors = cursors.filter { logURLs.contains($0.key) }
    }

    // An unavailable or unrecognized snapshot cannot establish that a turn ended.
    private func activityMap() -> [String: String]? {
        let db = ReadOnlyDatabase(url: home.appendingPathComponent(".codex-global-state.sqlite"))
        var result: [String: String]?
        let read = db.query("SELECT value FROM settings WHERE key='thread-user-activity-times-v1'") { row in
            guard let text = ReadOnlyDatabase.text(row, 0),
                  let map = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
            var hosts = [String: String]()
            for key in map.keys {
                guard let parts = try? JSONSerialization.jsonObject(with: Data(key.utf8)) as? [String],
                      parts.count == 2 else { return }
                let id = parts[1].lowercased()
                guard UUID(uuidString: id) != nil else { continue }
                if hosts[id] != "local" { hosts[id] = parts[0] }
            }
            result = hosts
        }
        return read ? result : nil
    }

    private func readCatalog(observed: Set<String>) {
        var found = [String: DesktopThread]()
        var here = Set<String>()
        ReadOnlyDatabase(url: home.appendingPathComponent("sqlite/codex.db")).query("""
            SELECT t.thread_id,h.host_kind,t.display_title,t.host_id
            FROM local_thread_catalog t JOIN local_thread_catalog_hosts h ON h.host_id=t.host_id
            WHERE t.missing_candidate=0 AND h.host_kind IN ('local','remote-control','ssh','wsl')
            AND COALESCE(t.thread_source, 'user') != 'internal'
            """) { row in
            guard let id = ReadOnlyDatabase.text(row, 0)?.lowercased(), observed.contains(id),
                  let host = ReadOnlyDatabase.text(row, 3) else { return }
            let thread = DesktopThread(hostID: host, title: String((ReadOnlyDatabase.text(row, 2) ?? "").prefix(100)))
            if ReadOnlyDatabase.text(row, 1) == "local" {
                here.insert(id)
                localThreads[id] = thread
            } else { found[id] = thread }
        }
        // Fresh remote threads can appear in the activity map before the catalog synchronizes.
        for (id, host) in activityMap() ?? [:] where observed.contains(id) {
            if host == "local" { here.insert(id) }
            if DesktopThread.isRemoteHost(host), found[id] == nil {
                found[id] = DesktopThread(hostID: host, title: "")
            }
        }
        remote.merge(found) { _, new in new }
        local.formUnion(here)
        remote = remote.filter { observed.contains($0.key) }
        localThreads = localThreads.filter { observed.contains($0.key) }
        local.formIntersection(observed)
    }

    private func readLocal(now: Date) {
        recentPaths.removeAll(keepingCapacity: true)
        localChanges.removeAll(keepingCapacity: true)
        guard let localState else { return }
        let cutoff = Int(now.timeIntervalSince1970) - 3700
        var known = [String: String]()
        ReadOnlyDatabase(url: localState).query("""
            SELECT id,rollout_path,cwd FROM threads WHERE archived=0 AND updated_at >= \(cutoff)
            AND COALESCE(thread_source,'user')='user' ORDER BY updated_at DESC LIMIT 128
            """) { row in
            guard let id = ReadOnlyDatabase.text(row, 0), UUID(uuidString: id) != nil else { return }
            known[id] = ReadOnlyDatabase.text(row, 2) ?? ""
            guard let file = ReadOnlyDatabase.text(row, 1), file.hasPrefix("/") else { return }
            let input = URL(fileURLWithPath: file)
            let url = ActivityStore.physicalRoot(input.deletingLastPathComponent()).appendingPathComponent(input.lastPathComponent)
            if url.path.hasPrefix(sessions.path + "/"), url.lastPathComponent.hasPrefix("rollout-"),
               url.pathExtension == "jsonl" { recentPaths.insert(url) }
        }
        local.formUnion(known.keys)
        guard let history, !known.isEmpty else { return }
        let ids = known.keys.map { "'\($0)'" }.joined(separator: ",")
        ReadOnlyDatabase(url: history).query("""
            SELECT thread_id,status,started_at,completed_at FROM thread_turns t WHERE thread_id IN (\(ids))
            AND rollout_ordinal=(SELECT MAX(rollout_ordinal) FROM thread_turns WHERE thread_id=t.thread_id)
            """) { row in
            guard let id = ReadOnlyDatabase.text(row, 0), let cwd = known[id] else { return }
            let event: String
            switch ReadOnlyDatabase.text(row, 1) {
            case "inProgress": event = "UserPromptSubmit"
            case "completed": event = "Stop"
            case "failed": event = "StopFailure"
            case "interrupted": event = "Interrupt"
            default: return
            }
            let time = Date(timeIntervalSince1970: sqlite3_column_double(row, event == "UserPromptSubmit" ? 2 : 3))
            guard (-60...3600).contains(now.timeIntervalSince(time)) else { return }
            localChanges.append(HookEvent(provider: "codex", loggedAt: time, eventName: event,
                                          raw: [:], sessionID: id, cwd: cwd))
        }
    }
}
