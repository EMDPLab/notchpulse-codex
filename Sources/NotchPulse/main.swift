import AppKit
import ServiceManagement
import PulseMonitor
import SidePulseCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let indicator = Indicator()
    private let hooks = HookMenu()
    private let updates = AppUpdates()
    private let defaults = UserDefaults.standard
    private var snapshot = MonitorSnapshot.empty()
    private var completions = CompletionPulse()
    private var boards: [SessionGroup: DotBoard] = [:]
    private var preview: (group: SessionGroup, colors: [Signal])?
    private var requested: Int {
        let n = defaults.integer(forKey: "dotCount")
        guard DotBoard.choices.contains(n) else { return 0 }
        return pixels == 20 && n == 6 ? 4 : n
    }
    private var previewEnd: DispatchWorkItem?
    private var menuOpen = false
    private var loginStatus: SMAppService.Status?
    private var readingLoginStatus = false
    private var asleep = false
    private lazy var monitor = ActivityMonitor { [weak self] result in
        guard let self else { return }
        let pulse = completions.consume(result)
        snapshot = result
        render()
        if pulse && moving { indicator.flashCompletion() }
    }

    private var placement: Placement {
        Placement(rawValue: defaults.string(forKey: "position") ?? "") ?? .split
    }
    private var direction: DotDirection {
        DotDirection(rawValue: defaults.string(forKey: "dotDirection") ?? "") ?? .vertical
    }
    private var pixels: Int {
        let n = defaults.integer(forKey: "pixels")
        return [10, 14, 20].contains(n) ? n : 10
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        indicator.onClick = { [weak self] group in self?.showMenu(for: group) }
        indicator.hover.board = { [weak self] group in
            guard let self, !self.menuOpen, !self.asleep, self.preview?.group != group,
                  !self.defaults.bool(forKey: "hideHoverPreview") else { return nil }
            return self.boards[group]
        }
        updateLoginStatus()
        hooks.onChange = { [weak self] in self?.monitor.rescan() }
        NotificationCenter.default.addObserver(self, selector: #selector(powerChanged),
                                               name: .NSProcessInfoPowerStateDidChange, object: nil)
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(wake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(render), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(position), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        position()
        monitor.start()
        updates.start()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) { position() }
    func applicationWillTerminate(_ notification: Notification) { monitor.stop() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        position()
        DispatchQueue.main.async {
            let group = self.placement.groups.min { a, b in
                (self.boards[a]?.mode.priority ?? 99) < (self.boards[b]?.mode.priority ?? 99)
            }
            if let group { self.showMenu(for: group) }
        }
        return true
    }

    @objc private func powerChanged() {
        DispatchQueue.main.async { [weak self] in self?.render() }
    }

    @objc private func sleep() { asleep = true; indicator.hover.hide(); render() }
    @objc private func wake() { asleep = false; position(); monitor.rescan() }

    @objc private func position() {
        indicator.position(placement)
        render()
    }

    private var moving: Bool {
        !asleep && !defaults.bool(forKey: "static") &&
            !ProcessInfo.processInfo.isLowPowerModeEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    @objc private func render() {
        var content: [SessionGroup: Indicator.Content] = [:]
        for group in placement.groups {
            var board = boards[group] ?? DotBoard()
            board.update(snapshot, requested: requested, pixels: pixels, group: group)
            boards[group] = board
            var signals = board.dots.map(\.signal)
            var detail = board.dots.enumerated().map { "\($0.offset + 1)  \($0.element.label)" }.joined(separator: "\n")
            if let preview, preview.group == group {
                signals = signals.indices.map { preview.colors[$0 % preview.colors.count] }
                detail = "Preview · " + signals.map(\.rawValue).joined(separator: ", ")
            }
            let heading = group == .all ? "NotchPulse" : "NotchPulse · " + group.rawValue
            content[group] = Indicator.Content(signals: signals, detail: heading + "\n" + detail)
        }
        indicator.show(content, pixels: pixels, direction: direction, animate: moving)
    }

    private func test(_ signals: [Signal], on group: SessionGroup) {
        previewEnd?.cancel()
        preview = (group, signals)
        render()
        if signals == [.done] && moving { indicator.flashCompletion() }
        let end = DispatchWorkItem { [weak self] in self?.preview = nil; self?.render() }
        previewEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: end)
    }

    private func addSession(_ status: AgentStatus, to menu: NSMenu, prefix: String) {
        let provider = SessionRows.menuProviderLabel(status.provider)
        let activity = Signal(mode: status.mode)
        let name = status.sessionLabel ?? String((status.sessionID ?? "").prefix(8))
        let age = AgeFormat.relative(status.age(now: Date()))
        let link = status.codexThreadURL
        let folder = status.cwd.flatMap { path -> URL? in
            guard status.provider != "codex-remote", path.hasPrefix("/"), !path.hasPrefix("/Volumes/") else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let item = menu.row(prefix + "\(provider)  ·  \(activity.rawValue)", icon: activity.icon) { [weak self] in
            if let folder, link == nil || NSEvent.modifierFlags.contains(.option),
               FileManager.default.fileExists(atPath: folder.path) {
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            } else if let link {
                openCodexThread(link) { [weak self] in self?.monitor.didOpen(status) }
            } else {
                _ = notice(provider, SessionRows.detail(for: status, now: Date()))
            }
        }
        item.subtitle = [SessionRows.shortened(name, limit: 32), age].filter { !$0.isEmpty }.joined(separator: "  ·  ")
        var detail = [name, status.cwd ?? "", SessionRows.detail(for: status, now: Date())]
        if link != nil {
            detail.append("Open in Codex and reset this light")
            if folder != nil { detail.append("Option-click to reveal the folder in Finder") }
        }
        item.toolTip = detail.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // ServiceManagement can block the first click while it contacts the system.
    // Read on launch and after dismissal, then confirm again when the user acts.
    private func updateLoginStatus() {
        guard !readingLoginStatus else { return }
        readingLoginStatus = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let value = SMAppService.mainApp.status
            DispatchQueue.main.async { [weak self] in
                self?.loginStatus = value
                self?.readingLoginStatus = false
            }
        }
    }

    private func showMenu(for group: SessionGroup) {
        guard !menuOpen, let board = boards[group] else { return }
        menuOpen = true
        defer { menuOpen = false; updateLoginStatus() }
        let menu = NSMenu()
        menu.minimumWidth = 226
        let heading = group == .all ? "NotchPulse" : "NotchPulse  ·  " + group.rawValue
        menu.addItem(.sectionHeader(title: heading + "  ·  " + Signal(mode: board.mode).rawValue))
        if board.dots.allSatisfy({ $0.sessions.isEmpty }) {
            menu.row("No active sessions", icon: Signal.idle.icon)
        }
        for (index, dot) in board.dots.enumerated() where !dot.sessions.isEmpty {
            let prefix = board.dots.count > 1 ? "\(index + 1)   " : ""
            if dot.sessions.count > 1 && board.dots.count > 1 {
                let group = menu.branch(prefix + dot.label)
                menu.items.last?.image = dot.signal.icon
                for status in dot.sessions { addSession(status, to: group, prefix: "") }
            } else {
                for status in dot.sessions { addSession(status, to: menu, prefix: prefix) }
            }
        }
        let finished = (snapshot.statuses + snapshot.staleStatuses).filter {
            group.includes($0) && $0.mode == .completed && !$0.acknowledged && $0.age(now: Date()) <= 1200
        }
        if !finished.isEmpty {
            menu.row("Clear Completed", icon: NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)) {
                self.monitor.acknowledge(finished)
            }
        }
        menu.addItem(.separator())
        menu.row("Refresh Sessions", icon: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil), key: "r") {
            self.monitor.rescan()
        }
        let counts = menu.branch("Bars", symbol: direction == .vertical ? "arrow.up.and.down" : "arrow.left.and.right")
        counts.addItem(.sectionHeader(title: "Layout"))
        for option in DotDirection.allCases {
            counts.row(option.rawValue, checked: option == direction) {
                self.defaults.set(option.rawValue, forKey: "dotDirection")
                self.render()
            }
        }
        counts.addItem(.separator())
        counts.addItem(.sectionHeader(title: placement == .split ? "Bars per side" : "One bar per session"))
        for n in DotBoard.choices where n <= (pixels == 20 ? 4 : 6) {
            let title: String
            switch n {
            case 0: title = pixels == 20 ? "Automatic (3–4)" : "Automatic (3–6)"
            case 1: title = "1 combined bar"
            default: title = "\(n) bars"
            }
            counts.row(title, checked: n == requested) {
                self.defaults.set(n, forKey: "dotCount")
                self.render()
            }
        }
        let style = menu.branch("Indicator", symbol: "rectangle.3.group")
        style.addItem(.sectionHeader(title: "Bar thickness"))
        for n in [10, 14, 20] {
            style.row("\(n) px", checked: n == pixels) {
                self.defaults.set(n, forKey: "pixels")
                self.render()
            }
        }
        style.addItem(.separator())
        style.addItem(.sectionHeader(title: "Position"))
        for location in Placement.allCases {
            style.row(location.rawValue, checked: placement == location) {
                self.defaults.set(location.rawValue, forKey: "position")
                self.position()
            }
        }
        style.addItem(.separator())
        style.row("Animate", checked: !defaults.bool(forKey: "static")) {
            self.defaults.set(!self.defaults.bool(forKey: "static"), forKey: "static")
            self.render()
        }
        style.row("Hover Preview", checked: !defaults.bool(forKey: "hideHoverPreview")) {
            self.defaults.set(!self.defaults.bool(forKey: "hideHoverPreview"), forKey: "hideHoverPreview")
        }
        let colors = menu.branch("Preview Signals", symbol: "paintpalette")
        colors.addItem(.sectionHeader(title: "Preview for 3 seconds"))
        if board.dots.count > 1 {
            colors.row("Idle vs Done", icon: Signal.done.icon) {
                self.test([.idle, .done, .idle], on: group)
            }
            colors.row("Multiple Sessions", icon: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)) {
                self.test([.working, .waiting, .done, .idle, .working, .error], on: group)
            }
            colors.addItem(.separator())
        }
        for signal in Signal.allCases {
            let suffix = signal == .error ? "  ·  Double blink" : ""
            colors.row(signal.rawValue + suffix, icon: signal.icon) { self.test([signal], on: group) }
        }
        let sources = menu.branch("Agent Hooks", symbol: "bolt.horizontal.circle")
        sources.delegate = hooks
        sources.row("Agent Hooks")
        let enabled = loginStatus == .enabled || loginStatus == .requiresApproval
        let name = loginStatus == .requiresApproval ? "Approve Login Item…" : "Launch at Login"
        menu.row(name, checked: enabled) {
            let service = SMAppService.mainApp
            let status = service.status
            do {
                if status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                else if status == .enabled { try service.unregister() }
                else {
                    try service.register()
                    if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                }
            } catch { _ = notice("Login item unavailable", error.localizedDescription) }
        }
        menu.addItem(.separator())
        updates.addMenu(to: menu)
        menu.row("Quit NotchPulse", key: "q") { NSApp.terminate(nil) }
        indicator.open(menu, for: group)
    }
}

if CommandLine.arguments.contains("--status") {
    let snapshot = ActivityMonitor.readOnce()
    print("\(Signal(mode: snapshot.aggregate.mode).rawValue) · \(snapshot.aggregate.activeCount) active")
    for session in SessionRows.recent(snapshot: snapshot, retention: 1200, limit: .max) {
        print(session.provider, session.mode.rawValue)
    }
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
