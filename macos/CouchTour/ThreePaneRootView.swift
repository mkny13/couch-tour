import AppKit
import CouchTourKit
import SwiftUI

private let periodicSyncInterval: Duration = .seconds(15 * 60)

/// 3-Pane Desktop Root View for macOS Couch Tour (Screen 2A/2B/2C/2E).
/// Left Pane: Fixed Sidebar (~236px) - Navigation, Favorites, and Sync.
/// Center Pane: Flexible Content (Home, Search, Show Detail, Library).
/// Right Pane: Fixed Player Rail (392px) - Active Show, Waveform Scrubber, Up Next Queue.
struct ThreePaneRootView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.ledgerColors) private var colors
    @FocusState private var searchFieldFocused: Bool

    @State private var favoritesLoaded = false
    @State private var favoritedArtists: [ArtistRef] = []
    @State private var followedChannels: [SidebarFollowedChannel] = []
    @State private var relistenArtists: [ArtistRef] = []
    /// Whether the `.search` on top of the path was pushed by typing, so only that one closes
    /// when the field empties. Search opened from the sidebar stays put while its query is
    /// cleared (#730).
    @State private var searchOpenedByTyping = false

    var body: some View {
        HStack(spacing: 0) {
            // Left Sidebar
            SidebarView(
                favoritedArtists: favoritedArtists,
                followedChannels: followedChannels,
                isFavoritesLoaded: favoritesLoaded,
                onSelectArtist: { artist in
                    appModel.navigate(to: .artist(artist))
                },
                onSelectChannel: { channel in
                    appModel.jump(to: .youtubeChannel(.channelId(channel.channelId), title: channel.title))
                }
            )
            .layoutPriority(1)

            Divider().overlay(colors.panelBorder)

            // Center Content Pane
            VStack(spacing: 0) {
                NavigationStack(path: $appModel.path) {
                    HomeView()
                        .navigationDestination(for: Route.self) { destination(for: $0) }
                }
                .frame(minWidth: 0, maxWidth: .infinity)
                .navigationTitle("Couch Tour")
                .toolbar {
                    BackButtonToolbarItem()
                    ToolbarItem(placement: .navigation) {
                        Breadcrumb()
                    }
                    ToolbarItem(placement: .primaryAction) {
                        CastRoutePickerButton()
                    }
                    ToolbarItem(placement: .primaryAction) {
                        searchField
                    }
                    ToolbarItem(placement: .primaryAction) {
                        FeedbackButton(currentScreen: appModel.path.last?.crumbTitle ?? "Home")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            appModel.showNowPlaying.toggle()
                        } label: {
                            Label("Expanded Player", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                    }
                }
            }
            .frame(minWidth: 500, maxWidth: .infinity)
            .clipped()
            .background(colors.background)

            Divider().overlay(colors.panelBorder)

            // Right Player Rail
            PlayerRailView()
                .layoutPriority(1)
        }
        .background(colors.background)
        .sheet(isPresented: $appModel.showNowPlaying) {
            ExpandedNowPlayingView()
        }
        .sheet(isPresented: $appModel.showOpenURL) {
            OpenURLSheet { ref in
                appModel.showOpenURL = false
                if case .youtube(let yt) = ref {
                    if case .channel(let locator) = yt {
                        appModel.path.append(.youtubeChannel(locator, title: externalSourcePlaceholderTitle(ref)))
                    } else {
                        player.playYoutube(ref: yt)
                    }
                } else {
                    appModel.path.append(.externalSource(ref, title: externalSourcePlaceholderTitle(ref)))
                }
            } onCancel: {
                appModel.showOpenURL = false
            }
        }
        .task {
            if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_THREE_PANE_AUDIT"] == "1" {
                player.audioCache = await UITestAudioFixture.makeCache()
            }
            // Now Playing first (#963): everything below waits on the restore it runs.
            await appModel.restoreNowPlaying(player: player)
            appModel.syncNow()
            await loadFavorites()
            while !Task.isCancelled {
                try? await Task.sleep(for: periodicSyncInterval)
                // Inactive apps resync on activation instead (#505).
                if PeriodicSyncPolicy.shouldSync(appIsActive: NSApp.isActive) {
                    appModel.syncNow()
                }
            }
        }
        // Not onChange: this view observes appModel, not the favorites inside it, so onChange only ran
        // once something else redrew the view and the sidebar kept a removed artist until then.
        .onReceive(appModel.favorites.$keys.dropFirst()) { _ in
            Task { await loadFavorites() }
        }
        .onChange(of: appModel.searchQuery) { _, _ in syncSearchRoute() }
        .onChange(of: appModel.path) { _, path in
            if path.last != .search { searchOpenedByTyping = false }
        }
        .onChange(of: appModel.focusSearchField) { _, shouldFocus in
            guard shouldFocus else { return }
            searchFieldFocused = true
            appModel.focusSearchField = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Coming back to the foreground with an empty player re-runs the restore (#963).
            if player.canRestoreQueue { Task { await appModel.restoreNowPlaying(player: player) } }
            appModel.syncNow()
        }
    }

    private func loadFavorites() async {
        if relistenArtists.isEmpty {
            relistenArtists = (try? await RelistenCatalogSource.shared.artists()) ?? []
        }
        let merged = mergeArtists(relistenArtists: relistenArtists, favorites: appModel.favorites.keys)
        favoritedArtists = merged.filter { appModel.favorites.keys.contains($0.key) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        followedChannels = await resolveSidebarFollowedChannels(
            favoriteKeys: appModel.favorites.keys,
            cache: appModel.youtubeChannelCache
        )
        favoritesLoaded = true
    }

    @ViewBuilder
    private func destination(for route: Route) -> some View {
        Group {
            switch route {
            case .artists:
                ArtistsView()
            case .listening:
                ListeningView()
            case .playlists:
                LocalPlaylistsView()
                    .accessibilityIdentifier(AXIdentifiers.libraryScreen)
            case .publicPlaylists:
                PublicPlaylistsView()
            case .publicPlaylist(let playlist):
                PublicPlaylistView(summary: playlist)
            case .search:
                SearchView()
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(AXIdentifiers.searchScreen)
            case .artist(let artist):
                PeriodsView(artist: artist)
            case .period(let artist, let period):
                ShowsView(artist: artist, period: period)
            case .show(let show):
                ShowDetailView(show: show)
            case .localPlaylist(let playlist):
                LocalPlaylistView(playlistId: playlist.id)
            case .youtube(let video):
                YouTubeVideoView(video: video)
            case .youtubeChannel(let locator, let title):
                YouTubeChannelView(locator: locator, initialTitle: title)
            case .externalSource(let ref, let title):
                ExternalSourceView(ref: ref, initialTitle: title)
            case .venue(let venue):
                VenueView(venue: venue)
            case .tag(let tag):
                TagView(tag: tag)
            case .tagsIndex:
                TagsIndexView()
            }
        }
        .navigationBarBackButtonHidden(true)
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(colors.textMuted)
                .accessibilityHidden(true)

            TextField("Artists, songs, venues, dates…", text: $appModel.searchQuery)
                .textFieldStyle(.plain)
                .frame(width: 200)
                .focused($searchFieldFocused)
                .accessibilityLabel("Search")

            if !appModel.searchQuery.isEmpty {
                Button {
                    appModel.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(colors.textMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(colors.surface, in: Capsule())
    }

    /// Typing opens the results screen; clearing the field closes it again. Only when `.search`
    /// is the *top* of the path, so a search made before drilling into a hit doesn't yank the
    /// user back out of the show they opened, and only when typing opened it.
    private func syncSearchRoute() {
        let term = appModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.count >= 3 {
            if appModel.path.last != .search {
                appModel.path.append(.search)
                searchOpenedByTyping = true
            }
        } else if term.isEmpty, appModel.path.last == .search, searchOpenedByTyping {
            appModel.path.removeLast()
        }
    }
}

