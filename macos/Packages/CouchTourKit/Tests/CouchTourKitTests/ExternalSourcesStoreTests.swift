import XCTest
@testable import CouchTourKit

@MainActor
final class ExternalSourcesStoreTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "ExternalSourcesStoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private let url = "https://example.com/lists/picks.m3u"

    func testUpsertArchiveRecordsKeyAndTitle() throws {
        let store = ExternalSourcesStore(defaults: defaults)
        let r = try XCTUnwrap(store.upsert(.archive("stnickspicks2024.flac16"), title: "St. Nick's", now: 100))
        XCTAssertEqual(r.queueKey, "archive:stnickspicks2024.flac16")
        XCTAssertEqual(r.ref, .archive("stnickspicks2024.flac16"))
        XCTAssertEqual(r.title, "St. Nick's")
        XCTAssertFalse(r.saved)
        XCTAssertEqual(r.addedAt, 100)
    }

    func testUpsertSkipsYouTubeRefs() {
        let store = ExternalSourcesStore(defaults: defaults)
        XCTAssertNil(store.upsert(.youtube(.video("dQw4w9WgXcQ")), title: "Video", now: 100))
        XCTAssertNil(store.upsert(.youtube(.playlist("PL123456", startVideoId: nil)), title: "Playlist", now: 101))
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertTrue(store.changedSince(0).isEmpty)
        XCTAssertEqual(ExternalSourcesStore.queueKey(for: .youtube(.video("dQw4w9WgXcQ"))), "youtube:dQw4w9WgXcQ")
        XCTAssertEqual(ExternalSourcesStore.queueKey(for: .youtube(.playlist("PL123456", startVideoId: nil))), "ytlist:PL123456")
    }

    func testUpsertKeepsSavedAndAddedAtButRefreshesTitle() throws {
        let store = ExternalSourcesStore(defaults: defaults)
        _ = store.upsert(.m3u(url), title: "Old", now: 100)
        store.setSaved(queueKey: m3uQueueKey(playlistURL: url), true)
        let r = try XCTUnwrap(store.upsert(.m3u(url), title: "New", now: 500))
        XCTAssertTrue(r.saved)
        XCTAssertEqual(r.addedAt, 100)
        XCTAssertEqual(r.title, "New")
        XCTAssertEqual(store.records.count, 1)
    }

    func testSaveUnsaveAndSavedList() {
        let store = ExternalSourcesStore(defaults: defaults)
        _ = store.upsert(.archive("a"), title: "A", now: 1)
        _ = store.upsert(.archive("b"), title: "B", now: 2)
        XCTAssertTrue(store.savedRecords.isEmpty)
        store.setSaved(queueKey: "archive:b", true)
        XCTAssertEqual(store.savedRecords.map(\.queueKey), ["archive:b"])
        store.setSaved(queueKey: "archive:b", false)
        XCTAssertTrue(store.savedRecords.isEmpty)
        // Unsaving keeps the row so a hash can still resume.
        XCTAssertNotNil(store.record(queueKey: "archive:b"))
    }

    func testHashLookupMapsM3uKeyBackToUrl() {
        let store = ExternalSourcesStore(defaults: defaults)
        _ = store.upsert(.m3u(url), title: "Picks", now: 1)
        let key = m3uQueueKey(playlistURL: url)
        XCTAssertEqual(store.record(queueKey: key)?.ref, .m3u(url))
        XCTAssertNil(store.record(queueKey: m3uQueueKey(playlistURL: "https://example.com/other.m3u")))
    }

    func testPersistsAcrossInstances() {
        let a = ExternalSourcesStore(defaults: defaults)
        _ = a.upsert(.archive("x"), title: "X", now: 7)
        a.setSaved(queueKey: "archive:x", true)
        let b = ExternalSourcesStore(defaults: defaults)
        XCTAssertEqual(b.savedRecords.map(\.title), ["X"])
    }

    func testCorruptStorageIsIgnored() {
        defaults.set(Data("not json".utf8), forKey: "external_sources_json")
        XCTAssertTrue(ExternalSourcesStore(defaults: defaults).records.isEmpty)
    }

    // MARK: - Sync (#1086)

    /// Rows written before records synced carry no updatedAt; they decode with updatedAt =
    /// addedAt and are queued for their first push, so a source already opened here reaches
    /// the other devices once this build syncs.
    func testLegacyJsonDecodesWithUpdatedAtFromAddedAtAndIsQueuedForPush() throws {
        let key = m3uQueueKey(playlistURL: url)
        let legacy = #"[{"queueKey":"\#(key)","kind":"m3u","value":"\#(url)","title":"Picks","saved":true,"addedAt":42}]"#
        defaults.set(Data(legacy.utf8), forKey: "external_sources_json")
        let store = ExternalSourcesStore(defaults: defaults)
        let r = try XCTUnwrap(store.record(queueKey: key))
        XCTAssertEqual(r.updatedAt, 42)
        XCTAssertNil(r.deletedAt)
        XCTAssertTrue(r.saved)
        XCTAssertEqual(store.changedSince(0, onlyLocalDirty: true).map(\.queueKey), [key])
    }

    func testUpsertAndSetSavedBumpUpdatedAtOnlyOnRealChanges() {
        let store = ExternalSourcesStore(defaults: defaults)
        let key = m3uQueueKey(playlistURL: url)
        XCTAssertEqual(store.upsert(.m3u(url), title: "Picks", now: 100)?.updatedAt, 100)
        // Reopening with the same title is not a change and must not queue a push.
        XCTAssertEqual(store.upsert(.m3u(url), title: "Picks", now: 200)?.updatedAt, 100)
        XCTAssertEqual(store.upsert(.m3u(url), title: "Renamed", now: 300)?.updatedAt, 300)
        store.setSaved(queueKey: key, true, now: 400)
        XCTAssertEqual(store.record(queueKey: key)?.updatedAt, 400)
        store.setSaved(queueKey: key, true, now: 500)
        XCTAssertEqual(store.record(queueKey: key)?.updatedAt, 400)
        XCTAssertEqual(store.changedSince(300).map(\.queueKey), [key])
        XCTAssertTrue(store.changedSince(400).isEmpty)
    }

    func testMarkPushedClearsDirtyOnlyForTheVersionPushed() {
        let store = ExternalSourcesStore(defaults: defaults)
        _ = store.upsert(.archive("a"), title: "A", now: 10)
        let pushed = store.changedSince(0, onlyLocalDirty: true)
        _ = store.upsert(.archive("a"), title: "A2", now: 20) // edited while the push was in flight
        store.markPushed(pushed)
        XCTAssertEqual(store.changedSince(0, onlyLocalDirty: true).map(\.title), ["A2"])
        store.markPushed(store.changedSince(0, onlyLocalDirty: true))
        XCTAssertTrue(store.changedSince(0, onlyLocalDirty: true).isEmpty)
        // Dirty state survives a relaunch.
        XCTAssertTrue(ExternalSourcesStore(defaults: defaults).changedSince(0, onlyLocalDirty: true).isEmpty)
    }

    /// The bug: an m3u row started on another device had no record here, so its hash could
    /// never turn back into a URL. A synced record has to be enough on its own.
    func testSyncedRecordResolvesM3uKeyWithNoLocalOpen() {
        let store = ExternalSourcesStore(defaults: defaults)
        let key = m3uQueueKey(playlistURL: url)
        XCTAssertTrue(store.isMissingM3uRecord(queueKey: key))
        let accepted = store.applyFromSync([
            ExternalSourceRecord(queueKey: key, kind: "m3u", value: url, title: "Picks", saved: false, addedAt: 5, updatedAt: 9),
        ])
        XCTAssertEqual(accepted, 1)
        XCTAssertEqual(store.record(queueKey: key)?.ref, .m3u(url))
        XCTAssertFalse(store.isMissingM3uRecord(queueKey: key))
        // A pulled row is not echoed back.
        XCTAssertTrue(store.changedSince(0, onlyLocalDirty: true).isEmpty)
        XCTAssertEqual(ExternalSourcesStore(defaults: defaults).record(queueKey: key)?.value, url)
    }

    func testApplyFromSyncIsLastWriteWinsAndHonoursTombstones() throws {
        let store = ExternalSourcesStore(defaults: defaults)
        let key = m3uQueueKey(playlistURL: url)
        _ = store.upsert(.m3u(url), title: "Local", now: 100)
        XCTAssertEqual(store.applyFromSync([
            ExternalSourceRecord(queueKey: key, kind: "m3u", value: url, title: "Older", saved: true, addedAt: 1, updatedAt: 50),
        ]), 0)
        XCTAssertEqual(store.record(queueKey: key)?.title, "Local")
        XCTAssertEqual(store.applyFromSync([
            ExternalSourceRecord(queueKey: key, kind: "m3u", value: url, title: "Newer", saved: true, addedAt: 1, updatedAt: 150),
        ]), 1)
        XCTAssertEqual(store.record(queueKey: key)?.title, "Newer")
        XCTAssertEqual(store.savedRecords.count, 1)
        _ = store.applyFromSync([
            ExternalSourceRecord(queueKey: key, kind: "m3u", value: url, title: "Newer", saved: true, addedAt: 1, updatedAt: 200, deletedAt: 200),
        ])
        XCTAssertNil(store.record(queueKey: key))
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertTrue(store.isMissingM3uRecord(queueKey: key))
        // Reopening resurrects it with a fresh clock that beats the tombstone.
        let r = try XCTUnwrap(store.upsert(.m3u(url), title: "Back", now: 300))
        XCTAssertNil(r.deletedAt)
        XCTAssertEqual(r.updatedAt, 300)
        XCTAssertEqual(store.record(queueKey: key)?.title, "Back")
    }

    func testIsMissingM3uRecordIgnoresOtherKinds() {
        let store = ExternalSourcesStore(defaults: defaults)
        XCTAssertFalse(store.isMissingM3uRecord(queueKey: "archive:x"))
        XCTAssertFalse(store.isMissingM3uRecord(queueKey: "show:1997-11-22"))
        XCTAssertEqual(m3uMissingRecordMessage, "Open this playlist once on this device to resume it")
    }

    func testOnLocalChangeFiresForUpsertAndSaveButNotForPulledRows() {
        let store = ExternalSourcesStore(defaults: defaults)
        var fired = 0
        store.onLocalChange = { fired += 1 }
        _ = store.upsert(.archive("a"), title: "A", now: 1)
        _ = store.upsert(.archive("a"), title: "A", now: 2)
        store.setSaved(queueKey: "archive:a", true, now: 3)
        XCTAssertEqual(fired, 2)
        _ = store.applyFromSync([
            ExternalSourceRecord(queueKey: "archive:b", kind: "archive", value: "b", title: "B", saved: false, addedAt: 1, updatedAt: 1),
        ])
        XCTAssertEqual(fired, 2)
    }

    func testExternalSourceRefResolvesArchiveAndM3uQueueKeys() {
        let store = ExternalSourcesStore(defaults: defaults)
        XCTAssertEqual(
            externalSourceRef(forQueueKey: "archive:mistlemoe", externalSources: store),
            .archive("mistlemoe")
        )

        let m3uKey = m3uQueueKey(playlistURL: url)
        XCTAssertNil(externalSourceRef(forQueueKey: m3uKey, externalSources: store))

        _ = store.upsert(.m3u(url), title: "Picks", now: 1)
        XCTAssertEqual(
            externalSourceRef(forQueueKey: m3uKey, externalSources: store),
            .m3u(url)
        )

        XCTAssertNil(externalSourceRef(forQueueKey: "show:phishin:1998-12-31", externalSources: store))
        XCTAssertNil(externalSourceRef(forQueueKey: "youtube:dQw4w9WgXcQ", externalSources: store))
        XCTAssertNil(externalSourceRef(forQueueKey: nil, externalSources: store))
    }
}

final class ExternalSourceShowDetailTests: XCTestCase {
    func testDetailIsKeyedByArchiveAndM3uKeys() {
        let t = PlayableTrack(id: "a", title: "A", position: 0, durationMs: 0, url: "https://archive.org/download/x/a.mp3")
        let a = externalSourceShowDetail(.archive("x"), title: "X", tracks: [t])
        XCTAssertEqual(a.queueKey, "archive:x")
        XCTAssertEqual(a.summary.artist.name, "X")
        XCTAssertEqual(a.summary.date, "1 track")
        let url = "https://example.com/p.m3u"
        XCTAssertEqual(externalSourceShowDetail(.m3u(url), title: "P", tracks: [t]).queueKey, m3uQueueKey(playlistURL: url))
    }
}

final class ExternalSourceFetchPolicyTests: XCTestCase {
    /// A saved M3U must be re-fetched on open; a cached max-age response would hide edits.
    func testRequestIgnoresLocalCache() {
        let r = externalSourceRequest(URL(string: "https://example.com/p.m3u")!)
        XCTAssertEqual(r.cachePolicy, .reloadIgnoringLocalCacheData)
    }

    func testExternalQueueKeysAreNotAddableToLocalPlaylists() {
        XCTAssertTrue(isExternalSourceQueueKey("archive:x"))
        XCTAssertTrue(isExternalSourceQueueKey(m3uQueueKey(playlistURL: "https://example.com/p.m3u")))
        XCTAssertFalse(isExternalSourceQueueKey("show:1997-02-13"))
        XCTAssertFalse(isExternalSourceQueueKey(nil))
    }
}

final class IsCurrentExternalTrackTests: XCTestCase {
    func testMatchesMultiSetArchiveTrackByQueueKeyAndPosition() throws {
        let json = """
        {
          "metadata": { "title": "Mistletapes 2026" },
          "files": [
            { "name": "s1t01.mp3", "title": "Opener" },
            { "name": "s2t01.mp3", "title": "Set 2 Opener" },
            { "name": "s2t04.mp3", "title": "s2t04 David Lowery - Merry Christmas Emily" }
          ]
        }
        """
        let queue = try parseArchiveMetadata(identifier: "mistletapes2026", data: Data(json.utf8))
        let detail = externalSourceShowDetail(.archive("mistletapes2026"), title: queue.title, tracks: queue.tracks)
        let playing = queue.tracks[2]

        XCTAssertEqual(playing.setName, "Set 2")
        XCTAssertEqual(playing.position, 2)
        XCTAssertTrue(isCurrentExternalTrack(
            playerQueueKey: detail.queueKey,
            currentTrack: playing,
            queueKey: ExternalSourcesStore.queueKey(for: .archive("mistletapes2026")),
            track: queue.tracks[2]
        ))
        XCTAssertFalse(isCurrentExternalTrack(
            playerQueueKey: detail.queueKey,
            currentTrack: playing,
            queueKey: ExternalSourcesStore.queueKey(for: .archive("mistletapes2026")),
            track: queue.tracks[0]
        ))
        XCTAssertFalse(isCurrentExternalTrack(
            playerQueueKey: "archive:other",
            currentTrack: playing,
            queueKey: ExternalSourcesStore.queueKey(for: .archive("mistletapes2026")),
            track: queue.tracks[2]
        ))
        XCTAssertFalse(isCurrentExternalTrack(
            playerQueueKey: nil,
            currentTrack: nil,
            queueKey: ExternalSourcesStore.queueKey(for: .archive("mistletapes2026")),
            track: queue.tracks[2]
        ))
    }

    func testMatchesDuplicateM3uUrlsByPositionAndSurvivesSkipFiller() {
        let url = "https://example.com/list.m3u"
        let result = parseM3u("""
        #EXTM3U
        #EXTINF:60,Tuning
        https://example.com/dup.mp3
        #EXTINF:120,Song Two
        https://example.com/dup.mp3
        """)
        let queueKey = ExternalSourcesStore.queueKey(for: .m3u(url))
        let filtered = filterPlaybackTracks(tracks: result.entries, startIndex: 0, skipFiller: true)
        let playing = filtered.tracks[filtered.startIndex]

        XCTAssertEqual(playing.title, "Song Two")
        XCTAssertFalse(isCurrentExternalTrack(
            playerQueueKey: queueKey,
            currentTrack: playing,
            queueKey: queueKey,
            track: result.entries[0]
        ))
        XCTAssertTrue(isCurrentExternalTrack(
            playerQueueKey: queueKey,
            currentTrack: playing,
            queueKey: queueKey,
            track: result.entries[1]
        ))
    }
}
