package dev.mike.couchtour

import android.app.Application
import android.content.Context
import androidx.media3.common.Player
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class StartupRestoreTest {

    private lateinit var app: Application
    private lateinit var db: PhishInDb
    private lateinit var dao: ProgressDao
    private lateinit var server: MockWebServer
    private lateinit var cacheDir: File
    private lateinit var resumeCache: ResumeCache
    private lateinit var gate: StartupGate

    @Before
    fun setUp() {
        app = ApplicationProvider.getApplicationContext()
        db = Room.inMemoryDatabaseBuilder(app, PhishInDb::class.java)
            .allowMainThreadQueries()
            .build()
        dao = db.progressDao()
        server = MockWebServer()
        server.start()
        PhishInApi.baseUrl = server.url("/api/v2")
        RelistenApi.baseUrl = server.url("/relisten/api")
        SyncApi.baseUrl = server.url("/sync")
        cacheDir = File(app.cacheDir, "startup-restore-test-${System.nanoTime()}").apply { mkdirs() }
        resumeCache = ResumeCache(cacheDir)
        gate = StartupGate(initiallyOpen = false)
        DiagnosticsLog.init(app)
        DiagnosticsLog.clear()
    }

    @After
    fun tearDown() {
        server.shutdown()
        if (::db.isInitialized) db.close()
        cacheDir.deleteRecursively()
    }

    private fun sampleShow(date: String = "1997-11-17") = Show(
        date = date,
        venueName = "McNichols Arena",
        tourName = "Fall 1997",
        audioStatus = "complete",
        tracks = listOf(
            Track(
                id = 1L,
                title = "Tweezer",
                position = 1,
                duration = 900_000L,
                setName = "Set 2",
                audioStatus = "complete",
                mp3Url = "https://example.com/tweezer.mp3",
            ),
            Track(
                id = 2L,
                title = "Ghost",
                position = 2,
                duration = 600_000L,
                setName = "Set 2",
                audioStatus = "complete",
                mp3Url = "https://example.com/ghost.mp3",
            ),
        ),
    )

    private fun sampleShowJson(date: String = "1997-11-17"): String = """
        {
          "date": "$date",
          "venue_name": "McNichols Arena",
          "tour_name": "Fall 1997",
          "audio_status": "complete",
          "tracks": [
            {
              "id": 1,
              "title": "Tweezer",
              "position": 1,
              "duration": 900000,
              "set_name": "Set 2",
              "audio_status": "complete",
              "mp3_url": "https://example.com/tweezer.mp3"
            },
            {
              "id": 2,
              "title": "Ghost",
              "position": 2,
              "duration": 600000,
              "set_name": "Set 2",
              "audio_status": "complete",
              "mp3_url": "https://example.com/ghost.mp3"
            }
          ]
        }
    """.trimIndent()

    @Test
    fun `cache hit restores Now Playing prepared and paused with zero network requests`() = runBlocking {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest) = MockResponse().setResponseCode(500)
        }
        val key = showQueueKey("1997-11-17")
        val saved = Progress(
            queueKey = key,
            title = "1997-11-17",
            subtitle = "McNichols Arena · Denver, CO",
            artUrl = null,
            trackIndex = 1,
            positionMs = 45_000L,
            trackTitle = "Ghost",
            updatedAt = 5_000L,
            artist = "Phish",
        )
        dao.put(saved)
        resumeCache.putShow(key, sampleShow())

        val vm = PlayerViewModel(app)
        val player = FakePlayer()
        vm.attachForTest(player)

        StartupRestore.restoreNowPlaying(
            progressDao = dao,
            resumeCache = resumeCache,
            startupGate = gate,
            player = player,
            publishPlaceholder = { vm.publishPlaceholder(it) },
            playCachedShow = { show, idx, pos ->
                vm.playShow(show, idx, pos, isResume = true, autoplay = false, fromCache = true)
            },
            loadFromNetwork = { _, _, _, _ -> error("should not hit network on cache hit") },
        )

        assertTrue(gate.ready.value)
        assertEquals(0, server.requestCount)
        assertEquals(2, player.items.size)
        assertEquals(1, player.index)
        assertEquals(45_000L, player.requestedPositionMs)
        assertFalse(player.playWhenReady)
        assertEquals(Player.STATE_READY, player.playbackState)
        DiagnosticsLog.flush()
        assertTrue(DiagnosticsLog.tailLines(50).any { it.contains("startup: now-playing ready") && it.contains("cache=hit") })
    }

    @Test
    fun `cache miss publishes placeholder and show fetch is first request ahead of gated loads`() = runBlocking {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                return when {
                    request.path?.startsWith("/api/v2/shows/1997-11-17") == true ->
                        MockResponse().setBody(sampleShowJson("1997-11-17"))
                    request.path?.startsWith("/api/v2/years") == true ->
                        MockResponse().setBody("[]")
                    else -> MockResponse().setResponseCode(200).setBody("{}")
                }
            }
        }

        val key = showQueueKey("1997-11-17")
        val saved = Progress(
            queueKey = key,
            title = "1997-11-17",
            subtitle = "McNichols Arena · Denver, CO",
            artUrl = null,
            trackIndex = 1,
            positionMs = 33_000L,
            trackTitle = "Ghost",
            updatedAt = 5_000L,
            artist = "Phish",
        )
        dao.put(saved)

        val vm = PlayerViewModel(app)
        val player = FakePlayer()
        vm.attachForTest(player)

        var placeholderSeen = false
        val gatedLoad = async(Dispatchers.IO) {
            gate.await()
            PhishInApi.years()
        }

        StartupRestore.restoreNowPlaying(
            progressDao = dao,
            resumeCache = resumeCache,
            startupGate = gate,
            player = player,
            publishPlaceholder = { p ->
                vm.publishPlaceholder(p)
                val st = vm.state.value
                placeholderSeen = st.hasQueue && st.trackTitle == "Ghost" && st.positionMs == 33_000L
            },
            playCachedShow = { _, _, _ -> error("cache should be empty") },
            loadFromNetwork = { p, ref, idx, pos ->
                vm.loadQueueForRestore(p, ref, idx, pos)
            },
        )

        gatedLoad.await()

        assertTrue(placeholderSeen)
        assertTrue(gate.ready.value)
        val firstReq = server.takeRequest(1, TimeUnit.SECONDS)
        assertTrue("First request should be show fetch, was ${firstReq?.path}", firstReq?.path?.startsWith("/api/v2/shows/1997-11-17") == true)
        assertEquals(2, player.items.size)
        assertEquals(1, player.index)
        assertEquals(33_000L, player.requestedPositionMs)
        assertFalse(player.playWhenReady)
        DiagnosticsLog.flush()
        assertTrue(DiagnosticsLog.tailLines(50).any { it.contains("startup: now-playing ready") && it.contains("cache=miss") })
    }

    @Test
    fun `if restore throws, startup gate still completes`() = runBlocking {
        val key = showQueueKey("1997-11-17")
        dao.put(
            Progress(
                queueKey = key,
                title = "1997-11-17",
                subtitle = "McNichols Arena",
                artUrl = null,
                trackIndex = 0,
                positionMs = 1_000L,
                trackTitle = "Tweezer",
                updatedAt = 5_000L,
                artist = "Phish",
            )
        )
        val vm = PlayerViewModel(app)
        val player = FakePlayer()
        vm.attachForTest(player)

        runCatching {
            StartupRestore.restoreNowPlaying(
                progressDao = dao,
                resumeCache = resumeCache,
                startupGate = gate,
                player = player,
                publishPlaceholder = { vm.publishPlaceholder(it) },
                playCachedShow = { _, _, _ -> },
                loadFromNetwork = { _, _, _, _ -> throw RuntimeException("boom") },
            )
        }

        assertTrue(gate.ready.value)
    }

    private fun sampleRelistenDetail(): ShowDetail {
        val artist = ArtistRef(
            backend = Backend.RELISTEN,
            id = "grateful-dead",
            name = "Grateful Dead",
            hasSets = true,
            hasMultipleSources = true,
        )
        val recId = RecordingId("grateful-dead", "1977-05-08", "src-1")
        return ShowDetail(
            summary = ShowSummary(
                artist = artist,
                date = "1977-05-08",
                venue = "Barton Hall",
                location = "Ithaca, NY",
            ),
            recording = RecordingRef(
                id = "src-1",
                label = "SBD",
                isSoundboard = true,
            ),
            tracks = listOf(
                PlayableTrack(
                    id = "t-1",
                    title = "Scarlet Begonias",
                    setName = "Set 2",
                    position = 1,
                    durationMs = 600_000L,
                    url = "https://example.com/scarlet.mp3",
                    showDate = "1977-05-08",
                    venueName = "Barton Hall",
                    recordingId = recId,
                ),
                PlayableTrack(
                    id = "t-2",
                    title = "Fire on the Mountain",
                    setName = "Set 2",
                    position = 2,
                    durationMs = 700_000L,
                    url = "https://example.com/fire.mp3",
                    showDate = "1977-05-08",
                    venueName = "Barton Hall",
                    recordingId = recId,
                ),
            ),
        )
    }

    @Test
    fun `playRecording caches ShowDetail and StartupRestore restores with zero network requests`() = runBlocking {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest) = MockResponse().setResponseCode(500)
        }
        val detail = sampleRelistenDetail()
        val key = requireNotNull(detail.queueKey)

        val playVm = PlayerViewModel(app)
        val playPlayer = FakePlayer()
        playVm.attachForTest(playPlayer)
        playVm.playRecording(detail, startIndex = 0, startPositionMs = 0L)

        // Allow Dispatchers.IO cache write to finish
        val deadline = System.currentTimeMillis() + 3_000L
        while (playVm.resumeCache.getRecording(key) == null && System.currentTimeMillis() < deadline) {
            kotlinx.coroutines.delay(25L)
        }

        val saved = Progress(
            queueKey = key,
            title = "1977-05-08",
            subtitle = "Barton Hall · Ithaca, NY",
            artUrl = null,
            trackIndex = 1,
            positionMs = 45_000L,
            trackTitle = "Fire on the Mountain",
            updatedAt = 5_000L,
            artist = "Grateful Dead",
        )
        dao.put(saved)

        val restoreVm = PlayerViewModel(app)
        val restorePlayer = FakePlayer()
        restoreVm.attachForTest(restorePlayer)

        StartupRestore.restoreNowPlaying(
            progressDao = dao,
            resumeCache = playVm.resumeCache,
            startupGate = gate,
            player = restorePlayer,
            publishPlaceholder = { restoreVm.publishPlaceholder(it) },
            playCachedShow = { _, _, _ -> error("unexpected show") },
            playCachedRecording = { cachedDetail, idx, pos ->
                restoreVm.playRecording(cachedDetail, idx, pos, isResume = true, autoplay = false, fromCache = true)
            },
            loadFromNetwork = { _, _, _, _ -> error("should not hit network on cache hit") },
        )

        assertTrue(gate.ready.value)
        assertEquals(0, server.requestCount)
        assertEquals(2, restorePlayer.items.size)
        assertEquals(1, restorePlayer.index)
        assertEquals(45_000L, restorePlayer.requestedPositionMs)
        assertFalse(restorePlayer.playWhenReady)
        DiagnosticsLog.flush()
        assertTrue(DiagnosticsLog.tailLines(50).any { it.contains("startup: now-playing ready") && it.contains("cache=hit") })
    }

    @Test
    fun `skips ytlist progress rows without hitting network`() = runBlocking {
        val saved = Progress(
            queueKey = ytlistQueueKey("PLabc123"),
            title = "YouTube Playlist",
            subtitle = "YouTube",
            artUrl = null,
            trackIndex = 0,
            positionMs = 10_000L,
            trackTitle = "Track 1",
            updatedAt = 5_000L,
            artist = "Phish",
        )
        dao.put(saved)

        val vm = PlayerViewModel(app)
        val player = FakePlayer()
        vm.attachForTest(player)

        StartupRestore.restoreNowPlaying(
            progressDao = dao,
            resumeCache = resumeCache,
            startupGate = gate,
            player = player,
            publishPlaceholder = { error("should not publish placeholder for ytlist") },
            playCachedShow = { _, _, _ -> error("unexpected show") },
            loadFromNetwork = { _, _, _, _ -> error("should not hit network for ytlist") },
        )

        assertTrue(gate.ready.value)
        assertEquals(0, player.items.size)
    }

    private fun fillerShow(date: String = "1997-11-17") = Show(
        date = date,
        venueName = "McNichols Arena",
        tourName = "Fall 1997",
        audioStatus = "complete",
        tracks = listOf("Intro", "Tweezer", "Crowd Noise", "Ghost", "YEM").mapIndexed { idx, title ->
            Track(
                id = (idx + 1).toLong(),
                title = title,
                position = idx + 1,
                duration = 300_000L,
                setName = "Set 1",
                audioStatus = "complete",
                mp3Url = "https://example.com/${idx + 1}.mp3",
            )
        },
    )

    @Test
    fun `cache hit with skipFiller resumes on Ghost across matching and opposite settings`() = runBlocking {
        PlaybackSettings.init(app)
        try {
            val key = showQueueKey("1997-11-17")
            val show = fillerShow()
            resumeCache.putShow(key, show)

            // 1. Saved with skipFiller=true (filtered index 1 = Ghost), restored with skipFiller=true
            PlaybackSettings.setSkipFiller(true)
            dao.put(
                Progress(
                    queueKey = key,
                    title = "1997-11-17",
                    subtitle = "McNichols Arena",
                    artUrl = null,
                    trackIndex = 1,
                    positionMs = 45_000L,
                    trackTitle = "Ghost",
                    updatedAt = 5_000L,
                    artist = "Phish",
                )
            )
            val vm1 = PlayerViewModel(app)
            val p1 = FakePlayer()
            vm1.attachForTest(p1)
            StartupRestore.restoreNowPlaying(
                progressDao = dao,
                resumeCache = resumeCache,
                startupGate = StartupGate(initiallyOpen = false),
                player = p1,
                publishPlaceholder = { vm1.publishPlaceholder(it) },
                playCachedShow = { s, idx, pos -> vm1.playShow(s, idx, pos, isResume = true, autoplay = false, fromCache = true) },
                loadFromNetwork = { _, _, _, _ -> error("should not hit network") },
            )
            assertEquals(listOf("Tweezer", "Ghost", "YEM"), p1.items.map { it.mediaMetadata.title.toString() })
            assertEquals(1, p1.index)
            assertEquals("Ghost", p1.items[p1.index].mediaMetadata.title.toString())

            // 2. Saved with skipFiller=true (index 1 = Ghost), restored with skipFiller=false
            PlaybackSettings.setSkipFiller(false)
            val vm2 = PlayerViewModel(app)
            val p2 = FakePlayer()
            vm2.attachForTest(p2)
            StartupRestore.restoreNowPlaying(
                progressDao = dao,
                resumeCache = resumeCache,
                startupGate = StartupGate(initiallyOpen = false),
                player = p2,
                publishPlaceholder = { vm2.publishPlaceholder(it) },
                playCachedShow = { s, idx, pos -> vm2.playShow(s, idx, pos, isResume = true, autoplay = false, fromCache = true) },
                loadFromNetwork = { _, _, _, _ -> error("should not hit network") },
            )
            assertEquals(listOf("Intro", "Tweezer", "Crowd Noise", "Ghost", "YEM"), p2.items.map { it.mediaMetadata.title.toString() })
            assertEquals(3, p2.index)
            assertEquals("Ghost", p2.items[p2.index].mediaMetadata.title.toString())

            // 3. Saved with skipFiller=false (index 3 = Ghost), restored with skipFiller=true
            PlaybackSettings.setSkipFiller(true)
            dao.put(
                Progress(
                    queueKey = key,
                    title = "1997-11-17",
                    subtitle = "McNichols Arena",
                    artUrl = null,
                    trackIndex = 3,
                    positionMs = 45_000L,
                    trackTitle = "Ghost",
                    updatedAt = 6_000L,
                    artist = "Phish",
                )
            )
            val vm3 = PlayerViewModel(app)
            val p3 = FakePlayer()
            vm3.attachForTest(p3)
            StartupRestore.restoreNowPlaying(
                progressDao = dao,
                resumeCache = resumeCache,
                startupGate = StartupGate(initiallyOpen = false),
                player = p3,
                publishPlaceholder = { vm3.publishPlaceholder(it) },
                playCachedShow = { s, idx, pos -> vm3.playShow(s, idx, pos, isResume = true, autoplay = false, fromCache = true) },
                loadFromNetwork = { _, _, _, _ -> error("should not hit network") },
            )
            assertEquals(listOf("Tweezer", "Ghost", "YEM"), p3.items.map { it.mediaMetadata.title.toString() })
            assertEquals(1, p3.index)
            assertEquals("Ghost", p3.items[p3.index].mediaMetadata.title.toString())
        } finally {
            PlaybackSettings.setSkipFiller(false)
        }
    }
}
