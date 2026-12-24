import XCTest
@testable import CouchTourKit

final class ListenBrainzTrackerTests: XCTestCase {
    private func makeInfo(
        id: String = "t1",
        artistName: String = "Phish",
        trackName: String = "Tweezer",
        showDate: String? = "1997-11-22",
        venue: String? = "Hampton Coliseum",
        source: String = "phish.in",
        durationMs: Int64? = 300_000,
        trackNumber: Int? = 3,
        musicServiceName: String? = "phish.in",
        clientVersion: String = "1.2.3"
    ) -> ListenTrackInfo {
        ListenTrackInfo(
            id: id,
            artistName: artistName,
            trackName: trackName,
            showDate: showDate,
            venue: venue,
            source: source,
            durationMs: durationMs,
            trackNumber: trackNumber,
            musicServiceName: musicServiceName,
            clientVersion: clientVersion
        )
    }

    private func play(tracker: ListenTracker, start: Date, seconds: Int) -> [PendingListen] {
        (0...seconds).compactMap { offset in
            tracker.tick(isPlaying: true, now: start.addingTimeInterval(TimeInterval(offset)))
        }
    }

    func test29SecondsDoesNotCount() {
        let start = Date(timeIntervalSince1970: 100)
        let tracker = ListenTracker(clock: { start })
        tracker.trackStarted(makeInfo(), startedAt: start)

        let emitted = play(tracker: tracker, start: start, seconds: 29)
        XCTAssertTrue(emitted.isEmpty)
    }

    func test30SecondsCountsOnce() {
        let start = Date(timeIntervalSince1970: 100)
        let tracker = ListenTracker(clock: { start })
        tracker.trackStarted(makeInfo(), startedAt: start)

        let emitted = play(tracker: tracker, start: start, seconds: 90)
        XCTAssertEqual(1, emitted.count)
        XCTAssertEqual("t1|100", emitted[0].id)
        XCTAssertEqual("1997-11-22 Hampton Coliseum", emitted[0].releaseName)
    }

    func testSeekWithoutPlayTimeDoesNotCount() {
        let start = Date(timeIntervalSince1970: 100)
        let tracker = ListenTracker(clock: { start })
        tracker.trackStarted(makeInfo(), startedAt: start)

        // Playhead seeks don't advance the wall-clock ticks; only 3 seconds of actual playback occur.
        XCTAssertNil(tracker.tick(isPlaying: true, now: start))
        XCTAssertNil(tracker.tick(isPlaying: true, now: start.addingTimeInterval(1)))
        XCTAssertNil(tracker.tick(isPlaying: true, now: start.addingTimeInterval(2)))
        XCTAssertNil(tracker.tick(isPlaying: true, now: start.addingTimeInterval(3)))
    }

    func testPauseDoesNotAccumulate() {
        let start = Date(timeIntervalSince1970: 100)
        let tracker = ListenTracker(clock: { start })
        tracker.trackStarted(makeInfo(), startedAt: start)

        XCTAssertTrue(play(tracker: tracker, start: start, seconds: 20).isEmpty)
        XCTAssertNil(tracker.tick(isPlaying: false, now: start.addingTimeInterval(21)))
        XCTAssertNil(tracker.tick(isPlaying: false, now: start.addingTimeInterval(200)))
        // Resume tick establishes a new baseline without crediting the paused gap.
        XCTAssertNil(tracker.tick(isPlaying: true, now: start.addingTimeInterval(201)))
        XCTAssertNil(tracker.tick(isPlaying: true, now: start.addingTimeInterval(205))) // 20 + 4 s
        XCTAssertNotNil(tracker.tick(isPlaying: true, now: start.addingTimeInterval(212))) // 20 + 11 s = 31 s
    }

    func testShortTrackUnder30SecondsNeverCounts() {
        let start = Date(timeIntervalSince1970: 100)
        let tracker = ListenTracker(clock: { start })
        tracker.trackStarted(makeInfo(durationMs: 20_000), startedAt: start)

        let emitted = play(tracker: tracker, start: start, seconds: 60)
        XCTAssertTrue(emitted.isEmpty)
    }

    func testRepeatPlayCountsAgain() {
        let start1 = Date(timeIntervalSince1970: 100)
        let start2 = Date(timeIntervalSince1970: 500)
        let tracker = ListenTracker()

        tracker.trackStarted(makeInfo(), startedAt: start1)
        XCTAssertEqual(1, play(tracker: tracker, start: start1, seconds: 40).count)

        tracker.trackEnded()
        tracker.trackStarted(makeInfo(), startedAt: start2)
        let again = play(tracker: tracker, start: start2, seconds: 40)
        XCTAssertEqual(1, again.count)
        XCTAssertEqual("t1|500", again[0].id)
    }

    func testResumeOfSamePlayDoesNotDoubleCount() {
        let start = Date(timeIntervalSince1970: 100)
        let tracker = ListenTracker()
        tracker.trackStarted(makeInfo(), startedAt: start)

        XCTAssertEqual(1, play(tracker: tracker, start: start, seconds: 35).count)
        // Pause and resume (or cast handoff) of the same play must not emit again.
        XCTAssertNil(tracker.tick(isPlaying: false, now: start.addingTimeInterval(36)))
        XCTAssertNil(tracker.tick(isPlaying: true, now: start.addingTimeInterval(50)))
        XCTAssertNil(tracker.tick(isPlaying: true, now: start.addingTimeInterval(90)))
    }
}

final class ListenBrainzPayloadTests: XCTestCase {
    func testPayloadGoldenWithVenue() throws {
        let listen = PendingListen(
            id: "t1|100",
            listenedAt: 100,
            artistName: "Phish",
            trackName: "Tweezer",
            releaseName: "1997-11-22 Hampton Coliseum",
            source: "phish.in",
            showDate: "1997-11-22",
            durationMs: 300_000,
            trackNumber: 3,
            musicServiceName: "phish.in",
            clientVersion: "1.2.3"
        )
        let payload = ListenBrainzPayload(listenType: .single, listens: [listen])
        let data = try JSONEncoder().encode(payload)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual("single", json["listen_type"] as? String)
        let items = try XCTUnwrap(json["payload"] as? [[String: Any]])
        XCTAssertEqual(1, items.count)
        XCTAssertEqual(100, items[0]["listened_at"] as? Int)

        let meta = try XCTUnwrap(items[0]["track_metadata"] as? [String: Any])
        XCTAssertEqual("Phish", meta["artist_name"] as? String)
        XCTAssertEqual("Tweezer", meta["track_name"] as? String)
        XCTAssertEqual("1997-11-22 Hampton Coliseum", meta["release_name"] as? String)

        let info = try XCTUnwrap(meta["additional_info"] as? [String: Any])
        XCTAssertEqual("Couch Tour", info["submission_client"] as? String)
        XCTAssertEqual("1.2.3", info["submission_client_version"] as? String)
        XCTAssertEqual("phish.in", info["music_service_name"] as? String)
        XCTAssertEqual("phish.in", info["source"] as? String)
        XCTAssertEqual("1997-11-22", info["show_date"] as? String)
        XCTAssertEqual(300_000, info["duration_ms"] as? Int)
        XCTAssertEqual(3, info["tracknumber"] as? Int)
    }

    func testReleaseNameFallsBackToShowDateWithoutVenue() {
        let start = Date(timeIntervalSince1970: 100)
        let tracker = ListenTracker()
        tracker.trackStarted(
            ListenTrackInfo(
                id: "t1",
                artistName: "Phish",
                trackName: "Tweezer",
                showDate: "1997-11-22",
                venue: nil,
                source: "phish.in",
                durationMs: 300_000,
                trackNumber: 3,
                musicServiceName: "phish.in",
                clientVersion: "1.2.3"
            ),
            startedAt: start
        )
        let emitted = (0...31).compactMap {
            tracker.tick(isPlaying: true, now: start.addingTimeInterval(TimeInterval($0)))
        }
        XCTAssertEqual("1997-11-22", emitted.first?.releaseName)
    }

    func testPayloadPreservesNonPhishArtist() throws {
        let listen = PendingListen(
            id: "gd1|200",
            listenedAt: 200,
            artistName: "Grateful Dead",
            trackName: "Dark Star",
            releaseName: "1972-08-27 Old Renaissance Faire Grounds",
            source: "Relisten",
            showDate: "1972-08-27",
            durationMs: 1_200_000,
            trackNumber: 5,
            musicServiceName: "Relisten",
            clientVersion: "1.2.3"
        )
        let payload = ListenBrainzPayload(listenType: .single, listens: [listen])
        let data = try JSONEncoder().encode(payload)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let items = try XCTUnwrap(json["payload"] as? [[String: Any]])
        let meta = try XCTUnwrap(items[0]["track_metadata"] as? [String: Any])
        XCTAssertEqual("Grateful Dead", meta["artist_name"] as? String)
        let info = try XCTUnwrap(meta["additional_info"] as? [String: Any])
        XCTAssertEqual("Relisten", info["source"] as? String)
    }
}

final class ListenQueueTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ListenQueueTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    private func makeListen(id: String = "t1|100", at: Int64 = 100) -> PendingListen {
        PendingListen(
            id: id,
            listenedAt: at,
            artistName: "Phish",
            trackName: "Tweezer",
            releaseName: "1997-11-22 Hampton Coliseum",
            source: "phish.in",
            showDate: "1997-11-22",
            durationMs: 300_000,
            trackNumber: 3,
            musicServiceName: "phish.in",
            clientVersion: "1.2.3"
        )
    }

    private func queueURL() -> URL {
        tempDir.appendingPathComponent("listen_queue.json")
    }

    func testEnqueueTwiceProducesOneEntry() {
        let queue = ListenQueue(fileURL: queueURL())
        XCTAssertTrue(queue.enqueue(makeListen()))
        XCTAssertFalse(queue.enqueue(makeListen()))
        XCTAssertEqual(1, queue.count)
    }

    func testQueuePersistsAcrossReopen() {
        let url = queueURL()
        let first = ListenQueue(fileURL: url)
        XCTAssertTrue(first.enqueue(makeListen(id: "a|1", at: 1)))
        XCTAssertTrue(first.enqueue(makeListen(id: "b|2", at: 2)))

        let reopened = ListenQueue(fileURL: url)
        XCTAssertEqual(["a|1", "b|2"], reopened.peekBatch(max: 10).map(\.id))
        XCTAssertFalse(reopened.enqueue(makeListen(id: "a|1", at: 1)))
    }

    func testQueueCapsAtCapDroppingOldest() {
        let cap = 5
        let queue = ListenQueue(fileURL: queueURL(), cap: cap)
        for i in 0..<(cap + 3) {
            XCTAssertTrue(queue.enqueue(makeListen(id: "x|\(i)", at: Int64(i))))
        }
        XCTAssertEqual(cap, queue.count)
        XCTAssertEqual("x|3", queue.peekBatch(max: 1).first?.id)
    }

    func testDefaultQueueCapIs5000() {
        XCTAssertEqual(5_000, ListenBrainzConstants.queueCap)
    }
}

final class ListenBrainzClientAndDrainTests: XCTestCase {
    private var server: MockServer!
    private var client: ListenBrainzClient!
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        server = MockServer()
        server.start()
        client = ListenBrainzClient(baseURL: URL(string: "https://mock.listenbrainz")!)
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ListenBrainzClientTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        server.shutdown()
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    private func makeListen(id: String = "t1|100", at: Int64 = 100) -> PendingListen {
        PendingListen(
            id: id,
            listenedAt: at,
            artistName: "Phish",
            trackName: "Tweezer",
            releaseName: "1997-11-22 Hampton Coliseum",
            source: "phish.in",
            showDate: "1997-11-22",
            durationMs: 300_000,
            trackNumber: 3,
            musicServiceName: "phish.in",
            clientVersion: "1.2.3"
        )
    }

    private func makeQueue() -> ListenQueue {
        ListenQueue(fileURL: tempDir.appendingPathComponent("q.json"))
    }

    func test200RemovesEntryAndSendsAuthorizationHeader() async throws {
        let queue = makeQueue()
        queue.enqueue(makeListen())
        server.enqueue(#"{"status":"ok"}"#, code: 200)

        let outcome = await drainOnce(queue: queue, client: client, token: "test-token-abc")
        XCTAssertEqual(1, outcome.submitted)
        XCTAssertFalse(outcome.tokenInvalid)
        XCTAssertEqual(0, outcome.nextDelaySeconds)
        XCTAssertEqual(0, queue.count)

        let req = try XCTUnwrap(server.takeRequest())
        XCTAssertEqual(["1", "submit-listens"], req.pathSegments)
        XCTAssertEqual("Token test-token-abc", req.value(forHTTPHeaderField: "Authorization"))
        let bodyData = try XCTUnwrap(req.bodyString?.data(using: .utf8))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual("single", json["listen_type"] as? String)
    }

    func testMultipleEntriesGoAsOneImportBatch() async throws {
        let queue = makeQueue()
        queue.enqueue(makeListen(id: "a|1", at: 1))
        queue.enqueue(makeListen(id: "b|2", at: 2))
        server.enqueue(#"{"status":"ok"}"#, code: 200)

        let outcome = await drainOnce(queue: queue, client: client, token: "test-token-abc")
        XCTAssertEqual(2, outcome.submitted)
        XCTAssertEqual(0, queue.count)

        let req = try XCTUnwrap(server.takeRequest())
        let bodyData = try XCTUnwrap(req.bodyString?.data(using: .utf8))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual("import", json["listen_type"] as? String)
        XCTAssertEqual(2, (json["payload"] as? [[String: Any]])?.count)
    }

    func test503KeepsEntryAndBackoffDoublesTo1HourCap() async {
        let queue = makeQueue()
        queue.enqueue(makeListen())
        var delay: TimeInterval = 0
        var seen: [TimeInterval] = []
        for _ in 0..<9 {
            server.enqueue("", code: 503)
            delay = await drainOnce(queue: queue, client: client, token: "test-token-abc", previousBackoff: delay).nextDelaySeconds
            seen.append(delay)
        }
        XCTAssertEqual([30, 60, 120, 240, 480, 960, 1920, 3600, 3600], seen)
        XCTAssertEqual(1, queue.count)
    }

    func testNetworkErrorKeepsEntryAndBacksOff() async {
        let queue = makeQueue()
        queue.enqueue(makeListen())
        // No response enqueued -> MockServer fails with URLError(.unknown).
        let outcome = await drainOnce(queue: queue, client: client, token: "test-token-abc")
        XCTAssertEqual(30, outcome.nextDelaySeconds)
        XCTAssertEqual(1, queue.count)
    }

    func test429HonoursRetryAfter() async {
        let queue = makeQueue()
        queue.enqueue(makeListen())
        server.enqueue("", code: 429, headers: ["Retry-After": "120"])

        let outcome = await drainOnce(queue: queue, client: client, token: "test-token-abc")
        XCTAssertEqual(120, outcome.nextDelaySeconds)
        XCTAssertEqual(1, queue.count)
    }

    func test401ReportsUnauthorizedAndKeepsEntries() async {
        let queue = makeQueue()
        queue.enqueue(makeListen())
        server.enqueue("", code: 401)

        let outcome = await drainOnce(queue: queue, client: client, token: "test-token-abc")
        XCTAssertTrue(outcome.tokenInvalid)
        XCTAssertEqual(1, queue.count)
    }

    func test400DropsEntryAndLogsDiagnosticsWithoutToken() async throws {
        let queue = makeQueue()
        queue.enqueue(makeListen())
        server.enqueue("", code: 400)
        let logDir = tempDir.appendingPathComponent("diag", isDirectory: true)
        let diagnostics = DiagnosticsLog(directory: logDir)

        let outcome = await drainOnce(
            queue: queue,
            client: client,
            token: "test-token-abc",
            diagnostics: diagnostics
        )
        diagnostics.flush()

        XCTAssertEqual(0, queue.count)
        XCTAssertEqual(0, outcome.nextDelaySeconds)

        let logFile = logDir.appendingPathComponent("diagnostics.log")
        let logText = try String(contentsOf: logFile, encoding: .utf8)
        XCTAssertTrue(logText.contains("listenbrainz.rejected"))
        XCTAssertFalse(logText.contains("test-token-abc"))
    }

    func testBadEntryInImportBatchOnlyDropsItself() async {
        let queue = makeQueue()
        queue.enqueue(makeListen(id: "a|1", at: 1))
        queue.enqueue(makeListen(id: "b|2", at: 2))
        server.enqueue("", code: 400) // whole batch
        server.enqueue("", code: 200) // a|1
        server.enqueue("", code: 400) // b|2

        let outcome = await drainOnce(queue: queue, client: client, token: "test-token-abc")
        XCTAssertEqual(1, outcome.submitted)
        XCTAssertEqual(0, queue.count)
    }

    func testValidateTokenValid() async throws {
        server.enqueue(#"{"code":200,"message":"Token valid.","valid":true,"user_name":"mike"}"#)
        let result = await client.validateToken(token: "test-token-abc")
        XCTAssertEqual(.valid(userName: "mike"), result)

        let req = try XCTUnwrap(server.takeRequest())
        XCTAssertEqual(["1", "validate-token"], req.pathSegments)
        XCTAssertEqual("Token test-token-abc", req.value(forHTTPHeaderField: "Authorization"))
    }

    func testValidateTokenInvalid() async {
        server.enqueue(#"{"code":200,"message":"Token invalid.","valid":false}"#)
        let invalidResult = await client.validateToken(token: "bad-token")
        XCTAssertEqual(.invalid, invalidResult)

        server.enqueue(#"{"code":401,"error":"Invalid authorization token."}"#, code: 401)
        let unauthorizedResult = await client.validateToken(token: "bad-token")
        XCTAssertEqual(.invalid, unauthorizedResult)
    }
}

final class ListenBrainzTokenStoreTests: XCTestCase {
    func testRoundTripOnInMemoryKeychain() {
        let keychain = InMemoryKeychain()
        let store = ListenBrainzTokenStore(keychain: keychain)
        XCTAssertNil(store.token)

        store.token = "test-token-abc"
        XCTAssertEqual("test-token-abc", store.token)
        XCTAssertEqual("test-token-abc", keychain.get(forKey: "listenbrainz.token"))

        store.clear()
        XCTAssertNil(store.token)
        XCTAssertNil(keychain.get(forKey: "listenbrainz.token"))
    }
}

@MainActor
final class ListenBrainzServiceTests: XCTestCase {
    private var server: MockServer!
    private var client: ListenBrainzClient!
    private var tempDir: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        server = MockServer()
        server.start()
        client = ListenBrainzClient(baseURL: URL(string: "https://mock.listenbrainz")!)
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ListenBrainzServiceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        suiteName = "ListenBrainzServiceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        server.shutdown()
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    private func makeService(
        keychain: InMemoryKeychain = InMemoryKeychain(),
        queueFileName: String = "queue.json",
        diagnostics: DiagnosticsLog? = nil,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { _ in await Task.yield() }
    ) -> ListenBrainzService {
        ListenBrainzService(
            tokenStore: ListenBrainzTokenStore(keychain: keychain),
            queue: ListenQueue(fileURL: tempDir.appendingPathComponent(queueFileName)),
            client: client,
            defaults: defaults,
            diagnostics: diagnostics,
            sleep: sleep,
            startReachabilityMonitor: false
        )
    }

    private func makeTrack(id: String = "phishin:1997-11-22:t1") -> ListenTrackInfo {
        ListenTrackInfo(
            id: id,
            artistName: "Phish",
            trackName: "Tweezer",
            showDate: "1997-11-22",
            venue: "Hampton Coliseum",
            source: "phish.in",
            durationMs: 300_000,
            trackNumber: 3,
            musicServiceName: "phish.in",
            clientVersion: "0.61-beta"
        )
    }

    private func simulatePlay(service: ListenBrainzService, start: Date, seconds: Int) {
        service.trackStarted(makeTrack(), startedAt: start)
        for offset in 0...seconds {
            service.tick(isPlaying: true, now: start.addingTimeInterval(TimeInterval(offset)))
        }
    }

    private func waitUntil(timeoutSeconds: TimeInterval = 2.0, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition() {
            if Date() > deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testDisabledByDefaultAndSendsNothingWhenDisabled() async throws {
        let keychain = InMemoryKeychain()
        keychain.set("secret-lb-token", forKey: "listenbrainz.token")
        let service = makeService(keychain: keychain)
        XCTAssertFalse(service.isEnabled)

        server.enqueue(#"{"status":"ok"}"#, code: 200)
        simulatePlay(service: service, start: Date(timeIntervalSince1970: 100), seconds: 35)
        try await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(0, service.pendingCount)
        XCTAssertNil(server.takeRequest())
    }

    func test35SecondPlayEnqueuesAndDrainsOneListen() async throws {
        let keychain = InMemoryKeychain()
        keychain.set("secret-lb-token", forKey: "listenbrainz.token")
        let service = makeService(keychain: keychain)
        service.isEnabled = true

        server.enqueue(#"{"status":"ok"}"#, code: 200)
        simulatePlay(service: service, start: Date(timeIntervalSince1970: 100), seconds: 35)

        try await waitUntil { self.server.requestCount == 1 && service.pendingCount == 0 }
        let req = try XCTUnwrap(server.takeRequest())
        XCTAssertEqual(["1", "submit-listens"], req.pathSegments)
        XCTAssertEqual("Token secret-lb-token", req.value(forHTTPHeaderField: "Authorization"))
    }

    func test503Then200IsRetriedAndDelivered() async throws {
        let keychain = InMemoryKeychain()
        keychain.set("secret-lb-token", forKey: "listenbrainz.token")
        let recordedSleeps = SleepRecorder()
        let service = makeService(keychain: keychain) { delay in
            await recordedSleeps.record(delay)
        }
        service.isEnabled = true

        server.enqueue("", code: 503)
        server.enqueue(#"{"status":"ok"}"#, code: 200)
        simulatePlay(service: service, start: Date(timeIntervalSince1970: 100), seconds: 35)

        try await waitUntil { self.server.requestCount == 2 && service.pendingCount == 0 }
        let sleeps = await recordedSleeps.values
        XCTAssertEqual([ListenBrainzConstants.backoffBaseSeconds], sleeps)
    }

    func testQueueWrittenBeforeRestartIsDeliveredOnce() async throws {
        let keychain = InMemoryKeychain()
        keychain.set("secret-lb-token", forKey: "listenbrainz.token")

        // First instance enqueues while offline/failing, then "restarts" (deallocated).
        var first: ListenBrainzService? = makeService(
            keychain: keychain,
            queueFileName: "restart-queue.json",
            sleep: { _ in try await Task.sleep(nanoseconds: 10_000_000_000) }
        )
        first?.isEnabled = true
        // No response enqueued -> first attempt fails and keeps entry on disk.
        simulatePlay(service: first!, start: Date(timeIntervalSince1970: 200), seconds: 35)
        try await waitUntil { first?.pendingCount == 1 && self.server.requestCount == 1 }
        _ = server.takeRequest()
        first = nil

        // New service instance on the same queue file and keychain.
        server.enqueue(#"{"status":"ok"}"#, code: 200)
        let restarted = makeService(keychain: keychain, queueFileName: "restart-queue.json")
        XCTAssertTrue(restarted.isEnabled)
        XCTAssertEqual(1, restarted.pendingCount)
        restarted.start()

        try await waitUntil { restarted.pendingCount == 0 }
        // 1 failed request from `first` + 1 delivered request from `restarted`.
        XCTAssertEqual(2, server.requestCount)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(2, server.requestCount)
    }

    func testDiagnosticsLogNeverContainsToken() async throws {
        let secret = "lb-super-secret-token-999"
        let keychain = InMemoryKeychain()
        keychain.set(secret, forKey: "listenbrainz.token")
        let logDir = tempDir.appendingPathComponent("diag", isDirectory: true)
        let diagnostics = DiagnosticsLog(directory: logDir)
        let service = makeService(keychain: keychain, diagnostics: diagnostics)
        service.isEnabled = true

        // 400 triggers a diagnostics.log(.warn, "listenbrainz.rejected", ...) line.
        server.enqueue("", code: 400)
        simulatePlay(service: service, start: Date(timeIntervalSince1970: 300), seconds: 35)

        try await waitUntil { service.pendingCount == 0 && self.server.requestCount == 1 }
        diagnostics.flush()

        let logText = try String(contentsOf: logDir.appendingPathComponent("diagnostics.log"), encoding: .utf8)
        XCTAssertTrue(logText.contains("listenbrainz.rejected"))
        XCTAssertFalse(logText.contains(secret))
    }

    func test401MarksTokenInvalidAndKeepsPendingListen() async throws {
        let keychain = InMemoryKeychain()
        keychain.set("bad-lb-token", forKey: "listenbrainz.token")
        let service = makeService(keychain: keychain)
        service.isEnabled = true

        server.enqueue("", code: 401)
        simulatePlay(service: service, start: Date(timeIntervalSince1970: 400), seconds: 35)

        try await waitUntil { service.tokenInvalid && self.server.requestCount == 1 }
        XCTAssertEqual(1, service.pendingCount)
    }

    // Settings' onAppear re-assigns the stored token, which fires onChange -> setToken.
    // That must not erase a 401's tokenInvalid or resubmit with the known-bad token (#1066).
    func testSetTokenWithSameValuePreservesTokenInvalidAndDoesNotDrain() async throws {
        let keychain = InMemoryKeychain()
        keychain.set("bad-lb-token", forKey: "listenbrainz.token")
        let service = makeService(keychain: keychain)
        service.isEnabled = true

        server.enqueue("", code: 401)
        simulatePlay(service: service, start: Date(timeIntervalSince1970: 400), seconds: 35)
        try await waitUntil { service.tokenInvalid && self.server.requestCount == 1 }

        service.setToken("bad-lb-token")
        service.setToken("  bad-lb-token\n")
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(service.tokenInvalid)
        XCTAssertEqual(1, server.requestCount)
        XCTAssertEqual(1, service.pendingCount)

        server.enqueue(#"{"status":"ok"}"#, code: 200)
        service.setToken("good-lb-token")
        XCTAssertFalse(service.tokenInvalid)
        try await waitUntil { self.server.requestCount == 2 && service.pendingCount == 0 }
    }

    func testReachabilityReconnectDuringBackoffDoesNotClearNewDrainTask() async throws {
        let keychain = InMemoryKeychain()
        keychain.set("secret-lb-token", forKey: "listenbrainz.token")
        let gate = SleepGate()
        let service = makeService(keychain: keychain) { _ in
            try await gate.wait()
        }
        service.isEnabled = true

        // Task A fails with 503 and suspends in backoff sleep.
        server.enqueue("", code: 503)
        simulatePlay(service: service, start: Date(timeIntervalSince1970: 100), seconds: 35)
        try await waitUntil { self.server.requestCount == 1 && gate.count == 1 }

        // Network drops and reconnects: cancels Task A and starts Task B, which also hits 503 and sleeps.
        server.enqueue("", code: 503)
        service.handleReachabilityChange(satisfied: false)
        service.handleReachabilityChange(satisfied: true)
        try await waitUntil { self.server.requestCount == 2 && gate.count == 2 }

        // Task A wakes from sleep and runs its defer; Task B's drainTask handle must stay intact.
        gate.resumeNext(throwing: CancellationError())
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(service.hasActiveDrainTask)

        // Enqueueing another listen while Task B is sleeping must not start a duplicate Task C.
        server.enqueue(#"{"status":"ok"}"#, code: 200)
        simulatePlay(service: service, start: Date(timeIntervalSince1970: 200), seconds: 35)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(2, server.requestCount)

        // Resume Task B: it drains the queue in one batch and clears drainTask on exit.
        gate.resumeNext()
        try await waitUntil { self.server.requestCount == 3 && service.pendingCount == 0 }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(3, server.requestCount)
        XCTAssertFalse(service.hasActiveDrainTask)
    }
}

private actor SleepRecorder {
    var values: [TimeInterval] = []
    func record(_ delay: TimeInterval) { values.append(delay) }
}

private final class SleepGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [CheckedContinuation<Void, Error>] = []

    var count: Int {
        lock.withLock { continuations.count }
    }

    func wait() async throws {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                continuations.append(continuation)
            }
        }
    }

    func resumeNext(throwing error: Error? = nil) {
        let next: CheckedContinuation<Void, Error>? = lock.withLock {
            guard !continuations.isEmpty else { return nil }
            return continuations.removeFirst()
        }
        if let error {
            next?.resume(throwing: error)
        } else {
            next?.resume()
        }
    }
}
