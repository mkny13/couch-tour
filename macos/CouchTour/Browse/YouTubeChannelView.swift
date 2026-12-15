import CouchTourKit
import SwiftUI

/// YouTube channel artist page opened from a pasted channel URL (#1112).
/// Shows the channel header ("N of M heard"), oldest-first uploads with a newest-first toggle,
/// and the channel's playlists with `ytlist:` playback.
struct YouTubeChannelView: View {
    let locator: YouTubeChannelLocator
    let initialTitle: String

    @EnvironmentObject private var appModel: AppModel
    @EnvironmentObject private var player: Player
    @Environment(\.ledgerColors) private var colors

    private enum Phase {
        case loading
        case missingKey
        case failed(String)
        case loaded(ChannelInfo)
    }

    private enum Tab: String, CaseIterable {
        case uploads = "Uploads"
        case playlists = "Playlists"
    }

    private enum PlaylistPhase {
        case idle
        case loading
        case failed(String)
        case loaded([ChannelVideo])
    }

    @State private var phase: Phase = .loading
    @State private var uploads: [ChannelVideo] = []
    @State private var playlists: [ChannelPlaylist] = []
    @State private var finishedKeys: Set<String> = []
    @State private var selectedTab: Tab = .uploads
    @State private var newestFirst = false
    @State private var selectedPlaylist: ChannelPlaylist?
    @State private var playlistPhase: PlaylistPhase = .idle
    @State private var tourScope: ChannelTourScope = .uploads
    @State private var scopedPlaylistVideos: [ChannelVideo]?

    private var orderedUploads: [ChannelVideo] {
        tourScopeVideos(uploads: uploads, playlist: nil)
    }

    private var activeScopeVideos: [ChannelVideo] {
        switch tourScope {
        case .uploads:
            return orderedUploads
        case .playlist:
            return tourScopeVideos(uploads: [], playlist: scopedPlaylistVideos ?? [])
        }
    }

    private var tourScopeLabel: String {
        switch tourScope {
        case .uploads:
            return "Tour: Uploads"
        case .playlist(let playlistId):
            let title = playlists.first(where: { $0.id == playlistId })?.title ?? "Playlist"
            return "Tour: \(title)"
        }
    }

    private var displayedUploads: [ChannelVideo] {
        newestFirst ? Array(orderedUploads.reversed()) : orderedUploads
    }

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView("Loading channel…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .missingKey:
                ContentUnavailableView {
                    Label("YouTube API Key Required", systemImage: "key.fill")
                } description: {
                    Text("YouTube channel pages on Mac need a YouTube API key. See Settings / README.")
                        .accessibilityIdentifier(AXIdentifiers.youtubeChannelMissingKey)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't load channel", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                        .accessibilityIdentifier(AXIdentifiers.youtubeChannelError)
                } actions: {
                    Button("Retry") {
                        Task { await loadChannel(forceRefresh: true) }
                    }
                    .accessibilityIdentifier(AXIdentifiers.youtubeChannelRetry)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let info):
                loadedContent(info: info)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXIdentifiers.youtubeChannelScreen)
        .task {
            reloadFinishedKeys()
            await loadChannel(forceRefresh: false)
        }
        .onChange(of: player.isPlaying) { _, _ in
            reloadFinishedKeys()
        }
        .onChange(of: player.youtubeVideo?.id) { _, _ in
            reloadFinishedKeys()
        }
    }

    @ViewBuilder
    private func loadedContent(info: ChannelInfo) -> some View {
        let counts = heardCount(scope: activeScopeVideos, finishedKeys: finishedKeys)
        let artistKey = youtubeChannelArtistKey(info.channelId)
        let isFollowed = appModel.favorites.keys.contains(artistKey)
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                ArtworkView(url: info.thumbnailURL, artist: info.title, size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(info.title.isEmpty ? initialTitle : info.title)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(colors.textPrimary)
                    Text("\(counts.heard) of \(counts.total) heard")
                        .font(.callout)
                        .foregroundStyle(colors.textSubtle)
                        .accessibilityIdentifier(AXIdentifiers.youtubeChannelHeardCount)
                }
                Spacer()
                Menu {
                    Button {
                        selectScope(.uploads, channelId: info.channelId)
                    } label: {
                        if case .uploads = tourScope {
                            Label("Uploads (oldest first)", systemImage: "checkmark")
                        } else {
                            Text("Uploads (oldest first)")
                        }
                    }
                    if !playlists.isEmpty {
                        Divider()
                        ForEach(playlists) { playlist in
                            Button {
                                selectScope(.playlist(playlist.id), channelId: info.channelId)
                            } label: {
                                if case .playlist(let currentId) = tourScope, currentId == playlist.id {
                                    Label(playlist.title, systemImage: "checkmark")
                                } else {
                                    Text(playlist.title)
                                }
                            }
                        }
                    }
                } label: {
                    Label(tourScopeLabel, systemImage: "mappin.and.ellipse")
                }
                .menuStyle(.borderedButton)
                .fixedSize()
                .accessibilityIdentifier(AXIdentifiers.youtubeChannelTourMenu)

                Button {
                    appModel.favorites.toggle(artistKey)
                    appModel.syncNow()
                } label: {
                    Label(isFollowed ? "Following" : "Follow", systemImage: isFollowed ? "star.fill" : "star")
                }
                .buttonStyle(.bordered)
                .tint(isFollowed ? colors.accent : .secondary)
                .accessibilityIdentifier(AXIdentifiers.youtubeChannelFollow)

                Button {
                    Task { await loadChannel(forceRefresh: true) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
            }
            .padding()

            Divider().overlay(colors.panelBorder)

            HStack {
                HStack(spacing: 8) {
                    Button("Uploads") {
                        selectedTab = .uploads
                    }
                    .buttonStyle(.bordered)
                    .tint(selectedTab == .uploads ? colors.accent : .secondary)
                    .accessibilityIdentifier(AXIdentifiers.youtubeChannelTabUploads)

                    Button("Playlists") {
                        selectedTab = .playlists
                    }
                    .buttonStyle(.bordered)
                    .tint(selectedTab == .playlists ? colors.accent : .secondary)
                    .accessibilityIdentifier(AXIdentifiers.youtubeChannelTabPlaylists)
                }

                Spacer()

                if selectedTab == .uploads {
                    Button {
                        newestFirst.toggle()
                    } label: {
                        Label(
                            newestFirst ? "Newest first" : "Oldest first",
                            systemImage: "arrow.up.arrow.down"
                        )
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier(AXIdentifiers.youtubeChannelSortToggle)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            Divider().overlay(colors.panelBorder)

            switch selectedTab {
            case .uploads:
                uploadsList
            case .playlists:
                if let playlist = selectedPlaylist {
                    playlistDetailView(playlist: playlist)
                } else {
                    playlistsList
                }
            }
        }
    }

    @ViewBuilder
    private var uploadsList: some View {
        if displayedUploads.isEmpty {
            ContentUnavailableView("No uploads found", systemImage: "play.rectangle")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(displayedUploads, id: \.videoId) { video in
                YouTubeVideoRow(
                    channelVideo: video,
                    isHeard: finishedKeys.contains(youtubeQueueKey(video.videoId))
                ) { tapped in
                    player.playYoutube(video: tapped)
                    appModel.showNowPlaying = true
                }
                .accessibilityIdentifier(AXIdentifiers.youtubeChannelVideoRow)
            }
        }
    }

    @ViewBuilder
    private var playlistsList: some View {
        if playlists.isEmpty {
            ContentUnavailableView("No playlists on this channel", systemImage: "music.note.list")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(playlists) { playlist in
                Button {
                    selectedPlaylist = playlist
                    Task { await loadPlaylistVideos(playlist: playlist, forceRefresh: false) }
                } label: {
                    HStack(spacing: 14) {
                        ArtworkView(url: playlist.thumbnailURL, artist: playlist.title, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(playlist.title)
                                .font(.system(size: 15))
                                .foregroundStyle(colors.textPrimary)
                                .lineLimit(2)
                            Text("\(playlist.itemCount) \(playlist.itemCount == 1 ? "video" : "videos")")
                                .font(.system(size: 13))
                                .foregroundStyle(colors.textSubtle)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundStyle(colors.textMuted)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AXIdentifiers.youtubeChannelPlaylistRow)
            }
        }
    }

    @ViewBuilder
    private func playlistDetailView(playlist: ChannelPlaylist) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    selectedPlaylist = nil
                    playlistPhase = .idle
                } label: {
                    Label("Playlists", systemImage: "chevron.left")
                }
                .buttonStyle(.bordered)

                Text(playlist.title)
                    .font(.headline)
                    .lineLimit(1)

                Spacer()

                Button {
                    player.playYoutubeFromSavedProgress(
                        ref: .playlist(playlist.id, startVideoId: nil),
                        initialTitle: playlist.title
                    )
                    appModel.showNowPlaying = true
                } label: {
                    Label("Play", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(AXIdentifiers.youtubeChannelPlaylistPlay)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            Divider().overlay(colors.panelBorder)

            switch playlistPhase {
            case .idle, .loading:
                ProgressView("Loading playlist…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't load playlist", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Retry") {
                        Task { await loadPlaylistVideos(playlist: playlist, forceRefresh: true) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let videos):
                let ordered = tourScopeVideos(uploads: [], playlist: videos)
                if ordered.isEmpty {
                    ContentUnavailableView("Playlist is empty", systemImage: "play.rectangle")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(ordered, id: \.videoId) { video in
                        YouTubeVideoRow(
                            channelVideo: video,
                            isHeard: finishedKeys.contains(youtubeQueueKey(video.videoId))
                        ) { tapped in
                            player.playYoutube(video: tapped)
                            appModel.showNowPlaying = true
                        }
                        .accessibilityIdentifier(AXIdentifiers.youtubeChannelVideoRow)
                    }
                }
            }
        }
    }

    private func reloadFinishedKeys() {
        guard let history = try? appModel.progressStore?.history() else { return }
        finishedKeys = Set(history.filter(\.finished).map(\.queueKey))
    }

    private func hasApiKey() -> Bool {
        guard let key = YouTubeAPI.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !key.isEmpty
    }

    private func loadChannel(forceRefresh: Bool) async {
        guard hasApiKey() else {
            phase = .missingKey
            return
        }
        phase = .loading
        let cache = appModel.youtubeChannelCache

        if case .channelId(let channelId) = locator,
           let cached = await cache.getChannel(channelId, forceRefresh: forceRefresh) {
            uploads = cached.uploads
            playlists = cached.playlists
            phase = .loaded(cached.info)
            await loadTourPreference(channelId: cached.info.channelId)
            return
        }

        do {
            let info = try await YouTubeAPI.channel(locator: locator)
            if let cached = await cache.getChannel(info.channelId, forceRefresh: forceRefresh) {
                uploads = cached.uploads
                playlists = cached.playlists
                phase = .loaded(cached.info)
                await loadTourPreference(channelId: cached.info.channelId)
                return
            }

            async let fetchedUploads = info.uploadsPlaylistId.isEmpty
                ? [ChannelVideo]()
                : YouTubeAPI.playlistVideos(playlistId: info.uploadsPlaylistId, max: maxChannelTourVideos)
            async let fetchedPlaylists = YouTubeAPI.playlists(channelId: info.channelId)

            let (loadedUploads, loadedPlaylists) = try await (fetchedUploads, fetchedPlaylists)
            await cache.putChannel(info: info, uploads: loadedUploads, playlists: loadedPlaylists)
            uploads = loadedUploads
            playlists = loadedPlaylists
            phase = .loaded(info)
            await loadTourPreference(channelId: info.channelId)
        } catch let error as YouTubeAPIError {
            switch error {
            case .missingApiKey:
                phase = .missingKey
            case .notFound:
                phase = .failed("YouTube channel not found.")
            }
        } catch let error as APIException where error.code == 403 {
            phase = .failed("YouTube API quota exceeded or access denied (HTTP 403).")
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func loadPlaylistVideos(playlist: ChannelPlaylist, forceRefresh: Bool) async {
        guard hasApiKey() else {
            phase = .missingKey
            return
        }
        playlistPhase = .loading
        let cache = appModel.youtubeChannelCache
        if let cached = await cache.getPlaylistVideos(playlist.id, forceRefresh: forceRefresh) {
            playlistPhase = .loaded(cached)
            return
        }
        do {
            let videos = try await YouTubeAPI.playlistVideos(playlistId: playlist.id, max: maxChannelTourVideos)
            await cache.putPlaylistVideos(playlistId: playlist.id, videos: videos)
            playlistPhase = .loaded(videos)
        } catch let error as YouTubeAPIError where error == .missingApiKey {
            phase = .missingKey
        } catch let error as APIException where error.code == 403 {
            playlistPhase = .failed("YouTube API quota exceeded or access denied (HTTP 403).")
        } catch {
            playlistPhase = .failed(error.localizedDescription)
        }
    }

    private func loadTourPreference(channelId: String) async {
        let pref = try? appModel.progressStore?.getTourPreference(artistKey: youtubeChannelArtistKey(channelId))
        let decoded = decodeChannelScopePreference(pref)
        tourScope = decoded
        if case .playlist(let playlistId) = decoded {
            await loadScopePlaylistVideos(playlistId: playlistId)
        } else {
            scopedPlaylistVideos = nil
        }
    }

    private func selectScope(_ scope: ChannelTourScope, channelId: String) {
        tourScope = scope
        let key = youtubeChannelArtistKey(channelId)
        switch scope {
        case .uploads:
            try? appModel.progressStore?.deleteTourPreference(artistKey: key)
            scopedPlaylistVideos = nil
        case .playlist(let playlistId):
            if let encoded = encodeChannelScopePreference(.playlist(playlistId)) {
                try? appModel.progressStore?.saveTourPreference(
                    ArtistTourPreference(artistKey: key, tourName: encoded)
                )
            }
            scopedPlaylistVideos = nil
            Task { await loadScopePlaylistVideos(playlistId: playlistId) }
        }
    }

    private func loadScopePlaylistVideos(playlistId: String) async {
        let cache = appModel.youtubeChannelCache
        if let cached = await cache.getPlaylistVideos(playlistId, forceRefresh: false) {
            scopedPlaylistVideos = cached
            return
        }
        guard hasApiKey() else { return }
        if let videos = try? await YouTubeAPI.playlistVideos(playlistId: playlistId, max: maxChannelTourVideos) {
            await cache.putPlaylistVideos(playlistId: playlistId, videos: videos)
            if case .playlist(let currentId) = tourScope, currentId == playlistId {
                scopedPlaylistVideos = videos
            }
        }
    }
}
