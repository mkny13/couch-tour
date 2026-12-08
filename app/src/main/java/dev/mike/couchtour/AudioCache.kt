package dev.mike.couchtour

import android.content.Context
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.DatabaseProvider
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.ContentMetadata
import androidx.media3.datasource.cache.NoOpCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File

/**
 * Bounded, invisible audio cache for resuming the 3 most recent in-progress shows (#964).
 *
 * Stores audio bytes in `context.cacheDir/audio` via Media3's [SimpleCache] with
 * [NoOpCacheEvictor] and enforces our own policy:
 * - Top 3 in-progress queues by `updatedAt` (supported kinds only)
 * - Current track + next track only, at the user's configured [AudioQuality]
 * - 14-day hard expiry from `cachedAtMs`, even if the show is still in progress
 * - ~1 GB byte ceiling as a hard backstop (sized for ~6 FLAC tracks)
 */
@OptIn(UnstableApi::class)
class AudioCache internal constructor(
    private val dir: File,
    private val databaseProvider: DatabaseProvider,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    data class TrackUrls(
        val mp3Url: String,
        val flacUrl: String? = null,
    )

    data class DesiredEntry(
        val queueKey: String,
        val currentTrackIndex: Int,
        val currentUrl: String?,
        val nextTrackIndex: Int,
        val nextUrl: String?,
    ) {
        fun urlsWithIndices(): List<Pair<Int, String>> = buildList {
            currentUrl?.let { add(currentTrackIndex to it) }
            nextUrl?.let { add(nextTrackIndex to it) }
        }
    }

    @Serializable
    internal data class IndexEntry(
        val cacheKey: String,
        val queueKey: String,
        val trackIndex: Int,
        val cachedAtMs: Long,
    )

    @Serializable
    internal data class Index(
        val entries: List<IndexEntry> = emptyList(),
    )

    private val lock = Any()
    private val json = Json { ignoreUnknownKeys = true }
    private val indexFile: File get() = File(dir, INDEX_FILE)

    internal val simpleCache: SimpleCache = run {
        dir.mkdirs()
        SimpleCache(dir, NoOpCacheEvictor(), databaseProvider)
    }

    fun dataSourceFactory(
        context: Context,
        upstreamFactory: DataSource.Factory = DefaultDataSource.Factory(context),
    ): CacheDataSource.Factory =
        CacheDataSource.Factory()
            .setCache(simpleCache)
            .setUpstreamDataSourceFactory(upstreamFactory)
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)

    fun isFullyCached(url: String): Boolean {
        val contentLength = ContentMetadata.getContentLength(simpleCache.getContentMetadata(url))
        return contentLength != C.LENGTH_UNSET.toLong() &&
            contentLength > 0 &&
            simpleCache.isCached(url, 0, contentLength)
    }

    fun isCached(url: String): Boolean {
        val length = ContentMetadata.getContentLength(simpleCache.getContentMetadata(url))
        return if (length != C.LENGTH_UNSET.toLong() && length > 0) {
            simpleCache.isCached(url, 0, length)
        } else {
            simpleCache.getCachedBytes(url, 0, Long.MAX_VALUE) > 0
        }
    }

    fun recordCached(
        cacheKey: String,
        queueKey: String,
        trackIndex: Int,
        cachedAtMs: Long = clock(),
    ) {
        synchronized(lock) {
            val current = readIndexLocked().entries.filterNot { it.cacheKey == cacheKey }
            val updated = current + IndexEntry(
                cacheKey = cacheKey,
                queueKey = queueKey,
                trackIndex = trackIndex,
                cachedAtMs = cachedAtMs,
            )
            writeIndexLocked(Index(updated))
        }
    }

    /**
     * Evicts keys that are:
     * 1. Older than 14 days from `cachedAtMs` (even when still in progress),
     * 2. No longer in the top 3 in-progress shows or whose show finished/dismissed/deleted,
     * 3. No longer the current or next track of their show, or
     * 4. Over the ~1 GB hard byte ceiling (oldest entries removed first).
     */
    fun evict(
        progressRows: List<Progress>,
        metadata: Map<String, List<TrackUrls>>,
        audioQuality: AudioQuality = PlaybackSettings.audioQuality.value,
        nowMs: Long = clock(),
    ) {
        val desired = desiredEntries(progressRows, metadata, audioQuality, nowMs)
        val desiredByKey = buildMap {
            for (entry in desired) {
                for ((idx, url) in entry.urlsWithIndices()) {
                    put(url, entry.queueKey to idx)
                }
            }
        }
        val top3QueueKeys = topInProgressRows(progressRows).map { it.queueKey }.toSet()

        synchronized(lock) {
            val index = readIndexLocked()
            val indexByKey = index.entries.associateBy { it.cacheKey }
            val allKnownKeys = (simpleCache.keys + indexByKey.keys).toSet()
            val kept = mutableListOf<IndexEntry>()

            for (key in allKnownKeys) {
                val indexed = indexByKey[key]
                val expired = indexed != null && (nowMs - indexed.cachedAtMs) >= TTL_MS
                val desiredTarget = desiredByKey[key]
                // If a top-3 show's metadata wasn't available yet, preserve its non-expired
                // entries until metadata is loaded rather than thrashing already-cached bytes.
                val pendingMetadata = indexed != null &&
                    indexed.queueKey in top3QueueKeys &&
                    indexed.queueKey !in metadata

                if (expired || (desiredTarget == null && !pendingMetadata)) {
                    simpleCache.removeResource(key)
                } else if (indexed != null) {
                    val updatedEntry = if (desiredTarget != null) {
                        indexed.copy(queueKey = desiredTarget.first, trackIndex = desiredTarget.second)
                    } else {
                        indexed
                    }
                    kept.add(updatedEntry)
                } else if (desiredTarget != null) {
                    // Written during streaming playback before prefetch indexed it.
                    kept.add(
                        IndexEntry(
                            cacheKey = key,
                            queueKey = desiredTarget.first,
                            trackIndex = desiredTarget.second,
                            cachedAtMs = nowMs,
                        )
                    )
                }
            }

            // Hard byte-ceiling backstop (~1 GB): evict oldest entries first if exceeded.
            if (simpleCache.cacheSpace > MAX_CACHE_BYTES) {
                val sortedOldest = kept.sortedBy { it.cachedAtMs }.toMutableList()
                while (simpleCache.cacheSpace > MAX_CACHE_BYTES && sortedOldest.isNotEmpty()) {
                    val victim = sortedOldest.removeAt(0)
                    simpleCache.removeResource(victim.cacheKey)
                    kept.remove(victim)
                }
            }

            writeIndexLocked(Index(kept))
        }
    }

    fun release() {
        synchronized(lock) {
            runCatching { simpleCache.release() }
            runCatching { (databaseProvider as? StandaloneDatabaseProvider)?.close() }
        }
    }

    private fun readIndexLocked(): Index {
        if (!indexFile.exists()) return Index()
        return runCatching { json.decodeFromString<Index>(indexFile.readText(Charsets.UTF_8)) }
            .getOrDefault(Index())
    }

    private fun writeIndexLocked(index: Index) {
        dir.mkdirs()
        val tmp = File(dir, "$INDEX_FILE.tmp")
        val payload = json.encodeToString(index)
        tmp.writeText(payload, Charsets.UTF_8)
        if (!tmp.renameTo(indexFile)) {
            indexFile.writeText(payload, Charsets.UTF_8)
            tmp.delete()
        }
    }

    companion object {
        internal const val DIR_NAME = "audio"
        private const val INDEX_FILE = "index.json"
        internal const val MAX_QUEUES = 3
        internal const val TTL_MS = 14L * 24 * 60 * 60 * 1000L
        internal const val MAX_CACHE_BYTES = 1_000_000_000L

        private val SUPPORTED_KINDS = setOf(
            QueueKind.SHOW,
            QueueKind.PLAYLIST,
            QueueKind.RECORDING,
            QueueKind.LOCAL_PLAYLIST,
        )

        @Volatile
        private var instance: AudioCache? = null

        fun get(context: Context): AudioCache =
            instance ?: synchronized(this) {
                instance ?: AudioCache(
                    dir = File(context.applicationContext.cacheDir, DIR_NAME),
                    databaseProvider = StandaloneDatabaseProvider(context.applicationContext),
                ).also { instance = it }
            }

        internal fun isSupportedKey(queueKey: String): Boolean {
            val ref = parseQueueKey(queueKey) ?: return false
            return ref.kind in SUPPORTED_KINDS
        }

        internal fun topInProgressRows(progressRows: List<Progress>): List<Progress> =
            progressRows
                .asSequence()
                .filter { !it.finished && !it.dismissed && it.deletedAt == null }
                .filter { isSupportedKey(it.queueKey) }
                .sortedByDescending { it.updatedAt }
                .take(MAX_QUEUES)
                .toList()

        internal fun resolveTrackUrl(
            mp3Url: String,
            flacUrl: String?,
            audioQuality: AudioQuality,
        ): String? {
            val usesFlac = !flacUrl.isNullOrBlank() &&
                (audioQuality == AudioQuality.LOSSLESS || mp3Url.isBlank())
            val raw = if (usesFlac) flacUrl.orEmpty() else mp3Url
            return raw.takeIf { it.isNotBlank() }
        }

        /**
         * Pure selection function: returns the desired (queueKey, current track URL, next track URL)
         * entries for the top 3 in-progress queues by `updatedAt`, respecting [audioQuality].
         */
        fun desiredEntries(
            progressRows: List<Progress>,
            metadata: Map<String, List<TrackUrls>>,
            audioQuality: AudioQuality = PlaybackSettings.audioQuality.value,
            @Suppress("UNUSED_PARAMETER") nowMs: Long = System.currentTimeMillis(),
        ): List<DesiredEntry> =
            topInProgressRows(progressRows).mapNotNull { row ->
                val tracks = metadata[row.queueKey] ?: return@mapNotNull null
                val idx = row.trackIndex.coerceAtLeast(0)
                val current = tracks.getOrNull(idx)?.let { resolveTrackUrl(it.mp3Url, it.flacUrl, audioQuality) }
                val next = tracks.getOrNull(idx + 1)?.let { resolveTrackUrl(it.mp3Url, it.flacUrl, audioQuality) }
                DesiredEntry(
                    queueKey = row.queueKey,
                    currentTrackIndex = idx,
                    currentUrl = current,
                    nextTrackIndex = idx + 1,
                    nextUrl = next,
                )
            }

        internal fun tracksFromResumeCache(
            queueKey: String,
            resumeCache: ResumeCache,
            skipFiller: Boolean,
        ): List<TrackUrls>? {
            val ref = parseQueueKey(queueKey) ?: return null
            return when (ref.kind) {
                QueueKind.SHOW -> resumeCache.getShow(queueKey)?.let { show ->
                    val playable = show.tracks.filter { it.playable }
                    filterPlaybackTracks(playable, 0, skipFiller) { it.title }.items
                        .map { TrackUrls(it.mp3Url.orEmpty()) }
                }
                QueueKind.PLAYLIST -> resumeCache.getPlaylist(queueKey)?.let { playlist ->
                    val playable = playlist.entries.filter { it.track.playable }
                    filterPlaybackTracks(playable, 0, skipFiller) { it.track.title }.items
                        .map { TrackUrls(it.track.mp3Url.orEmpty()) }
                }
                QueueKind.RECORDING -> {
                    val rec = parseRecordingId(ref.id) ?: return null
                    resumeCache.getRecording(queueKey)?.let { cached ->
                        val artist = ArtistRef(
                            backend = Backend.RELISTEN,
                            id = cached.artistId,
                            name = cached.artistName,
                            hasSets = cached.hasSets,
                            hasMultipleSources = cached.hasMultipleSources,
                        )
                        val playable = cached.show.toShowDetail(artist, rec.sourceId).tracks
                        filterPlaybackTracks(playable, 0, skipFiller) { it.title }.items
                            .map { TrackUrls(it.url, it.flacUrl) }
                    }
                }
                QueueKind.LOCAL_PLAYLIST -> resumeCache.getLocalPlaylist(queueKey)?.let { cached ->
                    filterPlaybackTracks(cached.tracks, 0, skipFiller) { it.title }.items
                        .map { TrackUrls(it.url, it.flacUrl) }
                }
                QueueKind.ARCHIVE, QueueKind.M3U, QueueKind.YOUTUBE -> null
            }
        }
    }
}
