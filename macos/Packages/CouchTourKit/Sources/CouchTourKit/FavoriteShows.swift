import Foundation

/// Wire/storage row for a favorited show (#917), matching the `favoriteShowChanges` contract
/// from the sync Worker (#915). `showKey` is `<artistKey>/<YYYY-MM-DD>`: artist-scoped so
/// `billy-strings/2026-11-21` and `phish/2026-11-21` never collide. `artistKey` is the
/// artist slug (`ArtistRef.id`), not `ArtistRef.key`, so Android's `phish/<date>` rows match.
public struct FavoriteShowSyncRow: Codable, Equatable, Sendable {
    public let showKey: String
    public let artistKey: String
    public let artistName: String
    public let date: String
    public let venue: String?
    public let location: String?
    public let updatedAt: Int64
    public let deletedAt: Int64?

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
}

extension FavoriteShowSyncRow {
    /// The summary to navigate to. Prefers the catalog's real `ArtistRef` (its `hasMultipleSources`
    /// / `hasSets` flags gate the source pickers and set dividers); a stored row only has
    /// name + slug, so falling back to a bare ref is the offline/unknown-artist case.
    /// `phish/<date>` opens the phish.in show.
    public func showSummary(artists: [ArtistRef]) -> ShowSummary {
        let artist: ArtistRef
        if artistKey == PHISH.id {
            artist = PHISH
        } else if let real = artists.first(where: { $0.backend == .relisten && $0.id == artistKey }) {
            artist = real
        } else {
            artist = ArtistRef(backend: .relisten, id: artistKey, name: artistName)
        }
        return ShowSummary(artist: artist, date: date, venue: venue, location: location)
    }
}

/// What a caller knows about a show when toggling its heart.
public struct FavoriteShowRecord: Equatable, Sendable {
    public let artistKey: String
    public let artistName: String
    public let date: String
    public let venue: String?
    public let location: String?

    public init(artistKey: String, artistName: String, date: String, venue: String? = nil, location: String? = nil) {
        self.artistKey = artistKey
        self.artistName = artistName
        self.date = date
        self.venue = venue
        self.location = location
    }

    public var showKey: String { "\(artistKey)/\(date)" }
}

/// Locally favorited shows (#917), modeled on `Favorites`: low-cardinality preference data in
/// `UserDefaults` as JSON rows with tombstones so deletions sync (last-writer-wins).
@MainActor
public final class FavoriteShows: ObservableObject {
    private let defaults: UserDefaults
    private static let rowsStorageKey = "favorite_show_rows_json"
    private static let dirtyKey = "favorite_show_dirty_keys"

    @Published public private(set) var active: [FavoriteShowSyncRow]
    private var rows: [String: FavoriteShowSyncRow]
    private var dirtyKeys: Set<String>

    /// Fires after a local `toggle` so the app can push right away instead of waiting for the
    /// timer or reactivation. Deliberately not fired from `applyFromSync` (that would loop pull→push).
    public var onLocalChange: (() -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var loaded: [FavoriteShowSyncRow] = []
        if let raw = defaults.string(forKey: Self.rowsStorageKey),
           let data = raw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([FavoriteShowSyncRow].self, from: data) {
            loaded = decoded
        }
        rows = Dictionary(loaded.map { ($0.showKey, $0) }, uniquingKeysWith: { a, b in a.updatedAt >= b.updatedAt ? a : b })
        if let savedDirty = defaults.stringArray(forKey: Self.dirtyKey) {
            dirtyKeys = Set(savedDirty)
        } else {
            dirtyKeys = Set(rows.keys)
            defaults.set(Array(dirtyKeys).sorted(), forKey: Self.dirtyKey)
        }
        active = []
        active = Self.activeRows(rows)
    }

    public func contains(_ showKey: String) -> Bool {
        if let row = rows[showKey] { return row.deletedAt == nil }
        return false
    }

    public func toggle(_ record: FavoriteShowRecord) {
        let key = record.showKey
        // Strictly increasing per key so a re-toggle within one millisecond still wins LWW.
        let now = max(Int64(Date().timeIntervalSince1970 * 1000), (rows[key]?.updatedAt ?? 0) + 1)
        let removing = contains(key)
        rows[key] = FavoriteShowSyncRow(
            showKey: key, artistKey: record.artistKey, artistName: record.artistName, date: record.date,
            venue: record.venue, location: record.location, updatedAt: now, deletedAt: removing ? now : nil)
        dirtyKeys.insert(key)
        refresh()
        onLocalChange?()
    }

    public func changedSince(_ since: Int64, onlyLocalDirty: Bool = false) -> [FavoriteShowSyncRow] {
        rows.values
            .filter { (!onlyLocalDirty || dirtyKeys.contains($0.showKey)) && $0.updatedAt > since }
            .sorted { $0.updatedAt < $1.updatedAt }
    }

    @discardableResult
    public func applyFromSync(_ changes: [FavoriteShowSyncRow]) -> Int {
        var accepted = 0
        for change in changes {
            if let existing = rows[change.showKey], existing.updatedAt > change.updatedAt { continue }
            rows[change.showKey] = change
            dirtyKeys.remove(change.showKey)
            accepted += 1
        }
        guard accepted > 0 else { return 0 }
        refresh()
        return accepted
    }

    func markPushed(_ pushed: [FavoriteShowSyncRow]) {
        var changed = false
        for item in pushed where rows[item.showKey]?.updatedAt == item.updatedAt {
            if dirtyKeys.remove(item.showKey) != nil {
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

    private func refresh() {
        defaults.set(Array(dirtyKeys).sorted(), forKey: Self.dirtyKey)
        active = Self.activeRows(rows)
        let sorted = rows.values.sorted { $0.showKey < $1.showKey }
        if let encoded = try? JSONEncoder().encode(sorted), let raw = String(data: encoded, encoding: .utf8) {
            defaults.set(raw, forKey: Self.rowsStorageKey)
        }
    }

    private static func activeRows(_ rows: [String: FavoriteShowSyncRow]) -> [FavoriteShowSyncRow] {
        rows.values.filter { $0.deletedAt == nil }.sorted { $0.updatedAt > $1.updatedAt }
    }
}
