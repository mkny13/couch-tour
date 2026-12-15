import XCTest
@testable import CouchTourKit

/// The on-disk show-metadata cache that lets startup restore Now Playing without the network.
final class ResumeCacheTests: XCTestCase {
    private var dir: URL!
    private var nowMs: Int64 = 1_000_000_000_000
    private let day: Int64 = 86_400_000

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("resume-cache-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func makeCache() -> ResumeCache {
        ResumeCache(directory: dir, now: { [unowned self] in Date(timeIntervalSince1970: Double(nowMs) / 1000) })
    }

    private func detail(_ date: String) -> ShowDetail {
        let summary = ShowSummary(artist: ArtistRef(backend: .phishin, id: "phish", name: "Phish"), date: date, venue: "MSG")
        let track = PlayableTrack(id: "t-\(date)", title: "Tweezer", url: "https://example.com/a.mp3")
        return ShowDetail(summary: summary, tracks: [track])
    }

    private func row(_ date: String, updatedAt: Int64, finished: Bool = false) -> PlaybackProgress {
        PlaybackProgress(queueKey: "show:\(date)", title: date, subtitle: "", trackIndex: 0, positionMs: 1,
                         trackTitle: "Tweezer", updatedAt: updatedAt, finished: finished)
    }

    func testRoundTripsADetail() {
        let cache = makeCache()
        let rows = [row("1997-11-17", updatedAt: 10)]
        cache.put(detail("1997-11-17"), queueKey: "show:1997-11-17", inProgress: rows)
        XCTAssertEqual(cache.load(queueKey: "show:1997-11-17"), detail("1997-11-17"))
        // A fresh instance over the same directory sees it too (it is on disk, not in memory).
        XCTAssertEqual(makeCache().load(queueKey: "show:1997-11-17"), detail("1997-11-17"))
    }

    func testKeepsOnlyTheThreeMostRecentlyPlayed() {
        let cache = makeCache()
        let dates = ["2000-01-01", "2000-01-02", "2000-01-03", "2000-01-04"]
        let rows = dates.enumerated().map { row($0.element, updatedAt: Int64($0.offset + 1)) }
        for d in dates { cache.put(detail(d), queueKey: "show:\(d)", inProgress: rows) }
        XCTAssertNil(cache.load(queueKey: "show:2000-01-01"), "oldest drops out of the top 3")
        for d in dates.dropFirst() { XCTAssertNotNil(cache.load(queueKey: "show:\(d)")) }
        XCTAssertEqual(cache.entries().count, 3)
    }

    func testExpiresAfterFourteenDaysEvenIfStillInProgress() {
        let cache = makeCache()
        let rows = [row("1997-11-17", updatedAt: 10)]
        cache.put(detail("1997-11-17"), queueKey: "show:1997-11-17", inProgress: rows)
        nowMs += 13 * day
        XCTAssertNotNil(cache.load(queueKey: "show:1997-11-17"))
        nowMs += 1 * day + 1
        XCTAssertNil(cache.load(queueKey: "show:1997-11-17"))
        cache.prune(inProgress: rows)
        XCTAssertTrue(cache.entries().isEmpty)
    }

    func testEvictsWhenTheQueueFinishes() {
        let cache = makeCache()
        cache.put(detail("1997-11-17"), queueKey: "show:1997-11-17", inProgress: [row("1997-11-17", updatedAt: 10)])
        // A finished row no longer appears in `inProgress()`.
        cache.prune(inProgress: [])
        XCTAssertNil(cache.load(queueKey: "show:1997-11-17"))
    }

    func testSkipsQueuesItCannotRebuildFromCache() {
        let cache = makeCache()
        for key in ["youtube:abc", ytlistQueueKey("PLabc123"), "archive:some-item", "m3u:" + String(repeating: "a", count: 64)] {
            let r = PlaybackProgress(queueKey: key, title: "", subtitle: "", trackIndex: 0, positionMs: 1,
                                     trackTitle: "", updatedAt: 5)
            cache.put(detail("1997-11-17"), queueKey: key, inProgress: [r])
            XCTAssertNil(cache.load(queueKey: key), key)
        }
    }

    func testStoresRecordingAndLocalPlaylistQueues() {
        let cache = makeCache()
        let keys = ["relisten:grateful-dead/1977-05-08/abc", "local-playlist:42"]
        let rows = keys.map {
            PlaybackProgress(queueKey: $0, title: "", subtitle: "", trackIndex: 0, positionMs: 1, trackTitle: "", updatedAt: 5)
        }
        for k in keys { cache.put(detail("1977-05-08"), queueKey: k, inProgress: rows) }
        for k in keys { XCTAssertNotNil(cache.load(queueKey: k), k) }
        XCTAssertEqual(Set(cache.entries().map(\.kind)), ["recording", "localPlaylist"])
    }
}
