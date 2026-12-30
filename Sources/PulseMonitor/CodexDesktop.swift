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

/// Reuse the page cache on the monitor queue, but never hold a read transaction
/// between events. A replacement database at the same path needs a new handle.
private final class ReadOnlyDatabase {
    let url: URL
    private var connection: OpaquePointer?
    private var statement: OpaquePointer?
    private var preparedSQL: String?
    private var inode: ino_t = 0
    private(set) var busy = false

    init(url: URL) { self.url = url }
    deinit { close() }

    private func close() {
        sqlite3_finalize(statement)
        statement = nil
        preparedSQL = nil
        sqlite3_close(connection)
        connection = nil
    }

    @discardableResult
    func query(_ sql: String, since: Int64?, _ row: (OpaquePointer) -> Void) -> Bool {
        busy = false
        var file = stat()
        guard lstat(url.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG else { return false }
        if connection == nil || inode != file.st_ino {
            close()
            let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
            guard sqlite3_open_v2(url.path, &connection, flags, nil) == SQLITE_OK else {
                sqlite3_close(connection)
                connection = nil
                return false
            }
            inode = file.st_ino
            sqlite3_busy_timeout(connection, 25)
        }
        defer {
            let rc = sqlite3_errcode(connection)
            busy = rc == SQLITE_BUSY || rc == SQLITE_LOCKED
            // Reset releases the read lock immediately, even after a failed step.
            sqlite3_reset(statement)
        }
        if sql != preparedSQL {
            sqlite3_finalize(statement)
            statement = nil
            preparedSQL = nil
            guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { return false }
            preparedSQL = sql
        }
        guard let statement else { return false }
        if let since, sqlite3_bind_int64(statement, 1, since) != SQLITE_OK { return false }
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
    var isApproval = false
    var hostHint: String?

    private static let response = Data(" [AppServerConnection] response_routed ".utf8)
    private static let turnMethod = Data(" method=turn/".utf8)
    private static let manager = Data(" [host-app-server-manager] ".utf8)
    private static let notification = Data(" [desktop-notifications] ".utf8)

    // Use only event labels and identifiers. An item finishing is a heartbeat within the turn.
    static func parse(_ bytes: Data) -> DesktopEvent? {
        guard bytes.count > 45 else { return nil }
        // Reject unrelated RPC traffic before decoding full lines or searching
        // arbitrary response text for fields.
        let head = bytes.prefix(160)
        let isResponse = head.range(of: response) != nil
        if isResponse && bytes.range(of: turnMethod) == nil { return nil }
        let isManager = head.range(of: manager) != nil
        guard isResponse || isManager || head.range(of: notification) != nil else { return nil }
        let prefix = String(decoding: head, as: UTF8.self)
        let received = prefix.contains(" [desktop-notifications] received ")
        let shown = prefix.contains(" [desktop-notifications] show notification ") ||
                    prefix.contains(" [desktop-notifications] forward show ")
        guard isResponse || isManager || received || shown else { return nil }
        let line = String(decoding: bytes, as: UTF8.self)
        func field(_ key: String) -> String? {
            guard let pos = line.range(of: " " + key + "=", options: .literal) else { return nil }
            return String(line[pos.upperBound...].prefix { !$0.isWhitespace })
        }
        func id(_ key: String) -> String? {
            guard let value = field(key), UUID(uuidString: value) != nil else { return nil }
            return value.lowercased()
        }
        let kind: Kind
        var isApproval = false
        var hostHint = field("hostId")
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
            case "question", "request-user-input": kind = .waiting
            case "approval-request", "approval": kind = .waiting; isApproval = true
            default: return nil
            }
            // Renderer events have conversationId. The notification service may only
            // have a structured ID, including the original thread and turn UUIDs.
            let marker = kind == .waiting ? "async-question-" : "turn-"
            if let token = field("notificationId"), token.hasPrefix(marker),
               token.utf8.count < 4096,
               let parts = try? JSONSerialization.jsonObject(with: Data(token.dropFirst(marker.count).utf8)) as? [String],
               parts.count >= 5, UUID(uuidString: parts[3]) != nil, UUID(uuidString: parts[4]) != nil,
               thread == nil || thread == parts[3].lowercased(), turn == nil || turn == parts[4].lowercased() {
                thread = parts[3].lowercased()
                turn = parts[4].lowercased()
                hostHint = parts[2]
            }
        } else if received {
            if prefix.contains("received turn-complete ") { kind = .done }
            else if prefix.contains("received turn-failed ") { kind = .failed }
            else if prefix.contains("received turn-interrupted ") { kind = .interrupted }
            else if prefix.contains("received approval-request ") || prefix.contains("received request-user-input ") ||
                    prefix.contains("received question ") {
                kind = .waiting
                isApproval = prefix.contains("received approval-request ")
            } else if prefix.contains("received user-input-response ") || prefix.contains("received approval-resolved ") {
                kind = .reply
            } else { return nil }
        } else { return nil }
        guard let thread,
              let time = TimeFormat.parse(String(prefix.prefix { $0 != " " })) else { return nil }
        return DesktopEvent(thread: thread, turn: turn, time: time, kind: kind, isApproval: isApproval,
                            hostHint: hostHint.flatMap { DesktopThread.isRemoteHost($0) ? $0 : nil })
    }
}

/// Remote turns do not have a rollout on this Mac. Only desktop events tied to a remote host count.
final class CodexDesktop {
    private let home: URL
    private let sessions: URL
    private let logs: URL
    private var cursors = [URL: LineTail]()
    private var signals = [String: DesktopEvent]()
    private var phaseStart = [String: Date]()
    private var acknowledgements = [String: Date]()
    private var remote = [String: DesktopThread]()
    private(set) var localThreads = [String: DesktopThread]()
    private var local = Set<String>()
    private var known = [String: String]()
    private var activeHosts: [String: String]?
    private var inactiveUpdates = [String: Date]()
    private var catalogIDs = Set<String>()
    private var localState: URL?
    private var history: URL?
    private var logURLs: [URL] = []
    private var pending = [String: DesktopEvent]()
    private var databases = [URL: ReadOnlyDatabase]()
    private(set) var busyFiles = Set<URL>()

    @discardableResult
    private func read(_ url: URL, since: Int64? = nil, _ sql: String, _ row: (OpaquePointer) -> Void) -> Bool {
        let db = databases[url] ?? ReadOnlyDatabase(url: url)
        databases[url] = db
        let success = db.query(sql, since: since, row)
        if db.busy { busyFiles.insert(url) }
        return success
    }
    private(set) var recentPaths = Set<URL>()
    private(set) var localChanges: [HookEvent] = []
    private(set) var remoteStatuses: [AgentStatus] = []
    private let calendar = Calendar(identifier: .gregorian)

    init(paths: SidePulsePaths) {
        home = ActivityStore.physicalRoot(paths.codexDir)
        sessions = ActivityStore.physicalRoot(home.appendingPathComponent("sessions"))
        logs = ActivityStore.physicalRoot(paths.home.appendingPathComponent("Library/Logs/com.openai.codex"))
    }

    var roots: [URL] { [home, logs] }

    private var dbSources = [URL: Source]()
    var watchedFiles: Set<URL> { Set(dbSources.keys).union(cursors.keys) }

    enum Source: Hashable {
        case log(URL), state, history, catalog, activity, versions
    }

    // Ignore unrelated Codex files, including SQLite shared-memory lock traffic.
    func source(for url: URL) -> Source? {
        if let cached = dbSources[url] { return cached }
        if cursors[url] != nil { return .log(url) }
        let name = url.lastPathComponent
        if name.hasPrefix("codex-desktop-"), name.hasSuffix(".log"), url.path.hasPrefix(logs.path + "/") {
            return .log(url)
        }
        let path = Self.databasePath(url.path)
        if path == home.path + "/sqlite/codex.db" { return .catalog }
        if path == home.path + "/.codex-global-state.sqlite" { return .activity }
        guard path.hasSuffix(".sqlite"), url.deletingLastPathComponent().path == home.path else { return nil }
        if name.hasPrefix("state_") { return path == localState?.path ? .state : .versions }
        if name.hasPrefix("thread_history_") { return path == history?.path ? .history : .versions }
        return nil
    }

    static func databasePath(_ path: String) -> String {
        for suffix in ["-wal", "-journal"] where path.hasSuffix(suffix) {
            return String(path.dropLast(suffix.count))
        }
        return path
    }

    /// nil is an explicit scan. A deadline passes an empty set and only ages cached events.
    func refresh(now: Date, changed: Set<Source>?) {
        let full = changed == nil
        let changes = changed ?? []
        busyFiles.removeAll(keepingCapacity: true)
        if full { findSources(now: now) }
        else if changes.contains(.versions) { findLocalDatabases() }
        let updateState = full || changes.contains(.versions) || changes.contains(.state)
        let oldKnown = known
        if updateState { readState(now: now) }
        if full || changes.contains(.versions) || changes.contains(.history) || oldKnown != known {
            readHistory(now: now)
        }
        let changedLogs = changes.compactMap { if case .log(let url) = $0 { return url }; return nil }
        if full || !changedLogs.isEmpty {
            cursors = cursors.filter { now.timeIntervalSince($0.value.touched) < 3700 }
        }
        var events: [DesktopEvent] = []
        for url in full ? logURLs : changedLogs {
            var cursor = cursors.removeValue(forKey: url) ?? LineTail()
            cursor.read(url: url, now: now, limit: 4 << 20, followLog: true) { line in
                guard let event = DesktopEvent.parse(line), (-60...3600).contains(now.timeIntervalSince(event.time))
                else { return }
                events.append(event)
            }
            cursors[url] = cursor
        }
        // A reconnected host can publish an active turn before a log entry.
        // Only a newer start can replace a prior result. Never override a
        // pending question or a delivery from the current batch.
        if full || changes.contains(.catalog) {
            let logged = Set(events.map(\.thread))
            for event in activeTurns(now: now) where !logged.contains(event.thread) && pending[event.thread] == nil {
                if let old = signals[event.thread] {
                    guard event.time > old.time, [.done, .interrupted, .resumeEnd, .failed].contains(old.kind) else { continue }
                }
                events.append(event)
            }
        }
        let observed = Set(events.map(\.thread)).union(signals.keys).union(pending.keys)
            .union(localChanges.compactMap(\.sessionID))
        if !observed.isEmpty && (full || !changes.isEmpty) {
            let missing = !observed.isSubset(of: catalogIDs)
            let catalogChanged = full || missing || changes.contains(.catalog)
            let activityChanged = full || missing || changes.contains(.activity)
            if activityChanged { activeHosts = activityMap() }
            if catalogChanged {
                if readCatalog(observed: observed) { catalogIDs = observed }
                readCompletionEvidence(observed: observed)
            }
            if catalogChanged || activityChanged {
                // An activity record can precede the catalog on a newly paired host.
                for (id, host) in activeHosts ?? [:] where observed.contains(id) {
                    if host == "local" { local.insert(id) }
                    if DesktopThread.isRemoteHost(host), remote[id] == nil {
                        remote[id] = DesktopThread(hostID: host, title: "")
                    }
                }
            }
        }
        events.append(contentsOf: pending.values)
        pending.removeAll(keepingCapacity: true)
        for event in events.sorted(by: { $0.time < $1.time }) {
            guard !local.contains(event.thread) else { continue }
            if remote[event.thread] == nil, let host = event.hostHint {
                remote[event.thread] = DesktopThread(hostID: host, title: "")
            }
            guard remote[event.thread] != nil else {
                // Keep unclassified events for the same window as startup replay.
                if now.timeIntervalSince(event.time) <= 3600 { Self.accept(event, into: &pending) }
                continue
            }
            let previous = signals[event.thread]
            Self.accept(event, into: &signals)
            if let next = signals[event.thread], next.time == event.time,
               next.kind == .start || (next.turn != nil && previous?.turn != nil && next.turn != previous?.turn)
                || (next.kind == .waiting) != (previous?.kind == .waiting) {
                // A start followed by progress in the same batch still ends an
                // earlier click's mute. Repeated heartbeats do not.
                phaseStart[event.thread] = next.time
            }
        }
        signals = signals.filter { now.timeIntervalSince($0.value.time) <= 3600 }
        phaseStart = phaseStart.filter { signals[$0.key] != nil }
        settleRemoteCompletions(now: now)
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
            let eventName = event.kind == .waiting ? (event.isApproval ? "PermissionRequest" : "Question") : "DesktopTurn"
            var status = AgentStatus(provider: "codex-remote", agentID: "codex-remote:session:" + event.thread,
                                     displayName: label, mode: mode, updatedAt: event.time, eventName: eventName,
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
                                                      time: event.time, kind: .waiting, isApproval: old.isApproval)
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
                                                      time: event.time, kind: .waiting, isApproval: event.isApproval)
                return
            }
        }
        if event.kind == .resumeEnd {
            // Opening an old, completed conversation must never create a fresh green dot.
            guard let old, [.start, .progress, .waiting].contains(old.kind) else { return }
        }
        signals[event.thread] = event
    }

    private func activeTurns(now: Date) -> [DesktopEvent] {
        var events: [DesktopEvent] = []
        let cutoff = Int64((now.timeIntervalSince1970 - 600) * 1000)
        let ok = read(home.appendingPathComponent("sqlite/codex.db"), since: cutoff, """
            SELECT a.thread_id, a.observed_at_ms FROM active_chat_turns a
            JOIN local_thread_catalog t ON a.thread_id=t.thread_id
            JOIN local_thread_catalog_hosts h ON h.host_id=t.host_id
            WHERE a.observed_at_ms >= ?1 AND t.missing_candidate=0
              AND h.host_kind IN ('remote-control','ssh','wsl')
              AND COALESCE(t.thread_source,'user') != 'internal'
            """) { row in
            guard let id = ReadOnlyDatabase.text(row, 0)?.lowercased(), UUID(uuidString: id) != nil else { return }
            let time = Date(timeIntervalSince1970: sqlite3_column_double(row, 1) / 1000)
            guard (-60...600).contains(now.timeIntervalSince(time)) else { return }
            events.append(DesktopEvent(thread: id, turn: nil, time: time, kind: .start))
        }
        return ok ? events : []
    }

    // Capture both tables in one read. An unsupported schema, missing active list or
    // failed query cannot prove that the host finished the turn.
    private func readCompletionEvidence(observed: Set<String>) {
        inactiveUpdates.removeAll(keepingCapacity: true)
        let candidates = observed.filter { remote[$0] != nil && !local.contains($0) }
        guard !candidates.isEmpty else { return }
        let ids = candidates.map { "'\($0)'" }.joined(separator: ",")
        let ok = read(home.appendingPathComponent("sqlite/codex.db"), """
            SELECT t.thread_id, t.source_updated_at FROM local_thread_catalog t
            WHERE t.thread_id IN (\(ids)) AND t.missing_candidate=0 AND t.host_id != 'local'
              AND t.source_updated_at > t.source_recency_at AND t.source_recency_at > 0
              AND NOT EXISTS (SELECT 1 FROM active_chat_turns a WHERE a.thread_id=t.thread_id)
            """) { row in
            guard let id = ReadOnlyDatabase.text(row, 0)?.lowercased() else { return }
            inactiveUpdates[id] = Date(timeIntervalSince1970: sqlite3_column_double(row, 1))
        }
        if !ok { inactiveUpdates.removeAll() }
    }

    private func candidateTime(_ event: DesktopEvent) -> Date? {
        guard [.start, .progress, .waiting].contains(event.kind),
              let activeHosts, activeHosts[event.thread] == nil,
              let stamp = inactiveUpdates[event.thread], stamp >= event.time else { return nil }
        return stamp
    }

    private func settleRemoteCompletions(now: Date) {
        for (id, event) in signals {
            guard let stamp = candidateTime(event), now.timeIntervalSince(stamp) >= 6 else { continue }
            signals[id] = DesktopEvent(thread: id, turn: event.turn, time: stamp, kind: .done)
        }
    }

    var nextCompletionCheck: Date? {
        signals.values.compactMap { candidateTime($0)?.addingTimeInterval(6) }.min()
    }

    func isNewTurn(_ row: AgentStatus, after time: Date) -> Bool {
        guard row.provider == "codex-remote", let id = row.sessionID, let start = phaseStart[id] else { return false }
        return start > time
    }

    private func findLocalDatabases() {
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
        dbSources.removeAll(keepingCapacity: true)
        func track(_ db: URL?, _ source: Source) {
            guard let db else { return }
            dbSources[db] = source
            dbSources[URL(fileURLWithPath: db.path + "-wal", isDirectory: false)] = source
        }
        track(localState, .state)
        track(history, .history)
        track(home.appendingPathComponent("sqlite/codex.db", isDirectory: false), .catalog)
        track(home.appendingPathComponent(".codex-global-state.sqlite", isDirectory: false), .activity)
        databases = databases.filter { dbSources[$0.key] != nil }
    }

    private func findSources(now: Date) {
        findLocalDatabases()
        let fm = FileManager.default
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
        var result: [String: String]?
        let success = read(home.appendingPathComponent(".codex-global-state.sqlite"),
                           "SELECT value FROM settings WHERE key='thread-user-activity-times-v1'") { row in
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
        return success ? result : nil
    }

    private func readCatalog(observed: Set<String>) -> Bool {
        var found = [String: DesktopThread]()
        var here = Set<String>()
        // All observed IDs passed UUID validation at the desktop log or state reader.
        let ids = observed.map { "'\($0)'" }.joined(separator: ",")
        let success = read(home.appendingPathComponent("sqlite/codex.db"), """
            SELECT t.thread_id,h.host_kind,t.display_title,t.host_id
            FROM local_thread_catalog t JOIN local_thread_catalog_hosts h ON h.host_id=t.host_id
            WHERE t.thread_id IN (\(ids)) AND t.missing_candidate=0 AND h.host_kind IN ('local','remote-control','ssh','wsl')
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
        guard success else { return false }
        remote.merge(found) { _, new in new }
        local.formUnion(here)
        remote = remote.filter { observed.contains($0.key) }
        localThreads = localThreads.filter { observed.contains($0.key) }
        local.formIntersection(observed)
        return true
    }

    private func readState(now: Date) {
        guard let localState else { recentPaths.removeAll(); known.removeAll(); return }
        var current = [String: String]()
        var paths = Set<URL>()
        let cutoff = Int64(now.timeIntervalSince1970) - 3700
        // Keep the range scan on updated_at. A plain archived=0 makes SQLite
        // walk every unarchived conversation and sort them on every write.
        let success = read(localState, since: cutoff, """
            SELECT id,rollout_path,cwd FROM threads WHERE COALESCE(archived,1)=0 AND updated_at >= ?1
            AND COALESCE(thread_source,'user')='user' ORDER BY updated_at DESC LIMIT 128
            """) { row in
            guard let id = ReadOnlyDatabase.text(row, 0), UUID(uuidString: id) != nil else { return }
            current[id] = ReadOnlyDatabase.text(row, 2) ?? ""
            guard let file = ReadOnlyDatabase.text(row, 1), file.hasPrefix("/") else { return }
            let input = URL(fileURLWithPath: file, isDirectory: false)
            if recentPaths.contains(input) { paths.insert(input); return }
            let url = ActivityStore.physicalRoot(input.deletingLastPathComponent()).appendingPathComponent(input.lastPathComponent)
            if url.path.hasPrefix(sessions.path + "/"), url.lastPathComponent.hasPrefix("rollout-"),
               url.pathExtension == "jsonl" { paths.insert(url) }
        }
        guard success else { return }
        recentPaths = paths
        known = current
        local.formUnion(known.keys)
    }

    private func readHistory(now: Date) {
        guard let history, !known.isEmpty else { localChanges.removeAll(); return }
        var latest = [HookEvent]()
        let ids = known.keys.map { "'\($0)'" }.joined(separator: ",")
        let success = read(history, """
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
            latest.append(HookEvent(provider: "codex", loggedAt: time, eventName: event,
                                          raw: [:], sessionID: id, cwd: cwd))
        }
        if success { localChanges = latest }
    }
}
