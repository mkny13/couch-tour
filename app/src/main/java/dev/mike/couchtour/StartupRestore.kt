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
        playCachedRecording: (ResumeCache.CachedRelistenShow, String, Int, Long) -> Unit = { _, _, _, _ -> },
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
            if (ref.kind == QueueKind.YOUTUBE) return

            val index = progress.trackIndex.coerceAtLeast(0)
            val positionMs = progress.positionMs.coerceAtLeast(0L)

            val cacheHit = withContext(Dispatchers.IO) {
                when (ref.kind) {
                    QueueKind.SHOW -> resumeCache.getShow(progress.queueKey)?.let { show ->
                        { playCachedShow(show, index, positionMs) }
                    }
                    QueueKind.PLAYLIST -> resumeCache.getPlaylist(progress.queueKey)?.let { playlist ->
                        { playCachedPlaylist(playlist, index, positionMs) }
                    }
                    QueueKind.RECORDING -> resumeCache.getRecording(progress.queueKey)?.let { cached ->
                        val rec = parseRecordingId(ref.id)
                        if (rec != null) {
                            { playCachedRecording(cached, rec.sourceId, index, positionMs) }
                        } else null
                    }
                    QueueKind.LOCAL_PLAYLIST -> resumeCache.getLocalPlaylist(progress.queueKey)?.let { cached ->
                        { playCachedLocalPlaylist(ref.id, cached, index, positionMs) }
                    }
                    QueueKind.ARCHIVE, QueueKind.M3U, QueueKind.YOUTUBE -> null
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
