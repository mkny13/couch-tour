import Foundation

public struct FavoriteArtistSyncRow: Codable, Equatable, Sendable {
    public let artistKey: String
    public let updatedAt: Int64
    public let deletedAt: Int64?

    public init(artistKey: String, updatedAt: Int64, deletedAt: Int64? = nil) {
        self.artistKey = artistKey
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }
}

/// Favorited artists (#56, port of Android's `Favorites.kt`/#14): low-cardinality preference
/// data, so plain `UserDefaults` rather than a GRDB table — same reasoning as Android's choice
/// of `SharedPreferences` over Room. Unencrypted on purpose too: an artist name a user likes
/// isn't a credential, unlike the sync device token in `Keychain.swift`.
@MainActor
public final class Favorites: ObservableObject {
    private let defaults: UserDefaults
    private static let storageKey = "favorite_artist_keys"
    private static let rowsStorageKey = "favorite_artist_rows_json"
    private static let dirtyKey = "favorite_artist_dirty_keys"

    /// `ArtistRef.key`s.
    @Published public private(set) var keys: Set<String>
    private var rows: [String: FavoriteArtistSyncRow]
    private var dirtyKeys: Set<String>

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let (loadedRows, migrated) = Favorites.loadRows(defaults: defaults)
        self.rows = Dictionary(uniqueKeysWithValues: loadedRows.map { ($0.artistKey, $0) })
        self.keys = Set(loadedRows.filter { $0.deletedAt == nil }.map(\.artistKey))
        if let savedDirty = defaults.stringArray(forKey: Self.dirtyKey) {
            self.dirtyKeys = Set(savedDirty)
        } else {
            self.dirtyKeys = Set(self.rows.keys)
            defaults.set(Array(self.dirtyKeys).sorted(), forKey: Self.dirtyKey)
        }
        if migrated {
            persist()
        }
    }

    public func toggle(_ key: String) {
        let now = max(Int64(Date().timeIntervalSince1970 * 1000), (rows[key]?.updatedAt ?? 0) + 1)
        if keys.contains(key) {
            rows[key] = FavoriteArtistSyncRow(artistKey: key, updatedAt: now, deletedAt: now)
            keys.remove(key)
        } else {
            rows[key] = FavoriteArtistSyncRow(artistKey: key, updatedAt: now, deletedAt: nil)
            keys.insert(key)
        }
        dirtyKeys.insert(key)
        persist()
    }

    public func changedSince(_ since: Int64, onlyLocalDirty: Bool = false) -> [FavoriteArtistSyncRow] {
        rows.values
            .filter { (!onlyLocalDirty || dirtyKeys.contains($0.artistKey)) && $0.updatedAt > since }
            .sorted { $0.updatedAt < $1.updatedAt }
    }

    /// Followed YouTube channel IDs ordered by most recently followed (#1113).
    public func followedYouTubeChannelIds() -> [String] {
        rows.values
            .filter { $0.deletedAt == nil && isYouTubeChannelArtistKey($0.artistKey) }
            .sorted { $0.updatedAt > $1.updatedAt }
            .map { String($0.artistKey.dropFirst("youtube:".count)) }
    }

    @discardableResult
    public func applyFromSync(_ changes: [FavoriteArtistSyncRow]) -> Int {
        var accepted = 0
        for change in changes {
            if let existing = rows[change.artistKey], existing.updatedAt > change.updatedAt {
                continue
            }
            rows[change.artistKey] = change
            dirtyKeys.remove(change.artistKey)
            accepted += 1
        }
        guard accepted > 0 else { return 0 }
        keys = Set(rows.values.filter { $0.deletedAt == nil }.map(\.artistKey))
        persist()
        return accepted
    }

    func markPushed(_ pushed: [FavoriteArtistSyncRow]) {
        var changed = false
        for item in pushed where rows[item.artistKey]?.updatedAt == item.updatedAt {
            if dirtyKeys.remove(item.artistKey) != nil {
                changed = true
            }
        }
        if changed {
            defaults.set(Array(dirtyKeys).sorted(), forKey: Self.dirtyKey)
        }
    }

    func markAllDirty() {
        dirtyKeys = Set(rows.keys)
        defaults.set(Array(dirtyKeys).sorted(), forKey: Self.dirtyKey)
    }

    private func persist() {
        defaults.set(Array(dirtyKeys).sorted(), forKey: Self.dirtyKey)
        let sorted = rows.values.sorted { $0.artistKey < $1.artistKey }
        if let encoded = try? JSONEncoder().encode(sorted),
           let raw = String(data: encoded, encoding: .utf8) {
            defaults.set(raw, forKey: Self.rowsStorageKey)
        }
        defaults.set(Array(keys).sorted(), forKey: Self.storageKey)
    }

    private static func loadRows(defaults: UserDefaults) -> (rows: [FavoriteArtistSyncRow], migrated: Bool) {
        if let raw = defaults.string(forKey: rowsStorageKey) {
            if let data = raw.data(using: .utf8),
               let decoded = try? JSONDecoder().decode([FavoriteArtistSyncRow].self, from: data) {
                return (decoded, false)
            }
            return ([], false)
        }
        let legacy = defaults.stringArray(forKey: storageKey) ?? []
        guard !legacy.isEmpty else { return ([], false) }
        // Epoch floor, not "now": a legacy favorite has no real edit time, and a current stamp would
        // beat a tombstone synced from another device while this one was on the old build.
        // 1 (not 0) so changedSince(0) still pushes it.
        return (legacy.map { FavoriteArtistSyncRow(artistKey: $0, updatedAt: 1, deletedAt: nil) }, true)
    }
}
