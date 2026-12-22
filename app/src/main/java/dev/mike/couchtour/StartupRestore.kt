package dev.mike.couchtour

import android.os.Process
import android.os.SystemClock
import androidx.media3.common.Player
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Restores Now Playing from local state (`progress` + [ResumeCache]) before any startup
 * network load runs, and completes [StartupGate] in `finally` so a failure never blocks
 * the rest of app startup.
 */
object StartupRestore {

    internal suspend fun restoreNowPlaying(
        progressDao: ProgressDao,
        resumeCache: ResumeCache,
        startupGate: StartupGate,
        player: Player,
        publishPlaceholder: (Progress) -> Unit,
        playCachedShow: (Show, Int, Long) -> Unit,
        playCachedPlaylist: (Playlist, Int, Long) -> Unit = { _, _, _ -> },
        playCachedRecording: (ShowDetail, Int, Long) -> Unit = { _, _, _ -> },
        playCachedLocalPlaylist: (String, ResumeCache.CachedLocalPlaylist, Int, Long) -> Unit = { _, _, _, _ -> },
        loadFromNetwork: suspend (Progress, QueueRef, Int, Long) -> Unit,
        uptimeMs: () -> Long = { SystemClock.uptimeMillis() },
        processStartMs: () -> Long = { Process.getStartUptimeMillis() },
    ) {
        try {
            if (player.mediaItemCount > 0) return

            val progress = withContext(Dispatchers.IO) {
                progressDao.mostRecentInProgress()
            } ?: return

            val ref = parseQueueKey(progress.queueKey) ?: return
            if (ref.kind == QueueKind.YOUTUBE || ref.kind == QueueKind.YOUTUBE_PLAYLIST) return

            val index = progress.trackIndex.coerceAtLeast(0)
            val positionMs = progress.positionMs.coerceAtLeast(0L)

            val cacheHit: (() -> Unit)? = withContext(Dispatchers.IO) {
                when (ref.kind) {
                    QueueKind.SHOW -> resumeCache.getShow(progress.queueKey)?.let { show ->
                        val startIndex = resumeStartIndex(
                            progress,
                            show.tracks.filter { it.playable }.map { it.title },
                        )
                        ({ playCachedShow(show, startIndex, positionMs) })
                    }
                    QueueKind.PLAYLIST -> resumeCache.getPlaylist(progress.queueKey)?.let { playlist ->
                        val startIndex = resumeStartIndex(
                            progress,
                            playlist.entries.filter { it.track.playable }.map { it.track.title },
                        )
                        ({ playCachedPlaylist(playlist, startIndex, positionMs) })
                    }
                    QueueKind.RECORDING -> resumeCache.getRecording(progress.queueKey)?.let { detail ->
                        val startIndex = resumeStartIndex(progress, detail.tracks.map { it.title })
                        ({ playCachedRecording(detail, startIndex, positionMs) })
                    }
                    QueueKind.LOCAL_PLAYLIST -> resumeCache.getLocalPlaylist(progress.queueKey)?.let { cached ->
                        val startIndex = resumeStartIndex(progress, cached.tracks.map { it.title })
                        ({ playCachedLocalPlaylist(ref.id, cached, startIndex, positionMs) })
                    }
                    QueueKind.ARCHIVE, QueueKind.M3U, QueueKind.YOUTUBE, QueueKind.YOUTUBE_PLAYLIST -> null
                }
            }

            if (cacheHit != null) {
                cacheHit.invoke()
                logReady(cacheHit = true, uptimeMs = uptimeMs, processStartMs = processStartMs)
                return
            }

            publishPlaceholder(progress)
            loadFromNetwork(progress, ref, index, positionMs)
            logReady(cacheHit = false, uptimeMs = uptimeMs, processStartMs = processStartMs)
        } finally {
            startupGate.complete()
        }
    }

    private fun logReady(
        cacheHit: Boolean,
        uptimeMs: () -> Long,
        processStartMs: () -> Long,
    ) {
        val elapsedMs = (uptimeMs() - processStartMs()).coerceAtLeast(0L)
        val status = if (cacheHit) "hit" else "miss"
        DiagnosticsLog.log("startup: now-playing ready in ${elapsedMs}ms (cache=$status)")
    }
}
