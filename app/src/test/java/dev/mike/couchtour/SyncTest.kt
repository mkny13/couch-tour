package dev.mike.couchtour

import android.app.Application
import android.content.Context
import android.os.Looper
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.MimeTypes
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.jsonObject
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.util.concurrent.TimeUnit

/** Round-trips [SyncTokenStore], mirroring [TokenStoreTest]'s pattern in SessionTest.kt. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SyncTokenStoreTest {

    private fun store() = SyncTokenStore(ApplicationProvider.getApplicationContext<Context>())

    @Test
    fun `round-trips a device token and id`() {
        val store = store()
        store.deviceToken = "ct_abc"
        store.deviceId = "device-1"
        assertEquals("ct_abc", store.deviceToken)
        assertEquals("device-1", store.deviceId)
    }

    @Test
    fun `defaults the cursors to zero`() {
        assertEquals(0L, store().lastSeq)
        assertEquals(0L, store().lastPushWatermark)
        assertEquals(0L, store().lastFavoritesPushWatermark)
        assertEquals(0L, store().lastSyncedAt)
    }

    @Test
    fun `round-trips the cursors`() {
        val store = store()
        store.lastSeq = 42
        store.lastPushWatermark = 7
        store.lastFavoritesPushWatermark = 9
        store.lastSyncedAt = 1_700_000_000_000L
        assertEquals(42L, store.lastSeq)
        assertEquals(7L, store.lastPushWatermark)
        assertEquals(9L, store.lastFavoritesPushWatermark)
        assertEquals(1_700_000_000_000L, store.lastSyncedAt)
    }

    @Test
    fun `clear wipes everything`() {
        val store = store()
        store.deviceToken = "ct_abc"
        store.deviceId = "device-1"
        store.lastSeq = 42
        store.lastPushWatermark = 7
        store.lastFavoritesPushWatermark = 9
        store.lastSyncedAt = 1_700_000_000_000L

        store.clear()

        assertNull(store.deviceToken)
        assertNull(store.deviceId)
        assertNull(store.tokenHost)
        assertEquals(0L, store.lastSeq)
        assertEquals(0L, store.lastPushWatermark)
        assertEquals(0L, store.lastFavoritesPushWatermark)
        assertEquals(0L, store.lastSyncedAt)
    }

    @Test
    fun `round-trips the token host`() {
        val store = store()
        store.tokenHost = "example.com"
        assertEquals("example.com", store.tokenHost)
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SyncConfigTest {

    private fun store() = SyncTokenStore(ApplicationProvider.getApplicationContext<Context>())

    @After
    fun tearDown() {
        SyncApi.baseUrl = "https://couch-tour-sync.mkastellec.workers.dev".toHttpUrl()
    }

    @Test
    fun `buildConfig sync base url for debug is the staging host`() {
        assertEquals("https://couch-tour-sync-staging.mkastellec.workers.dev", BuildConfig.SYNC_BASE_URL)
    }

    @Test
    fun `applyConfiguredBaseUrl honours an override`() {
        val resolved = SyncApi.applyConfiguredBaseUrl(
            defaultUrl = "https://default.example.com",
            override = "https://custom.example.com",
            store = store(),
        )
        assertEquals("https://custom.example.com".toHttpUrl(), resolved)
        assertEquals("https://custom.example.com".toHttpUrl(), SyncApi.baseUrl)
    }

    @Test
    fun `switching hosts defers token clearing to the sync phase`() {
        val store = store()
        store.tokenHost = "old-host.example.com"
        store.deviceToken = "token-123"
        store.deviceId = "device-123"

        SyncApi.applyConfiguredBaseUrl(
            defaultUrl = "https://new-host.example.com",
            override = null,
            store = store,
        )

        // Token must survive here so we don't wipe it before MainActivity processes an override intent.
        assertNotNull(store.deviceToken)
        assertEquals("old-host.example.com", store.tokenHost)
        assertEquals("https://new-host.example.com".toHttpUrl(), SyncApi.baseUrl)
    }


    @Test
    fun `a legacy token without a host is not stamped with a staging override`() {
        val store = store()
        store.deviceToken = "legacy-prod-token"
        store.tokenHost = null

        SyncApi.applyConfiguredBaseUrl(
            defaultUrl = "https://couch-tour-sync.mkastellec.workers.dev",
            override = "https://staging.example.com",
            store = store,
        )

        // Stamping would make the production token look staging-issued and get replayed there.
        assertNull(store.tokenHost)
    }

    @Test
    fun `re-applying the same host does not clear it`() {
        val store = store()
        store.tokenHost = "same-host.example.com"
        store.deviceToken = "token-123"
        store.deviceId = "device-123"

        SyncApi.applyConfiguredBaseUrl(
            defaultUrl = "https://same-host.example.com",
            override = null,
            store = store,
        )

        assertEquals("token-123", store.deviceToken)
        assertEquals("device-123", store.deviceId)
        assertEquals("same-host.example.com", store.tokenHost)
        assertEquals("https://same-host.example.com".toHttpUrl(), SyncApi.baseUrl)
    }

    @Test
    fun `a malformed override URL is ignored and falls back to configured default`() {
        val resolved = SyncApi.applyConfiguredBaseUrl(
            defaultUrl = "https://default.example.com",
            override = "not a valid url",
            store = store(),
        )
        assertEquals("https://default.example.com".toHttpUrl(), resolved)
        assertEquals("https://default.example.com".toHttpUrl(), SyncApi.baseUrl)

        val resolvedBlank = SyncApi.applyConfiguredBaseUrl(
            defaultUrl = "https://default.example.com",
            override = "   ",
            store = store(),
        )
        assertEquals("https://default.example.com".toHttpUrl(), resolvedBlank)
        assertEquals("https://default.example.com".toHttpUrl(), SyncApi.baseUrl)
    }
}

/** Regression coverage for the debug-only gate on intent-supplied sync base URL overrides (D323). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SyncBaseUrlOverrideTest {

    private fun store() = SyncTokenStore(ApplicationProvider.getApplicationContext<Context>())
    private val defaultUrl = "https://couch-tour-sync.mkastellec.workers.dev".toHttpUrl()

    @After
    fun tearDown() {
        SyncApi.baseUrl = defaultUrl
    }

    @Test
    fun `a release non-debug override is ignored and not persisted`() {
        val store = store()
        SyncApi.baseUrl = "https://original.example.com".toHttpUrl()

        val accepted = SyncApi.maybeApplyBaseUrlOverride(
            context = ApplicationProvider.getApplicationContext(),
            override = "https://evil.example.com",
            debug = false,
            store = store,
        )

        assertFalse("release builds must reject intent-provided overrides", accepted)
        assertEquals(
            "configured URL must not be replaced by an intent override",
            "https://original.example.com".toHttpUrl(), SyncApi.baseUrl,
        )
        assertNull(
            "override must not be persisted to the token store in release builds",
            store.baseUrlOverride,
        )
    }

    @Test
    fun `a release build ignores and clears an override persisted by an earlier release`() {
        val store = store()
        store.baseUrlOverride = "https://evil.example.com"

        val target = SyncApi.applyConfiguredBaseUrl(
            defaultUrl = defaultUrl.toString(), store = store, allowOverride = false,
        )

        assertEquals(defaultUrl, target)
        assertEquals(defaultUrl, SyncApi.baseUrl)
        assertNull("stale override must be wiped", store.baseUrlOverride)
    }

    @Test
    fun `a debug override is accepted and applied through the shared policy`() {
        val store = store()
        SyncApi.baseUrl = "https://original.example.com".toHttpUrl()

        val accepted = SyncApi.maybeApplyBaseUrlOverride(
            context = ApplicationProvider.getApplicationContext(),
            override = "https://custom.example.com",
            debug = true,
            store = store,
        )

        assertTrue("debug builds must accept intent-provided overrides", accepted)
        assertEquals(
            "https://custom.example.com".toHttpUrl(), SyncApi.baseUrl,
        )
    }

    @Test
    fun `a blank override is ignored even in debug builds`() {
        val store = store()
        SyncApi.baseUrl = "https://original.example.com".toHttpUrl()

        val acceptedBlank = SyncApi.maybeApplyBaseUrlOverride(
            context = ApplicationProvider.getApplicationContext(),
            override = "   ",
            debug = true,
            store = store,
        )
        val acceptedNull = SyncApi.maybeApplyBaseUrlOverride(
            context = ApplicationProvider.getApplicationContext(),
            override = null,
            debug = true,
            store = store,
        )

        assertFalse(acceptedBlank)
        assertFalse(acceptedNull)
        assertEquals("https://original.example.com".toHttpUrl(), SyncApi.baseUrl)
    }

    @Test
    fun `defaulting to BuildConfig_DEBUG accepts overrides in test builds`() {
        val store = store()
        SyncApi.baseUrl = "https://original.example.com".toHttpUrl()

        val accepted = SyncApi.maybeApplyBaseUrlOverride(
            context = ApplicationProvider.getApplicationContext(),
            override = "https://custom.example.com",
            store = store,
        )

        assertTrue(accepted)
        assertEquals("https://custom.example.com".toHttpUrl(), SyncApi.baseUrl)
    }

    @Test
    fun `host-change token protection still works through the gated path`() {
        // D314's token-host clearing must still fire when a debug override switches hosts.
        val store = store()
        store.tokenHost = "old-host.example.com"
        store.deviceToken = "token-123"
        store.deviceId = "device-123"
        SyncApi.baseUrl = defaultUrl

        SyncApi.maybeApplyBaseUrlOverride(
            context = ApplicationProvider.getApplicationContext(),
            override = "https://new-host.example.com",
            debug = true,
            store = store,
        )

        // Token survives the URL resolution (clearing is deferred to SyncSession.sync()).
        assertNotNull(store.deviceToken)
        assertEquals("old-host.example.com", store.tokenHost)
        assertEquals("https://new-host.example.com".toHttpUrl(), SyncApi.baseUrl)
    }
}

class SyncApiRequestTest {

    private lateinit var server: MockWebServer

    @Before
    fun setUp() {
        server = MockWebServer()
        server.start()
        SyncApi.baseUrl = server.url("/")
    }

    @After
    fun tearDown() {
        server.shutdown()
        SyncApi.baseUrl = "https://couch-tour-sync.mkastellec.workers.dev".toHttpUrl()
    }

    private fun enqueue(body: String, code: Int = 200, rotatedToken: String? = null) {
        val response = MockResponse().setResponseCode(code).setBody(body)
        rotatedToken?.let { response.setHeader("X-Sync-Token-Rotated", it) }
        server.enqueue(response)
    }

    private fun take(): RecordedRequest = server.takeRequest()

    @Test
    fun `pairStart posts device name and platform, no auth when bootstrapping`() = runBlocking {
        enqueue("""{"code":"ABCD1234","expiresAt":1000,"deviceId":"d1","deviceToken":"ct_x"}""")

        val response = SyncApi.pairStart("Pixel", "android", existingToken = null)

        val request = take()
        assertTrue(request.path!!.endsWith("/pair/start"))
        assertNull(request.getHeader("Authorization"))
        assertEquals("""{"deviceName":"Pixel","platform":"android"}""", request.body.readUtf8())
        assertEquals("ABCD1234", response.code)
        assertEquals("d1", response.deviceId)
        assertEquals("ct_x", response.deviceToken)
    }

    @Test
    fun `pairStart sends the bearer token when already paired`() = runBlocking {
        enqueue("""{"code":"ABCD1234","expiresAt":1000}""")

        SyncApi.pairStart("Pixel", "android", existingToken = "ct_existing")

        assertEquals("Bearer ct_existing", take().getHeader("Authorization"))
    }

    @Test
    fun `pairClaim posts just the code, name, and platform`() = runBlocking {
        enqueue("""{"deviceId":"d2","deviceToken":"ct_y"}""")

        val response = SyncApi.pairClaim("ABCD1234", "MacBook", "macos")

        val request = take()
        assertTrue(request.path!!.endsWith("/pair/claim"))
        assertEquals(
            """{"code":"ABCD1234","deviceName":"MacBook","platform":"macos"}""",
            request.body.readUtf8()
        )
        assertEquals("d2", response.deviceId)
        assertEquals("ct_y", response.deviceToken)
    }

    @Test
    fun `sync sends the bearer token, since, and changes`() = runBlocking {
        enqueue("""{"seq":5,"changes":[]}""")
        val change = SyncProgressWire(
            queueKey = "show:1997-11-17", title = "t", subtitle = "s", trackIndex = 0,
            positionMs = 100, trackTitle = "Track", updatedAt = 1000, finished = false,
            dismissed = false, artist = "Phish",
        )

        val (response, rotated) = SyncApi.sync("ct_token", since = 2, changes = listOf(change))

        val request = take()
        assertTrue(request.path!!.endsWith("/sync"))
        assertEquals("Bearer ct_token", request.getHeader("Authorization"))
        assertTrue(request.body.readUtf8().startsWith("""{"since":2,"changes":[{"queueKey":"show:1997-11-17""""))
        assertEquals(5L, response.seq)
        assertNull(rotated)
    }

    @Test
    fun `a null artUrl and deletedAt are sent as explicit nulls, not omitted`() = runBlocking {
        // The bug that broke sync entirely: kotlinx.serialization omits any property still
        // equal to its default unless encodeDefaults is set, so a row with no artwork sent
        // neither key at all. The server's D1 bind() rejects `undefined`, so every push
        // containing such a row 500'd — and since artUrl is null for every Relisten row,
        // that was every push.
        enqueue("""{"seq":1,"changes":[]}""")
        val change = SyncProgressWire(
            queueKey = "show:1997-11-17", title = "t", subtitle = "s", artUrl = null,
            trackIndex = 0, positionMs = 100, trackTitle = "Track", updatedAt = 1000,
            finished = false, dismissed = false, artist = "Phish", deletedAt = null,
        )

        SyncApi.sync("ct_token", since = 0, changes = listOf(change))

        val body = take().body.readUtf8()
        assertTrue("artUrl missing from $body", body.contains(""""artUrl":null"""))
        assertTrue("deletedAt missing from $body", body.contains(""""deletedAt":null"""))
    }

    @Test
    fun `sync surfaces a rotated token from the response header`() = runBlocking {
        enqueue("""{"seq":1,"changes":[]}""", rotatedToken = "ct_new")

        val (_, rotated) = SyncApi.sync("ct_old", since = 0, changes = emptyList())

        assertEquals("ct_new", rotated)
    }

    @Test
    fun `devices parses the list`() = runBlocking {
        enqueue(
            """{"devices":[{"deviceId":"d1","name":"Pixel","platform":"android",""" +
                """"createdAt":100,"lastSeenAt":200,"isSelf":true}]}"""
        )

        val devices = SyncApi.devices("ct_token")

        assertEquals(1, devices.size)
        assertEquals("Pixel", devices[0].name)
        assertTrue(devices[0].isSelf)
    }

    @Test
    fun `revokeDevice sends a DELETE to the device path`() = runBlocking {
        enqueue("""{"revoked":true}""")

        SyncApi.revokeDevice("ct_token", "d1")

        val request = take()
        assertEquals("DELETE", request.method)
        assertTrue(request.path!!.endsWith("/devices/d1"))
    }

    @Test
    fun `a 401 throws SyncException marked unauthorized`() = runBlocking {
        enqueue("""{"error":"unauthorized"}""", code = 401)

        val error = runCatching { SyncApi.devices("ct_bad") }.exceptionOrNull()

        assertTrue(error is SyncException)
        assertTrue((error as SyncException).unauthorized)
    }

    @Test
    fun `a 410 throws SyncException marked gone`() = runBlocking {
        enqueue("""{"error":"cursor too old; full resync required"}""", code = 410)

        val error = runCatching { SyncApi.sync("ct_token", 1, emptyList()) }.exceptionOrNull()

        assertTrue(error is SyncException)
        assertTrue((error as SyncException).gone)
    }
}

/**
 * End-to-end [SyncSession] behaviour against a mock server and an in-memory Room database —
 * the same combination Robolectric/MockWebServer tests use elsewhere in this suite.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SyncSessionTest {

    private lateinit var server: MockWebServer
    private lateinit var db: PhishInDb

    @Before
    fun setUp() {
        server = MockWebServer()
        server.start()
        SyncApi.baseUrl = server.url("/")
        SyncSession.init(ApplicationProvider.getApplicationContext())
        SyncSession.unlink()
        db = Room.inMemoryDatabaseBuilder(
            ApplicationProvider.getApplicationContext<Context>(),
            PhishInDb::class.java,
        ).allowMainThreadQueries().build()
    }

    @After
    fun tearDown() {
        SyncSession.unlink()
        // Guarded: if setUp throws before `db` is initialized, tearDown still runs — an
        // UninitializedPropertyAccessException here would mask the real failure.
        if (::db.isInitialized) db.close()
        server.shutdown()
        SyncApi.baseUrl = "https://couch-tour-sync.mkastellec.workers.dev".toHttpUrl()
    }

    private fun enqueue(body: String, code: Int = 200) {
        server.enqueue(MockResponse().setResponseCode(code).setBody(body))
    }

    private fun claim() {
        enqueue("""{"deviceId":"d2","deviceToken":"ct_y"}""")
        runBlocking { SyncSession.claimPairing("ABCD1234") }
        server.takeRequest() // the pair/claim request itself, out of the way for callers
    }

    @Test
    fun `sync is a no-op when unpaired`() = runBlocking {
        SyncSession.sync(db.progressDao())

        assertEquals(0, server.requestCount)
    }

    @Test
    fun `sync clears the token store if the host changed`() = runBlocking {
        claim()
        
        // Change the API base URL so it mismatches the stored tokenHost
        SyncApi.baseUrl = "https://different-host.example.com".toHttpUrl()
        
        SyncSession.sync(db.progressDao())
        
        // Assert token is cleared
        assertFalse(SyncSession.paired.value)
        assertEquals(1, server.requestCount)
    }

    @Test
    fun `claiming pairing stores the token`() = runBlocking {
        claim()

        assertTrue(SyncSession.paired.value)
    }

    @Test
    fun `sync sets lastSyncedAt on success`() = runBlocking {
        claim()
        assertEquals(0L, SyncSession.lastSyncedAt.value)
        enqueue("""{"seq":1,"changes":[]}""")

        SyncSession.sync(db.progressDao())

        assertTrue(SyncSession.lastSyncedAt.value > 0L)
    }

    @Test
    fun `sync pushes rows changed since the watermark`() = runBlocking {
        claim()
        db.progressDao().put(
            Progress(
                queueKey = "show:1997-11-17", title = "t", subtitle = "s", artUrl = null,
                trackIndex = 0, positionMs = 100, trackTitle = "Track", updatedAt = 5_000,
                artist = "Phish",
            )
        )
        enqueue("""{"seq":1,"changes":[]}""")

        SyncSession.sync(db.progressDao())

        val pushed = server.takeRequest().body.readUtf8()
        assertTrue(pushed.contains(""""queueKey":"show:1997-11-17""""))
        assertTrue(pushed.contains(""""since":0"""))
    }

    @Test
    fun `sync does not repush a row already at the watermark`() = runBlocking {
        claim()
        db.progressDao().put(
            Progress(
                queueKey = "show:1997-11-17", title = "t", subtitle = "s", artUrl = null,
                trackIndex = 0, positionMs = 100, trackTitle = "Track", updatedAt = 5_000,
                artist = "Phish",
            )
        )
        enqueue("""{"seq":1,"changes":[]}""")
        SyncSession.sync(db.progressDao())
        server.takeRequest() // the first sync's push

        enqueue("""{"seq":1,"changes":[]}""")
        SyncSession.sync(db.progressDao())

        val secondPush = server.takeRequest().body.readUtf8()
        assertTrue(secondPush.contains(""""since":1"""))
        assertTrue(secondPush.contains(""""changes":[]"""))
        assertTrue(secondPush.contains(""""favoriteArtistChanges":[]"""))
    }

    // The reply to a request carries an older copy of a row the user changed while it was in
    // flight (#1158): a new position, a completed mark, a removal.
    @Test
    fun `a pull does not undo a local change made while it was in flight`() = runBlocking {
        claim()
        val dao = db.progressDao()
        val keys = listOf("show:moved", "show:done", "show:removed")
        fun row(key: String) = Progress(
            queueKey = key, title = "t", subtitle = "s", artUrl = null, trackIndex = 0,
            positionMs = 1L, trackTitle = "Track", updatedAt = 1_000L, artist = "Phish",
        )
        keys.forEach { dao.put(row(it)) }
        val changes = keys.joinToString(",") {
            """{"queueKey":"$it","title":"t","subtitle":"s","artUrl":null,"trackIndex":2,"positionMs":9000,""" +
                """"trackTitle":"Old","updatedAt":5000,"finished":false,"dismissed":false,"artist":"Phish","deletedAt":null}"""
        }
        val bodies = mutableListOf<String>()
        server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                bodies += request.body.readUtf8()
                if (bodies.size > 1) return MockResponse().setBody("""{"seq":3,"changes":[]}""")
                runBlocking {
                    dao.put(row("show:moved").copy(trackIndex = 7, updatedAt = 9_000L))
                    dao.markFinished("show:done", 9_000L)
                    dao.clear("show:removed", 9_000L)
                }
                return MockResponse().setBody("""{"seq":3,"changes":[$changes]}""")
            }
        }

        SyncSession.sync(dao)

        val pending = dao.changedSince(1_000L).associateBy { it.queueKey }
        assertEquals(7, pending.getValue("show:moved").trackIndex)
        assertTrue(pending.getValue("show:done").finished)
        assertEquals(9_000L, pending.getValue("show:removed").deletedAt)

        SyncSession.sync(dao)
        keys.forEach { assertTrue(it, bodies.last().contains(""""$it"""")) }
    }

    @Test
    fun `sync pushes favorite shows and applies a pulled tombstone`() = runBlocking {
        claim()
        ApplicationProvider.getApplicationContext<Context>()
            .getSharedPreferences("favorite_shows", Context.MODE_PRIVATE).edit().clear().commit()
        FavoriteShows.init(ApplicationProvider.getApplicationContext())
        FavoriteShows.applyFromSync(listOf(FavoriteShowRecord.of("moe", "moe.", "2026-01-01").copy(updatedAt = 1)))
        FavoriteShows.toggle(FavoriteShowRecord.of("billy-strings", "Billy Strings", "2026-11-21", "Ryman", null))
        enqueue(
            """{"seq":2,"changes":[],"favoriteShowChanges":[{"showKey":"moe/2026-01-01","artistKey":"moe",""" +
                """"artistName":"moe.","date":"2026-01-01","venue":null,"location":null,""" +
                """"updatedAt":9000000000000,"deletedAt":9000000000000}]}"""
        )

        SyncSession.sync(db.progressDao())

        val pushed = server.takeRequest().body.readUtf8()
        assertTrue(pushed.contains(""""favoriteShowChanges":["""))
        assertTrue(pushed.contains(""""showKey":"billy-strings/2026-11-21""""))
        assertTrue(pushed.contains(""""venue":"Ryman""""))
        assertFalse(FavoriteShows.contains("moe/2026-01-01"))
        assertTrue(FavoriteShows.contains("billy-strings/2026-11-21"))

        // Watermark advanced: the already-pushed show is not sent again.
        enqueue("""{"seq":2,"changes":[]}""")
        SyncSession.sync(db.progressDao())
        assertFalse(server.takeRequest().body.readUtf8().contains("billy-strings/2026-11-21"))
    }

    @Test
    fun `sync pushes relisten and archive likes and applies pulled like changes`() = runBlocking {
        claim()
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        ctx.getSharedPreferences("liked_tracks", Context.MODE_PRIVATE).edit().clear().commit()
        LikedTracks.init(ctx)
        LikedTracks.applyRemote(listOf(LikedTrackRef(id = "gone", backend = "archive", updatedAt = 1)))
        LikedTracks.toggle(LikedTrackRef(id = "relisten-uuid-1", title = "Bird Song", artistName = "Grateful Dead", artistSlug = "grateful-dead", backend = "relisten"))
        LikedTracks.toggle(externalLikedTrackRef("archive:snp.flac16/t04.mp3", "Tweezer", 9L, "https://archive.org/x.mp3", "St Nicks", null))
        enqueue(
            """{"seq":2,"changes":[],"likedTrackChanges":[""" +
                """{"trackKey":"gone","backend":"archive","title":"","showDate":"","artistName":"","durationMs":0,""" +
                """"likedAt":0,"updatedAt":9000000000000,"deletedAt":9000000000000},""" +
                """{"trackKey":"m3u:h/1","backend":"m3u","title":"New","showDate":"","artistName":"","durationMs":0,""" +
                """"sourceUrl":"https://x.test/a.m3u","sourceTitle":"Mix","likedAt":5,"updatedAt":9000000000001}]}"""
        )

        SyncSession.sync(db.progressDao())

        val pushed = server.takeRequest().body.readUtf8()
        assertTrue(pushed.contains(""""likedTrackChanges":["""))
        assertTrue(pushed.contains(""""trackKey":"relisten-uuid-1""""))
        assertTrue(pushed.contains(""""backend":"relisten""""))
        assertTrue(pushed.contains(""""trackKey":"archive:snp.flac16/t04.mp3""""))
        assertTrue(pushed.contains(""""backend":"archive""""))
        assertTrue(pushed.contains(""""streamUrl":"https://archive.org/x.mp3""""))
        assertTrue(pushed.contains(""""sourceTitle":"St Nicks""""))
        assertFalse(LikedTracks.contains("gone"))
        assertTrue(LikedTracks.contains("m3u:h/1"))

        enqueue("""{"seq":2,"changes":[]}""")
        SyncSession.sync(db.progressDao())
        assertFalse(server.takeRequest().body.readUtf8().contains("relisten-uuid-1"))
    }

    // #1087: an m3u progress key is only a hash; the record carrying its URL has to travel too.
    @Test
    fun `sync pushes external source records and applies pulled ones`() = runBlocking {
        claim()
        ExternalSourcesStore.init(ApplicationProvider.getApplicationContext())
        ExternalSourcesStore.clearForTest()
        val local = ExternalSourceRef.M3u("https://x.test/local.m3u")
        ExternalSourcesStore.upsert(local, "Local Mix", now = 1_000L)
        val remoteUrl = "https://gist.example/lilsaintjerry.m3u"
        val remoteKey = m3uQueueKey(remoteUrl)
        enqueue(
            """{"seq":2,"changes":[],"externalSourceChanges":[{"queueKey":"$remoteKey","kind":"m3u",""" +
                """"value":"$remoteUrl","title":"Lil Saint Jerry","saved":false,"addedAt":5,"updatedAt":9000000000000,""" +
                """"deletedAt":null}]}"""
        )

        SyncSession.sync(db.progressDao())

        val pushed = server.takeRequest().body.readUtf8()
        assertTrue(pushed.contains(""""externalSourceChanges":["""))
        assertTrue(pushed.contains(""""queueKey":"${m3uQueueKey(local.url)}""""))
        assertTrue(pushed.contains(""""value":"${local.url}""""))
        assertTrue(pushed.contains(""""updatedAt":1000"""))
        assertEquals(remoteUrl, ExternalSourcesStore.m3uUrlFor(remoteKey))

        // Watermark advanced: the already-pushed record is not sent again.
        enqueue("""{"seq":2,"changes":[]}""")
        SyncSession.sync(db.progressDao())
        assertFalse(server.takeRequest().body.readUtf8().contains(local.url))
    }

    @Test
    fun `claiming a pairing resets the external sources watermark for a full push`() = runBlocking {
        ExternalSourcesStore.init(ApplicationProvider.getApplicationContext())
        ExternalSourcesStore.clearForTest()
        SyncSession.currentStore().lastExternalSourcesPushWatermark = 9_999L
        ExternalSourcesStore.upsert(ExternalSourceRef.M3u("https://x.test/old.m3u"), "Old", now = 10L)
        claim()
        enqueue("""{"seq":1,"changes":[]}""")
        SyncSession.sync(db.progressDao())
        assertTrue(server.takeRequest().body.readUtf8().contains("https://x.test/old.m3u"))
    }

    @Test
    fun `sync applies pulled rows into the local database`() = runBlocking {
        claim()
        enqueue(
            """{"seq":3,"changes":[{"queueKey":"show:1997-11-17","title":"t","subtitle":"s",""" +
                """"artUrl":null,"trackIndex":2,"positionMs":9000,"trackTitle":"Tweezer",""" +
                """"updatedAt":5000,"finished":false,"dismissed":false,"artist":"Phish","deletedAt":null}]}"""
        )

        SyncSession.sync(db.progressDao())

        val row = db.progressDao().get("show:1997-11-17")!!
        assertEquals(2, row.trackIndex)
        assertEquals(9_000L, row.positionMs)
    }

    @Test
    fun `a rotated token is used on the next call`() = runBlocking {
        claim()
        server.enqueue(
            MockResponse().setBody("""{"seq":1,"changes":[]}""")
                .setHeader("X-Sync-Token-Rotated", "ct_rotated")
        )
        SyncSession.sync(db.progressDao())
        server.takeRequest() // the rotating sync call

        enqueue("""{"seq":1,"changes":[]}""")
        SyncSession.sync(db.progressDao())

        assertEquals("Bearer ct_rotated", server.takeRequest().getHeader("Authorization"))
    }

    @Test
    fun `an unauthorized response unlinks the device`() = runBlocking {
        claim()
        enqueue("""{"error":"unauthorized"}""", code = 401)

        SyncSession.sync(db.progressDao())

        assertFalse(SyncSession.paired.value)
    }

    @Test
    fun `a gone response resets the cursor and retries once`() = runBlocking {
        claim()
        val requestsBeforeSync = server.requestCount
        enqueue("""{"error":"cursor too old"}""", code = 410)
        enqueue("""{"seq":9,"changes":[]}""")

        SyncSession.sync(db.progressDao())

        // The 410 plus its retry: two requests beyond whatever claim() already made.
        assertEquals(2, server.requestCount - requestsBeforeSync)
        assertTrue(SyncSession.paired.value)
    }

    // D173: every path that used to fail a sync silently now records why on `lastError`, since
    // a device that's stopped actually syncing used to have nothing on screen saying so.

    @Test
    fun `an unauthorized response sets an explanatory error`() = runBlocking {
        claim()
        enqueue("""{"error":"unauthorized"}""", code = 401)

        SyncSession.sync(db.progressDao())

        assertNotNull(SyncSession.lastError.value)
    }

    @Test
    fun `a server error sets lastError and rethrows`() = runBlocking {
        claim()
        enqueue("""{"error":"internal error"}""", code = 500)

        try {
            SyncSession.sync(db.progressDao())
            fail("expected the 500 to rethrow")
        } catch (e: SyncException) {
            // expected
        }
        assertNotNull(SyncSession.lastError.value)
    }

    @Test
    fun `a successful sync clears a prior error`() = runBlocking {
        claim()
        enqueue("""{"error":"internal error"}""", code = 500)
        runCatching { SyncSession.sync(db.progressDao()) }
        assertNotNull(SyncSession.lastError.value)

        enqueue("""{"seq":1,"changes":[]}""")
        SyncSession.sync(db.progressDao())

        assertNull(SyncSession.lastError.value)
    }

    @Test
    fun `sync logs skippedKeys, advances watermarks, and continues syncing later changes`() = runBlocking {
        val ctx = ApplicationProvider.getApplicationContext<Context>()
        val diagDir = java.io.File(ctx.cacheDir, "diag-skipped-test-${System.nanoTime()}")
        DiagnosticsLog.resetForTest()
        DiagnosticsLog.initDirectory(diagDir, "test")
        try {
            claim()
            ExternalSourcesStore.init(ctx)
            ExternalSourcesStore.clearForTest()
            ExternalSourcesStore.upsert(
                ExternalSourceRef.M3u("https://x.test/bad.m3u"),
                "Bad Mix",
                now = 1_000L,
            )
            enqueue("""{"seq":2,"changes":[],"skippedKeys":["m3u:bad"]}""")

            SyncSession.sync(db.progressDao())

            val firstPush = server.takeRequest().body.readUtf8()
            assertTrue(firstPush.contains("https://x.test/bad.m3u"))
            assertNull(SyncSession.lastError.value)
            assertEquals(2L, SyncSession.currentStore().lastSeq)

            DiagnosticsLog.flushBlocking()
            val lines = DiagnosticsLog.tailLines(20)
            assertTrue(
                "Expected sync.skipped WARN log with m3u:bad, got: $lines",
                lines.any { it.contains("sync.skipped") && it.contains("m3u:bad") },
            )

            // Subsequent local change should sync normally without re-sending the skipped row.
            db.progressDao().put(
                Progress(
                    queueKey = "show:1997-11-17", title = "t", subtitle = "s", artUrl = null,
                    trackIndex = 1, positionMs = 500, trackTitle = "Tweezer", updatedAt = 2_000L,
                    artist = "Phish",
                ),
            )
            enqueue("""{"seq":3,"changes":[]}""")
            SyncSession.sync(db.progressDao())

            val secondPush = server.takeRequest().body.readUtf8()
            assertTrue(secondPush.contains(""""since":2"""))
            assertTrue(secondPush.contains(""""queueKey":"show:1997-11-17""""))
            assertFalse(secondPush.contains("https://x.test/bad.m3u"))
        } finally {
            DiagnosticsLog.resetForTest()
            diagDir.deleteRecursively()
        }
    }

    @Test
    fun `clearError resets lastError`() = runBlocking {
        claim()
        enqueue("""{"error":"internal error"}""", code = 500)
        runCatching { SyncSession.sync(db.progressDao()) }
        assertNotNull(SyncSession.lastError.value)

        SyncSession.clearError()

        assertNull(SyncSession.lastError.value)
    }

    @Test
    @OptIn(ExperimentalCoroutinesApi::class)
    fun `requestDebouncedPush coalesces a burst of calls into a single push`() = runTest {
        // The debounce rides this test's virtual clock instead of real 50ms sleeps: under
        // scheduler pressure, a real delay could fire the first push before all three calls
        // landed, turning "coalesces" into "coalesces, sometimes". UnconfinedTestDispatcher
        // matters beyond virtual time — the resumed coroutine finishes on whatever thread its
        // HTTP work completes on, rather than staying registered with the scheduler, so
        // runTest's leaked-coroutine check never sees a job still suspended on Dispatchers.IO.
        val productionScope = SyncSession.debounceScope
        SyncSession.debounceScope = CoroutineScope(UnconfinedTestDispatcher(testScheduler))
        try {
            claim()
            db.progressDao().put(
                Progress(
                    queueKey = "show:1997-11-17", title = "t", subtitle = "s", artUrl = null,
                    trackIndex = 0, positionMs = 100, trackTitle = "Track", updatedAt = 5_000,
                    artist = "Phish",
                )
            )
            enqueue("""{"seq":1,"changes":[]}""")

            // Mirrors onIsPlayingChanged/onMediaItemTransition/onPlaybackStateChanged all firing
            // for the same real event — each call reschedules the delay, so only the
            // last-scheduled one is still on the clock.
            SyncSession.requestDebouncedPush(db.progressDao(), delayMs = 50)
            SyncSession.requestDebouncedPush(db.progressDao(), delayMs = 50)
            SyncSession.requestDebouncedPush(db.progressDao(), delayMs = 50)

            // advanceTimeBy stops just short of the boundary, so runCurrent() is what actually
            // fires the 50ms delay. The takeRequest timeouts that remain are failure
            // diagnostics, not timing coordination: the push is already scheduled for certain.
            advanceTimeBy(50)
            runCurrent()

            val pushed = server.takeRequest(2, TimeUnit.SECONDS)
            assertNotNull(pushed)
            assertTrue(pushed!!.body.readUtf8().contains(""""queueKey":"show:1997-11-17""""))
            assertNull(server.takeRequest(200, TimeUnit.MILLISECONDS))
        } finally {
            SyncSession.debounceScope = productionScope
        }
    }

    // ------------------------------------------------------------------ push chunking
    //
    // The server caps a push at 500 entries because D1 allows only 100 bound parameters per
    // query; before either limit existed, a first pair with 100+ rows of history 500'd the
    // sync endpoint outright. These cover the client half of that fix.

    private suspend fun seedProgress(count: Int, updatedAtFor: (Int) -> Long) {
        repeat(count) { i ->
            db.progressDao().put(
                Progress(
                    queueKey = "show:seed-$i", title = "t", subtitle = "s", artUrl = null,
                    trackIndex = 0, positionMs = 0, trackTitle = "Track",
                    updatedAt = updatedAtFor(i), artist = "Phish",
                )
            )
        }
    }

    private fun pushedKeyCount(request: RecordedRequest): Int =
        Regex(""""queueKey"""").findAll(request.body.readUtf8()).count()

    @Test
    fun `a backlog over the batch size is pushed across several requests`() = runBlocking {
        claim()
        val requestsBeforeSync = server.requestCount
        seedProgress(950) { i -> 1_000L + i }
        enqueue("""{"seq":1,"changes":[]}""")
        enqueue("""{"seq":2,"changes":[]}""")
        enqueue("""{"seq":3,"changes":[]}""")

        SyncSession.sync(db.progressDao())

        // 400 + 400 + 150, then the loop stops because the last batch was short.
        assertEquals(3, server.requestCount - requestsBeforeSync)
        assertEquals(400, pushedKeyCount(server.takeRequest()))
        assertEquals(400, pushedKeyCount(server.takeRequest()))
        assertEquals(150, pushedKeyCount(server.takeRequest()))
    }

    @Test
    fun `no request exceeds the server's own cap`() = runBlocking {
        claim()
        seedProgress(600) { i -> 1_000L + i }
        enqueue("""{"seq":1,"changes":[]}""")
        enqueue("""{"seq":2,"changes":[]}""")

        SyncSession.sync(db.progressDao())

        assertTrue(pushedKeyCount(server.takeRequest()) <= 500)
        assertTrue(pushedKeyCount(server.takeRequest()) <= 500)
    }

    @Test
    fun `a batch boundary never splits rows sharing one updatedAt`() = runBlocking {
        claim()
        // Sorted ascending this lays out as 1_000..1_379, then forty rows all on 1_380, then
        // 1_381..1_460 — so the shared-timestamp run straddles the 400-row boundary. Splitting
        // it would advance the watermark past 1_380 and `changedSince` is strictly `>`, so the
        // leftovers would never be offered again: a silent lost write.
        seedProgress(500) { i ->
            when {
                i < 380 -> 1_000L + i
                i < 420 -> 1_380L
                else -> 1_381L + (i - 420)
            }
        }
        enqueue("""{"seq":1,"changes":[]}""")
        enqueue("""{"seq":2,"changes":[]}""")

        SyncSession.sync(db.progressDao())

        val first = server.takeRequest()
        val second = server.takeRequest()
        // Trimmed back off the shared-timestamp run rather than cutting through it.
        assertEquals(380, pushedKeyCount(first))
        // Everything still reaches the server across the two pushes: nothing was dropped.
        assertEquals(500, 380 + pushedKeyCount(second))
    }

    @Test
    fun `a single updatedAt bigger than the batch is sent whole rather than stalling`() = runBlocking {
        claim()
        val requestsBeforeSync = server.requestCount
        // 450 rows on one millisecond: trimming to the run boundary would empty the batch, so
        // the run goes out whole — still under the server's 500 cap.
        seedProgress(450) { 3_000L }
        enqueue("""{"seq":1,"changes":[]}""")

        SyncSession.sync(db.progressDao())

        assertEquals(1, server.requestCount - requestsBeforeSync)
        assertEquals(450, pushedKeyCount(server.takeRequest()))
    }
}

class PollingTest {
    @Test
    fun `device list backoff grows 1_5x, caps at 60s, and resets on change`() {
        assertEquals(7_500L, DeviceListBackoff.next(5_000, changed = false))
        assertEquals(60_000L, DeviceListBackoff.next(50_000, changed = false))
        assertEquals(5_000L, DeviceListBackoff.next(60_000, changed = true))
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test
    fun `progress ticker saves every tick while playing and is idle while paused`() = runTest {
        val playing = MutableStateFlow(false)
        var saves = 0
        val job = launch(UnconfinedTestDispatcher(testScheduler)) {
            runWhilePlaying(playing, 5_000) { saves++ }
        }
        advanceTimeBy(20_000)
        assertEquals(0, saves)
        playing.value = true
        advanceTimeBy(11_000)
        assertEquals(2, saves)
        playing.value = false
        advanceTimeBy(30_000)
        assertEquals(2, saves)
        job.cancel()
    }
}

/**
 * Sync pulls write into the local `progress` store (Home's In Progress list reads it) but must
 * also surface the most-recent pulled live row to Now Playing — without yanking an actively
 * playing local player (D364).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SyncNowPlayingTest {

    private lateinit var server: MockWebServer
    private lateinit var app: Application
    private lateinit var db: PhishInDb
    private val catalog = CatalogServers(
        phishIn = mapOf(
            "/shows/1997-11-17" to """{
                "date":"1997-11-17","venue_name":"Hampton Coliseum","audio_status":"complete",
                "tracks":[
                    {"id":1,"title":"Intro","position":1,"duration":600000,"audio_status":"complete","mp3_url":"https://example.invalid/1.mp3"},
                    {"id":2,"title":"Free","position":2,"duration":600000,"audio_status":"complete","mp3_url":"https://example.invalid/2.mp3"},
                    {"id":3,"title":"Tweezer","position":3,"duration":600000,"audio_status":"complete","mp3_url":"https://example.invalid/3.mp3"}
                ]
            }""",
        ),
    )

    @Before
    fun setUp() {
        catalog.start()
        app = ApplicationProvider.getApplicationContext<Application>()
        // The ViewModel restores Now Playing from the app-wide database, which outlives each test
        // class: a row left by PlaybackServiceResumeTest for this same show was restored here.
        runBlocking(Dispatchers.IO) { PhishInDb.get(app).clearAllTables() }
        server = MockWebServer()
        server.start()
        SyncApi.baseUrl = server.url("/")
        SyncSession.init(app)
        SyncSession.unlink()
        db = Room.inMemoryDatabaseBuilder(app, PhishInDb::class.java).allowMainThreadQueries().build()
        claimPairing()
        // The ViewModel restores Now Playing from the app-wide database, a static singleton
        // that outlives a test. A row another test class left there is restored ahead of the
        // pulled one and satisfies the queue-key wait with the wrong track.
        runBlocking(Dispatchers.IO) { PhishInDb.get(app).clearAllTables() }
    }

    @After
    fun tearDown() {
        db.close()
        server.shutdown()
        catalog.shutdown()
        SyncSession.unlink()
        SyncApi.baseUrl = "https://couch-tour-sync.mkastellec.workers.dev".toHttpUrl()
    }

    private fun claimPairing() = runBlocking {
        server.enqueue(MockResponse().setBody("""{"deviceId":"d2","deviceToken":"ct_y"}"""))
        SyncSession.claimPairing("ABCD1234")
        server.takeRequest() // the pair/claim request itself
    }

    private fun enqueuePulledRow() {
        server.enqueue(
            MockResponse().setResponseCode(200).setBody(
            """{"seq":3,"changes":[{"queueKey":"show:1997-11-17","title":"1997-11-17","subtitle":"Hampton Coliseum","artUrl":null,"trackIndex":2,"positionMs":9000,"trackTitle":"Tweezer","updatedAt":5000,"finished":false,"dismissed":false,"artist":"Phish","deletedAt":null}]}"""),
        )
    }

    private fun mediaItem(title: String) = MediaItem.Builder()
        .setMediaId(title)
        .setUri("https://invalid")
        .setMimeType(MimeTypes.AUDIO_MPEG)
        .setMediaMetadata(MediaMetadata.Builder().setTitle(title).build())
        .build()

    /** Pumps the main looper until the ViewModel has applied the pulled row, or a deadline passes. */
    private fun waitUntilNowPlayingMatches(vm: PlayerViewModel, expectedKey: String) {
        val deadline = System.currentTimeMillis() + 5_000
        while (System.currentTimeMillis() < deadline && vm.state.value.queueKey != expectedKey) {
            Thread.sleep(20)
            org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
        }
    }

    @Test
    fun `remote newer while paused → Now Playing updates`() {
        val fake = FakePlayer()
        val vm = playerViewModelForTest()
        vm.attach(fake) // idle/paused, no queue loaded

        enqueuePulledRow()
        runBlocking { SyncSession.sync(db.progressDao()) }

        waitUntilNowPlayingMatches(vm, "show:1997-11-17")

        val state = vm.state.value
        assertEquals("show:1997-11-17", state.queueKey)
        assertEquals("Tweezer", state.trackTitle)
        assertEquals(9000L, state.positionMs)
        assertFalse(state.isPlaying)
        // The real queue is loaded, not a stand-in: Play must have the whole show to play.
        assertEquals(3, fake.mediaItemCount)
        assertEquals(2, fake.currentMediaItemIndex)
    }

    @Test
    fun `pull finishing before the controller connects still reaches Now Playing`() {
        enqueuePulledRow()
        runBlocking { SyncSession.sync(db.progressDao()) }

        val vm = playerViewModelForTest()
        val fake = FakePlayer()
        vm.attach(fake) // connects after the pull

        waitUntilNowPlayingMatches(vm, "show:1997-11-17")
        assertEquals("Tweezer", vm.state.value.trackTitle)
    }

    @Test
    fun `buffering toward play counts as active so a pull leaves it alone`() {
        val fake = FakePlayer()
        fake.setMediaItems(listOf(mediaItem("Old Track")), 0, 0L)
        fake.setPlayWhenReady(true)
        val vm = playerViewModelForTest()
        vm.attach(fake)
        val remote = Progress(
            queueKey = "show:1997-11-17", title = "t", subtitle = "s", artUrl = null,
            trackIndex = 2, positionMs = 9000, trackTitle = "Tweezer", updatedAt = 5000, artist = "Phish",
        )
        assertFalse(vm.shouldApplyRemoteProgress(true, "show:other", 0, 0L, remote))
        assertTrue(vm.shouldApplyRemoteProgress(false, "show:other", 0, 0L, remote))
        // Same show already loaded where the remote says: nothing to do; moved: refresh.
        assertFalse(vm.shouldApplyRemoteProgress(false, remote.queueKey, 2, 9500L, remote))
        assertTrue(vm.shouldApplyRemoteProgress(false, remote.queueKey, 2, 60_000L, remote))
        assertTrue(vm.shouldApplyRemoteProgress(false, remote.queueKey, 1, 9000L, remote))
    }

    @Test
    fun `pulled row older than a local In Progress row surfaces the local top row`() {
        runBlocking {
            db.progressDao().put(
                Progress(
                    queueKey = "show:1998-01-01", title = "1998-01-01", subtitle = "x", artUrl = null,
                    trackIndex = 0, positionMs = 1, trackTitle = "Local", updatedAt = 9_000, artist = "Phish",
                ),
            )
            enqueuePulledRow() // updatedAt 5000, older than the local row
            SyncSession.sync(db.progressDao())
        }
        assertEquals("show:1998-01-01", SyncSession.lastPulledProgress.value!!.queueKey)
    }

    @Test
    fun `remote row while actively playing → Now Playing left untouched`() {
        val fake = FakePlayer()
        fake.setMediaItems(listOf(mediaItem("Old Track")), 0, 0L)
        fake.setPlayWhenReady(true) // actively playing

        val vm = playerViewModelForTest()
        vm.attach(fake)

        val before = vm.state.value
        assertTrue(before.isPlaying)
        assertEquals("Old Track", before.trackTitle)

        enqueuePulledRow()
        runBlocking { SyncSession.sync(db.progressDao()) }

        // Give the idle rule every chance to fire, then confirm nothing changed.
        repeat(50) {
            Thread.sleep(20)
            org.robolectric.Shadows.shadowOf(Looper.getMainLooper()).idle()
        }
        val after = vm.state.value
        assertTrue(after.isPlaying)
        assertEquals("Old Track", after.trackTitle)
        assertNull(after.queueKey)
        assertEquals(1, fake.mediaItemCount)
        // Sync surfaced the pulled row (In Progress would update), but Now Playing is untouched.
        assertEquals("show:1997-11-17", SyncSession.lastPulledProgress.value!!.queueKey)
    }

    @kotlinx.serialization.Serializable
    private data class SyncMergeCase(
        val name: String,
        val local: SyncProgressWire? = null,
        val pulled: SyncProgressWire,
        val expected: SyncProgressWire,
    )

    @Test
    fun `shared LWW merge cases agree with expected winner`() = runBlocking {
        val raw = javaClass.classLoader!!.getResourceAsStream("fixtures/sync_merge_cases.json")!!
            .bufferedReader().use { it.readText() }
        val cases = kotlinx.serialization.json.Json.decodeFromString<List<SyncMergeCase>>(raw)
        assertTrue(cases.isNotEmpty())

        for (case in cases) {
            db.clearAllTables()
            case.local?.let { db.progressDao().put(it.toEntity()) }
            db.progressDao().applyFromSync(case.pulled.toEntity())
            val actual = db.progressDao().changedSince(0L).singleOrNull()
            assertEquals(case.name, case.expected.toEntity(), actual)
        }
    }

    @Test
    fun `sync_contract_v1 round-trips request and response with zero dropped fields`() {
        val raw = javaClass.classLoader!!.getResourceAsStream("fixtures/sync_contract_v1.json")!!
            .bufferedReader().use { it.readText() }
        val root = SyncApi.json.parseToJsonElement(raw).jsonObject
        val requestObj = root.getValue("request") as JsonObject
        val responseObj = root.getValue("response") as JsonObject

        val decodedRequest = SyncApi.json.decodeFromJsonElement<SyncRequest>(requestObj)
        val reencodedRequest = SyncApi.json.encodeToJsonElement(SyncRequest.serializer(), decodedRequest)
        assertEquals(requestObj, reencodedRequest)

        val decodedResponse = SyncApi.json.decodeFromJsonElement<SyncResponse>(responseObj)
        val reencodedResponse = SyncApi.json.encodeToJsonElement(SyncResponse.serializer(), decodedResponse)
        assertEquals(responseObj, reencodedResponse)
    }
}
