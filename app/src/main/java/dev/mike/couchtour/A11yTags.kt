package dev.mike.couchtour

import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId

object A11yTags {
    const val NAV_HOME = "nav.home"
    const val NAV_SEARCH = "nav.search"
    const val NAV_LIBRARY = "nav.library"
    const val NAV_HISTORY = "nav.history"
    const val NAV_SETTINGS = "nav.settings"

    // Spinner shown until Home's artist catalog resolves (#903); mirrors macOS home.loading.
    const val HOME_LOADING = "home.loading"

    const val HOME_SECTION_IN_PROGRESS = "home.section.in-progress"
    fun homeInProgressRow(queueKey: String) = "$HOME_SECTION_IN_PROGRESS.row.$queueKey"
    const val HOME_IN_PROGRESS_CLEAR = "home.section.in-progress.clear"

    const val HOME_SECTION_NEXT_TOUR_STOPS = "home.section.next-tour-stops"
    fun homeNextTourStopRow(showKey: String) = "$HOME_SECTION_NEXT_TOUR_STOPS.row.$showKey"

    const val HOME_SECTION_DISCOVER = "home.section.discover"
    fun homeDiscoverRow(showKey: String) = "$HOME_SECTION_DISCOVER.row.$showKey"

    const val FAVORITES_LIST = "favorites.list"
    fun favoritesRow(artistKey: String) = "favorites.row.$artistKey"

    // The smoke runner's only way to favorite an artist that isn't favorited yet: Home's
    // "Browse artists" row, then the star on that artist's row (#533).
    const val HOME_BROWSE_ARTISTS = "home.browse-artists"
    const val ARTISTS_LIST = "artists.list"
    const val ARTISTS_RETRY = "artists.retry"
    // Mirrors macOS's artists.row.<backend>.<id>, so the smoke runner can pick one artist (#611).
    fun artistRow(backendId: String, artistId: String) = "artists.row.$backendId.$artistId"
    const val ARTIST_SCREEN = "artist.screen"
    fun artistFavorite(artistKey: String) = "artists.favorite.$artistKey"

    const val SEARCH_FIELD = "search.field"
    const val SEARCH_CLEAR = "search.clear"
    const val SEARCH_SECTION_ARTISTS = "search.section.artists"
    const val SEARCH_SECTION_SHOWS = "search.section.shows"
    const val SEARCH_SECTION_TRACKS = "search.section.tracks"
    const val SEARCH_RESULTS = "search.results"

    // Entity links (#910): tappable dates, artists and venues.
    const val NOWPLAYING_LINK_ARTIST = "nowplaying.link.artist"
    const val NOWPLAYING_LINK_DATE = "nowplaying.link.date"
    const val NOWPLAYING_LINK_VENUE = "nowplaying.link.venue"
    const val MINIPLAYER_ROW = "miniplayer.row"
    const val MINIPLAYER_LINK_ARTIST = "miniplayer.link.artist"
    const val MINIPLAYER_LINK_DATE = "miniplayer.link.date"
    const val HOME_INPROGRESS_LINK_ARTIST = "home.inprogress.link.artist"
    const val HOME_INPROGRESS_LINK_DATE = "home.inprogress.link.date"
    const val HOME_INPROGRESS_LINK_VENUE = "home.inprogress.link.venue"
    const val HOME_NEXTSTOP_LINK_ARTIST = "home.nextstop.link.artist"
    const val HOME_NEXTSTOP_LINK_DATE = "home.nextstop.link.date"
    const val HOME_NEXTSTOP_LINK_VENUE = "home.nextstop.link.venue"
    const val HOME_DISCOVER_LINK_ARTIST = "home.discover.link.artist"
    const val HOME_DISCOVER_LINK_DATE = "home.discover.link.date"
    const val HOME_DISCOVER_LINK_VENUE = "home.discover.link.venue"

    const val SHOW_LINK_ARTIST = "show.link.artist"
    const val SHOW_LINK_VENUE = "show.link.venue"

    // Venue screen (#908).
    const val VENUE_SCREEN = "venue.screen"
    const val VENUE_EMPTY = "venue.empty"
    const val VENUE_PARTIAL_NOTE = "venue.partial-note"
    fun venueRow(artistKey: String, date: String) = "venue.row.$artistKey.$date"

    // Tag destination & index (#987).
    const val TAG_SCREEN = "tag.screen"
    const val TAG_ROW_SHOW = "tag.row.show"
    const val TAG_ROW_TRACK = "tag.row.track"
    const val TAGS_INDEX = "tags.index"
    const val TAGS_ROW = "tags.row"
    const val SHOW_LINK_TAG = "show.link.tag"

    // archive.org / M3U sources (#881).
    const val LIBRARY_OPEN_URL = "library.open-url"
    const val OPEN_URL_FIELD = "open-url.field"
    const val OPEN_URL_CONFIRM = "open-url.confirm"
    const val OPEN_URL_ERROR = "open-url.error"
    const val EXTERNAL_PLAY = "external.play"
    const val EXTERNAL_SHOW_INFO = "external.showInfo"
    const val EXTERNAL_RESUME = "external.resume"
    const val EXTERNAL_SAVE = "external.save"
    const val EXTERNAL_ERROR = "external.error"
    fun externalSetHeader(name: String) = "external.set.$name"
    fun externalTrack(position: Int) = "external.track.$position"

    // Smoke hooks for #993: the Now Playing heart (content-desc Like/Unlike carries the state),
    // the show-detail favorite heart, and one tag per Library row keyed by LibraryItem.key.
    const val NOWPLAYING_LIKE = "nowplaying.like"
    const val SHOW_PLAY = "show.play"
    const val SHOW_FAVORITE = "show.favorite"
    fun libraryRow(itemKey: String) = "library.row.$itemKey"
    // Mirror macOS's artist.period.row.<id> / shows.row.<date> so both runners walk Artists -> show.
    fun artistPeriodRow(periodId: String) = "artist.period.row.$periodId"
    fun showsRow(date: String) = "shows.row.$date"

    // Sync pairing (#998).
    const val SETTINGS_SYNC_ACTION = "settings.sync.action"
    const val SETTINGS_SYNC_STATUS = "settings.sync.status"
    const val SYNC_UNLINK = "sync.unlink"
    const val SYNC_NOW = "sync.now"
    const val SYNC_CODE_INPUT = "sync.code_input"
    const val SYNC_JOIN = "sync.join"

    // ListenBrainz (#1051).
    const val SETTINGS_LISTENBRAINZ_TOGGLE = "settings.listenbrainz.toggle"
    const val SETTINGS_LISTENBRAINZ_TOKEN = "settings.listenbrainz.token"
    const val SETTINGS_LISTENBRAINZ_SAVE = "settings.listenbrainz.save"
    const val SETTINGS_LISTENBRAINZ_TEST = "settings.listenbrainz.test"
    const val SETTINGS_LISTENBRAINZ_PENDING = "settings.listenbrainz.pending"

    // YouTube channel page (#1110, #1111).
    const val YOUTUBE_CHANNEL_SCREEN = "youtube.channel.screen"
    const val YOUTUBE_CHANNEL_HEARD = "youtube.channel.heard"
    const val YOUTUBE_CHANNEL_FOLLOW = "youtube.channel.follow"
    const val YOUTUBE_CHANNEL_TOUR_CHIP = "youtube.channel.tour-chip"
    const val YOUTUBE_CHANNEL_TOUR_PICKER = "youtube.channel.tour-picker"
    const val YOUTUBE_CHANNEL_TOUR_OPTION_UPLOADS = "youtube.channel.tour-option.uploads"
    fun youtubeChannelTourOption(playlistId: String) = "youtube.channel.tour-option.$playlistId"
    const val YOUTUBE_CHANNEL_ORDER_TOGGLE = "youtube.channel.order-toggle"
    const val YOUTUBE_CHANNEL_TAB_UPLOADS = "youtube.channel.tab.uploads"
    const val YOUTUBE_CHANNEL_TAB_PLAYLISTS = "youtube.channel.tab.playlists"
    const val YOUTUBE_CHANNEL_ERROR = "youtube.channel.error"
    const val YOUTUBE_CHANNEL_RETRY = "youtube.channel.retry"
    const val YOUTUBE_CHANNEL_PLAYLIST_PLAY = "youtube.channel.playlist.play"
    fun youtubeChannelVideoRow(videoId: String) = "youtube.channel.video.$videoId"
    fun youtubeChannelVideoHeard(videoId: String) = "youtube.channel.video.$videoId.heard"
    fun youtubeChannelPlaylistRow(playlistId: String) = "youtube.channel.playlist.$playlistId"
}

/**
 * Without this on the root, Compose keeps testTag internal and `uiautomator dump` shows an empty
 * resource-id for every node, so the A11yTags can't be used to locate anything from adb.
 */
@OptIn(androidx.compose.ui.ExperimentalComposeUiApi::class)
fun androidx.compose.ui.Modifier.testTagsAsResourceIds(): androidx.compose.ui.Modifier =
    this.semantics { testTagsAsResourceId = true }
