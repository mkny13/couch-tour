import XCTest
@testable import CouchTourKit

private final class FakeDownloader: AudioDownloader, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var downloaded: [URL] = []
    var failing: Set<URL> = []
    func download(_ url: URL) async throws -> URL {
        lock.lock(); downloaded.append(url); let fail = failing.contains(url); lock.unlock()
        if fail { throw URLError(.notConnectedToInternet) }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("audio:\(url.absoluteString)".utf8).write(to: tmp)
        return tmp
    }
}

private final class Clock: @unchecked Sendable {
    var ms: Int64 = 1_700_000_000_000
    var date: Date { Date(timeIntervalSince1970: Double(ms) / 1000) }
}

final class AudioCacheTests: XCTestCase {
    private var dir: URL!
    private let clock = Clock()

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("audiocache-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func makeCache() -> AudioCache { AudioCache(directory: dir, now: { [clock] in clock.date }) }

    private func track(_ n: Int, flac: Bool = true, key: String = "k") -> PlayableTrack {
        PlayableTrack(
            id: "t\(n)", title: "T\(n)", position: n, durationMs: 1000, url: "https://x.test/\(key)/\(n).mp3",
            flacUrl: flac ? "https://x.test/\(key)/\(n).flac" : nil)
    }

    private func row(_ key: String, index: Int = 0, updatedAt: Int64, finished: Bool = false) -> PlaybackProgress {
        PlaybackProgress(
            queueKey: key, title: key, subtitle: "", trackIndex: index, positionMs: 5, trackTitle: "T",
            updatedAt: updatedAt, finished: finished)
    }

    private func meta(_ keys: [String]) -> [String: [PlayableTrack]] {
        Dictionary(uniqueKeysWithValues: keys.map { k in (k, (0..<6).map { track($0, key: k) }) })
    }

    func testTopThreeCurrentAndNextOnly() {
        let keys = ["show:a", "show:b", "show:c", "show:d"]
        let rows = keys.enumerated().map { row($1, index: 1, updatedAt: Int64(100 - $0)) }
        let wanted = makeCache().desiredEntries(progress: rows, metadata: meta(keys), quality: .lossless)
        XCTAssertEqual(wanted.count, 6)
        XCTAssertEqual(Set(wanted.map(\.queueKey)), ["show:a", "show:b", "show:c"])
        XCTAssertEqual(Set(wanted.filter { $0.queueKey == "show:a" }.map(\.trackIndex)), [1, 2])
    }

    func testLastTrackHasNoNext() {
        let wanted = makeCache().desiredEntries(
            progress: [row("show:a", index: 5, updatedAt: 1)], metadata: meta(["show:a"]), quality: .lossless)
        XCTAssertEqual(wanted.map(\.trackIndex), [5])
    }

    /// The saved index counts the filler-filtered queue, the metadata doesn't (#1169).
    func testSkipFillerResolvesCurrentByTitleAndTakesNextNonFiller() {
        let titles = ["Intro", "Tweezer", "Crowd Noise", "Ghost", "YEM"]
        let tracks = titles.enumerated().map { n, title in
            PlayableTrack(id: "t\(n)", title: title, position: n, durationMs: 1000, url: "https://x.test/\(n).mp3")
        }
        var saved = row("show:a", index: 1, updatedAt: 1)
        saved.trackTitle = "Ghost"
        let wanted = makeCache().desiredEntries(
            progress: [saved], metadata: ["show:a": tracks], quality: .compressed, skipFiller: true)
        XCTAssertEqual(wanted.map { tracks[$0.trackIndex].title }, ["Ghost", "YEM"])
    }

    func testFinishedDismissedAndTombstonedAreSkipped() {
        var dismissed = row("show:b", updatedAt: 2); dismissed.dismissed = true
        var gone = row("show:c", updatedAt: 3); gone.deletedAt = 9
        let wanted = makeCache().desiredEntries(
            progress: [row("show:a", updatedAt: 1, finished: true), dismissed, gone],
            metadata: meta(["show:a", "show:b", "show:c"]), quality: .lossless)
        XCTAssertTrue(wanted.isEmpty)
    }

    func testQualityChoice() {
        let rows = [row("show:a", updatedAt: 1)]
        let flac = makeCache().desiredEntries(progress: rows, metadata: meta(["show:a"]), quality: .lossless)
        XCTAssertTrue(flac.allSatisfy { $0.url.absoluteString.hasSuffix(".flac") })
        let mp3 = makeCache().desiredEntries(progress: rows, metadata: meta(["show:a"]), quality: .compressed)
        XCTAssertTrue(mp3.allSatisfy { $0.url.absoluteString.hasSuffix(".mp3") })
        let noFlac = ["show:a": (0..<3).map { track($0, flac: false, key: "show:a") }]
        let fallback = makeCache().desiredEntries(progress: rows, metadata: noFlac, quality: .lossless)
        XCTAssertTrue(fallback.allSatisfy { $0.url.absoluteString.hasSuffix(".mp3") })
    }

    func testPrefetchThenLocalURLAndNoRedownload() async {
        let cache = makeCache(); let dl = FakeDownloader()
        let wanted = cache.desiredEntries(progress: [row("show:a", updatedAt: 1)], metadata: meta(["show:a"]), quality: .lossless)
        await cache.prefetch(wanted, downloader: dl)
        XCTAssertEqual(dl.downloaded.count, 2)
        let local = cache.localURL(for: wanted[0].url)
        XCTAssertNotNil(local)
        XCTAssertEqual(try? String(contentsOf: local!, encoding: .utf8), "audio:\(wanted[0].url.absoluteString)")
        await cache.prefetch(wanted, downloader: dl)
        XCTAssertEqual(dl.downloaded.count, 2, "complete entries trigger no download")
    }

    func testSyncPulledRowProducesPrefetchEntries() async {
        let cache = makeCache(); let dl = FakeDownloader()
        let pulled = row("show:pulled", index: 2, updatedAt: 500)
        let wanted = cache.desiredEntries(progress: [pulled], metadata: meta(["show:pulled"]), quality: .compressed)
        await cache.prefetch(wanted, downloader: dl)
        XCTAssertEqual(dl.downloaded.map(\.absoluteString), ["https://x.test/show:pulled/2.mp3", "https://x.test/show:pulled/3.mp3"])
    }

    func testLocalURLNilForMissingOrIncomplete() async {
        let cache = makeCache(); let dl = FakeDownloader()
        let url = URL(string: "https://x.test/show:a/0.flac")!
        XCTAssertNil(cache.localURL(for: url))
        dl.failing = [url]
        let wanted = cache.desiredEntries(progress: [row("show:a", updatedAt: 1)], metadata: meta(["show:a"]), quality: .lossless)
        await cache.prefetch(wanted, downloader: dl)
        XCTAssertNil(cache.localURL(for: url), "failed download is a miss")
        // A complete entry whose file vanished (OS cleared Caches) is also a miss.
        let ok = wanted[1].url
        XCTAssertNotNil(cache.localURL(for: ok))
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        where f.pathExtension != "json" { try? FileManager.default.removeItem(at: f) }
        XCTAssertNil(cache.localURL(for: ok))
    }

    private func cachedFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasSuffix(".json") }
    }

    func testPurgeAfterFourteenDaysEvenWhileInProgress() async {
        let cache = makeCache(); let dl = FakeDownloader()
        let rows = [row("show:a", updatedAt: 1)]
        let wanted = cache.desiredEntries(progress: rows, metadata: meta(["show:a"]), quality: .lossless)
        await cache.prefetch(wanted, downloader: dl)
        clock.ms += 13 * 86_400_000
        cache.purge(keeping: wanted)
        XCTAssertEqual(cachedFiles().count, 2)
        clock.ms += 2 * 86_400_000
        cache.purge(keeping: wanted)
        XCTAssertTrue(cachedFiles().isEmpty)
        XCTAssertNil(cache.localURL(for: wanted[0].url))
    }

    func testPurgeOnFinishDropOutAndTrackAdvance() async {
        let cache = makeCache(); let dl = FakeDownloader()
        let keys = ["show:a", "show:b", "show:c"]
        var rows = keys.enumerated().map { row($1, updatedAt: Int64(10 - $0)) }
        await cache.prefetch(cache.desiredEntries(progress: rows, metadata: meta(keys), quality: .lossless), downloader: dl)
        XCTAssertEqual(cachedFiles().count, 6)
        // a finishes; newer d and e push c out of the top 3; b advances to track 1 (0 no longer current/next).
        rows[0].finished = true
        rows[1] = row("show:b", index: 1, updatedAt: 20)
        rows.append(row("show:d", updatedAt: 15))
        rows.append(row("show:e", updatedAt: 16))
        let now = cache.desiredEntries(progress: rows, metadata: meta(keys + ["show:d", "show:e"]), quality: .lossless)
        cache.purge(keeping: now)
        let remaining = cachedFiles().count
        XCTAssertEqual(remaining, 1, "only b track 1 (cached earlier, still current) survives; a finished, c dropped out, b track 0 passed")
        XCTAssertNotNil(cache.localURL(for: URL(string: "https://x.test/show:b/1.flac")!))
        XCTAssertNil(cache.localURL(for: URL(string: "https://x.test/show:b/0.flac")!))
    }
}
