import XCTest
@testable import CouchTour
import CouchTourKit

@MainActor
final class YouTubePlaybackTests: XCTestCase {

    private func makeSettings() -> PlaybackSettings {
        let suiteName = "dev.mike.couchtour.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return PlaybackSettings(defaults: defaults)
    }

    func testWatchPlaylistAdvancesAndPreservesIndexAcrossSurfaceReload() {
        let player = Player(progressStore: nil, syncSession: nil, playbackSettings: makeSettings())
        player.playYoutube(ref: .playlist("PL123456", startVideoId: "vidInitialX"))

        player.handleYouTubeEvent(YouTubePlayerEvent(
            kind: .stateChange,
            state: 1,
            videoId: "vidNextY",
            title: "Next Video Y",
            playlistIndex: 3,
            currentTimeSeconds: 42.0,
            durationSeconds: 180.0
        ))

        let session = try! XCTUnwrap(player.youtubeSession)
        let html = YouTubeEmbed.embedHTML(
            for: session.ref,
            startIndex: player.currentIndex ?? session.startIndex,
            startSeconds: Double(player.positionMs) / 1000.0,
            autoplay: player.isPlaying
        )
        XCTAssertFalse(html.contains("vidInitialX"), "Reloading after advancing must not restart at initial startVideoId")
        XCTAssertTrue(html.contains("\"index\":3"), "Reloading after advancing must preserve current playlist index")
        XCTAssertTrue(html.contains("\"start\":42"), "Reloading after advancing must preserve current timestamp")
    }

    func testPlayYoutubeFromSavedProgressResumesPlaylistAndVideoWithoutClobbering() throws {
        let store = try ProgressStore.inMemory()
        try store.put(PlaybackProgress(
            queueKey: ytlistQueueKey("PL999"),
            title: "Saved Playlist",
            subtitle: "YouTube Playlist",
            artUrl: "https://i.ytimg.com/vi/abc/hqdefault.jpg",
            trackIndex: 4,
            positionMs: 95_000,
            trackTitle: "Track 5",
            updatedAt: 1_700_000_000_000,
            finished: false,
            dismissed: false,
            artist: "YouTube"
        ))
        try store.put(PlaybackProgress(
            queueKey: youtubeQueueKey("vidSolo"),
            title: "Saved Video",
            subtitle: "YouTube",
            artUrl: "https://i.ytimg.com/vi/vidSolo/hqdefault.jpg",
            trackIndex: 0,
            positionMs: 55_000,
            trackTitle: "Saved Video",
            updatedAt: 1_700_000_000_000,
            finished: false,
            dismissed: false,
            artist: "YouTube"
        ))

        let player = Player(progressStore: store, syncSession: nil, playbackSettings: makeSettings())

        player.playYoutubeFromSavedProgress(ref: .playlist("PL999", startVideoId: nil), initialTitle: "Saved Playlist")
        XCTAssertEqual(player.currentIndex, 4)
        XCTAssertEqual(player.positionMs, 95_000)

        player.playYoutubeFromSavedProgress(ref: .video("vidSolo"), initialTitle: "Saved Video")
        XCTAssertEqual(player.currentIndex, 0)
        XCTAssertEqual(player.positionMs, 55_000)

        let persistedList = try XCTUnwrap(store.get(key: ytlistQueueKey("PL999")))
        XCTAssertEqual(persistedList.trackIndex, 4)
        XCTAssertEqual(persistedList.positionMs, 95_000)
    }
}
