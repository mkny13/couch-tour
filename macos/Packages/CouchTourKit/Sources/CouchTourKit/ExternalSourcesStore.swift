import Foundation

/// One archive.org item or M3U URL the user has opened (#878/#882). `queueKey` is the
/// `archive:`/`m3u:` progress key; the m3u key only carries a hash, so the URL has to live
/// here for Resume to map hash → URL. Synced through `POST /sync` (#1086) so a device that
/// never opened the M3U can still resume it; the key stays a hash so a URL holding a token
/// never lands in keys or logs, only in this record on the authenticated channel.
public struct ExternalSourceRecord: Codable, Equatable, Sendable, Identifiable {
    public var queueKey: String
    /// "archive" or "m3u".
    public var kind: String
    /// The archive.org identifier (archive) or the playlist URL (m3u).
    public var value: String
    public var title: String
    public var saved: Bool
    /// Epoch ms of first open.
    public var addedAt: Int64
    /// Last-write-wins clock for sync. Rows stored before #1086 have none; they decode with
    /// `addedAt`.
    public var updatedAt: Int64
    /// Tombstone from another device; a tombstoned row is invisible to every reader here.
    public var deletedAt: Int64?

    public var id: String { queueKey }

    public var ref: ExternalSourceRef {
        kind == "archive" ? .archive(value) : .m3u(value)
    }

    public init(
        queueKey: String, kind: String, value: String, title: String, saved: Bool, addedAt: Int64,
        updatedAt: Int64? = nil, deletedAt: Int64? = nil
    ) {
        self.queueKey = queueKey
        self.kind = kind
        self.value = value
        self.title = title
        self.saved = saved
        self.addedAt = addedAt
        self.updatedAt = updatedAt ?? addedAt
        self.deletedAt = deletedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let addedAt = try c.decode(Int64.self, forKey: .addedAt)
        self.init(
            queueKey: try c.decode(String.self, forKey: .queueKey),
            kind: try c.decode(String.self, forKey: .kind),
            value: try c.decode(String.self, forKey: .value),
            title: try c.decode(String.self, forKey: .title),
            saved: try c.decode(Bool.self, forKey: .saved),
            addedAt: addedAt,
            updatedAt: try c.decodeIfPresent(Int64.self, forKey: .updatedAt),
            deletedAt: try c.decodeIfPresent(Int64.self, forKey: .deletedAt))
    }
}

/// What an `m3u:` row says when no local or synced record maps its hash back to a URL
/// (#1084). Same wording as Android's `M3U_MISSING_RECORD_MESSAGE`.
public let m3uMissingRecordMessage = "Open this playlist once on this device to resume it"

/// Opened and saved external sources, in `UserDefaults` JSON like `Favorites` — a handful of
/// rows, so no GRDB migration (D31 already lets `Progress` carry the display fields). Every
/// open upserts so `m3u:` resume can find its URL; `saved` decides whether it shows in Library.
@MainActor
public final class ExternalSourcesStore: ObservableObject {
    private let defaults: UserDefaults
    private static let storageKey = "external_sources_json"
    private static let dirtyKey = "external_sources_dirty_keys"

    /// Every row, tombstones included, because a pulled tombstone must still win LWW later.
    private var all: [ExternalSourceRecord]
    /// Keys changed on this device and not yet acknowledged by a push, so pulled rows are
    /// never echoed back (same scheme as `Favorites`).
    private var dirtyKeys: Set<String>

    /// Live (non-tombstoned) rows.
    @Published public private(set) var records: [ExternalSourceRecord]

    /// Called after a local change that should be pushed; `AppModel` wires it to a debounced
    /// sync. Not called for rows applied from sync.
    public var onLocalChange: (() -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let decoded: [ExternalSourceRecord]
        if let data = defaults.data(forKey: Self.storageKey),
           let rows = try? JSONDecoder().decode([ExternalSourceRecord].self, from: data) {
            decoded = rows
        } else {
            decoded = []
        }
        all = decoded
        records = decoded.filter { $0.deletedAt == nil }
        if let saved = defaults.stringArray(forKey: Self.dirtyKey) {
            dirtyKeys = Set(saved)
        } else {
            // First run of a build that syncs these: everything opened so far still has to
            // reach the other devices.
            dirtyKeys = Set(decoded.map(\.queueKey))
            defaults.set(Array(dirtyKeys).sorted(), forKey: Self.dirtyKey)
        }
    }

    public var savedRecords: [ExternalSourceRecord] { records.filter(\.saved) }

    public func record(queueKey: String) -> ExternalSourceRecord? {
        records.first { $0.queueKey == queueKey }
    }

    /// True for an `m3u:` key with no record on this device yet: show
    /// `m3uMissingRecordMessage` instead of failing silently.
    public func isMissingM3uRecord(queueKey: String) -> Bool {
        guard parseQueueKey(queueKey)?.kind == .m3u else { return false }
        return record(queueKey: queueKey)?.kind != "m3u"
    }

    nonisolated public static func queueKey(for ref: ExternalSourceRef) -> String {
        switch ref {
        case .archive(let id): return archiveQueueKey(id)
        case .m3u(let url): return m3uQueueKey(playlistURL: url)
        case .youtube(let yt):
            switch yt {
            case .video(let id): return youtubeQueueKey(id)
            case .playlist(let id, _): return ytlistQueueKey(id)
            case .channel(let locator): return "youtube:channel:\(locator)"
            }
        }
    }

    /// Records an open. An existing row keeps its `saved` flag and `addedAt`; only the title
    /// is refreshed, since an M3U's or item's title can change between opens. `updatedAt`
    /// moves only when something changed, so merely reopening doesn't queue a push.
    /// YouTube refs are skipped: `external_sources.kind` syncs `archive|m3u` only (D388).
    @discardableResult
    public func upsert(_ ref: ExternalSourceRef, title: String, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> ExternalSourceRecord? {
        if case .youtube = ref { return nil }
        let key = Self.queueKey(for: ref)
        if let i = all.firstIndex(where: { $0.queueKey == key }), all[i].deletedAt == nil {
            guard all[i].title != title else { return all[i] }
            all[i].title = title
            all[i].updatedAt = max(now, all[i].updatedAt + 1)
            commitLocal(key)
            return all[i]
        }
        let (kind, value): (String, String)
        switch ref {
        case .archive(let id): (kind, value) = ("archive", id)
        case .m3u(let url): (kind, value) = ("m3u", url.trimmingCharacters(in: .whitespacesAndNewlines))
        case .youtube: return nil
        }
        let previous = all.first { $0.queueKey == key }?.updatedAt ?? 0
        let r = ExternalSourceRecord(
            queueKey: key, kind: kind, value: value, title: title, saved: false, addedAt: now,
            updatedAt: max(now, previous + 1))
        all.removeAll { $0.queueKey == key }
        all.append(r)
        commitLocal(key)
        return r
    }

    public func setSaved(queueKey: String, _ saved: Bool, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        guard let i = all.firstIndex(where: { $0.queueKey == queueKey && $0.deletedAt == nil }),
              all[i].saved != saved else { return }
        all[i].saved = saved
        all[i].updatedAt = max(now, all[i].updatedAt + 1)
        commitLocal(queueKey)
    }

    /// Rows (tombstones included) written after `since`, oldest first, for the sync push.
    public func changedSince(_ since: Int64, onlyLocalDirty: Bool = false) -> [ExternalSourceRecord] {
        all.filter { (!onlyLocalDirty || dirtyKeys.contains($0.queueKey)) && $0.updatedAt > since }
            .sorted { $0.updatedAt < $1.updatedAt }
    }

    /// Clears the dirty mark for rows whose pushed version is still the current one; a row
    /// edited while the push was in flight stays queued.
    public func markPushed(_ pushed: [ExternalSourceRecord]) {
        var changed = false
        for item in pushed where all.first(where: { $0.queueKey == item.queueKey })?.updatedAt == item.updatedAt {
            if dirtyKeys.remove(item.queueKey) != nil { changed = true }
        }
        if changed { defaults.set(Array(dirtyKeys).sorted(), forKey: Self.dirtyKey) }
    }

    func markAllDirty() {
        dirtyKeys = Set(all.map(\.queueKey))
        defaults.set(Array(dirtyKeys).sorted(), forKey: Self.dirtyKey)
    }

    /// Last-writer-wins merge of pulled rows; returns how many were accepted.
    @discardableResult
    public func applyFromSync(_ remote: [ExternalSourceRecord]) -> Int {
        var accepted = 0
        for change in remote {
            if let i = all.firstIndex(where: { $0.queueKey == change.queueKey }) {
                if all[i].updatedAt > change.updatedAt { continue }
                all[i] = change
            } else {
                all.append(change)
            }
            dirtyKeys.remove(change.queueKey)
            accepted += 1
        }
        if accepted > 0 { persist() }
        return accepted
    }

    private func commitLocal(_ key: String) {
        dirtyKeys.insert(key)
        persist()
        onLocalChange?()
    }

    private func persist() {
        records = all.filter { $0.deletedAt == nil }
        defaults.set(Array(dirtyKeys).sorted(), forKey: Self.dirtyKey)
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: Self.storageKey) }
    }
}

/// An opened source as a `ShowDetail`, so it flows through `Player.play(detail:)` and
/// `ProgressRecorder` like every other queue. The source's title and track count stand in for
/// artist and date, the same trick public playlists use.
public func externalSourceShowDetail(_ ref: ExternalSourceRef, title: String, tracks: [PlayableTrack]) -> ShowDetail {
    let idPart: String
    switch ref {
    case .archive(let id): idPart = id
    case .m3u(let url): idPart = String(ExternalSourcesStore.queueKey(for: .m3u(url)).dropFirst("m3u:".count))
    case .youtube: idPart = ExternalSourcesStore.queueKey(for: ref)
    }
    let artist = ArtistRef(backend: .phishin, id: "external:\(idPart)", name: title)
    let label = "\(tracks.count) \(plural(tracks.count, "track"))"
    return ShowDetail(
        summary: ShowSummary(artist: artist, date: label), tracks: tracks,
        queueKey: ExternalSourcesStore.queueKey(for: ref))
}

public enum ExternalSourceLoadError: Error, Equatable {
    case hls
    case noPlayableEntries
}

/// Fetches fresh and returns the title, playable tracks, and how many M3U lines were skipped.
public func loadExternalSource(_ ref: ExternalSourceRef) async throws -> (title: String, tracks: [PlayableTrack], skipped: Int) {
    switch ref {
    case .archive(let id):
        let q = try await fetchArchiveItem(identifier: id)
        guard !q.tracks.isEmpty else { throw ExternalSourceLoadError.noPlayableEntries }
        return (q.title, q.tracks, 0)
    case .m3u(let url):
        let r = try await fetchM3u(url: url)
        if r.unsupportedHls { throw ExternalSourceLoadError.hls }
        guard !r.entries.isEmpty else { throw ExternalSourceLoadError.noPlayableEntries }
        let name = URLComponents(string: url)?.path.split(separator: "/").last.map(String.init) ?? url
        let title = (name.removingPercentEncoding ?? name).replacingOccurrences(of: ".m3u8", with: "").replacingOccurrences(of: ".m3u", with: "")
        return (title.isEmpty ? url : title, r.entries, r.rejectedCount)
    case .youtube:
        throw ExternalSourceLoadError.noPlayableEntries
    }
}

/// True for an `archive:`/`m3u:` queue. Local playlists resolve their rows through a
/// backend + show date, which an external track has neither of, so adding one would persist a
/// row that silently drops out of playlist playback; the player hides "add to playlist" for these.
public func isExternalSourceQueueKey(_ key: String?) -> Bool {
    guard let key, let kind = parseQueueKey(key)?.kind else { return false }
    return kind == .archive || kind == .m3u
}

/// Resolves the `ExternalSourceRef` for an `archive:` or `m3u:` queue key (#1185).
/// Archive keys carry their identifier directly; M3U keys carry a hash, so the URL comes
/// from `externalSources`.
@MainActor
public func externalSourceRef(
    forQueueKey queueKey: String?,
    externalSources: ExternalSourcesStore
) -> ExternalSourceRef? {
    guard let queueKey, let parsed = parseQueueKey(queueKey) else { return nil }
    switch parsed.kind {
    case .archive:
        return .archive(parsed.id)
    case .m3u:
        guard let record = externalSources.record(queueKey: queueKey), record.kind == "m3u" else {
            return nil
        }
        return record.ref
    default:
        return nil
    }
}

/// Whether `track` in an external-source view (`queueKey`) is the player's current track.
/// Matches by `queueKey` and `position` (not `id`, since M3U entries can repeat a URL).
public func isCurrentExternalTrack(
    playerQueueKey: String?,
    currentTrack: PlayableTrack?,
    queueKey: String,
    track: PlayableTrack
) -> Bool {
    guard let playerQueueKey, let currentTrack else { return false }
    return playerQueueKey == queueKey && currentTrack.position == track.position
}
