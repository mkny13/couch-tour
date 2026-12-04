import CouchTourKit
import SwiftUI

/// Local heart for a Relisten show in the show-detail header (#917), where `ShowLikeButton`
/// hides itself. Keyed by artist slug + date so the same date under another artist is a
/// different favorite; syncs through `favoriteShowChanges`.
struct FavoriteShowButton: View {
    let summary: ShowSummary

    @EnvironmentObject private var favoriteShows: FavoriteShows
    @Environment(\.ledgerColors) private var colors

    private var record: FavoriteShowRecord {
        FavoriteShowRecord(
            artistKey: summary.artist.id, artistName: summary.artist.name, date: summary.date,
            venue: summary.venue, location: summary.location)
    }

    var body: some View {
        let on = favoriteShows.contains(record.showKey)
        Button {
            favoriteShows.toggle(record)
        } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(.system(size: 14))
                .frame(height: 38)
                .padding(.horizontal, 14)
                .foregroundStyle(on ? colors.accentTintText : colors.textSubtle)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(on ? colors.accent : colors.controlOutline, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Remove from favorite shows" : "Favorite this show")
        .accessibilityIdentifier(AXIdentifiers.showFavorite)
    }
}
