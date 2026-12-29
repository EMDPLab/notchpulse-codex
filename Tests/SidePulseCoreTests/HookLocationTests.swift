import Foundation
import XCTest
import SidePulseCore

final class HookLocationTests: XCTestCase {
    func testPreviousLocationFollowsReplacementButRejectsOtherInstallations() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = root.appendingPathComponent("Installed.app")
        let link = root.appendingPathComponent("Previous.app")
        let helper = app.appendingPathComponent("sidepulse")
        let old = link.appendingPathComponent("sidepulse").path
        let other = root.appendingPathComponent("other")
        let files = FileManager.default
        try files.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try files.createSymbolicLink(at: link, withDestinationURL: app)
        try Data("other".utf8).write(to: other)
        XCTAssertFalse(HookCLIPath.matchesInstallation([old], helper: helper.path))
        for version in ["first", "second"] {
            try Data(version.utf8).write(to: helper, options: .atomic)
            XCTAssertTrue(HookCLIPath.matchesInstallation([old], helper: helper.path))
            XCTAssertTrue(HookCLIPath.matchesInstallation([helper.path], helper: helper.path))
            XCTAssertFalse(HookCLIPath.matchesInstallation([], helper: helper.path))
            XCTAssertFalse(HookCLIPath.matchesInstallation([other.path], helper: helper.path))
            XCTAssertFalse(HookCLIPath.matchesInstallation([old, other.path], helper: helper.path))
        }
    }
}
