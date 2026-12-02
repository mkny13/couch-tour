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

    func testUpsertArchiveRecordsKeyAndTitle() {
        let store = ExternalSourcesStore(defaults: defaults)
        let r = store.upsert(.archive("stnickspicks2024.flac16"), title: "St. Nick's", now: 100)
        XCTAssertEqual(r.queueKey, "archive:stnickspicks2024.flac16")
        XCTAssertEqual(r.ref, .archive("stnickspicks2024.flac16"))
        XCTAssertEqual(r.title, "St. Nick's")
        XCTAssertFalse(r.saved)
        XCTAssertEqual(r.addedAt, 100)
    }

    func testUpsertKeepsSavedAndAddedAtButRefreshesTitle() {
        let store = ExternalSourcesStore(defaults: defaults)
        _ = store.upsert(.m3u(url), title: "Old", now: 100)
        store.setSaved(queueKey: m3uQueueKey(playlistURL: url), true)
        let r = store.upsert(.m3u(url), title: "New", now: 500)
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
