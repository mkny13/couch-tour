import XCTest
@testable import CouchTour
import CouchTourKit

/// Integration tests exercising `Player.startQueue` directly for #1025:
/// switching queues must reset `sharedLevelingGain` and newly attached item tap
/// storages to unity (1.0) so a prior show's gain never leaks into the next queue.
@MainActor
final class PlayerLevelingIntegrationTests: XCTestCase {

    private func makeSettings() -> PlaybackSettings {
        let suiteName = "dev.mike.couchtour.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let settings = PlaybackSettings(defaults: defaults)
        settings.levelVolume = true
        return settings
    }

    func testStartQueueResetsSharedGainFromKeyedToUnkeyed() {
        let player = Player(progressStore: nil, syncSession: nil, playbackSettings: makeSettings())
        player.applyLevelingGainDb(9)
        XCTAssertGreaterThan(player.sharedLevelingGain.linear, 1.0)

        let unkeyedTrack = PlayableTrack(
            id: "unkeyed-1",
            title: "Unkeyed Track",
            url: "https://example.com/unkeyed-1.mp3"
        )
        XCTAssertNil(unkeyedTrack.levelingKey)

        player.startQueue(tracks: [unkeyedTrack], startIndex: 0, autoplay: false)

        XCTAssertEqual(player.sharedLevelingGain.linear, 1.0)
        XCTAssertFalse(player.gainStorageByItem.isEmpty)
        for storage in player.gainStorageByItem.values {
            XCTAssertEqual(storage.gain, 1.0)
        }
    }

    func testStartQueueResetsSharedGainFromKeyedAToKeyedBCacheMiss() {
        let player = Player(progressStore: nil, syncSession: nil, playbackSettings: makeSettings())
        player.applyLevelingGainDb(-7)
        XCTAssertLessThan(player.sharedLevelingGain.linear, 1.0)

        let keyedTrackB = PlayableTrack(
            id: "show-b-1",
            title: "Show B Track",
            url: "https://example.com/show-b-1.mp3",
            showDate: "2024-08-18"
        )
        XCTAssertEqual(keyedTrackB.levelingKey, "show:2024-08-18")

        player.startQueue(tracks: [keyedTrackB], startIndex: 0, autoplay: false)

        XCTAssertEqual(player.sharedLevelingGain.linear, 1.0)
        XCTAssertFalse(player.gainStorageByItem.isEmpty)
        for storage in player.gainStorageByItem.values {
            XCTAssertEqual(storage.gain, 1.0)
        }
    }
}
