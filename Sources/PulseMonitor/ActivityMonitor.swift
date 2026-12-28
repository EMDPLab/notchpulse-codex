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
    private var lastScan = Date.distantPast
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
        codex = Self.physicalRoot(paths.codexDir.appendingPathComponent("sessions"))
        claude = Self.physicalRoot(paths.claudeDir.appendingPathComponent("projects"))
        let upstream = paths.home.appendingPathComponent("Library/Application Support/SidePulse/logs", isDirectory: true)
        hookRoots = [paths.logsDir, upstream].map(Self.physicalRoot)
    }

    var roots: [String] { ([codex, claude] + hookRoots).map(\.path) }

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
        var targets = changed ?? Set(files.keys)
        if forceScan || changed == nil {
            desktop.refresh(now: now, force: forceScan)
            targets.formUnion(desktop.recentPaths)
        }
        if forceScan || abs(now.timeIntervalSince(lastScan)) > 300 {
            targets.formUnion(discover(now: now))
            lastScan = now
        }
        var events = desktop.localChanges.filter { event in
            guard let prior = engine.statuses[event.statusKey] else { return true }
            return prior.updatedAt < event.loggedAt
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
        }
        for (approval, decision) in approvalLog.decisions(for: engine.codexApprovals) {
            engine.resolve(approval, decision)
        }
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
                  row.updatedAt >= turn.loggedAt, row.age(now: now) > 120 else { continue }
            row.eventName = "TurnInProgress"
            local[turn.statusKey] = row
        }
        return SnapshotBuilder.build(statuses: Array(local.values) + desktop.remoteStatuses,
                                     config: engine.config, now: now, sources: [])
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
    private var lastFallbackScan = Date.distantPast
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
            guard timer == nil else { return }
            watch()
            let clock = DispatchSource.makeTimerSource(queue: queue)
            clock.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(150))
            clock.setEventHandler { [weak self] in self?.refreshOnQueue() }
            timer = clock
            clock.resume()
            refreshOnQueue(force: true)
        }
    }

    public func rescan() {
        queue.async { [self] in refreshOnQueue(force: true) }
    }

    public func acknowledge(_ statuses: [AgentStatus]) {
        queue.async { [self] in
            store.acknowledge(statuses)
            refreshOnQueue()
        }
    }

    public func stop() {
        queue.sync {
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

    private func refreshOnQueue(changed: Set<URL>? = nil, force: Bool = false) {
        let fallback = stream == nil && abs(lastFallbackScan.timeIntervalSinceNow) >= 15
        if fallback { lastFallbackScan = Date() }
        let result = store.refresh(changed: changed, forceScan: force || fallback)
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
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
        guard let watcher = FSEventStreamCreate(nil, { _, info, count, raw, flags, _ in
            guard let info else { return }
            let monitor = Unmanaged<ActivityMonitor>.fromOpaque(info).takeUnretainedValue()
            let names = unsafeBitCast(raw, to: NSArray.self) as? [String] ?? []
            var targets = Set<URL>()
            var dropped = false
            for i in 0..<count {
                if flags[i] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 { dropped = true }
                guard i < names.count, names[i].hasSuffix(".jsonl") else { continue }
                let url = URL(fileURLWithPath: names[i])
                if monitor.store.classify(url) != nil { targets.insert(url) }
            }
            if dropped || !targets.isEmpty { monitor.refreshOnQueue(changed: targets, force: dropped) }
        }, &context, store.roots as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
        0.20, FSEventStreamCreateFlags(flags)) else { return }
        FSEventStreamSetDispatchQueue(watcher, queue)
        if FSEventStreamStart(watcher) { stream = watcher }
        else {
            FSEventStreamInvalidate(watcher)
            FSEventStreamRelease(watcher)
        }
    }
}
