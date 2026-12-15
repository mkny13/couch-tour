package dev.mike.couchtour

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import java.net.URI
import java.net.URLEncoder
import java.util.concurrent.TimeUnit

/**
 * Pure building blocks for playing a pasted archive.org item or M3U playlist (#878/#879).
 * No UI here; the rules are recorded in DECISIONS.md and mirrored by the macOS port.
 */
sealed interface ExternalSourceRef {
    data class Archive(val identifier: String) : ExternalSourceRef
    data class M3u(val url: String) : ExternalSourceRef
    data class YouTube(val ref: YouTubeRef) : ExternalSourceRef
}

/**
 * Parsed YouTube video or playlist URL (#1106, D388).
 */
sealed interface YouTubeRef {
    data class Video(val videoId: String) : YouTubeRef
    data class Playlist(val playlistId: String, val startVideoId: String? = null) : YouTubeRef
}

data class ExternalQueue(val title: String, val tracks: List<PlayableTrack>)

data class M3uResult(val entries: List<PlayableTrack>, val rejectedCount: Int)

/** An HLS (`#EXT-X-*` streaming) playlist: not a list of files, so it is refused whole. */
class UnsupportedPlaylistException(message: String) : Exception(message)

private val IDENTIFIER_RE = Regex("^[A-Za-z0-9._-]+$")

internal fun isValidArchiveIdentifier(id: String) = IDENTIFIER_RE.matches(id)

fun parseExternalSourceUrl(input: String): ExternalSourceRef? {
    parseYouTubeUrl(input)?.let { return ExternalSourceRef.YouTube(it) }
    val trimmed = input.trim()
    if (!trimmed.startsWith("https://", ignoreCase = true)) return null
    val uri = try { URI(trimmed) } catch (_: Exception) { return null }
    val host = uri.host?.lowercase() ?: return null
    val rawPath = uri.rawPath.orEmpty()
    if (host == "archive.org" || host == "www.archive.org") {
        val segments = rawPath.split('/').filter { it.isNotEmpty() }
        if (segments.size >= 2 && segments[0] == "details") {
            // Percent signs fail the identifier check on purpose: no decoding tricks.
            return segments[1].takeIf(::isValidArchiveIdentifier)?.let { ExternalSourceRef.Archive(it) }
        }
    }
    val lower = rawPath.lowercase()
    return if (lower.endsWith(".m3u") || lower.endsWith(".m3u8")) ExternalSourceRef.M3u(trimmed) else null
}

private val YOUTUBE_VIDEO_ID_RE = Regex("^[A-Za-z0-9_-]{11}$")
private val YOUTUBE_PLAYLIST_ID_RE = Regex("^[A-Za-z0-9_-]{2,64}$")
private val YOUTUBE_HOSTS = setOf(
    "youtube.com",
    "www.youtube.com",
    "m.youtube.com",
    "music.youtube.com",
)

internal fun isValidYouTubeVideoId(id: String): Boolean = YOUTUBE_VIDEO_ID_RE.matches(id)

internal fun isValidYouTubePlaylistId(id: String): Boolean =
    YOUTUBE_PLAYLIST_ID_RE.matches(id) && !id.startsWith("RD")

private fun rawQueryParams(rawQuery: String?): Map<String, String> {
    if (rawQuery.isNullOrEmpty()) return emptyMap()
    val result = LinkedHashMap<String, String>()
    for (part in rawQuery.split('&')) {
        if (part.isEmpty()) continue
        val eq = part.indexOf('=')
        val key = if (eq >= 0) part.substring(0, eq) else part
        val value = if (eq >= 0) part.substring(eq + 1) else ""
        result.putIfAbsent(key, value)
    }
    return result
}

fun parseYouTubeUrl(input: String): YouTubeRef? {
    val trimmed = input.trim()
    if (!trimmed.startsWith("https://", ignoreCase = true) || trimmed.any { it.isWhitespace() }) return null
    val uri = try { URI(trimmed) } catch (_: Exception) { return null }
    val host = uri.host?.lowercase() ?: return null
    val segments = uri.rawPath.orEmpty().split('/').filter { it.isNotEmpty() }

    if (host == "youtu.be") {
        if (segments.size != 1) return null
        return segments[0].takeIf(::isValidYouTubeVideoId)?.let { YouTubeRef.Video(it) }
    }

    if (host !in YOUTUBE_HOSTS) return null

    if (segments.size == 2 && (segments[0] == "shorts" || segments[0] == "live")) {
        return segments[1].takeIf(::isValidYouTubeVideoId)?.let { YouTubeRef.Video(it) }
    }

    if (segments.size != 1) return null
    val params = rawQueryParams(uri.rawQuery)

    return when (segments[0]) {
        "playlist" -> {
            val listId = params["list"] ?: return null
            listId.takeIf(::isValidYouTubePlaylistId)?.let { YouTubeRef.Playlist(it, null) }
        }
        "watch" -> {
            val listId = params["list"]
            val videoId = params["v"]
            if (listId.isNullOrEmpty() || listId.startsWith("RD")) {
                videoId?.takeIf(::isValidYouTubeVideoId)?.let { YouTubeRef.Video(it) }
            } else {
                if (!isValidYouTubePlaylistId(listId)) return null
                val startVideoId = if (videoId.isNullOrEmpty()) null
                else videoId.takeIf(::isValidYouTubeVideoId) ?: return null
                YouTubeRef.Playlist(listId, startVideoId)
            }
        }
        else -> null
    }
}

/** Same https check as [requireHttps]: relative, http:// and junk lines don't pass. */
private fun isHttpsUrl(s: String): Boolean {
    if (!s.startsWith("https://", ignoreCase = true) || s.any { it.isWhitespace() }) return false
    // java.net.URI rejects bad percent-escapes; an empty host (`https:///x`) parses but isn't playable.
    val uri = try { URI(s) } catch (_: Exception) { return false }
    return !uri.host.isNullOrEmpty()
}

/** D224: an archive.org `/download/…/x.mp3` has a sibling `x.png` waveform. */
private fun archiveWaveformUrl(url: String): String? =
    if (url.startsWith("https://", ignoreCase = true) && url.contains("archive.org/download/") && url.endsWith(".mp3")) {
        url.removeSuffix(".mp3") + ".png"
    } else null

private val PAIR_RE = Regex("s(\\d+)t(\\d+)\\.mp3$", RegexOption.IGNORE_CASE)

private fun parseLength(raw: String?): Long {
    val s = raw?.trim().orEmpty()
    if (s.isEmpty()) return 0
    val parts = s.split(':')
    if (parts.size > 3) return 0
    var seconds = 0.0
    for ((i, p) in parts.withIndex()) {
        val v = p.toDoubleOrNull() ?: return 0
        if (v < 0 || v.isNaN() || v.isInfinite()) return 0
        // Only the last component may carry a fraction.
        if (i < parts.lastIndex && p.contains('.')) return 0
        seconds = seconds * 60 + v
    }
    return Math.round(seconds * 1000)
}

private fun encodePathSegment(name: String) =
    URLEncoder.encode(name, "UTF-8").replace("+", "%20").replace("*", "%2A").replace("%7E", "~")

private fun JsonObject.str(key: String): String? = (this[key] as? JsonPrimitive)?.contentOrNull

fun parseArchiveMetadata(identifier: String, json: String): ExternalQueue {
    val root = Json.parseToJsonElement(json) as? JsonObject ?: return ExternalQueue(identifier, emptyList())
    val title = (root["metadata"] as? JsonObject)?.str("title")?.trim()?.takeIf { it.isNotEmpty() } ?: identifier
    val allFiles = (root["files"] as? JsonArray).orEmpty().mapNotNull { it as? JsonObject }
    val files = allFiles.filter { it.str("name")?.endsWith(".mp3", ignoreCase = true) == true }
    // Tracks stay MP3-led (ids key listening progress); a FLAC only adds the lossless URL (#1080).
    val flacNames = allFiles.mapNotNull { it.str("name") }.filter { it.endsWith(".flac", ignoreCase = true) }.toSet()
    val flacByStem = flacNames.sorted().groupBy { it.substringBeforeLast('.') }.mapValues { it.value.first() }
    fun flacFor(file: JsonObject): String? {
        file.str("original")?.takeIf { it in flacNames }?.let { return it }
        val stem = file.str("name")!!.substringBeforeLast('.')
        return flacByStem[if (stem.endsWith("_64kb", ignoreCase = true)) stem.dropLast(5) else stem]
    }

    // Drop lower-quality derivatives of the same source file, keeping the VBR one.
    val kept = files.groupBy { it.str("original") ?: it.str("name")!! }.values.flatMap { group ->
        if (group.size == 1) group
        else listOf(group.firstOrNull { it.str("format")?.contains("VBR", ignoreCase = true) == true } ?: group.first())
    }.let { k -> files.filter { it in k } }

    val pairs = kept.map { PAIR_RE.find(it.str("name")!!)?.let { m -> m.groupValues[1].toInt() to m.groupValues[2].toInt() } }
    val allPaired = kept.isNotEmpty() && pairs.all { it != null }
    val ordered = if (allPaired) {
        kept.indices.sortedWith(compareBy({ pairs[it]!!.first }, { pairs[it]!!.second })).map { kept[it] to pairs[it] }
    } else {
        kept.sortedWith(compareBy({ it.str("track")?.trim()?.toIntOrNull() ?: Int.MAX_VALUE }, { it.str("name")!! }))
            .map { it to null }
    }

    val tracks = ordered.mapIndexed { index, (file, pair) ->
        val name = file.str("name")!!
        val url = "https://archive.org/download/$identifier/${encodePathSegment(name)}"
        PlayableTrack(
            id = "archive:$identifier/$name",
            title = file.str("title")?.trim()?.takeIf { it.isNotEmpty() } ?: name.dropLast(".mp3".length),
            setName = pair?.let { "Set ${it.first}" } ?: "",
            position = index,
            durationMs = parseLength(file.str("length")),
            url = url,
            flacUrl = flacFor(file)?.let { "https://archive.org/download/$identifier/${encodePathSegment(it)}" },
            waveformUrl = archiveWaveformUrl(url),
            // Compilations like mistletapes2026 name the performer per file, not in the title (#1081).
            artist = file.str("artist")?.trim()?.takeIf { it.isNotEmpty() }
                ?: file.str("creator")?.trim()?.takeIf { it.isNotEmpty() },
        )
    }
    return ExternalQueue(title, tracks)
}

/**
 * [playlistUrl] only feeds the stable track ids (`m3u:<hash>/<index>`); parsing itself doesn't
 * depend on it.
 */
fun parseM3u(text: String, playlistUrl: String = ""): M3uResult {
    val lines = text.removePrefix("﻿").lines().map { it.trim() }
    if (lines.any { it.startsWith("#EXT-X-TARGETDURATION") || it.startsWith("#EXT-X-STREAM-INF") }) {
        throw UnsupportedPlaylistException("HLS streaming playlists are not supported")
    }
    val hash = sha256Hex(playlistUrl.trim())
    val entries = mutableListOf<PlayableTrack>()
    var rejected = 0
    var pendingMs = 0L
    var pendingLabel: String? = null
    for (line in lines) {
        if (line.isEmpty()) continue
        if (line.startsWith("#")) {
            if (line.startsWith("#EXTINF:", ignoreCase = true)) {
                val body = line.substring("#EXTINF:".length)
                val secs = body.substringBefore(',').trim().toDoubleOrNull()
                pendingMs = if (secs != null && secs > 0 && secs.isFinite()) Math.round(secs * 1000) else 0
                pendingLabel = if (body.contains(',')) body.substringAfter(',').trim().takeIf { it.isNotEmpty() } else null
            }
            continue
        }
        if (isHttpsUrl(line)) {
            val index = entries.size
            val split = pendingLabel?.let(::splitArtistTitle)
            entries += PlayableTrack(
                id = "m3u:$hash/$index",
                title = split?.second ?: pendingLabel ?: titleFromUrl(line),
                artist = split?.first,
                position = index,
                durationMs = pendingMs,
                url = line,
                waveformUrl = archiveWaveformUrl(line),
            )
        } else {
            rejected++
        }
        pendingMs = 0
        pendingLabel = null
    }
    return M3uResult(entries, rejected)
}

private fun titleFromUrl(url: String): String {
    val path = try { URI(url).path.orEmpty() } catch (_: Exception) { url.substringBefore('?').substringBefore('#') }
    val last = path.trimEnd('/').substringAfterLast('/')
    return last.substringBeforeLast('.', last).ifEmpty { last }
}

/** A var only so tests can point the https-only fetches at a local server. */
internal var externalHttpClient: OkHttpClient = OkHttpClient.Builder()
    .connectTimeout(15, TimeUnit.SECONDS)
    .readTimeout(30, TimeUnit.SECONDS)
    .build()

private object ExternalHttp {
    suspend fun get(url: String): String = withContext(Dispatchers.IO) {
        externalHttpClient.newCall(Request.Builder().url(url).build()).execute().use { resp ->
            if (!resp.isSuccessful) throw ApiException("HTTP ${resp.code}", resp.code)
            resp.body?.string() ?: throw ApiException("Empty response")
        }
    }
}

suspend fun fetchArchiveItem(identifier: String): ExternalQueue {
    require(isValidArchiveIdentifier(identifier)) { "Invalid archive.org identifier" }
    return parseArchiveMetadata(identifier, ExternalHttp.get("https://archive.org/metadata/$identifier"))
}

suspend fun fetchM3u(url: String): M3uResult {
    val trimmed = url.trim()
    require(isHttpsUrl(trimmed)) { "Playlist URL must be https" }
    return parseM3u(ExternalHttp.get(trimmed), trimmed)
}
