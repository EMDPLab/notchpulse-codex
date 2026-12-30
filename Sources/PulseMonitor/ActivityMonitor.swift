import Foundation
import CoreServices
import SidePulseCore

/// All file cursors and engine mutations live on one serial queue.
final class ActivityStore {
    private let engine = StatusEngine(config: .init(staleAfter: 3600, retention: 3700))
    private let desktop: CodexDesktop
    private let approvalLog: CodexApprovalLog
    private let codex: URL
    private let claude: URL
    private let hookRoots: [URL]
    private var files: [URL: FileTail] = [:]
    private let approvalRoot: URL
    private var opened = [String: (signal: Signal, time: Date)]()
    private(set) var nextDeadline: Date?
    var busyFiles: Set<URL> { desktop.busyFiles }

    // FSEvents and directory enumeration report physical paths, including /private/var.
    static func physicalRoot(_ url: URL) -> URL {
        if let resolved = realpath(url.path, nil) {
            defer { free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        }
        guard url.pathComponents.count > 1 else { return url }
        return physicalRoot(url.deletingLastPathComponent()).appendingPathComponent(url.lastPathComponent, isDirectory: true)
    }

    init(paths: SidePulsePaths) {
        desktop = CodexDesktop(paths: paths)
        approvalLog = .init(paths: paths)
        approvalRoot = Self.physicalRoot(approvalLog.home)
        codex = Self.physicalRoot(paths.codexDir.appendingPathComponent("sessions"))
        claude = Self.physicalRoot(paths.claudeDir.appendingPathComponent("projects"))
        let upstream = paths.home.appendingPathComponent("Library/Application Support/SidePulse/logs", isDirectory: true)
        hookRoots = [paths.logsDir, upstream].map(Self.physicalRoot)
    }

    var roots: [String] {
        Array(Set(([claude, approvalRoot] + desktop.roots + hookRoots).map(\.path)))
    }

    var watchedFiles: Set<URL> {
        var desired = desktop.watchedFiles.union(files.keys)
        if !engine.codexApprovals.isEmpty, let db = approvalLog.databaseURL {
            let base = approvalRoot.appendingPathComponent(db.lastPathComponent)
            desired.insert(base)
            desired.insert(URL(fileURLWithPath: base.path + "-wal"))
        }
        return desired
    }

    private func isApprovalLog(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix("logs_") && url.deletingLastPathComponent().path == approvalRoot.path &&
            CodexDesktop.databasePath(url.path).hasSuffix(".sqlite")
    }

    func watches(_ url: URL) -> Bool {
        desktop.source(for: url) != nil || classify(url) != nil ||
            (!engine.codexApprovals.isEmpty && isApprovalLog(url))
    }

    func watches(path: String) -> Bool {
        if path.hasSuffix(".jsonl") { return true }
        if path.hasSuffix(".log") { return path.contains("/codex-desktop-") }
        guard path.hasSuffix(".db") || path.hasSuffix(".sqlite") ||
            path.hasSuffix("-wal") || path.hasSuffix("-journal") else { return false }
        return path.contains("/state_") || path.contains("/thread_history_") ||
            path.contains("/sqlite/codex.db") || path.contains("/.codex-global-state.sqlite") ||
            (!engine.codexApprovals.isEmpty && path.contains("/logs_"))
    }

    func classify(_ url: URL) -> Input? {
        guard url.pathExtension == "jsonl" else { return nil }
        let dir = url.deletingLastPathComponent().path
        let name = url.deletingPathExtension().lastPathComponent
        if dir.hasPrefix(codex.path + "/"), name.hasPrefix("rollout-") { return .codex }
        if url.deletingLastPathComponent().deletingLastPathComponent().path == claude.path,
           !name.hasPrefix("agent-") { return .claude }
        if hookRoots.contains(where: { $0.path == dir }), HookProvider(rawValue: name) != nil { return .hook(name) }
        return nil
    }

    private func discover(now: Date) -> Set<URL> {
        var found = Set<URL>()
        let fm = FileManager.default
        func recent(_ url: URL) -> Bool {
            guard url.pathExtension == "jsonl", let stamp = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            else { return false }
            return now.timeIntervalSince(stamp) < 3700
        }
        if let tree = fm.enumerator(at: codex, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles) {
            for case let url as URL in tree where recent(url) { found.insert(url) }
        }
        let projects = (try? fm.contentsOfDirectory(at: claude, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                     options: .skipsHiddenFiles)) ?? []
        for project in projects {
            guard let attrs = try? project.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  attrs.isDirectory == true && attrs.isSymbolicLink != true else { continue }
            let entries = (try? fm.contentsOfDirectory(at: project, includingPropertiesForKeys: [.contentModificationDateKey],
                                                      options: .skipsHiddenFiles)) ?? []
            found.formUnion(entries.filter(recent))
        }
        for root in hookRoots {
            for provider in HookProvider.allCases {
                found.insert(root.appendingPathComponent(provider.rawValue + ".jsonl"))
            }
        }
        return found
    }

    @discardableResult
    func refresh(changed: Set<URL>? = nil, now: Date = Date(), forceScan: Bool = false) -> MonitorSnapshot {
        let full = changed == nil || forceScan
        let changes = changed ?? []
        let desktopSources = Set(changes.compactMap(desktop.source))
        desktop.refresh(now: now, changed: full ? nil : desktopSources)
        var targets = full ? Set(files.keys) : changes
        if full {
            targets.formUnion(discover(now: now))
            targets.formUnion(desktop.recentPaths)
        } else if desktopSources.contains(.state) || desktopSources.contains(.versions) {
            targets.formUnion(desktop.recentPaths.filter { files[$0] == nil })
        }
        var events = [HookEvent]()
        if full || !desktopSources.isDisjoint(with: [.state, .history, .versions]) {
            events = desktop.localChanges.filter { event in
                guard let prior = engine.statuses[event.statusKey] else { return true }
                return prior.updatedAt < event.loggedAt
            }
        }
        for url in targets {
            guard let input = classify(url) else { continue }
            var cursor = files.removeValue(forKey: url) ?? FileTail(url: url, input: input)
            events += cursor.updates(now: now)
            if now.timeIntervalSince(cursor.touched) < 3700 { files[url] = cursor }
        }
        for event in events.sorted(by: { $0.loggedAt < $1.loggedAt }) {
            // Watcher batches may span multiple streams for the same session.
            if let prior = engine.statuses[event.statusKey], prior.updatedAt > event.loggedAt { continue }
            engine.ingest(event)
            if event.eventName == "UserPromptSubmit" { opened[event.statusKey] = nil }
        }
        if full || !events.isEmpty || changes.contains(where: isApprovalLog) {
            for (approval, decision) in approvalLog.decisions(for: engine.codexApprovals) {
                engine.resolve(approval, decision)
            }
        }
        files = files.filter { now.timeIntervalSince($0.value.touched) < 3700 }
        engine.prune(now: now)
        // A running Codex turn may spend more than two minutes thinking after a tool returns.
        var local = engine.statuses
        for (key, row) in local where row.provider == "codex" {
            if let id = row.sessionID, let thread = desktop.localThreads[id.lowercased()] {
                local[key]?.desktopThread = thread
            }
        }
        for turn in desktop.localChanges where turn.eventName == "UserPromptSubmit" {
            guard var row = local[turn.statusKey], row.eventName == "PostToolUse", row.mode == .working,
                  row.updatedAt >= turn.loggedAt, row.age(now: now) > SnapshotBuilder.postToolWorkingVisible else { continue }
            row.eventName = "TurnInProgress"
            local[turn.statusKey] = row
        }
        let rows = Array(local.values) + desktop.remoteStatuses
        nextDeadline = desktop.nextCompletionCheck
        func wake(at date: Date) {
            if date >= now { nextDeadline = min(date, nextDeadline ?? date) }
        }
        // These thresholds change the display without any new file contents.
        for row in rows where !row.acknowledged && row.mode != .idleReady {
            if row.mode == .working && row.eventName == "PostToolUse" {
                wake(at: row.updatedAt + SnapshotBuilder.postToolWorkingVisible)
                wake(at: row.updatedAt + SnapshotBuilder.completedVisible)
            } else if row.mode == .completed {
                wake(at: row.updatedAt + SnapshotBuilder.completedVisible)
            } else if row.provider == "codex-remote" && row.mode == .working {
                wake(at: row.updatedAt + 600)
            } else {
                wake(at: row.updatedAt + engine.config.staleAfter)
            }
        }
        // Opening a busy row only mutes that phase. A later question, result or
        // new turn must still notify the user, even after a quiet tool return.
        let visible = rows.filter { row in
            guard let seen = opened[row.agentID] else { return true }
            let current = Signal(mode: SnapshotBuilder.settledMode(of: row, now: now))
            if current != seen.signal || desktop.isNewTurn(row, after: seen.time) {
                opened[row.agentID] = nil
                return true
            }
            return false
        }
        opened = opened.filter { now.timeIntervalSince($0.value.time) < engine.config.staleAfter }
        return SnapshotBuilder.build(statuses: visible, config: engine.config, now: now, sources: [])
    }

    func didOpen(_ row: AgentStatus) {
        guard row.codexThreadURL != nil else { return }
        if row.mode == .completed { acknowledge([row]) }
        else { opened[row.agentID] = (Signal(mode: row.mode), row.updatedAt) }
    }

    func acknowledge(_ statuses: [AgentStatus]) {
        for status in statuses {
            if status.provider == "codex-remote" { desktop.acknowledge(status) }
            else { _ = engine.acknowledge(status, now: Date()) }
        }
    }
}

public final class ActivityMonitor {
    private let queue = DispatchQueue(label: "app.notchpulse.events", qos: .utility, autoreleaseFrequency: .workItem)
    private let store: ActivityStore
    private var stream: FSEventStreamRef?
    private var timer: DispatchSourceTimer?
    private var retry: DispatchWorkItem?
    private var blocked = Set<URL>()
    private lazy var changes = ChangeWatch(queue: queue) { [weak self] urls in
        self?.refreshOnQueue(changed: urls)
    }
    private var scheduled: Date?
    private var running = false
    private var previous: MonitorSnapshot?
    private let update: (MonitorSnapshot) -> Void

    public init(paths: SidePulsePaths = .current, update: @escaping (MonitorSnapshot) -> Void) {
        store = ActivityStore(paths: paths)
        self.update = update
    }

    public static func readOnce(paths: SidePulsePaths = .current) -> MonitorSnapshot {
        ActivityStore(paths: paths).refresh()
    }

    public func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            watch()
            let clock = DispatchSource.makeTimerSource(queue: queue)
            clock.setEventHandler { [weak self] in
                guard let self, self.running else { return }
                self.scheduled = nil
                self.refreshOnQueue()
            }
            timer = clock
            clock.resume()
            refreshOnQueue(force: true)
        }
    }

    public func rescan() {
        queue.async { [self] in
            guard running else { return }
            if stream == nil { watch() }
            refreshOnQueue(force: true)
        }
    }

    public func acknowledge(_ statuses: [AgentStatus]) {
        queue.async { [self] in
            store.acknowledge(statuses)
            refreshOnQueue()
        }
    }

    public func didOpen(_ row: AgentStatus) {
        queue.async { [self] in
            // The menu can outlive its snapshot. Do not dismiss a newer turn.
            guard running, let previous,
                  (previous.statuses + previous.staleStatuses).contains(where: {
                      $0.agentID == row.agentID && $0.updatedAt == row.updatedAt && $0.mode == row.mode
                  }) else { return }
            store.didOpen(row)
            refreshOnQueue()
        }
    }

    public func stop() {
        queue.sync {
            running = false
            changes.stop()
            retry?.cancel()
            retry = nil
            blocked.removeAll()
            scheduled = nil
            previous = nil
            timer?.cancel()
            timer = nil
            if let stream {
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
            }
        }
    }

    private func refreshOnQueue(changed: Set<URL> = [], force: Bool = false, attempt: Int = 0) {
        guard running else { return }
        let result = store.refresh(changed: changed, forceScan: force)
        if force || !changed.isEmpty {
            changes.sync(store.watchedFiles, changed: changed, full: force)
        }
        // A short writer lock can outlive the last notification. Retry just those
        // databases, with a hard limit so a locked source cannot start polling.
        if !store.busyFiles.isEmpty && attempt < 3 {
            blocked.formUnion(store.busyFiles)
            if retry == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.running else { return }
                    self.retry = nil
                    let files = self.blocked
                    self.blocked.removeAll()
                    self.refreshOnQueue(changed: files, attempt: attempt + 1)
                }
                retry = work
                queue.asyncAfter(deadline: .now() + .milliseconds([60, 240, 960][attempt]), execute: work)
            }
        }
        if scheduled != store.nextDeadline {
            scheduled = store.nextDeadline
            if let date = scheduled {
                // A one-shot timer, just past the strict age boundary. Its handler
                // only reevaluates the snapshot in memory and never scans files.
                timer?.schedule(deadline: .now() + max(0.05, date.timeIntervalSinceNow + 0.05),
                                leeway: .milliseconds(100))
            } else {
                timer?.schedule(deadline: .distantFuture)
            }
        }
        // A completed row can expire while another agent keeps it in the stale list.
        let expired = previous.map { last in
            result.staleStatuses.contains {
                $0.mode == .completed && $0.age(now: last.collectedAt) <= 1200 && $0.age(now: result.collectedAt) > 1200
            }
        } ?? false
        guard expired || previous?.aggregate != result.aggregate || previous?.statuses != result.statuses ||
              previous?.staleStatuses != result.staleStatuses else { return }
        previous = result
        DispatchQueue.main.async { [update] in update(result) }
    }

    private func watch() {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        // Deliver the first file after an idle period immediately. Subsequent
        // directory events also cover new logs, rotations and atomic replacements.
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents |
                    kFSEventStreamCreateFlagNoDefer
        guard let watcher = FSEventStreamCreate(nil, { _, info, count, raw, flags, _ in
            guard let info else { return }
            let monitor = Unmanaged<ActivityMonitor>.fromOpaque(info).takeUnretainedValue()
            let names = unsafeBitCast(raw, to: NSArray.self) as? [String] ?? []
            var targets = Set<URL>()
            var dropped = false
            for i in 0..<count {
                if flags[i] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 { dropped = true }
                guard i < names.count else { continue }
                let path = names[i]
                // The Codex tree also contains high-volume diagnostics, unrelated
                // SQLite files and lock traffic. Reject them before building URLs.
                guard monitor.store.watches(path: path) else { continue }
                let url = URL(fileURLWithPath: path, isDirectory: false)
                if monitor.store.watches(url) { targets.insert(url) }
            }
            if dropped { monitor.refreshOnQueue(force: true) }
            else { monitor.changes.directoryChanged(targets) }
        }, &context, store.roots as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
        0.08, FSEventStreamCreateFlags(flags)) else { return }
        FSEventStreamSetDispatchQueue(watcher, queue)
        if FSEventStreamStart(watcher) { stream = watcher }
        else {
            FSEventStreamInvalidate(watcher)
            FSEventStreamRelease(watcher)
        }
    }
}
