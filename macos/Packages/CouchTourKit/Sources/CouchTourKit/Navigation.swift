/// Every place the macOS window can be, as one type.
///
/// The sidebar is gone (D203) and the window has a single `NavigationStack`, so this replaces
/// both `SidebarSection` and the nine per-view `navigationDestination(for:)` declarations that
/// used to be scattered across the browse, search, and playlist screens. Two things fall out of
/// that consolidation:
///
/// - The stack's path is a typed `[Route]` rather than a `NavigationPath`, because the toolbar
///   breadcrumb has to *read* the trail and `NavigationPath` is type-erased.
/// - Search no longer needs a private wrapper type for show hits. SwiftUI allows one
///   `navigationDestination` per data type per stack, so pushing `ShowSummary` from two screens
///   used to require one of them to disguise it; with a single enum there's only one destination.
///
/// Lives here rather than in the app target for the same reason `PlayerBarDestination` does:
/// it's a pure model with no SwiftUI in it, and being here is what makes it testable. The
/// design-system views this batch also added are UI and stay out of this package.
public enum Route: Hashable {
    case artists
    /// Continue Listening and History merged into one screen (D203, superseding D171).
    case listening
    case playlists
    /// phish.in's public community playlists (#428), and one of them.
    case publicPlaylists
    case publicPlaylist(PublicPlaylistSummary)
    case search
    case artist(ArtistRef)
    case period(artist: ArtistRef, period: PeriodRef)
    case show(ShowSummary)
    case localPlaylist(LocalPlaylist)
    /// A video from an artist's YouTube channel (#230). Nothing pushes it yet — the
    /// click-back wiring in the player rail / Now Playing surfaces lands with playback
    /// (#231) — but the route and its crumb are defined here so that wiring only has to
    /// push a value that already routes.
    case youtube(YouTubeVideo)
    /// A YouTube channel page opened from a pasted channel URL (#1112).
    case youtubeChannel(YouTubeChannelLocator, title: String)
    /// A pasted archive.org item or M3U playlist (#882). `title` is the crumb: the route has
    /// to name itself before the fetch that finds the real title has finished.
    case externalSource(ExternalSourceRef, title: String)
    /// Shows by favorite artists at one venue (#907). Nothing links here yet; #905's macOS link
    /// sub-issue does.
    case venue(VenueRef)
    /// Shows and tracks carrying a phish.in tag (#988).
    case tag(TagRef)
    /// All phish.in tags grouped by category (#988).
    case tagsIndex

    /// This route's own segment of the breadcrumb — and, via the trail's last element, the
    /// screen name a feedback issue is filed against (`FeedbackButton`). A show's date or an
    /// artist's name is better metadata than the sidebar section name it replaced.
    public var crumbTitle: String {
        switch self {
        case .artists: return "Artists"
        case .listening: return "Listening"
        case .playlists: return "Playlists"
        case .publicPlaylists: return "Public Playlists"
        case .publicPlaylist(let playlist): return playlist.name
        case .search: return "Search"
        case .artist(let artist): return artist.name
        case .period(_, let period): return period.label
        case .show(let show): return show.date
        case .localPlaylist(let playlist): return playlist.name
        case .youtube(let video): return video.title
        case .youtubeChannel(_, let title): return title
        case .externalSource(_, let title): return title
        case .venue(let venue): return venue.name
        case .tag(let tag): return tag.name
        case .tagsIndex: return "Tags"
        }
    }
}

/// The app name, then one segment per level drilled in. An empty path is Home, which is why the
/// root crumb is always present — the window is never nowhere.
public func breadcrumbTrail(path: [Route]) -> [String] {
    ["Couch Tour"] + path.map(\.crumbTitle)
}

/// The whole path a player-bar (or Now Playing inspector) click should land on, not just the
/// destination itself.
///
/// D202 solved this by *replacing* the Artists section's path with a single entry, so Back
/// always popped somewhere coherent instead of onto whatever the user had browsed to earlier.
/// With one stack for the window that property is cheaper to keep and worth more: synthesizing
/// the levels above the destination means Back walks up through them and the breadcrumb reads
/// as a real path rather than a lone leaf.
public func routes(for destination: PlayerBarDestination) -> [Route] {
    switch destination {
    case .artist(let artist):
        return [.artists, .artist(artist)]
    case .show(let show):
        return [.artists, .artist(show.artist), .show(show)]
    case .venue(let venue):
        // The venue page lists shows by favorite artists, so the artist level above it is only
        // synthesized when the click came from one artist's slice.
        if let artist = venue.artist { return [.artists, .artist(artist), .venue(venue)] }
        return [.artists, .venue(venue)]
    case .tag(let tag):
        return [.artists, .artist(PHISH), .tag(tag)]
    case .externalSource(let ref, let title):
        return [.externalSource(ref, title: title)]
    }
}

/// Browser-style Back/Forward over the window's one path (#1083).
///
/// Back used to pop `path` and throw the screen away. This keeps what Back pops on `forward`
/// so Forward can restore it, and any other change to the path (a push, a breadcrumb jump, a
/// ⌘1–⌘4 jump) is new navigation and clears `forward`, as a browser does. Pure, so the stack
/// rules are tested here rather than through the app target.
public struct NavigationHistory: Equatable {
    /// The current trail; empty is Home.
    public private(set) var path: [Route]
    /// Screens Back has left, nearest first: `forward[0]` is where Forward goes.
    public private(set) var forward: [Route]

    /// One entry in a Back or Forward history menu. `index` is what to pass back to
    /// `jumpBack(toDepth:)` / `jumpForward(toOffset:)`.
    public struct MenuItem: Equatable {
        public let index: Int
        public let title: String
    }

    public init(path: [Route], forward: [Route] = []) {
        self.path = path
        self.forward = forward
    }

    public var canGoBack: Bool { !path.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }

    @discardableResult
    public mutating func goBack() -> Bool {
        guard let top = path.popLast() else { return false }
        forward.insert(top, at: 0)
        return true
    }

    @discardableResult
    public mutating func goForward() -> Bool {
        guard !forward.isEmpty else { return false }
        path.append(forward.removeFirst())
        return true
    }

    /// Truncates to `depth` levels (0 is Home), keeping every skipped screen on `forward` in
    /// order so Forward walks back through them one at a time.
    public mutating func jumpBack(toDepth depth: Int) {
        guard depth >= 0, depth < path.count else { return }
        forward = Array(path[depth...]) + forward
        path.removeSubrange(depth...)
    }

    /// Moves forward to the screen at `offset` in `forward`, landing on it with the screens in
    /// between pushed on the path, and leaving later ones on `forward`.
    public mutating func jumpForward(toOffset offset: Int) {
        guard offset >= 0, offset < forward.count else { return }
        path += forward[...offset]
        forward.removeFirst(offset + 1)
    }

    /// Any path change that isn't Back/Forward. An unchanged path isn't navigation — SwiftUI
    /// can write the same value back through the stack's binding — so it keeps `forward`.
    public mutating func navigate(to newPath: [Route]) {
        guard newPath != path else { return }
        path = newPath
        forward = []
    }

    /// Earlier screens, nearest first, ending at Home.
    public var backMenuItems: [MenuItem] {
        (0..<path.count).reversed().map { depth in
            MenuItem(index: depth, title: depth == 0 ? "Home" : path[depth - 1].crumbTitle)
        }
    }

    /// Later screens, nearest first.
    public var forwardMenuItems: [MenuItem] {
        forward.enumerated().map { MenuItem(index: $0.offset, title: $0.element.crumbTitle) }
    }
}
