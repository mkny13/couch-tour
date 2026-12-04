import SwiftUI
import CouchTourKit

/// Which part of a show a link names.
enum LinkedEntity {
    case date, artist, venue
}

/// A show date, artist or venue rendered as a link (#909).
///
/// Plain text that underlines on hover with a pointing-hand cursor. It keeps whatever font and
/// colour the caller applies, so a link looks like the text it replaced until the pointer is
/// over it. Being a real `Button`, it wins clicks inside its own bounds when it sits in a row
/// whose whole body is clickable (see `clickableRow`), and the rest of the row keeps its action.
struct EntityLink: View {
    let text: String
    let identifier: String
    let action: () -> Void

    @State private var hovering = false

    init(_ text: String, identifier: String, action: @escaping () -> Void) {
        self.text = text
        self.identifier = identifier
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(text).underline(hovering)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            guard inside != hovering else { return }
            hovering = inside
            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        // A link that disappears under the pointer (navigation) never gets its exit event;
        // without this the pointing hand would stay pushed on the cursor stack.
        .onDisappear {
            if hovering { NSCursor.pop(); hovering = false }
        }
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(text)
    }
}

extension EntityLink {
    /// Walks the whole path for a player-bar-style destination (`routes(for:)`), so Back goes up
    /// through the artist.
    init(_ text: String, identifier: String, destination: PlayerBarDestination, appModel: AppModel) {
        self.init(text, identifier: identifier) { appModel.navigate(to: destination) }
    }

    /// A show's date.
    static func date(_ show: ShowSummary, text: String? = nil, id: String, appModel: AppModel) -> EntityLink {
        EntityLink(text ?? formatShowDate(show.date), identifier: id, destination: .show(show), appModel: appModel)
    }

    /// A show's artist; `text` lets a row keep its abbreviated label.
    static func artist(_ artist: ArtistRef, text: String? = nil, id: String, appModel: AppModel) -> EntityLink {
        EntityLink(text ?? artist.name, identifier: id, destination: .artist(artist), appModel: appModel)
    }

    /// A show's venue, shown as `text` (usually `show.where_`).
    static func venue(_ show: ShowSummary, text: String? = nil, id: String, appModel: AppModel) -> EntityLink? {
        guard let venue = venueRef(for: show) else { return nil }
        return EntityLink(text ?? venue.name, identifier: id, destination: .venue(venue), appModel: appModel)
    }
}

/// The venue a show was played at, or nil when the catalog gave none.
func venueRef(for show: ShowSummary) -> VenueRef? {
    guard let name = show.venue, !name.isEmpty else { return nil }
    return VenueRef(name: name, location: show.location, artist: show.artist)
}

extension View {
    /// Makes a whole row clickable *behind* its content, so `EntityLink`s placed inside keep
    /// their own hit area instead of being swallowed by one outer `Button` (which would also
    /// merge their accessibility elements into it).
    func clickableRow(identifier: String? = nil, action: @escaping () -> Void) -> some View {
        background(
            Button(action: action) {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(identifier ?? "")
        )
    }
}

extension AppModel {
    /// Opens the show, artist or venue behind an In Progress / history row. Those rows only
    /// store display strings, so the show is resolved first (cheap: `resolveNavigationTarget`
    /// doesn't build a queue). Returns an error message for the caller's alert, nil on success.
    /// Only show and recording queues name a show; any other queue has nothing to open.
    func open(_ entity: LinkedEntity, of row: PlaybackProgress) async -> String? {
        do {
            let target = try await resolveNavigationTarget(
                for: row,
                localPlaylistStore: localPlaylistStore,
                likedTracks: likedTracks,
                externalSources: externalSources
            )
            guard case .show(let show) = target else { return nil }
            switch entity {
            case .date: navigate(to: .show(show))
            case .artist: navigate(to: .artist(show.artist))
            case .venue:
                guard let venue = venueRef(for: show) else { return nil }
                navigate(to: .venue(venue))
            }
            return nil
        } catch {
            return "Couldn't open \(row.title): \(error.localizedDescription)"
        }
    }
}

/// True for queues that are a show's tape, the only rows whose date, artist and venue name a
/// show.
func rowNamesAShow(_ row: PlaybackProgress) -> Bool {
    switch parseQueueKey(row.queueKey)?.kind {
    case .show, .recording: return true
    default: return false
    }
}

/// "Venue · City, ST" → "Venue": a stored subtitle's venue part.
func venueName(fromSubtitle subtitle: String) -> String {
    subtitle.components(separatedBy: " · ").first ?? subtitle
}
