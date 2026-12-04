import CouchTourKit
import SwiftUI

/// Shows by favorite artists at one venue (#907). Reached via `Route.venue`; nothing links here
/// yet (#905's macOS link sub-issue).
struct VenueView: View {
    let venue: VenueRef

    @EnvironmentObject private var favorites: Favorites
    @State private var result: VenueShowsResult?

    var body: some View {
        Group {
            if let result {
                VStack(spacing: 0) {
                    if !result.failedArtists.isEmpty {
                        Text("Couldn't load \(result.failedArtists.map(\.name).joined(separator: ", ")). Showing the rest.")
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
        .navigationTitle(venue.name)
        .task { await load() }
    }

    private func load() async {
        result = nil
        // Favorites are stored as keys, so resolve them against the catalogs. A catalog that
        // fails to load just leaves its favorites out rather than failing the page.
        var all: [ArtistRef] = [PHISH]
        if let relisten = try? await RelistenCatalogSource.shared.artists() { all += relisten }
        let artists = venueSearchArtists(origin: venue.artist, favoriteKeys: favorites.keys, allArtists: all)
        result = await VenueShows.load(venue: venue, artists: artists)
    }
}
