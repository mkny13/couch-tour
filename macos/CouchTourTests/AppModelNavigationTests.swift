import XCTest
@testable import CouchTour
import CouchTourKit

/// Back/Forward history as `AppModel` owns it (#1083). The stack logic itself is covered in
/// CouchTourKit's `NavigationTests`; these check that every way of moving the window — direct
/// `path` writes from views, `navigate(to:)`, `jump(to:)`, the breadcrumb's `popTo(depth:)` —
/// counts as new navigation and clears Forward, while Back/Forward themselves don't.
@MainActor
final class AppModelNavigationTests: XCTestCase {

    private let dead = ArtistRef(backend: .relisten, id: "grateful-dead", name: "Grateful Dead")
    private var model: AppModel!

    override func setUp() async throws {
        model = AppModel(environment: ["COUCHTOUR_IN_MEMORY_KEYCHAIN": "1"])
        model.path = [.artists, .artist(dead)]
    }

    func testBackThenForward() {
        XCTAssertTrue(model.canGoBack)
        XCTAssertFalse(model.canGoForward)
        model.goBack()
        XCTAssertEqual(model.path, [.artists])
        XCTAssertEqual(model.forwardStack, [.artist(dead)])
        XCTAssertTrue(model.canGoForward)
        model.goForward()
        XCTAssertEqual(model.path, [.artists, .artist(dead)])
        XCTAssertFalse(model.canGoForward)
    }

    func testDirectPushClearsForward() {
        model.goBack()
        model.path.append(.search)
        XCTAssertTrue(model.forwardStack.isEmpty)
    }

    func testJumpAndNavigateClearForward() {
        model.goBack()
        model.jump(to: .playlists)
        XCTAssertTrue(model.forwardStack.isEmpty)

        model.path = [.artists, .artist(dead)]
        model.goBack()
        model.navigate(to: .artist(dead))
        XCTAssertTrue(model.forwardStack.isEmpty)
    }

    func testBreadcrumbJumpClearsForward() {
        model.path.append(.search)
        model.goBack()
        model.popTo(depth: 1)
        XCTAssertEqual(model.path, [.artists])
        XCTAssertTrue(model.forwardStack.isEmpty)
    }

    func testHistoryMenuJumps() {
        XCTAssertEqual(model.backHistoryItems.map(\.title), ["Artists", "Home"])
        model.jumpBack(to: 0)
        XCTAssertEqual(model.path, [])
        XCTAssertEqual(model.forwardStack, [.artists, .artist(dead)])
        XCTAssertEqual(model.forwardHistoryItems.map(\.title), ["Artists", "Grateful Dead"])
        model.jumpForward(to: 1)
        XCTAssertEqual(model.path, [.artists, .artist(dead)])
        XCTAssertTrue(model.forwardStack.isEmpty)
    }

    func testNavigateDismissesNowPlaying() {
        model.showNowPlaying = true
        model.navigate(to: .artist(dead))
        XCTAssertFalse(model.showNowPlaying)
        XCTAssertEqual(model.path, [.artists, .artist(dead)])
    }
}
