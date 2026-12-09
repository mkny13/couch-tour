import XCTest
@testable import CouchTourKit

/// #58: Relisten's local `LikedTracks` (mirrors `FavoritesTests`) and phish.in's server-side
/// like/unlike request shape (mirrors `PhishInAPIAuthRequestTests`).
@MainActor
final class LikedTracksTests: XCTestCase {
    private func isolatedDefaults() -> UserDefaults {
        let suiteName = "LikedTracksTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        return defaults
    }

    func testTogglingAnIdAddsIt() {
        let liked = LikedTracks(defaults: isolatedDefaults())
        liked.toggle("track-uuid")
        XCTAssertEqual(["track-uuid"], liked.ids)
    }

    func testTogglingAnAlreadyLikedIdRemovesIt() {
        let liked = LikedTracks(defaults: isolatedDefaults())
        liked.toggle("track-uuid")
        liked.toggle("track-uuid")
        XCTAssertTrue(liked.ids.isEmpty)
    }

    func testPersistsAcrossInstancesSharingTheSameDefaults() {
        let defaults = isolatedDefaults()
        LikedTracks(defaults: defaults).toggle("track-uuid")
        XCTAssertEqual(["track-uuid"], LikedTracks(defaults: defaults).ids)
    }
}

@MainActor
final class LikedTrackRecordsTests: XCTestCase {
    private func isolatedDefaults() -> UserDefaults {
        let suiteName = "LikedTrackRecordsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        return defaults
    }

    private let rec = LikedTrackRecord(
        trackId: "uuid-1", backend: "relisten", showDate: "1997-11-22", artistSlug: "phish",
        recordingId: "tape-1", title: "Tweezer", durationMs: 600, venueName: "Hampton", likedAt: 42
    )

    func testRecordSurvivesReload() {
        let defaults = isolatedDefaults()
        let first = LikedTracks(defaults: defaults)
        first.toggle(rec)
        let reloaded = LikedTracks(defaults: defaults)
        XCTAssertTrue(reloaded.ids.contains("uuid-1"))
        XCTAssertEqual(1, reloaded.listableRecords.count)
        XCTAssertEqual("uuid-1", reloaded.listableRecords[0].trackId)
        XCTAssertEqual("Tweezer", reloaded.listableRecords[0].title)
        XCTAssertEqual(42, reloaded.listableRecords[0].likedAt)
    }

    func testLegacyIdsStayLikedButAreNotListable() {
        let defaults = isolatedDefaults()
        defaults.set(["legacy-uuid"], forKey: "liked_relisten_track_ids")
        let liked = LikedTracks(defaults: defaults)
        XCTAssertTrue(liked.ids.contains("legacy-uuid"))
        XCTAssertTrue(liked.listableRecords.isEmpty)
    }

    func testUnlikingDropsRecord() {
        let defaults = isolatedDefaults()
        let liked = LikedTracks(defaults: defaults)
        liked.toggle(rec)
        liked.toggle(rec)
        XCTAssertTrue(LikedTracks(defaults: defaults).ids.isEmpty)
        XCTAssertTrue(LikedTracks(defaults: defaults).listableRecords.isEmpty)
    }

    func testListableRowsContainNoRawId() {
        let liked = LikedTracks(defaults: isolatedDefaults())
        liked.toggle(rec)
        liked.toggle(LikedTrackRecord(trackId: "uuid-bare", backend: "relisten", showDate: "", title: "", durationMs: 0))
        let items = LibrarySources.items(playlists: [], playlistTracks: [], likedTracks: liked.listableRecords)
        XCTAssertEqual(["Tweezer"], items.map(\.name))
        XCTAssertFalse(items.contains { "\($0.name)\($0.subtitle)\($0.artist)".contains("uuid") })
    }

    func testArchiveRecordPersistsAndUnlikeLeavesTombstoneAcrossRelaunch() {
        let defaults = isolatedDefaults()
        let archiveRec = LikedTrackRecord(
            trackId: "archive:stnickspicks2024.flac16/stnickspicks2024s1t04.mp3",
            backend: "archive",
            showDate: "",
            title: "Sleigh Ride",
            durationMs: 180_000,
            likedAt: 1000,
            streamUrl: "https://archive.org/download/stnickspicks2024.flac16/stnickspicks2024s1t04.mp3",
            sourceTitle: "Saint Nick's Picks 2024"
        )
        let first = LikedTracks(defaults: defaults)
        first.toggle(archiveRec)

        let reloaded = LikedTracks(defaults: defaults)
        XCTAssertTrue(reloaded.ids.contains(archiveRec.trackId))
        XCTAssertEqual(1, reloaded.listableRecords.count)

        reloaded.toggle(archiveRec)
        let afterUnlike = LikedTracks(defaults: defaults)
        XCTAssertFalse(afterUnlike.ids.contains(archiveRec.trackId))
        XCTAssertTrue(afterUnlike.listableRecords.isEmpty)
        let changes = afterUnlike.changedSince(0)
        XCTAssertEqual(1, changes.count)
        XCTAssertEqual(archiveRec.trackId, changes[0].trackId)
        XCTAssertNotNil(changes[0].deletedAt)
    }

    func testLegacyRecordsWithoutNewFieldsDecodeAndPushOnce() throws {
        let defaults = isolatedDefaults()
        let legacyJSON = """
        [{"trackId":"legacy-1","backend":"relisten","showDate":"1997-11-22","artistSlug":"phish","recordingId":"rec-1","title":"Ghost","durationMs":500,"venueName":"Hampton","likedAt":42}]
        """
        defaults.set(["legacy-1"], forKey: "liked_relisten_track_ids")
        defaults.set(Data(legacyJSON.utf8), forKey: "liked_relisten_track_records")

        let liked = LikedTracks(defaults: defaults)
        XCTAssertTrue(liked.ids.contains("legacy-1"))
        XCTAssertEqual(1, liked.listableRecords.count)
        XCTAssertNil(liked.listableRecords[0].updatedAt)

        // With watermark 0, legacy record without updatedAt is returned once using likedAt.
        let initial = liked.changedSince(0)
        XCTAssertEqual(1, initial.count)
        XCTAssertEqual(42, initial[0].updatedAt)
        // With watermark >= 42, it is not pushed again.
        XCTAssertTrue(liked.changedSince(42).isEmpty)
    }

    func testLegacyIdWithoutRecordPushesOnce() throws {
        let defaults = isolatedDefaults()
        defaults.set(["legacy-uuid"], forKey: "liked_relisten_track_ids")

        let liked = LikedTracks(defaults: defaults)
        let initial = liked.changedSince(0)
        XCTAssertEqual(1, initial.count)
        XCTAssertEqual("legacy-uuid", initial[0].trackId)
        XCTAssertEqual("relisten", initial[0].backend)
        XCTAssertNil(initial[0].deletedAt)
        let watermark = try XCTUnwrap(initial[0].updatedAt)

        // Advancing watermark does not re-push, including across relaunch.
        XCTAssertTrue(liked.changedSince(watermark).isEmpty)
        let reloaded = LikedTracks(defaults: defaults)
        XCTAssertTrue(reloaded.changedSince(watermark).isEmpty)
    }

    func testUnlikingLegacyIdProducesPushableTombstone() throws {
        let defaults = isolatedDefaults()
        defaults.set(["legacy-uuid"], forKey: "liked_relisten_track_ids")

        let liked = LikedTracks(defaults: defaults)
        let watermark = try XCTUnwrap(liked.changedSince(0).first?.updatedAt)

        liked.toggle("legacy-uuid")
        XCTAssertFalse(liked.ids.contains("legacy-uuid"))

        let changes = liked.changedSince(watermark)
        XCTAssertEqual(1, changes.count)
        XCTAssertEqual("legacy-uuid", changes[0].trackId)
        XCTAssertEqual("relisten", changes[0].backend)
        XCTAssertNotNil(changes[0].deletedAt)

        let reloaded = LikedTracks(defaults: defaults)
        let reloadedChanges = reloaded.changedSince(watermark)
        XCTAssertEqual(1, reloadedChanges.count)
        XCTAssertNotNil(reloadedChanges[0].deletedAt)
    }

    func testIdOnlyToggleLikeAndUnlikeProducePushableRelistenRecords() throws {
        let defaults = isolatedDefaults()
        let liked = LikedTracks(defaults: defaults)

        liked.toggle("bare-uuid")
        let likedChanges = liked.changedSince(0)
        XCTAssertEqual(1, likedChanges.count)
        XCTAssertEqual("bare-uuid", likedChanges[0].trackId)
        XCTAssertEqual("relisten", likedChanges[0].backend)
        XCTAssertNil(likedChanges[0].deletedAt)
        let watermark = try XCTUnwrap(likedChanges[0].updatedAt)

        liked.toggle("bare-uuid")
        let unlikedChanges = liked.changedSince(watermark)
        XCTAssertEqual(1, unlikedChanges.count)
        XCTAssertEqual("bare-uuid", unlikedChanges[0].trackId)
        XCTAssertEqual("relisten", unlikedChanges[0].backend)
        XCTAssertNotNil(unlikedChanges[0].deletedAt)
    }

    func testApplyRemoteLastWriterWinsPersistsAcrossRelaunchWithoutFiringLocalChange() {
        let defaults = isolatedDefaults()
        let liked = LikedTracks(defaults: defaults)
        var localChangeCount = 0
        liked.onLocalChange = { localChangeCount += 1 }

        let remoteLike = LikedTrackRecord(
            trackId: "archive:item1/t1.mp3", backend: "archive", showDate: "",
            title: "Track 1", durationMs: 1000, likedAt: 100, updatedAt: 200, deletedAt: nil,
            streamUrl: "https://archive.org/download/item1/t1.mp3", sourceTitle: "Item 1"
        )
        XCTAssertEqual(1, liked.applyRemote([remoteLike]))
        XCTAssertEqual(0, localChangeCount)
        XCTAssertTrue(liked.ids.contains("archive:item1/t1.mp3"))

        // Older tombstone loses.
        var olderTombstone = remoteLike
        olderTombstone.updatedAt = 150
        olderTombstone.deletedAt = 150
        XCTAssertEqual(0, liked.applyRemote([olderTombstone]))
        XCTAssertTrue(liked.ids.contains("archive:item1/t1.mp3"))

        // Reloading from UserDefaults preserves the remote like (verifies JSON encoding, not raw struct array).
        let reloaded = LikedTracks(defaults: defaults)
        XCTAssertTrue(reloaded.ids.contains("archive:item1/t1.mp3"))
        XCTAssertEqual(1, reloaded.listableRecords.count)

        // Newer tombstone wins and removes from ids + listableRecords across relaunch.
        var newerTombstone = remoteLike
        newerTombstone.updatedAt = 300
        newerTombstone.deletedAt = 300
        XCTAssertEqual(1, reloaded.applyRemote([newerTombstone]))
        XCTAssertFalse(reloaded.ids.contains("archive:item1/t1.mp3"))
        XCTAssertTrue(reloaded.listableRecords.isEmpty)
        XCTAssertFalse(LikedTracks(defaults: defaults).ids.contains("archive:item1/t1.mp3"))
    }

    func testToggleFiresOnLocalChange() {
        let liked = LikedTracks(defaults: isolatedDefaults())
        var count = 0
        liked.onLocalChange = { count += 1 }
        liked.toggle(rec)
        XCTAssertEqual(1, count)
    }
}

final class PhishInAPILikesRequestTests: XCTestCase {
    private var server: MockServer!

    override func setUp() {
        super.setUp()
        server = MockServer()
        server.start()
        PhishInAPI.baseURL = URL(string: "https://mock.test/api/v2")!
        PhishInAPI.authToken = "abc123"
    }

    override func tearDown() {
        server.shutdown()
        PhishInAPI.baseURL = URL(string: "https://phish.in/api/v2")!
        PhishInAPI.authToken = nil
        PhishInAPI.onUnauthorized = nil
        super.tearDown()
    }

    func testLikePostsTheLikableTypeAndId() async throws {
        server.enqueue("{}")

        try await PhishInAPI.like(.track, 42)

        let request = server.takeRequest()!
        XCTAssertEqual(["api", "v2", "likes"], request.pathSegments)
        XCTAssertEqual("POST", request.httpMethod)
        let body = try JSONSerialization.jsonObject(with: Data(request.bodyString!.utf8)) as! [String: Any]
        XCTAssertEqual("Track", body["likable_type"] as? String)
        XCTAssertEqual(42, body["likable_id"] as? Int)
    }

    func testShowLikePostsTheShowLikableType() async throws {
        // The show-detail header's Like pill (#148) — same endpoint, `Show` as the
        // likable_type, mirroring Android's Show/Track/Playlist split.
        server.enqueue("{}")

        try await PhishInAPI.like(.show, 1997)

        let request = server.takeRequest()!
        let body = try JSONSerialization.jsonObject(with: Data(request.bodyString!.utf8)) as! [String: Any]
        XCTAssertEqual("Show", body["likable_type"] as? String)
        XCTAssertEqual(1997, body["likable_id"] as? Int)
    }

    func testUnlikeSendsADeleteWithQueryParams() async throws {
        server.enqueue("{}")

        try await PhishInAPI.unlike(.track, 42)

        let request = server.takeRequest()!
        XCTAssertEqual("DELETE", request.httpMethod)
        XCTAssertEqual("Track", request.queryValue("likable_type"))
        XCTAssertEqual("42", request.queryValue("likable_id"))
    }

    func testLikeAndUnlikeCarryTheAuthToken() async throws {
        server.enqueue("{}")
        try await PhishInAPI.like(.track, 42)
        XCTAssertEqual("abc123", server.takeRequest()!.value(forHTTPHeaderField: "X-Auth-Token"))
    }
}
