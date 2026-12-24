package dev.mike.couchtour

import android.net.Uri
import androidx.core.net.toUri
import android.os.Bundle
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.MimeTypes

/**
 * Queue-level labelling, identical for every item in one show or playlist.
 *
 * A null [key] means the queue is ephemeral and its position is not recorded — the saver
 * skips any item without one. Used by shuffle, whose order can't be reconstructed.
 *
 * [artist] feeds the MediaSession the official Last.fm app scrobbles from (D50). Every
 * existing queue is phish.in's, so it defaults to "Phish" rather than making every call site
 * repeat it; [recordingTrackItems] is the one place that passes the real artist name in —
 * left at the default, every Dead show would scrobble as Phish.
 */
import kotlinx.serialization.Serializable

internal data class QueueInfo(
    val key: String?,
    val title: String,
    val subtitle: String,
    val art: String?,
    val artist: String = "Phish",
    val artistId: String = "phish",
    val venueName: String? = null,
    val venueLocation: String? = null,
)

/** "1997-11-17 · McNichols Arena", falling back to the queue when a track lacks a show. */
internal fun albumFor(showDate: String?, venueName: String?, info: QueueInfo): String {
    val fromTrack = listOfNotNull(showDate, venueName).joinToString(" · ")
    return fromTrack.ifBlank { "${info.title} · ${info.subtitle}" }
}

/**
 * The playable [MediaItem]s for a whole show, in set order. Shared by [PlayerViewModel.playShow]
 * and the Android Auto browse tree ([PlaybackService]'s "show:" node) so a show queued from
 * either place is built exactly the same way.
 */
internal fun showTrackItems(show: Show): List<MediaItem> {
    val subtitle = listOfNotNull(show.venueName, show.location).joinToString(" · ")
    val art = show.albumCoverUrl ?: show.coverArtUrls?.medium
    val info = QueueInfo(
        showQueueKey(show.date),
        show.date,
        subtitle,
        art,
        artist = "Phish",
        artistId = "phish",
        venueName = show.venueName,
        venueLocation = show.location,
    )
    val hasSbd = show.tags.any { it.name.contains("sbd", ignoreCase = true) }
    val tapeLineage = if (hasSbd) "SBD · Soundboard" else "AUD · Audience recording"
    return show.tracks.filter { it.playable }.map { mediaItem(it, info, tapeLineage = tapeLineage) }
}

/** Tags a queue so the progress saver keeps the resume target until playback passes it. */
internal fun List<MediaItem>.markedAsResume(index: Int, positionMs: Long): List<MediaItem> = map { item ->
    val extras = Bundle(item.mediaMetadata.extras ?: Bundle()).apply {
        putBoolean(Keys.IS_RESUME, true)
        putInt(Keys.START_INDEX, index)
        putLong(Keys.START_POSITION_MS, positionMs)
    }
    item.buildUpon().setMediaMetadata(item.mediaMetadata.buildUpon().setExtras(extras).build()).build()
}

/** Same as [showTrackItems], for a playlist — shared by [PlayerViewModel.playPlaylist] and Auto. */
internal fun playlistTrackItems(playlist: Playlist): List<MediaItem> {
    val entries = playlist.entries.filter { it.track.playable }
    val subtitle = listOfNotNull(
        playlist.username?.let { "by $it" },
        "${entries.size} tracks",
    ).joinToString(" · ")
    val info = QueueInfo(
        playlistQueueKey(playlist.slug),
        playlist.name,
        subtitle,
        entries.firstOrNull()?.track?.showAlbumCoverUrl,
        artist = "Phish",
        artistId = "phish",
    )
    return entries.map { mediaItem(it.track, info, it) }
}

internal fun mediaItem(
    track: Track,
    info: QueueInfo,
    entry: PlaylistEntry? = null,
    showRating: Double = 0.0,
    tapeLineage: String? = null
): MediaItem {
    // Per-track, not shared: waveform and cover differ for every track in a playlist.
    val art = track.showAlbumCoverUrl ?: info.art
    // Playlist entries can be excerpts; without this they'd play the full track. Playlists
    // are a phish.in account feature (D30), so this stays here rather than in the shared core.
    val clipping = if (entry != null && (entry.startsAtSecond != null || entry.endsAtSecond != null)) {
        MediaItem.ClippingConfiguration.Builder()
            .setStartPositionMs((entry.startsAtSecond ?: 0) * 1000L)
            .apply { entry.endsAtSecond?.let { setEndPositionMs(it * 1000L) } }
            .build()
    } else null

    return coreMediaItem(
        id = track.id.toString(),
        title = track.title,
        url = track.mp3Url.orEmpty(),
        art = art,
        waveformUrl = track.waveformImageUrl,
        showDate = track.showDate,
        venueName = track.venueName,
        info = info,
        clipping = clipping,
        backend = Backend.PHISHIN.id,
        likedByUser = track.likedByUser,
        likesCount = track.likesCount,
        showRating = showRating,
        tapeLineage = tapeLineage,
        setName = track.setName,
        trackPosition = track.position,
        durationMs = track.duration,
        // A playlist queue spans shows, so the per-track date — not info.key — is what the
        // leveling cache is keyed on. Nested show tracks have a null showDate (Api.kt), but
        // a show queue's key already *is* show:<date>, so the fallback below agrees.
        levelingKey = (track.showDate ?: info.title.takeIf { it.matches(Regex("\\d{4}-\\d{2}-\\d{2}")) })
            ?.let { showQueueKey(it) },
        trackSlug = track.slug,
        isJamChart = track.tags.any { it.name.contains("jam", ignoreCase = true) },
        jamChartNotes = track.tags.firstOrNull { it.name.contains("jam", ignoreCase = true) }?.notes,
    )
}

/** The Relisten counterpart of [mediaItem] — same shape, a [PlayableTrack] instead of a phish.in [Track]. */
internal fun recordingMediaItem(
    track: PlayableTrack,
    info: QueueInfo,
    showRating: Double = 0.0,
    tapeLineage: String? = null
): MediaItem = coreMediaItem(
    id = track.id,
    title = track.title,
    url = track.url,
    art = track.artUrl ?: info.art,
    waveformUrl = track.waveformUrl,
    showDate = track.showDate,
    venueName = track.venueName,
    info = info,
    artist = info.artist,
    artistId = info.artistId,
    backend = Backend.RELISTEN.id,
    flacUrl = track.flacUrl,
    showRating = showRating,
    tapeLineage = tapeLineage,
    setName = track.setName,
    trackPosition = track.position,
    durationMs = track.durationMs,
    levelingKey = track.levelingKey,
    trackSlug = track.slug,
    isJamChart = track.tags.any { it.name.contains("jam", ignoreCase = true) },
    jamChartNotes = track.tags.firstOrNull { it.name.contains("jam", ignoreCase = true) }?.notes,
)

/**
 * The one place both [mediaItem] and [recordingMediaItem] build the actual [MediaItem], so a
 * phish.in show and a Relisten tape produce byte-identical queues for the same inputs — the
 * property [PlaybackService]'s browse tree relies on (D73).
 */
private fun coreMediaItem(
    id: String,
    title: String,
    url: String,
    art: String?,
    waveformUrl: String?,
    showDate: String?,
    venueName: String?,
    info: QueueInfo,
    clipping: MediaItem.ClippingConfiguration? = null,
    // Every existing caller shares one artist across the whole queue (info.artist) — true
    // for a show, a phish.in playlist, or a Relisten tape. A local playlist (#12) can mix
    // backends within one queue, so it's the only caller that ever passes something else.
    artist: String = info.artist,
    artistId: String = info.artistId,
    backend: String? = null,
    likedByUser: Boolean = false,
    likesCount: Int = 0,
    flacUrl: String? = null,
    showRating: Double = 0.0,
    tapeLineage: String? = null,
    setName: String = "",
    trackPosition: Int = 0,
    /** Track length — the leveling measurer's byte-rate estimate when the server won't say. */
    durationMs: Long = 0,
    /** The source-level loudness-cache key (#267); null = don't level this track. */
    levelingKey: String? = null,
    trackSlug: String? = null,
    isJamChart: Boolean = false,
    jamChartNotes: String? = null,
): MediaItem {
    val resolvedDate = showDate ?: info.title.takeIf { it.matches(Regex("\\d{4}-\\d{2}-\\d{2}")) }
    val resolvedVenue = venueName ?: info.venueName ?: info.subtitle

    val audio = resolveAudioSource(url, flacUrl)
    val extras = mediaItemExtras(
        info = info,
        id = id,
        waveformUrl = waveformUrl,
        backend = backend,
        likedByUser = likedByUser,
        likesCount = likesCount,
        mp3Url = url,
        flacUrl = flacUrl,
        usesFlac = audio.usesFlac,
        showDate = resolvedDate,
        venueName = resolvedVenue,
        venueLocation = info.venueLocation,
        artist = artist,
        artistId = artistId,
        showRating = showRating,
        tapeLineage = tapeLineage,
        setName = setName,
        trackPosition = trackPosition,
        durationMs = durationMs,
        levelingKey = levelingKey,
        trackSlug = trackSlug,
        isJamChart = isJamChart,
        jamChartNotes = jamChartNotes,
    )
    val meta = mediaMetadata(title, artist, art, showDate, venueName, info, extras)

    return MediaItem.Builder()
        .setMediaId(id)
        .setUri(audio.playbackUri)
        // ExoPlayer sniffs the container and never needs this. Cast does: a queue item
        // with no content type is rejected outright by the media item converter, so
        // casting would throw on the first track without it.
        .setMimeType(audio.mimeType)
        .setMediaMetadata(meta)
        .apply { clipping?.let { setClippingConfiguration(it) } }
        .build()
}

/**
 * FLAC vs MP3 is a preference (#141), not a capability — a track carrying a flac_url can
 * play either, so the choice is read here at queue-build time, like skipFiller.
 *
 * Under COMPRESSED the FLAC source is skipped entirely. A track with an flac_url but no
 * mp3_url still plays FLAC — a preference must never make a tape unplayable.
 */
private fun resolveAudioSource(mp3Url: String, flacUrl: String?): AudioSource {
    val usesFlac = !flacUrl.isNullOrBlank() &&
        (PlaybackSettings.audioQuality.value == AudioQuality.LOSSLESS || mp3Url.isBlank())
    val playbackUri = (if (usesFlac) flacUrl!! else mp3Url).requireHttps()
    val mimeType = if (usesFlac) MimeTypes.AUDIO_FLAC else MimeTypes.AUDIO_MPEG
    return AudioSource(playbackUri, mimeType, usesFlac)
}

/** The URI + MIME type actually handed to the player for one track. */
private data class AudioSource(
    val playbackUri: String,
    val mimeType: String,
    /** True when the lossless source won; also gates [Keys.FLAC_URL] in the extras. */
    val usesFlac: Boolean,
)

/**
 * The per-track extras bundle every downstream reader (queue saver, Cast hand-back, the
 * Now Playing card, scrobblers) unpacks. Under COMPRESSED, Keys.FLAC_URL is dropped from
 * here too, not just the URI: Cast's hand-back (CastItemConverter.toMediaItem) and the Now
 * Playing quality badge both read that key, so leaving it behind would quietly restore
 * lossless audio the moment playback returned from the TV.
 */
private fun mediaItemExtras(
    info: QueueInfo,
    id: String,
    waveformUrl: String?,
    backend: String?,
    likedByUser: Boolean,
    likesCount: Int,
    mp3Url: String,
    flacUrl: String?,
    usesFlac: Boolean,
    showDate: String?,
    venueName: String?,
    venueLocation: String? = null,
    artist: String,
    artistId: String,
    showRating: Double,
    tapeLineage: String?,
    setName: String,
    trackPosition: Int,
    durationMs: Long = 0,
    levelingKey: String? = null,
    trackSlug: String? = null,
    isJamChart: Boolean = false,
    jamChartNotes: String? = null,
): Bundle = Bundle().apply {
    info.key?.let { putString(Keys.QUEUE_KEY, it) }
    putString(Keys.QUEUE_TITLE, info.title)
    putString(Keys.QUEUE_SUBTITLE, info.subtitle)
    putString(Keys.QUEUE_ART, info.art?.requireHttps())
    putString(Keys.WAVEFORM, waveformUrl?.requireHttps())
    putString(Keys.TRACK_ID, id)
    backend?.let { putString(Keys.BACKEND, it) }
    putBoolean(Keys.LIKED, likedByUser)
    putInt(Keys.LIKES_COUNT, likesCount)
    if (usesFlac) flacUrl?.let { putString(Keys.FLAC_URL, it) }
    if (mp3Url.isNotBlank()) putString(Keys.MP3_URL, mp3Url)
    showDate?.let { putString(Keys.SHOW_DATE, it) }
    venueName?.let { putString(Keys.VENUE_NAME, it) }
    venueLocation?.let { putString(Keys.VENUE_LOCATION, it) }
    putString(Keys.ARTIST_NAME, artist)
    putString(Keys.ARTIST_ID, artistId)
    if (showRating > 0.0) putDouble(Keys.SHOW_RATING, showRating)
    tapeLineage?.let { putString(Keys.TAPE_LINEAGE, it) }
    if (setName.isNotBlank()) putString(Keys.SET_NAME, setName)
    if (trackPosition > 0) putInt(Keys.TRACK_POSITION, trackPosition)
    levelingKey?.let { putString(Keys.LEVELING_KEY, it) }
    if (durationMs > 0) putLong(Keys.DURATION_MS, durationMs)
    putBoolean(Keys.IS_JAM_CHART, isJamChart)
    trackSlug?.let { putString(Keys.TRACK_SLUG, it) }
    jamChartNotes?.let { putString(Keys.JAM_CHART_NOTES, it) }
}

/** The [MediaMetadata] shown in system UI (notifications, Android Auto, scrobblers). */
private fun mediaMetadata(
    title: String,
    artist: String,
    art: String?,
    showDate: String?,
    venueName: String?,
    info: QueueInfo,
    extras: Bundle,
): MediaMetadata = MediaMetadata.Builder()
    .setTitle(title)
    .setArtist(artist)
    // The album is the show the track was played at, not the queue it arrived in.
    // External scrobblers (the Last.fm app reads our MediaSession directly) take
    // this field verbatim, and "some playlist · by someone · 99 tracks" is not an
    // album. Every track carries its own show, including inside a playlist.
    .setAlbumTitle(albumFor(showDate, venueName, info))
    // Queue identity lives here instead, so the mini player still shows the
    // playlist you started from rather than the underlying show.
    .setSubtitle("${info.title} · ${info.subtitle}")
    .setArtworkUri(art?.let { it.requireHttps().toUri() })
    .setIsBrowsable(false)
    .setIsPlayable(true)
    .setExtras(extras)
    .build()

/**
 * The Relisten counterpart of [showTrackItems] — builds the playable items for a chosen
 * tape.
 *
 * A show with no chosen recording — [ShowDetail.queueKey] is then null — still builds a
 * (unresumable) queue rather than an empty one: better to let it play than to silently
 * refuse, the same tradeoff D42 makes for shuffle.
 */
internal fun recordingTrackItems(detail: ShowDetail): List<MediaItem> {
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
    val rating = detail.recording?.rating?.takeIf { it > 0.0 } ?: detail.summary.rating
    val tapeLineage = detail.recording?.let { rec ->
        val sbdAud = if (rec.isSoundboard) "SBD" else "AUD"
        val infoPart = rec.taper?.takeIf { it.isNotBlank() }?.let { "taper: $it" }
            ?: rec.lineage?.takeIf { it.isNotBlank() }
        listOfNotNull(sbdAud, infoPart).joinToString(" · ").ifBlank { rec.label }
    }
    return detail.tracks.map { recordingMediaItem(it, info, rating, tapeLineage) }
}

/**
 * One [LocalPlaylistTrackEntity] resolved back into something playable — built by
 * [PlayerViewModel]'s refetch (#12, D161), which is the only place that knows how to turn a
 * stored reference back into a URL for either backend.
 */
@Serializable
internal data class ResolvedLocalTrack(
    val id: String,
    val title: String,
    val url: String,
    val waveformUrl: String?,
    val showDate: String?,
    val venueName: String?,
    val artUrl: String?,
    /** Per-track, unlike every other queue — see [coreMediaItem]'s `artist` param. */
    val artistName: String,
    val backend: String = Backend.PHISHIN.id,
    val artistId: String = if (backend == Backend.PHISHIN.id) "phish" else "",
    val likedByUser: Boolean = false,
    val likesCount: Int = 0,
    val flacUrl: String? = null,
    val slug: String? = null,
    val isJamChart: Boolean = false,
    val jamChartNotes: String? = null,
)

/**
 * The playable [MediaItem]s for a local playlist (#12) — the one caller that can interleave
 * both backends in a single queue, so unlike [showTrackItems]/[playlistTrackItems]/
 * [recordingTrackItems] it passes a per-track artist through to [coreMediaItem] rather than
 * relying on [QueueInfo.artist].
 */
internal fun localPlaylistTrackItems(playlistId: String, name: String, resolved: List<ResolvedLocalTrack>): List<MediaItem> {
    val info = QueueInfo(
        localPlaylistQueueKey(playlistId),
        name,
        "${resolved.size} ${plural(resolved.size, "track")}",
        resolved.firstOrNull()?.artUrl,
    )
    return resolved.map {
        coreMediaItem(
            id = it.id,
            title = it.title,
            url = it.url,
            art = it.artUrl ?: info.art,
            waveformUrl = it.waveformUrl,
            showDate = it.showDate,
            venueName = it.venueName,
            info = info,
            artist = it.artistName,
            artistId = it.artistId,
            backend = it.backend,
            likedByUser = it.likedByUser,
            likesCount = it.likesCount,
            flacUrl = it.flacUrl,
            // Only phish.in rows can form a leveling key here: a resolved Relisten row
            // carries no recording identity (ResolvedLocalTrack), and keying its tape
            // under show:<date> would leak the measurement into phish.in shows of the
            // same night. Un-leveled beats mis-leveled.
            levelingKey = if (it.backend == Backend.PHISHIN.id) it.showDate?.let(::showQueueKey) else null,
            trackSlug = it.slug,
            isJamChart = it.isJamChart,
            jamChartNotes = it.jamChartNotes,
        )
    }
}

/**
 * An archive.org item or M3U playlist as a queue (#881). The source's title stands in for the
 * artist, as it does for macOS, since neither source says who played. Track URLs go through
 * [coreMediaItem]'s requireHttps like every other queue.
 */
internal fun externalTrackItems(queueKey: String, title: String, subtitle: String, tracks: List<PlayableTrack>): List<MediaItem> {
    val info = QueueInfo(queueKey, title, subtitle, art = null, artist = title, artistId = "")
    return tracks.map {
        // Compilations put song, artist, date and venue in one title (#966). The title itself stays
        // whole because resume matches on it (externalResumeIndex); screens shorten it with
        // displayTrackTitle.
        val parts = parseTitleParts(it.title)
        coreMediaItem(
            id = it.id,
            title = it.title,
            url = it.url,
            art = null,
            waveformUrl = it.waveformUrl,
            // The gig date goes last in the venue line and never in showDate: a show date, or an
            // album that starts with one, links to the phish.in show of that day.
            showDate = null,
            venueName = parts?.let { p -> "${p.venue.ifEmpty { title }} · ${p.date}" },
            info = info,
            flacUrl = it.flacUrl,
            setName = it.setName,
            trackPosition = it.position + 1,
            durationMs = it.durationMs,
            levelingKey = it.id,
            // Per-track performer when the source names one (#1081), else the item title.
            artist = it.artist ?: parts?.artist ?: info.artist,
        )
    }
}

internal fun String.requireHttps(): String {
    if (this.isBlank()) return this
    if (this.startsWith("https://", ignoreCase = true)) return this
    return "https://invalid"
}

// ------------------------------------------------------------------ YouTube (#234)

/**
 * How a YouTube video is currently playing: audio-only (background playback, screen can
 * go away) or with the muxed video+audio stream. The audio/video toggle (#234, the
 * Android counterpart of macOS's dropped #16 toggle — macOS plays YouTube through the
 * policy-restricted IFrame embed (D256), but Android resolves direct streams per D253,
 * so both modes are genuinely available here) swaps between the two with
 * [Player.replaceMediaItem], which keeps the queue and the playback position.
 */
public enum class YouTubePlaybackMode(val id: String) {
    AUDIO("audio"),
    VIDEO("video");

    companion object {
        fun fromId(id: String?): YouTubePlaybackMode? = entries.firstOrNull { it.id == id }
    }
}

private fun YouTubePlaybackMode.streamUrl(video: YouTubeVideo): String =
    (if (this == YouTubePlaybackMode.AUDIO) video.audioStreamUrl else video.videoStreamUrl).orEmpty()

private fun YouTubePlaybackMode.mimeType(): String =
    // ExoPlayer sniffs the real container and never reads this; it exists for the Cast
    // media-item converter (see [coreMediaItem]). YouTube's default direct formats are
    // MP4-family (m4a audio, mp4 muxed video), which is the honest default here.
    if (this == YouTubePlaybackMode.AUDIO) MimeTypes.AUDIO_MP4 else MimeTypes.VIDEO_MP4

/**
 * The playable [MediaItem] for one resolved YouTube video (#234) — a single-item queue,
 * unlike every other builder here. Queue key is [youtubeProgressKey], so the video's
 * position lands in the same `progress` table as shows and tapes and resumes like them;
 * both stream URLs travel in the extras so the mode toggle can rebuild the item without
 * re-resolving.
 */
internal fun youtubeMediaItem(
    video: YouTubeVideo,
    mode: YouTubePlaybackMode,
    artistName: String = "Phish",
    artistId: String = "phish",
): MediaItem {
    val audioUrl = video.audioStreamUrl.orEmpty().requireHttps()
    val videoUrl = video.videoStreamUrl.orEmpty().requireHttps()
    val url = mode.streamUrl(video).orEmpty().requireHttps()
    check(url.isNotBlank()) { "YouTube item for ${video.id} built in $mode mode with no stream URL" }

    val info = QueueInfo(
        key = youtubeProgressKey(video.id),
        title = artistName,
        subtitle = "YouTube",
        art = video.thumbnailUrl,
        artist = artistName,
        artistId = artistId,
    )
    val extras = mediaItemExtras(
        info = info,
        id = video.id,
        waveformUrl = null,
        backend = Backend.YOUTUBE.id,
        likedByUser = false,
        likesCount = 0,
        // Neither MP3_URL nor FLAC_URL apply to YouTube streams; the mode badge reads
        // YOUTUBE_MODE instead (PlayerViewModel.refresh), not the FLAC key.
        mp3Url = "",
        flacUrl = null,
        usesFlac = false,
        showDate = null,
        venueName = null,
        artist = artistName,
        artistId = artistId,
        showRating = 0.0,
        tapeLineage = null,
        setName = "",
        trackPosition = 0,
        durationMs = video.durationMs ?: 0L,
        levelingKey = null,
    ).apply {
        putString(Keys.YOUTUBE_AUDIO_URL, audioUrl)
        putString(Keys.YOUTUBE_VIDEO_URL, videoUrl)
        putString(Keys.YOUTUBE_MODE, mode.id)
    }
    val meta = mediaMetadata(
        title = video.title,
        artist = artistName,
        art = video.thumbnailUrl,
        showDate = null,
        venueName = null,
        info = info,
        extras = extras,
    )

    return MediaItem.Builder()
        .setMediaId(video.id)
        .setUri(url)
        .setMimeType(mode.mimeType())
        .setMediaMetadata(meta)
        .build()
}

/**
 * Rebuilds an in-flight YouTube [MediaItem] for another [YouTubePlaybackMode] — the
 * toggle's payload. Identity (mediaId, queue key, metadata, artwork) is preserved so
 * [Player.replaceMediaItem] can swap it in without dropping the queue or restarting
 * playback; only the URI and mime type change. Returns null for anything that isn't a
 * YouTube item (no stream URLs in the extras), so a stray call is a no-op, not a crash.
 */
internal fun youtubeItemForMode(item: MediaItem, mode: YouTubePlaybackMode): MediaItem? {
    val extras = item.mediaMetadata.extras ?: return null
    val audioUrl = extras.getString(Keys.YOUTUBE_AUDIO_URL) ?: return null
    val videoUrl = extras.getString(Keys.YOUTUBE_VIDEO_URL) ?: return null
    val url = (if (mode == YouTubePlaybackMode.AUDIO) audioUrl else videoUrl)
        ?.takeIf { it.isNotBlank() } ?: return null
    val nextExtras = Bundle(extras).apply { putString(Keys.YOUTUBE_MODE, mode.id) }
    val meta = item.mediaMetadata.buildUpon().setExtras(nextExtras).build()
    return item.buildUpon()
        .setUri(url.requireHttps())
        .setMimeType(mode.mimeType())
        .setMediaMetadata(meta)
        .build()
}

/**
 * Unresolved stub [MediaItem] for a `ytlist:` playlist entry (#1107). Carries no stream URI
 * yet so stream URLs don't expire before playback; [resolveYouTubePlaylistItem] swaps in the
 * real stream URLs one ahead via [Player.replaceMediaItem].
 */
internal fun youtubePlaylistStubItem(
    entry: YouTubePlaylistEntry,
    playlistId: String,
    playlistTitle: String,
    position: Int,
): MediaItem {
    val info = QueueInfo(
        key = ytlistQueueKey(playlistId),
        title = playlistTitle.ifBlank { "YouTube playlist" },
        subtitle = "YouTube",
        art = entry.thumbnailUrl,
        artist = playlistTitle.ifBlank { "YouTube" },
        artistId = "",
    )
    val extras = mediaItemExtras(
        info = info,
        id = entry.id,
        waveformUrl = null,
        backend = Backend.YOUTUBE.id,
        likedByUser = false,
        likesCount = 0,
        mp3Url = "",
        flacUrl = null,
        usesFlac = false,
        showDate = null,
        venueName = null,
        artist = info.artist,
        artistId = "",
        showRating = 0.0,
        tapeLineage = null,
        setName = "",
        trackPosition = position,
        durationMs = entry.durationMs,
        levelingKey = null,
    )
    val meta = mediaMetadata(
        title = entry.title.ifBlank { entry.id },
        artist = info.artist,
        art = entry.thumbnailUrl,
        showDate = null,
        venueName = null,
        info = info,
        extras = extras,
    )
    return MediaItem.Builder()
        .setMediaId(entry.id)
        .setMediaMetadata(meta)
        .build()
}

/** Fills a [youtubePlaylistStubItem] with resolved audio/video stream URLs for [mode]. */
internal fun resolveYouTubePlaylistItem(
    stub: MediaItem,
    resolved: ResolvedStreams,
    mode: YouTubePlaybackMode = YouTubePlaybackMode.AUDIO,
): MediaItem {
    val audioUrl = resolved.audioStreamUrl.requireHttps()
    val videoUrl = resolved.videoStreamUrl.requireHttps()
    val url = (if (mode == YouTubePlaybackMode.AUDIO) audioUrl else videoUrl).requireHttps()
    val oldExtras = stub.mediaMetadata.extras ?: Bundle()
    val nextExtras = Bundle(oldExtras).apply {
        putString(Keys.YOUTUBE_AUDIO_URL, audioUrl)
        putString(Keys.YOUTUBE_VIDEO_URL, videoUrl)
        putString(Keys.YOUTUBE_MODE, mode.id)
        if (resolved.durationMs > 0) {
            putLong(Keys.DURATION_MS, resolved.durationMs)
        }
        val existingArt = getString(Keys.QUEUE_ART)
        if (existingArt.isNullOrBlank() && !resolved.thumbnailUrl.isNullOrBlank()) {
            putString(Keys.QUEUE_ART, resolved.thumbnailUrl.requireHttps())
        }
    }
    val metaBuilder = stub.mediaMetadata.buildUpon().setExtras(nextExtras)
    val currentTitle = stub.mediaMetadata.title?.toString().orEmpty()
    if (currentTitle.isBlank() || currentTitle == stub.mediaId) {
        resolved.title?.takeIf { it.isNotBlank() }?.let { metaBuilder.setTitle(it) }
    }
    if (stub.mediaMetadata.artworkUri == null && !resolved.thumbnailUrl.isNullOrBlank()) {
        metaBuilder.setArtworkUri(android.net.Uri.parse(resolved.thumbnailUrl.requireHttps()))
    }
    return stub.buildUpon()
        .setUri(url)
        .setMimeType(mode.mimeType())
        .setMediaMetadata(metaBuilder.build())
        .build()
}

internal fun isUnresolvedYouTubePlaylistItem(item: MediaItem?): Boolean {
    if (item == null) return false
    val extras = item.mediaMetadata.extras ?: return false
    val key = extras.getString(Keys.QUEUE_KEY) ?: return false
    if (parseQueueKey(key)?.kind != QueueKind.YOUTUBE_PLAYLIST) return false
    return extras.getString(Keys.YOUTUBE_AUDIO_URL).isNullOrBlank()
}
