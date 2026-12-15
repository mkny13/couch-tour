import XCTest
@testable import CouchTourKit

final class YouTubeChannelTourTests: XCTestCase {

    private let v3 = ChannelVideo(videoId: "vid_0000003", title: "Show 3", publishedAtMs: 3_000, position: 0)
    private let v1b = ChannelVideo(videoId: "vid_000001b", title: "Show 1b", publishedAtMs: 1_000, position: 1)
    private let v1a = ChannelVideo(videoId: "vid_000001a", title: "Show 1a", publishedAtMs: 1_000, position: 2)
    private let vNull = ChannelVideo(videoId: "vid_000null", title: "Show Null", publishedAtMs: nil, position: 3)
    private let v2 = ChannelVideo(videoId: "vid_0000002", title: "Show 2", publishedAtMs: 2_000, position: 4)
    private let v4 = ChannelVideo(videoId: "vid_0000004", title: "Show 4", publishedAtMs: 4_000, position: 5)

    private var uploads: [ChannelVideo] { [v3, v1b, v1a, vNull, v2, v4] }

    private var playlist: [ChannelVideo] {
        [
            ChannelVideo(videoId: v2.videoId, title: v2.title, publishedAtMs: v2.publishedAtMs, position: 2),
            ChannelVideo(videoId: v4.videoId, title: v4.title, publishedAtMs: v4.publishedAtMs, position: 0),
            ChannelVideo(videoId: v1a.videoId, title: v1a.title, publishedAtMs: v1a.publishedAtMs, position: 1),
        ]
    }

    func testTourScopeVideosOrdersUploadsOldestFirstWithNullLastAndPlaylistByPosition() {
        XCTAssertEqual(500, maxChannelTourVideos)
        XCTAssertEqual([v1a, v1b, v2, v3, v4, vNull], tourScopeVideos(uploads: uploads, playlist: nil))
        XCTAssertEqual(
            [
                ChannelVideo(videoId: v4.videoId, title: v4.title, publishedAtMs: v4.publishedAtMs, position: 0),
                ChannelVideo(videoId: v1a.videoId, title: v1a.title, publishedAtMs: v1a.publishedAtMs, position: 1),
                ChannelVideo(videoId: v2.videoId, title: v2.title, publishedAtMs: v2.publishedAtMs, position: 2),
            ],
            tourScopeVideos(uploads: uploads, playlist: playlist)
        )
    }

    func testHeardCountAndNextUnheardTrack0SomeAllAndIgnoreOutOfScopeKeys() {
        let scope = tourScopeVideos(uploads: uploads, playlist: nil)

        let zero = heardCount(scope: scope, finishedKeys: [])
        XCTAssertEqual(0, zero.heard)
        XCTAssertEqual(6, zero.total)
        XCTAssertEqual(v1a, nextUnheard(scope: scope, finishedKeys: []))

        let outsideOnly: Set<String> = ["youtube:outside_vid", "show:1997-11-17"]
        let outsideCount = heardCount(scope: scope, finishedKeys: outsideOnly)
        XCTAssertEqual(0, outsideCount.heard)
        XCTAssertEqual(6, outsideCount.total)
        XCTAssertEqual(v1a, nextUnheard(scope: scope, finishedKeys: outsideOnly))

        let someHeard: Set<String> = ["youtube:\(v1a.videoId)", "youtube:\(v2.videoId)", "youtube:outside_vid"]
        let someCount = heardCount(scope: scope, finishedKeys: someHeard)
        XCTAssertEqual(2, someCount.heard)
        XCTAssertEqual(6, someCount.total)
        XCTAssertEqual(v1b, nextUnheard(scope: scope, finishedKeys: someHeard))

        let allHeard = Set(scope.map { "youtube:\($0.videoId)" })
        let allCount = heardCount(scope: scope, finishedKeys: allHeard)
        XCTAssertEqual(6, allCount.heard)
        XCTAssertEqual(6, allCount.total)
        XCTAssertNil(nextUnheard(scope: scope, finishedKeys: allHeard))
    }

    func testPlaylistScopeIgnoresHeardVideosOutsidePlaylist() {
        let scope = tourScopeVideos(uploads: uploads, playlist: playlist)
        let heardOutsidePlaylist: Set<String> = ["youtube:\(v3.videoId)", "youtube:\(v1b.videoId)"]
        let zero = heardCount(scope: scope, finishedKeys: heardOutsidePlaylist)
        XCTAssertEqual(0, zero.heard)
        XCTAssertEqual(3, zero.total)
        XCTAssertEqual(
            ChannelVideo(videoId: v4.videoId, title: v4.title, publishedAtMs: v4.publishedAtMs, position: 0),
            nextUnheard(scope: scope, finishedKeys: heardOutsidePlaylist)
        )

        let heardFirst: Set<String> = ["youtube:\(v4.videoId)"]
        let one = heardCount(scope: scope, finishedKeys: heardFirst)
        XCTAssertEqual(1, one.heard)
        XCTAssertEqual(3, one.total)
        XCTAssertEqual(
            ChannelVideo(videoId: v1a.videoId, title: v1a.title, publishedAtMs: v1a.publishedAtMs, position: 1),
            nextUnheard(scope: scope, finishedKeys: heardFirst)
        )

        let allHeard = Set(scope.map { "youtube:\($0.videoId)" })
        let all = heardCount(scope: scope, finishedKeys: allHeard)
        XCTAssertEqual(3, all.heard)
        XCTAssertEqual(3, all.total)
        XCTAssertNil(nextUnheard(scope: scope, finishedKeys: allHeard))
    }

    func testScopePreferenceCodecRoundTripsAndRejectsJunk() {
        XCTAssertNil(encodeChannelScopePreference(.uploads))
        XCTAssertEqual(
            "playlist:PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf",
            encodeChannelScopePreference(.playlist("PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf"))
        )
        XCTAssertNil(encodeChannelScopePreference(.playlist("RD12345")))
        XCTAssertNil(encodeChannelScopePreference(.playlist("A")))

        let pref = ArtistTourPreference(
            artistKey: youtubeChannelArtistKey("UCDEPOd0RCvw8iSTqFpSBZLA"),
            tourName: encodeChannelScopePreference(.playlist("PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf"))
        )
        XCTAssertEqual(.playlist("PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf"), decodeChannelScopePreference(pref))
        XCTAssertEqual(.uploads, decodeChannelScopePreference(nil as ArtistTourPreference?))
        XCTAssertEqual(
            .uploads,
            decodeChannelScopePreference(ArtistTourPreference(artistKey: "youtube:UCDEPOd0RCvw8iSTqFpSBZLA", tourName: nil))
        )

        let junkValues = [
            "Spring 1977",
            "playlist:",
            "playlist:A",
            "playlist:RDdQw4w9WgXcQ",
            "playlist:bad id",
            "playlist:\(String(repeating: "a", count: 65))",
        ]
        for junk in junkValues {
            XCTAssertEqual(.uploads, decodeChannelScopePreference(junk), "Expected uploads for junk: \(junk)")
        }
    }
}
