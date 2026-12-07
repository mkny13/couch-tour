import XCTest
@testable import CouchTourKit

final class TagShowsTests: XCTestCase {
    private var server: MockServer!

    override func setUp() {
        super.setUp()
        server = MockServer()
        server.start()
        PhishInAPI.baseURL = URL(string: "https://phishin.mock.test/api/v2")!
    }

    override func tearDown() {
        server.shutdown()
        PhishInAPI.baseURL = URL(string: "https://phish.in/api/v2")!
        super.tearDown()
    }

    func testSlugResolutionIsCaseInsensitiveAndRejectsUnknownAndSyntheticTags() {
        let catalog = [
            TagInfo(slug: "jamcharts", name: "Jamcharts", description: "Notable jams", priority: 4, showsCount: 0, tracksCount: 1200, group: "Performance"),
            TagInfo(slug: "sbd", name: "SBD", description: "Soundboard", priority: 20, showsCount: 150, tracksCount: 2000, group: "Recording"),
        ]

        XCTAssertEqual("jamcharts", resolveTagSlug(name: "jamcharts", in: catalog))
        XCTAssertEqual("jamcharts", resolveTagSlug(name: "JAMCHARTS", in: catalog))
        XCTAssertEqual("sbd", resolveTagSlug(name: "sbd", in: catalog))
        XCTAssertNil(resolveTagSlug(name: "unknown-tag", in: catalog))
        XCTAssertNil(resolveTagSlug(name: "Matrix?", in: catalog))
        XCTAssertNil(resolveTagSlug(name: "FLAC", in: catalog))
        XCTAssertNil(resolveTagSlug(name: "", in: catalog))
    }

    func testTagCatalogCachesTagsAcrossSessionCalls() async throws {
        server.enqueue(
            #"[{"slug":"lore","name":"Lore","description":"Notable show lore","priority":22,"shows_count":15,"tracks_count":0,"group":"Lore"}]"#,
            forPathContaining: "/tags"
        )
        let catalog = TagCatalog()
        let first = try await catalog.tags()
        let second = try await catalog.tags()
        XCTAssertEqual(1, first.count)
        XCTAssertEqual("lore", first[0].slug)
        XCTAssertEqual(first, second)
        XCTAssertEqual(1, server.requestCount)
    }

    func testShowsRequestIncludesTagSlugSortAndPagination() async throws {
        server.enqueue(
            #"{"current_page":1,"total_pages":3,"shows":[{"date":"1997-11-17","venue_name":"McNichols Sports Arena"}]}"#,
            forPathContaining: "/shows"
        )
        server.enqueue(
            #"{"current_page":2,"total_pages":3,"shows":[{"date":"1995-12-31","venue_name":"Madison Square Garden"}]}"#,
            forPathContaining: "/shows"
        )

        let page1 = try await TagShows.loadShows(slug: "sbd", page: 1)
        XCTAssertEqual(["1997-11-17"], page1.shows.map(\.date))
        XCTAssertTrue(page1.hasMore)

        let page2 = try await TagShows.loadShows(slug: "sbd", page: 2)
        XCTAssertEqual(["1995-12-31"], page2.shows.map(\.date))
        XCTAssertTrue(page2.hasMore)

        let req1 = server.takeRequest()
        XCTAssertEqual("sbd", req1?.queryValue("tag_slug"))
        XCTAssertEqual("date:desc", req1?.queryValue("sort"))
        XCTAssertEqual("1", req1?.queryValue("page"))

        let req2 = server.takeRequest()
        XCTAssertEqual("sbd", req2?.queryValue("tag_slug"))
        XCTAssertEqual("date:desc", req2?.queryValue("sort"))
        XCTAssertEqual("2", req2?.queryValue("page"))
    }

    func testTracksRequestIncludesTagSlugSortAndParsesHasMoreFalseOnLastPage() async throws {
        server.enqueue(
            #"{"current_page":2,"total_pages":2,"tracks":[{"id":42,"title":"Tweezer","show_date":"1997-11-17","venue_name":"McNichols Sports Arena","audio_status":"complete","mp3_url":"https://example.com/tweezer.mp3"}]}"#,
            forPathContaining: "/tracks"
        )

        let page = try await TagShows.loadTracks(slug: "jamcharts", page: 2)
        XCTAssertEqual(["Tweezer"], page.tracks.map(\.title))
        XCTAssertEqual(["1997-11-17"], page.tracks.map(\.showDate))
        XCTAssertEqual(["McNichols Sports Arena"], page.tracks.map(\.venueName))
        XCTAssertFalse(page.hasMore)

        let req = server.takeRequest()
        XCTAssertEqual("jamcharts", req?.queryValue("tag_slug"))
        XCTAssertEqual("date:desc", req?.queryValue("sort"))
        XCTAssertEqual("2", req?.queryValue("page"))
    }
}
