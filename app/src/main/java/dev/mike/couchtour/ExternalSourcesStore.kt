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
) {
    val ref: ExternalSourceRef
        get() = if (kind == "archive") ExternalSourceRef.Archive(value) else ExternalSourceRef.M3u(value)
}

fun externalQueueKey(ref: ExternalSourceRef): String = when (ref) {
    is ExternalSourceRef.Archive -> archiveQueueKey(ref.identifier)
    is ExternalSourceRef.M3u -> m3uQueueKey(ref.url)
}

/**
 * Opened and saved external sources in SharedPreferences JSON, like [FavoriteShows] — a handful of
 * rows, so no Room migration (`Progress` already carries the display fields, D31). Every open
 * upserts so `m3u:` resume can find its URL; `saved` decides whether it shows in the Library.
 */
object ExternalSourcesStore {
    private lateinit var prefs: android.content.SharedPreferences
    private val json = Json { ignoreUnknownKeys = true }

    private val _records = MutableStateFlow<List<ExternalSourceRecord>>(emptyList())
    val records: StateFlow<List<ExternalSourceRecord>> = _records.asStateFlow()

    fun init(context: Context) {
        prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        _records.value = prefs.getString(KEY_JSON, null)
            ?.let { runCatching { json.decodeFromString<List<ExternalSourceRecord>>(it) }.getOrNull() }
            .orEmpty()
    }

    fun saved(): List<ExternalSourceRecord> = _records.value.filter { it.saved }

    fun record(queueKey: String): ExternalSourceRecord? = _records.value.firstOrNull { it.queueKey == queueKey }

    /** The playlist URL behind an `m3u:<hash>` key, or null if this device never opened it. */
    fun m3uUrlFor(queueKey: String): String? = record(queueKey)?.takeIf { it.kind == "m3u" }?.value

    /** An existing row keeps `saved` and `addedAt`; only the title is refreshed. */
    @Synchronized
    fun upsert(ref: ExternalSourceRef, title: String, now: Long = System.currentTimeMillis()): ExternalSourceRecord {
        val key = externalQueueKey(ref)
        val existing = record(key)
        val updated = existing?.copy(title = title) ?: when (ref) {
            is ExternalSourceRef.Archive -> ExternalSourceRecord(key, "archive", ref.identifier, title, false, now)
            is ExternalSourceRef.M3u -> ExternalSourceRecord(key, "m3u", ref.url.trim(), title, false, now)
        }
        persist(if (existing == null) _records.value + updated else _records.value.map { if (it.queueKey == key) updated else it })
        return updated
    }

    @Synchronized
    fun setSaved(queueKey: String, saved: Boolean) {
        if (record(queueKey) == null) return
        persist(_records.value.map { if (it.queueKey == queueKey) it.copy(saved = saved) else it })
        DiagnosticsLog.log("library.favorite", "kind" to "external", "key" to queueKey, "on" to saved)
    }

    internal fun clearForTest() = persist(emptyList())

    private fun persist(list: List<ExternalSourceRecord>) {
        _records.value = list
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
