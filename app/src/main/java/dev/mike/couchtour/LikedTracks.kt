package dev.mike.couchtour

import android.content.Context
import androidx.core.content.edit
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

private const val PREFS = "liked_tracks"
private const val KEY_TRACKS = "track_ids"
private const val KEY_RECORDS = "track_records"

@Serializable
data class LikedTrackRef(
    val id: String,
    val title: String = "",
    val showDate: String = "",
    val venueName: String? = null,
    val durationMs: Long = 0,
    val artistName: String = "",
    val artistSlug: String = "",
    val recordingId: String? = null,
    val artUrl: String? = null,
    val likedAt: Long = 0,
    val backend: String = Backend.RELISTEN.id,
    /** The stream URI the player is using for this track (archive.org download URL or M3U URL). */
    val streamUrl: String? = null,
    /** The playlist URL behind an `m3u:` like; null for archive. */
    val sourceUrl: String? = null,
    /** The queue/playlist title the track came from, shown as the Library row subtitle. */
    val sourceTitle: String = "",
    /** Last-write-wins push cursor; 0 means "not yet stamped, push at likedAt". */
    val updatedAt: Long = 0,
    /** Non-null when the like has been removed; [ids]/[entries] exclude tombstones. */
    val deletedAt: Long? = null,
)

internal fun LikedTrackRef.toLocalPlaylistTrackRef(): LocalPlaylistTrackEntity = LocalPlaylistTrackEntity(
    playlistId = "",
    position = 0,
    backend = backend,
    trackId = id,
    showDate = showDate,
    artistSlug = artistSlug.ifEmpty { null },
    recordingId = recordingId,
    title = title,
    durationMs = durationMs,
    venueName = venueName,
    artUrl = artUrl,
)

/**
 * Derives the bare Relisten tape source ID from a player [queueKey], or null if the queue
 * is not a Relisten tape recording (e.g. show, shuffle, local playlist, or null).
 */
internal fun deriveRecordingId(queueKey: String?): String? {
    if (queueKey == null) return null
    val ref = parseQueueKey(queueKey) ?: return null
    if (ref.kind != QueueKind.RECORDING) return null
    return parseRecordingId(ref.id)?.sourceId
}

/**
 * Liked tracks (#11, #372, #973) — a local, account-free mirror of phish.in's built-in likes,
 * which are server-side and gated on [Session.username]. Relisten has no account system, and
 * archive.org/M3U tracks have no backend to route through, so likes live here and sync between
 * devices via [LikedTracks.changedSince]/[LikedTracks.applyRemote] and the sync Worker (#972).
 *
 * Stores full display metadata ([LikedTrackRef]) keyed by track id, persisted as a JSON map
 * under `track_records` in `SharedPreferences`, with backwards-compatible upgrade from the legacy
 * flat `track_ids` set. Unlike deletes, it tombstones ([deletedAt] set, [updatedAt] refreshed) so
 * a removal made on one device can be removed on the others; [ids]/[entries] exclude tombstones.
 *
 * Likes can be toggled from both setlist track rows ([RecordingTrackRow]) and the Now Playing
 * screen ([LikeTrackButton]). Now Playing derives tape recording identity from the active
 * [PlayerState.queueKey] when available via [deriveRecordingId].
 *
 * Entries are exposed in reverse-chronological order of [LikedTrackRef.likedAt] via [entries],
 * while [ids] provides a fast lookup set for UI heart states.
 */
object LikedTracks {

    private lateinit var prefs: android.content.SharedPreferences
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }
    private val lock = Any()
    private var initialized = false
    private var records: MutableMap<String, LikedTrackRef> = mutableMapOf()

    private val _ids = MutableStateFlow<Set<String>>(emptySet())
    val ids: StateFlow<Set<String>> = _ids.asStateFlow()

    private val _entries = MutableStateFlow<List<LikedTrackRef>>(emptyList())
    val entries: StateFlow<List<LikedTrackRef>> = _entries.asStateFlow()

    fun init(context: Context) {
        prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val rawJson = prefs.getString(KEY_RECORDS, null)
        val loaded: Map<String, LikedTrackRef> = if (!rawJson.isNullOrBlank()) {
            try {
                json.decodeFromString<Map<String, LikedTrackRef>>(rawJson)
            } catch (e: Exception) {
                DiagnosticsLog.log("liked_tracks.corrupt_json", "error" to (e.message ?: "unknown"))
                emptyMap()
            }
        } else {
            emptyMap()
        }

        val legacyIds = prefs.getStringSet(KEY_TRACKS, emptySet()).orEmpty()
        val merged = loaded.toMutableMap()
        for (id in legacyIds) {
            if (id !in merged) {
                merged[id] = LikedTrackRef(id = id, likedAt = 0)
            }
        }
        // Likes from before sync have no updatedAt; stamp them once so they upload once.
        val now = System.currentTimeMillis()
        var stamped = false
        for ((id, ref) in merged.toMap()) {
            if (ref.updatedAt == 0L) {
                merged[id] = ref.copy(updatedAt = if (ref.likedAt > 0) ref.likedAt else now)
                stamped = true
            }
        }

        synchronized(lock) {
            initialized = true
            records = merged.toMutableMap()
            if (stamped) persistLocked()
            publishLocked()
        }
    }

    private fun publishLocked() {
        _ids.value = records.values.filter { it.deletedAt == null }.map { it.id }.toSet()
        _entries.value = records.values.filter { it.deletedAt == null }.sortedByDescending { it.likedAt }
    }

    fun contains(id: String): Boolean = id in _ids.value

    /** Likes it, or tombstones it if already liked. Timestamps on [ref] are ignored. */
    fun toggle(ref: LikedTrackRef) {
        val on: Boolean
        synchronized(lock) {
            val existing = records[ref.id]
            val now = maxOf(System.currentTimeMillis(), (existing?.updatedAt ?: 0L) + 1L)
            on = existing == null || existing.deletedAt != null
            records[ref.id] = if (on) {
                ref.copy(likedAt = if (ref.likedAt != 0L) ref.likedAt else now, updatedAt = now, deletedAt = null)
            } else {
                existing!!.copy(updatedAt = now, deletedAt = now)
            }
            persistLocked()
            publishLocked()
        }
        DiagnosticsLog.log("library.favorite", "kind" to "track", "id" to ref.id, "on" to on)
    }

    fun toggle(id: String) {
        toggle(LikedTrackRef(id = id))
    }

    /** Rows (tombstones included) touched after [since], oldest first, for the sync push. */
    fun changedSince(since: Long): List<LikedTrackRef> = synchronized(lock) {
        if (!initialized) return emptyList()
        records.values.filter { it.updatedAt > since }.sortedBy { it.updatedAt }
    }

    /** Last-writer-wins merge of pulled rows; returns how many were accepted. */
    fun applyRemote(changes: List<LikedTrackRef>): Int = synchronized(lock) {
        if (!initialized) return 0
        var accepted = 0
        for (change in changes) {
            val existing = records[change.id]
            if (existing == null || change.updatedAt >= existing.updatedAt) {
                records[change.id] = change
                accepted++
            }
        }
        if (accepted > 0) {
            persistLocked()
            publishLocked()
        }
        accepted
    }

    private fun persistLocked() {
        prefs.edit {
            putString(KEY_RECORDS, json.encodeToString(records.toMap()))
            // The flat legacy set is folded into records on init; drop it once records are saved.
            remove(KEY_TRACKS)
        }
    }
}

/** Which like control Now Playing shows for the current track (#973). */
internal enum class LikeTarget { Relisten, External, PhishIn, None }

/**
 * Routes the Now Playing heart. External prefixes are checked before the backend because
 * archive.org/M3U queues play with backend `phishin` and string ids.
 */
internal fun likeTargetFor(backend: String?, trackId: String?): LikeTarget = when {
    trackId == null -> LikeTarget.None
    trackId.startsWith("archive:") || trackId.startsWith("m3u:") -> LikeTarget.External
    backend == Backend.RELISTEN.id -> LikeTarget.Relisten
    trackId.toLongOrNull() != null -> LikeTarget.PhishIn
    else -> LikeTarget.None
}

/** Builds the like record for an `archive:`/`m3u:` track; [sourceUrl] is the M3U playlist URL. */
internal fun externalLikedTrackRef(
    trackId: String,
    title: String,
    durationMs: Long,
    streamUrl: String?,
    sourceTitle: String,
    sourceUrl: String?,
    artUrl: String? = null,
): LikedTrackRef {
    val isM3u = trackId.startsWith("m3u:")
    return LikedTrackRef(
        id = trackId,
        title = title,
        durationMs = durationMs,
        artUrl = artUrl,
        backend = if (isM3u) "m3u" else "archive",
        streamUrl = streamUrl,
        sourceUrl = if (isM3u) sourceUrl else null,
        sourceTitle = sourceTitle,
    )
}
