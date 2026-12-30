import XCTest
@testable import CouchTourKit

/// Round-trips `SyncTokenStore` against an in-memory keychain fake, never the real system
/// keychain — see `InMemoryKeychain`. `defaults` is a fresh, uniquely-named suite per test
/// method (cleaned up in tearDown), not `.standard` — this suite is otherwise a real on-disk
/// UserDefaults domain, and every test method in this file would collide on the same one
/// under a fixed name like `#file`.
final class SyncTokenStoreTests: XCTestCase {

    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "SyncTokenStoreTests.\(UUID())"
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func store() -> SyncTokenStore {
        SyncTokenStore(keychain: InMemoryKeychain(), defaults: UserDefaults(suiteName: suiteName)!)
    }

    func testRoundTripsADeviceTokenAndId() {
        let store = store()
        store.deviceToken = "ct_abc"
        store.deviceId = "device-1"
        XCTAssertEqual("ct_abc", store.deviceToken)
        XCTAssertEqual("device-1", store.deviceId)
    }

    func testDefaultsTheCursorsToZero() {
        XCTAssertEqual(0, store().lastSeq)
        XCTAssertEqual(0, store().lastPushWatermark)
        XCTAssertEqual(0, store().lastFavoritesPushWatermark)
        XCTAssertEqual(0, store().lastSyncedAt)
    }

    func testRoundTripsTheCursors() {
        let store = store()
        store.lastSeq = 42
        store.lastPushWatermark = 7
        store.lastFavoritesPushWatermark = 9
        store.lastSyncedAt = 1_700_000_000_000
        XCTAssertEqual(42, store.lastSeq)
        XCTAssertEqual(7, store.lastPushWatermark)
        XCTAssertEqual(9, store.lastFavoritesPushWatermark)
        XCTAssertEqual(1_700_000_000_000, store.lastSyncedAt)
    }

    func testClearWipesEverything() {
        let store = store()
        store.deviceToken = "ct_abc"
        store.deviceId = "device-1"
        store.lastSeq = 42
        store.lastPushWatermark = 7
        store.lastFavoritesPushWatermark = 9
        store.lastSyncedAt = 1_700_000_000_000

        store.clear()

        XCTAssertNil(store.deviceToken)
        XCTAssertNil(store.deviceId)
        XCTAssertNil(store.tokenHost)
        XCTAssertEqual(0, store.lastSeq)
        XCTAssertEqual(0, store.lastPushWatermark)
        XCTAssertEqual(0, store.lastFavoritesPushWatermark)
        XCTAssertEqual(0, store.lastSyncedAt)
    }

    func testRoundTripsTokenHost() {
        let store = store()
        store.tokenHost = "staging.example.com"
        XCTAssertEqual("staging.example.com", store.tokenHost)
    }
}

final class SyncConfigTests: XCTestCase {
    private let defaultBase = URL(string: "https://default.example.com")!

    func testLaunchArgBeatsEnvVarBeatsDefault() {
        let url = SyncConfig.resolveBaseURL(
            defaultBase: defaultBase,
            arguments: ["MyApp", "--sync-base-url=https://arg.example.com"],
            environment: ["COUCHTOUR_SYNC_BASE_URL": "https://env.example.com"]
        )
        XCTAssertEqual(URL(string: "https://arg.example.com"), url)
    }

    func testEnvVarBeatsDefault() {
        let url = SyncConfig.resolveBaseURL(
            defaultBase: defaultBase,
            arguments: ["MyApp"],
            environment: ["COUCHTOUR_SYNC_BASE_URL": "https://env.example.com"]
        )
        XCTAssertEqual(URL(string: "https://env.example.com"), url)
    }

    func testDefaultWhenNeitherPresent() {
        let url = SyncConfig.resolveBaseURL(
            defaultBase: defaultBase,
            arguments: ["MyApp"],
            environment: [:]
        )
        XCTAssertEqual(defaultBase, url)
    }

    func testEmptyLaunchArgFallsBackToDefault() {
        let url = SyncConfig.resolveBaseURL(
            defaultBase: defaultBase,
            arguments: ["MyApp", "--sync-base-url="],
            environment: [:]
        )
        XCTAssertEqual(defaultBase, url)
    }

    func testGarbageLaunchArgFallsBackToDefault() {
        let url = SyncConfig.resolveBaseURL(
            defaultBase: defaultBase,
            arguments: ["MyApp", "--sync-base-url=not a valid url"],
            environment: [:]
        )
        XCTAssertEqual(defaultBase, url)
    }

    func testEmptyEnvVarFallsBackToDefault() {
        let url = SyncConfig.resolveBaseURL(
            defaultBase: defaultBase,
            arguments: ["MyApp"],
            environment: ["COUCHTOUR_SYNC_BASE_URL": "   "]
        )
        XCTAssertEqual(defaultBase, url)
    }

    func testGarbageEnvVarFallsBackToDefault() {
        let url = SyncConfig.resolveBaseURL(
            defaultBase: defaultBase,
            arguments: ["MyApp"],
            environment: ["COUCHTOUR_SYNC_BASE_URL": "ftp://not-http.example.com"]
        )
        XCTAssertEqual(defaultBase, url)
    }
}

final class SyncSessionHostChangeTests: XCTestCase {
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "SyncSessionHostChangeTests.\(UUID())"
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
        SyncAPI.baseURL = SyncConfig.prodBaseURL
        super.tearDown()
    }

    private func store() -> SyncTokenStore {
        SyncTokenStore(keychain: InMemoryKeychain(), defaults: UserDefaults(suiteName: suiteName)!)
    }

    func testSwitchingHostClearsTokenStore() {
        let store = store()
        store.tokenHost = "old-host.example.com"
        store.deviceToken = "token-123"
        store.deviceId = "device-123"

        SyncAPI.baseURL = URL(string: "https://new-host.example.com")!
        let session = SyncSession(store: store)

        XCTAssertFalse(session.paired)
        XCTAssertNil(store.deviceToken)
        XCTAssertNil(store.deviceId)
        XCTAssertNil(store.tokenHost)
    }

    func testReapplyingSameHostDoesNotClearStore() {
        let store = store()
        store.tokenHost = "same-host.example.com"
        store.deviceToken = "token-123"
        store.deviceId = "device-123"

        SyncAPI.baseURL = URL(string: "https://same-host.example.com")!
        let session = SyncSession(store: store)

        XCTAssertTrue(session.paired)
        XCTAssertEqual("token-123", store.deviceToken)
        XCTAssertEqual("device-123", store.deviceId)
        XCTAssertEqual("same-host.example.com", store.tokenHost)
    }
}

/// Exercises SyncAPI's outgoing requests against a local `MockServer`, mirroring
/// RequestTests.swift's style.
final class SyncAPIRequestTests: XCTestCase {

    private var server: MockServer!

    override func setUp() {
        super.setUp()
        server = MockServer()
        server.start()
        SyncAPI.baseURL = URL(string: "https://mock.test")!
    }

    override func tearDown() {
        server.shutdown()
        SyncAPI.baseURL = URL(string: "https://couch-tour-sync.mkastellec.workers.dev")!
        super.tearDown()
    }

    func testPairStartPostsDeviceNameAndPlatformNoAuthWhenBootstrapping() async throws {
        server.enqueue(#"{"code":"ABCD1234","expiresAt":1000,"deviceId":"d1","deviceToken":"ct_x"}"#)

        let response = try await SyncAPI.pairStart(deviceName: "Mac", platform: "macos", existingToken: nil)

        let request = server.takeRequest()!
        XCTAssertEqual(["pair", "start"], request.pathSegments)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual("ABCD1234", response.code)
        XCTAssertEqual("d1", response.deviceId)
        XCTAssertEqual("ct_x", response.deviceToken)
    }

    func testPairStartSendsTheBearerTokenWhenAlreadyPaired() async throws {
        server.enqueue(#"{"code":"ABCD1234","expiresAt":1000}"#)

        _ = try await SyncAPI.pairStart(deviceName: "Mac", platform: "macos", existingToken: "ct_existing")

        XCTAssertEqual("Bearer ct_existing", server.takeRequest()!.value(forHTTPHeaderField: "Authorization"))
    }

    func testPairClaimPostsJustTheCodeNameAndPlatform() async throws {
        server.enqueue(#"{"deviceId":"d2","deviceToken":"ct_y"}"#)

        let response = try await SyncAPI.pairClaim(code: "ABCD1234", deviceName: "Mac", platform: "macos")

        let request = server.takeRequest()!
        XCTAssertEqual(["pair", "claim"], request.pathSegments)
        XCTAssertEqual("d2", response.deviceId)
        XCTAssertEqual("ct_y", response.deviceToken)
    }

    func testSyncSendsTheBearerTokenSinceAndChanges() async throws {
        server.enqueue(#"{"seq":5,"changes":[]}"#)
        let change = SyncProgressWire(
            queueKey: "show:1997-11-17", title: "t", subtitle: "s", trackIndex: 0,
            positionMs: 100, trackTitle: "Track", updatedAt: 1000, finished: false,
            dismissed: false, artist: "Phish"
        )

        let (response, rotated) = try await SyncAPI.sync(token: "ct_token", since: 2, changes: [change])

        let request = server.takeRequest()!
        XCTAssertEqual(["sync"], request.pathSegments)
        XCTAssertEqual("Bearer ct_token", request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(5, response.seq)
        XCTAssertNil(rotated)
    }

    // Swift's synthesized `encode(to:)` uses `encodeIfPresent` for Optionals, so a nil
    // artUrl/deletedAt was dropped from the payload entirely — the same shape that made the
    // server's D1 bind() throw and 500 the whole push on the Android side.
    func testANilArtUrlAndDeletedAtAreSentAsExplicitNullsNotOmitted() async throws {
        server.enqueue(#"{"seq":1,"changes":[]}"#)
        let change = SyncProgressWire(
            queueKey: "show:1997-11-17", title: "t", subtitle: "s", artUrl: nil, trackIndex: 0,
            positionMs: 100, trackTitle: "Track", updatedAt: 1000, finished: false,
            dismissed: false, artist: "Phish", deletedAt: nil
        )

        _ = try await SyncAPI.sync(token: "ct_token", since: 0, changes: [change])

        let body = server.takeRequest()!.bodyString ?? ""
        XCTAssertTrue(body.contains(#""artUrl":null"#), "artUrl missing from \(body)")
        XCTAssertTrue(body.contains(#""deletedAt":null"#), "deletedAt missing from \(body)")
    }

    func testSyncSurfacesARotatedTokenFromTheResponseHeader() async throws {
        server.enqueue(#"{"seq":1,"changes":[]}"#, headers: ["X-Sync-Token-Rotated": "ct_new"])

        let (_, rotated) = try await SyncAPI.sync(token: "ct_old", since: 0, changes: [])

        XCTAssertEqual("ct_new", rotated)
    }

    func testDevicesParsesTheList() async throws {
        server.enqueue(
            #"{"devices":[{"deviceId":"d1","name":"Pixel","platform":"android","createdAt":100,"lastSeenAt":200,"isSelf":true}]}"#
        )

        let devices = try await SyncAPI.devices(token: "ct_token")

        XCTAssertEqual(1, devices.count)
        XCTAssertEqual("Pixel", devices[0].name)
        XCTAssertTrue(devices[0].isSelf)
    }

    func testRevokeDeviceSendsADeleteToTheDevicePath() async throws {
        server.enqueue(#"{"revoked":true}"#)

        try await SyncAPI.revokeDevice(token: "ct_token", deviceId: "d1")

        let request = server.takeRequest()!
        XCTAssertEqual("DELETE", request.httpMethod)
        XCTAssertEqual(["devices", "d1"], request.pathSegments)
    }

    func testA401ThrowsSyncExceptionMarkedUnauthorized() async {
        server.enqueue(#"{"error":"unauthorized"}"#, code: 401)

        do {
            _ = try await SyncAPI.devices(token: "ct_bad")
            XCTFail("expected SyncException")
        } catch let error as SyncException {
            XCTAssertTrue(error.unauthorized)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    func testA410ThrowsSyncExceptionMarkedGone() async {
        server.enqueue(#"{"error":"cursor too old; full resync required"}"#, code: 410)

        do {
            _ = try await SyncAPI.sync(token: "ct_token", since: 1, changes: [])
            XCTFail("expected SyncException")
        } catch let error as SyncException {
            XCTAssertTrue(error.gone)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    // Caught live: without LocalizedError conformance, `error.localizedDescription` on a
    // SyncException falls back to Swift's generic bridged-NSError text regardless of what
    // actually went wrong ("The operation couldn't be completed... error 1"), which is exactly
    // what a wrong pairing code showed instead of "incorrect code".
    func testLocalizedDescriptionSurfacesTheActualMessage() async {
        server.enqueue(#"{"error":"incorrect code"}"#, code: 401)

        do {
            _ = try await SyncAPI.pairClaim(code: "WRONGCOD", deviceName: "Mac", platform: "macos")
            XCTFail("expected SyncException")
        } catch let error as SyncException {
            XCTAssertEqual("incorrect code", error.localizedDescription)
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }
}

/// A stand-in for the debounce window that hands control of "time has elapsed" to the test.
/// `park()` suspends until `open()` — or until the parking task is cancelled, which is how
/// superseded debounce windows unwind. Cancellation-safe: an `AsyncStream` finishes when its
/// reading task is cancelled, so no parked continuation is ever leaked.
final class DebounceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [AsyncStream<Void>.Continuation] = []
    private var opened = false

    func park() async {
        let stream = AsyncStream<Void> { continuation in
            lock.lock()
            if opened {
                lock.unlock()
                continuation.finish()
            } else {
                continuations.append(continuation)
                lock.unlock()
            }
        }
        var iterator = stream.makeAsyncIterator()
        await iterator.next()
    }

    func open() {
        lock.lock()
        opened = true
        let pending = continuations
        continuations = []
        lock.unlock()
        pending.forEach { $0.finish() }
    }
}

/// End-to-end `SyncSession` behaviour against a mock server, an in-memory `ProgressStore`,
/// and an in-memory keychain — the same combination the Kotlin `SyncSessionTest` uses.
final class SyncSessionTests: XCTestCase {

    private var server: MockServer!
    private var store: ProgressStore!
    private var session: SyncSession!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        server = MockServer()
        server.start()
        SyncAPI.baseURL = URL(string: "https://mock.test")!
        store = try! ProgressStore.inMemory()
        suiteName = "SyncSessionTests.\(UUID())"
        session = SyncSession(store: SyncTokenStore(keychain: InMemoryKeychain(), defaults: UserDefaults(suiteName: suiteName)!))
    }

    override func tearDown() {
        server.shutdown()
        SyncAPI.baseURL = URL(string: "https://couch-tour-sync.mkastellec.workers.dev")!
        UserDefaults().removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func claim() async throws {
        server.enqueue(#"{"deviceId":"d2","deviceToken":"ct_y"}"#)
        try await session.claimPairing(code: "ABCD1234", deviceName: "Mac", platform: "macos")
        _ = server.takeRequest() // the pair/claim request itself, out of the way for callers
    }

    func testSyncIsANoOpWhenUnpaired() async throws {
        try await session.sync(store)

        XCTAssertEqual(0, server.requestCount)
    }

    func testClaimingPairingStoresTheToken() async throws {
        try await claim()

        XCTAssertTrue(session.paired)
    }

    func testSyncSetsLastSyncedAtOnSuccess() async throws {
        try await claim()
        XCTAssertNil(session.lastSyncedAt)
        server.enqueue(#"{"seq":1,"changes":[]}"#)

        try await session.sync(store)

        XCTAssertNotNil(session.lastSyncedAt)
    }

    func testSyncPushesRowsChangedSinceTheWatermark() async throws {
        try await claim()
        try store.put(PlaybackProgress(
            queueKey: "show:1997-11-17", title: "t", subtitle: "s", trackIndex: 0,
            positionMs: 100, trackTitle: "Track", updatedAt: 5_000, finished: false, dismissed: false, artist: "Phish"
        ))
        server.enqueue(#"{"seq":1,"changes":[]}"#)

        try await session.sync(store)

        let pushed = server.takeRequest()!.bodyString!
        XCTAssertTrue(pushed.contains(#""queueKey":"show:1997-11-17""#))
        XCTAssertTrue(pushed.contains(#""since":0"#))
    }

    func testPushesPendingRowsInAscendingUpdatedAtOrder() async throws {
        try await claim()
        // Insert rows out of order
        try store.put(PlaybackProgress(queueKey: "show:3", title: "t", subtitle: "s", trackIndex: 0, positionMs: 0, trackTitle: "Track", updatedAt: 300, artist: "Phish"))
        try store.put(PlaybackProgress(queueKey: "show:1", title: "t", subtitle: "s", trackIndex: 0, positionMs: 0, trackTitle: "Track", updatedAt: 100, artist: "Phish"))
        try store.put(PlaybackProgress(queueKey: "show:2", title: "t", subtitle: "s", trackIndex: 0, positionMs: 0, trackTitle: "Track", updatedAt: 200, artist: "Phish"))
        
        server.enqueue(#"{"seq":1,"changes":[]}"#)

        try await session.sync(store)

        let request = server.takeRequest()!
        let body = request.bodyString!
        // Body contains a JSON array of changes. Let's find the indices of the queue keys.
        let pos1 = body.range(of: "\"show:1\"")!.lowerBound
        let pos2 = body.range(of: "\"show:2\"")!.lowerBound
        let pos3 = body.range(of: "\"show:3\"")!.lowerBound
        
        XCTAssertTrue(pos1 < pos2, "show:1 should appear before show:2 in the payload")
        XCTAssertTrue(pos2 < pos3, "show:2 should appear before show:3 in the payload")
    }

    func testSyncDoesNotRepushARowAlreadyAtTheWatermark() async throws {
        try await claim()
        try store.put(PlaybackProgress(
            queueKey: "show:1997-11-17", title: "t", subtitle: "s", trackIndex: 0,
            positionMs: 100, trackTitle: "Track", updatedAt: 5_000, finished: false, dismissed: false, artist: "Phish"
        ))
        server.enqueue(#"{"seq":1,"changes":[]}"#)
        try await session.sync(store)
        _ = server.takeRequest() // the first sync's push

        server.enqueue(#"{"seq":1,"changes":[]}"#)
        try await session.sync(store)

        // JSONEncoder's key order isn't guaranteed stable across process launches, so this
        // checks content rather than the exact byte layout — same reasoning as the sibling
        // "pushes rows" test above.
        let body = server.takeRequest()!.bodyString ?? ""
        XCTAssertTrue(body.contains(#""since":1"#))
        XCTAssertTrue(body.contains(#""changes":[]"#))
    }

    func testSyncAppliesPulledRowsIntoTheLocalDatabase() async throws {
        try await claim()
        server.enqueue(
            """
            {"seq":3,"changes":[{"queueKey":"show:1997-11-17","title":"t","subtitle":"s",
            "artUrl":null,"trackIndex":2,"positionMs":9000,"trackTitle":"Tweezer",
            "updatedAt":5000,"finished":false,"dismissed":false,"artist":"Phish","deletedAt":null}]}
            """
        )

        try await session.sync(store)

        let row = try store.get(key: "show:1997-11-17")!
        XCTAssertEqual(2, row.trackIndex)
        XCTAssertEqual(9_000, row.positionMs)
    }

    // The reply to a request carries an older copy of a row the user changed while it was in
    // flight (#1158): a new position, a completed mark, a removal.
    func testAPullDoesNotUndoALocalChangeMadeWhileItWasInFlight() async throws {
        try await claim()
        let edits: [(String, (ProgressStore) throws -> Void, (PlaybackProgress) -> Bool)] = [
            ("show:moved", { store in
                var row = try store.get(key: "show:moved")!
                row.trackIndex = 7; row.updatedAt = 9_000
                try store.put(row)
            }, { $0.trackIndex == 7 }),
            ("show:done", { try $0.markFinished(key: "show:done", now: 9_000) }, { $0.finished }),
            ("show:removed", { try $0.clear(key: "show:removed", now: 9_000) }, { $0.deletedAt == 9_000 }),
        ]
        for (key, _, _) in edits {
            try store.put(PlaybackProgress(
                queueKey: key, title: "t", subtitle: "s", trackIndex: 0, positionMs: 1,
                trackTitle: "Track", updatedAt: 1_000, artist: "Phish"))
        }
        let rows = edits.map { key, _, _ in
            """
            {"queueKey":"\(key)","title":"t","subtitle":"s","artUrl":null,"trackIndex":2,"positionMs":9000,
            "trackTitle":"Old","updatedAt":5000,"finished":false,"dismissed":false,"artist":"Phish","deletedAt":null}
            """
        }.joined(separator: ",")
        server.enqueue(#"{"seq":3,"changes":["# + rows + "]}", gated: true)

        let session = session!, store = store!
        let sync = Task { try await session.sync(store) }
        let parked = await server.waitUntilParked(1)
        XCTAssertTrue(parked)
        for (_, edit, _) in edits { try edit(store) }
        server.releaseGatedResponses()
        try await sync.value
        _ = server.takeRequest()

        let pending = try store.changedSince(1_000)
        for (key, _, survived) in edits {
            let row = try XCTUnwrap(pending.first { $0.queueKey == key }, key)
            XCTAssertTrue(survived(row), key)
        }
        server.enqueue(#"{"seq":3,"changes":[]}"#)
        try await session.sync(store)
        let pushed = server.takeRequest()!.bodyString!
        for (key, _, _) in edits { XCTAssertTrue(pushed.contains("\"\(key)\""), key) }
    }

    func testPullSurfacesTheTopInProgressRowEvenWhenAnotherLocalRowIsNewer() async throws {
        try await claim()
        try store.put(PlaybackProgress(queueKey: "show:1998-01-01", title: "t", subtitle: "s", artUrl: nil,
            trackIndex: 0, positionMs: 1, trackTitle: "Local", updatedAt: 9_000, finished: false,
            dismissed: false, artist: "Phish", deletedAt: nil))
        server.enqueue(
            """
            {"seq":3,"changes":[{"queueKey":"show:1997-11-17","title":"t","subtitle":"s",
            "artUrl":null,"trackIndex":2,"positionMs":9000,"trackTitle":"Tweezer",
            "updatedAt":5000,"finished":false,"dismissed":false,"artist":"Phish","deletedAt":null}]}
            """
        )

        try await session.sync(store)

        XCTAssertEqual("show:1998-01-01", session.lastPulledProgress?.queueKey)
    }

    func testARotatedTokenIsUsedOnTheNextCall() async throws {
        try await claim()
        server.enqueue(#"{"seq":1,"changes":[]}"#, headers: ["X-Sync-Token-Rotated": "ct_rotated"])
        try await session.sync(store)
        _ = server.takeRequest() // the rotating sync call

        server.enqueue(#"{"seq":1,"changes":[]}"#)
        try await session.sync(store)

        XCTAssertEqual("Bearer ct_rotated", server.takeRequest()!.value(forHTTPHeaderField: "Authorization"))
    }

    func testAnUnauthorizedResponseUnlinksTheDevice() async throws {
        try await claim()
        server.enqueue(#"{"error":"unauthorized"}"#, code: 401)

        try await session.sync(store)

        XCTAssertFalse(session.paired)
    }

    func testAGoneResponseResetsTheCursorAndRetriesOnce() async throws {
        try await claim()
        let requestsBeforeSync = server.requestCount
        server.enqueue(#"{"error":"cursor too old"}"#, code: 410)
        server.enqueue(#"{"seq":9,"changes":[]}"#)

        try await session.sync(store)

        // The 410 plus its retry: two requests beyond whatever claim() already made.
        XCTAssertEqual(2, server.requestCount - requestsBeforeSync)
        XCTAssertTrue(session.paired)
    }

    // D172: every path that used to fail a sync silently now records why on `lastError`,
    // since a device that's stopped actually syncing used to have nothing on screen saying so.

    func testAnUnauthorizedResponseSetsAnExplanatoryError() async throws {
        try await claim()
        server.enqueue(#"{"error":"unauthorized"}"#, code: 401)

        try await session.sync(store)

        XCTAssertNotNil(session.lastError)
    }

    func testAServerErrorSetsLastErrorAndRethrows() async throws {
        try await claim()
        server.enqueue(#"{"error":"internal error"}"#, code: 500)

        do {
            try await session.sync(store)
            XCTFail("expected the 500 to rethrow")
        } catch {
            // expected
        }
        XCTAssertNotNil(session.lastError)
    }

    func testASuccessfulSyncClearsAPriorError() async throws {
        try await claim()
        server.enqueue(#"{"error":"internal error"}"#, code: 500)
        do {
            try await session.sync(store)
            XCTFail("expected the 500 to rethrow")
        } catch {
            // expected
        }
        XCTAssertNotNil(session.lastError)

        server.enqueue(#"{"seq":1,"changes":[]}"#)
        try await session.sync(store)

        XCTAssertNil(session.lastError)
    }

    func testClearErrorResetsLastError() async throws {
        try await claim()
        server.enqueue(#"{"error":"internal error"}"#, code: 500)
        do {
            try await session.sync(store)
            XCTFail("expected the 500 to rethrow")
        } catch {
            // expected
        }
        XCTAssertNotNil(session.lastError)

        session.clearError()

        XCTAssertNil(session.lastError)
    }

    func testRequestDebouncedPushCoalescesABurstOfCallsIntoASinglePush() async throws {
        try await claim()
        let requestsBeforeDebounce = server.requestCount
        try store.put(PlaybackProgress(
            queueKey: "show:1997-11-17", title: "t", subtitle: "s", trackIndex: 0,
            positionMs: 100, trackTitle: "Track", updatedAt: 5_000, finished: false, dismissed: false, artist: "Phish"
        ))
        server.enqueue(#"{"seq":1,"changes":[]}"#)

        // The debounce window is a gate the test opens explicitly, not a wall-clock sleep:
        // every scheduled window parks in the gate, and only the one still scheduled when the
        // gate opens ever reaches the wire. Superseded windows are cancelled while parked, and
        // an `AsyncStream` finishes when its reading task is cancelled, so they unpark and hit
        // `requestDebouncedPush`'s `Task.isCancelled` guard without ever pushing. This is the
        // Swift twin of Android's `SyncTest` debounce test riding `runTest`'s virtual clock —
        // the old version slept 300ms and could still flake under scheduler pressure.
        let gate = DebounceGate()
        session.sleepForDebounce = { _ in await gate.park() }

        // Mirrors Player's rate/currentItem observers all firing for the same real event —
        // only the last-scheduled delay should actually land.
        session.requestDebouncedPush(store, delay: .milliseconds(50))
        session.requestDebouncedPush(store, delay: .milliseconds(50))
        session.requestDebouncedPush(store, delay: .milliseconds(50))

        gate.open()
        await session.pushTask?.value

        XCTAssertEqual(1, server.requestCount - requestsBeforeDebounce)
        let pushed = server.takeRequest()!.bodyString!
        XCTAssertTrue(pushed.contains(#""queueKey":"show:1997-11-17""#))
    }

    @MainActor
    func testDebouncedPushAppliesFavoriteRowsReturnedByTheServer() async throws {
        try await claim()
        let favorites = Favorites(defaults: UserDefaults(suiteName: suiteName)!)
        session.favorites = favorites
        server.enqueue(#"{"seq":3,"changes":[],"favoriteArtistChanges":[{"artistKey":"relisten:wsp","updatedAt":9000,"deletedAt":null}]}"#)
        let gate = DebounceGate()
        session.sleepForDebounce = { _ in await gate.park() }

        session.requestDebouncedPush(store, delay: .milliseconds(50))
        gate.open()
        await session.pushTask?.value

        XCTAssertTrue(favorites.keys.contains("relisten:wsp"))
    }

    @MainActor
    func testRequestEncodesFavoriteShowChangesAndPulledTombstoneRemovesFavorite() async throws {
        try await claim()
        let shows = FavoriteShows(defaults: UserDefaults(suiteName: suiteName)!)
        session.favoriteShows = shows
        shows.toggle(FavoriteShowRecord(artistKey: "billy-strings", artistName: "Billy Strings",
                                        date: "2026-11-21", venue: nil, location: nil))
        server.enqueue(#"{"seq":3,"changes":[],"favoriteShowChanges":[{"showKey":"billy-strings/2026-11-21","artistKey":"billy-strings","artistName":"Billy Strings","date":"2026-11-21","venue":null,"location":null,"updatedAt":99999999999999,"deletedAt":99999999999999}]}"#)
        let gate = DebounceGate()
        session.sleepForDebounce = { _ in await gate.park() }
        session.requestDebouncedPush(store, delay: .milliseconds(50))
        gate.open()
        await session.pushTask?.value

        let body = server.takeRequest()!.bodyString!
        XCTAssertTrue(body.contains(#""favoriteShowChanges""#))
        XCTAssertTrue(body.contains(#""showKey":"billy-strings\/2026-11-21""#) || body.contains(#""showKey":"billy-strings/2026-11-21""#))
        XCTAssertFalse(shows.contains("billy-strings/2026-11-21"))
    }

    func testResponseWithoutFavoriteShowChangesDecodes() throws {
        let r = try JSONDecoder().decode(SyncResponse.self, from: Data(#"{"seq":1,"changes":[]}"#.utf8))
        XCTAssertTrue(r.favoriteShowChanges.isEmpty)
        XCTAssertTrue(r.likedTrackChanges.isEmpty)
    }

    @MainActor
    func testRequestEncodesLikedTrackChangesAndPulledRowsApply() async throws {
        try await claim()
        let liked = LikedTracks(defaults: UserDefaults(suiteName: suiteName)!)
        session.likedTracks = liked
        liked.toggle(LikedTrackRecord(
            trackId: "relisten-track-1",
            backend: "relisten",
            showDate: "1997-11-22",
            artistSlug: "phish",
            recordingId: "rec-1",
            title: "Tweezer",
            durationMs: 600_000,
            venueName: "Hampton",
            likedAt: 100
        ))
        liked.toggle(LikedTrackRecord(
            trackId: "archive:stnickspicks2024.flac16/s1t04.mp3",
            backend: "archive",
            showDate: "",
            title: "Sleigh Ride",
            durationMs: 180_000,
            likedAt: 200,
            streamUrl: "https://archive.org/download/stnickspicks2024.flac16/s1t04.mp3",
            sourceTitle: "Saint Nick's Picks 2024"
        ))
        server.enqueue(#"{"seq":3,"changes":[],"likedTrackChanges":[{"trackKey":"relisten-track-1","backend":"relisten","title":"Tweezer","showDate":"1997-11-22","artistName":"phish","artistSlug":"phish","recordingId":"rec-1","venueName":"Hampton","durationMs":600000,"artUrl":null,"streamUrl":null,"sourceUrl":null,"sourceTitle":null,"likedAt":100,"updatedAt":99999999999999,"deletedAt":99999999999999},{"trackKey":"archive:other/t2.mp3","backend":"archive","title":"Remote Track","showDate":"","artistName":"archive.org","artistSlug":null,"recordingId":null,"venueName":null,"durationMs":120000,"artUrl":null,"streamUrl":"https://archive.org/download/other/t2.mp3","sourceUrl":null,"sourceTitle":"Other Item","likedAt":500,"updatedAt":99999999999999,"deletedAt":null}]}"#)
        let gate = DebounceGate()
        session.sleepForDebounce = { _ in await gate.park() }
        session.requestDebouncedPush(store, delay: .milliseconds(50))
        gate.open()
        await session.pushTask?.value

        let body = server.takeRequest()!.bodyString!
        let json = try JSONSerialization.jsonObject(with: Data(body.utf8)) as! [String: Any]
        let pushed = json["likedTrackChanges"] as! [[String: Any]]
        XCTAssertEqual(2, pushed.count)
        let pushedKeys = Set(pushed.compactMap { $0["trackKey"] as? String })
        XCTAssertEqual(["relisten-track-1", "archive:stnickspicks2024.flac16/s1t04.mp3"], pushedKeys)
        let archiveWire = pushed.first { ($0["trackKey"] as? String) == "archive:stnickspicks2024.flac16/s1t04.mp3" }!
        XCTAssertEqual("archive", archiveWire["backend"] as? String)
        XCTAssertEqual("Saint Nick's Picks 2024", archiveWire["sourceTitle"] as? String)
        XCTAssertEqual("https://archive.org/download/stnickspicks2024.flac16/s1t04.mp3", archiveWire["streamUrl"] as? String)
        XCTAssertTrue(archiveWire.keys.contains("deletedAt"))

        // Pulled tombstone removed relisten-track-1; pulled newer like added archive:other/t2.mp3;
        // archive:stnickspicks2024.flac16/s1t04.mp3 remains liked.
        XCTAssertFalse(liked.ids.contains("relisten-track-1"))
        XCTAssertTrue(liked.ids.contains("archive:other/t2.mp3"))
        XCTAssertTrue(liked.ids.contains("archive:stnickspicks2024.flac16/s1t04.mp3"))
        let reloadedTokenStore = SyncTokenStore(keychain: InMemoryKeychain(), defaults: UserDefaults(suiteName: suiteName)!)
        XCTAssertGreaterThan(reloadedTokenStore.lastLikedTracksPushWatermark, 0)
    }

    @MainActor
    func testExternalSourceChangesArePushedAndPulledRecordsResolveM3uKeys() async throws {
        try await claim()
        let externals = ExternalSourcesStore(defaults: UserDefaults(suiteName: suiteName)!)
        session.externalSources = externals
        _ = externals.upsert(.archive("stnickspicks2024.flac16"), title: "St. Nick's", now: 1_000)
        let remoteURL = "https://gist.example.com/raw/lilsaintjerry.m3u"
        let remoteKey = m3uQueueKey(playlistURL: remoteURL)
        server.enqueue(#"{"seq":4,"changes":[],"externalSourceChanges":[{"queueKey":"\#(remoteKey)","kind":"m3u","value":"\#(remoteURL)","title":"lilsaintjerry","saved":false,"addedAt":10,"updatedAt":20,"deletedAt":null}]}"#)

        try await session.sync(store)

        let body = server.takeRequest()!.bodyString!
        let json = try JSONSerialization.jsonObject(with: Data(body.utf8)) as! [String: Any]
        let pushed = try XCTUnwrap(json["externalSourceChanges"] as? [[String: Any]])
        XCTAssertEqual(1, pushed.count)
        XCTAssertEqual("archive:stnickspicks2024.flac16", pushed[0]["queueKey"] as? String)
        XCTAssertEqual("archive", pushed[0]["kind"] as? String)
        XCTAssertEqual("stnickspicks2024.flac16", pushed[0]["value"] as? String)
        XCTAssertEqual("St. Nick's", pushed[0]["title"] as? String)
        XCTAssertEqual(false, pushed[0]["saved"] as? Bool)
        XCTAssertEqual(1_000, pushed[0]["updatedAt"] as? Int)
        XCTAssertTrue(pushed[0].keys.contains("deletedAt"))

        XCTAssertEqual(externals.record(queueKey: remoteKey)?.ref, .m3u(remoteURL))
        XCTAssertFalse(externals.isMissingM3uRecord(queueKey: remoteKey))
        let reloaded = SyncTokenStore(keychain: InMemoryKeychain(), defaults: UserDefaults(suiteName: suiteName)!)
        XCTAssertEqual(1_000, reloaded.lastExternalSourcesPushWatermark)

        // Neither the pushed nor the pulled record is sent again.
        server.enqueue(#"{"seq":4,"changes":[]}"#)
        try await session.sync(store)
        let second = try JSONSerialization.jsonObject(with: Data(server.takeRequest()!.bodyString!.utf8)) as! [String: Any]
        XCTAssertEqual(0, (second["externalSourceChanges"] as? [[String: Any]])?.count ?? -1)
    }

    func testResponseWithoutExternalSourceChangesDecodes() throws {
        let r = try JSONDecoder().decode(SyncResponse.self, from: Data(#"{"seq":1,"changes":[]}"#.utf8))
        XCTAssertTrue(r.externalSourceChanges.isEmpty)
    }

    func testClaimAndClearResetTheExternalSourcesWatermark() async throws {
        let defaults = UserDefaults(suiteName: suiteName)!
        let tokens = SyncTokenStore(keychain: InMemoryKeychain(), defaults: defaults)
        tokens.lastExternalSourcesPushWatermark = 77
        tokens.clear()
        XCTAssertEqual(0, tokens.lastExternalSourcesPushWatermark)
        tokens.lastExternalSourcesPushWatermark = 77
        try await claim()
        XCTAssertEqual(0, SyncTokenStore(keychain: InMemoryKeychain(), defaults: defaults).lastExternalSourcesPushWatermark)
    }

    @MainActor
    func testLikedTrackWireRoundTripPreservesArtistName() throws {
        let oldJson = #"{"trackId":"legacy-1","backend":"relisten","showDate":"1977-05-08","artistSlug":"grateful-dead","title":"Scarlet Begonias","durationMs":540000}"#
        let decodedOld = try JSONDecoder().decode(LikedTrackRecord.self, from: Data(oldJson.utf8))
        XCTAssertNil(decodedOld.artistName)

        let wireJson = #"{"trackKey":"relisten-1","backend":"relisten","title":"Scarlet Begonias","showDate":"1977-05-08","artistName":"Grateful Dead","artistSlug":"grateful-dead","recordingId":"gd77-05-08","venueName":"Barton Hall","durationMs":540000,"artUrl":null,"streamUrl":null,"sourceUrl":null,"sourceTitle":null,"likedAt":100,"updatedAt":200,"deletedAt":null}"#
        let wire = try JSONDecoder().decode(SyncLikedTrackWire.self, from: Data(wireJson.utf8))
        let entity = wire.toEntity()
        XCTAssertEqual("Grateful Dead", entity.artistName)
        let reencoded = entity.toWire()
        XCTAssertEqual("Grateful Dead", reencoded.artistName)
    }

    @MainActor
    func testPulledLikedTracksFavoritesAndFavoriteShowsAreNotRepushed() async throws {
        try await claim()
        let defaults = UserDefaults(suiteName: suiteName)!
        let liked = LikedTracks(defaults: defaults)
        let favorites = Favorites(defaults: defaults)
        let shows = FavoriteShows(defaults: defaults)
        session.likedTracks = liked
        session.favoriteShows = shows

        server.enqueue(#"""
        {
          "seq": 5,
          "changes": [],
          "favoriteArtistChanges": [{"artistKey":"grateful-dead","updatedAt":9000,"deletedAt":null}],
          "favoriteShowChanges": [{"showKey":"grateful-dead/1977-05-08","artistKey":"grateful-dead","artistName":"Grateful Dead","date":"1977-05-08","venue":"Barton Hall","location":"Ithaca, NY","updatedAt":9000,"deletedAt":null}],
          "likedTrackChanges": [{"trackKey":"relisten-1","backend":"relisten","title":"Scarlet Begonias","showDate":"1977-05-08","artistName":"Grateful Dead","artistSlug":"grateful-dead","recordingId":"gd77-05-08","venueName":"Barton Hall","durationMs":540000,"artUrl":null,"streamUrl":null,"sourceUrl":null,"sourceTitle":null,"likedAt":100,"updatedAt":9000,"deletedAt":null}]
        }
        """#)
        try await session.sync(store, favorites: favorites)
        _ = server.takeRequest()

        XCTAssertEqual("Grateful Dead", liked.records["relisten-1"]?.artistName)
        XCTAssertTrue(favorites.keys.contains("grateful-dead"))
        XCTAssertTrue(shows.contains("grateful-dead/1977-05-08"))

        // Second sync must not echo any of the pulled rows back to the server.
        server.enqueue(#"{"seq":5,"changes":[]}"#)
        try await session.sync(store, favorites: favorites)
        let secondBody = server.takeRequest()!.bodyString!
        let json = try JSONSerialization.jsonObject(with: Data(secondBody.utf8)) as! [String: Any]
        XCTAssertEqual(0, (json["likedTrackChanges"] as? [[String: Any]])?.count ?? -1)
        XCTAssertEqual(0, (json["favoriteArtistChanges"] as? [[String: Any]])?.count ?? -1)
        XCTAssertEqual(0, (json["favoriteShowChanges"] as? [[String: Any]])?.count ?? -1)
    }

    @MainActor
    func testUnlinkAndClaimPairingReuploadsFavoritesShowsLikesAndExternalSourcesIncludingTombstones() async throws {
        let defaults = UserDefaults(suiteName: suiteName)!
        let favorites = Favorites(defaults: defaults)
        let shows = FavoriteShows(defaults: defaults)
        let liked = LikedTracks(defaults: defaults)
        let external = ExternalSourcesStore(defaults: defaults)
        session.favorites = favorites
        session.favoriteShows = shows
        session.likedTracks = liked
        session.externalSources = external

        // Active + removed favorite artist
        favorites.toggle("phish")
        favorites.toggle("widespread-panic")
        favorites.toggle("widespread-panic")

        // Active + removed favorite show
        shows.toggle(FavoriteShowRecord(artistKey: "phish", artistName: "Phish", date: "1997-11-17"))
        let removedShow = FavoriteShowRecord(artistKey: "grateful-dead", artistName: "Grateful Dead", date: "1977-05-08")
        shows.toggle(removedShow)
        shows.toggle(removedShow)

        // Active + removed liked track
        liked.toggle(LikedTrackRecord(trackId: "relisten-1", backend: "relisten", showDate: "1997-11-17", title: "Tweezer", durationMs: 600_000))
        let removedTrack = LikedTrackRecord(trackId: "relisten-2", backend: "relisten", showDate: "1977-05-08", title: "Scarlet Begonias", durationMs: 540_000)
        liked.toggle(removedTrack)
        liked.toggle(removedTrack)

        // Active + tombstoned external source
        external.upsert(.archive("gd77"), title: "GD 77")
        let m3uUrl = "https://example.com/old.m3u"
        let removedExtKey = ExternalSourcesStore.queueKey(for: .m3u(m3uUrl))

        // First pairing: upload everything and clear dirty flags (plus pull a tombstoned external source).
        try await claim()
        server.enqueue("""
        {
          "seq": 1,
          "changes": [],
          "externalSourceChanges": [
            {"queueKey":"\(removedExtKey)","kind":"m3u","value":"\(m3uUrl)","title":"Old M3U","saved":false,"addedAt":100,"updatedAt":200,"deletedAt":200}
          ]
        }
        """)
        try await session.sync(store, favorites: favorites)
        _ = server.takeRequest()

        // Sanity: second sync in the same group pushes nothing.
        server.enqueue(#"{"seq":1,"changes":[]}"#)
        try await session.sync(store, favorites: favorites)
        let quietBody = server.takeRequest()!.bodyString!
        let quietJson = try JSONSerialization.jsonObject(with: Data(quietBody.utf8)) as! [String: Any]
        XCTAssertEqual(0, (quietJson["favoriteArtistChanges"] as? [[String: Any]])?.count ?? -1)
        XCTAssertEqual(0, (quietJson["favoriteShowChanges"] as? [[String: Any]])?.count ?? -1)
        XCTAssertEqual(0, (quietJson["likedTrackChanges"] as? [[String: Any]])?.count ?? -1)
        XCTAssertEqual(0, (quietJson["externalSourceChanges"] as? [[String: Any]])?.count ?? -1)

        // Unlink and pair into a new group via claimPairing.
        session.unlink()
        try await claim()

        // Dirty flags must also be persisted across store re-instantiation.
        XCTAssertEqual(2, Favorites(defaults: defaults).changedSince(0, onlyLocalDirty: true).count)
        XCTAssertEqual(2, FavoriteShows(defaults: defaults).changedSince(0, onlyLocalDirty: true).count)
        XCTAssertEqual(2, LikedTracks(defaults: defaults).changedSince(0, onlyLocalDirty: true).count)
        XCTAssertEqual(2, ExternalSourcesStore(defaults: defaults).changedSince(0, onlyLocalDirty: true).count)

        server.enqueue(#"{"seq":1,"changes":[]}"#)
        try await session.sync(store, favorites: favorites)
        let repushBody = server.takeRequest()!.bodyString!
        let repushJson = try JSONSerialization.jsonObject(with: Data(repushBody.utf8)) as! [String: Any]

        let pushedArtists = (repushJson["favoriteArtistChanges"] as? [[String: Any]]) ?? []
        XCTAssertEqual(Set(["phish", "widespread-panic"]), Set(pushedArtists.compactMap { $0["artistKey"] as? String }))
        XCTAssertNotNil(pushedArtists.first { ($0["artistKey"] as? String) == "widespread-panic" }?["deletedAt"] as? Int64)

        let pushedShows = (repushJson["favoriteShowChanges"] as? [[String: Any]]) ?? []
        XCTAssertEqual(Set(["phish/1997-11-17", "grateful-dead/1977-05-08"]), Set(pushedShows.compactMap { $0["showKey"] as? String }))
        XCTAssertNotNil(pushedShows.first { ($0["showKey"] as? String) == "grateful-dead/1977-05-08" }?["deletedAt"] as? Int64)

        let pushedLikes = (repushJson["likedTrackChanges"] as? [[String: Any]]) ?? []
        XCTAssertEqual(Set(["relisten-1", "relisten-2"]), Set(pushedLikes.compactMap { $0["trackKey"] as? String }))
        XCTAssertNotNil(pushedLikes.first { ($0["trackKey"] as? String) == "relisten-2" }?["deletedAt"] as? Int64)

        let pushedExternal = (repushJson["externalSourceChanges"] as? [[String: Any]]) ?? []
        XCTAssertEqual(Set(["archive:gd77", removedExtKey]), Set(pushedExternal.compactMap { $0["queueKey"] as? String }))
        XCTAssertNotNil(pushedExternal.first { ($0["queueKey"] as? String) == removedExtKey }?["deletedAt"] as? Int64)
    }

    @MainActor
    func testUnlinkAndStartPairingNewGroupReuploadsFavoritesShowsLikesAndExternalSources() async throws {
        let defaults = UserDefaults(suiteName: suiteName)!
        let favorites = Favorites(defaults: defaults)
        let shows = FavoriteShows(defaults: defaults)
        let liked = LikedTracks(defaults: defaults)
        let external = ExternalSourcesStore(defaults: defaults)
        session.favorites = favorites
        session.favoriteShows = shows
        session.likedTracks = liked
        session.externalSources = external

        favorites.toggle("phish")
        shows.toggle(FavoriteShowRecord(artistKey: "phish", artistName: "Phish", date: "1997-11-17"))
        liked.toggle(LikedTrackRecord(trackId: "relisten-1", backend: "relisten", showDate: "1997-11-17", title: "Tweezer", durationMs: 600_000))
        external.upsert(.archive("gd77"), title: "GD 77")

        try await claim()
        server.enqueue(#"{"seq":1,"changes":[]}"#)
        try await session.sync(store, favorites: favorites)
        _ = server.takeRequest()

        session.unlink()

        // Bootstrapping a brand-new group via startPairing returns deviceId + deviceToken.
        server.enqueue(#"{"code":"WXYZ5678","expiresAt":9999999999,"deviceId":"d3","deviceToken":"ct_z"}"#)
        _ = try await session.startPairing(deviceName: "Mac", platform: "macos")
        _ = server.takeRequest()

        server.enqueue(#"{"seq":1,"changes":[]}"#)
        try await session.sync(store, favorites: favorites)
        let repushBody = server.takeRequest()!.bodyString!
        let repushJson = try JSONSerialization.jsonObject(with: Data(repushBody.utf8)) as! [String: Any]

        XCTAssertEqual(["phish"], ((repushJson["favoriteArtistChanges"] as? [[String: Any]]) ?? []).compactMap { $0["artistKey"] as? String })
        XCTAssertEqual(["phish/1997-11-17"], ((repushJson["favoriteShowChanges"] as? [[String: Any]]) ?? []).compactMap { $0["showKey"] as? String })
        XCTAssertEqual(["relisten-1"], ((repushJson["likedTrackChanges"] as? [[String: Any]]) ?? []).compactMap { $0["trackKey"] as? String })
        XCTAssertEqual(["archive:gd77"], ((repushJson["externalSourceChanges"] as? [[String: Any]]) ?? []).compactMap { $0["queueKey"] as? String })
    }

    @MainActor
    func testStartPairingExistingGroupDoesNotReDirtySyncedRows() async throws {
        try await claim()
        let defaults = UserDefaults(suiteName: suiteName)!
        let favorites = Favorites(defaults: defaults)
        let shows = FavoriteShows(defaults: defaults)
        let liked = LikedTracks(defaults: defaults)
        let external = ExternalSourcesStore(defaults: defaults)
        session.favorites = favorites
        session.favoriteShows = shows
        session.likedTracks = liked
        session.externalSources = external

        server.enqueue(#"""
        {
          "seq": 5,
          "changes": [],
          "favoriteArtistChanges": [{"artistKey":"grateful-dead","updatedAt":9000,"deletedAt":null}],
          "favoriteShowChanges": [{"showKey":"grateful-dead/1977-05-08","artistKey":"grateful-dead","artistName":"Grateful Dead","date":"1977-05-08","venue":"Barton Hall","location":"Ithaca, NY","updatedAt":9000,"deletedAt":null}],
          "likedTrackChanges": [{"trackKey":"relisten-1","backend":"relisten","title":"Scarlet Begonias","showDate":"1977-05-08","artistName":"Grateful Dead","artistSlug":"grateful-dead","recordingId":"gd77-05-08","venueName":"Barton Hall","durationMs":540000,"artUrl":null,"streamUrl":null,"sourceUrl":null,"sourceTitle":null,"likedAt":100,"updatedAt":9000,"deletedAt":null}],
          "externalSourceChanges": [{"queueKey":"archive:gd77","kind":"archive","value":"gd77","title":"GD 77","saved":true,"addedAt":100,"updatedAt":9000,"deletedAt":null}]
        }
        """#)
        try await session.sync(store, favorites: favorites)
        _ = server.takeRequest()

        // Mint a pairing code for an existing group (no deviceToken/deviceId in response).
        server.enqueue(#"{"code":"ADD12345","expiresAt":9999999999}"#)
        _ = try await session.startPairing(deviceName: "Mac", platform: "macos")
        _ = server.takeRequest()

        server.enqueue(#"{"seq":5,"changes":[]}"#)
        try await session.sync(store, favorites: favorites)
        let nextBody = server.takeRequest()!.bodyString!
        let json = try JSONSerialization.jsonObject(with: Data(nextBody.utf8)) as! [String: Any]
        XCTAssertEqual(0, (json["favoriteArtistChanges"] as? [[String: Any]])?.count ?? -1)
        XCTAssertEqual(0, (json["favoriteShowChanges"] as? [[String: Any]])?.count ?? -1)
        XCTAssertEqual(0, (json["likedTrackChanges"] as? [[String: Any]])?.count ?? -1)
        XCTAssertEqual(0, (json["externalSourceChanges"] as? [[String: Any]])?.count ?? -1)
    }

    // ------------------------------------------------------------------ push chunking
    //
    // The server caps a push at 500 entries because D1 allows only 100 bound parameters per
    // query; before either limit existed, a first pair with 100+ rows of history 500'd the
    // sync endpoint outright. These cover the client half of that fix, mirroring the Kotlin
    // `SyncSessionTest` cases of the same names.

    private func seedProgress(_ count: Int, updatedAt: (Int) -> Int64) throws {
        for i in 0..<count {
            try store.put(PlaybackProgress(
                queueKey: "show:seed-\(i)", title: "t", subtitle: "s", trackIndex: 0,
                positionMs: 0, trackTitle: "Track", updatedAt: updatedAt(i), artist: "Phish"
            ))
        }
    }

    private func pushedKeyCount(_ body: String) -> Int {
        body.components(separatedBy: "\"queueKey\"").count - 1
    }

    func testABacklogOverTheBatchSizeIsPushedAcrossSeveralRequests() async throws {
        try await claim()
        try seedProgress(950) { 1_000 + Int64($0) }
        server.enqueue(#"{"seq":1,"changes":[]}"#)
        server.enqueue(#"{"seq":2,"changes":[]}"#)
        server.enqueue(#"{"seq":3,"changes":[]}"#)

        try await session.sync(store)

        // 400 + 400 + 150, then the loop stops because the last batch was short.
        XCTAssertEqual(400, pushedKeyCount(server.takeRequest()!.bodyString ?? ""))
        XCTAssertEqual(400, pushedKeyCount(server.takeRequest()!.bodyString ?? ""))
        XCTAssertEqual(150, pushedKeyCount(server.takeRequest()!.bodyString ?? ""))
    }

    func testABatchBoundaryNeverSplitsRowsSharingOneUpdatedAt() async throws {
        try await claim()
        // Sorted ascending this lays out as 1_000..1_379, then forty rows all on 1_380, then
        // 1_381..1_460 — so the shared-timestamp run straddles the 400-row boundary. Splitting
        // it would advance the watermark past 1_380 and `changedSince` is strictly `>`, so the
        // leftovers would never be offered again: a silent lost write.
        try seedProgress(500) { i in
            if i < 380 { return 1_000 + Int64(i) }
            if i < 420 { return 1_380 }
            return 1_381 + Int64(i - 420)
        }
        server.enqueue(#"{"seq":1,"changes":[]}"#)
        server.enqueue(#"{"seq":2,"changes":[]}"#)

        try await session.sync(store)

        let first = pushedKeyCount(server.takeRequest()!.bodyString ?? "")
        let second = pushedKeyCount(server.takeRequest()!.bodyString ?? "")
        // Trimmed back off the shared-timestamp run rather than cutting through it, and
        // everything still reaches the server across the two pushes: nothing was dropped.
        XCTAssertEqual(380, first)
        XCTAssertEqual(500, first + second)
    }

    func testASingleUpdatedAtBiggerThanTheBatchIsSentWholeRatherThanStalling() async throws {
        try await claim()
        // 450 rows on one millisecond: trimming to the run boundary would empty the batch, so
        // the run goes out whole — still under the server's 500 cap.
        try seedProgress(450) { _ in 3_000 }
        server.enqueue(#"{"seq":1,"changes":[]}"#)

        try await session.sync(store)

        XCTAssertEqual(450, pushedKeyCount(server.takeRequest()!.bodyString ?? ""))
        XCTAssertNil(server.takeRequest())
    }

    func testResponseSkippedKeysDefaultsToEmptyAndDecodesWhenPresent() throws {
        let withoutSkipped = try JSONDecoder().decode(SyncResponse.self, from: Data(#"{"seq":1,"changes":[]}"#.utf8))
        XCTAssertEqual([], withoutSkipped.skippedKeys)

        let withSkipped = try JSONDecoder().decode(SyncResponse.self, from: Data(#"{"seq":2,"changes":[],"skippedKeys":["m3u:bad","show:old"]}"#.utf8))
        XCTAssertEqual(["m3u:bad", "show:old"], withSkipped.skippedKeys)
    }

    func testSkippedKeysInSyncResponseLogsWarningAdvancesWatermarksAndDoesNotResend() async throws {
        let diagDir = FileManager.default.temporaryDirectory.appendingPathComponent("sync-skipped-\(UUID().uuidString)")
        let log = DiagnosticsLog(directory: diagDir)
        let previousLog = Diagnostics.log
        Diagnostics.log = log
        defer {
            Diagnostics.log = previousLog
            try? FileManager.default.removeItem(at: diagDir)
        }

        try await claim()
        try store.put(PlaybackProgress(
            queueKey: "m3u:bad", title: "Bad M3U", subtitle: "s", trackIndex: 0,
            positionMs: 100, trackTitle: "Track", updatedAt: 5_000, finished: false,
            dismissed: false, artist: "M3U"
        ))
        server.enqueue(#"{"seq":7,"changes":[],"skippedKeys":["m3u:bad"]}"#)

        try await session.sync(store)
        _ = server.takeRequest()

        log.flush()
        let logText = log.exportText()
        XCTAssertTrue(logText.contains("sync.skipped"), "expected sync.skipped in log: \(logText)")
        XCTAssertTrue(logText.contains("count=1"), "expected count=1 in log: \(logText)")
        XCTAssertTrue(logText.contains("keys=m3u:bad"), "expected keys=m3u:bad in log: \(logText)")

        let reloadedTokens = SyncTokenStore(keychain: InMemoryKeychain(), defaults: UserDefaults(suiteName: suiteName)!)
        XCTAssertEqual(7, reloadedTokens.lastSeq)
        XCTAssertEqual(5_000, reloadedTokens.lastPushWatermark)

        // Subsequent sync pushes new local changes without re-sending the skipped row.
        try store.put(PlaybackProgress(
            queueKey: "show:1997-11-17", title: "Good Show", subtitle: "s", trackIndex: 0,
            positionMs: 200, trackTitle: "Tweezer", updatedAt: 6_000, finished: false,
            dismissed: false, artist: "Phish"
        ))
        server.enqueue(#"{"seq":8,"changes":[]}"#)

        try await session.sync(store)
        let secondBody = server.takeRequest()!.bodyString ?? ""
        XCTAssertTrue(secondBody.contains(#""since":7"#), secondBody)
        XCTAssertTrue(secondBody.contains(#""queueKey":"show:1997-11-17""#), secondBody)
        XCTAssertFalse(secondBody.contains(#"m3u:bad"#), "skipped row should not be re-sent: \(secondBody)")
    }

    private struct SyncMergeCase: Decodable {
        let name: String
        let local: SyncProgressWire?
        let pulled: SyncProgressWire
        let expected: SyncProgressWire
    }

    func testSharedLWWMergeCasesAgreeWithExpectedWinner() throws {
        let data = try fixtureData("sync_merge_cases.json")
        let cases = try JSONDecoder().decode([SyncMergeCase].self, from: data)
        XCTAssertFalse(cases.isEmpty)

        for mergeCase in cases {
            let caseStore = try ProgressStore.inMemory()
            if let local = mergeCase.local {
                try caseStore.put(local.toEntity())
            }
            try caseStore.applyFromSync(mergeCase.pulled.toEntity())
            let actual = try caseStore.changedSince(0).first
            XCTAssertEqual(actual, mergeCase.expected.toEntity(), mergeCase.name)
        }
    }

    func testGenericChunkToPushPreservesRunBoundariesAcrossTypes() {
        let shows = (0..<420).map { i in
            FavoriteShowSyncRow(
                showKey: "phish/2020-01-\(i)",
                artistKey: "phish",
                artistName: "Phish",
                date: "2020-01-01",
                updatedAt: i < 390 ? Int64(i) : 390
            )
        }
        let showChunk = SyncSession.chunkToPush(shows, updatedAt: \.updatedAt)
        XCTAssertEqual(390, showChunk.count)

        let artists = (0..<420).map { i in
            FavoriteArtistSyncRow(artistKey: "artist-\(i)", updatedAt: Int64(i))
        }
        let artistChunk = SyncSession.chunkToPush(artists, updatedAt: \.updatedAt)
        XCTAssertEqual(400, artistChunk.count)

        let likes = (0..<420).map { i in
            LikedTrackRecord(
                trackId: "track-\(i)",
                backend: "relisten",
                showDate: "1997-11-22",
                title: "Tweezer",
                durationMs: 1000,
                updatedAt: Int64(i)
            )
        }
        let likeChunk = SyncSession.chunkToPush(likes) { $0.updatedAt ?? 0 }
        XCTAssertEqual(400, likeChunk.count)

        let externals = (0..<420).map { i in
            ExternalSourceRecord(
                queueKey: "archive:item-\(i)",
                kind: "archive",
                value: "item-\(i)",
                title: "Item \(i)",
                saved: true,
                addedAt: Int64(i),
                updatedAt: Int64(i)
            )
        }
        let externalChunk = SyncSession.chunkToPush(externals, updatedAt: \.updatedAt)
        XCTAssertEqual(400, externalChunk.count)
    }
}

final class PeriodicSyncPolicyTests: XCTestCase {
    func testSyncsOnlyWhileTheAppIsActive() {
        XCTAssertTrue(PeriodicSyncPolicy.shouldSync(appIsActive: true))
        XCTAssertFalse(PeriodicSyncPolicy.shouldSync(appIsActive: false))
    }
}

final class NowPlayingSyncPolicyRemoteNewerWhilePausedTests: XCTestCase {
    private func remote(index: Int = 2, pos: Int64 = 9_000) -> PlaybackProgress {
        PlaybackProgress(queueKey: "show:1997-11-17", title: "t", subtitle: "s", artUrl: nil,
            trackIndex: index, positionMs: pos, trackTitle: "Tweezer", updatedAt: 5_000, finished: false,
            dismissed: false, artist: "Phish", deletedAt: nil)
    }

    func testRemoteNewerWhilePausedUpdatesNowPlayingEvenForTheSameShow() {
        // Same show loaded paused at an older spot: the store's stamp already equals the
        // remote's after the pull, so only the loaded state can tell it moved.
        XCTAssertTrue(NowPlayingSyncPolicy.shouldApply(playerIsActive: false, loadedQueueKey: "show:1997-11-17",
            loadedTrackIndex: 0, loadedPositionMs: 0, remote: remote()))
        XCTAssertTrue(NowPlayingSyncPolicy.shouldApply(playerIsActive: false, loadedQueueKey: "show:other",
            loadedTrackIndex: 2, loadedPositionMs: 9_000, remote: remote()))
        XCTAssertTrue(NowPlayingSyncPolicy.shouldApply(playerIsActive: false, loadedQueueKey: nil,
            loadedTrackIndex: nil, loadedPositionMs: 0, remote: remote()))
    }

    func testActivePlaybackIsNeverYankedAndAlreadyShownIsLeftAlone() {
        XCTAssertFalse(NowPlayingSyncPolicy.shouldApply(playerIsActive: true, loadedQueueKey: nil,
            loadedTrackIndex: nil, loadedPositionMs: 0, remote: remote()))
        XCTAssertFalse(NowPlayingSyncPolicy.shouldApply(playerIsActive: false, loadedQueueKey: "show:1997-11-17",
            loadedTrackIndex: 2, loadedPositionMs: 9_500, remote: remote()))
    }
}

final class SyncWireContractTests: XCTestCase {
    private struct ContractFixture: Decodable {
        let request: SyncRequest
        let response: SyncResponse
    }

    func testSyncContractV1RoundTripsRequestAndResponseWithZeroDroppedFields() throws {
        let data = try fixtureData("sync_contract_v1.json")
        let rawRoot = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rawRequest = try XCTUnwrap(rawRoot["request"] as? NSDictionary)
        let rawResponse = try XCTUnwrap(rawRoot["response"] as? NSDictionary)

        let decoded = try JSONDecoder().decode(ContractFixture.self, from: data)

        let encoder = JSONEncoder()
        let reencodedRequestData = try encoder.encode(decoded.request)
        let reencodedRequest = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: reencodedRequestData) as? NSDictionary
        )
        XCTAssertEqual(reencodedRequest, rawRequest)

        let reencodedResponseData = try encoder.encode(decoded.response)
        let reencodedResponse = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: reencodedResponseData) as? NSDictionary
        )
        XCTAssertEqual(reencodedResponse, rawResponse)
    }
}
