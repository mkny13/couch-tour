public enum AXIdentifiers {
    // Sidebar
    public static let sidebarNavHome = "sidebar.nav.home"
    public static let sidebarNavArtists = "sidebar.nav.artists"
    public static let sidebarNavSearch = "sidebar.nav.search"
    public static let sidebarNavLibrary = "sidebar.nav.library"
    public static let sidebarNavHistory = "sidebar.nav.history"
    public static let sidebarNavSettings = "sidebar.nav.settings"
    public static let sidebarProfile = "sidebar.profile"
    
    public static let sidebarFavoritesHeader = "sidebar.favorites.header"
    public static let sidebarFavoritesList = "sidebar.favorites.list"
    public static let sidebarFavoritesRow = "sidebar.favorites.row"
    public static let sidebarFavoritesChannelRow = "sidebar.favorites.channelRow"

    // Toolbar Back / Forward (#1083)
    public static let navBack = "nav.back"
    public static let navForward = "nav.forward"

    // Home
    public static let homeInProgress = "home.in_progress"
    public static let homeNextTourStops = "home.next_tour_stops"
    public static let homeDiscover = "home.discover"
    public static let homeTrackTour = "home.track_tour"
    public static let tourPickerSheet = "tour_picker.sheet"
    public static let homeBrowsePlaylists = "home.browse_playlists"
    public static let homeFollowedChannels = "home.followed_channels"
    public static let homeFollowedChannelCard = "home.followed_channels.card"
    public static let homeNextStopYouTubeRow = "home.next_tour_stops.youtube"

    // Destination screens (#520)
    public static let homeScreen = "home.screen"
    public static let artistsScreen = "artists.screen"
    public static let searchScreen = "search.screen"
    public static let libraryScreen = "library.screen"
    public static let historyScreen = "history.screen"
    public static let settingsScreen = "settings.screen"

    // Home cards (#520)
    public static let homeInProgressCard = "home.in_progress.card"
    public static let homeInProgressMenu = "home.in_progress.menu"
    public static let homeInProgressClear = "home.in_progress.clear"
    public static let homeNextStopChip = "home.next_tour_stops.chip"

    // Artists, artist screen, shows (#520)
    public static let artistsList = "artists.list"
    public static let artistsRow = "artists.row"
    // The star on an artists.row — the only favorite toggle on Mac (#406 sync smoke).
    public static let artistsFavorite = "artists.favorite"
    public static let artistScreen = "artist.screen"
    public static let artistPeriodRow = "artist.period.row"
    public static let showsList = "shows.list"
    public static let showsRow = "shows.row"
    public static let venueScreen = "venue.screen"
    public static let venueList = "venue.list"
    public static let venueRow = "venue.row"
    public static let tagScreen = "tag.screen"
    public static let tagRowShow = "tag.row.show"
    public static let tagRowTrack = "tag.row.track"
    public static let tagsIndex = "tags.index"
    public static let tagsRow = "tags.row"
    public static let showDetail = "show.detail"
    public static let showPlay = "show.play"
    /// Replaces `showPlay` on a show in progress; the smoke runner's `show.play` matches both.
    public static let showPlayResume = "show.play.resume"
    public static let showFavorite = "show.favorite"

    // Entity links (#909): `<surface>.link.<entity>`
    public static let playerbarLinkArtist = "playerbar.link.artist"
    public static let playerbarLinkDate = "playerbar.link.date"
    public static let playerbarLinkVenue = "playerbar.link.venue"
    public static let nowplayingLinkArtist = "nowplaying.link.artist"
    public static let nowplayingLinkDate = "nowplaying.link.date"
    public static let nowplayingLinkVenue = "nowplaying.link.venue"
    // Show-ended "Continue to <date> at <venue>?" prompt (#906)
    public static let nowplayingPostShowPrompt = "nowplaying.post_show_prompt"
    public static let nowplayingPostShowPlay = "nowplaying.post_show_prompt.play"
    public static let nowplayingPostShowDismiss = "nowplaying.post_show_prompt.dismiss"
    public static let homeInProgressLinkArtist = "home.inprogress.link.artist"
    public static let homeInProgressLinkDate = "home.inprogress.link.date"
    public static let homeInProgressLinkVenue = "home.inprogress.link.venue"
    public static let homeInProgressMissingM3uRecord = "home.inprogress.missing_m3u_record"
    public static let homeNextStopLinkArtist = "home.nextstop.link.artist"
    public static let homeNextStopLinkDate = "home.nextstop.link.date"
    public static let homeNextStopLinkVenue = "home.nextstop.link.venue"
    public static let homeDiscoverLinkArtist = "home.discover.link.artist"
    public static let homeDiscoverLinkDate = "home.discover.link.date"
    public static let homeDiscoverLinkVenue = "home.discover.link.venue"
    public static let listeningLinkArtist = "listening.link.artist"
    public static let listeningLinkDate = "listening.link.date"
    public static let listeningLinkVenue = "listening.link.venue"
    public static let listeningMissingM3uRecord = "listening.missing_m3u_record"
    public static let showLinkArtist = "show.link.artist"
    public static let showLinkVenue = "show.link.venue"
    public static let showLinkTag = "show.link.tag"
    public static let showsLinkVenue = "shows.link.venue"
    public static let searchLinkArtist = "search.link.artist"
    public static let searchLinkDate = "search.link.date"
    public static let searchLinkVenue = "search.link.venue"
    public static let playlistLinkVenue = "playlist.link.venue"
    public static let playlistLinkDate = "playlist.link.date"

    // Library (#520)
    public static let libraryRow = "library.row"
    public static let libraryHistoryLink = "library.history_link"
    public static let libraryPlayError = "library.play_error"
    public static let libraryOpenURL = "library.openurl"

    // Open URL / external sources (#882)
    public static let openURLField = "openurl.field"
    public static let externalSourcePlay = "externalsource.play"
    public static let externalSourceSave = "externalsource.save"
    public static let externalSourceSetHeader = "externalsource.setheader"
    public static let externalSourceTrack = "externalsource.track"
    public static let externalSourceTrackPlaying = "externalsource.track.playing"

    // YouTube channel page (#1112)
    public static let youtubeChannelScreen = "youtubeChannel.screen"
    public static let youtubeChannelHeardCount = "youtubeChannel.heardCount"
    public static let youtubeChannelSortToggle = "youtubeChannel.sortToggle"
    public static let youtubeChannelTabUploads = "youtubeChannel.tabUploads"
    public static let youtubeChannelTabPlaylists = "youtubeChannel.tabPlaylists"
    public static let youtubeChannelVideoRow = "youtubeChannel.videoRow"
    public static let youtubeChannelPlaylistRow = "youtubeChannel.playlistRow"
    public static let youtubeChannelPlaylistPlay = "youtubeChannel.playlistPlay"
    public static let youtubeChannelMissingKey = "youtubeChannel.missingKey"
    public static let youtubeChannelError = "youtubeChannel.error"
    public static let youtubeChannelRetry = "youtubeChannel.retry"
    public static let youtubeChannelFollow = "youtubeChannel.follow"
    public static let youtubeChannelTourMenu = "youtubeChannel.tourMenu"

    // Public playlists (#428)
    public static let publicPlaylistsList = "public_playlists.list"
    public static let publicPlaylistTracks = "public_playlist.tracks"


    // Search
    public static let searchField = "search.field"
    public static let searchClear = "search.clear"
    public static let searchTabAll = "search.tab.all"
    public static let searchTabArtists = "search.tab.artists"
    public static let searchTabTracks = "search.tab.tracks"
    public static let searchTabShows = "search.tab.shows"
    public static let searchTabSongs = "search.tab.songs"
    public static let searchTabVenues = "search.tab.venues"
    public static let searchTabPlaylists = "search.tab.playlists"

    // Settings diagnostics viewer
    public static let settingsTabSync = "settings.tab.sync"
    public static let settingsDiagnosticsOpen = "settings.diagnostics.open"
    public static let settingsDiagnosticsSummary = "settings.diagnostics.summary"
    public static let settingsDiagnosticsLog = "settings.diagnostics.log"
    public static let settingsDiagnosticsCopy = "settings.diagnostics.copy"
    public static let settingsDiagnosticsClear = "settings.diagnostics.clear"
    public static let settingsDiagnosticsDone = "settings.diagnostics.done"

    // Settings ListenBrainz (#1052)
    public static let settingsListenBrainzToggle = "settings.listenbrainz.toggle"
    public static let settingsListenBrainzToken = "settings.listenbrainz.token"
    public static let settingsListenBrainzTest = "settings.listenbrainz.test"
    public static let settingsListenBrainzStatus = "settings.listenbrainz.status"

    // Sync (#997)
    public static let syncPair = "sync.pair"
    public static let syncCode = "sync.code"
    public static let syncUnlink = "sync.unlink"
    public static let syncSyncNow = "sync.sync_now"

    // Jam Chart
    public static let jamChartNote = "jam_chart.note"
    public static let jamChartSource = "jam_chart.source"

    // Player
    public static let playerRail = "player.rail"
    public static let playerRailTrackTitle = "player.rail.track_title"
    public static let playerRailLike = "player.rail.like"
    public static let playerExpandedTrackTitle = "player.expanded.track_title"
    public static let youtubePlayer = "youtube.player"
    public static let youtubePlayerError = "youtube.player.error"
    // Spinner on the play buttons from press until audio starts (#903).
    public static let playerRailBuffering = "player.rail.buffering"
    public static let playerExpandedBuffering = "player.expanded.buffering"
    // FLAC/MP3 pill for the stream actually playing (#1079).
    public static let playerRailCodec = "player.rail.codec"
    public static let playerExpandedCodec = "player.expanded.codec"
    // Spinner shown until Home's artist catalog resolves (#903); mirrors Android home.loading.
    public static let homeLoading = "home.loading"

    // Bug report sheet (#902)
    public static let feedbackButton = "feedback.button"
    public static let feedbackTitle = "feedback.title"
    public static let feedbackDescription = "feedback.description"
    public static let feedbackSend = "feedback.send"
}
