import Foundation

/// A venue as the user clicked it. Relisten venue UUIDs are per-artist and phish.in uses slugs,
/// so the name is the only cross-backend identity (D-entry for #907); `location` only breaks a
/// tie between same-named venues, and `artist` is whoever's slice the click came from.
public struct VenueRef: Hashable, Sendable {
    public let name: String
    public let location: String?
    public let artist: ArtistRef?

    public init(name: String, location: String? = nil, artist: ArtistRef? = nil) {
        self.name = name
        self.location = location
        self.artist = artist
    }
}

/// Lower-cased, diacritics folded, punctuation dropped, a leading "the" removed, whitespace
/// collapsed — so "The Fillmore" and "Fillmore." agree across backends.
public func normalizeVenueName(_ name: String) -> String {
    let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    var out = ""
    for ch in folded {
        if ch == "'" || ch == "’" || ch == "." { continue }
        out.append(ch.isLetter || ch.isNumber ? ch : " ")
    }
    var words = out.split(whereSeparator: { $0 == " " }).map(String.init)
    if words.count > 1, words.first == "the" { words.removeFirst() }
    return words.joined(separator: " ")
}

/// The origin artist first (so it is never dropped), then every favorite that isn't it.
public func venueSearchArtists(origin: ArtistRef?, favoriteKeys: Set<String>, allArtists: [ArtistRef]) -> [ArtistRef] {
    var result: [ArtistRef] = []
    if let origin { result.append(origin) }
    for artist in allArtists where favoriteKeys.contains(artist.key) && !result.contains(where: { $0.key == artist.key }) {
        result.append(artist)
    }
    return result
}

public struct VenueShowsResult: Equatable, Sendable {
    /// Newest first.
    public let shows: [ShowSummary]
    /// Artists whose lookup threw; their rows are missing, the rest are intact.
    public let failedArtists: [ArtistRef]
}

public enum VenueShows {
    /// Fans out concurrently; one artist failing only drops that artist's rows.
    public static func load(venue: VenueRef, artists: [ArtistRef]) async -> VenueShowsResult {
        let target = normalizeVenueName(venue.name)
        let outcomes = await withTaskGroup(of: (ArtistRef, [ShowSummary]?).self) { group in
            for artist in artists {
                group.addTask {
                    do { return (artist, try await Self.shows(at: venue, target: target, artist: artist)) }
                    catch { return (artist, nil) }
                }
            }
            var all: [(ArtistRef, [ShowSummary]?)] = []
            for await outcome in group { all.append(outcome) }
            return all
        }
        // Not named `shows`: that local would shadow the static `shows(at:)` called above, which
        // the Release compiler on CI reports as a circular reference (#946).
        let found: [ShowSummary] = outcomes.flatMap { $0.1 ?? [] }
        let sorted = found.sorted { (a: ShowSummary, b: ShowSummary) -> Bool in
            if a.date != b.date { return a.date > b.date }
            return a.artist.name < b.artist.name
        }
        let failed = artists.filter { a in outcomes.contains { $0.0.key == a.key && $0.1 == nil } }
        return VenueShowsResult(shows: sorted, failedArtists: failed)
    }

    /// Same-named venues are narrowed by location only when that leaves something; otherwise
    /// all of them are kept rather than silently dropping the artist.
    private static func narrow<T>(_ matches: [T], location: String?, locationOf: (T) -> String?) -> [T] {
        guard matches.count > 1, let location else { return matches }
        let want = normalizeVenueName(location)
        let exact = matches.filter { locationOf($0).map(normalizeVenueName) == want }
        return exact.isEmpty ? matches : exact
    }

    private static func shows(at venue: VenueRef, target: String, artist: ArtistRef) async throws -> [ShowSummary] {
        switch artist.backend {
        case .relisten:
            let matches = narrow(
                try await RelistenAPI.venues(artistIdOrSlug: artist.id).filter { normalizeVenueName($0.name) == target },
                location: venue.location, locationOf: { $0.location })
            var out: [ShowSummary] = []
            for match in matches {
                out += try await RelistenAPI.venue(artistIdOrSlug: artist.id, venueUuid: match.uuid).toShowSummaries(artist: artist)
            }
            return out
        case .phishin:
            let matches = narrow(
                try await PhishInAPI.venues().filter { v in
                    normalizeVenueName(v.name) == target ||
                        v.otherNames.contains { normalizeVenueName($0) == target }
                },
                location: venue.location, locationOf: { $0.location })
            var out: [ShowSummary] = []
            for match in matches {
                out += try await PhishInAPI.showsForVenue(slug: match.slug).map { $0.toShowSummary() }
            }
            return out
        }
    }
}
