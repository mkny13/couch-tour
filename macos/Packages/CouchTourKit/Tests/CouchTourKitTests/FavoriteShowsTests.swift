import XCTest
@testable import CouchTourKit

@MainActor
final class FavoriteShowsTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "FavoriteShowsTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func record(_ artist: String = "billy-strings", _ date: String = "2026-11-21") -> FavoriteShowRecord {
        FavoriteShowRecord(artistKey: artist, artistName: artist, date: date, venue: "Hall", location: "Nashville, TN")
    }

    func testToggleOnAndOff() {
        let store = FavoriteShows(defaults: defaults)
        let r = record()
        XCTAssertFalse(store.contains(r.showKey))
        store.toggle(r)
        XCTAssertTrue(store.contains("billy-strings/2026-11-21"))
        XCTAssertEqual(1, store.active.count)
        store.toggle(r)
        XCTAssertFalse(store.contains(r.showKey))
        XCTAssertTrue(store.active.isEmpty)
        XCTAssertNotNil(store.changedSince(0).first?.deletedAt)
    }

    func testPersistsAcrossInstances() {
        FavoriteShows(defaults: defaults).toggle(record())
        let reloaded = FavoriteShows(defaults: defaults)
        XCTAssertTrue(reloaded.contains("billy-strings/2026-11-21"))
        XCTAssertEqual("Hall", reloaded.active.first?.venue)
    }

    func testSameDateDifferentArtistsAreIndependent() {
        let store = FavoriteShows(defaults: defaults)
        store.toggle(record("billy-strings"))
        XCTAssertTrue(store.contains("billy-strings/2026-11-21"))
        XCTAssertFalse(store.contains("phish/2026-11-21"))
        store.toggle(record("phish"))
        store.toggle(record("billy-strings"))
        XCTAssertFalse(store.contains("billy-strings/2026-11-21"))
        XCTAssertTrue(store.contains("phish/2026-11-21"))
    }

    func testToggleInvokesLocalChangeCallback() {
        let store = FavoriteShows(defaults: defaults)
        var count = 0
        store.onLocalChange = { count += 1 }
        store.toggle(record())
        XCTAssertEqual(1, count)
    }

    func testApplyFromSyncDoesNotInvokeLocalChangeCallback() {
        let store = FavoriteShows(defaults: defaults)
        var count = 0
        store.onLocalChange = { count += 1 }
        let row = FavoriteShowSyncRow(showKey: "phish/2026-11-21", artistKey: "phish", artistName: "Phish",
                                      date: "2026-11-21", updatedAt: 10)
        XCTAssertEqual(1, store.applyFromSync([row]))
        XCTAssertEqual(0, count)
    }

    func testApplyFromSyncLastWriterWins() {
        let store = FavoriteShows(defaults: defaults)
        func row(_ at: Int64, deleted: Int64? = nil) -> FavoriteShowSyncRow {
            FavoriteShowSyncRow(showKey: "phish/2026-11-21", artistKey: "phish", artistName: "Phish",
                                date: "2026-11-21", venue: nil, location: nil, updatedAt: at, deletedAt: deleted)
        }
        XCTAssertEqual(1, store.applyFromSync([row(100)]))
        XCTAssertTrue(store.contains("phish/2026-11-21"))
        // Older tombstone loses.
        XCTAssertEqual(0, store.applyFromSync([row(50, deleted: 50)]))
        XCTAssertTrue(store.contains("phish/2026-11-21"))
        // Newer tombstone wins.
        XCTAssertEqual(1, store.applyFromSync([row(200, deleted: 200)]))
        XCTAssertFalse(store.contains("phish/2026-11-21"))
        XCTAssertTrue(store.active.isEmpty)
    }

    func testChangedSinceIsStrict() {
        let store = FavoriteShows(defaults: defaults)
        store.toggle(record())
        let at = store.changedSince(0)[0].updatedAt
        XCTAssertTrue(store.changedSince(at).isEmpty)
    }

    func testShowSummaryResolvesRealArtistRefSoSourcePickersSurvive() {
        let row = FavoriteShowSyncRow(showKey: "wsp/2000-01-01", artistKey: "wsp", artistName: "WSP",
                                      date: "2000-01-01", venue: "V", location: "L", updatedAt: 1)
        let real = ArtistRef(backend: .relisten, id: "wsp", name: "Widespread Panic", hasMultipleSources: true)
        XCTAssertTrue(row.showSummary(artists: [real]).artist.hasMultipleSources)
        // Unresolvable (offline / unknown) falls back to the stored name.
        XCTAssertEqual("WSP", row.showSummary(artists: []).artist.name)
        let phish = FavoriteShowSyncRow(showKey: "phish/2000-01-01", artistKey: "phish", artistName: "Phish",
                                        date: "2000-01-01", updatedAt: 1)
        XCTAssertEqual(PHISH, phish.showSummary(artists: [real]).artist)
    }
}
