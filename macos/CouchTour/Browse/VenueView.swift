import CouchTourKit
import SwiftUI

/// Shows by favorite artists at one venue (#907). Reached via `Route.venue`, from every `EntityLink` venue (#909).
struct VenueView: View {
    let venue: VenueRef

    @EnvironmentObject private var favorites: Favorites
    @State private var result: VenueShowsResult?
    /// Set when the Relisten catalog (needed to resolve stored favorite keys) couldn't load, so
    /// the page says results may be incomplete rather than silently omitting those artists.
    @State private var catalogFailed = false

    var body: some View {
        Group {
            if let result {
                VStack(spacing: 0) {
                    if !result.failedArtists.isEmpty || catalogFailed {
                        Text(failureNote(result))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding([.horizontal, .top])
                    }
                    if result.shows.isEmpty {
                        ContentUnavailableView(
                            "No shows found",
                            systemImage: "mappin.slash",
                            description: Text("None of your favorite artists have shows at \(venue.name).")
                        )
                    } else {
                        List(result.shows, id: \.self) { show in
                            NavigationLink(value: Route.show(show)) {
                                VStack(alignment: .leading) {
                                    Text("\(show.artist.name) · \(show.date)")
                                        .accessibilityIdentifier("\(AXIdentifiers.venueRow).\(show.artist.id).\(show.date)")
                                    if let location = show.location, !location.isEmpty {
                                        Text(location).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .accessibilityIdentifier(AXIdentifiers.venueList)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay(alignment: .topLeading) {
            // Present while loading and when empty too, so a link click can be asserted
            // without waiting on the catalog.
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier(AXIdentifiers.venueScreen)
        }
        .navigationTitle(venue.name)
        .task { await load() }
    }

    private func failureNote(_ result: VenueShowsResult) -> String {
        var parts: [String] = []
        if catalogFailed { parts.append("your favorite artists") }
        parts += result.failedArtists.map(\.name)
        return "Couldn't load \(parts.joined(separator: ", ")). Showing the rest."
    }

    private func load() async {
        result = nil
        catalogFailed = false
        // Favorites are stored as keys, so resolve them against the catalogs. A catalog that
        // fails to load leaves its favorites out of the search, which the page flags inline.
        var all: [ArtistRef] = [PHISH]
        do { all += try await RelistenCatalogSource.shared.artists() }
        catch { catalogFailed = true }
        let artists = venueSearchArtists(origin: venue.artist, favoriteKeys: favorites.keys, allArtists: all)
        result = await VenueShows.load(venue: venue, artists: artists)
    }
}
