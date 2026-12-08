package dev.mike.couchtour

import android.content.Context
import android.net.Uri
import android.util.Log
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.CacheWriter
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlinx.coroutines.flow.first

/**
 * Unmetered-only background prefetch worker for the bounded resume audio cache (#964).
 *
 * Enqueued as unique work ([ExistingWorkPolicy.KEEP], name `audio-prefetch`) with
 * `NetworkType.UNMETERED` so repeated triggers never stack duplicate downloads and cellular
 * data is never used for prefetching.
 */
@OptIn(UnstableApi::class)
class AudioPrefetchWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    internal data class Overrides(
        val progressDao: () -> ProgressDao,
        val audioCache: () -> AudioCache,
        val resumeCache: () -> ResumeCache,
    )

    override suspend fun doWork(): Result {
        val overrides = testOverrides
        val progressDao = overrides?.progressDao?.invoke()
            ?: PhishInDb.get(applicationContext).progressDao()
        val audioCache = overrides?.audioCache?.invoke()
            ?: AudioCache.get(applicationContext)
        val resumeCache = overrides?.resumeCache?.invoke()
            ?: CouchTourApp.resumeCache(applicationContext)

        val inProgress = runCatching { progressDao.inProgress().first() }.getOrDefault(emptyList())
        val topRows = AudioCache.topInProgressRows(inProgress)
        val audioQuality = PlaybackSettings.audioQuality.value
        val skipFiller = PlaybackSettings.skipFiller.value

        // If a sync pull brought in an in-progress show this device hasn't opened yet,
        // fetch its track metadata into ResumeCache so we know the current + next URLs.
        for (row in topRows) {
            ensureMetadataCached(row, resumeCache, skipFiller)
        }

        val metadata = buildMap {
            for (row in topRows) {
                AudioCache.tracksFromResumeCache(row.queueKey, resumeCache, skipFiller)?.let {
                    put(row.queueKey, it)
                }
            }
        }

        audioCache.evict(inProgress, metadata, audioQuality)

        val desired = AudioCache.desiredEntries(inProgress, metadata, audioQuality)
        val dataSource = audioCache.dataSourceFactory(
            applicationContext,
            DefaultHttpDataSource.Factory(),
        ).createDataSource()

        for (entry in desired) {
            for ((trackIndex, url) in entry.urlsWithIndices()) {
                if (isStopped) break
                if (audioCache.isFullyCached(url)) continue
                runCatching {
                    CacheWriter(dataSource, DataSpec(Uri.parse(url)), null, null).cache()
                    audioCache.recordCached(url, entry.queueKey, trackIndex)
                }.onFailure { e ->
                    Log.w(TAG, "Prefetch failed for ${entry.queueKey}#$trackIndex: ${e.message}")
                }
            }
        }

        audioCache.evict(inProgress, metadata, audioQuality)
        return Result.success()
    }

    private suspend fun ensureMetadataCached(
        row: Progress,
        resumeCache: ResumeCache,
        skipFiller: Boolean,
    ) {
        if (AudioCache.tracksFromResumeCache(row.queueKey, resumeCache, skipFiller) != null) return
        val ref = parseQueueKey(row.queueKey) ?: return
        runCatching {
            when (ref.kind) {
                QueueKind.SHOW -> resumeCache.putShow(row.queueKey, PhishInApi.show(ref.id))
                QueueKind.PLAYLIST -> resumeCache.putPlaylist(row.queueKey, PhishInApi.playlist(ref.id))
                QueueKind.RECORDING -> {
                    val rec = parseRecordingId(ref.id) ?: return
                    val artist = RelistenCatalogSource.artists().firstOrNull { it.id == rec.artistSlug }
                        ?: ArtistRef(Backend.RELISTEN, rec.artistSlug, row.artist)
                    val rawShow = RelistenApi.show(artist.id, rec.date)
                    resumeCache.putRecording(
                        row.queueKey,
                        ResumeCache.CachedRelistenShow(
                            show = rawShow,
                            artistId = artist.id,
                            artistName = artist.name,
                            hasSets = artist.hasSets,
                            hasMultipleSources = artist.hasMultipleSources,
                        ),
                    )
                }
                QueueKind.LOCAL_PLAYLIST, QueueKind.ARCHIVE, QueueKind.M3U, QueueKind.YOUTUBE -> Unit
            }
        }.onFailure { e ->
            Log.w(TAG, "Metadata fetch for prefetch skipped (${row.queueKey}): ${e.message}")
        }
    }

    companion object {
        const val WORK_NAME = "audio-prefetch"
        private const val TAG = "AudioPrefetchWorker"

        @Volatile
        internal var testOverrides: Overrides? = null

        fun enqueue(context: Context) {
            try {
                val request = OneTimeWorkRequestBuilder<AudioPrefetchWorker>()
                    .setConstraints(
                        Constraints.Builder()
                            .setRequiredNetworkType(NetworkType.UNMETERED)
                            .build()
                    )
                    .build()
                WorkManager.getInstance(context.applicationContext)
                    .enqueueUniqueWork(WORK_NAME, ExistingWorkPolicy.KEEP, request)
            } catch (e: Exception) {
                // WorkManager may be uninitialized in Robolectric tests that don't test WorkManager.
                Log.w(TAG, "Could not enqueue audio prefetch", e)
            }
        }
    }
}
