package dev.mike.couchtour

import android.app.PendingIntent
import androidx.media3.common.util.UnstableApi
import androidx.annotation.OptIn
import androidx.core.net.toUri
import android.content.Intent
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.net.Uri
import androidx.media3.cast.RemoteCastPlayer
import androidx.media3.cast.SessionAvailabilityListener
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.LibraryResult
import androidx.media3.session.MediaLibraryService
import androidx.media3.session.MediaLibraryService.LibraryParams
import androidx.media3.session.MediaLibraryService.MediaLibrarySession
import androidx.media3.session.MediaSession
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.SettableFuture
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Keys stuffed into MediaMetadata.extras so the service can attribute a track to its queue. */
object Keys {
    const val QUEUE_KEY = "queue_key"
    const val QUEUE_TITLE = "queue_title"
    const val QUEUE_SUBTITLE = "queue_subtitle"
    const val QUEUE_ART = "queue_art"
    const val WAVEFORM = "waveform"
    const val BACKEND = "backend"
    const val TRACK_ID = "track_id"
    const val LIKED = "liked"
    const val LIKES_COUNT = "likes_count"
    const val FLAC_URL = "flac_url"
    const val MP3_URL = "mp3_url"
    const val SHOW_DATE = "show_date"
    const val VENUE_NAME = "venue_name"
    const val VENUE_LOCATION = "venue_location"
    const val ARTIST_NAME = "artist_name"
    const val ARTIST_ID = "artist_id"
    const val SHOW_RATING = "show_rating"
    const val TAPE_LINEAGE = "tape_lineage"
    const val SET_NAME = "set_name"
    const val TRACK_POSITION = "track_position"
    const val DURATION_MS = "duration_ms"
    const val LEVELING_KEY = "leveling_key"
    const val IS_RESUME = "is_resume"
    const val START_POSITION_MS = "start_position_ms"
    const val START_INDEX = "start_index"

    /** YouTube playback (#234): the resolved stream URLs and the current playback mode. */
    const val YOUTUBE_AUDIO_URL = "youtube_audio_url"
    const val YOUTUBE_VIDEO_URL = "youtube_video_url"
    const val YOUTUBE_MODE = "youtube_mode"

    const val IS_JAM_CHART = "is_jam_chart"
    const val TRACK_SLUG = "track_slug"
    const val JAM_CHART_NOTES = "jam_chart_notes"

    /** Cast has to be told what to carry across the wire; nothing else enumerates these. */
    val ALL = listOf(
        QUEUE_KEY, QUEUE_TITLE, QUEUE_SUBTITLE, QUEUE_ART, WAVEFORM, BACKEND, TRACK_ID,
        LIKED, LIKES_COUNT, FLAC_URL, MP3_URL, SHOW_DATE, VENUE_NAME, VENUE_LOCATION, ARTIST_NAME, ARTIST_ID,
        SHOW_RATING, TAPE_LINEAGE, SET_NAME, TRACK_POSITION, DURATION_MS,
        LEVELING_KEY,
        IS_RESUME, START_POSITION_MS, START_INDEX,
        YOUTUBE_AUDIO_URL, YOUTUBE_VIDEO_URL, YOUTUBE_MODE,
        IS_JAM_CHART, TRACK_SLUG, JAM_CHART_NOTES
    )
}

/**
 * Everything needed to pick playback up on another player: the queue, where in it we are,
 * and whether it was running. Captured continuously, because a cast session that drops has
 * already thrown its queue away by the time we're told about it.
 */
private data class Handoff(
    val items: List<MediaItem>,
    val index: Int,
    val positionMs: Long,
    val playWhenReady: Boolean,
)

/**
 * How much of the next queue item to decode-buffer while the current one still plays
 * (#141). One-sided tradeoff: a few seconds of extra read-ahead on the track that's about
 * to start, against a multi-hundred-millisecond stall at every segue when there is none.
 */
private const val GAPLESS_PRELOAD_US = 10_000_000L

/**
 * Foreground media service. This is the piece a WebView can't provide: it owns the
 * MediaSession that Android surfaces on the lockscreen, in the notification shade, and
 * to Bluetooth / headset buttons — and, as a [MediaLibraryService], the browse tree Android
 * Auto uses to show years, shows and tracks on a head unit.
 *
 * It owns both players — the local ExoPlayer and, once Cast is available, a RemoteCastPlayer
 * — and hands the session whichever one is live. Everything above it (the UI's
 * MediaController, the progress writer) is deliberately unaware of which.
 */
@OptIn(UnstableApi::class)
class PlaybackService : MediaLibraryService() {

    @androidx.annotation.VisibleForTesting
    internal var session: MediaLibrarySession? = null
    private var localPlayer: ExoPlayer? = null
    private var castPlayer: RemoteCastPlayer? = null
    private var handoff: Handoff? = null
    private var resumeProtection: ResumeProtection? = null
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    // Outlives service scope.cancel() in onDestroy so the final progress write completes.
    private val persistScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private data class ResumeProtection(
        val queueKey: String,
        val targetIndex: Int,
        val targetPositionMs: Long,
        var protecting: Boolean = true,
        var awaitingFirstPlayOrSeek: Boolean = true,
    )

    // Volume leveling (#267). The processor sits in the local player's render pipeline —
    // one instance for the service's lifetime, so its gain state survives track changes
    // and reconfigures without dropping audio. Cast bypasses it entirely: the receiver
    // renders, so a cast queue plays un-leveled (same as the macOS tap being skipped on
    // external audio devices).
    private val levelingProcessor = LevelingAudioProcessor()
    private lateinit var volumeLeveler: VolumeLeveler

    // ListenBrainz (#1051). The sink drops listens unless the feature is on with a token.
    // The clocks are swappable so tests can play 35 s without waiting 35 s.
    @androidx.annotation.VisibleForTesting
    internal var listenElapsedMs: () -> Long = { android.os.SystemClock.elapsedRealtime() }
    @androidx.annotation.VisibleForTesting
    internal var listenEpochSec: () -> Long = { System.currentTimeMillis() / 1000 }
    private val listenBrainz = ListenBrainzScrobbler(
        elapsedMs = { listenElapsedMs() },
        epochSec = { listenEpochSec() },
        clientVersion = BuildConfig.VERSION_NAME,
        sink = { listen ->
            if (ListenBrainz.record(applicationContext, listen)) {
                DiagnosticsLog.log("listenbrainz.listen", "listen" to listen.id)
            }
        },
    )

    // -------------------------------------------------------------- audio focus / ducking
    // Cast doesn't touch phone audio, so focus is only ever requested for localPlayer.

    private var audioFocusRequest: AudioFocusRequest? = null

    /** Set only when we paused *because* of a transient loss, so regaining focus resumes. */
    private var pausedByAudioFocusLoss = false

    private val audioFocusListener = AudioManager.OnAudioFocusChangeListener { change ->
        val player = localPlayer ?: return@OnAudioFocusChangeListener
        when (change) {
            AudioManager.AUDIOFOCUS_GAIN -> {
                player.volume = 1f
                if (pausedByAudioFocusLoss) {
                    pausedByAudioFocusLoss = false
                    player.play()
                }
            }
            AudioManager.AUDIOFOCUS_LOSS -> {
                pausedByAudioFocusLoss = false
                player.pause()
                abandonAudioFocus()
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                if (player.isPlaying) pausedByAudioFocusLoss = true
                player.pause()
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> player.volume = 0.2f
        }
    }

    private fun requestAudioFocus() {
        if (audioFocusRequest != null) return
        val audioManager = getSystemService(AudioManager::class.java) ?: return
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(
                android.media.AudioAttributes.Builder()
                    .setUsage(android.media.AudioAttributes.USAGE_MEDIA)
                    .setContentType(android.media.AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
            .setOnAudioFocusChangeListener(audioFocusListener)
            .build()
        if (audioManager.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
            audioFocusRequest = request
        }
    }

    private fun abandonAudioFocus() {
        val request = audioFocusRequest ?: return
        getSystemService(AudioManager::class.java)?.abandonAudioFocusRequest(request)
        audioFocusRequest = null
        pausedByAudioFocusLoss = false
        localPlayer?.volume = 1f
    }

    override fun onCreate() {
        super.onCreate()
        Favorites.init(this)

        val player = buildLocalPlayer()
        localPlayer = player

        // Gapless (#141). Media3's decoded playback has no sample-exact seam between
        // separate items — that only exists in audio-offload, which not every device or
        // codec negotiates — but it does own the two gaps you can actually hear in a
        // segue: the buffering stall at the transition, closed by preloading the next
        // item while this one plays, and pause-at-end-of-items, which we never want
        // between songs in one set (that's Media3's default; set explicitly so a future
        // reader doesn't have to trust it). Collected live so flipping the toggle in
        // Settings reconfigures the running player. Inert while casting — this isn't the
        // session player then — and still the configuration when playback hands back.
        scope.launch {
            PlaybackSettings.gapless.collect { gapless ->
                player.setPreloadConfiguration(
                    if (gapless) ExoPlayer.PreloadConfiguration(GAPLESS_PRELOAD_US)
                    else ExoPlayer.PreloadConfiguration.DEFAULT
                )
                player.setPauseAtEndOfMediaItems(false)
            }
        }

        // Volume leveling (#267). Reacts to queue transitions (see playerListener) and to
        // the toggle: off means 0 dB immediately and no measurement running; on means
        // re-evaluate whatever queue is loaded right now.
        volumeLeveler = VolumeLeveler(
            scope = scope,
            db = PhishInDb.get(applicationContext),
            measurer = LoudnessMeasurer(
                decoder = MediaCodecSegmentDecoder(),
                tempDir = cacheDir,
            ),
            startupGate = CouchTourApp.startupGate,
        )
        scope.launch {
            PlaybackSettings.levelVolume.collect { enabled ->
                if (enabled) {
                    updateLeveling(session?.player?.currentMediaItem)
                } else {
                    volumeLeveler.onDisabled { levelingProcessor.resetGain() }
                }
            }
        }
        scope.launch {
            PlaybackSettings.clearCacheRequests.collect {
                volumeLeveler.clearAll { levelingProcessor.resetGain() }
            }
        }

        // Tapping the notification opens the app, which then navigates to whatever is
        // playing at that moment. The PendingIntent is built once and the queue changes as
        // playback moves, so the destination is resolved on arrival rather than baked in.
        val openApp = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java)
                .setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                .putExtra(MainActivity.EXTRA_OPEN_NOW_PLAYING, true),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        session = MediaLibrarySession.Builder(this, player, LibrarySessionCallback())
            .setSessionActivity(openApp)
            .build()

        // Save on the events that matter immediately. The same listener goes on the cast
        // player too, so casting scrobbles and records progress exactly like local playback.
        player.addListener(playerListener)

        startProgressSaver()

        // Cast initialises off the main thread and may never arrive at all, so the player
        // is attached whenever it turns up rather than waited for.
        scope.launch {
            Casting.castContext.filterNotNull().first()
            attachCast()
        }
    }

    private fun buildLocalPlayer(): ExoPlayer {
        // The leveling processor has to be in the sink's processor chain, which means
        // building the sink ourselves through a custom renderers factory. Everything else
        // about the factory stays default — this only reroutes buildAudioSink.
        val renderersFactory = object : DefaultRenderersFactory(this) {
            override fun buildAudioSink(
                context: android.content.Context,
                enableFloatOutput: Boolean,
                enableAudioTrackPlaybackParameters: Boolean,
            ): AudioSink = DefaultAudioSink.Builder(context)
                .setAudioProcessors(arrayOf<AudioProcessor>(levelingProcessor))
                .build()
        }
        val mediaSourceFactory = DefaultMediaSourceFactory(this)
            .setDataSourceFactory(AudioCache.get(this).dataSourceFactory(this))
        return ExoPlayer.Builder(this, renderersFactory)
            .setMediaSourceFactory(mediaSourceFactory)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                    .build(),
                // Handled by hand below instead: Media3's own AudioFocusManager marks
                // MUSIC-content requests as willPauseWhenDucked = false, which tells the
                // platform it may duck us silently at the mixer on API 26+ — and having
                // said that, the platform never delivers AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK
                // to us at all, so ExoPlayer's own duck-to-20% code path never runs. Mixer
                // ducking is real but device/OEM-dependent and was inaudible on at least one
                // device (#23); requesting focus ourselves makes the duck deterministic.
                /* handleAudioFocus = */ false
            )
            .setHandleAudioBecomingNoisy(true)
            .build()
    }

    // Fed from the listener and from player swaps, so the saver below can sleep while paused.
    private val playingFlag = MutableStateFlow(false)

    private fun updatePlayingFlag() {
        playingFlag.value = session?.player?.isPlaying == true
    }

    private fun startProgressSaver() {
        // ...and on a slow tick while playing, so a crash or swipe-away loses at most 5s.
        scope.launch {
            runWhilePlaying(playingFlag, 5_000) {
                saveNow(enqueuePrefetch = false)
                listenBrainz.onTick(session?.player?.isPlaying == true)
            }
        }
    }

    @androidx.annotation.VisibleForTesting
    internal val playerListener = object : Player.Listener {
        private var wasPlaying = false
        private var currentTrackId: String? = null
        private var justChangedTracks = false

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            if (isPlaying) {
                resumeProtection?.awaitingFirstPlayOrSeek = false
            }
            saveNow(enqueuePrefetch = !isPlaying)
            updatePlayingFlag()
            listenBrainz.onIsPlayingChanged(isPlaying)
            SyncSession.requestDebouncedPush(progressDao())
            if (wasPlaying && !isPlaying) {
                DiagnosticsLog.log("playback.stop")
            } else if (!wasPlaying && isPlaying) {
                val isUnpause = !justChangedTracks
                logPlaybackStart(isUnpause = isUnpause)
                justChangedTracks = false
            }
            wasPlaying = isPlaying
            if (session?.player === localPlayer) {
                if (isPlaying) requestAudioFocus() else if (!pausedByAudioFocusLoss) abandonAudioFocus()
            }
        }

        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            if (playWhenReady) {
                resumeProtection?.awaitingFirstPlayOrSeek = false
            }
        }

        override fun onPositionDiscontinuity(
            oldPosition: Player.PositionInfo,
            newPosition: Player.PositionInfo,
            reason: Int,
        ) {
            if (reason == Player.DISCONTINUITY_REASON_SEEK ||
                reason == Player.DISCONTINUITY_REASON_SKIP
            ) {
                resumeProtection?.awaitingFirstPlayOrSeek = false
            }
        }

        override fun onMediaItemTransition(item: MediaItem?, reason: Int) {
            val state = session?.player?.playbackState
            if (reason == Player.MEDIA_ITEM_TRANSITION_REASON_SEEK ||
                reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO
            ) {
                resumeProtection?.awaitingFirstPlayOrSeek = false
                if (state == Player.STATE_READY || state == Player.STATE_ENDED) {
                    resumeProtection?.protecting = false
                }
            }
            val trackId = item?.mediaMetadata?.extras?.getString(Keys.TRACK_ID) ?: item?.mediaId
            if (currentTrackId != trackId) {
                if (wasPlaying && currentTrackId != null) {
                    DiagnosticsLog.log("playback.stop")
                }
                currentTrackId = trackId
                justChangedTracks = true

                val player = session?.player
                if (player != null && player.isPlaying) {
                    logPlaybackStart(isUnpause = false)
                    justChangedTracks = false
                }
            }

            saveNow(enqueuePrefetch = true)
            SyncSession.requestDebouncedPush(progressDao())
            updateLeveling(item)
            listenBrainz.onMediaItemTransition(item, reason, session?.player?.isPlaying == true)
        }

        // Without this a stream that never starts (stuck buffering) leaves no trace in
        // Diagnostics: the only evidence was in logcat, which a sideloaded user can't reach.
        override fun onPlayerError(error: PlaybackException) {
            val uri = session?.player?.currentMediaItem?.localConfiguration?.uri
            DiagnosticsLog.log(
                "playback.error",
                DiagnosticsLog.Level.ERROR,
                *playbackErrorFields(error, uri?.host, uri?.lastPathSegment?.substringAfterLast('.')).toTypedArray()
            )
        }

        override fun onPlaybackStateChanged(state: Int) {
            DiagnosticsLog.log(
                "playback.state",
                "state" to playbackStateName(state),
                "playWhenReady" to session?.player?.playWhenReady
            )
            if (state == Player.STATE_READY || state == Player.STATE_ENDED) {
                val player = session?.player
                val protection = resumeProtection
                if (player != null && protection != null && protection.protecting &&
                    hasReachedResumeTarget(player, protection, stateOverride = state)
                ) {
                    protection.protecting = false
                }
                saveNow(enqueuePrefetch = state == Player.STATE_ENDED)
                SyncSession.requestDebouncedPush(progressDao())
            }
        }

        private fun logPlaybackStart(isUnpause: Boolean) {
            val item = session?.player?.currentMediaItem ?: return
            val extras = item.mediaMetadata.extras
            val trackId = extras?.getString(Keys.TRACK_ID) ?: item.mediaId
            val show = extras?.getString(Keys.SHOW_DATE) ?: extras?.getString(Keys.QUEUE_KEY).orEmpty()
            val source = extras?.getString(Keys.BACKEND) ?: "phishin"
            val targetIndex = extras?.getInt(Keys.START_INDEX, -1) ?: -1
            val isResume = isUnpause || (extras?.getBoolean(Keys.IS_RESUME, false) == true && (targetIndex == -1 || targetIndex == session?.player?.currentMediaItemIndex))
            DiagnosticsLog.log(
                "playback.start",
                "track" to trackId,
                "show" to show,
                "source" to source,
                "resume" to isResume
            )
        }
    }

    /**
     * Feed the current queue to the leveler (#267): one measurement per source, keyed by
     * the playing item's [Keys.LEVELING_KEY]. Called on every transition and on the toggle.
     *
     * Samples only timeline items whose [Keys.LEVELING_KEY] matches [key] so mixed-show queues
     * (phish.in public playlists, local playlists, liked tracks) never pool tracks from other
     * shows under one show's cache key. An item without a [Keys.LEVELING_KEY] (a shuffled queue,
     * or a Relisten row of a local playlist) cancels any in-flight measurement and resets
     * [levelingProcessor] gain to `0.0` dB (ramped by [LevelingAudioProcessor.setGainDb]).
     */
    private fun updateLeveling(item: MediaItem?) {
        if (!PlaybackSettings.levelVolume.value) return
        val player = session?.player ?: return
        val key = item?.mediaMetadata?.extras?.getString(Keys.LEVELING_KEY)
        val timelineItems = (0 until player.mediaItemCount).map { player.getMediaItemAt(it) }
        val samples = levelingSamplesForKey(key, timelineItems)
        volumeLeveler.onQueueChanged(key, samples) { gainDb ->
            // Main thread (scope is Main): the documented caller side of setGainDb.
            levelingProcessor.setGainDb(gainDb)
        }
    }

    // -------------------------------------------------------------------- cast

    private fun attachCast() {
        // Only looks up the CastContext the app has already initialised — which is why this
        // waits for that first. The context it needs is this service, for the DeviceInfo
        // that names the TV in the system volume panel.
        val cast = RemoteCastPlayer.Builder(this)
            .setMediaItemConverter(CastItemConverter())
            .build()
        cast.addListener(playerListener)
        cast.setSessionAvailabilityListener(object : SessionAvailabilityListener {
            override fun onCastSessionAvailable() = switchTo(cast)
            override fun onCastSessionUnavailable() {
                localPlayer?.let { switchTo(it) }
            }
        })
        castPlayer = cast
        // The service can be created while a cast session is already running — the app was
        // killed and relaunched, or the session was resumed by the framework.
        if (cast.isCastSessionAvailable) switchTo(cast)
    }

    /**
     * Move playback between the phone and the TV.
     *
     * Note what this deliberately does *not* do: it never clears the outgoing player's
     * queue. Clearing empties the timeline, which puts the player in `STATE_ENDED`, which
     * the progress writer reads as "played through to the encore" (D20) — a show would mark
     * itself finished every time you cast it. Stopping leaves the queue alone and lands in
     * `STATE_IDLE` instead.
     */
    private fun switchTo(next: Player) {
        val session = session ?: return
        val current = session.player
        if (current === next) return

        // Where the outgoing player actually is. A cast player that has just lost its
        // session still reports its last queue and position — but not when the receiver
        // cleared the queue first, which is what happens when someone else takes the TV.
        // The last tick's copy covers that case.
        val from = snapshot(current) ?: handoff
        (current as? ExoPlayer)?.stop()

        // Loaded before the session is handed over, so controllers and the notification
        // see the queue arrive rather than blinking empty in between.
        if (from != null && from.items.isNotEmpty()) {
            next.setMediaItems(from.items, from.index, from.positionMs)
            next.prepare()
            // Casting picks up where the phone left off, playing. Coming back the other way
            // it waits: the cast session usually ends because someone else took the TV, and
            // the phone suddenly playing out loud in that room is not what anyone wanted.
            next.playWhenReady = from.playWhenReady && next !== localPlayer
        }
        session.setPlayer(next)
        updatePlayingFlag()
        // Kept, not replaced: a cast player reports an empty queue until the receiver has
        // loaded it, and overwriting the fallback with that would lose the queue outright
        // if the session then failed.
        snapshot(next)?.let { handoff = it }
    }

    private fun snapshot(player: Player): Handoff? {
        val count = player.mediaItemCount
        if (count == 0) return null
        return Handoff(
            items = (0 until count).map { player.getMediaItemAt(it) },
            index = player.currentMediaItemIndex,
            positionMs = player.currentPosition.coerceAtLeast(0),
            playWhenReady = player.playWhenReady,
        )
    }

    @androidx.annotation.VisibleForTesting
    internal fun saveNow(enqueuePrefetch: Boolean = false, targetScope: CoroutineScope = scope) {
        val player = session?.player ?: return
        snapshot(player)?.let { handoff = it }
        val item = player.currentMediaItem ?: return
        val extras = item.mediaMetadata.extras ?: return
        val key = extras.getString(Keys.QUEUE_KEY) ?: return

        // If player is idle (e.g. stopped/released), do not overwrite saved progress.
        if (player.playbackState == Player.STATE_IDLE) return

        val isResume = extras.getBoolean(Keys.IS_RESUME, false)
        val requestedIdx = extras.getInt(Keys.START_INDEX, -1)
        val requestedPos = extras.getLong(Keys.START_POSITION_MS, 0L)

        val protection = resumeProtection?.takeIf { it.queueKey == key }
        if (protection == null && resumeProtection != null) {
            resumeProtection = null
        }
        if (protection != null && protection.protecting && hasReachedResumeTarget(player, protection)) {
            protection.protecting = false
        }

        // Protect against initial preparation/transition replacing the requested resume target,
        // keeping target index and position together as a pair until the target is reached or
        // the user seeks/changes track (#1155).
        val (trackIndex, positionMs) = if (protection != null && protection.protecting) {
            protection.targetIndex to protection.targetPositionMs
        } else {
            player.currentMediaItemIndex to player.currentPosition.coerceAtLeast(0)
        }

        if (protection != null && (player.playWhenReady ||
                (!protection.protecting && (trackIndex != requestedIdx || positionMs != requestedPos)))
        ) {
            protection.awaitingFirstPlayOrSeek = false
        }

        // A queue restored paused with no playback or seek since restore has nothing new to
        // record. Stamping it with the current time would let this device's old position win
        // sync over newer listening (#1154, #1170).
        if (isResume && protection?.awaitingFirstPlayOrSeek == true &&
            !player.playWhenReady && player.playbackState != Player.STATE_ENDED &&
            trackIndex == requestedIdx && positionMs == requestedPos
        ) return

        val progress = Progress(
            queueKey = key,
            title = extras.getString(Keys.QUEUE_TITLE).orEmpty(),
            subtitle = extras.getString(Keys.QUEUE_SUBTITLE).orEmpty(),
            artUrl = extras.getString(Keys.QUEUE_ART),
            trackIndex = trackIndex,
            positionMs = positionMs,
            // From the item at the saved index, not the current one: during resume preparation
            // the player can sit on an earlier track while we retain the requested target.
            trackTitle = (if (trackIndex in 0 until player.mediaItemCount) player.getMediaItemAt(trackIndex) else item)
                .mediaMetadata.title?.toString().orEmpty(),
            updatedAt = System.currentTimeMillis(),
            // Derived, never passed in: STATE_ENDED means the queue ran out, i.e. the show
            // played through its encore. Deriving it here means the several listeners that
            // all fire at the end of a queue can't race to clobber each other's value, and
            // any later play of the same show clears the flag on its own.
            finished = player.playbackState == Player.STATE_ENDED,
            // Read off the metadata rather than the extras: the item already publishes an
            // artist for external scrobblers to read (D50), so there is nothing to add and
            // no second copy to keep in step.
            artist = item.mediaMetadata.artist?.toString().orEmpty(),
        )
        targetScope.launch {
            val dao = PhishInDb.get(applicationContext).progressDao()
            dao.put(progress)
            val cache = CouchTourApp.resumeCache(applicationContext)
            if (progress.finished) {
                cache.evict(progress.queueKey)
            } else {
                cache.prune(dao)
            }
            if (enqueuePrefetch) {
                AudioPrefetchWorker.enqueue(applicationContext)
                val inProgress = dao.inProgress().first()
                val audioQuality = PlaybackSettings.audioQuality.value
                val skipFiller = PlaybackSettings.skipFiller.value
                withContext(Dispatchers.IO) {
                    val metadata = buildMap {
                        for (row in AudioCache.topInProgressRows(inProgress)) {
                            AudioCache.tracksFromResumeCache(row.queueKey, cache, skipFiller)?.let {
                                put(row.queueKey, it)
                            }
                        }
                    }
                    AudioCache.get(applicationContext).evict(inProgress, metadata, audioQuality)
                }
            }
        }
        val trackId = extras.getString(Keys.TRACK_ID) ?: item.mediaId
        val duration = if (player.duration > 0) player.duration else extras.getLong(Keys.DURATION_MS, 0L)
        val pct = if (duration > 0) ((progress.positionMs * 100) / duration).toInt().coerceIn(0, 100) else 0
        DiagnosticsLog.log("playback.progress", "track" to trackId, "pct" to pct, "status" to "saved")
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaLibrarySession? = session

    // -------------------------------------------------------------------- browse tree

    /**
     * Android Auto's MediaBrowser calls in from a Binder thread and expects a
     * ListenableFuture back, not a suspend function — this bridges the two so the browse
     * tree can be built with the same suspending [PhishInApi] calls the rest of the app uses.
     */
    private fun <T : Any> CoroutineScope.futureOf(block: suspend () -> T): ListenableFuture<T> {
        val future = SettableFuture.create<T>()
        launch {
            try {
                future.set(block())
            } catch (t: Throwable) {
                future.setException(t)
            }
        }
        return future
    }

    private inner class LibrarySessionCallback : MediaLibrarySession.Callback {

        override fun onGetLibraryRoot(
            session: MediaLibrarySession,
            browser: MediaSession.ControllerInfo,
            params: LibraryParams?,
        ): ListenableFuture<LibraryResult<MediaItem>> =
            Futures.immediateFuture(LibraryResult.ofItem(rootItem(), params))

        override fun onGetChildren(
            session: MediaLibrarySession,
            browser: MediaSession.ControllerInfo,
            parentId: String,
            page: Int,
            pageSize: Int,
            params: LibraryParams?,
        ): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> {
            val node = BrowseNode.parse(parentId)
            return scope.futureOf {
                // A network hiccup in the car shouldn't crash the browse service — an empty
                // folder is a safe, recoverable result; a dead Binder call is not.
                val children = node?.let { runCatching { autoChildren(it) }.getOrDefault(emptyList()) }
                    ?: emptyList()
                LibraryResult.ofItemList(children.drop(page * pageSize).take(pageSize), params)
            }
        }

        /**
         * The app's own controller sends complete items, but Android Auto sends just the tapped
         * track's media ID, which Media3 rejects unless it is turned into something playable.
         */
        override fun onSetMediaItems(
            mediaSession: MediaSession,
            controller: MediaSession.ControllerInfo,
            mediaItems: List<MediaItem>,
            startIndex: Int,
            startPositionMs: Long,
        ): ListenableFuture<MediaSession.MediaItemsWithStartPosition> {
            val tapped = mediaItems.singleOrNull()
                ?.takeIf { it.localConfiguration == null }
                ?.let { AutoTrackId.parse(it.mediaId) }
                ?: run {
                    armResumeProtectionIfNeeded(mediaItems, startIndex, startPositionMs)
                    return super.onSetMediaItems(mediaSession, controller, mediaItems, startIndex, startPositionMs)
                }
            return scope.futureOf {
                autoQueue(tapped).also { result ->
                    armResumeProtectionIfNeeded(result.mediaItems, result.startIndex, result.startPositionMs)
                }
            }
        }
    }

    private fun armResumeProtectionIfNeeded(items: List<MediaItem>, startIndex: Int, startPositionMs: Long) {
        val extras = items.firstOrNull()?.mediaMetadata?.extras
        val isResume = extras?.getBoolean(Keys.IS_RESUME, false) == true
        val key = extras?.getString(Keys.QUEUE_KEY)
        resumeProtection = if (isResume && key != null && startIndex >= 0) {
            ResumeProtection(key, startIndex, startPositionMs.coerceAtLeast(0L))
        } else {
            null
        }
    }

    private fun hasReachedResumeTarget(
        player: Player,
        protection: ResumeProtection,
        stateOverride: Int? = null,
    ): Boolean {
        val idx = player.currentMediaItemIndex
        val pos = player.currentPosition.coerceAtLeast(0L)
        val pastTarget = idx > protection.targetIndex ||
            (idx == protection.targetIndex && pos > protection.targetPositionMs)
        val atOrPastTarget = idx > protection.targetIndex ||
            (idx == protection.targetIndex && pos >= protection.targetPositionMs)
        val state = stateOverride ?: player.playbackState
        val isReadyOrEnded = state == Player.STATE_READY || state == Player.STATE_ENDED
        return pastTarget || (isReadyOrEnded && atOrPastTarget)
    }

    /** [childrenFor], with playable tracks re-keyed so a tap can be traced back to its queue. */
    private suspend fun autoChildren(node: BrowseNode): List<MediaItem> {
        val (items, first) = if (node is BrowseNode.Resume) {
            val queue = resumeQueue(node.queueKey)
            queue.items.drop(queue.startIndex) to queue.startIndex
        } else childrenFor(node) to 0
        return items.mapIndexed { i, item ->
            if (item.mediaMetadata.isPlayable != true) item
            else item.buildUpon().setMediaId(AutoTrackId(first + i, item.mediaId, node.id).id).build()
        }
    }

    /**
     * The full queue behind a tapped track. Always the whole list, never the part a resume folder
     * shows: progress is saved by index, so a shortened queue would record the wrong track.
     */
    private suspend fun autoQueue(tapped: AutoTrackId): MediaSession.MediaItemsWithStartPosition {
        val node = BrowseNode.parse(tapped.parentId) ?: error("Unknown browse folder")
        val resume = (node as? BrowseNode.Resume)?.let { resumeQueue(it.queueKey) }
        val items = resume?.items ?: childrenFor(node)
        // The index settles which copy was tapped when a playlist repeats a track.
        val index = tapped.index.takeIf { items.getOrNull(it)?.mediaId == tapped.trackId }
            ?: items.indexOfFirst { it.mediaId == tapped.trackId }
        check(index >= 0) { "Tapped track is no longer in its queue" }
        if (resume == null || index != resume.startIndex || resume.positionMs <= 0L) {
            return MediaSession.MediaItemsWithStartPosition(items, index, 0L)
        }
        return MediaSession.MediaItemsWithStartPosition(
            items.markedAsResume(index, resume.positionMs), index, resume.positionMs,
        )
    }

    private fun browsableItem(
        id: String,
        title: String,
        subtitle: String? = null,
        artUri: String? = null,
    ): MediaItem {
        val meta = MediaMetadata.Builder()
            .setTitle(title)
            .apply { subtitle?.let { setSubtitle(it) } }
            .apply { artUri?.let { setArtworkUri(it.requireHttps().toUri()) } }
            .setIsBrowsable(true)
            .setIsPlayable(false)
            .build()
        return MediaItem.Builder().setMediaId(id).setMediaMetadata(meta).build()
    }

    private fun rootItem(): MediaItem = browsableItem(BrowseNode.Root.id, "Couch Tour")

    private suspend fun childrenFor(node: BrowseNode): List<MediaItem> = when (node) {
        BrowseNode.Root -> rootChildren()
        BrowseNode.Continue -> continueChildren()
        BrowseNode.Years -> yearsChildren()
        BrowseNode.Artists -> artistsChildren()
        is BrowseNode.Year -> yearChildren(node.period)
        is BrowseNode.Tour -> tourChildren(node.period, node.name)
        is BrowseNode.ShowNode -> showTrackItems(PhishInApi.show(node.date))
        is BrowseNode.Artist -> artistPeriodsChildren(node)
        is BrowseNode.ArtistPeriod -> artistShowsChildren(node)
        is BrowseNode.Recording -> recordingChildren(node)
        is BrowseNode.Resume -> resumeChildren(node.queueKey)
    }

    private suspend fun rootChildren(): List<MediaItem> {
        val hasProgress = progressDao().inProgress().first().isNotEmpty()
        return buildList {
            if (hasProgress) add(browsableItem(BrowseNode.Continue.id, "Continue Listening"))
            add(browsableItem(BrowseNode.Artists.id, "Artists"))
        }
    }

    private suspend fun artistsChildren(): List<MediaItem> {
        val byBackend = loadArtistsByBackend()
        val favorites = Favorites.keys.value
        return mergeArtists(byBackend, favorites).map { artist ->
            browsableItem(
                id = BrowseNode.Artist(artist.backend.id, artist.id).id,
                title = artist.name,
                subtitle = if (artist.showCount > 0) "${artist.showCount} ${plural(artist.showCount, "show")}" else null,
            )
        }
    }

    private suspend fun artistPeriodsChildren(node: BrowseNode.Artist): List<MediaItem> {
        val backend = Backend.from(node.backend) ?: return emptyList()
        val source = sourceFor(backend)
        val artist = source.artists().firstOrNull { it.id == node.artistId } ?: return emptyList()
        return source.periods(artist).sortedByDescending { it.label }.map { period ->
            browsableItem(
                id = BrowseNode.ArtistPeriod(node.backend, node.artistId, period.id).id,
                title = period.label,
                // periods() is the same seam yearsChildren's own "Popular" entry rides
                // (D158) — this generic path doesn't special-case it today (Auto's own
                // "Artists" root never lists Phish, per artistsChildren below), but a period
                // with a real showCount of 0 must not read the same as one with none.
                subtitle = if (period.id == POPULAR_PERIOD_ID) POPULAR_PERIOD_SUBTITLE
                    else "${period.showCount} ${plural(period.showCount, "show")}",
                artUri = period.artUrl,
            )
        }
    }

    private suspend fun artistShowsChildren(node: BrowseNode.ArtistPeriod): List<MediaItem> {
        val backend = Backend.from(node.backend) ?: return emptyList()
        val source = sourceFor(backend)
        val artist = source.artists().firstOrNull { it.id == node.artistId } ?: return emptyList()
        val period = source.periods(artist).firstOrNull { it.id == node.periodId } ?: return emptyList()
        return source.shows(artist, period).map { show ->
            browsableItem(
                id = BrowseNode.Recording(node.backend, node.artistId, show.date).id,
                title = show.date,
                subtitle = show.where,
                artUri = show.artUrl,
            )
        }
    }

    /** Always the default tape (P3) — no tape switcher on a head unit, same scope cut as O3. */
    private suspend fun recordingChildren(node: BrowseNode.Recording): List<MediaItem> {
        val backend = Backend.from(node.backend) ?: return emptyList()
        val source = sourceFor(backend)
        val artist = source.artists().firstOrNull { it.id == node.artistId } ?: return emptyList()
        return recordingTrackItems(source.show(artist, node.date))
    }

    private suspend fun continueChildren(): List<MediaItem> =
        progressDao().inProgress().first().map { progress ->
            browsableItem(
                id = BrowseNode.Resume(progress.queueKey).id,
                title = progress.title,
                subtitle = listOfNotNull(progress.subtitle, progress.trackTitle)
                    .filter { it.isNotBlank() }
                    .joinToString(" · "),
                artUri = progress.artUrl,
            )
        }

    private suspend fun yearsChildren(): List<MediaItem> {
        val popular = browsableItem(
            id = BrowseNode.Year(POPULAR_PERIOD_ID).id,
            title = POPULAR_PERIOD_LABEL,
            subtitle = POPULAR_PERIOD_SUBTITLE,
        )
        val years = PhishInApi.years().map { period ->
            browsableItem(
                id = BrowseNode.Year(period.period).id,
                title = period.period,
                subtitle = "${period.showsWithAudioCount} shows",
                artUri = period.coverArtUrls?.medium,
            )
        }
        return listOf(popular) + years
    }

    /**
     * Most periods are one continuous run with a single (or no) tour name, so the year opens
     * straight onto its shows. Early, multi-tour years — several of the ranged periods like
     * "1983-1987" cover more than one — get an extra layer of tour nodes instead.
     *
     * [POPULAR_PERIOD_ID] (#21) short-circuits straight to a flat show list: its shows span
     * every year, so grouping by tour name the way a real year does would produce a folder
     * per show instead of a handful of tours.
     */
    private suspend fun yearChildren(period: String): List<MediaItem> {
        if (period == POPULAR_PERIOD_ID) return PhishInApi.popularShows().map { showItem(it) }
        val shows = PhishInApi.showsForPeriod(period)
        val tourNames = shows.mapNotNull { it.tourName }.distinct()
        if (tourNames.size <= 1) return shows.map { showItem(it) }
        return tourNames.map { name ->
            val tourShows = shows.filter { it.tourName == name }
            browsableItem(
                id = BrowseNode.Tour(period, name).id,
                title = name,
                subtitle = "${tourShows.size} shows",
                artUri = tourShows.firstOrNull { it.albumCoverUrl != null }?.albumCoverUrl,
            )
        }
    }

    private suspend fun tourChildren(period: String, name: String): List<MediaItem> =
        PhishInApi.showsForPeriod(period).filter { it.tourName == name }.map { showItem(it) }

    private fun showItem(show: Show): MediaItem = browsableItem(
        id = BrowseNode.ShowNode(show.date).id,
        title = show.date,
        subtitle = listOfNotNull(show.venueName, show.location).joinToString(" · "),
        artUri = show.albumCoverUrl ?: show.coverArtUrls?.medium,
    )

    /** A whole queue plus where "Continue listening" left off in it. */
    private class ResumeQueue(val items: List<MediaItem>, val startIndex: Int, val positionMs: Long)

    /** What the car lists for a resumed queue: the saved track first, then the rest. */
    internal suspend fun resumeChildren(queueKey: String): List<MediaItem> =
        resumeQueue(queueKey).let { it.items.drop(it.startIndex) }

    private suspend fun resumeQueue(queueKey: String): ResumeQueue {
        val ref = parseQueueKey(queueKey) ?: return ResumeQueue(emptyList(), 0, 0L)
        val progress = progressDao().get(queueKey)
        var externalStart: Int? = null
        var savedTrackFound = true
        val all = when (ref.kind) {
            QueueKind.SHOW -> showTrackItems(PhishInApi.show(ref.id))
            QueueKind.PLAYLIST -> playlistTrackItems(PhishInApi.playlist(ref.id))
            QueueKind.RECORDING -> {
                val rec = parseRecordingId(ref.id)
                if (rec == null) emptyList() else {
                    // Same fallback resume() uses on the phone: the cached artist list is the
                    // real ArtistRef (hasSets matters for the set-name divider), and the
                    // denormalised progress.artist covers it if that lookup fails offline.
                    val artist = RelistenCatalogSource.artists().firstOrNull { it.id == rec.artistSlug }
                        ?: ArtistRef(Backend.RELISTEN, rec.artistSlug, progress?.artist.orEmpty())
                    recordingTrackItems(RelistenCatalogSource.show(artist, rec.date, rec.sourceId))
                }
            }
            // A failed fetch yields an empty folder rather than a dead row, like YouTube below.
            QueueKind.ARCHIVE, QueueKind.M3U -> runCatching {
                val q = externalResumeQueue(ref, progress)
                // Not found → top of the list; the generic numeric drop below must not apply.
                externalStart = q.startIndex
                savedTrackFound = q.found
                q.items
            }.getOrDefault(emptyList())
            QueueKind.LOCAL_PLAYLIST -> localPlaylistQueueItems(PhishInDb.get(applicationContext).localPlaylistDao(), ref.id)
            QueueKind.YOUTUBE -> {
                // Resolving a video means NewPipe talking to YouTube; a failure yields an
                // empty folder rather than a dead browse row (#234). Resumes in audio mode
                // — the car (or any head unit) is a background-audio surface.
                runCatching { NewPipeStreamResolver.resolve(ref.id) }.getOrNull()?.let { resolved ->
                    listOf(
                        youtubeMediaItem(
                            YouTubeVideo(
                                id = ref.id,
                                title = progress?.trackTitle.orEmpty(),
                                channelId = "",
                                thumbnailUrl = progress?.artUrl,
                            ).withStreams(resolved),
                            YouTubePlaybackMode.AUDIO,
                            artistName = progress?.artist?.takeIf { it.isNotBlank() } ?: "Phish",
                        )
                    )
                } ?: emptyList()
            }
            QueueKind.YOUTUBE_PLAYLIST -> {
                runCatching {
                    val playlist = NewPipePlaylistResolver.resolve(ref.id)
                    val items = youtubePlaylistQueue(playlist, null).items.toMutableList()
                    if (items.isEmpty()) return@runCatching emptyList()
                    val startIdx = if (progress == null || progress.finished) 0 else progress.trackIndex.coerceIn(0, items.lastIndex)
                    val resolved = NewPipeStreamResolver.resolve(items[startIdx].mediaId)
                    items[startIdx] = resolveYouTubePlaylistItem(items[startIdx], resolved)
                    externalStart = startIdx
                    items
                }.getOrDefault(emptyList())
            }
        }
        if (progress == null || progress.finished || all.isEmpty()) return ResumeQueue(all, 0, 0L)
        val isFilterable = ref.kind == QueueKind.SHOW ||
            ref.kind == QueueKind.PLAYLIST ||
            ref.kind == QueueKind.RECORDING ||
            ref.kind == QueueKind.LOCAL_PLAYLIST
        if (isFilterable) {
            val rawIndex = resumeStartIndex(progress, all.map { it.mediaMetadata.title?.toString().orEmpty() })
            val filtered = filterPlaybackTracks(all, rawIndex, PlaybackSettings.skipFiller.value) {
                it.mediaMetadata.title?.toString().orEmpty()
            }
            return ResumeQueue(filtered.items, filtered.startIndex, progress.positionMs)
        }
        val index = (externalStart ?: progress.trackIndex).coerceIn(0, all.lastIndex)
        return ResumeQueue(all, index, if (savedTrackFound) progress.positionMs else 0L)
    }

    private fun progressDao() = PhishInDb.get(applicationContext).progressDao()

    override fun onTaskRemoved(rootIntent: Intent?) {
        val player = session?.player
        if (player == null || !player.playWhenReady || player.mediaItemCount == 0) {
            stopSelf()
        }
    }

    override fun onDestroy() {
        saveNow(enqueuePrefetch = true, targetScope = persistScope)
        abandonAudioFocus()
        castPlayer?.run {
            setSessionAvailabilityListener(null)
            release()
        }
        // Both players are released by hand rather than through session.player, which is
        // only ever one of them.
        localPlayer?.release()
        session?.release()
        castPlayer = null
        localPlayer = null
        session = null
        scope.cancel()
        super.onDestroy()
    }
}

internal fun levelingSamplesForKey(key: String?, items: Iterable<MediaItem>): List<LevelingSample> {
    if (key == null) return emptyList()
    return items.mapNotNull { item ->
        val extras = item.mediaMetadata.extras
        if (extras?.getString(Keys.LEVELING_KEY) != key) return@mapNotNull null
        val url = item.localConfiguration?.uri?.toString() ?: return@mapNotNull null
        LevelingSample(
            url = url,
            durationMs = extras.getLong(Keys.DURATION_MS),
        )
    }
}

internal fun playbackStateName(state: Int): String = when (state) {
    Player.STATE_IDLE -> "idle"
    Player.STATE_BUFFERING -> "buffering"
    Player.STATE_READY -> "ready"
    Player.STATE_ENDED -> "ended"
    else -> "unknown($state)"
}

/** Host and extension only: stream URLs can carry tokens, and the host + format is what diagnoses a bad source. */
internal fun playbackErrorFields(error: PlaybackException, host: String?, ext: String?): List<Pair<String, Any?>> = listOf(
    "code" to error.errorCodeName,
    "message" to error.message,
    "cause" to error.cause?.let { "${it.javaClass.simpleName}: ${it.message}" },
    "host" to host,
    "ext" to ext
)
