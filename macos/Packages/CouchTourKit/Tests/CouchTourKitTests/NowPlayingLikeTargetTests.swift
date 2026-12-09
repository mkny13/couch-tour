import XCTest
@testable import CouchTourKit

@MainActor
final class NowPlayingLikeTargetTests: XCTestCase {
    func testArchiveIdsRouteToExternalEvenWhenQueueReportsPhishIn() {
        XCTAssertEqual(
            .external,
            likeTargetFor(
                backend: .phishin,
                trackId: "archive:stnickspicks2024.flac16/stnickspicks2024s1t04.mp3"
            )
        )
        XCTAssertEqual(
            .external,
            likeTargetFor(
                backend: .phishin,
                trackId: "stnickspicks2024s1t04.mp3",
                queueKey: "archive:stnickspicks2024.flac16"
            )
        )
    }

    func testM3uIdsRouteToExternal() {
        XCTAssertEqual(.external, likeTargetFor(backend: .phishin, trackId: "m3u:abc123/3"))
        let m3uKey = m3uQueueKey(playlistURL: "https://example.com/list.m3u")
        XCTAssertEqual(.external, likeTargetFor(backend: .phishin, trackId: "3", queueKey: m3uKey))
    }

    func testRelistenUuidRoutesToRelisten() {
        XCTAssertEqual(
            .relisten,
            likeTargetFor(backend: .relisten, trackId: "6f1c9a2e-0000-4000-8000-000000000001")
        )
    }

    func testLocalPlaylistQueueWithRelistenTrackRoutesToRelisten() {
        let recId = RecordingId(artistSlug: "grateful-dead", date: "1977-05-08", sourceId: "gd77-05-08.sbd")
        XCTAssertEqual(
            .relisten,
            likeTargetFor(
                backend: .phishin,
                trackId: "6f1c9a2e-0000-4000-8000-000000000001",
                queueKey: localPlaylistQueueKey("my-playlist"),
                recordingId: recId
            )
        )
        XCTAssertEqual(
            .relisten,
            likeTargetFor(
                backend: .phishin,
                trackId: "6f1c9a2e-0000-4000-8000-000000000001",
                queueKey: localPlaylistQueueKey("my-playlist"),
                recordingId: nil
            )
        )
    }

    func testNumericPhishInIdRoutesToPhishIn() {
        XCTAssertEqual(.phishIn, likeTargetFor(backend: .phishin, trackId: "12345"))
        XCTAssertEqual(
            .phishIn,
            likeTargetFor(
                backend: .phishin,
                trackId: "12345",
                queueKey: localPlaylistQueueKey("my-playlist"),
                recordingId: nil
            )
        )
    }

    func testMissingOrEmptyTrackIdRoutesToNone() {
        XCTAssertEqual(.none, likeTargetFor(backend: .phishin, trackId: nil))
        XCTAssertEqual(.none, likeTargetFor(backend: .phishin, trackId: ""))
    }

    func testLocalPlaylistRelistenRecordUsesTrackMetadataInsteadOfSyntheticSummary() {
        let syntheticShow = ShowSummary(
            artist: ArtistRef(backend: .phishin, id: "local:playlist-1", name: "Road Trip"),
            date: "3 tracks"
        )
        let recId = RecordingId(artistSlug: "grateful-dead", date: "1977-05-08", sourceId: "gd77-05-08.sbd")
        let track = PlayableTrack(
            id: "6f1c9a2e-0000-4000-8000-000000000001",
            title: "Scarlet Begonias",
            durationMs: 540_000,
            url: "https://archive.org/download/gd77-05-08/scarlet.mp3",
            showDate: "1977-05-08",
            venueName: "Barton Hall",
            artURL: "https://example.com/art.jpg",
            recordingId: recId
        )

        let info = playerLikeInfo(
            show: syntheticShow,
            track: track,
            queueKey: localPlaylistQueueKey("playlist-1"),
            recordingId: nil,
            externalSources: ExternalSourcesStore(defaults: UserDefaults(suiteName: "NowPlayingLikeTargetTests.\(UUID().uuidString)")!)
        )

        XCTAssertEqual(.relisten, info.target)
        XCTAssertNil(info.likeKey)
        XCTAssertEqual("relisten", info.record.backend)
        XCTAssertEqual("1977-05-08", info.record.showDate)
        XCTAssertEqual("grateful-dead", info.record.artistSlug)
        XCTAssertEqual("gd77-05-08.sbd", info.record.recordingId)
        XCTAssertEqual("Barton Hall", info.record.venueName)
        XCTAssertEqual("Scarlet Begonias", info.record.title)
    }

    func testRelistenPlayerLikeInfoPopulatesArtistName() {
        let show = ShowSummary(
            artist: ArtistRef(backend: .relisten, id: "grateful-dead", name: "Grateful Dead"),
            date: "1977-05-08",
            venue: "Barton Hall"
        )
        let track = PlayableTrack(
            id: "track-1",
            title: "Scarlet Begonias",
            durationMs: 540_000,
            url: "https://example.com/scarlet.mp3"
        )
        let info = playerLikeInfo(
            show: show,
            track: track,
            queueKey: "relisten:grateful-dead/1977-05-08/gd77-05-08",
            recordingId: "gd77-05-08",
            externalSources: ExternalSourcesStore(defaults: UserDefaults(suiteName: "NowPlayingLikeTargetTests.\(UUID().uuidString)")!)
        )
        XCTAssertEqual(.relisten, info.target)
        XCTAssertEqual("Grateful Dead", info.record.artistName)
        XCTAssertEqual("grateful-dead", info.record.artistSlug)
    }
}
