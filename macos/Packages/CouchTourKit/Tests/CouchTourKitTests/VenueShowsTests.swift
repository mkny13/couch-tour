import XCTest
@testable import CouchTourKit

final class VenueShowsTests: XCTestCase {
    private var server: MockServer!
    private let goose = ArtistRef(backend: .relisten, id: "goose", name: "Goose")
    private let moe = ArtistRef(backend: .relisten, id: "moe", name: "moe.")
    private let bad = ArtistRef(backend: .relisten, id: "bad", name: "Bad")

    override func setUp() {
        super.setUp()
        server = MockServer()
        server.start()
        RelistenAPI.baseURL = URL(string: "https://relisten.mock.test/api")!
        PhishInAPI.baseURL = URL(string: "https://phishin.mock.test/api/v2")!
    }

    override func tearDown() {
        server.shutdown()
        RelistenAPI.baseURL = URL(string: "https://api.relisten.net/api")!
        PhishInAPI.baseURL = URL(string: "https://phish.in/api/v2")!
        super.tearDown()
    }

    private func relistenVenue(_ slug: String, uuid: String, name: String, dates: [String]) {
        server.enqueue(#"[{"uuid":"\#(uuid)","name":"\#(name)","location":"Boston, MA"}]"#, forPathContaining: "artists/\(slug)/venues")
        let shows = dates.map { #"{"display_date":"\#($0)","venue":{"name":"\#(name)","location":"Boston, MA"}}"# }.joined(separator: ",")
        server.enqueue(#"{"name":"\#(name)","shows":[\#(shows)]}"#, forPathContaining: "venues/\(uuid)")
    }

    func testNormalization() {
        XCTAssertEqual("fillmore", normalizeVenueName("The Fillmore"))
        XCTAssertEqual("fillmore", normalizeVenueName("  Fillmore. "))
        XCTAssertEqual("st louis arena", normalizeVenueName("St. Louis   Arena"))
        XCTAssertEqual("obriens pub", normalizeVenueName("O'Brien's Pub"))
        XCTAssertEqual("cafe du nord", normalizeVenueName("Café du Nord"))
        XCTAssertEqual("the", normalizeVenueName("The"))
    }

    func testMergesTwoArtistsNewestFirst() async {
        relistenVenue("goose", uuid: "g1", name: "The Capitol Theatre", dates: ["2019-05-01", "2022-03-03"])
        relistenVenue("moe", uuid: "m1", name: "Capitol Theatre", dates: ["2021-01-01"])
        let result = await VenueShows.load(venue: VenueRef(name: "Capitol Theatre", artist: goose), artists: [goose, moe])
        XCTAssertEqual(["2022-03-03", "2021-01-01", "2019-05-01"], result.shows.map(\.date))
        XCTAssertEqual(["Goose", "moe.", "Goose"], result.shows.map(\.artist.name))
        XCTAssertTrue(result.failedArtists.isEmpty)
    }

    /// `/v3/artists/{slug}/venues` 404s in production; only the `/v2` list exists (the `/v3`
    /// per-venue detail does work).
    func testRelistenVenueListUsesTheV2Endpoint() async {
        relistenVenue("goose", uuid: "g1", name: "Fillmore", dates: ["2019-05-01"])
        _ = await VenueShows.load(venue: VenueRef(name: "Fillmore"), artists: [goose])
        let list = server.takeRequest()
        XCTAssertEqual(["api", "v2", "artists", "goose", "venues"], list?.pathSegments)
        XCTAssertEqual(["api", "v3", "artists", "goose", "venues", "g1"], server.takeRequest()?.pathSegments)
    }

    func testOneArtistFailingIsPartial() async {
        relistenVenue("goose", uuid: "g1", name: "Fillmore", dates: ["2019-05-01"])
        server.enqueue("nope", code: 500, forPathContaining: "artists/bad/venues")
        let result = await VenueShows.load(venue: VenueRef(name: "Fillmore"), artists: [goose, bad])
        XCTAssertEqual(["2019-05-01"], result.shows.map(\.date))
        XCTAssertEqual([bad], result.failedArtists)
    }

    func testArtistWithoutThatVenueIsNotAFailure() async {
        server.enqueue(#"[{"uuid":"x","name":"Other Place"}]"#, forPathContaining: "artists/goose/venues")
        let result = await VenueShows.load(venue: VenueRef(name: "Fillmore"), artists: [goose])
        XCTAssertTrue(result.shows.isEmpty)
        XCTAssertTrue(result.failedArtists.isEmpty)
    }

    func testSameNameDifferentLocationUsesLocationTieBreaker() async {
        server.enqueue(#"[{"uuid":"a","name":"Fillmore","location":"San Francisco, CA"},{"uuid":"b","name":"Fillmore","location":"Denver, CO"}]"#, forPathContaining: "artists/goose/venues")
        server.enqueue(#"{"name":"Fillmore","shows":[{"display_date":"2020-01-01"}]}"#, forPathContaining: "venues/b")
        let result = await VenueShows.load(venue: VenueRef(name: "Fillmore", location: "Denver, CO"), artists: [goose])
        XCTAssertEqual(["2020-01-01"], result.shows.map(\.date))
        XCTAssertEqual(2, server.requestCount)
    }

    func testPhishInVenueMatchedByNameThenShowsBySlug() async {
        server.enqueue(#"{"venues":[{"slug":"msg","name":"Madison Square Garden","location":"New York, NY"}]}"#, forPathContaining: "/venues")
        server.enqueue(#"{"shows":[{"date":"1997-12-31","venue_name":"Madison Square Garden"}]}"#, forPathContaining: "/shows")
        let result = await VenueShows.load(venue: VenueRef(name: "madison square garden"), artists: [PHISH])
        XCTAssertEqual(["1997-12-31"], result.shows.map(\.date))
        _ = server.takeRequest()
        XCTAssertEqual("msg", server.takeRequest()?.queryValue("venue_slug"))
    }

    func testPhishInVenueMatchedThroughOtherNames() async {
        server.enqueue(#"{"venues":[{"slug":"boardwalk-hall","name":"Boardwalk Hall","other_names":["Jim Whelan Boardwalk Hall"],"location":"Atlantic City, NJ"}]}"#, forPathContaining: "/venues")
        server.enqueue(#"{"shows":[{"date":"2026-10-02","venue_name":"Jim Whelan Boardwalk Hall"}]}"#, forPathContaining: "/shows")
        let result = await VenueShows.load(venue: VenueRef(name: "Jim Whelan Boardwalk Hall", location: "Atlantic City, NJ"), artists: [PHISH])
        XCTAssertEqual(["2026-10-02"], result.shows.map(\.date))
        _ = server.takeRequest()
        XCTAssertEqual("boardwalk-hall", server.takeRequest()?.queryValue("venue_slug"))
    }

    func testPhishInVenueLocationTieBetweenMainNameAndOtherName() async {
        server.enqueue(#"{"venues":[{"slug":"great-western-forum","name":"Great Western Forum","other_names":["The Forum"],"location":"Inglewood, CA"},{"slug":"the-forum","name":"The Forum","other_names":[],"location":"Nüremberg, Germany"}]}"#, forPathContaining: "/venues")
        server.enqueue(#"{"shows":[{"date":"2014-10-25","venue_name":"The Forum"}]}"#, forPathContaining: "/shows")
        let result = await VenueShows.load(venue: VenueRef(name: "The Forum", location: "Inglewood, CA"), artists: [PHISH])
        XCTAssertEqual(["2014-10-25"], result.shows.map(\.date))
        XCTAssertEqual(2, server.requestCount)
        _ = server.takeRequest()
        XCTAssertEqual("great-western-forum", server.takeRequest()?.queryValue("venue_slug"))
    }

    func testNoFavoritesSearchesOnlyTheOriginArtist() {
        XCTAssertEqual([goose], venueSearchArtists(origin: goose, favoriteKeys: [], allArtists: [goose, moe]))
    }

    func testFavoritesPlusNonFavoriteOriginWithoutDuplicates() {
        let artists = venueSearchArtists(origin: goose, favoriteKeys: [moe.key, goose.key], allArtists: [moe, goose])
        XCTAssertEqual([goose.key, moe.key], artists.map(\.key))
        let origin = venueSearchArtists(origin: goose, favoriteKeys: [moe.key], allArtists: [moe])
        XCTAssertEqual([goose.key, moe.key], origin.map(\.key))
    }
}
