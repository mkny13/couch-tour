import XCTest
@testable import CouchTourKit

/// Records calls in order so a test can assert which one came first.
private actor CallLog {
    private(set) var calls: [String] = []
    func add(_ c: String) { calls.append(c) }
}

private struct Offline: Error {}

final class StartupRestoreTests: XCTestCase {
    private var dir: URL!
    private var store: ProgressStore!
    private var cache: ResumeCache!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("startup-restore-\(UUID().uuidString)")
        store = try ProgressStore.inMemory()
        cache = ResumeCache(directory: dir)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func detail(_ date: String, titles: [String] = ["Wilson", "Tweezer", "Fluffhead"]) -> ShowDetail {
        let summary = ShowSummary(artist: ArtistRef(backend: .phishin, id: "phish", name: "Phish"), date: date)
        let tracks = titles.enumerated().map {
            PlayableTrack(id: "\($0.offset)", title: $0.element, position: $0.offset + 1, url: "https://example.com/\($0.offset).mp3")
        }
        return ShowDetail(summary: summary, tracks: tracks)
    }

    private func save(_ date: String, index: Int, title: String, position: Int64, updatedAt: Int64 = 100) throws {
        try store.put(PlaybackProgress(queueKey: "show:\(date)", title: date, subtitle: "", trackIndex: index,
                                       positionMs: position, trackTitle: title, updatedAt: updatedAt))
    }

    func testCacheHitNeedsNoNetwork() async throws {
        try save("1997-11-17", index: 1, title: "Tweezer", position: 42_000)
        cache.put(detail("1997-11-17"), queueKey: "show:1997-11-17", inProgress: try store.inProgress())
        let log = CallLog()
        let result = await startupRestore(store: store, cache: cache, fetcher: { _ in
            await log.add("fetch")
            throw Offline()
        }, onPlaceholder: { _ in await log.add("placeholder") })
        guard case .cached(let d, let idx, let pos) = result else { return XCTFail("expected .cached, got \(result)") }
        XCTAssertEqual(d.summary.date, "1997-11-17")
        XCTAssertEqual(idx, 1)
        XCTAssertEqual(pos, 42_000)
        let calls = await log.calls
        XCTAssertEqual(calls, [], "a cache hit must not publish a placeholder or touch the network")
    }

    func testCacheMissPublishesPlaceholderThenFetchesFirst() async throws {
        try save("1997-11-17", index: 2, title: "Fluffhead", position: 9_000)
        let log = CallLog()
        let gate = StartupGate()
        // Sync / discovery wait on the gate, exactly like the app's startup loads.
        let others = Task {
            await gate.wait()
            await log.add("sync")
            await log.add("discovery")
        }
        await runStartup(gate: gate) {
            let result = await startupRestore(store: self.store, cache: self.cache, fetcher: { _ in
                await log.add("fetch")
                return self.detail("1997-11-17")
            }, onPlaceholder: { _ in await log.add("placeholder") })
            guard case .fetched(_, let idx, let pos) = result else { return XCTFail("expected .fetched, got \(result)") }
            XCTAssertEqual(idx, 2)
            XCTAssertEqual(pos, 9_000)
        }
        await others.value
        let calls = await log.calls
        XCTAssertEqual(calls, ["placeholder", "fetch", "sync", "discovery"])
        XCTAssertNotNil(cache.load(queueKey: "show:1997-11-17"), "a successful fetch fills the cache")
    }

    func testMissWithFailingFetchStaysAPlaceholder() async throws {
        try save("1997-11-17", index: 1, title: "Tweezer", position: 5)
        let result = await startupRestore(store: store, cache: cache, fetcher: { _ in throw Offline() }, onPlaceholder: { _ in })
        guard case .placeholder(let p) = result else { return XCTFail("expected .placeholder, got \(result)") }
        XCTAssertEqual(p.queueKey, "show:1997-11-17")
    }

    func testNothingInProgress() async {
        let result = await startupRestore(store: store, cache: cache, fetcher: { _ in throw Offline() }, onPlaceholder: { _ in })
        XCTAssertEqual(result, .nothing)
    }

    func testPicksMostRecentInProgressRow() async throws {
        try save("1997-11-17", index: 0, title: "Wilson", position: 1, updatedAt: 100)
        try save("1998-04-03", index: 0, title: "Wilson", position: 1, updatedAt: 200)
        cache.put(detail("1998-04-03"), queueKey: "show:1998-04-03", inProgress: try store.inProgress())
        let result = await startupRestore(store: store, cache: cache, fetcher: { _ in throw Offline() }, onPlaceholder: { _ in })
        guard case .cached(let d, _, _) = result else { return XCTFail("expected .cached") }
        XCTAssertEqual(d.summary.date, "1998-04-03")
    }

    func testGateOpensEvenWhenTheRestoreThrows() async {
        let gate = StartupGate()
        let released = Task { await gate.wait(); return true }
        await runStartup(gate: gate) { throw Offline() }
        let ok = await released.value
        XCTAssertTrue(ok)
        await gate.wait() // already open: returns immediately
    }

    func testRevalidateRefreshesTheCacheFileOnly() async throws {
        try save("1997-11-17", index: 1, title: "Tweezer", position: 5)
        cache.put(detail("1997-11-17"), queueKey: "show:1997-11-17", inProgress: try store.inProgress())
        let fresher = detail("1997-11-17", titles: ["Wilson", "Tweezer", "Fluffhead", "Bonus"])
        let row = try XCTUnwrap(try store.get(key: "show:1997-11-17"))
        await revalidateResumeCache(row, store: store, cache: cache, fetcher: { _ in fresher })
        XCTAssertEqual(cache.load(queueKey: "show:1997-11-17")?.tracks.count, 4)
        // A failed refresh keeps the old entry.
        await revalidateResumeCache(row, store: store, cache: cache, fetcher: { _ in throw Offline() })
        XCTAssertEqual(cache.load(queueKey: "show:1997-11-17")?.tracks.count, 4)
    }

    func testResumeStartIndexMatchesTitleThenClamps() {
        let p = PlaybackProgress(queueKey: "show:x", title: "", subtitle: "", trackIndex: 5, positionMs: 0,
                                 trackTitle: "Tweezer", updatedAt: 1)
        XCTAssertEqual(resumeStartIndex(for: p, titles: ["A", "Tweezer", "B"]), 1)
        XCTAssertEqual(resumeStartIndex(for: p, titles: ["A", "B"]), 1)
        XCTAssertEqual(resumeStartIndex(for: p, titles: []), 0)
    }

    func testSkipsYtlistInProgressRow() async throws {
        try store.put(PlaybackProgress(
            queueKey: ytlistQueueKey("PLabc123"),
            title: "YouTube Playlist",
            subtitle: "YouTube",
            trackIndex: 0,
            positionMs: 10_000,
            trackTitle: "Track 1",
            updatedAt: 5_000
        ))
        let result = await startupRestore(
            store: store,
            cache: cache,
            fetcher: { _ in
                XCTFail("should not fetch ytlist")
                throw Offline()
            },
            onPlaceholder: { _ in
                XCTFail("should not publish placeholder for ytlist")
            }
        )
        XCTAssertEqual(result, .nothing)
    }
}
