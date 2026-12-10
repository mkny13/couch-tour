package dev.mike.couchtour

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.util.Log
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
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

// ListenBrainz (D386): counting rule, payload, persistent retry queue, HTTP client, plus the
// Android wiring (#1051): encrypted settings, the playback hook and the app-wide state the
// Settings screen and ListenBrainzWorker share.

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

// ------------------------------------------------------------------ Android wiring (#1051)

private const val LB_PREFS = "listenbrainz_auth"
private const val LB_KEY_TOKEN = "token"
private const val LB_KEY_ENABLED = "enabled"
private const val LB_KEY_VALIDATION = "last_validation"
private const val LB_QUEUE_FILE = "listenbrainz_queue.json"

/**
 * The user's ListenBrainz token, the on/off switch and the last "Test" result, in their own
 * encrypted prefs file so the token never shares a file (or a backup rule) with anything
 * else. Keystore failures follow [TokenStore]: a permanently invalidated key wipes the file,
 * anything else keeps values in memory for this launch without deleting what's on disk.
 */
class ListenBrainzSettings internal constructor(private val prefs: SharedPreferences?) {

    constructor(context: Context) : this(openPrefs(context))

    private var memoryToken: String? = null
    private var memoryEnabled = false
    private var memoryValidation: String? = null

    var token: String?
        get() = prefs?.getString(LB_KEY_TOKEN, null) ?: memoryToken
        set(value) {
            val v = value?.trim()?.takeIf { it.isNotEmpty() }
            memoryToken = v
            prefs?.edit()?.apply { if (v == null) remove(LB_KEY_TOKEN) else putString(LB_KEY_TOKEN, v) }?.apply()
        }

    /** Off by default: nothing is sent until the user turns it on. */
    var enabled: Boolean
        get() = prefs?.getBoolean(LB_KEY_ENABLED, memoryEnabled) ?: memoryEnabled
        set(value) {
            memoryEnabled = value
            prefs?.edit()?.putBoolean(LB_KEY_ENABLED, value)?.apply()
        }

    /** Display text of the last validation ("Valid for <user>" / "Invalid token"), or null. */
    var lastValidation: String?
        get() = prefs?.getString(LB_KEY_VALIDATION, null) ?: memoryValidation
        set(value) {
            memoryValidation = value
            prefs?.edit()?.apply { if (value == null) remove(LB_KEY_VALIDATION) else putString(LB_KEY_VALIDATION, value) }?.apply()
        }

    companion object {
        private fun openPrefs(context: Context): SharedPreferences? = try {
            open(context)
        } catch (e: KeyPermanentlyInvalidatedException) {
            Log.w("ListenBrainz", "Keystore key permanently invalidated, wiping and retrying", e)
            context.deleteSharedPreferences(LB_PREFS)
            try {
                open(context)
            } catch (e2: Exception) {
                Log.w("ListenBrainz", "Encrypted prefs unavailable after wipe, token will not persist", e2)
                null
            }
        } catch (e: Exception) {
            Log.w("ListenBrainz", "Encrypted prefs unavailable, token will not persist this launch", e)
            null
        }

        @Suppress("DEPRECATION")
        private fun open(context: Context): SharedPreferences {
            val masterKey = MasterKey.Builder(context)
                .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
                .build()
            return EncryptedSharedPreferences.create(
                context,
                LB_PREFS,
                masterKey,
                EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
                EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
            )
        }
    }
}

fun tokenCheckText(check: TokenCheck): String = when (check) {
    is TokenCheck.Valid -> "Valid for ${check.userName}"
    TokenCheck.Invalid -> "Invalid token"
    is TokenCheck.Failed -> "Couldn't reach ListenBrainz (${check.message})"
}

/** App-wide ListenBrainz state: settings, the queue, and flows for the Settings screen. */
object ListenBrainz {
    lateinit var settings: ListenBrainzSettings
        private set
    lateinit var queue: ListenQueue
        private set
    @Volatile internal var client: ListenBrainzClient = ListenBrainzClient()

    private val _enabled = MutableStateFlow(false)
    val enabled: StateFlow<Boolean> = _enabled.asStateFlow()
    private val _hasToken = MutableStateFlow(false)
    val hasToken: StateFlow<Boolean> = _hasToken.asStateFlow()
    private val _validation = MutableStateFlow<String?>(null)
    val validation: StateFlow<String?> = _validation.asStateFlow()
    private val _pending = MutableStateFlow(0)
    val pending: StateFlow<Int> = _pending.asStateFlow()

    val isInitialized: Boolean get() = this::settings.isInitialized

    fun init(context: Context) {
        install(
            ListenBrainzSettings(context),
            ListenQueue(File(context.filesDir, LB_QUEUE_FILE)),
        )
        // Plays recorded offline in an earlier launch go out as soon as there's a network.
        if (canSend() && queue.size() > 0) ListenBrainzWorker.enqueue(context)
    }

    internal fun install(settings: ListenBrainzSettings, queue: ListenQueue, client: ListenBrainzClient = this.client) {
        this.settings = settings
        this.queue = queue
        this.client = client
        refresh()
    }

    fun refresh() {
        if (!isInitialized) return
        _enabled.value = settings.enabled
        _hasToken.value = settings.token != null
        _validation.value = settings.lastValidation
        _pending.value = queue.size()
    }

    fun canSend(): Boolean = isInitialized && settings.enabled && settings.token != null

    fun setEnabled(context: Context, on: Boolean) {
        settings.enabled = on
        refresh()
        if (canSend() && queue.size() > 0) ListenBrainzWorker.enqueue(context)
    }

    fun setToken(context: Context, token: String?) {
        settings.token = token
        settings.lastValidation = null
        refresh()
        if (canSend() && queue.size() > 0) ListenBrainzWorker.enqueue(context)
    }

    /** Enqueues [listen] and schedules a drain, only while the feature is on with a token. */
    fun record(context: Context, listen: PendingListen): Boolean {
        if (!canSend()) return false
        val added = queue.enqueue(listen)
        refresh()
        ListenBrainzWorker.enqueue(context)
        return added
    }

    suspend fun testToken(): TokenCheck {
        val token = settings.token ?: return TokenCheck.Invalid
        val result = withContext(Dispatchers.IO) { client.validateToken(token) }
        if (result !is TokenCheck.Failed) settings.lastValidation = tokenCheckText(result)
        refresh()
        return result
    }

    internal fun markTokenInvalid() {
        settings.lastValidation = tokenCheckText(TokenCheck.Invalid)
        refresh()
    }
}

/** Maps [Keys.BACKEND] to the `source` label and `music_service_name` sent with a listen. */
internal fun listenSourceLabels(backend: String?): Pair<String, String?> = when (backend ?: "phishin") {
    "phishin" -> "phish.in" to "phish.in"
    "relisten" -> "Relisten" to "relisten.net"
    "youtube" -> "YouTube" to "youtube.com"
    "archive" -> "Internet Archive" to "archive.org"
    else -> backend.orEmpty() to null
}

internal fun listenTrackInfo(item: MediaItem, clientVersion: String): ListenTrackInfo? {
    val md = item.mediaMetadata
    val extras = md.extras
    val title = md.title?.toString()?.takeIf { it.isNotBlank() } ?: return null
    val artist = extras?.getString(Keys.ARTIST_NAME)?.takeIf { it.isNotBlank() }
        ?: md.artist?.toString()?.takeIf { it.isNotBlank() }
        ?: return null
    val (source, service) = listenSourceLabels(extras?.getString(Keys.BACKEND))
    return ListenTrackInfo(
        id = extras?.getString(Keys.TRACK_ID) ?: extras?.getString(Keys.QUEUE_KEY) ?: item.mediaId,
        artistName = artist,
        trackName = title,
        showDate = extras?.getString(Keys.SHOW_DATE),
        venue = extras?.getString(Keys.VENUE_NAME),
        source = source,
        durationMs = extras?.getLong(Keys.DURATION_MS, 0L)?.takeIf { it > 0 },
        trackNumber = extras?.getInt(Keys.TRACK_POSITION, 0)?.takeIf { it > 0 },
        musicServiceName = service,
        clientVersion = clientVersion,
    )
}

/**
 * Feeds [PlaybackService]'s player events into a [ListenTracker]. Kept out of the service so
 * the timing can be driven with a fake clock. A transition to the item that's already being
 * tracked is a cast handoff or a queue reload, not a new play (D67), unless the player says
 * it's a repeat. Call on the main thread.
 */
class ListenBrainzScrobbler(
    private val elapsedMs: () -> Long,
    private val epochSec: () -> Long,
    private val clientVersion: String,
    private val sink: (PendingListen) -> Unit,
) {
    private val tracker = ListenTracker()
    private var currentId: String? = null
    private var playing = false

    fun onMediaItemTransition(item: MediaItem?, reason: Int, isPlaying: Boolean) {
        val info = item?.let { listenTrackInfo(it, clientVersion) }
        if (info != null && info.id == currentId && reason != Player.MEDIA_ITEM_TRANSITION_REASON_REPEAT) return
        // Credit the outgoing track with the time since the last tick before switching.
        tick(playing)
        if (info == null) {
            tracker.onTrackEnded()
            currentId = null
        } else {
            tracker.onTrackStarted(info, epochSec())
            currentId = info.id
        }
        playing = isPlaying
        tick(isPlaying)
    }

    fun onIsPlayingChanged(isPlaying: Boolean) {
        // A pause first banks the time played since the last tick, then stops the clock.
        if (playing && !isPlaying) tick(true)
        playing = isPlaying
        tick(isPlaying)
    }

    /** The service's periodic tick while playing. */
    fun onTick(isPlaying: Boolean) {
        playing = isPlaying
        tick(isPlaying)
    }

    private fun tick(isPlaying: Boolean) {
        tracker.onTick(isPlaying, elapsedMs())?.let(sink)
    }
}
