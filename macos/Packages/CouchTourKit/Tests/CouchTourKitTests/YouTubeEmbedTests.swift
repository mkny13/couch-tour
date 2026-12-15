import XCTest
@testable import CouchTourKit

final class YouTubeEmbedTests: XCTestCase {
    func testEmbedPlayerVarsForVideo() {
        let vars = YouTubeEmbed.embedPlayerVars(for: .video("dQw4w9WgXcQ"), startIndex: 2, startSeconds: 45.7)
        XCTAssertEqual(vars["autoplay"] as? Int, 1)
        XCTAssertEqual(vars["playsinline"] as? Int, 1)
        XCTAssertEqual(vars["enablejsapi"] as? Int, 1)
        XCTAssertEqual(vars["start"] as? Int, 45)
        XCTAssertNil(vars["listType"])
        XCTAssertNil(vars["list"])
        XCTAssertNil(vars["index"])
        XCTAssertEqual(YouTubeEmbed.embedVideoId(for: .video("dQw4w9WgXcQ")), "dQw4w9WgXcQ")
    }

    func testEmbedPlayerVarsForPlaylistWithStartIndex() {
        let ref = YouTubeRef.playlist("PL123456", startVideoId: nil)
        let vars = YouTubeEmbed.embedPlayerVars(for: ref, startIndex: 3, startSeconds: 12.2)
        XCTAssertEqual(vars["listType"] as? String, "playlist")
        XCTAssertEqual(vars["list"] as? String, "PL123456")
        XCTAssertEqual(vars["index"] as? Int, 3)
        XCTAssertEqual(vars["start"] as? Int, 12)
        XCTAssertEqual(vars["autoplay"] as? Int, 1)
        XCTAssertNil(YouTubeEmbed.embedVideoId(for: ref))
    }

    func testEmbedPlayerVarsForWatchWithListAndVideoId() {
        let ref = YouTubeRef.playlist("PL123456", startVideoId: "dQw4w9WgXcQ")
        let vars = YouTubeEmbed.embedPlayerVars(for: ref, startIndex: 5, startSeconds: 0)
        XCTAssertEqual(vars["listType"] as? String, "playlist")
        XCTAssertEqual(vars["list"] as? String, "PL123456")
        XCTAssertNil(vars["index"], "when startVideoId is provided, index resolution is left to the player")
        XCTAssertNil(vars["start"])
        XCTAssertEqual(YouTubeEmbed.embedVideoId(for: ref), "dQw4w9WgXcQ")
    }

    func testEmbedHTMLContainsIframeApiAndBridge() {
        let html = YouTubeEmbed.embedHTML(for: .playlist("PL123456", startVideoId: "dQw4w9WgXcQ"))
        XCTAssertTrue(html.contains("https://www.youtube.com/iframe_api"))
        XCTAssertTrue(html.contains("couchTourYouTube"))
        XCTAssertTrue(html.contains("PL123456"))
        XCTAssertTrue(html.contains("dQw4w9WgXcQ"))
    }

    func testParseEventValidAndInvalid() {
        let body: [String: Any] = [
            "type": "stateChange",
            "state": 1,
            "videoId": "dQw4w9WgXcQ",
            "title": "Test Video",
            "playlistIndex": 2,
            "currentTime": 34.5,
            "duration": 180.0,
        ]
        let event = YouTubeEmbed.parseEvent(body)
        XCTAssertEqual(event, YouTubePlayerEvent(
            kind: .stateChange,
            state: 1,
            errorCode: nil,
            videoId: "dQw4w9WgXcQ",
            title: "Test Video",
            playlistIndex: 2,
            currentTimeSeconds: 34.5,
            durationSeconds: 180.0
        ))

        let errBody: [String: Any] = ["type": "error", "errorCode": 150, "playlistIndex": 1]
        let errEvent = YouTubeEmbed.parseEvent(errBody)
        XCTAssertEqual(errEvent?.kind, .error)
        XCTAssertEqual(errEvent?.errorCode, 150)

        XCTAssertNil(YouTubeEmbed.parseEvent(["type": "unknown"]))
        XCTAssertNil(YouTubeEmbed.parseEvent([:]))
    }

    func testProgressUpdateForVideo() {
        let event = YouTubePlayerEvent(
            kind: .stateChange,
            state: 1,
            errorCode: nil,
            videoId: "dQw4w9WgXcQ",
            title: "Phish Live",
            playlistIndex: 0,
            currentTimeSeconds: 12.345,
            durationSeconds: 300
        )
        let update = YouTubeEmbed.youtubeProgressUpdate(for: .video("dQw4w9WgXcQ"), event: event)
        XCTAssertEqual(update, YouTubeProgressUpdate(
            queueKey: "youtube:dQw4w9WgXcQ",
            trackIndex: 0,
            positionMs: 12345,
            title: "Phish Live"
        ))
    }

    func testProgressUpdateForPlaylistAndTitleFallback() {
        let event = YouTubePlayerEvent(
            kind: .timeUpdate,
            state: 1,
            errorCode: nil,
            videoId: "",
            title: "   ",
            playlistIndex: 4,
            currentTimeSeconds: 61.0,
            durationSeconds: 200
        )
        let update = YouTubeEmbed.youtubeProgressUpdate(for: .playlist("PL123456", startVideoId: nil), event: event)
        XCTAssertEqual(update, YouTubeProgressUpdate(
            queueKey: "ytlist:PL123456",
            trackIndex: 4,
            positionMs: 61000,
            title: "PL123456"
        ))
    }

    func testShouldSkipOnErrorAndMessages() {
        XCTAssertTrue(YouTubeEmbed.shouldSkipOnError(101, isPlaylist: true))
        XCTAssertTrue(YouTubeEmbed.shouldSkipOnError(150, isPlaylist: true))
        XCTAssertFalse(YouTubeEmbed.shouldSkipOnError(100, isPlaylist: true))
        XCTAssertFalse(YouTubeEmbed.shouldSkipOnError(101, isPlaylist: false))
        XCTAssertFalse(YouTubeEmbed.shouldSkipOnError(150, isPlaylist: false))

        for code in [2, 5, 100, 101, 150] {
            XCTAssertFalse(YouTubeEmbed.errorMessage(for: code).isEmpty)
        }
        XCTAssertEqual(
            YouTubeEmbed.thumbnailURL(for: "dQw4w9WgXcQ"),
            "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"
        )
    }

    func testResolvedPlaylistRefClearsStartVideoIdAfterPlaybackStarts() {
        let initial = YouTubeRef.playlist("PL123456", startVideoId: "vidX")
        let ready = YouTubePlayerEvent(kind: .ready, videoId: "vidX", playlistIndex: 2)
        XCTAssertEqual(YouTubeEmbed.resolvedPlaylistRef(for: initial, event: ready), initial)

        let playing = YouTubePlayerEvent(kind: .stateChange, state: 1, videoId: "vidY", playlistIndex: 3, currentTimeSeconds: 15)
        let resolved = YouTubeEmbed.resolvedPlaylistRef(for: initial, event: playing)
        XCTAssertEqual(resolved, .playlist("PL123456", startVideoId: nil))

        let vars = YouTubeEmbed.embedPlayerVars(for: resolved, startIndex: 3, startSeconds: 15)
        XCTAssertEqual(vars["index"] as? Int, 3)
        XCTAssertEqual(vars["start"] as? Int, 15)
        XCTAssertNil(YouTubeEmbed.embedVideoId(for: resolved))
    }
}
