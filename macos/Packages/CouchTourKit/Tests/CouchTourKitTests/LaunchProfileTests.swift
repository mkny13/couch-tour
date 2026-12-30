import XCTest
@testable import CouchTourKit

final class LaunchProfileTests: XCTestCase {
    private func profile(_ name: String) -> LaunchProfile? {
        LaunchProfile(environment: [LaunchProfile.environmentKey: name])
    }

    func testNoProfileUnlessTheVariableHoldsASafeName() {
        XCTAssertNil(LaunchProfile(environment: [:]))
        for bad in ["", "Smoke", "../x", "a/b", "a.b", "a b", "smoke\n", String(repeating: "a", count: 33)] {
            XCTAssertNil(profile(bad), "accepted '\(bad)'")
        }
        XCTAssertEqual(profile("smoke-1")?.name, "smoke-1")
    }

    func testResetEmptiesTheProfileAndLeavesTheOwnersDataAlone() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("launch-profile-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let support = root.appendingPathComponent("support"), caches = root.appendingPathComponent("caches")
        let base = "dev.mike.couchtour.test-\(UUID().uuidString)"
        let smoke = try XCTUnwrap(profile("smoke"))
        let scoped = smoke.scoped(base)

        let ownerDB = support.appendingPathComponent("\(base)/phishin.db")
        let profileDB = support.appendingPathComponent("\(scoped)/phishin.db")
        let profileCache = caches.appendingPathComponent("\(scoped)/audio/index.json")
        for file in [ownerDB, profileDB, profileCache] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
        let ownerDefaults = try XCTUnwrap(UserDefaults(suiteName: base))
        defer { ownerDefaults.removePersistentDomain(forName: base) }
        ownerDefaults.set("owner", forKey: "k")
        UserDefaults(suiteName: scoped)?.set("stale", forKey: "k")

        let defaults = smoke.reset(base: base, applicationSupport: support, caches: caches)
        defer { defaults.removePersistentDomain(forName: scoped) }

        XCTAssertFalse(fm.fileExists(atPath: profileDB.path))
        XCTAssertFalse(fm.fileExists(atPath: profileCache.path))
        XCTAssertNil(defaults.string(forKey: "k"))
        XCTAssertTrue(fm.fileExists(atPath: ownerDB.path))
        XCTAssertEqual(ownerDefaults.string(forKey: "k"), "owner")
    }

    /// The three-pane UI audit drives the real root view, playback included, so it must never
    /// run on the owner's history, defaults or keychain, in the regular app too (#1230).
    func testThreePaneAuditAlwaysGetsAThrowawayProfile() {
        let audit = ["COUCHTOUR_UI_TEST_THREE_PANE_AUDIT": "1"]
        for honorsOverride in [false, true] {
            let profile = LaunchProfile.forLaunch(environment: audit, honorsOverride: honorsOverride)
            XCTAssertEqual(profile?.name, "ui-audit")
            XCTAssertNotEqual(profile?.scoped("dev.mike.couchtour"), "dev.mike.couchtour")
        }
    }

    func testOnlyTheBetaHonorsTheProfileOverride() {
        let environment = [LaunchProfile.environmentKey: "smoke"]
        XCTAssertNil(LaunchProfile.forLaunch(environment: environment, honorsOverride: false))
        XCTAssertEqual(LaunchProfile.forLaunch(environment: environment, honorsOverride: true)?.name, "smoke")
        XCTAssertNil(LaunchProfile.forLaunch(environment: [:], honorsOverride: true))
    }
}
