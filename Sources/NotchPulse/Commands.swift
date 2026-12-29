import AppKit
import SidePulseCore

func openCodexThread(_ url: URL, onSuccess: @escaping () -> Void) {
    let workspace = NSWorkspace.shared
    guard let app = workspace.urlForApplication(withBundleIdentifier: "com.openai.codex") else {
        _ = notice("Couldn’t open conversation", "Install the Codex desktop app to open this session.")
        return
    }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    workspace.open([url], withApplicationAt: app, configuration: config) { application, error in
        DispatchQueue.main.async {
            guard let application, !application.isTerminated, error == nil else {
                _ = notice("Couldn’t open conversation", error?.localizedDescription ?? "Open Codex and try again.")
                return
            }
            onSuccess()
        }
    }
}

private final class Command: NSMenuItem {
    var perform: (() -> Void)?
    @objc func run() { perform?() }
}

extension NSMenu {
    @discardableResult
    func row(_ title: String, icon: NSImage? = nil, checked: Bool = false, key: String = "",
             action: (() -> Void)? = nil) -> NSMenuItem {
        let item = Command(title: title, action: action == nil ? nil : #selector(Command.run), keyEquivalent: key)
        item.perform = action
        item.target = item
        item.image = icon
        item.state = checked ? .on : .off
        addItem(item)
        return item
    }

    func branch(_ title: String, symbol: String? = nil) -> NSMenu {
        let icon = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        let menu = NSMenu(title: title)
        row(title, icon: icon).submenu = menu
        return menu
    }
}

func notice(_ title: String, _ message: String, confirm: String? = nil) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: confirm ?? "OK")
    if confirm != nil { alert.addButton(withTitle: "Cancel") }
    NSApp.activate()
    return alert.runModal() == .alertFirstButtonReturn
}

final class HookMenu: NSObject, NSMenuDelegate {
    private let paths = SidePulsePaths.current
    private let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/sidepulse").path
    var onChange: (() -> Void)?

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(.sectionHeader(title: "Optional event hooks"))
        for provider in [HookProvider.codex, .claude, .opencode, .antigravity] {
            let info = HookDoctor.inspect(paths: paths, provider: provider)
            let mine = HookCLIPath.matchesInstallation(info.hookCLIPaths, helper: helper)
            let existing = !info.installedEvents.isEmpty && !mine
            let mode = provider == .codex || provider == .claude ? "Local sessions" : "Requires hooks"
            let item = menu.row(provider.label + "…", checked: mine) { [weak self] in
                self?.manage(provider, installed: mine)
            }
            item.subtitle = existing ? "External SidePulse hooks" :
                mine ? (info.fullyInstalled ? "Hooks enabled" : "Check hook settings") : mode
            item.toolTip = info.statusText
        }
    }

    private func manage(_ provider: HookProvider, installed: Bool) {
        let info = HookDoctor.inspect(paths: paths, provider: provider)
        guard !HookCLIPath.isTranslocated(helper), FileManager.default.isExecutableFile(atPath: helper) else {
            _ = notice("Hook helper unavailable", "Move the complete NotchPulse app to Applications and reopen it.")
            return
        }
        guard installed ? HookCLIPath.matchesInstallation(info.hookCLIPaths, helper: helper) : info.installedEvents.isEmpty && info.hookCLIPaths.isEmpty else {
            _ = notice("Existing hooks detected", "No settings were changed. NotchPulse can read existing SidePulse event logs.")
            return
        }
        let verb = installed ? "Remove" : "Install"
        let detail = installed ? "This removes the NotchPulse hooks. Local Codex and Claude Code sessions can still appear." :
            "The bundled helper will save local status events, including session identifiers, folder paths and tool names. Keep the app at its current location while hooks are installed."
        let tip = !installed && provider == .codex ? "\n\nApprove the new hooks in Codex with /hooks. Your current approval settings stay in place." : ""
        guard notice("\(verb) \(provider.label) hooks?", "\(detail)\(tip)\n\n\(info.configPath.path)", confirm: verb) else { return }
        do {
            let result = try HookInstaller.perform(installed ? .uninstall : .install, provider: provider,
                                                   paths: paths, cliPath: helper, trust: false)
            let text = result.notes + [result.backupPath.map { "Backup saved at \($0.path)" }].compactMap { $0 }
            if !text.isEmpty { _ = notice("\(provider.label) hooks", text.joined(separator: "\n\n")) }
            onChange?()
        } catch { _ = notice("Couldn’t update \(provider.label) hooks", String(describing: error)) }
    }
}
