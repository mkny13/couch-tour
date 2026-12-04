package dev.mike.couchtour

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

private const val PREFS = "favorite_shows"
private const val KEY_ROWS = "rows_json"
private const val KEY_LEGACY_MIGRATED = "legacy_saved_shows_migrated"

private const val LEGACY_PREFS = "saved_shows"
private const val LEGACY_KEY_SHOWS = "show_keys"

/**
 * A favorited show, keyed by artist + date (#914) so `billy-strings/2026-11-21` and
 * `phish/2026-11-21` are different rows. Display metadata rides along so Library can render a
 * row without refetching. [updatedAt]/[deletedAt] make it a last-writer-wins sync row.
 */
@Serializable
data class FavoriteShowRecord(
    /** `<artistKey>/<YYYY-MM-DD>` — the wire contract fixed by the sync Worker (#915). */
    val showKey: String,
    val artistKey: String,
    val artistName: String,
    val date: String,
    val venue: String? = null,
    val location: String? = null,
    val updatedAt: Long = 0L,
    val deletedAt: Long? = null,
) {
    companion object {
        fun of(
            artistKey: String, artistName: String, date: String,
            venue: String? = null, location: String? = null,
        ) = FavoriteShowRecord("$artistKey/$date", artistKey, artistName, date, venue, location)
    }
}

/**
 * Favorited shows, replacing the old date-only show bookmark (#916). Plain
 * `SharedPreferences` JSON with tombstones, modeled on [Favorites].
 */
object FavoriteShows {

    private lateinit var prefs: android.content.SharedPreferences
    private var initialized = false
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }
    private val lock = Any()
    private var rows: MutableMap<String, FavoriteShowRecord> = mutableMapOf()

    private val _keys = MutableStateFlow<Set<String>>(emptySet())
    /** Active (non-tombstoned) show keys. */
    val keys: StateFlow<Set<String>> = _keys.asStateFlow()

    private val _active = MutableStateFlow<List<FavoriteShowRecord>>(emptyList())
    val activeFlow: StateFlow<List<FavoriteShowRecord>> = _active.asStateFlow()

    fun init(context: Context) {
        prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        initialized = true
        synchronized(lock) {
            rows = prefs.getString(KEY_ROWS, null)
                ?.let { raw -> runCatching { json.decodeFromString<List<FavoriteShowRecord>>(raw) }.getOrNull() }
                .orEmpty().associateBy { it.showKey }.toMutableMap()
            migrateLegacyLocked(context)
            publishLocked()
        }
    }

    /** Favorites [record], or tombstones it if already active. Timestamps on [record] are ignored. */
    fun toggle(record: FavoriteShowRecord) {
        val on: Boolean
        synchronized(lock) {
            val existing = rows[record.showKey]
            val now = maxOf(System.currentTimeMillis(), (existing?.updatedAt ?: 0L) + 1L)
            on = existing == null || existing.deletedAt != null
            rows[record.showKey] = if (on) {
                record.copy(updatedAt = now, deletedAt = null)
            } else {
                existing!!.copy(updatedAt = now, deletedAt = now)
            }
            persistLocked()
            publishLocked()
        }
        DiagnosticsLog.log("library.favorite", "kind" to "show", "key" to record.showKey, "on" to on)
    }

    fun contains(showKey: String): Boolean = showKey in _keys.value

    fun active(): List<FavoriteShowRecord> = synchronized(lock) { activeLocked() }

    fun changedSince(since: Long): List<FavoriteShowRecord> = synchronized(lock) {
        if (!initialized) return emptyList()
        rows.values.filter { it.updatedAt > since }.sortedBy { it.updatedAt }
    }

    /** Last-writer-wins merge of pulled rows; returns how many were accepted. */
    fun applyFromSync(changes: List<FavoriteShowRecord>): Int = synchronized(lock) {
        if (!initialized) return 0
        var accepted = 0
        for (change in changes) {
            val existing = rows[change.showKey]
            if (existing == null || change.updatedAt >= existing.updatedAt) {
                rows[change.showKey] = change
                accepted++
            }
        }
        if (accepted > 0) {
            persistLocked()
            publishLocked()
        }
        accepted
    }

    /**
     * One-shot import of the date-only bookmarks. The artist can't be recovered
     * from a bare date, so each becomes a Phish show (the bookmark predates multi-artist
     * support). Stamped near the epoch floor so it never beats a tombstone another device synced.
     */
    private fun migrateLegacyLocked(context: Context) {
        if (prefs.getBoolean(KEY_LEGACY_MIGRATED, false)) return
        val legacy = context.getSharedPreferences(LEGACY_PREFS, Context.MODE_PRIVATE)
        // Distinct stamps (1, 2, 3…), not one shared value: push batches never split a run of
        // equal updatedAt, so a shared stamp on 500+ rows would exceed the Worker's per-request cap.
        val dates = legacy.getStringSet(LEGACY_KEY_SHOWS, emptySet()).orEmpty()
            .mapNotNull { parseShowDate(it.trim().removePrefix("show:")) }.toSortedSet()
        var stamp = 1L
        for (date in dates) {
            val rec = FavoriteShowRecord.of("phish", "Phish", date).copy(updatedAt = stamp)
            if (rec.showKey !in rows) { rows[rec.showKey] = rec; stamp++ }
        }
        legacy.edit().remove(LEGACY_KEY_SHOWS).apply()
        prefs.edit().putBoolean(KEY_LEGACY_MIGRATED, true)
            .putString(KEY_ROWS, json.encodeToString(rows.values.sortedBy { it.showKey })).apply()
    }

    private fun activeLocked() = rows.values.filter { it.deletedAt == null }.sortedBy { it.showKey }

    private fun publishLocked() {
        val live = activeLocked()
        _active.value = live
        _keys.value = live.map { it.showKey }.toSet()
    }

    private fun persistLocked() {
        prefs.edit().putString(KEY_ROWS, json.encodeToString(rows.values.sortedBy { it.showKey })).apply()
    }
}
