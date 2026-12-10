import XCTest
@testable import CouchTour
import CouchTourKit

/// `AppModel` must never touch the real login keychain during test launches, or macOS pops
/// a password prompt on every token read (#1053). Verifies the keychain selection for all
/// three test-mode conditions and that normal launches keep `SystemKeychain`.
///
/// The normal-launch assertion inspects the selected store type rather than calling
/// `SecItem*`, so it can't prompt for the login password even on a Mac that already has
/// Couch Tour keychain items.
@MainActor
final class AppModelKeychainTests: XCTestCase {

    func testUsesInMemoryKeychainUnderUITestMode() {
        let keychains = AppModel.makeKeychains(environment: ["COUCHTOUR_UI_TEST_MODE": "1"])
        XCTAssertTrue(keychains.phishIn is InMemoryKeychain)
        XCTAssertTrue(keychains.sync is InMemoryKeychain)
        XCTAssertTrue(keychains.listenBrainz is InMemoryKeychain)

        let model = AppModel(environment: ["COUCHTOUR_UI_TEST_MODE": "1"])
        XCTAssertNil(model.phishInSession.username)
        XCTAssertFalse(model.syncSession.paired)
        XCTAssertNil(model.listenBrainz.token)
    }

    func testUsesInMemoryKeychainUnderInMemoryFlag() {
        let keychains = AppModel.makeKeychains(environment: ["COUCHTOUR_IN_MEMORY_KEYCHAIN": "1"])
        XCTAssertTrue(keychains.phishIn is InMemoryKeychain)
        XCTAssertTrue(keychains.sync is InMemoryKeychain)
        XCTAssertTrue(keychains.listenBrainz is InMemoryKeychain)

        let model = AppModel(environment: ["COUCHTOUR_IN_MEMORY_KEYCHAIN": "1"])
        XCTAssertNil(model.phishInSession.username)
        XCTAssertFalse(model.syncSession.paired)
    }

    func testUsesInMemoryKeychainUnderXCTestConfigurationFilePath() {
        let environment = ["XCTestConfigurationFilePath": "/tmp/CouchTourTests.xctestconfiguration"]
        let keychains = AppModel.makeKeychains(environment: environment)
        XCTAssertTrue(keychains.phishIn is InMemoryKeychain)
        XCTAssertTrue(keychains.sync is InMemoryKeychain)
        XCTAssertTrue(keychains.listenBrainz is InMemoryKeychain)

        let model = AppModel(environment: environment)
        XCTAssertNil(model.phishInSession.username)
        XCTAssertFalse(model.syncSession.paired)
    }

    func testUsesSystemKeychainForNormalLaunch() {
        XCTAssertFalse(AppModel.shouldUseInMemoryKeychain(environment: [:]))
        let keychains = AppModel.makeKeychains(environment: [:])
        XCTAssertTrue(keychains.phishIn is SystemKeychain)
        XCTAssertTrue(keychains.sync is SystemKeychain)
        XCTAssertTrue(keychains.listenBrainz is SystemKeychain)
    }

    func testDoesNotUseInMemoryKeychainForNonOneFlagValues() {
        let environments = [
            ["COUCHTOUR_UI_TEST_MODE": "0"],
            ["COUCHTOUR_IN_MEMORY_KEYCHAIN": "0"],
            ["COUCHTOUR_UI_TEST_MODE": "yes"],
            ["OTHER_VAR": "1"],
        ]
        for environment in environments {
            XCTAssertFalse(
                AppModel.shouldUseInMemoryKeychain(environment: environment),
                "\(environment) should not enable the in-memory keychain")
            let keychains = AppModel.makeKeychains(environment: environment)
            XCTAssertTrue(keychains.phishIn is SystemKeychain)
            XCTAssertTrue(keychains.sync is SystemKeychain)
            XCTAssertTrue(keychains.listenBrainz is SystemKeychain)
        }
    }
}
