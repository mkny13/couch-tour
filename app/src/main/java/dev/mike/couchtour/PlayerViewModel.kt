package dev.mike.couchtour

import android.app.Application
import android.content.ComponentName
import android.os.Bundle
import android.util.Log
import androidx.annotation.VisibleForTesting
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.MoreExecutors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.UUID

data class PlayerState(
    val connected: Boolean = false,
    val hasQueue: Boolean = false,
    val isPlaying: Boolean = false,
    val isBuffering: Boolean = false,
    val trackTitle: String = "",
    val artistName: String = "",
    val artistId: String = "",
    val showDate: String = "",
    val venueName: String = "",
    val venueLocation: String = "",
    /** The show the track was played at — "1995-12-29 · Worcester Centrum Centre". */
    val showTitle: String = "",
    val queueTitle: String = "",
    /** Null for ephemeral queues such as shuffle, which have nothing to navigate to. */
    val queueKey: String? = null,
    val artUrl: String? = null,
    val waveformUrl: String? = null,
    val positionMs: Long = 0,
    val durationMs: Long = 0,
    /** Index into the current queue — what the source picker reads to carry a mid-track
     *  position across a source switch (#17). */
    val trackIndex: Int = 0,
    val trackId: String? = null,
    /** The URI the player is streaming for the current item; stored with external likes (#973). */
    val streamUrl: String? = null,
    val backend: String? = null,
    val likedByUser: Boolean = false,
    val likesCount: Int = 0,
    val audioFormat: String = "MP3",
    val isFlac: Boolean = false,
    val showRating: Double = 0.0,
    val tapeLineage: String? = null,
    val setName: String = "",
    val trackPosition: Int = 0,
    /** Non-null only while a YouTube video (#234) is the current item. */
    val youTubeMode: YouTubePlaybackMode? = null,
    val isJamChart: Boolean = false,
    val trackSlug: String? = null,
    val jamChartNotes: String? = null,
    /** Tracks currently queued in the player session. */
    val queue: List<QueueTrackItem> = emptyList(),
)

/**
 * The audio format to report for the current item, or empty when the item has no MP3/FLAC
 * pair to describe. A YouTube video (#234) resolves to YouTube's own codecs and carries no
 * `FLAC_URL`, so deriving "MP3" from its missing key made the restored Now Playing badge
 * assert a format the stream never had. Blank means "show no format", and every surface
 * that displays one already hides itself on blank.
 */
// The extra is only ever written with putBoolean; a getString fallback made Bundle log a
// ClassCastException on every refresh.
/**
 * Whether the player's current item is this track, for the show view's "now playing" row.
 * Matched by id, not queue index: the queue drops unplayable and filler tracks (#968), so
 * its index drifts from the row number. Backend is checked too because ids are per-backend.
 */
internal fun PlayerState.isCurrentTrack(backend: Backend, trackId: String): Boolean =
    this.trackId == trackId && this.backend == backend.id

/**
 * Whether the player's current item is this M3U / archive.org entry (#971). External items carry
 * no backend, so the queue key scopes the match; ids are per-source (`m3u:<hash>/<index>`).
 */
internal fun PlayerState.isCurrentExternalTrack(queueKey: String, trackId: String): Boolean =
    this.queueKey == queueKey && this.trackId == trackId

internal fun playerIsJamChart(extras: Bundle?): Boolean = extras?.getBoolean(Keys.IS_JAM_CHART, false) == true

internal fun playerAudioFormat(isFlac: Boolean, youTubeMode: YouTubePlaybackMode?): String = when {
    youTubeMode != null -> ""
    isFlac -> "FLAC"
    else -> "MP3"
}

data class QueueTrackItem(
    val index: Int,
    val mediaId: String,
    val title: String,
    val artist: String = "",
    val durationMs: Long = 0,
    val setName: String = "",
    val trackPosition: Int = 0,
)

class PlayerViewModel(app: Application) : AndroidViewModel(app) {

    // Typed as the Player interface, not MediaController: every call below is plain Player
    // API, and that is what lets the Compose UI tests (#250) drive the real screens against a
    // fake player through [attach] instead of a MediaSession that never connects under
    // Robolectric.
    private var controller: Player? = null
    private val _state = MutableStateFlow(PlayerState())
    val state: StateFlow<PlayerState> = _state.asStateFlow()

    private val _postShowPrompt = MutableStateFlow<ShowSummary?>(null)
    val postShowPrompt: StateFlow<ShowSummary?> = _postShowPrompt.asStateFlow()

    private val _compareState = MutableStateFlow<CompareSourcesState?>(null)
    val compareState: StateFlow<CompareSourcesState?> = _compareState.asStateFlow()

    private val _playbackError = MutableStateFlow<String?>(null)
    val playbackError: StateFlow<String?> = _playbackError.asStateFlow()

    private var activeShowSummary: ShowSummary? = null
    private var lastResolvedEndedShowDate: String? = null
    private var placeholderState: PlayerState? = null
    private var restoreJob: kotlinx.coroutines.Job? = null

    /**
     * The idle rule (D364): a sync pull may refresh Now Playing only when the local player is
     * not active (playing, or trying to: buffering with play-when-ready) and the pulled
     * In Progress row says something different from what is already loaded. Never yanks
     * active playback.
     */
    internal fun shouldApplyRemoteProgress(
        playerIsActive: Boolean,
        loadedQueueKey: String?,
        loadedTrackIndex: Int,
        loadedPositionMs: Long,
        remote: Progress,
    ): Boolean {
        if (playerIsActive) return false
        if (loadedQueueKey != remote.queueKey) return true
        if (loadedTrackIndex != remote.trackIndex) return true
        return kotlin.math.abs(loadedPositionMs - remote.positionMs) > REMOTE_POSITION_TOLERANCE_MS
    }

    /**
     * The stream-resolution seam (#234, D253): the real resolver talks to YouTube through
     * NewPipe and is verified on device (UAT); unit tests swap in a fake.
     */
    internal var youtubeStreamResolver: YouTubeStreamResolver = NewPipeStreamResolver
    internal var youtubePlaylistResolver: YouTubePlaylistResolver = NewPipePlaylistResolver
    private val resolvingPlaylistVideoIds = mutableSetOf<String>()

    /**
     * The live session player, for #234's video surface — a same-process [PlayerView]
     * attaches to the [MediaController] directly and renders the muxed stream. Null until
     * the controller connects.
     */
    val player: Player? get() = controller

    val progressDao = PhishInDb.get(app).progressDao()
    val localPlaylistDao = PhishInDb.get(app).localPlaylistDao()
    val artistTourPreferenceDao = PhishInDb.get(app).artistTourPreferenceDao()
    val externalReleaseDao = PhishInDb.get(app).externalReleaseDao()
    val taperPreferenceDao = PhishInDb.get(app).taperPreferenceDao()
    val sourceLoudnessDao = PhishInDb.get(app).sourceLoudnessDao()
    internal val resumeCache = CouchTourApp.resumeCache(app)
    internal val startupGate = CouchTourApp.startupGate

    init {
        val token = SessionToken(app, ComponentName(app, PlaybackService::class.java))
        val future = MediaController.Builder(app, token).buildAsync()
        // get() rethrows a failed connection; left unguarded, that escapes into whatever thread
        // completed the future and takes the process down, for a player the UI can live without.
        future.addListener({
            runCatching { future.get() }
                .onSuccess { attach(it) }
                .onFailure {
                    Log.w("PlayerViewModel", "MediaController failed to connect", it)
                    startupGate.complete()
                }
        }, MoreExecutors.directExecutor())

        // Refresh Now Playing when a sync pull brings a newer in-progress row, but only when
        // the local player is idle — never yank active playback (D364). The collection runs on
        // viewModelScope so it dies with the ViewModel; `applyRemoteProgressIfIdle` guards
        // itself with the idle policy and no-ops when no player is attached yet; `attach`
        // replays the latest row for a pull that finished before the controller connected.
        viewModelScope.launch {
            SyncSession.lastPulledProgress.collect { progress ->
                progress?.let { runCatching { applyRemoteProgressIfIdle(it) } }
            }
        }
    }

    @VisibleForTesting
    internal fun attachForTest(player: Player) {
        controller = player
        player.addListener(object : Player.Listener {
            override fun onEvents(player: Player, events: Player.Events) = refresh()
            override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
                resolveAheadForYouTubePlaylist(player)
            }
        })
        refresh()
    }

    @VisibleForTesting
    internal fun attach(player: Player) {
        attachForTest(player)
        if (player.mediaItemCount == 0) {
            restoreIfEmpty()
        } else {
            startupGate.complete()
        }
        // The launch sync can finish before the controller connects; the collector dropped that row.
        SyncSession.lastPulledProgress.value?.let { runCatching { applyRemoteProgressIfIdle(it) } }
    }

    /**
     * Called on `ON_START`: if the controller is connected and has no queue, restore Now Playing
     * from local state; if it already has a queue, do nothing.
     */
    fun onForeground() {
        val c = controller ?: return
        if (c.mediaItemCount > 0) return
        restoreIfEmpty()
    }

    private fun restoreIfEmpty() {
        val c = controller ?: return
        if (c.mediaItemCount > 0) {
            startupGate.complete()
            return
        }
        if (restoreJob?.isActive == true) return
        restoreJob = viewModelScope.launch {
            runCatching {
                StartupRestore.restoreNowPlaying(
                    progressDao = progressDao,
                    resumeCache = resumeCache,
                    startupGate = startupGate,
                    player = c,
                    publishPlaceholder = ::publishPlaceholder,
                    playCachedShow = { show, idx, pos ->
                        playShow(show, idx, pos, isResume = true, autoplay = false, fromCache = true)
                    },
                    playCachedPlaylist = { playlist, idx, pos ->
                        playPlaylist(playlist, idx, pos, isResume = true, autoplay = false, fromCache = true)
                    },
                    playCachedRecording = { detail, idx, pos ->
                        playRecording(detail, idx, pos, isResume = true, autoplay = false, fromCache = true)
                    },
                    playCachedLocalPlaylist = { playlistId, cached, idx, pos ->
                        val filtered = filterPlaybackTracks(cached.tracks, idx, PlaybackSettings.skipFiller.value) { it.title }
                        val items = localPlaylistTrackItems(playlistId, cached.name, filtered.items)
                        start(items, filtered.startIndex, pos, isResume = true, autoplay = false)
                    },
                    loadFromNetwork = { progress, ref, idx, pos ->
                        loadQueueForRestore(progress, ref, idx, pos)
                    },
                )
            }.onFailure { e ->
                Log.w("PlayerViewModel", "Startup restore failed: ${e.message}")
            }
        }
    }

    internal fun publishPlaceholder(progress: Progress) {
        if ((controller?.mediaItemCount ?: 0) > 0) return
        val ref = parseQueueKey(progress.queueKey)
        val showDate = when (ref?.kind) {
            QueueKind.SHOW -> ref.id
            QueueKind.RECORDING -> parseRecordingId(ref.id)?.date.orEmpty()
            else -> if (progress.title.matches(Regex("\\d{4}-\\d{2}-\\d{2}.*"))) progress.title.take(10) else ""
        }
        val artistName = progress.artist.ifBlank {
            if (ref?.kind == QueueKind.SHOW || ref?.kind == QueueKind.PLAYLIST) "Phish" else ""
        }
        val (venueName, venueLocation) = if (ref?.kind == QueueKind.SHOW || ref?.kind == QueueKind.RECORDING) {
            splitVenueSubtitle(progress.subtitle)
        } else {
            progress.subtitle to null
        }
        val placeholder = PlayerState(
            connected = controller != null,
            hasQueue = true,
            isPlaying = false,
            isBuffering = false,
            trackTitle = progress.trackTitle,
            artistName = artistName,
            showDate = showDate,
            venueName = venueName,
            venueLocation = venueLocation.orEmpty(),
            showTitle = if (progress.subtitle.startsWith(progress.title)) "" else progress.title,
            queueTitle = progress.subtitle.ifBlank { progress.title },
            queueKey = progress.queueKey,
            artUrl = progress.artUrl,
            positionMs = progress.positionMs.coerceAtLeast(0L),
            trackIndex = progress.trackIndex.coerceAtLeast(0),
            backend = when (ref?.kind) {
                QueueKind.SHOW, QueueKind.PLAYLIST -> Backend.PHISHIN.id
                QueueKind.RECORDING -> Backend.RELISTEN.id
                else -> null
            },
        )
        placeholderState = placeholder
        _state.value = placeholder
    }

    /** Called on a UI tick so the scrubber advances between player events. */
    fun refresh() {
        val c = controller ?: return
        if (c.mediaItemCount == 0) {
            placeholderState?.let { placeholder ->
                _state.value = placeholder.copy(connected = true)
                return
            }
        } else {
            placeholderState = null
        }
        val item = c.currentMediaItem
        val meta = item?.mediaMetadata
        val queue = (meta?.subtitle ?: meta?.albumTitle)?.toString().orEmpty()
        val show = meta?.albumTitle?.toString().orEmpty()
        val extras = meta?.extras
        val flacUrl = extras?.getString(Keys.FLAC_URL)
        val isFlac = !flacUrl.isNullOrBlank()
        val queueKey = extras?.getString(Keys.QUEUE_KEY)
        val backend = extras?.getString(Keys.BACKEND)
        val youTubeMode = extras?.getString(Keys.YOUTUBE_MODE)?.let { YouTubePlaybackMode.fromId(it) }
        val audioFormat = playerAudioFormat(isFlac, youTubeMode)

        val rawVenueName = extras?.getString(Keys.VENUE_NAME).orEmpty()
        val rawVenueLocation = extras?.getString(Keys.VENUE_LOCATION).orEmpty()
        val (venueName, venueLocation) = if (rawVenueLocation.isBlank() && rawVenueName.contains(" · ")) {
            val (splitName, splitLoc) = splitVenueSubtitle(rawVenueName)
            splitName to splitLoc.orEmpty()
        } else {
            rawVenueName to rawVenueLocation
        }
        val (showDate, artistName, artistId) = resolveIdentity(extras, show, backend, meta)

        val isBuffering = c.playbackState == Player.STATE_BUFFERING || (c.playWhenReady && !c.isPlaying && c.playbackState != Player.STATE_ENDED && c.mediaItemCount > 0)

        _state.value = PlayerState(
            connected = true,
            hasQueue = c.mediaItemCount > 0,
            isPlaying = c.isPlaying,
            isBuffering = isBuffering,
            trackTitle = meta?.title?.toString().orEmpty(),
            artistName = artistName,
            artistId = artistId,
            showDate = showDate,
            venueName = venueName,
            venueLocation = venueLocation,
            // Don't say the same thing twice. Two ways it can happen: a track with no show
            // of its own falls back to the queue label verbatim, and a show played from its
            // own page has a queue line that is the show line plus the city. A prefix test
            // catches both. In a playlist the two are unrelated, so both lines survive.
            showTitle = if (queue.startsWith(show)) "" else show,
            queueTitle = queue,
            queueKey = queueKey,
            artUrl = meta?.artworkUri?.toString(),
            waveformUrl = extras?.getString(Keys.WAVEFORM),
            positionMs = c.currentPosition.coerceAtLeast(0),
            durationMs = c.duration.coerceAtLeast(0),
            trackIndex = c.currentMediaItemIndex,
            trackId = extras?.getString(Keys.TRACK_ID) ?: item?.mediaId,
            backend = backend,
            likedByUser = extras?.getBoolean(Keys.LIKED, false) ?: false,
            likesCount = extras?.getInt(Keys.LIKES_COUNT, 0) ?: 0,
            audioFormat = audioFormat,
            isFlac = isFlac,
            showRating = extras?.getDouble(Keys.SHOW_RATING, 0.0) ?: 0.0,
            tapeLineage = extras?.getString(Keys.TAPE_LINEAGE),
            setName = extras?.getString(Keys.SET_NAME).orEmpty(),
            trackPosition = extras?.getInt(Keys.TRACK_POSITION, 0) ?: 0,
            youTubeMode = youTubeMode,
            isJamChart = playerIsJamChart(extras),
            trackSlug = extras?.getString(Keys.TRACK_SLUG),
            jamChartNotes = extras?.getString(Keys.JAM_CHART_NOTES),
            queue = queueTracks(c),
            // Only external likes save this, and the track list saves the MP3 for the same track.
            streamUrl = extras?.getString(Keys.MP3_URL)
                ?: c.currentMediaItem?.localConfiguration?.uri?.toString(),
        )

        // When playback reaches the end of the show (after encore), prompt for next tour stop (#85)
        schedulePostShowPrompt(c, extras, show)
    }

    /**
     * Resolves the show date, artist name and artist id for the current queue line. Priority:
     * an explicit queue key (show or recording backend), then a date baked into the queue
     * label, then the phish.in backend fallback. Returned already clamped to fallbacks so
     * refresh() can hand the values straight to PlayerState.
     */
    private fun resolveIdentity(extras: Bundle?, show: String, backend: String?, meta: MediaMetadata?): Triple<String, String, String> {
        var showDate = extras?.getString(Keys.SHOW_DATE).orEmpty()
        var artistName = extras?.getString(Keys.ARTIST_NAME) ?: meta?.artist?.toString().orEmpty()
        var artistId = extras?.getString(Keys.ARTIST_ID).orEmpty()
        val queueKey = extras?.getString(Keys.QUEUE_KEY)
        if (queueKey != null) {
            when (val ref = parseQueueKey(queueKey)) {
                null -> {}
                else -> when (ref.kind) {
                    QueueKind.SHOW -> {
                        if (showDate.isEmpty()) showDate = ref.id
                        if (artistName.isEmpty()) artistName = "Phish"
                        if (artistId.isEmpty()) artistId = "phish"
                    }
                    QueueKind.RECORDING -> {
                        parseRecordingId(ref.id)?.let { rec ->
                            if (showDate.isEmpty()) showDate = rec.date
                            if (artistId.isEmpty()) artistId = rec.artistSlug
                            if (artistName.isEmpty()) artistName = rec.artistSlug.replace('-', ' ').split(' ').joinToString(" ") { word -> word.replaceFirstChar { it.uppercase() } }
                        }
                    }
                    else -> {}
                }
            }
        }
        if (showDate.isEmpty() && show.isNotEmpty() && show.matches(Regex("\\d{4}-\\d{2}-\\d{2}.*"))) {
            showDate = show.take(10)
        }
        if (artistName.isEmpty()) {
            artistName = if (backend == Backend.PHISHIN.id || backend == null) "Phish" else "Artist"
        }
        if (artistId.isEmpty() && (backend == Backend.PHISHIN.id || backend == null)) {
            artistId = "phish"
        }
        return Triple(showDate, artistName, artistId)
    }

    private fun queueTracks(c: Player): List<QueueTrackItem> =
        if (c.mediaItemCount > 0) {
            (0 until c.mediaItemCount).map { i ->
                val mItem = c.getMediaItemAt(i)
                val mMeta = mItem.mediaMetadata
                val mExtras = mMeta.extras
                QueueTrackItem(
                    index = i,
                    mediaId = mItem.mediaId,
                    title = mMeta.title?.toString() ?: "Track ${i + 1}",
                    artist = mMeta.artist?.toString().orEmpty(),
                    durationMs = mExtras?.getLong(Keys.DURATION_MS, 0L) ?: 0L,
                    setName = mExtras?.getString(Keys.SET_NAME).orEmpty(),
                    trackPosition = mExtras?.getInt(Keys.TRACK_POSITION, i + 1) ?: (i + 1),
                )
            }
        } else emptyList()

    /**
     * After a show plays to its end (after encore, #85), prompt for the artist's next show with a recording (#906), but
     * only once per show and only when the identity resolved from the queue matches a real
     * show/recording.
     */
    private fun schedulePostShowPrompt(c: Player, extras: Bundle?, showLabel: String) {
        if (c.playbackState != Player.STATE_ENDED) return
        val key = extras?.getString(Keys.QUEUE_KEY)
        val active = activeShowSummary ?: key?.let { k ->
            when (val ref = parseQueueKey(k)) {
                null -> null
                else -> when (ref.kind) {
                    QueueKind.SHOW -> ShowSummary(artist = PHISH, date = ref.id, venue = showLabel, location = null, tourName = null)
                    QueueKind.RECORDING -> parseRecordingId(ref.id)?.let { rec ->
                        ShowSummary(artist = ArtistRef(id = rec.artistSlug, name = rec.artistSlug, backend = Backend.RELISTEN), date = rec.date, venue = showLabel, location = null, tourName = null)
                    }
                    else -> null
                }
            }
        }
        if (active != null && lastResolvedEndedShowDate != active.date) {
            lastResolvedEndedShowDate = active.date
            viewModelScope.launch {
                val nextStop = findNextShow(active.artist, active.date)
                if (nextStop != null) {
                    _postShowPrompt.value = nextStop
                }
            }
        }
    }

    fun dismissPostShowPrompt() {
        _postShowPrompt.value = null
    }

    fun playNextTourStop(summary: ShowSummary) {
        dismissPostShowPrompt()
        viewModelScope.launch {
            when (summary.artist.backend) {
                Backend.PHISHIN -> {
                    playShow(PhishInApi.show(summary.date))
                }
                Backend.RELISTEN -> {
                    val detail = runCatching { RelistenApi.show(summary.artist.id, summary.date).toShowDetail(summary.artist) }.getOrNull()
                    if (detail != null) playRecording(detail)
                }
                // Next Stop comes from the tape backends; YouTube artists have no shows.
                Backend.YOUTUBE -> Unit
            }
        }
    }

    // ------------------------------------------------------------------ play

    fun playShow(show: Show, startIndex: Int = 0, startPositionMs: Long = 0, isResume: Boolean = false, autoplay: Boolean = true, fromCache: Boolean = false) {
        activeShowSummary = ShowSummary(artist = PHISH, date = show.date, venue = show.venueName, location = show.location, tourName = show.tourName)
        _postShowPrompt.value = null
        lastResolvedEndedShowDate = null
        val queueKey = showQueueKey(show.date)
        if (!fromCache) {
            viewModelScope.launch(Dispatchers.IO) { resumeCache.putShow(queueKey, show) }
        }
        val playable = show.tracks.filter { it.playable }
        val filtered = filterPlaybackTracks(playable, startIndex, PlaybackSettings.skipFiller.value) { it.title }
        val subtitle = listOfNotNull(show.venueName, show.location).joinToString(" · ")
        val art = show.albumCoverUrl ?: show.coverArtUrls?.medium
        val info = QueueInfo(
            queueKey,
            show.date,
            subtitle,
            art,
            venueName = show.venueName,
            venueLocation = show.location,
        )
        start(filtered.items.map { mediaItem(it, info) }, filtered.startIndex, startPositionMs, isResume = isResume, autoplay = autoplay)
    }

    fun playPlaylist(playlist: Playlist, startIndex: Int = 0, startPositionMs: Long = 0, isResume: Boolean = false, autoplay: Boolean = true, fromCache: Boolean = false) {
        activeShowSummary = null
        _postShowPrompt.value = null
        lastResolvedEndedShowDate = null
        val queueKey = playlistQueueKey(playlist.slug)
        if (!fromCache) {
            viewModelScope.launch(Dispatchers.IO) { resumeCache.putPlaylist(queueKey, playlist) }
        }
        val playable = playlist.entries.filter { it.track.playable }
        val filtered = filterPlaybackTracks(playable, startIndex, PlaybackSettings.skipFiller.value) { it.track.title }
        val subtitle = listOfNotNull(
            playlist.username?.let { "by $it" },
            "${playable.size} tracks",
        ).joinToString(" · ")
        val info = QueueInfo(
            queueKey,
            playlist.name,
            subtitle,
            playable.firstOrNull()?.track?.showAlbumCoverUrl,
        )
        start(filtered.items.map { mediaItem(it.track, info, it) }, filtered.startIndex, startPositionMs, isResume = isResume, autoplay = autoplay)
    }

    /**
     * Play an opened archive.org item or M3U playlist as an ordinary resumable queue (#881).
     * No filler filtering: resume re-fetches and indexes into the same list, so dropping rows
     * here would shift every saved index.
     */
    fun playExternal(
        ref: ExternalSourceRef, title: String, tracks: List<PlayableTrack>, startIndex: Int = 0,
        startPositionMs: Long = 0L, isResume: Boolean = false, autoplay: Boolean = true,
    ) {
        activeShowSummary = null
        _postShowPrompt.value = null
        lastResolvedEndedShowDate = null
        start(externalTrackItems(externalQueueKey(ref), title, externalSubtitle(ref), tracks), startIndex, startPositionMs, isResume = isResume, autoplay = autoplay)
    }

    /** Play one tape of a Relisten show. [detail] already picked the recording (P3). */
    fun playRecording(detail: ShowDetail, startIndex: Int = 0, startPositionMs: Long = 0, isResume: Boolean = false, autoplay: Boolean = true, fromCache: Boolean = false) {
        activeShowSummary = detail.summary
        _postShowPrompt.value = null
        lastResolvedEndedShowDate = null
        if (!fromCache) {
            detail.queueKey?.let { key ->
                viewModelScope.launch(Dispatchers.IO) { resumeCache.putRecording(key, detail) }
            }
        }
        val filtered = filterPlaybackTracks(detail.tracks, startIndex, PlaybackSettings.skipFiller.value) { it.title }
        val summary = detail.summary
        val info = QueueInfo(
            key = detail.queueKey,
            title = summary.date,
            subtitle = summary.where,
            art = summary.artUrl ?: detail.tracks.firstOrNull()?.artUrl,
            artist = summary.artist.name,
            artistId = summary.artist.id,
            venueName = summary.venue,
            venueLocation = summary.location,
        )
        start(filtered.items.map { recordingMediaItem(it, info) }, filtered.startIndex, startPositionMs, isResume = isResume, autoplay = autoplay)
    }

    /**
     * Play a set of loose tracks in random order.
     *
     * Deliberately not resumable: the queue key is omitted so no progress row is written.
     * Recording a position would be a lie — resuming re-fetches and re-shuffles, so the
     * saved index would land on a different track than the one you left.
     */
    fun shuffle(tracks: List<Track>, title: String) {
        activeShowSummary = null
        _postShowPrompt.value = null
        lastResolvedEndedShowDate = null
        val playable = tracks.filter { it.playable }.shuffled()
        val info = QueueInfo(null, title, "${playable.size} tracks, shuffled", null)
        start(playable.map { mediaItem(it, info) }, 0, 0)
    }

    /** Play a track found via search, queueing its whole show so the rest of the set follows. */
    fun playTrack(track: Track) {
        val date = track.showDate ?: return
        viewModelScope.launch {
            runCatching { PhishInApi.show(date) }.onSuccess { show ->
                val index = show.tracks.filter { it.playable }.indexOfFirst { it.id == track.id }
                playShow(show, index.coerceAtLeast(0), 0)
            }
        }
    }

    private fun start(items: List<MediaItem>, startIndex: Int, startPositionMs: Long, isResume: Boolean = false, autoplay: Boolean = true) {
        val c = controller ?: run {
            Log.w("PlayerViewModel", "start() called before MediaController connected; dropping the tap")
            return
        }
        if (items.isEmpty()) return
        // A sync-driven paused load resolves asynchronously: the user may have started
        // something in the meantime, and that must win (D364).
        if (!autoplay && isPlayerActive(c)) return
        if (autoplay) restoreJob?.cancel()

        placeholderState = null
        val effectiveResume = isResume || startPositionMs > 0L
        val safeIndex = startIndex.coerceIn(0, items.lastIndex)

        val modifiedItems = if (effectiveResume) items.markedAsResume(safeIndex, startPositionMs) else items

        c.setMediaItems(modifiedItems, safeIndex, startPositionMs)
        c.prepare()
        if (autoplay) c.play()
    }

    /** Playing, or trying to (buffering with play-when-ready): either way the user is listening. */
    private fun isPlayerActive(c: Player): Boolean =
        c.isPlaying || (c.playWhenReady && c.mediaItemCount > 0 && c.playbackState != Player.STATE_ENDED)

    // -------------------------------------------------------- YouTube (#234)

    /**
     * Play one YouTube video (#234) as a single-item, resumable queue. Starts audio-only
     * — the video stream is a toggle away ([toggleYouTubeMode]) without re-resolving.
     *
     * [video] arrives from the artist-page row (id, title, thumb); a resume (from history
     * or Auto) reconstructs it from the progress row, since there is no YouTube detail
     * fetch to rebuild the rest — the stream URLs come from [youtubeStreamResolver] here.
     */
    fun playYouTube(video: YouTubeVideo, artistName: String = "Phish", artistId: String = "phish", isResume: Boolean = false) {
        activeShowSummary = null
        _postShowPrompt.value = null
        lastResolvedEndedShowDate = null
        viewModelScope.launch {
            _playbackError.value = null
            runCatching { youtubeStreamResolver.resolve(video.id) }
                .onSuccess { resolved ->
                    start(
                        listOf(youtubeMediaItem(video.withStreams(resolved), YouTubePlaybackMode.AUDIO, artistName, artistId)),
                        0, 0, isResume = isResume,
                    )
                }
                .onFailure { e ->
                    Log.w("PlayerViewModel", "playYouTube(${video.id}) failed: ${e.javaClass.simpleName}: ${e.message}")
                    _playbackError.value = "Couldn't load this video. Check your connection and try again."
                }
        }
    }

    /**
     * Play a YouTube playlist (#1107) under key `ytlist:<id>`. Resolves only the start item
     * up front, then resolves each following item one ahead on `onMediaItemTransition` and
     * swaps it in with `replaceMediaItem` so stream URLs don't expire before playback.
     */
    fun playYouTubePlaylist(
        ref: YouTubeRef.Playlist,
        isResume: Boolean = false,
        startIndexOverride: Int? = null,
        startPositionMs: Long = 0L,
    ) {
        activeShowSummary = null
        _postShowPrompt.value = null
        lastResolvedEndedShowDate = null
        viewModelScope.launch {
            _playbackError.value = null
            val playlist = runCatching { youtubePlaylistResolver.resolve(ref.playlistId) }
                .getOrElse { e ->
                    Log.w("PlayerViewModel", "playYouTubePlaylist(${ref.playlistId}) failed: ${e.javaClass.simpleName}: ${e.message}")
                    _playbackError.value = "Couldn't load this playlist. Check your connection and try again."
                    return@launch
                }
            val queue = youtubePlaylistQueue(playlist, ref.startVideoId)
            val mutableItems = queue.items.toMutableList()
            if (mutableItems.isEmpty()) {
                _playbackError.value = "No playable videos in this playlist."
                return@launch
            }
            val targetIdx = (startIndexOverride ?: queue.startIndex).coerceIn(0, mutableItems.lastIndex)
            var posMs = startPositionMs
            var started = false
            while (mutableItems.isNotEmpty()) {
                val idx = targetIdx.coerceIn(0, mutableItems.lastIndex)
                val stub = mutableItems[idx]
                val resolved = runCatching { youtubeStreamResolver.resolve(stub.mediaId) }.getOrNull()
                if (resolved != null) {
                    mutableItems[idx] = resolveYouTubePlaylistItem(stub, resolved)
                    start(mutableItems, idx, posMs, isResume = isResume)
                    started = true
                    break
                } else {
                    val title = stub.mediaMetadata.title?.toString().orEmpty().ifBlank { stub.mediaId }
                    _playbackError.value = "Skipped \"$title\" (couldn't load stream)."
                    mutableItems.removeAt(idx)
                    posMs = 0L
                }
            }
            if (started) {
                controller?.let { resolveAheadForYouTubePlaylist(it) }
            }
        }
    }

    private fun resolveAheadForYouTubePlaylist(c: Player) {
        val current = c.currentMediaItem ?: return
        val key = current.mediaMetadata.extras?.getString(Keys.QUEUE_KEY) ?: return
        if (parseQueueKey(key)?.kind != QueueKind.YOUTUBE_PLAYLIST) return

        fun resolveSlot(slotIdx: Int) {
            if (slotIdx !in 0 until c.mediaItemCount) return
            val item = c.getMediaItemAt(slotIdx)
            if (!isUnresolvedYouTubePlaylistItem(item)) return
            if (!resolvingPlaylistVideoIds.add(item.mediaId)) return
            viewModelScope.launch {
                try {
                    val resolved = runCatching { youtubeStreamResolver.resolve(item.mediaId) }.getOrNull()
                    val liveIdx = (0 until c.mediaItemCount).firstOrNull { c.getMediaItemAt(it).mediaId == item.mediaId }
                        ?: return@launch
                    if (resolved != null) {
                        val replacement = resolveYouTubePlaylistItem(c.getMediaItemAt(liveIdx), resolved)
                        runCatching { c.replaceMediaItem(liveIdx, replacement) }
                    } else {
                        val title = item.mediaMetadata.title?.toString().orEmpty().ifBlank { item.mediaId }
                        _playbackError.value = "Skipped \"$title\" (couldn't load stream)."
                        runCatching { c.removeMediaItem(liveIdx) }
                        resolveAheadForYouTubePlaylist(c)
                    }
                } finally {
                    resolvingPlaylistVideoIds.remove(item.mediaId)
                }
            }
        }

        val currentIdx = c.currentMediaItemIndex
        resolveSlot(currentIdx)
        resolveSlot(currentIdx + 1)
    }

    /**
     * Swap the current YouTube item between audio-only and the muxed video stream. The
     * replacement item carries the same mediaId, queue key and metadata with only the URI
     * changed, so [Player.replaceMediaItem] keeps the queue and the playback position —
     * the toggle never restarts the video.
     */
    fun toggleYouTubeMode() {
        val c = controller ?: return
        val item = c.currentMediaItem ?: return
        val current = item.mediaMetadata.extras?.getString(Keys.YOUTUBE_MODE)
            ?.let { YouTubePlaybackMode.fromId(it) } ?: return
        val next = if (current == YouTubePlaybackMode.AUDIO) YouTubePlaybackMode.VIDEO else YouTubePlaybackMode.AUDIO
        val replacement = youtubeItemForMode(item, next) ?: return
        runCatching {
            c.replaceMediaItem(c.currentMediaItemIndex, replacement)
        }.onFailure { e ->
            // A cast-side player that can't replace in place falls back to a same-position
            // restart — momentary, and strictly better than losing the mode.
            Log.w("PlayerViewModel", "replaceMediaItem fell back: ${e.javaClass.simpleName}")
            val pos = c.currentPosition
            val wasPlaying = c.playWhenReady
            c.setMediaItem(replacement, pos)
            c.prepare()
            if (wasPlaying) c.play()
        }
    }

    // -------------------------------------------------- local playlists (#12, D161)

    suspend fun createLocalPlaylist(name: String): String {
        val id = UUID.randomUUID().toString()
        val now = System.currentTimeMillis()
        localPlaylistDao.insertPlaylist(LocalPlaylistEntity(id, name, createdAt = now, updatedAt = now))
        return id
    }

    fun addToLocalPlaylist(playlistId: String, track: LocalPlaylistTrackEntity) {
        viewModelScope.launch {
            localPlaylistDao.addTrack(track.copy(playlistId = playlistId), System.currentTimeMillis())
        }
    }

    fun removeFromLocalPlaylist(rowId: Long, playlistId: String) {
        viewModelScope.launch { localPlaylistDao.removeTrack(rowId, playlistId, System.currentTimeMillis()) }
    }

    fun renameLocalPlaylist(id: String, name: String) {
        viewModelScope.launch { localPlaylistDao.renamePlaylist(id, name, System.currentTimeMillis()) }
    }

    fun reorderLocalPlaylistTracks(playlistId: String, orderedRowIds: List<Long>) {
        viewModelScope.launch { localPlaylistDao.reorderTracks(playlistId, orderedRowIds, System.currentTimeMillis()) }
    }

    fun moveLocalPlaylistTrack(playlistId: String, tracks: List<LocalPlaylistTrackEntity>, fromIndex: Int, toIndex: Int) {
        if (fromIndex !in tracks.indices || toIndex !in tracks.indices || fromIndex == toIndex) return
        val mutable = tracks.toMutableList()
        val item = mutable.removeAt(fromIndex)
        mutable.add(toIndex, item)
        reorderLocalPlaylistTracks(playlistId, mutable.map { it.rowId })
    }

    fun deleteLocalPlaylist(id: String) {
        viewModelScope.launch { localPlaylistDao.deletePlaylist(id) }
    }

    fun playLocalPlaylist(playlistId: String, startIndex: Int = 0, startPositionMs: Long = 0, isResume: Boolean = false) {
        viewModelScope.launch {
            runCatching {
                val resolved = resolveLocalPlaylistTracks(localPlaylistDao.tracksOnce(playlistId))
                val filtered = filterPlaybackTracks(resolved, startIndex, PlaybackSettings.skipFiller.value) { it.title }
                val name = localPlaylistDao.playlist(playlistId)?.name.orEmpty()
                viewModelScope.launch(Dispatchers.IO) {
                    resumeCache.putLocalPlaylist(
                        localPlaylistQueueKey(playlistId),
                        ResumeCache.CachedLocalPlaylist(name, resolved),
                    )
                }
                localPlaylistTrackItems(playlistId, name, filtered.items) to filtered.startIndex
            }.onSuccess { (items, index) -> start(items, index, startPositionMs, isResume = isResume) }
        }
    }

    /**
     * Resume a queue the user left earlier, re-fetching it from the API. Handles both
     * queue kinds; a finished queue restarts from the top, because its stored position is
     * the last second of the final track.
     */
    fun resume(progress: Progress) {
        restoreJob?.cancel()
        val ref = parseQueueKey(progress.queueKey) ?: return
        // Starting an empty queue here used to look like a dead play button (#1084).
        if (ExternalSourcesStore.isMissingM3uRecord(progress.queueKey)) {
            showMissingM3uRecordNotice(getApplication())
            return
        }
        val index = if (progress.finished) 0 else progress.trackIndex
        val position = if (progress.finished) 0L else progress.positionMs
        val startNanos = System.nanoTime()
        viewModelScope.launch {
            runCatching {
                loadQueue(progress, ref, index, position, autoplay = true)
            }.onSuccess {
                Log.d("PlayerViewModel", "resume(${ref.kind}) ready after ${(System.nanoTime() - startNanos) / 1_000_000}ms")
            }.onFailure { e ->
                Log.w("PlayerViewModel", "resume(${ref.kind}) failed after ${(System.nanoTime() - startNanos) / 1_000_000}ms: ${e.javaClass.simpleName}: ${e.message}")
            }
        }
    }

    internal suspend fun loadQueueForRestore(progress: Progress, ref: QueueRef, index: Int, position: Long) {
        loadQueue(progress, ref, index, position, autoplay = false)
    }

    /**
     * Re-fetches the queue behind [progress] and loads it at [index]/[position]. [autoplay] false
     * loads it paused (sync-driven Now Playing refresh); YouTube resumes are not applied that way
     * because their stream resolves asynchronously and can't be loaded paused.
     */
    private suspend fun loadQueue(progress: Progress, ref: QueueRef, index: Int, position: Long, autoplay: Boolean) {
        when (ref.kind) {
            QueueKind.PLAYLIST -> {
                val playlist = PhishInApi.playlist(ref.id)
                val startIndex = if (progress.finished) 0 else resumeStartIndex(
                    progress,
                    playlist.entries.filter { it.track.playable }.map { it.track.title },
                )
                playPlaylist(playlist, startIndex, position, isResume = true, autoplay = autoplay)
            }
            QueueKind.SHOW -> {
                val show = PhishInApi.show(ref.id)
                val startIndex = if (progress.finished) 0 else resumeStartIndex(
                    progress,
                    show.tracks.filter { it.playable }.map { it.title },
                )
                playShow(show, startIndex, position, isResume = true, autoplay = autoplay)
            }
            QueueKind.RECORDING -> {
                val rec = parseRecordingId(ref.id) ?: return
                // The real ArtistRef, not a name-only stand-in: hasSets controls
                // whether toShowDetail suppresses the set-name divider, and getting
                // it wrong here would only show up on resume, not on first play.
                // progress.artist is the fallback if the artist list can't be
                // fetched (e.g. offline) — degrades to showing that divider rather
                // than failing to resume at all.
                val artist = RelistenCatalogSource.artists().firstOrNull { it.id == rec.artistSlug }
                    ?: ArtistRef(Backend.RELISTEN, rec.artistSlug, progress.artist)
                // The stored source id, not the current default tape — resuming
                // must reopen the exact tape the position was recorded against.
                val rawShow = RelistenApi.show(artist.id, rec.date)
                val detail = rawShow.toShowDetail(artist, rec.sourceId)
                val startIndex = if (progress.finished) 0 else resumeStartIndex(
                    progress,
                    detail.tracks.map { it.title },
                )
                playRecording(detail, startIndex, position, isResume = true, autoplay = autoplay)
            }
            QueueKind.LOCAL_PLAYLIST -> {
                val playlist = localPlaylistDao.playlist(ref.id) ?: return
                val resolved = resolveLocalPlaylistTracks(localPlaylistDao.tracksOnce(ref.id))
                viewModelScope.launch(Dispatchers.IO) {
                    resumeCache.putLocalPlaylist(
                        localPlaylistQueueKey(ref.id),
                        ResumeCache.CachedLocalPlaylist(playlist.name, resolved),
                    )
                }
                val rawStartIndex = if (progress.finished) 0 else resumeStartIndex(
                    progress,
                    resolved.map { it.title },
                )
                val filtered = filterPlaybackTracks(resolved, rawStartIndex, PlaybackSettings.skipFiller.value) { it.title }
                val items = localPlaylistTrackItems(ref.id, playlist.name, filtered.items)
                start(items, filtered.startIndex, position, isResume = true, autoplay = autoplay)
            }
            QueueKind.ARCHIVE, QueueKind.M3U -> {
                // Re-fetched lists can shift under us; match by title, and start from
                // the top if the saved track is gone rather than play a wrong one.
                val q = externalResumeQueue(ref, progress)
                if (progress.finished || !q.found) start(q.items, 0, 0L, isResume = true, autoplay = autoplay)
                else start(q.items, q.startIndex, progress.positionMs, isResume = true, autoplay = autoplay)
            }
            QueueKind.YOUTUBE -> playYouTube(
                YouTubeVideo(
                    id = ref.id,
                    title = progress.trackTitle,
                    channelId = "",
                    thumbnailUrl = progress.artUrl,
                ),
                artistName = progress.artist.ifBlank { "Phish" },
                isResume = true,
            )
            QueueKind.YOUTUBE_PLAYLIST -> playYouTubePlaylist(
                YouTubeRef.Playlist(ref.id),
                isResume = true,
                startIndexOverride = index,
                startPositionMs = position,
            )
        }
    }

    /**
     * Applies the In Progress row a sync pull left on top to Now Playing, but only when the local
     * player is not active (playing, or buffering toward play) and the row differs from what is
     * loaded (D364). Resolves the real queue exactly like [resume] — so Play afterwards works
     * and the rest of the show is there — but loads it paused at the remote
     * `trackIndex`/`positionMs`.
     */
    internal fun applyRemoteProgressIfIdle(progress: Progress) {
        val c = controller ?: return
        val ref = parseQueueKey(progress.queueKey) ?: return
        if (ref.kind == QueueKind.YOUTUBE || ref.kind == QueueKind.YOUTUBE_PLAYLIST) return // Resolves asynchronously; can't load paused.
        if (!shouldApplyRemoteProgress(
                playerIsActive = isPlayerActive(c),
                loadedQueueKey = _state.value.queueKey,
                loadedTrackIndex = c.currentMediaItemIndex,
                loadedPositionMs = c.currentPosition,
                remote = progress,
            )
        ) return
        viewModelScope.launch {
            runCatching { loadQueue(progress, ref, progress.trackIndex, progress.positionMs, autoplay = false) }
                .onFailure { Log.w("PlayerViewModel", "Sync refresh of Now Playing failed: ${it.message}") }
        }
    }

    /**
     * Hide from "Continue listening" without losing it — it stays in history, and playing
     * it again brings it back.
     */
    fun dismiss(progress: Progress) {
        viewModelScope.launch {
            progressDao.dismiss(progress.queueKey)
            withContext(Dispatchers.IO) { resumeCache.evict(progress.queueKey) }
            AudioPrefetchWorker.enqueue(getApplication())
            SyncSession.requestDebouncedPush(progressDao)
        }
    }

    /** Erase from history entirely. */
    fun forget(progress: Progress) {
        viewModelScope.launch {
            progressDao.clear(progress.queueKey, System.currentTimeMillis())
            withContext(Dispatchers.IO) { resumeCache.evict(progress.queueKey) }
            AudioPrefetchWorker.enqueue(getApplication())
            SyncSession.requestDebouncedPush(progressDao)
        }
    }

    /** Mark as played through without actually playing to the end. */
    fun markCompleted(progress: Progress) {
        viewModelScope.launch {
            progressDao.markFinished(progress.queueKey)
            withContext(Dispatchers.IO) { resumeCache.evict(progress.queueKey) }
            AudioPrefetchWorker.enqueue(getApplication())
            SyncSession.requestDebouncedPush(progressDao)
        }
    }

    suspend fun progressFor(key: String): Progress? = progressDao.get(key)

    /**
     * Clear all cached source loudness measurements and cancel in-flight measurement (#269).
     */
    fun clearMeasuredLoudness() {
        viewModelScope.launch(Dispatchers.IO) {
            sourceLoudnessDao.clearAll()
        }
        PlaybackSettings.clearMeasuredLoudness()
    }

    fun setArtistTourPreference(artistKey: String, tourName: String?, year: String?) {
        viewModelScope.launch {
            artistTourPreferenceDao.upsertPreference(
                ArtistTourPreferenceEntity(
                    artistKey = artistKey,
                    tourName = tourName,
                    year = year,
                    updatedAt = System.currentTimeMillis(),
                )
            )
        }
    }

    fun clearArtistTourPreference(artistKey: String) {
        viewModelScope.launch {
            artistTourPreferenceDao.deletePreference(artistKey)
        }
    }

    /** Cycles a taper's preference: neutral -> PREFERRED -> AVOIDED -> neutral (#173). */
    fun cycleTaperPreference(taperName: String, current: String?) {
        viewModelScope.launch {
            when (current) {
                null -> taperPreferenceDao.upsertPreference(
                    TaperPreferenceEntity(taperName = taperName, preference = TaperPref.PREFERRED)
                )
                TaperPref.PREFERRED -> taperPreferenceDao.upsertPreference(
                    TaperPreferenceEntity(taperName = taperName, preference = TaperPref.AVOIDED)
                )
                else -> taperPreferenceDao.deletePreference(taperName)
            }
        }
    }

    /** Taper name -> "PREFERRED"/"AVOIDED"; tapers with no row are neutral. */
    fun taperPreferencesFlow(): Flow<Map<String, String>> =
        taperPreferenceDao.getAllPreferences().map { list ->
            list.associate { it.taperName to it.preference }
        }

    // --------------------------------------------------------------- controls

    fun togglePlayPause() {
        val c = controller ?: return
        if (isPlayerActive(c)) {
            c.pause()
        } else {
            c.play()
        }
    }

    fun next() = controller?.seekToNextMediaItem()
    fun previous() = controller?.seekToPreviousMediaItem()
    fun seekTo(ms: Long) {
        controller?.seekTo(ms)
    }

    fun seekToTrack(index: Int, positionMs: Long = 0) {
        val c = controller ?: return
        if (index in 0 until c.mediaItemCount) {
            c.seekTo(index, positionMs)
            c.play()
        }
    }

    fun playShowDetail(detail: ShowDetail, startIndex: Int = 0, startPositionMs: Long = 0) {
        when (detail.summary.artist.backend) {
            Backend.PHISHIN -> {
                viewModelScope.launch {
                    val show = runCatching { PhishInApi.show(detail.summary.date) }.getOrNull()
                    if (show != null) {
                        playShow(show, startIndex, startPositionMs)
                    } else {
                        playRecording(detail, startIndex, startPositionMs)
                    }
                }
            }
            Backend.RELISTEN -> {
                playRecording(detail, startIndex, startPositionMs)
            }
            Backend.YOUTUBE -> Unit
        }
    }

    // -------------------------------------------------------- comparison (#235)

    fun enterCompareSourcesMode(detail: ShowDetail) {
        val c = controller ?: return
        val currentItems = (0 until c.mediaItemCount).map { c.getMediaItemAt(it) }
        val activeRecordingId = detail.recording?.id ?: return
        val currentTrackTitle = state.value.trackTitle
        val artist = detail.summary.artist

        val originalState = CompareSourcesState(
            detail = detail,
            activeRecordingId = activeRecordingId,
            isComparing = true,
            originalQueue = currentItems,
            originalTrackIndex = c.currentMediaItemIndex,
            originalPositionMs = c.currentPosition,
            originalPlayWhenReady = c.playWhenReady,
            comparisonItems = emptyMap()
        )
        _compareState.value = originalState

        viewModelScope.launch {
            val items = mutableMapOf<String, MediaItem>()
            val sources = listOfNotNull(detail.recording) + detail.alternates
            for (source in sources) {
                runCatching {
                    val sourceDetail = if (artist.backend == Backend.PHISHIN) {
                        detail
                    } else {
                        RelistenApi.show(artist.id, detail.summary.date).toShowDetail(artist, source.id)
                    }
                    val matchedTrack = sourceDetail.tracks.find { it.title == currentTrackTitle }
                    if (matchedTrack != null) {
                        // Null key: comparison is ephemeral and must not overwrite saved progress or create In Progress rows.
                        val info = QueueInfo(
                            key = null,
                            title = sourceDetail.summary.date,
                            subtitle = sourceDetail.summary.where,
                            art = sourceDetail.summary.artUrl ?: sourceDetail.tracks.firstOrNull()?.artUrl,
                            artist = artist.name,
                            artistId = artist.id,
                        )
                        items[source.id] = recordingMediaItem(matchedTrack, info)
                    }
                }
            }
            _compareState.value = originalState.copy(comparisonItems = items)
        }
    }

    fun switchComparisonSource(recordingId: String) {
        val st = _compareState.value ?: return
        val c = controller ?: return
        if (st.activeRecordingId == recordingId) return
        val item = st.comparisonItems[recordingId] ?: return
        
        val pos = c.currentPosition
        c.pause()
        c.setMediaItem(item)
        c.prepare()
        c.seekTo(pos)
        c.play()

        _compareState.value = st.copy(activeRecordingId = recordingId)
    }

    fun exitCompareSourcesMode() {
        val st = _compareState.value ?: return
        val c = controller ?: return
        _compareState.value = null

        c.pause()
        c.setMediaItems(st.originalQueue, st.originalTrackIndex, st.originalPositionMs)
        c.prepare()
        if (st.originalPlayWhenReady) c.play()
    }

    override fun onCleared() {
        controller?.release()
        controller = null
        super.onCleared()
    }
}

/** How far the loaded position may sit from a pulled row's before Now Playing is refreshed. */
internal const val REMOTE_POSITION_TOLERANCE_MS = 3_000L
