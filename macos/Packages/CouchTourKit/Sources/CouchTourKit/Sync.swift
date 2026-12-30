import Foundation

// Port of Sync.kt for the sync backend (sync/, D119-D127) at
// https://couch-tour-sync.mkastellec.workers.dev. Field names and shapes mirror
// sync/src/types.ts's ProgressFields exactly, same contract both clients and the Worker
// share.
//
// D103's Swift trap applies throughout: synthesized `Decodable` does NOT apply a property's
// default when a JSON key is simply absent, unlike kotlinx.serialization on the Android side.
// Every type below with an optional-looking field carries a hand-written `init(from decoder:)`.

public struct SyncProgressWire: Codable, Equatable {
    public let queueKey: String
    public let title: String
    public let subtitle: String
    public let artUrl: String?
    public let trackIndex: Int
    public let positionMs: Int64
    public let trackTitle: String
    public let updatedAt: Int64
    public let finished: Bool
    public let dismissed: Bool
    public let artist: String
    public let deletedAt: Int64?

    enum CodingKeys: String, CodingKey {
        case queueKey, title, subtitle, artUrl, trackIndex, positionMs, trackTitle
        case updatedAt, finished, dismissed, artist, deletedAt
    }

    public init(
        queueKey: String, title: String, subtitle: String, artUrl: String? = nil, trackIndex: Int,
        positionMs: Int64, trackTitle: String, updatedAt: Int64, finished: Bool, dismissed: Bool,
        artist: String, deletedAt: Int64? = nil
    ) {
        self.queueKey = queueKey
        self.title = title
        self.subtitle = subtitle
        self.artUrl = artUrl
        self.trackIndex = trackIndex
        self.positionMs = positionMs
        self.trackTitle = trackTitle
        self.updatedAt = updatedAt
        self.finished = finished
        self.dismissed = dismissed
        self.artist = artist
        self.deletedAt = deletedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        queueKey = try c.decode(String.self, forKey: .queueKey)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decode(String.self, forKey: .subtitle)
        artUrl = try c.decodeIfPresent(String.self, forKey: .artUrl)
        trackIndex = try c.decode(Int.self, forKey: .trackIndex)
        positionMs = try c.decode(Int64.self, forKey: .positionMs)
        trackTitle = try c.decode(String.self, forKey: .trackTitle)
        updatedAt = try c.decode(Int64.self, forKey: .updatedAt)
        finished = try c.decode(Bool.self, forKey: .finished)
        dismissed = try c.decode(Bool.self, forKey: .dismissed)
        artist = try c.decode(String.self, forKey: .artist)
        deletedAt = try c.decodeIfPresent(Int64.self, forKey: .deletedAt)
    }

    /// Hand-written rather than synthesized so nil optionals are sent as explicit `null`
    /// instead of being dropped: Swift's synthesized `encode(to:)` uses `encodeIfPresent`
    /// for Optionals, which omits the key entirely. The server treats a missing key and an
    /// explicit null the same way now, but sending the documented shape keeps the wire format
    /// identical to Android's and to `ProgressFields` in sync/src/types.ts.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(queueKey, forKey: .queueKey)
        try c.encode(title, forKey: .title)
        try c.encode(subtitle, forKey: .subtitle)
        try c.encode(artUrl, forKey: .artUrl)
        try c.encode(trackIndex, forKey: .trackIndex)
        try c.encode(positionMs, forKey: .positionMs)
        try c.encode(trackTitle, forKey: .trackTitle)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(finished, forKey: .finished)
        try c.encode(dismissed, forKey: .dismissed)
        try c.encode(artist, forKey: .artist)
        try c.encode(deletedAt, forKey: .deletedAt)
    }
}

public struct SyncFavoriteArtistWire: Codable, Equatable {
    public let artistKey: String
    public let updatedAt: Int64
    public let deletedAt: Int64?

    enum CodingKeys: String, CodingKey { case artistKey, updatedAt, deletedAt }

    public init(artistKey: String, updatedAt: Int64, deletedAt: Int64? = nil) {
        self.artistKey = artistKey
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        artistKey = try c.decode(String.self, forKey: .artistKey)
        updatedAt = try c.decode(Int64.self, forKey: .updatedAt)
        deletedAt = try c.decodeIfPresent(Int64.self, forKey: .deletedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(artistKey, forKey: .artistKey)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(deletedAt, forKey: .deletedAt)
    }
}

public struct SyncFavoriteShowWire: Codable, Equatable {
    public let showKey: String
    public let artistKey: String
    public let artistName: String
    public let date: String
    public let venue: String?
    public let location: String?
    public let updatedAt: Int64
    public let deletedAt: Int64?

    enum CodingKeys: String, CodingKey {
        case showKey, artistKey, artistName, date, venue, location, updatedAt, deletedAt
    }

    public init(
        showKey: String, artistKey: String, artistName: String, date: String,
        venue: String? = nil, location: String? = nil, updatedAt: Int64, deletedAt: Int64? = nil
    ) {
        self.showKey = showKey
        self.artistKey = artistKey
        self.artistName = artistName
        self.date = date
        self.venue = venue
        self.location = location
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        showKey = try c.decode(String.self, forKey: .showKey)
        artistKey = try c.decode(String.self, forKey: .artistKey)
        artistName = try c.decode(String.self, forKey: .artistName)
        date = try c.decode(String.self, forKey: .date)
        venue = try c.decodeIfPresent(String.self, forKey: .venue)
        location = try c.decodeIfPresent(String.self, forKey: .location)
        updatedAt = try c.decode(Int64.self, forKey: .updatedAt)
        deletedAt = try c.decodeIfPresent(Int64.self, forKey: .deletedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(showKey, forKey: .showKey)
        try c.encode(artistKey, forKey: .artistKey)
        try c.encode(artistName, forKey: .artistName)
        try c.encode(date, forKey: .date)
        try c.encode(venue, forKey: .venue)
        try c.encode(location, forKey: .location)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(deletedAt, forKey: .deletedAt)
    }
}

/// Wire shape of an opened archive.org item or M3U (#1086); mirrors `ExternalSourceFields` in
/// sync/src/types.ts. Syncing it lets another device turn an `m3u:<sha256>` progress key back
/// into its URL.
public struct SyncExternalSourceWire: Codable, Equatable {
    public let queueKey: String
    public let kind: String
    public let value: String
    public let title: String
    public let saved: Bool
    public let addedAt: Int64
    public let updatedAt: Int64
    public let deletedAt: Int64?

    enum CodingKeys: String, CodingKey { case queueKey, kind, value, title, saved, addedAt, updatedAt, deletedAt }

    public init(queueKey: String, kind: String, value: String, title: String, saved: Bool, addedAt: Int64, updatedAt: Int64, deletedAt: Int64?) {
        self.queueKey = queueKey
        self.kind = kind
        self.value = value
        self.title = title
        self.saved = saved
        self.addedAt = addedAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    /// `deletedAt` is always written, as an explicit null when live, like the other wires.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(queueKey, forKey: .queueKey)
        try c.encode(kind, forKey: .kind)
        try c.encode(value, forKey: .value)
        try c.encode(title, forKey: .title)
        try c.encode(saved, forKey: .saved)
        try c.encode(addedAt, forKey: .addedAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(deletedAt, forKey: .deletedAt)
    }
}

public struct SyncLikedTrackWire: Codable, Equatable {
    public let trackKey: String
    public let backend: String
    public let title: String
    public let showDate: String
    public let artistName: String
    public let artistSlug: String?
    public let recordingId: String?
    public let venueName: String?
    public let durationMs: Int64
    public let artUrl: String?
    public let streamUrl: String?
    public let sourceUrl: String?
    public let sourceTitle: String?
    public let likedAt: Int64
    public let updatedAt: Int64
    public let deletedAt: Int64?

    enum CodingKeys: String, CodingKey {
        case trackKey, backend, title, showDate, artistName, artistSlug, recordingId, venueName
        case durationMs, artUrl, streamUrl, sourceUrl, sourceTitle, likedAt, updatedAt, deletedAt
    }

    public init(
        trackKey: String, backend: String, title: String, showDate: String, artistName: String,
        artistSlug: String? = nil, recordingId: String? = nil, venueName: String? = nil,
        durationMs: Int64, artUrl: String? = nil, streamUrl: String? = nil,
        sourceUrl: String? = nil, sourceTitle: String? = nil,
        likedAt: Int64, updatedAt: Int64, deletedAt: Int64? = nil
    ) {
        self.trackKey = trackKey
        self.backend = backend
        self.title = title
        self.showDate = showDate
        self.artistName = artistName
        self.artistSlug = artistSlug
        self.recordingId = recordingId
        self.venueName = venueName
        self.durationMs = durationMs
        self.artUrl = artUrl
        self.streamUrl = streamUrl
        self.sourceUrl = sourceUrl
        self.sourceTitle = sourceTitle
        self.likedAt = likedAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trackKey = try c.decode(String.self, forKey: .trackKey)
        backend = try c.decode(String.self, forKey: .backend)
        title = try c.decode(String.self, forKey: .title)
        showDate = try c.decode(String.self, forKey: .showDate)
        artistName = try c.decode(String.self, forKey: .artistName)
        artistSlug = try c.decodeIfPresent(String.self, forKey: .artistSlug)
        recordingId = try c.decodeIfPresent(String.self, forKey: .recordingId)
        venueName = try c.decodeIfPresent(String.self, forKey: .venueName)
        durationMs = try c.decode(Int64.self, forKey: .durationMs)
        artUrl = try c.decodeIfPresent(String.self, forKey: .artUrl)
        streamUrl = try c.decodeIfPresent(String.self, forKey: .streamUrl)
        sourceUrl = try c.decodeIfPresent(String.self, forKey: .sourceUrl)
        sourceTitle = try c.decodeIfPresent(String.self, forKey: .sourceTitle)
        likedAt = try c.decode(Int64.self, forKey: .likedAt)
        updatedAt = try c.decode(Int64.self, forKey: .updatedAt)
        deletedAt = try c.decodeIfPresent(Int64.self, forKey: .deletedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(trackKey, forKey: .trackKey)
        try c.encode(backend, forKey: .backend)
        try c.encode(title, forKey: .title)
        try c.encode(showDate, forKey: .showDate)
        try c.encode(artistName, forKey: .artistName)
        try c.encode(artistSlug, forKey: .artistSlug)
        try c.encode(recordingId, forKey: .recordingId)
        try c.encode(venueName, forKey: .venueName)
        try c.encode(durationMs, forKey: .durationMs)
        try c.encode(artUrl, forKey: .artUrl)
        try c.encode(streamUrl, forKey: .streamUrl)
        try c.encode(sourceUrl, forKey: .sourceUrl)
        try c.encode(sourceTitle, forKey: .sourceTitle)
        try c.encode(likedAt, forKey: .likedAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(deletedAt, forKey: .deletedAt)
    }
}

private struct PairStartRequest: Encodable {
    let deviceName: String
    let platform: String
}

public struct PairStartResponse: Decodable {
    public let code: String
    public let expiresAt: Int64
    public let deviceId: String?
    public let deviceToken: String?

    enum CodingKeys: String, CodingKey { case code, expiresAt, deviceId, deviceToken }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(String.self, forKey: .code)
        expiresAt = try c.decode(Int64.self, forKey: .expiresAt)
        deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId)
        deviceToken = try c.decodeIfPresent(String.self, forKey: .deviceToken)
    }
}

/// Looked up server-side by the code alone (D127) — no separate pairing id, so the whole
/// thing is short enough for a human to type.
private struct PairClaimRequest: Encodable {
    let code: String
    let deviceName: String
    let platform: String
}

public struct PairClaimResponse: Decodable {
    public let deviceId: String
    public let deviceToken: String
}

internal struct SyncRequest: Codable {
    let since: Int64
    let changes: [SyncProgressWire]
    let favoriteArtistChanges: [SyncFavoriteArtistWire]
    let favoriteShowChanges: [SyncFavoriteShowWire]
    let likedTrackChanges: [SyncLikedTrackWire]
    let externalSourceChanges: [SyncExternalSourceWire]

    enum CodingKeys: String, CodingKey {
        case since, changes, favoriteArtistChanges, favoriteShowChanges, likedTrackChanges, externalSourceChanges
    }

    init(
        since: Int64,
        changes: [SyncProgressWire],
        favoriteArtistChanges: [SyncFavoriteArtistWire],
        favoriteShowChanges: [SyncFavoriteShowWire],
        likedTrackChanges: [SyncLikedTrackWire],
        externalSourceChanges: [SyncExternalSourceWire]
    ) {
        self.since = since
        self.changes = changes
        self.favoriteArtistChanges = favoriteArtistChanges
        self.favoriteShowChanges = favoriteShowChanges
        self.likedTrackChanges = likedTrackChanges
        self.externalSourceChanges = externalSourceChanges
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        since = try c.decode(Int64.self, forKey: .since)
        changes = try c.decode([SyncProgressWire].self, forKey: .changes)
        favoriteArtistChanges = try c.decodeIfPresent([SyncFavoriteArtistWire].self, forKey: .favoriteArtistChanges) ?? []
        favoriteShowChanges = try c.decodeIfPresent([SyncFavoriteShowWire].self, forKey: .favoriteShowChanges) ?? []
        likedTrackChanges = try c.decodeIfPresent([SyncLikedTrackWire].self, forKey: .likedTrackChanges) ?? []
        externalSourceChanges = try c.decodeIfPresent([SyncExternalSourceWire].self, forKey: .externalSourceChanges) ?? []
    }
}

public struct SyncResponse: Codable {
    public let seq: Int64
    public let changes: [SyncProgressWire]
    public let favoriteArtistChanges: [SyncFavoriteArtistWire]
    /// Optional on the wire so responses from a Worker predating #915 still decode.
    public let favoriteShowChanges: [SyncFavoriteShowWire]
    /// Optional on the wire so responses from a Worker predating #972 still decode.
    public let likedTrackChanges: [SyncLikedTrackWire]
    /// Optional on the wire so responses from a Worker predating #1085 still decode.
    public let externalSourceChanges: [SyncExternalSourceWire]
    /// Optional on the wire; present when the server skipped invalid or over-long rows.
    public let skippedKeys: [String]

    enum CodingKeys: String, CodingKey { case seq, changes, favoriteArtistChanges, favoriteShowChanges, likedTrackChanges, externalSourceChanges, skippedKeys }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seq = try c.decode(Int64.self, forKey: .seq)
        changes = try c.decode([SyncProgressWire].self, forKey: .changes)
        favoriteArtistChanges = try c.decodeIfPresent([SyncFavoriteArtistWire].self, forKey: .favoriteArtistChanges) ?? []
        favoriteShowChanges = try c.decodeIfPresent([SyncFavoriteShowWire].self, forKey: .favoriteShowChanges) ?? []
        likedTrackChanges = try c.decodeIfPresent([SyncLikedTrackWire].self, forKey: .likedTrackChanges) ?? []
        externalSourceChanges = try c.decodeIfPresent([SyncExternalSourceWire].self, forKey: .externalSourceChanges) ?? []
        skippedKeys = try c.decodeIfPresent([String].self, forKey: .skippedKeys) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(seq, forKey: .seq)
        try c.encode(changes, forKey: .changes)
        try c.encode(favoriteArtistChanges, forKey: .favoriteArtistChanges)
        try c.encode(favoriteShowChanges, forKey: .favoriteShowChanges)
        try c.encode(likedTrackChanges, forKey: .likedTrackChanges)
        try c.encode(externalSourceChanges, forKey: .externalSourceChanges)
        try c.encode(skippedKeys, forKey: .skippedKeys)
    }
}

public struct DeviceInfo: Decodable, Identifiable, Equatable {
    public let deviceId: String
    public let name: String
    public let platform: String
    public let createdAt: Int64
    public let lastSeenAt: Int64?
    public let isSelf: Bool

    public var id: String { deviceId }

    enum CodingKeys: String, CodingKey { case deviceId, name, platform, createdAt, lastSeenAt, isSelf }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceId = try c.decode(String.self, forKey: .deviceId)
        name = try c.decode(String.self, forKey: .name)
        platform = try c.decode(String.self, forKey: .platform)
        createdAt = try c.decode(Int64.self, forKey: .createdAt)
        lastSeenAt = try c.decodeIfPresent(Int64.self, forKey: .lastSeenAt)
        isSelf = try c.decode(Bool.self, forKey: .isSelf)
    }
}

private struct DevicesResponse: Decodable {
    let devices: [DeviceInfo]
}

private struct ErrorResponse: Decodable {
    let error: String
}

public struct SyncException: Error, LocalizedError {
    public let message: String
    public let code: Int

    public init(_ message: String, code: Int = 0) {
        self.message = message
        self.code = code
    }

    // Without this, `error.localizedDescription` falls back to Swift's generic bridged-NSError
    // text ("The operation couldn't be completed. (CouchTourKit.SyncException error 1.)") for
    // every failure alike — found live, catching a plain "incorrect code" 401 that looked
    // identical to a network failure until this was added.
    public var errorDescription: String? { message }

    public var unauthorized: Bool { code == 401 }
    public var gone: Bool { code == 410 }
}

/// Base URL resolution and configuration for sync.
public enum SyncConfig {
    public static let prodBaseURL = URL(string: "https://couch-tour-sync.mkastellec.workers.dev")!
    public static let stagingBaseURL = URL(string: "https://couch-tour-sync-staging.mkastellec.workers.dev")!

    /// Resolves the sync base URL with precedence: launch argument > environment variable > defaultBase.
    /// Empty or malformed values fall back to defaultBase.
    public static func resolveBaseURL(
        defaultBase: URL = prodBaseURL,
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let argValue = extractArg(from: arguments) {
            if let url = parseValidHttpURL(argValue) {
                return url
            }
            return defaultBase
        }
        if let envValue = environment["COUCHTOUR_SYNC_BASE_URL"] {
            if let url = parseValidHttpURL(envValue) {
                return url
            }
            return defaultBase
        }
        return defaultBase
    }

    private static func extractArg(from arguments: [String]) -> String? {
        var i = 0
        while i < arguments.count {
            let arg = arguments[i]
            if arg.hasPrefix("--sync-base-url=") {
                return String(arg.dropFirst("--sync-base-url=".count))
            } else if arg == "--sync-base-url" && i + 1 < arguments.count {
                return arguments[i + 1]
            }
            i += 1
        }
        return nil
    }

    private static func parseValidHttpURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }
}

/// Client for the sync backend. Deliberately its own `URLSession` request layer and
/// `Authorization: Bearer` scheme, separate from `PhishInAPI`/`RelistenAPI` — an unrelated
/// service with an unrelated identity.
public enum SyncAPI {
    internal static let defaultBase = SyncConfig.prodBaseURL

    /// Overridden by tests to point at a local mock server.
    public static var baseURL: URL = defaultBase

    private static let decoder = JSONDecoder()
    private static let encoder = JSONEncoder()

    private struct HTTPResult {
        let code: Int
        let data: Data
        let rotatedToken: String?
    }

    private static func path(_ segments: String...) -> URL {
        var url = baseURL
        for segment in segments { url.appendPathComponent(segment) }
        return url
    }

    private static func execute(_ request: URLRequest) async throws -> HTTPResult {
        let (data, response) = try await Diagnostics.timedCall(request) { try await URLSession.shared.data(for: request) }
        guard let http = response as? HTTPURLResponse else { throw SyncException("No HTTP response") }
        let rotated = http.value(forHTTPHeaderField: "X-Sync-Token-Rotated")
        return HTTPResult(code: http.statusCode, data: data, rotatedToken: rotated)
    }

    private static func request(_ url: URL, method: String, token: String?, body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    private static func orThrow(_ result: HTTPResult) throws -> HTTPResult {
        guard (200...299).contains(result.code) else {
            let message = (try? decoder.decode(ErrorResponse.self, from: result.data))?.error
            throw SyncException(message?.isEmpty == false ? message! : "HTTP \(result.code)", code: result.code)
        }
        return result
    }

    public static func pairStart(deviceName: String, platform: String, existingToken: String?) async throws -> PairStartResponse {
        let body = try encoder.encode(PairStartRequest(deviceName: deviceName, platform: platform))
        let result = try orThrow(try await execute(request(path("pair", "start"), method: "POST", token: existingToken, body: body)))
        return try decoder.decode(PairStartResponse.self, from: result.data)
    }

    public static func pairClaim(code: String, deviceName: String, platform: String) async throws -> PairClaimResponse {
        let body = try encoder.encode(PairClaimRequest(code: code, deviceName: deviceName, platform: platform))
        let result = try orThrow(try await execute(request(path("pair", "claim"), method: "POST", token: nil, body: body)))
        return try decoder.decode(PairClaimResponse.self, from: result.data)
    }

    /// The rotated-token half is non-nil only when the server issued a fresh one.
    public static func sync(
        token: String,
        since: Int64,
        changes: [SyncProgressWire],
        favoriteArtistChanges: [SyncFavoriteArtistWire] = [],
        favoriteShowChanges: [SyncFavoriteShowWire] = [],
        likedTrackChanges: [SyncLikedTrackWire] = [],
        externalSourceChanges: [SyncExternalSourceWire] = []
    ) async throws -> (SyncResponse, String?) {
        let body = try encoder.encode(
            SyncRequest(
                since: since, changes: changes, favoriteArtistChanges: favoriteArtistChanges,
                favoriteShowChanges: favoriteShowChanges, likedTrackChanges: likedTrackChanges,
                externalSourceChanges: externalSourceChanges)
        )
        let result = try orThrow(try await execute(request(path("sync"), method: "POST", token: token, body: body)))
        return (try decoder.decode(SyncResponse.self, from: result.data), result.rotatedToken)
    }

    /// Files a bug report via the Worker's `POST /feedback` (#902). The token is optional.
    public static func submitFeedback(_ body: Data, token: String?) async throws -> FeedbackResult {
        let result = try orThrow(try await execute(request(path("feedback"), method: "POST", token: token, body: body)))
        return try decoder.decode(FeedbackResult.self, from: result.data)
    }

    public static func devices(token: String) async throws -> [DeviceInfo] {
        let result = try orThrow(try await execute(request(path("devices"), method: "GET", token: token)))
        return try decoder.decode(DevicesResponse.self, from: result.data).devices
    }

    public static func revokeDevice(token: String, deviceId: String) async throws {
        _ = try orThrow(try await execute(request(path("devices", deviceId), method: "DELETE", token: token)))
    }
}

/// Encrypted-token-adjacent storage for the sync device token: the token itself lives in
/// Keychain (see `KeychainStoring`); the sync cursors are plain, non-sensitive integers in
/// `UserDefaults`. Its own store, not shared with any phish.in credential — pairing and
/// signing out of phish.in are unrelated.
public final class SyncTokenStore {
    private let keychain: KeychainStoring
    private let defaults: UserDefaults

    private enum Key {
        static let deviceToken = "sync.deviceToken"
        static let deviceId = "sync.deviceId"
        static let tokenHost = "sync.tokenHost"
        static let lastSeq = "sync.lastSeq"
        static let lastPushWatermark = "sync.lastPushWatermark"
        static let lastFavoritesPushWatermark = "sync.lastFavoritesPushWatermark"
        static let lastFavoriteShowsPushWatermark = "sync.lastFavoriteShowsPushWatermark"
        static let lastLikedTracksPushWatermark = "sync.lastLikedTracksPushWatermark"
        static let lastExternalSourcesPushWatermark = "sync.lastExternalSourcesPushWatermark"
        static let lastSyncedAt = "sync.lastSyncedAt"
    }

    public init(keychain: KeychainStoring = SystemKeychain(), defaults: UserDefaults = .standard) {
        self.keychain = keychain
        self.defaults = defaults
    }

    public var deviceToken: String? {
        get { keychain.get(forKey: Key.deviceToken) }
        set {
            keychain.set(newValue, forKey: Key.deviceToken)
            if newValue != nil && tokenHost == nil {
                tokenHost = SyncAPI.baseURL.host
            }
        }
    }

    public var tokenHost: String? {
        get { defaults.string(forKey: Key.tokenHost) }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Key.tokenHost)
            } else {
                defaults.removeObject(forKey: Key.tokenHost)
            }
        }
    }

    public var deviceId: String? {
        get { keychain.get(forKey: Key.deviceId) }
        set { keychain.set(newValue, forKey: Key.deviceId) }
    }

    /// The pull cursor: the highest `seq` this device has already applied.
    public var lastSeq: Int64 {
        get { Int64(defaults.integer(forKey: Key.lastSeq)) }
        set { defaults.set(Int(newValue), forKey: Key.lastSeq) }
    }

    /// The push watermark: the highest local `updatedAt` already sent to the server.
    public var lastPushWatermark: Int64 {
        get { Int64(defaults.integer(forKey: Key.lastPushWatermark)) }
        set { defaults.set(Int(newValue), forKey: Key.lastPushWatermark) }
    }

    /// The push watermark for `FavoriteShows.changedSince` (#917), separate from artists'.
    public var lastFavoriteShowsPushWatermark: Int64 {
        get { Int64(defaults.integer(forKey: Key.lastFavoriteShowsPushWatermark)) }
        set { defaults.set(Int(newValue), forKey: Key.lastFavoriteShowsPushWatermark) }
    }

    /// The push watermark for `LikedTracks.changedSince` (#974).
    public var lastLikedTracksPushWatermark: Int64 {
        get { Int64(defaults.integer(forKey: Key.lastLikedTracksPushWatermark)) }
        set { defaults.set(Int(newValue), forKey: Key.lastLikedTracksPushWatermark) }
    }

    /// The push watermark for `ExternalSourcesStore.changedSince` (#1086).
    public var lastExternalSourcesPushWatermark: Int64 {
        get { Int64(defaults.integer(forKey: Key.lastExternalSourcesPushWatermark)) }
        set { defaults.set(Int(newValue), forKey: Key.lastExternalSourcesPushWatermark) }
    }

    /// The push watermark for `Favorites.changedSince`.
    public var lastFavoritesPushWatermark: Int64 {
        get { Int64(defaults.integer(forKey: Key.lastFavoritesPushWatermark)) }
        set { defaults.set(Int(newValue), forKey: Key.lastFavoritesPushWatermark) }
    }

    /// Wall-clock time of the last successful sync round trip, for the "Last synced" UI. 0
    /// means never.
    public var lastSyncedAt: Int64 {
        get { Int64(defaults.integer(forKey: Key.lastSyncedAt)) }
        set { defaults.set(Int(newValue), forKey: Key.lastSyncedAt) }
    }

    public func clear() {
        keychain.set(nil, forKey: Key.deviceToken)
        keychain.set(nil, forKey: Key.deviceId)
        defaults.removeObject(forKey: Key.tokenHost)
        defaults.removeObject(forKey: Key.lastSeq)
        defaults.removeObject(forKey: Key.lastPushWatermark)
        defaults.removeObject(forKey: Key.lastFavoritesPushWatermark)
        defaults.removeObject(forKey: Key.lastFavoriteShowsPushWatermark)
        defaults.removeObject(forKey: Key.lastLikedTracksPushWatermark)
        defaults.removeObject(forKey: Key.lastExternalSourcesPushWatermark)
        defaults.removeObject(forKey: Key.lastSyncedAt)
    }
}

/// Pairing and the push/pull sync cycle. A device with no stored token is simply unpaired —
/// `sync` is then a no-op, not an error, so it's always safe to call from a launch hook or a
/// timer without checking `paired` first.
public final class SyncSession: ObservableObject {
    private let store: SyncTokenStore

    @Published public private(set) var paired: Bool
    @Published public private(set) var isSyncing = false
    /// `nil` means never synced.
    @Published public private(set) var lastSyncedAt: Int64?
    /// The most recent sync failure, or nil if the last attempt succeeded (or none has run
    /// yet). Every path that used to fail silently — the periodic timer, the debounced push,
    /// an auto-unlink on a 401 — updates this, so a device that's stopped actually syncing says
    /// so instead of just quietly not doing anything (D172's Continue Listening bug turned out
    /// to be one symptom of exactly this: a device whose token had gone bad kept reporting
    /// nothing was wrong).
    /// Last writer wins when sync calls overlap; the error policy is deliberately not per-call.
    @Published public private(set) var lastError: String?

    /// The most-recent live (non-deleted, non-finished, non-dismissed) progress row pulled by a
    /// successful sync, or nil if none has been pulled yet. `AppModel` reads this after a sync
    /// completes so Now Playing can be refreshed from it — Home's `inProgressShelf` already
    /// updates via `ProgressStore.put`, but the player bar never heard about the pull. Only the
    /// latest pulled row is kept; the idle policy in `Player.applyRemoteProgressIfIdle`
    /// guards against yanking active playback or rewinding a loaded queue (D364).
    @Published public private(set) var lastPulledProgress: PlaybackProgress?

    /// The favorites store every sync applies server rows to. Held here so call sites that
    /// don't pass one (the debounced playback push) still apply pulled favorites; otherwise
    /// they'd advance the shared pull cursor past favorite rows they threw away.
    public var favorites: Favorites?
    /// Same role as `favorites`, for favorited shows (#917).
    public var favoriteShows: FavoriteShows?
    /// Same role as `favorites`, for liked tracks (#974).
    public var likedTracks: LikedTracks?
    /// Same role as `favorites`, for opened archive.org items and M3Us (#1086): without it an
    /// `m3u:` row started on another device can't map its hash back to a URL here.
    public var externalSources: ExternalSourcesStore?

    public init(store: SyncTokenStore = SyncTokenStore()) {
        self.store = store
        let targetHost = SyncAPI.baseURL.host ?? ""
        if store.deviceToken != nil {
            let issuingHost = store.tokenHost ?? SyncAPI.defaultBase.host ?? ""
            if !targetHost.isEmpty && issuingHost != targetHost {
                store.clear()
            }
        }
        self.paired = store.deviceToken != nil
        self.lastSyncedAt = store.lastSyncedAt > 0 ? store.lastSyncedAt : nil
    }

    /// The device token, only when this host issued it, for the optional auth on `POST /feedback`.
    public var feedbackToken: String? {
        guard let token = store.deviceToken else { return nil }
        let issuer = store.tokenHost ?? SyncAPI.defaultBase.host
        return issuer == SyncAPI.baseURL.host ? token : nil
    }

    /// Bootstraps a new group if unpaired, or mints a fresh code inside the existing group if
    /// already paired (adding a further device). Either way, returns the code to show.
    public func startPairing(deviceName: String, platform: String) async throws -> PairStartResponse {
        let response = try await SyncAPI.pairStart(deviceName: deviceName, platform: platform, existingToken: store.deviceToken)
        if let token = response.deviceToken, let deviceId = response.deviceId {
            await applyNewGroup(deviceToken: token, deviceId: deviceId)
        }
        return response
    }

    /// Claims a code shown on another device, joining its group.
    public func claimPairing(code: String, deviceName: String, platform: String) async throws {
        let response = try await SyncAPI.pairClaim(code: code, deviceName: deviceName, platform: platform)
        await applyNewGroup(deviceToken: response.deviceToken, deviceId: response.deviceId)
    }

    private func applyNewGroup(deviceToken: String, deviceId: String) async {
        store.tokenHost = SyncAPI.baseURL.host
        store.deviceToken = deviceToken
        store.deviceId = deviceId
        store.lastSeq = 0
        store.lastPushWatermark = 0
        store.lastFavoritesPushWatermark = 0
        store.lastFavoriteShowsPushWatermark = 0
        store.lastLikedTracksPushWatermark = 0
        store.lastExternalSourcesPushWatermark = 0
        // Re-mark all local rows (including tombstones) dirty so unlinking and pairing into a
        // new group uploads existing favorites, likes, and external sources; adding a device to
        // an existing group skips this path.
        await MainActor.run {
            favorites?.markAllDirty()
            favoriteShows?.markAllDirty()
            likedTracks?.markAllDirty()
            externalSources?.markAllDirty()
        }
        paired = true
    }

    public func devices() async throws -> [DeviceInfo] {
        guard let token = store.deviceToken else { return [] }
        return try await SyncAPI.devices(token: token)
    }

    /// Revokes any device in the group, including this one, from the settings screen.
    public func revoke(deviceId: String) async throws {
        guard let token = store.deviceToken else { return }
        try await SyncAPI.revokeDevice(token: token, deviceId: deviceId)
        if deviceId == store.deviceId { unlink() }
    }

    /// Wipes local pairing state without contacting the server — "unlink this device".
    public func unlink() {
        store.clear()
        paired = false
        lastSyncedAt = nil
    }

    /// Clears a stale error message after a deliberate, unrelated state change — e.g. the user
    /// tapping "unlink" themselves shouldn't leave an old "was revoked" message on screen.
    public func clearError() {
        lastError = nil
    }

    /// Push-then-pull until the local backlog is drained. Pushes every local row touched since
    /// the last successful push (tombstones included — see `ProgressStore.changedSince`),
    /// applies whatever the server sends back, and advances both cursors only on success.
    ///
    /// Usually one round trip: only a first pair (watermark 0, so the whole progress table is
    /// "changed") has enough backlog to need more than one.
    public func sync(_ progressStore: ProgressStore, favorites explicitFavorites: Favorites? = nil) async throws {
        guard store.deviceToken != nil else { return }
        let favorites = explicitFavorites ?? self.favorites
        let began = Date()
        let diagnostics = SyncCallDiagnostics()
        Diagnostics.event(.info, "sync.start")
        do {
            try await performSync(progressStore, favorites: favorites, diagnostics: diagnostics)
            let ms = Int(Date().timeIntervalSince(began) * 1000)
            let stamp = ISO8601DateFormatter().string(from: Date())
            // An unauthorized sync unlinks and returns normally; it is still a failure.
            if let failureCode = diagnostics.failureCode {
                Diagnostics.event(.error, "sync.error", [("code", failureCode), ("ms", String(ms))])
                Diagnostics.mark("Last sync", "\(stamp) \(failureCode)")
                return
            }
            Diagnostics.event(.info, "sync.end", [("pulled", String(diagnostics.pulled)), ("pushed", String(diagnostics.pushed)), ("ms", String(ms))])
            Diagnostics.mark("Last sync", "\(stamp) ok")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let code = Diagnostics.code(for: error)
            let ms = Int(Date().timeIntervalSince(began) * 1000)
            Diagnostics.event(.error, "sync.error", [("code", code), ("ms", String(ms))])
            Diagnostics.mark("Last sync", "\(ISO8601DateFormatter().string(from: Date())) \(code)")
            throw error
        }
    }

    /// Counts and failure code for one `sync(_:)` call. A reference box owned by that call and
    /// passed down, never instance state: sync calls can overlap (manual button, timer, debounced
    /// push), and shared counters let one call reset or stamp another's `sync.*` events.
    private final class SyncCallDiagnostics: @unchecked Sendable {
        var pulled = 0
        var pushed = 0
        var failureCode: String?
    }

    /// Calls currently inside `performSync`. A depth count so one overlapping call finishing
    /// doesn't clear `isSyncing` while another is still running.
    /// Guarded by `syncInFlightLock`: calls enter on separate tasks, so an unsynchronized
    /// read-modify-write would lose increments.
    private var syncInFlight = 0
    private let syncInFlightLock = NSLock()

    private func beginSyncCall() {
        syncInFlightLock.lock()
        defer { syncInFlightLock.unlock() }
        syncInFlight += 1
        isSyncing = true
    }

    private func endSyncCall() {
        syncInFlightLock.lock()
        defer { syncInFlightLock.unlock() }
        syncInFlight -= 1
        isSyncing = syncInFlight > 0
    }

    private func performSync(_ progressStore: ProgressStore, favorites: Favorites?, diagnostics: SyncCallDiagnostics) async throws {
        guard let token = store.deviceToken else { return }

        beginSyncCall()
        defer { endSyncCall() }
        do {
            while try await syncOnce(token: token, progressStore, favorites: favorites, diagnostics: diagnostics) {}
            lastError = nil
        } catch let error as SyncException {
            if error.unauthorized {
                // Revoked from another device (or the token is simply bad): stop trying
                // until the user re-pairs, rather than retrying a request that can't succeed.
                // This used to be silent — the device would just stop syncing forever with
                // nothing on screen to explain why, which is exactly what happened live (D172).
                diagnostics.failureCode = "unauthorized"
                unlink()
                lastError = "This device was unlinked — its pairing was revoked or expired. " +
                    "Re-pair to resume syncing."
            } else if error.gone {
                // Cursor predates the tombstone retention floor: start over from scratch.
                // since = 0 never 410s (D126), so this terminates in one extra round trip.
                store.lastSeq = 0
                try await performSync(progressStore, favorites: favorites, diagnostics: diagnostics)
            } else {
                lastError = error.message
                throw error
            }
        } catch let error as CancellationError {
            // Not a real failure — a debounced push superseded by a newer one cancels the Task
            // this runs in. Rethrown untouched so structured concurrency still sees it;
            // recording it as a user-visible error would flash a false alarm on every rapid
            // track change.
            throw error
        } catch {
            // Broader than SyncException on purpose: a plain network failure (no connectivity,
            // DNS, timeout) never reached the catch above, so it used to escape this function
            // with nothing recorded — AppModel.syncNow()'s `try?` swallowed it entirely.
            lastError = error.localizedDescription
            throw error
        }
    }

    /// One push-then-pull round trip. Returns true when the push hit `maxPushBatch` and more
    /// local rows are still waiting, so `sync` knows to come back for them.
    private func syncOnce(token: String, _ progressStore: ProgressStore, favorites: Favorites?, diagnostics: SyncCallDiagnostics) async throws -> Bool {
        let pending = try progressStore.changedSince(store.lastPushWatermark)
        let chunk = Self.chunkToPush(pending, updatedAt: \.updatedAt)
        let toPush = chunk.map { $0.toWire() }
        let pendingFavorites = await MainActor.run { favorites?.changedSince(store.lastFavoritesPushWatermark, onlyLocalDirty: true) ?? [] }
        let chunkFavorites = Self.chunkToPush(pendingFavorites, updatedAt: \.updatedAt)
        let toPushFavorites = chunkFavorites.map { $0.toWire() }
        let favoriteShows = self.favoriteShows
        let pendingShows = await MainActor.run { favoriteShows?.changedSince(store.lastFavoriteShowsPushWatermark, onlyLocalDirty: true) ?? [] }
        let chunkShows = Self.chunkToPush(pendingShows, updatedAt: \.updatedAt)
        let toPushShows = chunkShows.map { $0.toWire() }
        let likedTracks = self.likedTracks
        let pendingLikedTracks = await MainActor.run { likedTracks?.changedSince(store.lastLikedTracksPushWatermark, onlyLocalDirty: true) ?? [] }
        let chunkLikedTracks = Self.chunkToPush(pendingLikedTracks) { $0.updatedAt ?? 0 }
        let toPushLikedTracks = chunkLikedTracks.map { $0.toWire() }
        let externalSources = self.externalSources
        let pendingExternal = await MainActor.run { externalSources?.changedSince(store.lastExternalSourcesPushWatermark, onlyLocalDirty: true) ?? [] }
        let chunkExternal = Self.chunkToPush(pendingExternal, updatedAt: \.updatedAt)
        let toPushExternal = chunkExternal.map { $0.toWire() }

        let (response, rotatedToken) = try await SyncAPI.sync(
            token: token,
            since: store.lastSeq,
            changes: toPush,
            favoriteArtistChanges: toPushFavorites,
            favoriteShowChanges: toPushShows,
            likedTrackChanges: toPushLikedTracks,
            externalSourceChanges: toPushExternal
        )
        if let rotatedToken {
            store.tokenHost = SyncAPI.baseURL.host
            store.deviceToken = rotatedToken
        }
        if !response.skippedKeys.isEmpty {
            Diagnostics.event(.warn, "sync.skipped", [
                ("count", String(response.skippedKeys.count)),
                ("keys", response.skippedKeys.joined(separator: ","))
            ])
        }

        for change in response.changes { try progressStore.applyFromSync(change.toEntity()) }
        // Surface the row Home's In Progress list now shows first, not just the best pulled one:
        // a pulled row older than another local row must not make Now Playing disagree with
        // In Progress (D364). Every sync path lands here, including the debounced push.
        if !response.changes.isEmpty, let top = try progressStore.inProgress().first {
            await MainActor.run { lastPulledProgress = top }
        }
        _ = await MainActor.run { favorites?.markPushed(chunkFavorites) }
        _ = await MainActor.run { favoriteShows?.markPushed(chunkShows) }
        _ = await MainActor.run { likedTracks?.markPushed(chunkLikedTracks) }
        await MainActor.run { externalSources?.markPushed(chunkExternal) }
        _ = await MainActor.run { favorites?.applyFromSync(response.favoriteArtistChanges.map { $0.toEntity() }) ?? 0 }
        _ = await MainActor.run { favoriteShows?.applyFromSync(response.favoriteShowChanges.map { $0.toEntity() }) ?? 0 }
        _ = await MainActor.run { likedTracks?.applyRemote(response.likedTrackChanges.map { $0.toEntity() }) ?? 0 }
        _ = await MainActor.run { externalSources?.applyFromSync(response.externalSourceChanges.map { $0.toEntity() }) ?? 0 }
        diagnostics.pulled += response.changes.count
        diagnostics.pushed += toPush.count
        store.lastSeq = response.seq
        if let maxUpdatedAt = toPush.map({ $0.updatedAt }).max() {
            store.lastPushWatermark = maxUpdatedAt
        }
        if let maxUpdatedAt = toPushFavorites.map({ $0.updatedAt }).max() {
            store.lastFavoritesPushWatermark = maxUpdatedAt
        }
        if let maxUpdatedAt = toPushShows.map({ $0.updatedAt }).max() {
            store.lastFavoriteShowsPushWatermark = maxUpdatedAt
        }
        if let maxUpdatedAt = toPushLikedTracks.map({ $0.updatedAt }).max() {
            store.lastLikedTracksPushWatermark = maxUpdatedAt
        }
        if let maxUpdatedAt = toPushExternal.map({ $0.updatedAt }).max() {
            store.lastExternalSourcesPushWatermark = maxUpdatedAt
        }

        let now = Int64(Date().timeIntervalSince1970 * 1000)
        store.lastSyncedAt = now
        lastSyncedAt = now

        return pending.count > chunk.count || pendingFavorites.count > chunkFavorites.count
            || pendingShows.count > chunkShows.count || pendingLikedTracks.count > chunkLikedTracks.count
            || pendingExternal.count > chunkExternal.count
    }

    /// How many rows one push may carry. Deliberately under the server's own 500-entry cap
    /// (`MAX_CHANGES_PER_SYNC` in sync/src/index.ts), which exists because D1 allows only 100
    /// bound parameters per query — before both limits, a first pair with 100+ rows of history
    /// 500'd the endpoint outright. Mirrors Android's `MAX_PUSH_BATCH`.
    static let maxPushBatch = 400

    /// The next batch to push, from rows already sorted by `updatedAt` ascending.
    ///
    /// Never splits a run of rows sharing one `updatedAt`: the watermark advances to the
    /// batch's highest `updatedAt`, and `ProgressStore.changedSince` is strictly `>`, so any
    /// leftover row with that same millisecond would never be offered again — a silent lost
    /// write in the one table this app exists to never lose. Trimming back to the run boundary
    /// keeps them for the next batch; a single millisecond holding more rows than the batch
    /// size is sent whole rather than stalling forever, which the gap to the server's cap
    /// leaves room for. Mirrors Android's `chunkToPushBy`.
    static func chunkToPush<T>(_ pending: [T], updatedAt: (T) -> Int64) -> [T] {
        guard pending.count > maxPushBatch else { return pending }
        let capped = pending.prefix(maxPushBatch)
        guard let lastItem = capped.last else { return Array(capped) }
        let lastAt = updatedAt(lastItem)
        // Only trim when the run actually continues past the cut; otherwise the boundary
        // already falls between two distinct timestamps and the full batch is safe to send.
        guard updatedAt(pending[maxPushBatch]) == lastAt else { return Array(capped) }
        let trimmed = capped.prefix { updatedAt($0) != lastAt }
        return trimmed.isEmpty ? Array(pending.prefix { updatedAt($0) == lastAt }) : Array(trimmed)
    }

    // Internal, not private, so tests can await the in-flight push directly instead of
    // guessing at wall time — mirrors Android's internal `debounceScope` test seam.
    var pushTask: Task<Void, Never>?

    /// The debounce window's pause. Injectable so a test replaces the wall clock with a gate
    /// it opens explicitly — the Swift-side twin of Android's `debounceScope` riding
    /// `runTest`'s virtual clock. Production always leaves the default.
    var sleepForDebounce: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    /// Debounced push after a play/pause/track-change event, so a phone-to-Mac handoff
    /// mid-listen doesn't have to wait for the next launch/foreground/15-minute timer.
    /// Coalesces bursts — `Player`'s observers fire more than once per real event — into a
    /// single push. `delay` is overridable so tests don't have to wait out the real debounce
    /// window.
    public func requestDebouncedPush(_ progressStore: ProgressStore, delay: Duration = .seconds(2)) {
        pushTask?.cancel()
        pushTask = Task {
            try? await sleepForDebounce(delay)
            guard !Task.isCancelled else { return }
            try? await sync(progressStore)
        }
    }
}

extension SyncProgressWire {
    func toEntity() -> PlaybackProgress {
        PlaybackProgress(
            queueKey: queueKey, title: title, subtitle: subtitle, artUrl: artUrl,
            trackIndex: trackIndex, positionMs: positionMs, trackTitle: trackTitle,
            updatedAt: updatedAt, finished: finished, dismissed: dismissed, artist: artist,
            deletedAt: deletedAt
        )
    }
}

private extension PlaybackProgress {
    func toWire() -> SyncProgressWire {
        SyncProgressWire(
            queueKey: queueKey, title: title, subtitle: subtitle, artUrl: artUrl,
            trackIndex: trackIndex, positionMs: positionMs, trackTitle: trackTitle,
            updatedAt: updatedAt, finished: finished, dismissed: dismissed, artist: artist,
            deletedAt: deletedAt
        )
    }
}

private extension FavoriteArtistSyncRow {
    func toWire() -> SyncFavoriteArtistWire {
        SyncFavoriteArtistWire(artistKey: artistKey, updatedAt: updatedAt, deletedAt: deletedAt)
    }
}

private extension SyncFavoriteArtistWire {
    func toEntity() -> FavoriteArtistSyncRow {
        FavoriteArtistSyncRow(artistKey: artistKey, updatedAt: updatedAt, deletedAt: deletedAt)
    }
}

/// Gate for the macOS 15-minute sync timer (#505). A hidden or backgrounded app skips the tick
/// because `didBecomeActiveNotification` already syncs the moment the user comes back.
public enum PeriodicSyncPolicy {
    public static func shouldSync(appIsActive: Bool) -> Bool { appIsActive }
}

private extension FavoriteShowSyncRow {
    func toWire() -> SyncFavoriteShowWire {
        SyncFavoriteShowWire(
            showKey: showKey, artistKey: artistKey, artistName: artistName, date: date,
            venue: venue, location: location, updatedAt: updatedAt, deletedAt: deletedAt)
    }
}

private extension SyncFavoriteShowWire {
    func toEntity() -> FavoriteShowSyncRow {
        FavoriteShowSyncRow(
            showKey: showKey, artistKey: artistKey, artistName: artistName, date: date,
            venue: venue, location: location, updatedAt: updatedAt, deletedAt: deletedAt)
    }
}

extension LikedTrackRecord {
    func toWire() -> SyncLikedTrackWire {
        let effectiveArtist: String
        if let name = artistName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            effectiveArtist = name
        } else if let slug = artistSlug, !slug.isEmpty {
            effectiveArtist = slug
        } else if backend == "archive" {
            effectiveArtist = "archive.org"
        } else if backend == "m3u" {
            effectiveArtist = "M3U"
        } else {
            effectiveArtist = "Relisten"
        }
        let effectiveLikedAt = likedAt ?? updatedAt ?? 0
        let effectiveUpdatedAt = updatedAt ?? likedAt ?? 0
        return SyncLikedTrackWire(
            trackKey: trackId,
            backend: backend,
            title: title,
            showDate: showDate,
            artistName: effectiveArtist,
            artistSlug: artistSlug,
            recordingId: recordingId,
            venueName: venueName,
            durationMs: durationMs,
            artUrl: artUrl,
            streamUrl: streamUrl,
            sourceUrl: sourceUrl,
            sourceTitle: sourceTitle,
            likedAt: effectiveLikedAt,
            updatedAt: effectiveUpdatedAt,
            deletedAt: deletedAt
        )
    }
}

extension SyncLikedTrackWire {
    func toEntity() -> LikedTrackRecord {
        let trimmedArtist = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        return LikedTrackRecord(
            trackId: trackKey,
            backend: backend,
            showDate: showDate,
            artistSlug: artistSlug,
            artistName: trimmedArtist.isEmpty ? nil : trimmedArtist,
            recordingId: recordingId,
            title: title,
            durationMs: durationMs,
            venueName: venueName,
            artUrl: artUrl,
            likedAt: likedAt,
            updatedAt: updatedAt,
            deletedAt: deletedAt,
            streamUrl: streamUrl,
            sourceUrl: sourceUrl,
            sourceTitle: sourceTitle
        )
    }
}

private extension ExternalSourceRecord {
    func toWire() -> SyncExternalSourceWire {
        SyncExternalSourceWire(
            queueKey: queueKey, kind: kind, value: value, title: title, saved: saved,
            addedAt: addedAt, updatedAt: updatedAt, deletedAt: deletedAt)
    }
}

private extension SyncExternalSourceWire {
    func toEntity() -> ExternalSourceRecord {
        ExternalSourceRecord(
            queueKey: queueKey, kind: kind, value: value, title: title, saved: saved,
            addedAt: addedAt, updatedAt: updatedAt, deletedAt: deletedAt)
    }
}
