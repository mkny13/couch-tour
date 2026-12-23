import XCTest
@testable import CouchTourKit

/// The window's single navigation path (D203). `Route` is what the stack pushes, what the
/// toolbar breadcrumb reads, and what names the screen a feedback issue is filed against, so
/// its identity and its crumb text both matter.
final class NavigationTests: XCTestCase {

    private let dead = ArtistRef(backend: .relisten, id: "grateful-dead", name: "Grateful Dead")
    private let wsp = ArtistRef(backend: .relisten, id: "wsp", name: "Widespread Panic")

    // ---------------------------------------------------------------- crumb titles

    func testCrumbTitlesUseTheContentsOwnName() {
        let show = ShowSummary(artist: dead, date: "1977-05-08")
        let period = PeriodRef(id: "1977", label: "1977")
        let playlist = LocalPlaylist(id: "p1", name: "Road trip", createdAt: 0, updatedAt: 0)
        let video = YouTubeVideo(id: "v1", title: "Phish: 12/31/95 Madison Square Garden", channelId: "c")

        XCTAssertEqual(Route.artists.crumbTitle, "Artists")
        XCTAssertEqual(Route.listening.crumbTitle, "Listening")
        XCTAssertEqual(Route.publicPlaylists.crumbTitle, "Public Playlists")
        XCTAssertEqual(Route.publicPlaylist(PublicPlaylistSummary(name: "Top Jams", slug: "top")).crumbTitle, "Top Jams")
        XCTAssertEqual(Route.artist(dead).crumbTitle, "Grateful Dead")
        XCTAssertEqual(Route.period(artist: dead, period: period).crumbTitle, "1977")
        XCTAssertEqual(Route.show(show).crumbTitle, "1977-05-08")
        XCTAssertEqual(Route.localPlaylist(playlist).crumbTitle, "Road trip")
        XCTAssertEqual(Route.youtube(video).crumbTitle, "Phish: 12/31/95 Madison Square Garden")
        XCTAssertEqual(Route.externalSource(.archive("x"), title: "St. Nick's Picks").crumbTitle, "St. Nick's Picks")
    }

    // ---------------------------------------------------------------- breadcrumb trail

    /// An empty path is Home, which still gets a crumb — the window is never nowhere, and the
    /// root crumb is the affordance that takes you back to it.
    func testEmptyPathIsJustTheAppName() {
        XCTAssertEqual(breadcrumbTrail(path: []), ["Couch Tour"])
    }

    func testTrailIsTheAppNameThenEveryLevelDrilledIn() {
        let period = PeriodRef(id: "1997", label: "1997")
        let trail = breadcrumbTrail(path: [.artists, .artist(dead), .period(artist: dead, period: period)])
        XCTAssertEqual(trail, ["Couch Tour", "Artists", "Grateful Dead", "1997"])
    }

    // ---------------------------------------------------------------- player bar routing

    /// D202 pushed one bare entry; with a single stack the levels above the destination are
    /// synthesized too, so Back walks up through them instead of jumping straight to Home.
    func testPlayerBarShowRouteSynthesizesTheLevelsAboveIt() {
        let show = ShowSummary(artist: dead, date: "1977-05-08")
        XCTAssertEqual(routes(for: .show(show)), [.artists, .artist(dead), .show(show)])
    }

    func testPlayerBarArtistRouteLandsOnTheArtistUnderArtists() {
        XCTAssertEqual(routes(for: .artist(wsp)), [.artists, .artist(wsp)])
    }

    func testPlayerBarVenueRouteWalksUpThroughItsArtist() {
        let venue = VenueRef(name: "Madison Square Garden", location: "New York, NY", artist: dead)
        XCTAssertEqual(routes(for: .venue(venue)), [.artists, .artist(dead), .venue(venue)])
    }

    func testPlayerBarVenueRouteWithoutAnArtistLandsUnderArtists() {
        let venue = VenueRef(name: "The Fillmore")
        XCTAssertEqual(routes(for: .venue(venue)), [.artists, .venue(venue)])
    }

    func testPlayerBarExternalSourceRouteLandsDirectlyOnExternalSource() {
        let archiveRef = ExternalSourceRef.archive("mistlemoe")
        XCTAssertEqual(
            routes(for: .externalSource(archiveRef, title: "Mistlemoe.")),
            [.externalSource(archiveRef, title: "Mistlemoe.")]
        )
        let m3uRef = ExternalSourceRef.m3u("https://example.com/list.m3u")
        XCTAssertEqual(
            routes(for: .externalSource(m3uRef, title: "Picks")),
            [.externalSource(m3uRef, title: "Picks")]
        )
    }

    // ---------------------------------------------------------------- identity

    /// The stack diffs by `Hashable` identity, so two routes of the same kind for different
    /// content must not collide — and a show must not collide with its own artist, since the
    /// two return the hierarchy to different depths.
    func testRoutesForDifferentContentAreDistinct() {
        let show = ShowSummary(artist: dead, date: "1977-05-08")
        let video = YouTubeVideo(id: "v1", title: "Same title, different video", channelId: "c")
        XCTAssertNotEqual(Route.artist(dead), .artist(wsp))
        XCTAssertNotEqual(Route.show(show), .show(ShowSummary(artist: dead, date: "1977-05-09")))
        XCTAssertNotEqual(Route.show(show), .artist(dead))
        XCTAssertNotEqual(Route.artists, .listening)
        // A YouTube video's id is its identity — two uploads can share a title.
        XCTAssertNotEqual(
            Route.youtube(video),
            .youtube(YouTubeVideo(id: "v2", title: video.title, channelId: "c"))
        )
        XCTAssertNotEqual(Route.youtube(video), .artist(dead))
        XCTAssertNotEqual(Route.externalSource(.archive("a"), title: "T"), .externalSource(.archive("b"), title: "T"))
    }

    func testVenueRouteCrumbIsTheVenueName() {
        let route = Route.venue(VenueRef(name: "Fillmore", location: "Denver, CO"))
        XCTAssertEqual("Fillmore", route.crumbTitle)
        XCTAssertEqual(["Couch Tour", "Fillmore"], breadcrumbTrail(path: [route]))
    }

    func testTagAndTagsIndexRoutesAndCrumbs() {
        let tag = TagRef(slug: "jamcharts", name: "Jamcharts")
        XCTAssertEqual("Jamcharts", Route.tag(tag).crumbTitle)
        XCTAssertEqual("Tags", Route.tagsIndex.crumbTitle)
        XCTAssertEqual(routes(for: .tag(tag)), [.artists, .artist(PHISH), .tag(tag)])
    }

    // ---------------------------------------------------------------- back/forward history (#1083)

    private var trail: [Route] {
        [.artists, .artist(dead), .show(ShowSummary(artist: dead, date: "1977-05-08"))]
    }

    func testGoBackMovesTheTopScreenOntoForward() {
        var history = NavigationHistory(path: trail)
        XCTAssertTrue(history.goBack())
        XCTAssertEqual(history.path, Array(trail.prefix(2)))
        XCTAssertEqual(history.forward, [trail[2]])
        XCTAssertTrue(history.canGoForward)
    }

    func testGoBackOnHomeDoesNothing() {
        var history = NavigationHistory(path: [])
        XCTAssertFalse(history.canGoBack)
        XCTAssertFalse(history.goBack())
        XCTAssertEqual(history, NavigationHistory(path: []))
    }

    func testGoForwardRestoresWhatBackPopped() {
        var history = NavigationHistory(path: trail)
        history.goBack()
        history.goBack()
        XCTAssertEqual(history.path, [.artists])
        XCTAssertEqual(history.forward, [trail[1], trail[2]], "nearest first")

        XCTAssertTrue(history.goForward())
        XCTAssertEqual(history.path, Array(trail.prefix(2)))
        XCTAssertTrue(history.goForward())
        XCTAssertEqual(history.path, trail)
        XCTAssertFalse(history.canGoForward)
        XCTAssertFalse(history.goForward())
    }

    func testNewNavigationClearsForward() {
        var history = NavigationHistory(path: trail)
        history.goBack()
        history.navigate(to: Array(trail.prefix(2)) + [.artist(wsp)])
        XCTAssertEqual(history.path, Array(trail.prefix(2)) + [.artist(wsp)])
        XCTAssertTrue(history.forward.isEmpty)
    }

    func testBreadcrumbJumpClearsForward() {
        var history = NavigationHistory(path: trail)
        history.goBack()
        history.navigate(to: [.artists])
        XCTAssertTrue(history.forward.isEmpty)
    }

    func testNavigatingToTheSamePathKeepsForward() {
        // SwiftUI can write an unchanged path back through the stack's binding; that is not a
        // new navigation and must not wipe the forward history.
        var history = NavigationHistory(path: trail)
        history.goBack()
        history.navigate(to: history.path)
        XCTAssertEqual(history.forward, [trail[2]])
    }

    func testBackMenuListsEarlierScreensNearestFirstEndingAtHome() {
        let history = NavigationHistory(path: trail)
        XCTAssertEqual(history.backMenuItems.map(\.title), ["Grateful Dead", "Artists", "Home"])
        XCTAssertEqual(history.backMenuItems.map(\.index), [2, 1, 0])
        XCTAssertTrue(NavigationHistory(path: []).backMenuItems.isEmpty)
    }

    func testJumpBackPushesSkippedScreensOntoForwardInOrder() {
        var history = NavigationHistory(path: trail)
        history.jumpBack(toDepth: 0)
        XCTAssertEqual(history.path, [])
        XCTAssertEqual(history.forward, trail, "Forward walks back through them in order")
        history.goForward()
        XCTAssertEqual(history.path, [.artists])
    }

    func testForwardMenuListsLaterScreensNearestFirst() {
        var history = NavigationHistory(path: trail)
        history.jumpBack(toDepth: 0)
        XCTAssertEqual(history.forwardMenuItems.map(\.title), ["Artists", "Grateful Dead", "1977-05-08"])
        XCTAssertEqual(history.forwardMenuItems.map(\.index), [0, 1, 2])
    }

    func testJumpForwardLeavesRemainingLaterScreensOnForward() {
        var history = NavigationHistory(path: trail)
        history.jumpBack(toDepth: 0)
        history.jumpForward(toOffset: 1)
        XCTAssertEqual(history.path, Array(trail.prefix(2)))
        XCTAssertEqual(history.forward, [trail[2]])
    }

    func testOutOfRangeJumpsAreIgnored() {
        var history = NavigationHistory(path: trail)
        history.goBack()
        let before = history
        history.jumpBack(toDepth: 5)
        history.jumpForward(toOffset: 3)
        history.jumpForward(toOffset: -1)
        XCTAssertEqual(history, before)
    }
}
