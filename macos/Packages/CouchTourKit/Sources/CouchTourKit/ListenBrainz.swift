import Foundation

// ListenBrainz core (D386): counting rule, payload, persistent retry queue, HTTP client, token store.
// Pure logic; nothing here is wired to playback or settings yet.

public enum ListenBrainzConstants {
    public static let thresholdMs: Int64 = 30_000
    public static let queueCap: Int = 5_000
    public static let importBatch: Int = 100
    public static let backoffBaseSeconds: TimeInterval = 30
    public static let backoffMaxSeconds: TimeInterval = 3_600
    public static let baseURL = URL(string: "https://api.listenbrainz.org")!
}

/// One counted play, ready to submit. `id` is `<queueKey or track id>|<listenedAt>`.
public struct PendingListen: Codable, Equatable, Sendable {
    public let id: String
    public let listenedAt: Int64
    public let artistName: String
    public let trackName: String
    public let releaseName: String
    public let source: String
    public let showDate: String?
    public let durationMs: Int64?
    public let trackNumber: Int?
    public let musicServiceName: String?
    public let clientVersion: String

    public init(
        id: String,
        listenedAt: Int64,
        artistName: String,
        trackName: String,
        releaseName: String,
        source: String,
        showDate: String? = nil,
        durationMs: Int64? = nil,
        trackNumber: Int? = nil,
        musicServiceName: String? = nil,
        clientVersion: String = ""
    ) {
        self.id = id
        self.listenedAt = listenedAt
        self.artistName = artistName
        self.trackName = trackName
        self.releaseName = releaseName
        self.source = source
        self.showDate = showDate
        self.durationMs = durationMs
        self.trackNumber = trackNumber
        self.musicServiceName = musicServiceName
        self.clientVersion = clientVersion
    }
}

/// Metadata the tracker copies into the listen it emits. `id` is the queue key or track id.
public struct ListenTrackInfo: Equatable, Sendable {
    public let id: String
    public let artistName: String
    public let trackName: String
    public let showDate: String?
    public let venue: String?
    public let source: String
    public let durationMs: Int64?
    public let trackNumber: Int?
    public let musicServiceName: String?
    public let clientVersion: String

    public init(
        id: String,
        artistName: String,
        trackName: String,
        showDate: String?,
        venue: String?,
        source: String,
        durationMs: Int64? = nil,
        trackNumber: Int? = nil,
        musicServiceName: String? = nil,
        clientVersion: String = ""
    ) {
        self.id = id
        self.artistName = artistName
        self.trackName = trackName
        self.showDate = showDate
        self.venue = venue
        self.source = source
        self.durationMs = durationMs
        self.trackNumber = trackNumber
        self.musicServiceName = musicServiceName
        self.clientVersion = clientVersion
    }
}

/// Counts a play once accumulated *played* time reaches 30 s. Time is summed between
/// consecutive ticks that were both playing, so seeks add nothing and pauses stop the
/// clock (D47's approach). Emits at most one listen per `trackStarted`; a repeat play
/// calls `trackStarted` again and counts again. Tracks known to be shorter than 30 s
/// never count.
public final class ListenTracker {
    private let clock: @Sendable () -> Date
    private var info: ListenTrackInfo?
    private var startedAtEpochSec: Int64 = 0
    private var accumulatedMs: Int64 = 0
    private var lastTick: Date?
    private var emitted = false

    public init(clock: @escaping @Sendable () -> Date = { Date() }) {
        self.clock = clock
    }

    public func trackStarted(_ track: ListenTrackInfo, startedAt: Date? = nil) {
        let start = startedAt ?? clock()
        info = track
        startedAtEpochSec = Int64(start.timeIntervalSince1970)
        accumulatedMs = 0
        lastTick = nil
        emitted = false
    }

    /// Returns the listen the first time the 30 s threshold is crossed, else `nil`.
    public func tick(isPlaying: Bool, now: Date? = nil) -> PendingListen? {
        guard let track = info else { return nil }
        let current = now ?? clock()
        let previous = lastTick
        lastTick = isPlaying ? current : nil
        guard isPlaying, let previous, !emitted else { return nil }

        let deltaMs = Int64((max(0, current.timeIntervalSince(previous)) * 1000).rounded())
        accumulatedMs += deltaMs
        guard accumulatedMs >= ListenBrainzConstants.thresholdMs else { return nil }
        if let durationMs = track.durationMs, durationMs < ListenBrainzConstants.thresholdMs {
            return nil
        }

        emitted = true
        let trimmedVenue = track.venue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyVenue = (trimmedVenue?.isEmpty == false) ? trimmedVenue : nil
        let releaseName = [track.showDate, nonEmptyVenue].compactMap { $0 }.joined(separator: " ")

        return PendingListen(
            id: "\(track.id)|\(startedAtEpochSec)",
            listenedAt: startedAtEpochSec,
            artistName: track.artistName,
            trackName: track.trackName,
            releaseName: releaseName,
            source: track.source,
            showDate: track.showDate,
            durationMs: track.durationMs,
            trackNumber: track.trackNumber,
            musicServiceName: track.musicServiceName,
            clientVersion: track.clientVersion
        )
    }

    public func trackEnded() {
        info = nil
        accumulatedMs = 0
        lastTick = nil
        emitted = false
    }
}

/// ListenBrainz `/1/submit-listens` JSON payload.
public struct ListenBrainzPayload: Codable, Equatable, Sendable {
    public enum ListenType: String, Codable, Sendable {
        case single
        case `import`
    }

    public struct AdditionalInfo: Codable, Equatable, Sendable {
        public let submissionClient: String
        public let submissionClientVersion: String
        public let musicServiceName: String?
        public let source: String
        public let showDate: String?
        public let durationMs: Int64?
        public let trackNumber: Int?

        enum CodingKeys: String, CodingKey {
            case submissionClient = "submission_client"
            case submissionClientVersion = "submission_client_version"
            case musicServiceName = "music_service_name"
            case source
            case showDate = "show_date"
            case durationMs = "duration_ms"
            case trackNumber = "tracknumber"
        }
    }

    public struct TrackMetadata: Codable, Equatable, Sendable {
        public let artistName: String
        public let trackName: String
        public let releaseName: String
        public let additionalInfo: AdditionalInfo

        enum CodingKeys: String, CodingKey {
            case artistName = "artist_name"
            case trackName = "track_name"
            case releaseName = "release_name"
            case additionalInfo = "additional_info"
        }
    }

    public struct Item: Codable, Equatable, Sendable {
        public let listenedAt: Int64
        public let trackMetadata: TrackMetadata

        enum CodingKeys: String, CodingKey {
            case listenedAt = "listened_at"
            case trackMetadata = "track_metadata"
        }
    }

    public let listenType: ListenType
    public let payload: [Item]

    enum CodingKeys: String, CodingKey {
        case listenType = "listen_type"
        case payload
    }

    public init(listenType: ListenType, listens: [PendingListen]) {
        self.listenType = listenType
        self.payload = listens.prefix(ListenBrainzConstants.importBatch).map { listen in
            Item(
                listenedAt: listen.listenedAt,
                trackMetadata: TrackMetadata(
                    artistName: listen.artistName,
                    trackName: listen.trackName,
                    releaseName: listen.releaseName,
                    additionalInfo: AdditionalInfo(
                        submissionClient: "Couch Tour",
                        submissionClientVersion: listen.clientVersion,
                        musicServiceName: listen.musicServiceName,
                        source: listen.source,
                        showDate: listen.showDate,
                        durationMs: listen.durationMs,
                        trackNumber: listen.trackNumber
                    )
                )
            )
        }
    }
}

/// JSON-file-backed queue (own file, no GRDB schema). Atomic writes; `enqueue` is idempotent.
public final class ListenQueue: @unchecked Sendable {
    private let fileURL: URL
    private let cap: Int
    private let lock = NSLock()
    private var entries: [PendingListen] = []

    public init(fileURL: URL, cap: Int = ListenBrainzConstants.queueCap) {
        self.fileURL = fileURL
        self.cap = cap
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([PendingListen].self, from: data) {
            self.entries = decoded
        }
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    @discardableResult
    public func enqueue(_ listen: PendingListen) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if entries.contains(where: { $0.id == listen.id }) {
            return false
        }
        entries.append(listen)
        if entries.count > cap {
            entries.removeFirst(entries.count - cap)
        }
        persistLocked()
        return true
    }

    public func peekBatch(max: Int = ListenBrainzConstants.importBatch) -> [PendingListen] {
        lock.lock()
        defer { lock.unlock() }
        return Array(entries.prefix(max))
    }

    public func remove(ids: [String]) {
        let idSet = Set(ids)
        lock.lock()
        defer { lock.unlock() }
        let before = entries.count
        entries.removeAll { idSet.contains($0.id) }
        if entries.count != before {
            persistLocked()
        }
    }

    private func persistLocked() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

public enum SubmitResult: Equatable, Sendable {
    case ok
    case retry(after: TimeInterval?)
    case unauthorized
    case rejected(statusCode: Int)
}

public enum TokenCheckResult: Equatable, Sendable {
    case valid(userName: String)
    case invalid
    case failed(String)
}

public final class ListenBrainzClient: Sendable {
    private let baseURL: URL
    private let session: URLSession

    public init(baseURL: URL = ListenBrainzConstants.baseURL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    public func submit(_ payload: ListenBrainzPayload, token: String) async -> SubmitResult {
        guard let body = try? JSONEncoder().encode(payload) else {
            return .rejected(statusCode: 0)
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("1/submit-listens"))
        request.httpMethod = "POST"
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .retry(after: nil)
            }
            switch http.statusCode {
            case 200:
                return .ok
            case 401:
                return .unauthorized
            case 429:
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After")
                    .flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
                    .map { max(0, $0) }
                return .retry(after: retryAfter)
            case 500...599:
                return .retry(after: nil)
            default:
                return .rejected(statusCode: http.statusCode)
            }
        } catch {
            return .retry(after: nil)
        }
    }

    public func validateToken(token: String) async -> TokenCheckResult {
        var request = URLRequest(url: baseURL.appendingPathComponent("1/validate-token"))
        request.httpMethod = "GET"
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failed("invalid response")
            }
            guard (200...299).contains(http.statusCode) else {
                return .invalid
            }
            struct ValidateResponse: Decodable {
                let valid: Bool?
                let user_name: String?
            }
            guard let decoded = try? JSONDecoder().decode(ValidateResponse.self, from: data) else {
                return .failed("unreadable response")
            }
            if decoded.valid == true, let userName = decoded.user_name {
                return .valid(userName: userName)
            }
            return .invalid
        } catch {
            return .failed(String(describing: type(of: error)))
        }
    }
}

public struct DrainOutcome: Equatable, Sendable {
    public let submitted: Int
    public let tokenInvalid: Bool
    /// Delay before the next attempt; 0 means the queue is empty or nothing to retry.
    public let nextDelaySeconds: TimeInterval

    public init(submitted: Int, tokenInvalid: Bool, nextDelaySeconds: TimeInterval) {
        self.submitted = submitted
        self.tokenInvalid = tokenInvalid
        self.nextDelaySeconds = nextDelaySeconds
    }
}

public func nextBackoffSeconds(_ previous: TimeInterval) -> TimeInterval {
    if previous <= 0 { return ListenBrainzConstants.backoffBaseSeconds }
    return min(previous * 2, ListenBrainzConstants.backoffMaxSeconds)
}

/// Submits queued listens until empty or a retryable failure. `previousBackoff` is the
/// delay returned by the last failed drain (0 after a success). Never logs the token.
public func drainOnce(
    queue: ListenQueue,
    client: ListenBrainzClient,
    token: String,
    previousBackoff: TimeInterval = 0,
    diagnostics: DiagnosticsLog? = nil
) async -> DrainOutcome {
    var submitted = 0
    while true {
        let batch = queue.peekBatch(max: ListenBrainzConstants.importBatch)
        if batch.isEmpty {
            return DrainOutcome(submitted: submitted, tokenInvalid: false, nextDelaySeconds: 0)
        }
        let listenType: ListenBrainzPayload.ListenType = batch.count == 1 ? .single : .import
        let payload = ListenBrainzPayload(listenType: listenType, listens: batch)
        switch await client.submit(payload, token: token) {
        case .ok:
            queue.remove(ids: batch.map(\.id))
            submitted += batch.count
        case .retry(let after):
            let delay = max(nextBackoffSeconds(previousBackoff), after ?? 0)
            return DrainOutcome(submitted: submitted, tokenInvalid: false, nextDelaySeconds: delay)
        case .unauthorized:
            return DrainOutcome(submitted: submitted, tokenInvalid: true, nextDelaySeconds: 0)
        case .rejected(let code):
            if batch.count == 1 {
                diagnostics?.log(.warn, "listenbrainz.rejected", [("id", batch[0].id), ("status", "\(code)")])
                queue.remove(ids: [batch[0].id])
            } else {
                // One bad entry would poison the whole import; find it one by one.
                for listen in batch {
                    let singlePayload = ListenBrainzPayload(listenType: .single, listens: [listen])
                    switch await client.submit(singlePayload, token: token) {
                    case .ok:
                        queue.remove(ids: [listen.id])
                        submitted += 1
                    case .rejected(let singleCode):
                        diagnostics?.log(.warn, "listenbrainz.rejected", [("id", listen.id), ("status", "\(singleCode)")])
                        queue.remove(ids: [listen.id])
                    case .retry(let after):
                        let delay = max(nextBackoffSeconds(previousBackoff), after ?? 0)
                        return DrainOutcome(submitted: submitted, tokenInvalid: false, nextDelaySeconds: delay)
                    case .unauthorized:
                        return DrainOutcome(submitted: submitted, tokenInvalid: true, nextDelaySeconds: 0)
                    }
                }
            }
        }
    }
}

/// Keychain-backed store for the user's ListenBrainz token (`dev.mike.couchtour.listenbrainz`).
public final class ListenBrainzTokenStore {
    private let keychain: KeychainStoring
    private var memoryToken: String?

    private enum Key {
        static let token = "listenbrainz.token"
    }

    public init(keychain: KeychainStoring = SystemKeychain(service: "dev.mike.couchtour.listenbrainz")) {
        self.keychain = keychain
        self.memoryToken = keychain.get(forKey: Key.token)
    }

    public var token: String? {
        get { keychain.get(forKey: Key.token) ?? memoryToken }
        set {
            memoryToken = newValue
            keychain.set(newValue, forKey: Key.token)
        }
    }

    public func clear() {
        memoryToken = nil
        keychain.set(nil, forKey: Key.token)
    }
}
