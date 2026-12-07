package dev.mike.couchtour

import android.content.Context
import kotlinx.coroutines.flow.first
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.security.MessageDigest

/**
 * On-disk metadata cache for the 3 most recently played in-progress queues.
 *
 * Stored under `cacheDir/resume-meta/` as `<sha1(queueKey)>.json` plus a small `index.json`
 * so startup can prepare Now Playing from local state without a Room schema migration or
 * any network call. YouTube and external-source (`archive:`, `m3u:`) queues are out of scope
 * and skipped.
 */
class ResumeCache(
    private val dir: File,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    constructor(context: Context, clock: () -> Long = System::currentTimeMillis) : this(
        File(context.cacheDir, DIR_NAME),
        clock,
    )

    @Serializable
    data class EntryMeta(
        val queueKey: String,
        val cachedAtMs: Long,
        val kind: QueueKind,
    )

    @Serializable
    internal data class Index(
        val entries: List<EntryMeta> = emptyList(),
    )

    @Serializable
    data class CachedRelistenShow(
        val show: RelistenShowWithSources,
        val artistId: String,
        val artistName: String,
        val hasSets: Boolean = true,
        val hasMultipleSources: Boolean = false,
    )

    @Serializable
    internal data class CachedLocalPlaylist(
        val name: String,
        val tracks: List<ResolvedLocalTrack>,
    )

    private val lock = Any()
    private val json = Json { ignoreUnknownKeys = true }
    private val indexFile: File get() = File(dir, INDEX_FILE)

    internal fun entryFile(queueKey: String): File = File(dir, "${sha1Hex(queueKey)}.json")

    fun putShow(queueKey: String, show: Show) {
        putPayload(queueKey, QueueKind.SHOW) { json.encodeToString(show) }
    }

    fun putPlaylist(queueKey: String, playlist: Playlist) {
        putPayload(queueKey, QueueKind.PLAYLIST) { json.encodeToString(playlist) }
    }

    fun putRecording(queueKey: String, payload: CachedRelistenShow) {
        putPayload(queueKey, QueueKind.RECORDING) { json.encodeToString(payload) }
    }

    internal fun putLocalPlaylist(queueKey: String, payload: CachedLocalPlaylist) {
        putPayload(queueKey, QueueKind.LOCAL_PLAYLIST) { json.encodeToString(payload) }
    }

    fun getShow(queueKey: String): Show? =
        getPayload(queueKey, QueueKind.SHOW) { json.decodeFromString<Show>(it) }

    fun getPlaylist(queueKey: String): Playlist? =
        getPayload(queueKey, QueueKind.PLAYLIST) { json.decodeFromString<Playlist>(it) }

    fun getRecording(queueKey: String): CachedRelistenShow? =
        getPayload(queueKey, QueueKind.RECORDING) { json.decodeFromString<CachedRelistenShow>(it) }

    internal fun getLocalPlaylist(queueKey: String): CachedLocalPlaylist? =
        getPayload(queueKey, QueueKind.LOCAL_PLAYLIST) { json.decodeFromString<CachedLocalPlaylist>(it) }

    fun evict(queueKey: String) {
        synchronized(lock) {
            val index = readIndexLocked()
            val remaining = index.entries.filterNot { it.queueKey == queueKey }
            entryFile(queueKey).delete()
            if (remaining.size != index.entries.size) {
                writeIndexLocked(Index(remaining))
            }
        }
    }

    /**
     * Removes entries that are expired (14 days past `cachedAtMs`), finished/dismissed/deleted,
     * or outside the top 3 in-progress queues by `progress.updatedAt`.
     */
    suspend fun prune(progressDao: ProgressDao) {
        val inProgress = runCatching { progressDao.inProgress().first() }.getOrDefault(emptyList())
        val top3Keys = inProgress
            .asSequence()
            .filter { isSupportedKey(it.queueKey) }
            .take(MAX_ENTRIES)
            .map { it.queueKey }
            .toSet()

        synchronized(lock) {
            val now = clock()
            val index = readIndexLocked()
            val kept = mutableListOf<EntryMeta>()
            var changed = false
            for (entry in index.entries) {
                val expired = (now - entry.cachedAtMs) >= TTL_MS
                val inTop3 = entry.queueKey in top3Keys
                if (expired || !inTop3) {
                    entryFile(entry.queueKey).delete()
                    changed = true
                } else {
                    kept.add(entry)
                }
            }
            if (changed) {
                writeIndexLocked(Index(kept))
            }
        }
    }

    private fun isSupportedKey(queueKey: String): Boolean {
        val ref = parseQueueKey(queueKey) ?: return false
        return ref.kind in SUPPORTED_KINDS
    }

    private fun putPayload(queueKey: String, expectedKind: QueueKind, encode: () -> String) {
        val ref = parseQueueKey(queueKey) ?: return
        if (ref.kind != expectedKind || ref.kind !in SUPPORTED_KINDS) return
        val payload = runCatching(encode).getOrNull() ?: return
        synchronized(lock) {
            dir.mkdirs()
            val file = entryFile(queueKey)
            val tmp = File(dir, "${file.name}.tmp")
            tmp.writeText(payload, Charsets.UTF_8)
            if (!tmp.renameTo(file)) {
                file.writeText(payload, Charsets.UTF_8)
                tmp.delete()
            }
            val now = clock()
            val current = readIndexLocked().entries.filterNot { it.queueKey == queueKey }
            val updated = current + EntryMeta(queueKey = queueKey, cachedAtMs = now, kind = expectedKind)
            writeIndexLocked(Index(updated))
        }
    }

    private fun <T> getPayload(queueKey: String, expectedKind: QueueKind, decode: (String) -> T): T? {
        val ref = parseQueueKey(queueKey) ?: return null
        if (ref.kind != expectedKind || ref.kind !in SUPPORTED_KINDS) return null
        synchronized(lock) {
            val now = clock()
            val index = readIndexLocked()
            val entry = index.entries.firstOrNull { it.queueKey == queueKey } ?: return null
            if ((now - entry.cachedAtMs) >= TTL_MS) {
                entryFile(queueKey).delete()
                writeIndexLocked(Index(index.entries.filterNot { it.queueKey == queueKey }))
                return null
            }
            val file = entryFile(queueKey)
            if (!file.exists()) {
                writeIndexLocked(Index(index.entries.filterNot { it.queueKey == queueKey }))
                return null
            }
            val decoded = runCatching { decode(file.readText(Charsets.UTF_8)) }.getOrNull()
            if (decoded == null) {
                file.delete()
                writeIndexLocked(Index(index.entries.filterNot { it.queueKey == queueKey }))
            }
            return decoded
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
        tmp.writeText(json.encodeToString(index), Charsets.UTF_8)
        if (!tmp.renameTo(indexFile)) {
            indexFile.writeText(json.encodeToString(index), Charsets.UTF_8)
            tmp.delete()
        }
    }

    companion object {
        internal const val DIR_NAME = "resume-meta"
        private const val INDEX_FILE = "index.json"
        internal const val MAX_ENTRIES = 3
        internal const val TTL_MS = 14L * 24 * 60 * 60 * 1000L

        private val SUPPORTED_KINDS = setOf(
            QueueKind.SHOW,
            QueueKind.PLAYLIST,
            QueueKind.RECORDING,
            QueueKind.LOCAL_PLAYLIST,
        )

        internal fun sha1Hex(s: String): String =
            MessageDigest.getInstance("SHA-1")
                .digest(s.toByteArray(Charsets.UTF_8))
                .joinToString("") { "%02x".format(it) }
    }
}
