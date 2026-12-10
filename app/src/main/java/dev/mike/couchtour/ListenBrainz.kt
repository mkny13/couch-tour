package dev.mike.couchtour

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.util.Log
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.File
import java.io.IOException

// ListenBrainz core (D386): counting rule, payload, persistent retry queue, HTTP client.
// Pure logic; nothing here is wired to playback or settings yet.

const val LISTEN_THRESHOLD_MS = 30_000L
const val LISTEN_QUEUE_CAP = 5_000
const val LISTEN_IMPORT_BATCH = 100
const val LISTEN_BACKOFF_BASE_MS = 30_000L
const val LISTEN_BACKOFF_MAX_MS = 3_600_000L
const val LISTENBRAINZ_BASE_URL = "https://api.listenbrainz.org"

/** One counted play, ready to submit. [id] is `<queueKey or track id>|<listenedAt>`. */
@Serializable
data class PendingListen(
    val id: String,
    val listenedAt: Long,
    val artistName: String,
    val trackName: String,
    val releaseName: String,
    val source: String,
    val showDate: String? = null,
    val durationMs: Long? = null,
    val trackNumber: Int? = null,
    val musicServiceName: String? = null,
    val clientVersion: String = "",
)

/** Metadata the tracker copies into the listen it emits. [id] is the queue key or track id. */
data class ListenTrackInfo(
    val id: String,
    val artistName: String,
    val trackName: String,
    val showDate: String?,
    val venue: String?,
    val source: String,
    val durationMs: Long? = null,
    val trackNumber: Int? = null,
    val musicServiceName: String? = null,
    val clientVersion: String = "",
)

/**
 * Counts a play once accumulated *played* time reaches 30 s. Time is summed between
 * consecutive ticks that were both playing, so seeks add nothing and pauses stop the
 * clock (D47's approach). Emits at most one listen per [onTrackStarted]; a repeat play
 * calls [onTrackStarted] again and counts again. Tracks known to be shorter than 30 s
 * never count. Not thread-safe: feed it from one thread.
 */
class ListenTracker {
    private var info: ListenTrackInfo? = null
    private var startedAtEpochSec = 0L
    private var accumulatedMs = 0L
    private var lastTickMs: Long? = null
    private var emitted = false

    fun onTrackStarted(track: ListenTrackInfo, startedAtEpochSec: Long) {
        info = track
        this.startedAtEpochSec = startedAtEpochSec
        accumulatedMs = 0
        lastTickMs = null
        emitted = false
    }

    /** Returns the listen the first time the threshold is crossed, else null. */
    fun onTick(isPlaying: Boolean, nowElapsedMs: Long): PendingListen? {
        val track = info ?: return null
        val last = lastTickMs
        lastTickMs = if (isPlaying) nowElapsedMs else null
        if (!isPlaying || last == null || emitted) return null
        accumulatedMs += (nowElapsedMs - last).coerceAtLeast(0)
        if (accumulatedMs < LISTEN_THRESHOLD_MS) return null
        if (track.durationMs != null && track.durationMs < LISTEN_THRESHOLD_MS) return null
        emitted = true
        return PendingListen(
            id = "${track.id}|$startedAtEpochSec",
            listenedAt = startedAtEpochSec,
            artistName = track.artistName,
            trackName = track.trackName,
            releaseName = listOfNotNull(track.showDate, track.venue?.takeIf { it.isNotBlank() })
                .joinToString(" "),
            source = track.source,
            showDate = track.showDate,
            durationMs = track.durationMs,
            trackNumber = track.trackNumber,
            musicServiceName = track.musicServiceName,
            clientVersion = track.clientVersion,
        )
    }

    fun onTrackEnded() {
        info = null
        accumulatedMs = 0
        lastTickMs = null
    }
}

fun buildSubmitPayload(listens: List<PendingListen>, listenType: String): String {
    val root = buildJsonObject {
        put("listen_type", listenType)
        put("payload", buildJsonArray {
            for (l in listens) add(buildJsonObject {
                put("listened_at", l.listenedAt)
                putJsonObject("track_metadata") {
                    put("artist_name", l.artistName)
                    put("track_name", l.trackName)
                    put("release_name", l.releaseName)
                    putJsonObject("additional_info") {
                        put("submission_client", "Couch Tour")
                        put("submission_client_version", l.clientVersion)
                        l.musicServiceName?.let { put("music_service_name", it) }
                        put("source", l.source)
                        l.showDate?.let { put("show_date", it) }
                        l.durationMs?.let { put("duration_ms", it) }
                        l.trackNumber?.let { put("tracknumber", it) }
                    }
                }
            })
        })
    }
    return root.toString()
}

/** JSON-file-backed queue (own file, no Room schema). Atomic writes; enqueue is idempotent. */
class ListenQueue(private val file: File, private val cap: Int = LISTEN_QUEUE_CAP) {
    private val json = Json { ignoreUnknownKeys = true }
    private val entries = ArrayList<PendingListen>()

    init {
        if (file.exists()) {
            runCatching { entries.addAll(json.decodeFromString<List<PendingListen>>(file.readText())) }
        }
    }

    @Synchronized fun size(): Int = entries.size

    @Synchronized fun enqueue(listen: PendingListen): Boolean {
        if (entries.any { it.id == listen.id }) return false
        entries.add(listen)
        while (entries.size > cap) entries.removeAt(0)
        persist()
        return true
    }

    @Synchronized fun peekBatch(max: Int): List<PendingListen> = entries.take(max)

    @Synchronized fun remove(ids: Collection<String>) {
        if (entries.removeAll { it.id in ids }) persist()
    }

    private fun persist() {
        val tmp = File(file.parentFile, file.name + ".tmp")
        tmp.writeText(json.encodeToString(entries.toList()))
        if (!tmp.renameTo(file)) {
            // renameTo can refuse to replace on some filesystems; fall back to delete+rename.
            file.delete()
            if (!tmp.renameTo(file)) throw IOException("could not replace ${file.name}")
        }
    }
}

sealed interface SubmitResult {
    data object Ok : SubmitResult
    data class Retry(val afterMs: Long) : SubmitResult
    data object Unauthorized : SubmitResult
    data class Rejected(val code: Int) : SubmitResult
}

sealed interface TokenCheck {
    data class Valid(val userName: String) : TokenCheck
    data object Invalid : TokenCheck
    data class Failed(val message: String) : TokenCheck
}

class ListenBrainzClient(
    private val baseUrl: String = LISTENBRAINZ_BASE_URL,
    private val okHttp: OkHttpClient = OkHttpClient(),
) {
    /** Blocking; call off the main thread. */
    fun submit(token: String, payload: String): SubmitResult {
        val req = Request.Builder()
            .url("${baseUrl.trimEnd('/')}/1/submit-listens")
            .header("Authorization", "Token $token")
            .post(payload.toRequestBody("application/json".toMediaType()))
            .build()
        return try {
            okHttp.newCall(req).execute().use { r ->
                when {
                    r.code == 200 -> SubmitResult.Ok
                    r.code == 401 -> SubmitResult.Unauthorized
                    r.code == 429 -> SubmitResult.Retry(
                        (r.header("Retry-After")?.trim()?.toLongOrNull() ?: 0L).coerceAtLeast(0) * 1000
                    )
                    r.code >= 500 -> SubmitResult.Retry(0)
                    else -> SubmitResult.Rejected(r.code)
                }
            }
        } catch (e: IOException) {
            SubmitResult.Retry(0)
        }
    }

    fun validateToken(token: String): TokenCheck {
        val req = Request.Builder()
            .url("${baseUrl.trimEnd('/')}/1/validate-token")
            .header("Authorization", "Token $token")
            .get()
            .build()
        return try {
            okHttp.newCall(req).execute().use { r ->
                val body = r.body?.string().orEmpty()
                if (!r.isSuccessful) return@use TokenCheck.Invalid
                val obj = runCatching { Json.parseToJsonElement(body).jsonObject }.getOrNull()
                    ?: return@use TokenCheck.Failed("unreadable response")
                val valid = obj["valid"]?.jsonPrimitive?.contentOrNull == "true"
                val user = obj["user_name"]?.jsonPrimitive?.contentOrNull
                if (valid && user != null) TokenCheck.Valid(user) else TokenCheck.Invalid
            }
        } catch (e: IOException) {
            TokenCheck.Failed(e.javaClass.simpleName)
        }
    }
}

data class DrainOutcome(
    val submitted: Int,
    val tokenInvalid: Boolean,
    /** Delay before the next attempt; 0 means the queue is empty / nothing to retry. */
    val nextDelayMs: Long,
)

fun nextBackoffMs(previousMs: Long): Long =
    if (previousMs <= 0) LISTEN_BACKOFF_BASE_MS else minOf(previousMs * 2, LISTEN_BACKOFF_MAX_MS)

/**
 * Submits queued listens until empty or a retryable failure. [previousBackoffMs] is the
 * delay returned by the last failed drain (0 after a success). Never logs the token.
 */
fun drainOnce(
    queue: ListenQueue,
    client: ListenBrainzClient,
    token: String,
    previousBackoffMs: Long = 0,
    log: (String) -> Unit = {},
): DrainOutcome {
    var submitted = 0
    while (true) {
        val batch = queue.peekBatch(LISTEN_IMPORT_BATCH)
        if (batch.isEmpty()) return DrainOutcome(submitted, false, 0)
        val type = if (batch.size == 1) "single" else "import"
        when (val r = client.submit(token, buildSubmitPayload(batch, type))) {
            SubmitResult.Ok -> {
                queue.remove(batch.map { it.id })
                submitted += batch.size
            }
            is SubmitResult.Retry -> {
                val delay = maxOf(nextBackoffMs(previousBackoffMs), r.afterMs)
                return DrainOutcome(submitted, false, delay)
            }
            SubmitResult.Unauthorized -> return DrainOutcome(submitted, true, 0)
            is SubmitResult.Rejected -> {
                if (batch.size == 1) {
                    log("ListenBrainz rejected listen ${batch[0].id} with HTTP ${r.code}; dropped")
                    queue.remove(listOf(batch[0].id))
                } else {
                    // One bad entry would poison the whole import; find it one by one.
                    for (l in batch) {
                        when (val one = client.submit(token, buildSubmitPayload(listOf(l), "single"))) {
                            SubmitResult.Ok -> { queue.remove(listOf(l.id)); submitted++ }
                            is SubmitResult.Rejected -> {
                                log("ListenBrainz rejected listen ${l.id} with HTTP ${one.code}; dropped")
                                queue.remove(listOf(l.id))
                            }
                            is SubmitResult.Retry ->
                                return DrainOutcome(submitted, false, maxOf(nextBackoffMs(previousBackoffMs), one.afterMs))
                            SubmitResult.Unauthorized -> return DrainOutcome(submitted, true, 0)
                        }
                    }
                }
            }
        }
    }
}
