import XCTest
@testable import CouchTourKit

final class YouTubeChannelUrlTests: XCTestCase {

    func testValidYouTubeChannelUrlsParseToExpectedLocators() {
        let cases: [(String, YouTubeRef)] = [
            ("https://www.youtube.com/@phish", .channel(.handle("phish"))),
            ("  https://youtube.com/@phish/  ", .channel(.handle("phish"))),
            ("http://www.youtube.com/@Phish.Official/videos", .channel(.handle("Phish.Official"))),
            ("https://m.youtube.com/@phish_band-1/playlists?si=abc", .channel(.handle("phish_band-1"))),
            ("https://music.youtube.com/@phish/featured", .channel(.handle("phish"))),
            ("https://www.youtube.com/@phish/streams?si=xyz&t=1", .channel(.handle("phish"))),
            ("https://www.youtube.com/channel/UCDEPOd0RCvw8iSTqFpSBZLA",
             .channel(.channelId("UCDEPOd0RCvw8iSTqFpSBZLA"))),
            ("https://m.youtube.com/channel/UCDEPOd0RCvw8iSTqFpSBZLA/videos?si=123",
             .channel(.channelId("UCDEPOd0RCvw8iSTqFpSBZLA"))),
            ("https://www.youtube.com/c/PhishOfficial", .channel(.custom("PhishOfficial"))),
            ("https://www.youtube.com/c/Phish.Official_1/streams/", .channel(.custom("Phish.Official_1"))),
            ("https://www.youtube.com/user/phish", .channel(.user("phish"))),
            ("http://music.youtube.com/user/phish-archive/playlists?si=share", .channel(.user("phish-archive"))),
            ("https://www.youtube.com/@abc", .channel(.handle("abc"))),
            ("https://www.youtube.com/@\(String(repeating: "a", count: 30))",
             .channel(.handle(String(repeating: "a", count: 30)))),
            ("https://www.youtube.com/c/a", .channel(.custom("a"))),
            ("https://www.youtube.com/user/\(String(repeating: "u", count: 100))",
             .channel(.user(String(repeating: "u", count: 100)))),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(expected, parseYouTubeUrl(input), "Failed for: \(input)")
        }
    }

    func testInvalidYouTubeChannelUrlsReturnNil() {
        let cases = [
            "",
            "https://www.youtube.com/channel/UCDEPOd0RCvw8iSTqFpSBZL",
            "https://www.youtube.com/channel/UCDEPOd0RCvw8iSTqFpSBZLAx",
            "https://www.youtube.com/channel/ABDEPOd0RCvw8iSTqFpSBZLA",
            "https://www.youtube.com/@ab",
            "https://www.youtube.com/@\(String(repeating: "a", count: 31))",
            "https://www.youtube.com/@phish%20band",
            "https://www.youtube.com/@café",
            "https://vimeo.com/@phish",
            "https://notyoutube.com/channel/UCDEPOd0RCvw8iSTqFpSBZLA",
            "https://www.youtube.com/@",
            "https://www.youtube.com/channel/",
            "https://www.youtube.com/c/",
            "https://www.youtube.com/user/",
            "https://www.youtube.com/@phish/about",
            "https://www.youtube.com/c/\(String(repeating: "a", count: 101))",
        ]
        for input in cases {
            XCTAssertNil(parseYouTubeUrl(input), "Expected nil for: \(input)")
        }
    }

    func testVideoAndPlaylistUrlsKeepWinningOverChannelParsing() {
        XCTAssertEqual(
            .video("dQw4w9WgXcQ"),
            parseYouTubeUrl("https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        )
        XCTAssertEqual(
            .playlist("PLabc123", startVideoId: "dQw4w9WgXcQ"),
            parseYouTubeUrl("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLabc123")
        )
        XCTAssertEqual(
            .playlist("PLabc123", startVideoId: nil),
            parseYouTubeUrl("https://www.youtube.com/playlist?list=PLabc123")
        )
    }

    func testFollowKeyMatchesArtistRefFormAndGuardDistinguishesChannelFromVideoKeys() {
        let channelId = "UCDEPOd0RCvw8iSTqFpSBZLA"
        let key = youtubeChannelArtistKey(channelId)
        XCTAssertEqual("youtube:\(channelId)", key)
        XCTAssertTrue(isYouTubeChannelArtistKey(key))
        XCTAssertFalse(isYouTubeChannelArtistKey("youtube:dQw4w9WgXcQ"))
        XCTAssertFalse(isYouTubeChannelArtistKey("phishin:phish"))
        XCTAssertFalse(isYouTubeChannelArtistKey("youtube:"))
    }
}
