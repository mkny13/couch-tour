import Foundation

/// Case-insensitive name lookup into phish.in's `/tags` catalog (#988). Returns `nil` for
/// unknown names, Relisten synthetic badges (`SBD`, `Matrix?`, `FLAC`), or when the catalog
/// hasn't loaded, so unresolved badges stay plain text.
public func resolveTagSlug(name: String, in catalog: [TagInfo]) -> String? {
    let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !target.isEmpty else { return nil }
    return catalog.first {
        $0.name.caseInsensitiveCompare(target) == .orderedSame
    }?.slug
}

/// Session-cached phish.in `/tags` catalog (#988).
public actor TagCatalog {
    public static let shared = TagCatalog()

    private let fetch: @Sendable () async throws -> [TagInfo]
    private var cached: [TagInfo]?

    public init(fetch: @escaping @Sendable () async throws -> [TagInfo] = { try await PhishInAPI.tags() }) {
        self.fetch = fetch
    }

    public func tags() async throws -> [TagInfo] {
        if let cached { return cached }
        let loaded = try await fetch()
        cached = loaded
        return loaded
    }

    public func resolveSlug(name: String) async -> String? {
        guard let list = try? await tags() else { return nil }
        return resolveTagSlug(name: name, in: list)
    }
}

public struct TagShowsPage: Equatable, Sendable {
    public let shows: [ShowSummary]
    public let hasMore: Bool

    public init(shows: [ShowSummary], hasMore: Bool) {
        self.shows = shows
        self.hasMore = hasMore
    }
}

public struct TagTracksPage: Equatable, Sendable {
    public let tracks: [PlayableTrack]
    public let hasMore: Bool

    public init(tracks: [PlayableTrack], hasMore: Bool) {
        self.tracks = tracks
        self.hasMore = hasMore
    }
}

public enum TagShows {
    public static func loadShows(slug: String, page: Int = 1, perPage: Int = 50) async throws -> TagShowsPage {
        let result = try await PhishInAPI.showsForTag(slug: slug, page: page, perPage: perPage)
        return TagShowsPage(
            shows: result.shows.map { $0.toShowSummary() },
            hasMore: result.currentPage < result.totalPages
        )
    }

    public static func loadTracks(slug: String, page: Int = 1, perPage: Int = 50) async throws -> TagTracksPage {
        let result = try await PhishInAPI.tracksForTag(slug: slug, page: page, perPage: perPage)
        return TagTracksPage(
            tracks: result.tracks.map { $0.toPlayableTrack(showArt: $0.showAlbumCoverUrl) },
            hasMore: result.currentPage < result.totalPages
        )
    }
}
