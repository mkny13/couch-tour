package dev.mike.couchtour

import android.content.Context
import androidx.core.content.edit
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

private const val PREFS = "external_sources"
private const val KEY_JSON = "external_sources_json"

/**
 * One archive.org item or M3U URL the user has opened (#878/#881). [queueKey] is the
 * `archive:`/`m3u:` progress key. An m3u key only carries a hash, so the URL has to live here
 * for resume to map hash → URL.
 */
@Serializable
data class ExternalSourceRecord(
    val queueKey: String,
    /** "archive" or "m3u". */
    val kind: String,
    /** The archive.org identifier (archive) or the playlist URL (m3u). */
    val value: String,
    val title: String,
    val saved: Boolean,
    /** Epoch ms of first open. */
    val addedAt: Long,
    /**
     * Last-write-wins clock for `/sync` (#1087). Defaults to [addedAt] so rows written before
     * records synced still decode from `external_sources_json`.
     */
    val updatedAt: Long = addedAt,
    /** Tombstone from another device; a tombstoned row is invisible to every reader here. */
    val deletedAt: Long? = null,
) {
    val ref: ExternalSourceRef
        get() = if (kind == "archive") ExternalSourceRef.Archive(value) else ExternalSourceRef.M3u(value)
}

fun externalQueueKey(ref: ExternalSourceRef): String = when (ref) {
    is ExternalSourceRef.Archive -> archiveQueueKey(ref.identifier)
    is ExternalSourceRef.M3u -> m3uQueueKey(ref.url)
    is ExternalSourceRef.YouTube -> when (val yt = ref.ref) {
        is YouTubeRef.Video -> youtubeProgressKey(yt.videoId)
        is YouTubeRef.Playlist -> ytlistQueueKey(yt.playlistId)
        is YouTubeRef.Channel -> when (val loc = yt.locator) {
            is YouTubeChannelLocator.ChannelId -> youtubeChannelArtistKey(loc.id)
            else -> ""
        }
    }
}

/**
 * What an `m3u:` row says when no device-local or synced record maps its hash back to a URL
 * (#1084): the key is deliberately only a hash, so until the record syncs in there is nothing
 * to fetch.
 */
const val M3U_MISSING_RECORD_MESSAGE = "Open this playlist once on this device to resume it"

/** Toast for a tap/resume on an `m3u:` row whose record hasn't reached this device. */
fun showMissingM3uRecordNotice(context: Context) {
    android.widget.Toast.makeText(context, M3U_MISSING_RECORD_MESSAGE, android.widget.Toast.LENGTH_LONG).show()
}

/**
 * Opened and saved external sources in SharedPreferences JSON, like [FavoriteShows] — a handful of
 * rows, so no Room migration (`Progress` already carries the display fields, D31). Every open
 * upserts so `m3u:` resume can find its URL; `saved` decides whether it shows in the Library.
 */
object ExternalSourcesStore {
    private lateinit var prefs: android.content.SharedPreferences
    private val json = Json { ignoreUnknownKeys = true }

    /** Every row, tombstones included, because tombstones still have to be pushed. */
    private var all: List<ExternalSourceRecord> = emptyList()

    private val _records = MutableStateFlow<List<ExternalSourceRecord>>(emptyList())
    /** Live (non-tombstoned) rows. */
    val records: StateFlow<List<ExternalSourceRecord>> = _records.asStateFlow()

    fun init(context: Context) {
        prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        all = prefs.getString(KEY_JSON, null)
            ?.let { runCatching { json.decodeFromString<List<ExternalSourceRecord>>(it) }.getOrNull() }
            .orEmpty()
        _records.value = all.filter { it.deletedAt == null }
    }

    fun saved(): List<ExternalSourceRecord> = _records.value.filter { it.saved }

    fun record(queueKey: String): ExternalSourceRecord? = _records.value.firstOrNull { it.queueKey == queueKey }

    /** The playlist URL behind an `m3u:<hash>` key, or null if no record has reached this device. */
    fun m3uUrlFor(queueKey: String): String? = record(queueKey)?.takeIf { it.kind == "m3u" }?.value

    /** True for an `m3u:` key with no record yet: show [M3U_MISSING_RECORD_MESSAGE], don't fail silently. */
    fun isMissingM3uRecord(queueKey: String): Boolean =
        parseQueueKey(queueKey)?.kind == QueueKind.M3U && m3uUrlFor(queueKey) == null

    /**
     * An existing row keeps `saved` and `addedAt`; only the title is refreshed. `updatedAt` moves
     * only when something changed, so merely reopening a source doesn't queue a push.
     */
    @Synchronized
    fun upsert(ref: ExternalSourceRef, title: String, now: Long = System.currentTimeMillis()): ExternalSourceRecord? {
        if (ref is ExternalSourceRef.YouTube) return null
        val key = externalQueueKey(ref)
        val existing = all.firstOrNull { it.queueKey == key }
        val updated = when {
            existing != null && existing.deletedAt == null ->
                if (existing.title == title) return existing else existing.copy(title = title, updatedAt = now)
            else -> when (ref) {
                is ExternalSourceRef.Archive -> ExternalSourceRecord(key, "archive", ref.identifier, title, false, now, now)
                is ExternalSourceRef.M3u -> ExternalSourceRecord(key, "m3u", ref.url.trim(), title, false, now, now)
                is ExternalSourceRef.YouTube -> return null
            }
        }
        persist(if (existing == null) all + updated else all.map { if (it.queueKey == key) updated else it })
        return updated
    }

    @Synchronized
    fun setSaved(queueKey: String, saved: Boolean, now: Long = System.currentTimeMillis()) {
        val existing = record(queueKey) ?: return
        if (existing.saved != saved) {
            persist(all.map { if (it.queueKey == queueKey) it.copy(saved = saved, updatedAt = now) else it })
        }
        DiagnosticsLog.log("library.favorite", "kind" to "external", "key" to queueKey, "on" to saved)
    }

    /** Rows (tombstones included) written after [since], oldest first, for the `/sync` push. */
    @Synchronized
    fun changedSince(since: Long): List<ExternalSourceRecord> {
        if (!this::prefs.isInitialized) return emptyList()
        return all.filter { it.updatedAt > since }.sortedBy { it.updatedAt }
    }

    /** Last-writer-wins merge of pulled rows; returns how many were accepted. */
    @Synchronized
    fun applyFromSync(remote: List<ExternalSourceRecord>): Int {
        if (!this::prefs.isInitialized || remote.isEmpty()) return 0
        val byKey = all.associateByTo(LinkedHashMap()) { it.queueKey }
        var accepted = 0
        for (change in remote) {
            val existing = byKey[change.queueKey]
            if (existing == null || change.updatedAt >= existing.updatedAt) {
                byKey[change.queueKey] = change
                accepted++
            }
        }
        if (accepted > 0) persist(byKey.values.toList())
        return accepted
    }

    internal fun clearForTest() = persist(emptyList())

    private fun persist(list: List<ExternalSourceRecord>) {
        all = list
        _records.value = list.filter { it.deletedAt == null }
        prefs.edit { putString(KEY_JSON, json.encodeToString(list)) }
    }
}

/**
 * True for an `archive:`/`m3u:` queue. A local-playlist row resolves through a backend plus a
 * show date, which an external track has neither of, so "Add to playlist" would save a row
 * that displays but is silently skipped on playback; Now Playing hides the button for these.
 */
fun isExternalQueueKey(key: String?): Boolean {
    val kind = key?.let { parseQueueKey(it)?.kind }
    return kind == QueueKind.ARCHIVE || kind == QueueKind.M3U
}
