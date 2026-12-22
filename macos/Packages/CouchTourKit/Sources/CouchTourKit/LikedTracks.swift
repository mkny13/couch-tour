import Foundation

/// What a locally liked Relisten track needs to render and play in the Library without a
/// network call (#539, port of Android's record-backed likes from D302). Mirrors the
/// denormalized fields of `LocalPlaylistTrack` so playback reuses `resolveLocalPlaylistTracks`.
public struct LikedTrackRecord: Codable, Equatable, Sendable {
    public var trackId: String
    public var backend: String
    public var showDate: String
    public var artistSlug: String?
    public var artistName: String?
    public var recordingId: String?
    public var title: String
    public var durationMs: Int64
    public var venueName: String?
    public var artUrl: String?
    /// Epoch ms; nil for records that predate the timestamp.
    public var likedAt: Int64?

    /// Epoch ms when the like was created or last updated; nil for records that predate timestamps.
    public var updatedAt: Int64?
    /// Epoch ms when the record was deleted; nil when not deleted.
    public var deletedAt: Int64?
    /// Stream URL of the track (e.g. the MP3 URL for archive, the playlist URL for m3u).
    public var streamUrl: String?
    /// Source URL (M3U playlist URL, or nil for archive).
    public var sourceUrl: String?
    /// Display title for the source (queue title).
    public var sourceTitle: String?

    public init(
        trackId: String, backend: String, showDate: String, artistSlug: String? = nil,
        artistName: String? = nil, recordingId: String? = nil, title: String, durationMs: Int64,
        venueName: String? = nil, artUrl: String? = nil, likedAt: Int64? = nil,
        updatedAt: Int64? = nil, deletedAt: Int64? = nil, streamUrl: String? = nil,
        sourceUrl: String? = nil, sourceTitle: String? = nil
    ) {
        self.trackId = trackId
        self.backend = backend
        self.showDate = showDate
        self.artistSlug = artistSlug
        self.artistName = artistName
        self.recordingId = recordingId
        self.title = title
        self.durationMs = durationMs
        self.venueName = venueName
        self.artUrl = artUrl
        self.likedAt = likedAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.streamUrl = streamUrl
        self.sourceUrl = sourceUrl
        self.sourceTitle = sourceTitle
    }

    /// A row with no title or show date (or sourceTitle for external tracks) would render as a bare id, so it isn't listable.
    public var hasDisplayMetadata: Bool {
        !title.trimmingCharacters(in: .whitespaces).isEmpty
            && (!showDate.trimmingCharacters(in: .whitespaces).isEmpty
                || !(sourceTitle ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
    }

    /// The playlist-row shape `resolveLocalPlaylistTracks` plays from.
    public var asPlaylistTrack: LocalPlaylistTrack {
        LocalPlaylistTrack(
            playlistId: "", backend: backend, trackId: trackId, showDate: showDate,
            artistSlug: artistSlug, recordingId: recordingId, title: title,
            durationMs: durationMs, venueName: venueName, artUrl: artUrl
        )
    }
}

/// Local likes for Relisten tracks (#58, port of Android's LikedTracks.kt). Relisten has no
/// account system, so there's nothing to route a like through server-side — this lives in
/// `UserDefaults`, same as `Favorites`, deliberately not routed through
/// `PhishInAPI.like`/`unlike`, which is phish.in-only.
///
/// `ids` is the liked state and stays the flat `Set<String>` it always was, so likes made before
/// records existed survive upgrade; `records` adds the display metadata (#539) for tracks liked
/// since. An id without a record is liked but not listable in the Library.
@MainActor
public final class LikedTracks: ObservableObject {
    private let defaults: UserDefaults
    private let storageKey = "liked_relisten_track_ids"
    private let recordsKey = "liked_relisten_track_records"
    private let dirtyKey = "liked_relisten_track_dirty_ids"

    @Published public private(set) var ids: Set<String>
    @Published public private(set) var records: [String: LikedTrackRecord]
    private var dirtyIds: Set<String>

    /// Fires after a local `toggle` so the app can push right away instead of waiting for the
    /// timer or reactivation. Deliberately not fired from `applyRemote` (that would loop pull→push).
    public var onLocalChange: (() -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let liked = Set(defaults.stringArray(forKey: storageKey) ?? [])
        self.ids = liked
        // Decode stored records, tolerating the old schema (no updatedAt/deletedAt/streamUrl/sourceUrl/sourceTitle).
        let stored = defaults.data(forKey: recordsKey)
            .flatMap { try? JSONDecoder().decode([LikedTrackRecord].self, from: $0) } ?? []
        // Keep all stored records including tombstones (deletedAt != nil) so sync can push unlikes after relaunch.
        var decoded = Dictionary(
            stored.map { ($0.trackId, $0) },
            uniquingKeysWith: { a, b in (a.updatedAt ?? 0) >= (b.updatedAt ?? 0) ? a : b }
        )
        var dirty: Set<String>
        if let savedDirty = defaults.stringArray(forKey: dirtyKey) {
            dirty = Set(savedDirty)
        } else {
            // Pre-dirtyKey upgrade: treat existing local records as needing push until synced.
            dirty = Set(decoded.keys)
        }
        // Fold legacy liked ids that predate records (#539) into minimal relisten records, stamped once so they push once.
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        var folded = false
        for id in liked where decoded[id] == nil {
            decoded[id] = LikedTrackRecord(
                trackId: id, backend: "relisten", showDate: "", artistSlug: nil, recordingId: nil,
                title: "", durationMs: 0, venueName: nil, artUrl: nil,
                likedAt: now, updatedAt: now, deletedAt: nil, streamUrl: nil, sourceUrl: nil, sourceTitle: nil
            )
            dirty.insert(id)
            folded = true
        }
        self.records = decoded
        self.dirtyIds = dirty
        if folded || defaults.object(forKey: dirtyKey) == nil {
            if let data = try? JSONEncoder().encode(Array(decoded.values)) {
                defaults.set(data, forKey: recordsKey)
            }
            defaults.set(Array(dirty), forKey: dirtyKey)
        }
    }

    /// Toggles by id alone; liking this way stores no record, so the track isn't listable.
    public func toggle(_ id: String) {
        toggle(id, record: nil)
    }

    /// Toggles a like and, when liking, persists the record that makes it listable.
    public func toggle(_ record: LikedTrackRecord) {
        toggle(record.trackId, record: record)
    }

    public func toggle(_ id: String, record: LikedTrackRecord?) {
        let now = max(Int64(Date().timeIntervalSince1970 * 1000), (records[id]?.updatedAt ?? 0) + 1)
        if ids.contains(id) {
            // Unlike: remove from visible ids, keep a tombstone record
            ids.remove(id)
            if var r = record ?? records[id] {
                r.deletedAt = now
                r.updatedAt = now
                records[id] = r
            } else {
                // Minimal tombstone: record with deletedAt so sync can track it
                records[id] = LikedTrackRecord(
                    trackId: id, backend: "", showDate: "", artistSlug: nil, recordingId: nil,
                    title: "", durationMs: 0, venueName: nil, artUrl: nil,
                    likedAt: nil, updatedAt: now, deletedAt: now, streamUrl: nil, sourceUrl: nil, sourceTitle: nil
                )
            }
        } else {
            // Like: add to visible ids, create/update record
            ids.insert(id)
            if var r = record {
                r.likedAt = r.likedAt ?? now
                r.updatedAt = now
                r.deletedAt = nil
                records[id] = r
            } else if var existing = records[id] {
                existing.likedAt = existing.likedAt ?? now
                existing.updatedAt = now
                existing.deletedAt = nil
                records[id] = existing
            } else {
                records[id] = LikedTrackRecord(
                    trackId: id, backend: "", showDate: "", artistSlug: nil, recordingId: nil,
                    title: "", durationMs: 0, venueName: nil, artUrl: nil,
                    likedAt: now, updatedAt: now, deletedAt: nil, streamUrl: nil, sourceUrl: nil, sourceTitle: nil
                )
            }
        }
        dirtyIds.insert(id)
        persist()
        onLocalChange?()
    }

    private func persist() {
        defaults.set(Array(ids), forKey: storageKey)
        defaults.set(Array(dirtyIds), forKey: dirtyKey)
        if let data = try? JSONEncoder().encode(Array(records.values)) {
            defaults.set(data, forKey: recordsKey)
        }
    }

    /// Records safe to show: liked, carrying enough metadata not to render a raw id, and not deleted.
    public var listableRecords: [LikedTrackRecord] {
        records.values.filter {
            ids.contains($0.trackId) && $0.hasDisplayMetadata && $0.deletedAt == nil
        }
    }

    /// Records to push since `watermark`. Legacy records with `updatedAt == nil` push once when
    /// `watermark == 0` using `likedAt` (or now).
    public func changedSince(_ watermark: Int64, onlyLocalDirty: Bool = false) -> [LikedTrackRecord] {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return records.values.compactMap { record -> LikedTrackRecord? in
            if onlyLocalDirty && !dirtyIds.contains(record.trackId) { return nil }
            guard ["relisten", "archive", "m3u", ""].contains(record.backend) else { return nil }
            var copy = record
            if copy.backend.isEmpty { copy.backend = "relisten" }
            if let updatedAt = copy.updatedAt {
                guard updatedAt > watermark else { return nil }
                return copy
            } else {
                guard watermark == 0 else { return nil }
                copy.updatedAt = copy.likedAt ?? now
                if copy.likedAt == nil { copy.likedAt = copy.updatedAt }
                return copy
            }
        }
        .sorted { ($0.updatedAt ?? 0) < ($1.updatedAt ?? 0) }
    }

    /// Apply remote liked-track changes from sync, using last-writer-wins on `updatedAt`.
    @discardableResult
    public func applyRemote(_ remoteChanges: [LikedTrackRecord]) -> Int {
        var accepted = 0
        for remote in remoteChanges {
            let key = remote.trackId
            if let existing = records[key] {
                let existingAt = existing.updatedAt ?? existing.likedAt ?? 0
                let remoteAt = remote.updatedAt ?? remote.likedAt ?? 0
                if existingAt > remoteAt { continue }
            }
            records[key] = remote
            dirtyIds.remove(key)
            if remote.deletedAt == nil {
                ids.insert(key)
            } else {
                ids.remove(key)
            }
            accepted += 1
        }
        guard accepted > 0 else { return 0 }
        persist()
        return accepted
    }

    func markPushed(_ pushed: [LikedTrackRecord]) {
        var changed = false
        for item in pushed where records[item.trackId]?.updatedAt == item.updatedAt {
            if dirtyIds.remove(item.trackId) != nil {
                changed = true
            }
        }
        if changed {
            defaults.set(Array(dirtyIds), forKey: dirtyKey)
        }
    }

    func markAllDirty() {
        dirtyIds = Set(records.keys)
        defaults.set(Array(dirtyIds), forKey: dirtyKey)
    }
}

/// Which like control Now Playing shows for the current track (#973, #1027).
public enum LikeTarget: Equatable, Sendable {
    case relisten
    case external
    case phishIn
    case none
}

/// Routes the Now Playing heart by the playing track's own identity rather than the queue's
/// `ShowSummary.artist.backend` — local/public playlists wrap mixed-backend tracks under a
/// synthetic `.phishin` artist (`local:<id>` / `playlist:<slug>`), and external archive/M3U
/// queues also play with `show.artist.backend == .phishin`.
public func likeTargetFor(
    backend: Backend?,
    trackId: String?,
    queueKey: String? = nil,
    recordingId: RecordingId? = nil
) -> LikeTarget {
    guard let trackId, !trackId.isEmpty else { return .none }
    if trackId.hasPrefix("archive:") || trackId.hasPrefix("m3u:") || isExternalSourceQueueKey(queueKey) {
        return .external
    }
    if backend == .relisten || recordingId != nil || Int64(trackId) == nil {
        return .relisten
    }
    return .phishIn
}

public struct PlayerLikeInfo: Equatable, Sendable {
    public let target: LikeTarget
    public let likeKey: String?
    public let record: LikedTrackRecord
}

@MainActor
public func playerLikeInfo(
    show: ShowSummary,
    track: PlayableTrack,
    queueKey: String?,
    recordingId: String?,
    externalSources: ExternalSourcesStore
) -> PlayerLikeInfo {
    let target = likeTargetFor(
        backend: show.artist.backend,
        trackId: track.id,
        queueKey: queueKey,
        recordingId: track.recordingId
    )
    if target == .external,
       let qKey = queueKey,
       isExternalSourceQueueKey(qKey),
       let extKey = externalLikeKey(queueKey: qKey, track: track) {
        let isM3u = qKey.hasPrefix("m3u:")
        let sourceUrl = isM3u ? externalSources.record(queueKey: qKey)?.value : nil
        let record = LikedTrackRecord(
            trackId: extKey,
            backend: isM3u ? "m3u" : "archive",
            showDate: "",
            artistSlug: nil,
            recordingId: nil,
            title: track.title,
            durationMs: track.durationMs,
            venueName: nil,
            artUrl: track.artURL,
            streamUrl: track.url,
            sourceUrl: sourceUrl,
            sourceTitle: show.artist.name
        )
        return PlayerLikeInfo(target: .external, likeKey: extKey, record: record)
    }
    // Use per-track metadata for Relisten records so local/public playlists (whose synthetic
    // ShowSummary carries `date: "N tracks"` and `artist.id: "local:..."` / `"playlist:..."`)
    // never leak synthetic summary fields into synced liked-track records (#1027).
    let isSyntheticPlaylist = show.artist.id.hasPrefix("local:") || show.artist.id.hasPrefix("playlist:")
    let showDate = track.showDate ?? track.recordingId?.date ?? (isSyntheticPlaylist ? "" : show.date)
    let artistSlug = track.recordingId?.artistSlug ?? (show.artist.backend == .relisten && !isSyntheticPlaylist ? show.artist.id : nil)
    let artistName = (show.artist.backend == .relisten && !isSyntheticPlaylist && !show.artist.name.isEmpty) ? show.artist.name : nil
    let sourceId = track.recordingId?.sourceId ?? recordingId
    let venueName = track.venueName ?? (show.where_.isEmpty ? nil : show.where_)
    let record = LikedTrackRecord(
        trackId: track.id,
        backend: Backend.relisten.rawValue,
        showDate: showDate,
        artistSlug: artistSlug,
        artistName: artistName,
        recordingId: sourceId,
        title: track.title,
        durationMs: track.durationMs,
        venueName: venueName,
        artUrl: track.artURL
    )
    return PlayerLikeInfo(target: target, likeKey: nil, record: record)
}
