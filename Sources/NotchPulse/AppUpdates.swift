import AppKit
import Sparkle

final class AppUpdates: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private var controller: SPUStandardUpdaterController?
    private var pendingReminder = false

    func start() {
        // Only the packaged app has a feed, public key and an installable bundle.
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self,
                                                   userDriverDelegate: self)
    }

    func addMenu(to menu: NSMenu) {
        guard let controller else { return }
        let updater = controller.updater
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let title = pendingReminder ? "Update Available" : "Updates"
        let updates = menu.branch(title, symbol: "arrow.down.circle")
        updates.addItem(.sectionHeader(title: "NotchPulse \(version)"))
        let check = updates.row("Check for Updates…") {
            controller.checkForUpdates(nil)
        }
        check.isEnabled = updater.canCheckForUpdates
        updates.autoenablesItems = false
        let automatic = updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates
        updates.row("Automatically Update", checked: automatic) {
            updater.automaticallyChecksForUpdates = !automatic
            updater.automaticallyDownloadsUpdates = !automatic
        }.toolTip = "Check GitHub about once an hour and restart NotchPulse after a verified update."
        if let date = updater.lastUpdateCheckDate {
            let text = date.formatted(date: .abbreviated, time: .shortened)
            updates.addItem(.sectionHeader(title: "Last check · \(text)"))
        }
    }

    // Keep tracking menus and modal prompts intact. The default run loop resumes
    // after they close. Sparkle owns verification, replacement and relaunch.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        guard updater.automaticallyChecksForUpdates, updater.automaticallyDownloadsUpdates else { return false }
        RunLoop.main.perform(inModes: [.default]) {
            if updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates {
                install()
            }
        }
        return true
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                  forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        pendingReminder = true
    }

    func standardUserDriverWillFinishUpdateSession() {
        pendingReminder = false
    }
}
