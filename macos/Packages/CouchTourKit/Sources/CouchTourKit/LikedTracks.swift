import Foundation

/// What a locally liked Relisten track needs to render and play in the Library without a
/// network call (#539, port of Android's record-backed likes from D302). Mirrors the
/// denormalized fields of `LocalPlaylistTrack` so playback reuses `resolveLocalPlaylistTracks`.
public struct LikedTrackRecord: Codable, Equatable, Sendable {
    public var trackId: String
    public var backend: String
    public var showDate: String
    public var artistSlug: String?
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
        recordingId: String? = nil, title: String, durationMs: Int64, venueName: String? = nil,
        artUrl: String? = nil, likedAt: Int64? = nil, updatedAt: Int64? = nil,
        deletedAt: Int64? = nil, streamUrl: String? = nil, sourceUrl: String? = nil,
        sourceTitle: String? = nil
    ) {
        self.trackId = trackId
        self.backend = backend
        self.showDate = showDate
        self.artistSlug = artistSlug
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

    /// A row with no title or show date would render as a bare id, so it isn't listable.
    public var hasDisplayMetadata: Bool {
        !title.trimmingCharacters(in: .whitespaces).isEmpty
            && !showDate.trimmingCharacters(in: .whitespaces).isEmpty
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

    @Published public private(set) var ids: Set<String>
    @Published public private(set) var records: [String: LikedTrackRecord]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let liked = Set(defaults.stringArray(forKey: storageKey) ?? [])
        self.ids = liked
        // Decode stored records, tolerating the old schema (no updatedAt/deletedAt/streamUrl/sourceUrl/sourceTitle).
        let stored = defaults.data(forKey: recordsKey)
            .flatMap { try? JSONDecoder().decode([LikedTrackRecord].self, from: $0) } ?? []
        // Keep only records whose id is still liked; old records without new fields decode fine.
        self.records = Dictionary(
            stored.filter { liked.contains($0.trackId) }.map { ($0.trackId, $0) },
            uniquingKeysWith: { _, last in last }
        )
    }

    /// Toggles by id alone; liking this way stores no record, so the track isn't listable.
    public func toggle(_ id: String) {
        toggle(id, record: nil)
    }

    /// Toggles a like and, when liking, persists the record that makes it listable.
    public func toggle(_ record: LikedTrackRecord) {
        toggle(record.trackId, record: record)
    }

    private func toggle(_ id: String, record: LikedTrackRecord?) {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if ids.contains(id) {
            // Unlike: remove from visible ids, keep a tombstone record
            ids.remove(id)
            if let record {
                var r = record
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
            if let record {
                // Preserve existing likedAt and updatedAt when re-liking
                records[id] = record
            } else {
                // Minimal like record: only likedAt, no updatedAt so it pushes once on sync
                records[id] = LikedTrackRecord(
                    trackId: id, backend: "", showDate: "", artistSlug: nil, recordingId: nil,
                    title: "", durationMs: 0, venueName: nil, artUrl: nil,
                    likedAt: now, updatedAt: nil, deletedAt: nil, streamUrl: nil, sourceUrl: nil, sourceTitle: nil
                )
            }
        }
        defaults.set(Array(ids), forKey: storageKey)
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

    /// Filter records to those whose `updatedAt` is after the given watermark.
    /// - parameter watermark: the last-pushed `updatedAt` millisecond timestamp.
    /// - returns: track ids whose records have been updated since the watermark.
    public func changedSince(_ watermark: Int64) -> Set<String> {
        Set(records.filter { _, record in
            record.updatedAt != nil && record.updatedAt! > watermark
        }.map { $0.key })
    }

    /// Apply remote liked-track changes from sync, using last-writer-wins on `updatedAt`.
    /// - parameter remoteChanges: remote `LikedTrackRecord` rows from the sync server.
    /// - returns: the set of track ids that were added or updated by the remote data.
    @MainActor
    public func applyRemote(_ remoteChanges: [LikedTrackRecord]) -> Set<String> {
        var updated: Set<String> = []
        for remote in remoteChanges {
            let key = remote.trackId
            if let existing = records[key] {
                // Last-writer-wins on updatedAt: keep the newer record
                if remote.updatedAt != nil && (existing.updatedAt == nil || remote.updatedAt! > existing.updatedAt!) {
                    records[key] = remote
                    updated.insert(key)
                } else if remote.deletedAt != nil && existing.deletedAt == nil {
                    // Remote marks as deleted; tombstone it
                    records[key] = remote
                    updated.insert(key)
                }
            } else {
                // New record from server
                records[key] = remote
                updated.insert(key)
            }
        }
        // Persist updated records
        defaults.set(Array(records.values), forKey: recordsKey)
        return updated
    }
}
