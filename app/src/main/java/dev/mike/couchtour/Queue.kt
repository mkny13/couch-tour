package dev.mike.couchtour

import kotlinx.serialization.Serializable

enum class QueueKind { SHOW, PLAYLIST, RECORDING, LOCAL_PLAYLIST, YOUTUBE, YOUTUBE_PLAYLIST, ARCHIVE, M3U }

/**
 * Playback progress is stored under a namespaced key so every kind of queue can share one
 * table: "show:1997-02-13", "playlist:some-slug", "relisten:grateful-dead/1977-05-08/<uuid>",
 * "local-playlist:<id>".
 *
 * The namespacing is why adding a second backend needs no migration — a Relisten key cannot
 * collide with a phish.in one, so existing rows keep working untouched. [LOCAL_PLAYLIST] gets
 * its own prefix rather than reusing [PLAYLIST]'s for the same reason (#12, D161): a local id
 * would otherwise route into [PhishInApi.playlist], which has no such slug.
 */
data class QueueRef(val kind: QueueKind, val id: String) {
    val key: String get() = when (kind) {
        QueueKind.SHOW -> showQueueKey(id)
        QueueKind.PLAYLIST -> playlistQueueKey(id)
        QueueKind.RECORDING -> RECORDING_PREFIX + id
        QueueKind.LOCAL_PLAYLIST -> localPlaylistQueueKey(id)
        QueueKind.YOUTUBE -> YOUTUBE_PREFIX + id
        QueueKind.YOUTUBE_PLAYLIST -> ytlistQueueKey(id)
        QueueKind.ARCHIVE -> ARCHIVE_PREFIX + id
        QueueKind.M3U -> M3U_PREFIX + id
    }
}

/**
 * The three things needed to fetch a Relisten queue back.
 *
 * The source matters as much as the date: Relisten carries around nine tapes of an average
 * Grateful Dead show, and two tapes of one date split the music into different tracks. A key
 * without its source would resume a stored index against the wrong track list.
 */
@Serializable
data class RecordingId(val artistSlug: String, val date: String, val sourceId: String) {
    val id: String get() = "$artistSlug/$date/$sourceId"
}

fun archiveQueueKey(identifier: String) = ARCHIVE_PREFIX + identifier

fun ytlistQueueKey(playlistId: String) = YTLIST_PREFIX + playlistId

/** The id is the SHA-256 of the trimmed playlist URL, so a key stays short and URL-free (D-entry for #878). */
fun m3uQueueKey(playlistUrl: String) = M3U_PREFIX + sha256Hex(playlistUrl.trim())

internal fun sha256Hex(s: String): String =
    java.security.MessageDigest.getInstance("SHA-256").digest(s.toByteArray(Charsets.UTF_8))
        .joinToString("") { "%02x".format(it) }

fun showQueueKey(date: String) = "show:$date"

fun playlistQueueKey(slug: String) = "playlist:$slug"

fun localPlaylistQueueKey(id: String) = LOCAL_PLAYLIST_PREFIX + id

fun recordingQueueKey(artistSlug: String, date: String, sourceId: String) =
    RECORDING_PREFIX + RecordingId(artistSlug, date, sourceId).id

/** A recording key with its tape id dropped — the show it's a tape of. Every tape of the
 *  same night shares this, which is what "have I played this show?" actually asks (#22). */
fun recordingShowKey(artistSlug: String, date: String) = RECORDING_PREFIX + "$artistSlug/$date"

/**
 * Splits a stored key back into its parts. Returns null for anything unrecognised rather
 * than guessing — an unknown key should be skipped, not played as the wrong thing.
 */
fun parseQueueKey(raw: String): QueueRef? = when {
    raw.startsWith(LOCAL_PLAYLIST_PREFIX) ->
        raw.removePrefix(LOCAL_PLAYLIST_PREFIX).takeIf { it.isNotEmpty() }
            ?.let { QueueRef(QueueKind.LOCAL_PLAYLIST, it) }

    raw.startsWith(PLAYLIST_PREFIX) ->
        raw.removePrefix(PLAYLIST_PREFIX).takeIf { it.isNotEmpty() }
            ?.let { QueueRef(QueueKind.PLAYLIST, it) }

    raw.startsWith(SHOW_PREFIX) ->
        raw.removePrefix(SHOW_PREFIX).takeIf { it.isNotEmpty() }
            ?.let { QueueRef(QueueKind.SHOW, it) }

    // Checked before the recording branch implicitly by not matching its prefix; the
    // "youtube-show:" Next Stop key (NextStop.kt) cannot collide because it starts
    // "youtube-", never "youtube:".
    raw.startsWith(YOUTUBE_PREFIX) ->
        raw.removePrefix(YOUTUBE_PREFIX).takeIf { it.isNotEmpty() }
            ?.let { QueueRef(QueueKind.YOUTUBE, it) }

    raw.startsWith(YTLIST_PREFIX) ->
        raw.removePrefix(YTLIST_PREFIX).takeIf(::isValidYouTubePlaylistId)
            ?.let { QueueRef(QueueKind.YOUTUBE_PLAYLIST, it) }

    raw.startsWith(ARCHIVE_PREFIX) ->
        raw.removePrefix(ARCHIVE_PREFIX).takeIf { it.isNotEmpty() }
            ?.let { QueueRef(QueueKind.ARCHIVE, it) }

    raw.startsWith(M3U_PREFIX) ->
        raw.removePrefix(M3U_PREFIX).takeIf { Regex("[0-9a-f]{64}").matches(it) }
            ?.let { QueueRef(QueueKind.M3U, it) }

    // Validated on the way in, unlike the others: a recording id that isn't all three
    // parts is unusable, and failing here beats failing at fetch time. Note that
    // recordingShowKey produces a two-part key ("relisten:artist/date"); rejecting it
    // here in parseQueueKey is intentional because a two-part key cannot identify a
    // specific tape to play/resume.
    raw.startsWith(RECORDING_PREFIX) ->
        parseRecordingId(raw.removePrefix(RECORDING_PREFIX))?.let { QueueRef(QueueKind.RECORDING, it.id) }

    else -> null
}

/**
 * Parts are split on "/" rather than ":" so the first-colon-only rule that show and playlist
 * keys live under — a playlist slug may contain a colon — never has to apply here. Relisten
 * slugs and UUIDs contain no slashes.
 */
fun parseRecordingId(raw: String): RecordingId? {
    val parts = raw.split('/')
    if (parts.size != 3 || parts.any { it.isEmpty() }) return null
    return RecordingId(parts[0], parts[1], parts[2])
}

private const val SHOW_PREFIX = "show:"
private const val PLAYLIST_PREFIX = "playlist:"
private const val RECORDING_PREFIX = "relisten:"
private const val LOCAL_PLAYLIST_PREFIX = "local-playlist:"
private const val YOUTUBE_PREFIX = "youtube:"
private const val YTLIST_PREFIX = "ytlist:"
private const val ARCHIVE_PREFIX = "archive:"
private const val M3U_PREFIX = "m3u:"

internal const val YOUTUBE_KEY_PREFIX = YOUTUBE_PREFIX
