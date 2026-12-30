package dev.mike.couchtour

import android.content.Context
import androidx.core.content.edit
import android.content.SharedPreferences
import android.os.Build
import android.util.Log
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.util.concurrent.TimeUnit

// ------------------------------------------------------------------- wire types
//
// Field names and shapes mirror sync/src/types.ts's ProgressFields exactly — this is the
// contract both clients and the Worker share, not just a Kotlin convenience.

@Serializable
data class SyncProgressWire(
    val queueKey: String,
    val title: String,
    val subtitle: String,
    val artUrl: String? = null,
    val trackIndex: Int,
    val positionMs: Long,
    val trackTitle: String,
    val updatedAt: Long,
    val finished: Boolean,
    val dismissed: Boolean,
    val artist: String,
    val deletedAt: Long? = null,
)

@Serializable
data class SyncFavoriteArtistWire(
    val artistKey: String,
    val updatedAt: Long,
    val deletedAt: Long? = null,
)

/** Wire shape of a favorite show; `showKey` is `<artistKey>/<YYYY-MM-DD>` (#915). */
@Serializable
data class SyncFavoriteShowWire(
    val showKey: String,
    val artistKey: String,
    val artistName: String,
    val date: String,
    val venue: String? = null,
    val location: String? = null,
    val updatedAt: Long,
    val deletedAt: Long? = null,
)

/** Wire shape of a liked track (#972); `trackKey` is [LikedTrackRef.id]. */
@Serializable
data class SyncLikedTrackWire(
    val trackKey: String,
    val backend: String,
    val title: String = "",
    val showDate: String = "",
    val artistName: String = "",
    val artistSlug: String? = null,
    val recordingId: String? = null,
    val venueName: String? = null,
    val durationMs: Long = 0,
    val artUrl: String? = null,
    val streamUrl: String? = null,
    val sourceUrl: String? = null,
    val sourceTitle: String? = null,
    val likedAt: Long = 0,
    val updatedAt: Long,
    val deletedAt: Long? = null,
)

/**
 * Wire shape of an opened archive.org item or M3U (#1087); mirrors `ExternalSourceFields` in
 * sync/src/types.ts. Syncing it is what lets another device turn an `m3u:<sha256>` progress key
 * back into its URL — the key stays a hash so a tokenised URL never lands in keys or logs.
 */
@Serializable
data class SyncExternalSourceWire(
    val queueKey: String,
    val kind: String,
    val value: String,
    val title: String = "",
    val saved: Boolean = false,
    val addedAt: Long = 0,
    val updatedAt: Long,
    val deletedAt: Long? = null,
)

@Serializable
private data class PairStartRequest(val deviceName: String, val platform: String)

@Serializable
data class PairStartResponse(
    val code: String,
    val expiresAt: Long,
    val deviceId: String? = null,
    val deviceToken: String? = null,
)

/**
 * Looked up server-side by the code alone (D127) — no separate pairing id, so the whole
 * thing is short enough for a human to type.
 */
@Serializable
private data class PairClaimRequest(
    val code: String,
    val deviceName: String,
    val platform: String,
)

@Serializable
data class PairClaimResponse(val deviceId: String, val deviceToken: String)

@Serializable
internal data class SyncRequest(
    val since: Long,
    val changes: List<SyncProgressWire>,
    val favoriteArtistChanges: List<SyncFavoriteArtistWire> = emptyList(),
    val favoriteShowChanges: List<SyncFavoriteShowWire> = emptyList(),
    val likedTrackChanges: List<SyncLikedTrackWire> = emptyList(),
    val externalSourceChanges: List<SyncExternalSourceWire> = emptyList(),
)

@Serializable
data class SyncResponse(
    val seq: Long,
    val changes: List<SyncProgressWire>,
    val favoriteArtistChanges: List<SyncFavoriteArtistWire> = emptyList(),
    val favoriteShowChanges: List<SyncFavoriteShowWire> = emptyList(),
    val likedTrackChanges: List<SyncLikedTrackWire> = emptyList(),
    val externalSourceChanges: List<SyncExternalSourceWire> = emptyList(),
    val skippedKeys: List<String> = emptyList(),
)

@Serializable
data class DeviceInfo(
    val deviceId: String,
    val name: String,
    val platform: String,
    val createdAt: Long,
    val lastSeenAt: Long?,
    val isSelf: Boolean,
)

@Serializable
private data class DevicesResponse(val devices: List<DeviceInfo>)

@Serializable
private data class ErrorResponse(val error: String = "")

class SyncException(message: String, val code: Int = 0) : Exception(message) {
    val unauthorized: Boolean get() = code == 401
    val gone: Boolean get() = code == 410
}

// ------------------------------------------------------------------------ network client

/**
 * Client for the sync backend (sync/, D119-D126) at
 * https://couch-tour-sync.mkastellec.workers.dev. Deliberately its own OkHttp client and
 * `Authorization: Bearer` scheme, separate from [PhishInApi]'s `X-Auth-Token` JWT — this is
 * an unrelated service with an unrelated identity.
 */
object SyncApi {
    internal val DEFAULT_BASE = "https://couch-tour-sync.mkastellec.workers.dev".toHttpUrl()

    /** Overridden by tests to point at a local mock server. */
    internal var baseUrl: HttpUrl = DEFAULT_BASE

    /**
     * Resolves and sets the base URL for sync traffic.
     * If an override is provided and valid, it takes precedence. Otherwise falls back to [defaultUrl].
     * If the resolved host differs from the issuing host of any currently stored token,
     * the token store is cleared to prevent cross-environment token replay.
     */
    fun applyConfiguredBaseUrl(
        defaultUrl: String = BuildConfig.SYNC_BASE_URL,
        override: String? = null,
        store: SyncTokenStore? = null,
        allowOverride: Boolean = BuildConfig.DEBUG,
    ): HttpUrl {
        val tokenStore = store ?: if (SyncSession.isStoreInitialized()) SyncSession.currentStore() else null
        // Release builds never honor an override, including one persisted by an earlier
        // vulnerable release (prefs survive an in-place update), so drop it.
        if (!allowOverride) {
            tokenStore?.baseUrlOverride = null
        } else if (override != null && override.isNotBlank()) {
            tokenStore?.baseUrlOverride = override
        }

        val activeOverride = if (allowOverride) tokenStore?.baseUrlOverride ?: override else null
        val parsedOverride = activeOverride?.takeIf { it.isNotBlank() }?.let { raw ->
            raw.toHttpUrlOrNull()
        }
        val target = parsedOverride ?: defaultUrl.toHttpUrl()
        baseUrl = target

        // A token with no recorded host predates host tracking, so it was issued by production.
        // Leave it unstamped: SyncSession.sync() compares it against DEFAULT_BASE and clears it
        // before any cross-host request, rather than replaying it at a staging override.

        return target
    }

    fun applyConfiguredBaseUrl(
        context: Context,
        defaultUrl: String = BuildConfig.SYNC_BASE_URL,
        override: String? = null,
        allowOverride: Boolean = BuildConfig.DEBUG,
    ): HttpUrl {
        val tokenStore = if (SyncSession.isStoreInitialized()) {
            SyncSession.currentStore()
        } else {
            SyncTokenStore(context.applicationContext)
        }
        return applyConfiguredBaseUrl(defaultUrl, override, tokenStore, allowOverride)
    }

    /**
     * Applies a sync base URL [override] from an intent extra, but only when [debug] is true.
     * Returns true if the override was accepted and applied, false if it was rejected.
     *
     * This gates intent-supplied URL overrides on [debug] so that release builds — whose
     * exported launcher Activity is reachable by any installed app — cannot be silently
     * redirected to a host an attacker controls (D323). Debug and beta builds (which set
     * BuildConfig.DEBUG=true) retain the override for switching between staging, production,
     * and local hosts. The existing URL validation and token-host change protections in
     * [applyConfiguredBaseUrl] remain intact and apply only when an override is accepted.
     */
    fun maybeApplyBaseUrlOverride(
        context: Context,
        override: String?,
        debug: Boolean = BuildConfig.DEBUG,
        store: SyncTokenStore? = null,
    ): Boolean {
        if (!debug || override == null || override.isBlank()) return false
        if (store != null) {
            applyConfiguredBaseUrl(override = override, store = store)
        } else {
            applyConfiguredBaseUrl(context, override = override)
        }
        return true
    }

    private val JSON_MEDIA = "application/json".toMediaType()
    private val http = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .eventListenerFactory { TimingEventListener("SyncApi") }
        .build()
    // encodeDefaults matters here in a way it doesn't for PhishInApi, which only ever decodes:
    // without it, kotlinx.serialization omits any property still equal to its default, so a row
    // with no artwork sent `artUrl`/`deletedAt` as absent keys rather than explicit nulls. The
    // server's D1 `.bind()` rejects `undefined`, so every push containing such a row 500'd —
    // which was every push, since artUrl is null for all Relisten rows.
    internal val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

    private fun path(vararg segments: String) =
        baseUrl.newBuilder().apply { segments.forEach { addPathSegment(it) } }

    private data class HttpResult(val code: Int, val body: String, val rotatedToken: String?)

    private suspend fun execute(request: Request): HttpResult = withContext(Dispatchers.IO) {
        http.newCall(request).execute().use { resp ->
            HttpResult(resp.code, resp.body?.string().orEmpty(), resp.header("X-Sync-Token-Rotated"))
        }
    }

    private fun Request.Builder.withToken(token: String?) = apply {
        header("Accept", "application/json")
        token?.let { header("Authorization", "Bearer $it") }
    }

    private suspend fun post(url: HttpUrl, payload: String, token: String? = null): HttpResult =
        execute(Request.Builder().url(url).withToken(token).post(payload.toRequestBody(JSON_MEDIA)).build())

    private suspend fun get(url: HttpUrl, token: String): HttpResult =
        execute(Request.Builder().url(url).withToken(token).build())

    private suspend fun delete(url: HttpUrl, token: String): HttpResult =
        execute(Request.Builder().url(url).withToken(token).delete().build())

    private fun HttpResult.orThrow(): HttpResult {
        if (code !in 200..299) {
            val message = runCatching { json.decodeFromString<ErrorResponse>(body).error }
                .getOrDefault("")
                .ifEmpty { "HTTP $code" }
            throw SyncException(message, code)
        }
        return this
    }

    suspend fun pairStart(deviceName: String, platform: String, existingToken: String?): PairStartResponse {
        val payload = json.encodeToString(PairStartRequest.serializer(), PairStartRequest(deviceName, platform))
        val result = post(path("pair", "start").build(), payload, existingToken).orThrow()
        return json.decodeFromString(result.body)
    }

    suspend fun pairClaim(code: String, deviceName: String, platform: String): PairClaimResponse {
        val payload = json.encodeToString(PairClaimRequest.serializer(), PairClaimRequest(code, deviceName, platform))
        val result = post(path("pair", "claim").build(), payload).orThrow()
        return json.decodeFromString(result.body)
    }

    /** The `String?` half of the pair is the rotated token header, when the server sent one. */
    suspend fun sync(
        token: String,
        since: Long,
        changes: List<SyncProgressWire>,
        favoriteArtistChanges: List<SyncFavoriteArtistWire> = emptyList(),
        favoriteShowChanges: List<SyncFavoriteShowWire> = emptyList(),
        likedTrackChanges: List<SyncLikedTrackWire> = emptyList(),
        externalSourceChanges: List<SyncExternalSourceWire> = emptyList(),
    ): Pair<SyncResponse, String?> {
        val payload = json.encodeToString(
            SyncRequest.serializer(),
            SyncRequest(since, changes, favoriteArtistChanges, favoriteShowChanges, likedTrackChanges, externalSourceChanges)
        )
        val result = post(path("sync").build(), payload, token).orThrow()
        return json.decodeFromString<SyncResponse>(result.body) to result.rotatedToken
    }

    /**
     * Files a bug report via the Worker's `POST /feedback` (#902). The sync token is optional:
     * pass it only when it was issued by the host being called, same rule as sync traffic.
     */
    suspend fun submitFeedback(payload: String, token: String?): FeedbackResult {
        val result = post(path("feedback").build(), payload, token).orThrow()
        return json.decodeFromString(result.body)
    }

    suspend fun devices(token: String): List<DeviceInfo> {
        val result = get(path("devices").build(), token).orThrow()
        return json.decodeFromString<DevicesResponse>(result.body).devices
    }

    suspend fun revokeDevice(token: String, deviceId: String) {
        delete(path("devices", deviceId).build(), token).orThrow()
    }
}

// --------------------------------------------------------------------------- token storage

private const val SYNC_PREFS = "couchtour_sync"
private const val KEY_DEVICE_TOKEN = "deviceToken"
private const val KEY_DEVICE_ID = "deviceId"
private const val KEY_TOKEN_HOST = "tokenHost"
private const val KEY_LAST_SEQ = "lastSeq"
private const val KEY_LAST_PUSH_WATERMARK = "lastPushWatermark"
private const val KEY_LAST_FAVORITES_PUSH_WATERMARK = "lastFavoritesPushWatermark"
private const val KEY_LAST_FAVORITE_SHOWS_PUSH_WATERMARK = "lastFavoriteShowsPushWatermark"
private const val KEY_LAST_LIKED_TRACKS_PUSH_WATERMARK = "lastLikedTracksPushWatermark"
private const val KEY_LAST_EXTERNAL_SOURCES_PUSH_WATERMARK = "lastExternalSourcesPushWatermark"
private const val KEY_LAST_SYNCED_AT = "lastSyncedAt"
private const val KEY_BASE_URL_OVERRIDE = "baseUrlOverride"

/**
 * Encrypted-at-rest storage for the sync device token — its own prefs file, deliberately NOT
 * [TokenStore]'s `phishin_auth`: signing out of phish.in must not unpair this device from
 * sync, and vice versa. Same fallback shape as [TokenStore] for the same reason: an
 * unrecoverable keystore degrades to in-memory-only rather than crashing the app.
 */
class SyncTokenStore(context: Context) {

    /**
     * True when the Keystore-backed prefs file couldn't be opened on the first try and had to
     * be wiped and recreated — the only way to recover write access once the master key an
     * existing file was encrypted under stops decrypting it (an OS/Keystore-level event, not
     * something the app or the user did). [SyncSession.init] surfaces this via [SyncSession
     * .lastError] rather than leaving it as a `Log.w` nobody sees: this is the same reset that
     * silently unpaired a real device (D173's bug report) with nothing on screen explaining
     * why the token was just gone.
     */
    var recoveredFromReset: Boolean = false
        private set

    private val prefs: SharedPreferences? = open(context) ?: run {
        recoveredFromReset = true
        context.deleteSharedPreferences(SYNC_PREFS)
        open(context)
    }

    private var memoryToken: String? = null
    private var memoryDeviceId: String? = null
    private var memoryTokenHost: String? = null
    private var memoryLastSeq: Long = 0L
    private var memoryLastPushWatermark: Long = 0L
    private var memoryLastFavoritesPushWatermark: Long = 0L
    private var memoryLastFavoriteShowsPushWatermark: Long = 0L
    private var memoryLastLikedTracksPushWatermark: Long = 0L
    private var memoryLastExternalSourcesPushWatermark: Long = 0L
    private var memoryLastSyncedAt: Long = 0L

    @Suppress("DEPRECATION")
    private fun open(context: Context): SharedPreferences? = try {
        val masterKey = MasterKey.Builder(context).setKeyScheme(MasterKey.KeyScheme.AES256_GCM).build()
        EncryptedSharedPreferences.create(
            context,
            SYNC_PREFS,
            masterKey,
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
        )
    } catch (e: Exception) {
        Log.w("SyncTokenStore", "Encrypted prefs unavailable, sync will not persist", e)
        null
    }

    var deviceToken: String?
        get() = prefs?.getString(KEY_DEVICE_TOKEN, null) ?: memoryToken
        set(value) {
            memoryToken = value
            prefs?.edit { if (value == null) remove(KEY_DEVICE_TOKEN) else putString(KEY_DEVICE_TOKEN, value) }
            if (value != null && tokenHost == null) {
                tokenHost = SyncApi.baseUrl.host
            }
        }

    var tokenHost: String?
        get() = prefs?.getString(KEY_TOKEN_HOST, null) ?: memoryTokenHost
        set(value) {
            memoryTokenHost = value
            prefs?.edit { if (value == null) remove(KEY_TOKEN_HOST) else putString(KEY_TOKEN_HOST, value) }
        }

    var baseUrlOverride: String?
        get() = prefs?.getString(KEY_BASE_URL_OVERRIDE, null)
        set(value) {
            prefs?.edit { if (value == null) remove(KEY_BASE_URL_OVERRIDE) else putString(KEY_BASE_URL_OVERRIDE, value) }
        }


    var deviceId: String?
        get() = prefs?.getString(KEY_DEVICE_ID, null) ?: memoryDeviceId
        set(value) {
            memoryDeviceId = value
            prefs?.edit { if (value == null) remove(KEY_DEVICE_ID) else putString(KEY_DEVICE_ID, value) }
        }

    /**
     * The pull cursor: the highest `seq` this device has already applied. Not sensitive, kept
     * here purely for convenience — same memory fallback as [deviceToken], so an unavailable
     * encrypted store costs an extra full pull next launch rather than every sync forgetting
     * its own cursor mid-process.
     */
    var lastSeq: Long
        get() = prefs?.getLong(KEY_LAST_SEQ, 0L) ?: memoryLastSeq
        set(value) {
            memoryLastSeq = value
            prefs?.edit { putLong(KEY_LAST_SEQ, value) }
        }

    /** The push watermark: the highest local `updatedAt` already sent to the server. */
    var lastPushWatermark: Long
        get() = prefs?.getLong(KEY_LAST_PUSH_WATERMARK, 0L) ?: memoryLastPushWatermark
        set(value) {
            memoryLastPushWatermark = value
            prefs?.edit { putLong(KEY_LAST_PUSH_WATERMARK, value) }
        }

    /** The push watermark for [Favorites.changedSince]. */
    var lastFavoritesPushWatermark: Long
        get() = prefs?.getLong(KEY_LAST_FAVORITES_PUSH_WATERMARK, 0L) ?: memoryLastFavoritesPushWatermark
        set(value) {
            memoryLastFavoritesPushWatermark = value
            prefs?.edit()?.putLong(KEY_LAST_FAVORITES_PUSH_WATERMARK, value)?.apply()
        }

    /** The push watermark for [FavoriteShows.changedSince]. */
    var lastFavoriteShowsPushWatermark: Long
        get() = prefs?.getLong(KEY_LAST_FAVORITE_SHOWS_PUSH_WATERMARK, 0L) ?: memoryLastFavoriteShowsPushWatermark
        set(value) {
            memoryLastFavoriteShowsPushWatermark = value
            prefs?.edit()?.putLong(KEY_LAST_FAVORITE_SHOWS_PUSH_WATERMARK, value)?.apply()
        }

    /** The push watermark for [LikedTracks.changedSince]. */
    var lastLikedTracksPushWatermark: Long
        get() = prefs?.getLong(KEY_LAST_LIKED_TRACKS_PUSH_WATERMARK, 0L) ?: memoryLastLikedTracksPushWatermark
        set(value) {
            memoryLastLikedTracksPushWatermark = value
            prefs?.edit()?.putLong(KEY_LAST_LIKED_TRACKS_PUSH_WATERMARK, value)?.apply()
        }

    /** The push watermark for [ExternalSourcesStore.changedSince]. */
    var lastExternalSourcesPushWatermark: Long
        get() = prefs?.getLong(KEY_LAST_EXTERNAL_SOURCES_PUSH_WATERMARK, 0L) ?: memoryLastExternalSourcesPushWatermark
        set(value) {
            memoryLastExternalSourcesPushWatermark = value
            prefs?.edit()?.putLong(KEY_LAST_EXTERNAL_SOURCES_PUSH_WATERMARK, value)?.apply()
        }

    /** Wall-clock time of the last successful sync round trip, for the "Last synced" UI. 0
     *  means never. */
    var lastSyncedAt: Long
        get() = prefs?.getLong(KEY_LAST_SYNCED_AT, 0L) ?: memoryLastSyncedAt
        set(value) {
            memoryLastSyncedAt = value
            prefs?.edit { putLong(KEY_LAST_SYNCED_AT, value) }
        }

    fun clear() {
        memoryToken = null
        memoryDeviceId = null
        memoryTokenHost = null
        memoryLastSeq = 0L
        memoryLastPushWatermark = 0L
        memoryLastFavoritesPushWatermark = 0L
        memoryLastFavoriteShowsPushWatermark = 0L
        memoryLastLikedTracksPushWatermark = 0L
        memoryLastExternalSourcesPushWatermark = 0L
        memoryLastSyncedAt = 0L
        prefs?.edit { clear() }
    }
}

// ---------------------------------------------------------------------------- orchestration

/**
 * Pairing and the push/pull sync cycle. A device with no stored token is simply unpaired —
 * [sync] is then a no-op, not an error, so it's always safe to call from a launch hook or a
 * periodic job without checking [paired] first.
 */
object SyncSession {

    private lateinit var store: SyncTokenStore
    private var appContext: Context? = null
    private var resumeCache: ResumeCache? = null

    private val _paired = MutableStateFlow(false)
    val paired: StateFlow<Boolean> = _paired.asStateFlow()

    private val _syncing = MutableStateFlow(false)
    val syncing: StateFlow<Boolean> = _syncing.asStateFlow()

    private val _lastSyncedAt = MutableStateFlow(0L)
    val lastSyncedAt: StateFlow<Long> = _lastSyncedAt.asStateFlow()

    /**
     * The most recent sync failure, or null if the last attempt succeeded (or none has run
     * yet). Every path that used to fail silently — the periodic worker, the debounced push,
     * an auto-unlink on a 401 — updates this, so a device that's stopped actually syncing says
     * so instead of just quietly not doing anything (D172's Continue Listening bug turned out
     * to be one symptom of exactly this: a device whose token had gone bad kept reporting
     * nothing was wrong).
     */
    private val _lastError = MutableStateFlow<String?>(null)
    val lastError: StateFlow<String?> = _lastError.asStateFlow()

    /**
     * The most-recent live (non-deleted, non-finished, non-dismissed) progress row pulled by a
     * successful sync, or null if none has been pulled yet. The player layer observes this so a
     * pull that brings a newer position/show can refresh Now Playing — Home's In Progress list
     * already updates via `progressDao.put`, but the player bar never heard about the pull.
     * Only the latest pulled row is kept: an older value is overwritten, and the idle/newer
     * policy in [PlayerViewModel.applyRemoteProgressIfIdle] guards against yanking active
     * playback or rewinding a loaded queue.
     */
    private val _lastPulledProgress = MutableStateFlow<Progress?>(null)
    val lastPulledProgress: StateFlow<Progress?> = _lastPulledProgress.asStateFlow()

    /** Clears a stale error message after a deliberate, unrelated state change — e.g. the user
     *  tapping "unlink" themselves shouldn't leave an old "was revoked" message on screen. */
    fun clearError() {
        _lastError.value = null
    }

    internal fun isStoreInitialized(): Boolean = this::store.isInitialized
    internal fun currentStore(): SyncTokenStore = store
    internal fun updatePairedFromStore() {
        if (this::store.isInitialized) {
            _paired.value = store.deviceToken != null
            _lastSyncedAt.value = store.lastSyncedAt
        }
    }

    fun init(context: Context) {
        val app = context.applicationContext
        appContext = app
        store = SyncTokenStore(app)
        resumeCache = CouchTourApp.resumeCache(app)
        _paired.value = store.deviceToken != null
        _lastSyncedAt.value = store.lastSyncedAt
        if (store.recoveredFromReset) {
            _lastError.value = "This device's secure storage was reset by the system — if " +
                "sync was paired, you'll need to pair it again."
            DiagnosticsLog.log("sync.error", DiagnosticsLog.Level.WARN, "code" to "other")
        }
    }

    /**
     * Bootstraps a new group if unpaired, or mints a fresh code inside the existing group if
     * already paired (adding a further device). Either way, returns the code to show.
     */
    suspend fun startPairing(): PairStartResponse {
        val response = SyncApi.pairStart(Build.MODEL, "android", store.deviceToken)
        if (response.deviceToken != null && response.deviceId != null) {
            store.tokenHost = SyncApi.baseUrl.host
            store.deviceToken = response.deviceToken
            store.deviceId = response.deviceId
            _paired.value = true
        }
        return response
    }

    /**
     * Claims a code shown on another device, joining its group. Callers should follow this
     * with a [sync] — pairing that leaves both sides looking empty until some later timer
     * fires reads as "it didn't work", which is exactly how this landed the first time.
     */
    suspend fun claimPairing(code: String) {
        val response = SyncApi.pairClaim(code, Build.MODEL, "android")
        store.tokenHost = SyncApi.baseUrl.host
        store.deviceToken = response.deviceToken
        store.deviceId = response.deviceId
        store.lastSeq = 0
        store.lastPushWatermark = 0
        store.lastFavoritesPushWatermark = 0
        store.lastFavoriteShowsPushWatermark = 0
        store.lastLikedTracksPushWatermark = 0
        store.lastExternalSourcesPushWatermark = 0
        _paired.value = true
    }

    suspend fun devices(): List<DeviceInfo> {
        val token = store.deviceToken ?: return emptyList()
        return SyncApi.devices(token)
    }

    /** Revokes any device in the group, including this one, from the settings screen. */
    suspend fun revoke(deviceId: String) {
        val token = store.deviceToken ?: return
        SyncApi.revokeDevice(token, deviceId)
        if (deviceId == store.deviceId) unlink()
    }

    /** Wipes local pairing state without contacting the server — "unlink this device". */
    fun unlink() {
        store.clear()
        _paired.value = false
        _lastSyncedAt.value = 0L
        // A pulled row from the account we just left must not re-apply to Now Playing later.
        _lastPulledProgress.value = null
    }

    private data class SyncOnceResult(
        val pushedProgress: Int,
        val pushedFavorites: Int,
        val pulledProgress: Int,
        val pulledFavorites: Int,
        val pushedFavoriteShows: Int,
        val pulledFavoriteShows: Int,
        val pushedLikedTracks: Int,
        val pulledLikedTracks: Int,
        val pushedExternalSources: Int,
        val pulledExternalSources: Int,
        val hasMore: Boolean,
    )

    /**
     * Push-then-pull until the local backlog is drained. Pushes every local row touched since
     * the last successful push (tombstones included — see [ProgressDao.changedSince]), applies
     * whatever the server sends back, and advances both cursors only on success.
     *
     * Usually one round trip: only a first pair (watermark 0, so the whole progress table is
     * "changed") has enough backlog to need more than one.
     */
    suspend fun sync(progressDao: ProgressDao) {
        val token = store.deviceToken ?: return

        // Prevent cross-environment token replay if the base URL changed.
        val issuingHost = store.tokenHost ?: SyncApi.DEFAULT_BASE.host
        if (issuingHost != SyncApi.baseUrl.host) {
            store.clear()
            updatePairedFromStore()
            return
        }

        DiagnosticsLog.log("sync.start")
        val startTime = System.currentTimeMillis()
        var totalPushedProgress = 0
        var totalPushedFavorites = 0
        var totalPulledProgress = 0
        var totalPulledFavorites = 0
        var totalPushedFavoriteShows = 0
        var totalPulledFavoriteShows = 0
        var totalPushedLikedTracks = 0
        var totalPulledLikedTracks = 0
        var totalPushedExternalSources = 0
        var totalPulledExternalSources = 0
        _syncing.value = true
        try {
            while (true) {
                val res = syncOnce(token, progressDao)
                totalPushedProgress += res.pushedProgress
                totalPushedFavorites += res.pushedFavorites
                totalPulledProgress += res.pulledProgress
                totalPulledFavorites += res.pulledFavorites
                totalPushedFavoriteShows += res.pushedFavoriteShows
                totalPulledFavoriteShows += res.pulledFavoriteShows
                totalPushedLikedTracks += res.pushedLikedTracks
                totalPulledLikedTracks += res.pulledLikedTracks
                totalPushedExternalSources += res.pushedExternalSources
                totalPulledExternalSources += res.pulledExternalSources
                if (!res.hasMore) break
            }
            _lastError.value = null
            val elapsedMs = System.currentTimeMillis() - startTime
            val watermark = store.lastPushWatermark
            val favoritesWatermark = store.lastFavoritesPushWatermark
            val seq = store.lastSeq
            DiagnosticsLog.log(
                "sync.end",
                "pushed_progress" to totalPushedProgress,
                "pushed_favorites" to totalPushedFavorites,
                "pulled_progress" to totalPulledProgress,
                "pulled_favorites" to totalPulledFavorites,
                "pushed_favorite_shows" to totalPushedFavoriteShows,
                "pulled_favorite_shows" to totalPulledFavoriteShows,
                "pushed_liked_tracks" to totalPushedLikedTracks,
                "pulled_liked_tracks" to totalPulledLikedTracks,
                "pushed_external_sources" to totalPushedExternalSources,
                "pulled_external_sources" to totalPulledExternalSources,
                "ms" to elapsedMs,
                "pushed_upto" to watermark,
                "favorites_pushed_upto" to favoritesWatermark,
                "pulled_seq" to seq
            )
            DiagnosticsLog.mark(
                "Last sync",
                "pushed_progress=$totalPushedProgress pushed_favorites=$totalPushedFavorites " +
                    "pulled_progress=$totalPulledProgress pulled_favorites=$totalPulledFavorites " +
                    "pushed_favorite_shows=$totalPushedFavoriteShows pulled_favorite_shows=$totalPulledFavoriteShows " +
                    "pushed_liked_tracks=$totalPushedLikedTracks pulled_liked_tracks=$totalPulledLikedTracks " +
                    "pushed_external_sources=$totalPushedExternalSources pulled_external_sources=$totalPulledExternalSources " +
                    "ms=$elapsedMs pushed_upto=$watermark favorites_pushed_upto=$favoritesWatermark pulled_seq=$seq"
            )
        } catch (e: SyncException) {
            when {
                // Revoked from another device (or the token is simply bad): stop trying
                // until the user re-pairs, rather than retrying a request that can't succeed.
                // This used to be silent — the device would just stop syncing forever with
                // nothing on screen to explain why, which is exactly what happened live (D172).
                e.unauthorized -> {
                    unlink()
                    _lastError.value = "This device was unlinked — its pairing was revoked " +
                        "or expired. Re-pair to resume syncing."
                    DiagnosticsLog.log("sync.error", DiagnosticsLog.Level.WARN, "code" to "unauthorized")
                }
                // Cursor predates the tombstone retention floor: start over from scratch.
                // since = 0 never 410s (D126), so this terminates in one extra round trip.
                e.gone -> {
                    store.lastSeq = 0
                    DiagnosticsLog.log("sync.error", DiagnosticsLog.Level.WARN, "code" to "gone")
                    sync(progressDao)
                }
                else -> {
                    _lastError.value = e.message ?: "Sync failed"
                    DiagnosticsLog.log("sync.error", DiagnosticsLog.Level.WARN, "code" to syncErrorCode(e))
                    throw e
                }
            }
        } catch (e: CancellationException) {
            // Not a real failure — a debounced push superseded by a newer one cancels the
            // coroutine this runs in. Rethrown untouched so structured concurrency still sees
            // it; recording it as a user-visible error would flash a false alarm on every
            // rapid track change.
            throw e
        } catch (e: Exception) {
            // Broader than SyncException on purpose: a plain network failure (no connectivity,
            // DNS, timeout) never reached the catch above, so it used to escape this function
            // with nothing recorded — the periodic worker retried, but silently, forever.
            _lastError.value = e.message ?: "Sync failed"
            DiagnosticsLog.log("sync.error", DiagnosticsLog.Level.WARN, "code" to syncErrorCode(e))
            throw e
        } finally {
            _syncing.value = false
        }
    }

    /**
     * One push-then-pull round trip. Returns true when the push hit [MAX_PUSH_BATCH] and more
     * local rows are still waiting, so [sync] knows to come back for them.
     */
    private suspend fun syncOnce(token: String, progressDao: ProgressDao): SyncOnceResult {
        val pending = progressDao.changedSince(store.lastPushWatermark).sortedBy { it.updatedAt }
        val chunk = pending.chunkToPush()
        val toPush = chunk.map { it.toWire() }
        val pendingFavorites = Favorites.changedSince(store.lastFavoritesPushWatermark)
        val chunkFavorites = pendingFavorites.chunkToPushFavorites()
        val toPushFavorites = chunkFavorites.map { it.toWire() }
        val pendingShows = FavoriteShows.changedSince(store.lastFavoriteShowsPushWatermark)
        val chunkShows = pendingShows.chunkToPushBy { it.updatedAt }
        val toPushShows = chunkShows.map { it.toWire() }
        val pendingLikes = LikedTracks.changedSince(store.lastLikedTracksPushWatermark)
            .filter { it.backend in SYNCED_LIKE_BACKENDS }
        val chunkLikes = pendingLikes.chunkToPushBy { it.updatedAt }
        val toPushLikes = chunkLikes.map { it.toWire() }
        val pendingSources = ExternalSourcesStore.changedSince(store.lastExternalSourcesPushWatermark)
        val chunkSources = pendingSources.chunkToPushBy { it.updatedAt }
        val toPushSources = chunkSources.map { it.toWire() }

        val (response, rotatedToken) = SyncApi.sync(
            token, store.lastSeq, toPush, toPushFavorites, toPushShows, toPushLikes, toPushSources,
        )
        rotatedToken?.let {
            store.tokenHost = SyncApi.baseUrl.host
            store.deviceToken = it
        }
        if (response.skippedKeys.isNotEmpty()) {
            DiagnosticsLog.log(
                "sync.skipped",
                DiagnosticsLog.Level.WARN,
                "count" to response.skippedKeys.size,
                "skipped" to response.skippedKeys.joinToString(","),
            )
        }

        response.changes.forEach { progressDao.applyFromSync(it.toEntity()) }
        // Surface the row Home's In Progress list now shows first, not just the best pulled
        // one: a pulled row older than another local row must not make Now Playing disagree
        // with In Progress (D364).
        if (response.changes.isNotEmpty()) {
            progressDao.mostRecentInProgress()?.let { _lastPulledProgress.value = it }
            resumeCache?.prune(progressDao)
            if (response.changes.any { !it.finished && !it.dismissed && it.deletedAt == null }) {
                appContext?.let { AudioPrefetchWorker.enqueue(it) }
            }
        }
        Favorites.applyFromSync(response.favoriteArtistChanges.map { it.toEntity() })
        FavoriteShows.applyFromSync(response.favoriteShowChanges.map { it.toEntity() })
        LikedTracks.applyRemote(response.likedTrackChanges.map { it.toEntity() })
        ExternalSourcesStore.applyFromSync(response.externalSourceChanges.map { it.toEntity() })
        store.lastSeq = response.seq
        if (toPush.isNotEmpty()) store.lastPushWatermark = toPush.maxOf { it.updatedAt }
        if (toPushFavorites.isNotEmpty()) {
            store.lastFavoritesPushWatermark = toPushFavorites.maxOf { it.updatedAt }
        }
        if (toPushShows.isNotEmpty()) {
            store.lastFavoriteShowsPushWatermark = toPushShows.maxOf { it.updatedAt }
        }

        if (toPushLikes.isNotEmpty()) {
            store.lastLikedTracksPushWatermark = toPushLikes.maxOf { it.updatedAt }
        }
        if (toPushSources.isNotEmpty()) {
            store.lastExternalSourcesPushWatermark = toPushSources.maxOf { it.updatedAt }
        }

        val now = System.currentTimeMillis()
        store.lastSyncedAt = now
        _lastSyncedAt.value = now

        return SyncOnceResult(
            pushedProgress = toPush.size,
            pushedFavorites = toPushFavorites.size,
            pulledProgress = response.changes.size,
            pulledFavorites = response.favoriteArtistChanges.size,
            pushedFavoriteShows = toPushShows.size,
            pulledFavoriteShows = response.favoriteShowChanges.size,
            pushedLikedTracks = toPushLikes.size,
            pulledLikedTracks = response.likedTrackChanges.size,
            pushedExternalSources = toPushSources.size,
            pulledExternalSources = response.externalSourceChanges.size,
            hasMore = pending.size > chunk.size || pendingFavorites.size > chunkFavorites.size ||
                pendingShows.size > chunkShows.size || pendingLikes.size > chunkLikes.size ||
                pendingSources.size > chunkSources.size,
        )
    }

    private var pushJob: Job? = null
    // Its own scope, not the caller's (PlaybackService's dies with the service): a debounce
    // in flight must survive whatever component happened to trigger it. Internal, not
    // private, so tests can swap in a scope riding runTest's virtual clock (SyncTest's
    // debounce test) instead of waiting out real delays; production always leaves the
    // default in place.
    internal var debounceScope: CoroutineScope = CoroutineScope(Dispatchers.IO)

    /**
     * Debounced push after a play/pause/track-change event, so a phone-to-Mac handoff
     * mid-listen doesn't have to wait for the next launch/foreground/15-minute timer.
     * Coalesces bursts — [PlaybackService]'s listener fires more than once per real event —
     * into a single push. `delayMs` is overridable so tests don't have to wait out the real
     * debounce window.
     */
    fun requestDebouncedPush(progressDao: ProgressDao, delayMs: Long = 2_000) {
        pushJob?.cancel()
        pushJob = debounceScope.launch {
            delay(delayMs)
            try {
                sync(progressDao)
            } catch (e: Exception) {
                Log.w("Sync", "Debounced push failed; the periodic job will retry", e)
            }
        }
    }
}

/**
 * How many rows one push may carry. Deliberately under the server's own 500-entry cap
 * (`MAX_CHANGES_PER_SYNC` in sync/src/index.ts), which exists because D1 allows only 100 bound
 * parameters per query — before both limits, a first pair with 100+ rows of history 500'd the
 * endpoint outright.
 */
private const val MAX_PUSH_BATCH = 400

/**
 * The next batch to push, from rows already sorted by `updatedAt` ascending.
 *
 * Never splits a run of rows sharing one `updatedAt`: the watermark advances to the batch's
 * highest `updatedAt`, and [ProgressDao.changedSince] is strictly `>`, so any leftover row
 * with that same millisecond would never be offered again — a silent lost write in the one
 * table this app exists to never lose. Trimming back to the run boundary keeps them for the
 * next batch; a single millisecond holding more rows than the batch size is sent whole rather
 * than stalling forever, which the gap to the server's cap leaves room for.
 */
private fun List<Progress>.chunkToPush(): List<Progress> {
    if (size <= MAX_PUSH_BATCH) return this
    val capped = take(MAX_PUSH_BATCH)
    val lastAt = capped.last().updatedAt
    // Only trim when the run actually continues past the cut; otherwise the boundary already
    // falls between two distinct timestamps and the full batch is safe to send.
    if (this[MAX_PUSH_BATCH].updatedAt != lastAt) return capped
    return capped.dropLastWhile { it.updatedAt == lastAt }
        .ifEmpty { takeWhile { it.updatedAt == lastAt } }
}

private fun List<FavoriteArtistSyncRow>.chunkToPushFavorites(): List<FavoriteArtistSyncRow> =
    chunkToPushBy { it.updatedAt }

/** [chunkToPush]'s run-boundary rule for any row type already sorted by [at] ascending. */
private fun <T> List<T>.chunkToPushBy(at: (T) -> Long): List<T> {
    if (size <= MAX_PUSH_BATCH) return this
    val capped = take(MAX_PUSH_BATCH)
    val lastAt = at(capped.last())
    if (at(this[MAX_PUSH_BATCH]) != lastAt) return capped
    return capped.dropLastWhile { at(it) == lastAt }
        .ifEmpty { takeWhile { at(it) == lastAt } }
}

private fun Progress.toWire() = SyncProgressWire(
    queueKey = queueKey, title = title, subtitle = subtitle, artUrl = artUrl,
    trackIndex = trackIndex, positionMs = positionMs, trackTitle = trackTitle,
    updatedAt = updatedAt, finished = finished, dismissed = dismissed, artist = artist,
    deletedAt = deletedAt,
)

internal fun SyncProgressWire.toEntity() = Progress(
    queueKey = queueKey, title = title, subtitle = subtitle, artUrl = artUrl,
    trackIndex = trackIndex, positionMs = positionMs, trackTitle = trackTitle,
    updatedAt = updatedAt, finished = finished, dismissed = dismissed, artist = artist,
    deletedAt = deletedAt,
)

private fun FavoriteArtistSyncRow.toWire() = SyncFavoriteArtistWire(
    artistKey = artistKey,
    updatedAt = updatedAt,
    deletedAt = deletedAt,
)

private fun FavoriteShowRecord.toWire() = SyncFavoriteShowWire(
    showKey = showKey, artistKey = artistKey, artistName = artistName, date = date,
    venue = venue, location = location, updatedAt = updatedAt, deletedAt = deletedAt,
)

/** phish.in track likes are account-side; only these backends travel through the sync Worker. */
private val SYNCED_LIKE_BACKENDS = setOf(Backend.RELISTEN.id, "archive", "m3u")

private fun LikedTrackRef.toWire() = SyncLikedTrackWire(
    trackKey = id, backend = backend, title = title, showDate = showDate, artistName = artistName,
    artistSlug = artistSlug.ifEmpty { null }, recordingId = recordingId, venueName = venueName,
    durationMs = durationMs, artUrl = artUrl, streamUrl = streamUrl, sourceUrl = sourceUrl,
    sourceTitle = sourceTitle.ifEmpty { null }, likedAt = likedAt, updatedAt = updatedAt, deletedAt = deletedAt,
)

private fun SyncLikedTrackWire.toEntity() = LikedTrackRef(
    id = trackKey, title = title, showDate = showDate, venueName = venueName, durationMs = durationMs,
    artistName = artistName, artistSlug = artistSlug.orEmpty(), recordingId = recordingId, artUrl = artUrl,
    likedAt = likedAt, backend = backend, streamUrl = streamUrl, sourceUrl = sourceUrl,
    sourceTitle = sourceTitle.orEmpty(), updatedAt = updatedAt, deletedAt = deletedAt,
)

private fun ExternalSourceRecord.toWire() = SyncExternalSourceWire(
    queueKey = queueKey, kind = kind, value = value, title = title, saved = saved,
    addedAt = addedAt, updatedAt = updatedAt, deletedAt = deletedAt,
)

private fun SyncExternalSourceWire.toEntity() = ExternalSourceRecord(
    queueKey = queueKey, kind = kind, value = value, title = title, saved = saved,
    addedAt = addedAt, updatedAt = updatedAt, deletedAt = deletedAt,
)

private fun SyncFavoriteShowWire.toEntity() = FavoriteShowRecord(
    showKey = showKey, artistKey = artistKey, artistName = artistName, date = date,
    venue = venue, location = location, updatedAt = updatedAt, deletedAt = deletedAt,
)

private fun SyncFavoriteArtistWire.toEntity() = FavoriteArtistSyncRow(
    artistKey = artistKey,
    updatedAt = updatedAt,
    deletedAt = deletedAt,
)

// ---------------------------------------------------------------------------- scheduling

private const val SYNC_WORK_NAME = "sync-periodic"

/**
 * Background catch-up for when the app isn't in the foreground. 15 minutes is WorkManager's
 * own floor for periodic work — there's no shorter built-in interval to ask for. Retrying on
 * failure (a network blip, the device offline) rather than surfacing an error: nothing here
 * is user-initiated, so there's no UI to report it to anyway.
 */
class SyncWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result = try {
        SyncSession.sync(PhishInDb.get(applicationContext).progressDao())
        Result.success()
    } catch (e: Exception) {
        Result.retry()
    }
}

/**
 * Registers the periodic sync job. Safe to call on every launch: [ExistingPeriodicWorkPolicy.KEEP]
 * leaves an already-scheduled job alone rather than resetting its timer.
 *
 * [WorkManager.getInstance] throws if WorkManager's own initialization hasn't run — true of
 * every Robolectric test (there's no [androidx.work.Configuration.Provider] wired up for
 * tests, on purpose, to keep every other test from needing to know sync exists), and
 * conceivably true on a real device in some unanticipated state. Either way, background
 * scheduling failing is not a reason to crash app startup — the on-launch sync in
 * [CouchTourApp] still runs regardless.
 */
fun schedulePeriodicSync(context: Context) {
    try {
        val request = PeriodicWorkRequestBuilder<SyncWorker>(15, TimeUnit.MINUTES)
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .build()
        WorkManager.getInstance(context)
            .enqueueUniquePeriodicWork(SYNC_WORK_NAME, ExistingPeriodicWorkPolicy.KEEP, request)
    } catch (e: Exception) {
        Log.w("Sync", "Could not schedule periodic sync", e)
    }
}

internal fun syncErrorCode(e: Throwable): String {
    return when (e) {
        is SyncException -> when {
            e.unauthorized -> "unauthorized"
            e.gone -> "gone"
            e.code in 500..599 -> "server"
            else -> "other"
        }
        is java.io.IOException -> "network"
        else -> "other"
    }
}
