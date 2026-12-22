package dev.mike.couchtour

import android.app.Application
import android.content.ComponentName
import android.os.Looper
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ServiceController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class PlaybackServiceResumeTest {

    private lateinit var serviceController: ServiceController<PlaybackService>
    private lateinit var service: PlaybackService
    private lateinit var controller: MediaController
    private var serviceDestroyedInTest = false
    private val queueKey = "show:1997-11-22"

    private val servers = CatalogServers(
        phishIn = mapOf(
            "/shows/1997-11-22" to """{
                "date":"1997-11-22","venue_name":"Hampton Coliseum","audio_status":"complete",
                "tracks":[
                    {"id":1,"title":"Tweezer","position":1,"duration":600000,"audio_status":"complete",
                     "mp3_url":"https://example.invalid/1.mp3"},
                    {"id":2,"title":"Black-Eyed Katy","position":2,"duration":600000,"audio_status":"complete",
                     "mp3_url":"https://example.invalid/2.mp3"},
                    {"id":3,"title":"Halley's Comet","position":3,"duration":600000,"audio_status":"complete",
                     "mp3_url":"https://example.invalid/3.mp3"}
                ]
            }""",
            "/shows/1997-11-17" to """{
                "date":"1997-11-17","venue_name":"McNichols Arena","audio_status":"complete",
                "tracks":[
                    {"id":1,"title":"Intro","position":1,"duration":60000,"audio_status":"complete",
                     "mp3_url":"https://example.invalid/1.mp3"},
                    {"id":2,"title":"Tweezer","position":2,"duration":600000,"audio_status":"complete",
                     "mp3_url":"https://example.invalid/2.mp3"},
                    {"id":3,"title":"Crowd Noise","position":3,"duration":60000,"audio_status":"complete",
                     "mp3_url":"https://example.invalid/3.mp3"},
                    {"id":4,"title":"Ghost","position":4,"duration":600000,"audio_status":"complete",
                     "mp3_url":"https://example.invalid/4.mp3"},
                    {"id":5,"title":"YEM","position":5,"duration":600000,"audio_status":"complete",
                     "mp3_url":"https://example.invalid/5.mp3"}
                ]
            }""",
        ),
        relisten = mapOf(
            "/v3/artists" to """[{"uuid":"a-1","name":"Widespread Panic","slug":"widespread-panic","show_count":100}]""",
            // The real RelistenApi.show path (v2) and the required track `uuid`: with either
            // wrong the resume never loads a queue and the test passes without exercising it.
            "/v2/artists/widespread-panic/shows/2000-05-06" to """{
                "id":1001,"display_date":"2000-05-06",
                "sources":[{
                    "id":2001,"uuid":"src-1234",
                    "sets":[{
                        "index":1,"name":"Set 1",
                        "tracks":[
                            {"uuid":"t-3001","title":"Chilly Water","duration":400,"mp3_url":"https://example.invalid/rec1.mp3"},
                            {"uuid":"t-3002","title":"Space Wrangler","duration":500,"mp3_url":"https://example.invalid/rec2.mp3"},
                            {"uuid":"t-3003","title":"Pigeons","duration":600,"mp3_url":"https://example.invalid/rec3.mp3"}
                        ]
                    }]
                }]
            }""",
        ),
    )

    @Before
    fun setUp() {
        servers.start()
        val app = ApplicationProvider.getApplicationContext<Application>()
        shadowOf(app).declareComponentUnbindable(ComponentName(app, PlaybackService::class.java))

        serviceController = Robolectric.buildService(PlaybackService::class.java).create()
        service = serviceController.get()

        val token = service.session!!.token
        val future = MediaController.Builder(app, token).buildAsync()
        shadowOf(Looper.getMainLooper()).idle()
        controller = future.get()
    }

    @After
    fun tearDown() {
        if (!serviceDestroyedInTest) {
            controller.release()
            serviceController.destroy()
        }
        servers.shutdown()
    }

    @Test
    fun `initial preparation callback with zero position does not clobber saved resume position`() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val dao = PhishInDb.get(app).progressDao()

        val saved = Progress(
            queueKey = queueKey,
            title = "1997-11-22",
            subtitle = "Hampton Coliseum",
            artUrl = null,
            trackIndex = 2,
            positionMs = 45_000L,
            trackTitle = "Halley's Comet",
            updatedAt = 1_000L,
            artist = "Phish",
        )
        runBlocking { dao.put(saved) }

        val vm = PlayerViewModel(app)
        vm.attach(controller)

        // Trigger resume through ViewModel
        vm.resume(saved)

        val deadline = System.currentTimeMillis() + 5_000
        while (controller.mediaItemCount == 0 && System.currentTimeMillis() < deadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }
        assertEquals("Queue should be loaded into player", 3, controller.mediaItemCount)

        // Before playback starts, player is at position 0 (e.g. seeking/buffering stream)
        // Simulate preparation callback while position is 0
        service.session!!.player.seekTo(2, 0L)
        service.playerListener.onPlaybackStateChanged(Player.STATE_BUFFERING)

        shadowOf(Looper.getMainLooper()).idle()
        org.robolectric.shadows.ShadowLooper.runUiThreadTasksIncludingDelayedTasks()
        shadowOf(Looper.getMainLooper()).idle()

        val recorded = runBlocking { dao.get(queueKey) }
        assertNotNull("Progress should be saved in DB", recorded)
        assertEquals("Track index must remain at the saved non-first track", 2, recorded!!.trackIndex)
        assertEquals("Position must remain at the saved nonzero timestamp", 45_000L, recorded.positionMs)
        // Title must describe the retained track, not the track-0 item the player passed through.
        assertEquals("Track title must match the retained track index", "Halley's Comet", recorded.trackTitle)
    }

    @Test
    fun `initial transition callback for track 0 during resume does not clobber saved track index`() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val dao = PhishInDb.get(app).progressDao()

        val saved = Progress(
            queueKey = queueKey,
            title = "1997-11-22",
            subtitle = "Hampton Coliseum",
            artUrl = null,
            trackIndex = 2,
            positionMs = 45_000L,
            trackTitle = "Halley's Comet",
            updatedAt = 1_000L,
            artist = "Phish",
        )
        runBlocking { dao.put(saved) }

        val vm = PlayerViewModel(app)
        vm.attach(controller)

        // Trigger resume through ViewModel
        vm.resume(saved)

        val deadline = System.currentTimeMillis() + 5_000
        while (controller.mediaItemCount == 0 && System.currentTimeMillis() < deadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }
        assertEquals("Queue should be loaded into player", 3, controller.mediaItemCount)

        // Simulate initial transition callback through track 0 before reaching track 2
        service.session!!.player.seekTo(0, 0L)
        service.playerListener.onMediaItemTransition(
            service.session!!.player.getMediaItemAt(0),
            Player.MEDIA_ITEM_TRANSITION_REASON_PLAYLIST_CHANGED
        )

        shadowOf(Looper.getMainLooper()).idle()
        org.robolectric.shadows.ShadowLooper.runUiThreadTasksIncludingDelayedTasks()
        shadowOf(Looper.getMainLooper()).idle()

        val recorded = runBlocking { dao.get(queueKey) }
        assertNotNull("Progress should be saved in DB", recorded)
        assertEquals("Track index must remain at the saved non-first track", 2, recorded!!.trackIndex)
        assertEquals("Position must remain at the saved nonzero timestamp", 45_000L, recorded.positionMs)
        // Title must describe the retained track, not the track-0 item the player passed through.
        assertEquals("Track title must match the retained track index", "Halley's Comet", recorded.trackTitle)
    }

    @Test
    fun `recording resume for non-phish artist preserves saved track and position`() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val dao = PhishInDb.get(app).progressDao()

        val recordingKey = "relisten:widespread-panic/2000-05-06/src-1234"
        val saved = Progress(
            queueKey = recordingKey,
            title = "2000-05-06",
            subtitle = "Oak Mountain",
            artUrl = null,
            trackIndex = 1,
            positionMs = 65_000L,
            trackTitle = "Space Wrangler",
            updatedAt = 1_000L,
            artist = "Widespread Panic",
        )
        runBlocking { dao.put(saved) }

        val vm = PlayerViewModel(app)
        vm.attach(controller)

        vm.resume(saved)

        val deadline = System.currentTimeMillis() + 5_000
        while (controller.mediaItemCount == 0 && System.currentTimeMillis() < deadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }
        assertEquals("Queue should be loaded into player", 3, controller.mediaItemCount)

        // Simulate initial buffering callback while position is 0
        service.session!!.player.seekTo(1, 0L)
        service.playerListener.onPlaybackStateChanged(Player.STATE_BUFFERING)

        shadowOf(Looper.getMainLooper()).idle()
        org.robolectric.shadows.ShadowLooper.runUiThreadTasksIncludingDelayedTasks()
        shadowOf(Looper.getMainLooper()).idle()

        val recorded = runBlocking { dao.get(recordingKey) }
        assertNotNull("Recording progress should be in DB", recorded)
        assertEquals("Track index must remain at saved track", 1, recorded!!.trackIndex)
        assertEquals("Position must remain at saved timestamp", 65_000L, recorded.positionMs)
    }

    @Test
    fun `progress updates naturally once playback advances past resume timestamp`() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val dao = PhishInDb.get(app).progressDao()

        val saved = Progress(
            queueKey = queueKey,
            title = "1997-11-22",
            subtitle = "Hampton Coliseum",
            artUrl = null,
            trackIndex = 2,
            positionMs = 45_000L,
            trackTitle = "Halley's Comet",
            updatedAt = 1_000L,
            artist = "Phish",
        )
        runBlocking { dao.put(saved) }

        val vm = PlayerViewModel(app)
        vm.attach(controller)

        vm.resume(saved)

        val deadline = System.currentTimeMillis() + 5_000
        while (controller.mediaItemCount == 0 && System.currentTimeMillis() < deadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }
        assertEquals("Queue should be loaded into player", 3, controller.mediaItemCount)

        // Playback advances to 50_000ms and pauses
        service.session!!.player.seekTo(2, 50_000L)
        service.playerListener.onIsPlayingChanged(false)

        shadowOf(Looper.getMainLooper()).idle()
        org.robolectric.shadows.ShadowLooper.runUiThreadTasksIncludingDelayedTasks()
        shadowOf(Looper.getMainLooper()).idle()

        val recorded = runBlocking { dao.get(queueKey) }
        assertNotNull("Progress should be saved in DB", recorded)
        assertEquals(2, recorded!!.trackIndex)
        assertEquals("Position should advance to new timestamp", 50_000L, recorded.positionMs)
    }

    @Test
    fun `moving to an earlier track after reaching resume target saves that track and position`() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val dao = PhishInDb.get(app).progressDao()

        val saved = Progress(
            queueKey = queueKey,
            title = "1997-11-22",
            subtitle = "Hampton Coliseum",
            artUrl = null,
            trackIndex = 2,
            positionMs = 45_000L,
            trackTitle = "Halley's Comet",
            updatedAt = 1_000L,
            artist = "Phish",
        )
        runBlocking { dao.put(saved) }

        val vm = PlayerViewModel(app)
        vm.attach(controller)
        vm.resume(saved)

        val deadline = System.currentTimeMillis() + 5_000
        while (controller.mediaItemCount == 0 && System.currentTimeMillis() < deadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }
        assertEquals("Queue should be loaded into player", 3, controller.mediaItemCount)

        // Player reaches the resume target.
        service.playerListener.onPlaybackStateChanged(Player.STATE_READY)

        // User goes back to track 0 and plays to 2:00, then pauses.
        service.session!!.player.seekTo(0, 120_000L)
        service.playerListener.onMediaItemTransition(
            service.session!!.player.getMediaItemAt(0),
            Player.MEDIA_ITEM_TRANSITION_REASON_SEEK,
        )
        service.playerListener.onIsPlayingChanged(false)

        val saveDeadline = System.currentTimeMillis() + 5_000
        while (runBlocking { dao.get(queueKey) }?.trackIndex != 0 && System.currentTimeMillis() < saveDeadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }

        val recorded = runBlocking { dao.get(queueKey) }
        assertNotNull("Progress should be saved in DB", recorded)
        assertEquals("Track index must update to earlier track", 0, recorded!!.trackIndex)
        assertEquals("Track title must match earlier track", "Tweezer", recorded.trackTitle)
        assertEquals("Position must match earlier track position", 120_000L, recorded.positionMs)
    }

    @Test
    fun `rewinding within resumed track after reaching resume target saves earlier position`() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val dao = PhishInDb.get(app).progressDao()

        val saved = Progress(
            queueKey = queueKey,
            title = "1997-11-22",
            subtitle = "Hampton Coliseum",
            artUrl = null,
            trackIndex = 2,
            positionMs = 45_000L,
            trackTitle = "Halley's Comet",
            updatedAt = 1_000L,
            artist = "Phish",
        )
        runBlocking { dao.put(saved) }

        val vm = PlayerViewModel(app)
        vm.attach(controller)
        vm.resume(saved)

        val deadline = System.currentTimeMillis() + 5_000
        while (controller.mediaItemCount == 0 && System.currentTimeMillis() < deadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }
        assertEquals("Queue should be loaded into player", 3, controller.mediaItemCount)

        // Player reaches the resume target.
        service.playerListener.onPlaybackStateChanged(Player.STATE_READY)

        // User rewinds within track 2 to 0:10 and pauses.
        service.session!!.player.seekTo(2, 10_000L)
        service.playerListener.onIsPlayingChanged(false)

        val saveDeadline = System.currentTimeMillis() + 5_000
        while (runBlocking { dao.get(queueKey) }?.positionMs != 10_000L && System.currentTimeMillis() < saveDeadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }

        val recorded = runBlocking { dao.get(queueKey) }
        assertNotNull("Progress should be saved in DB", recorded)
        assertEquals("Track index must remain at track 2", 2, recorded!!.trackIndex)
        assertEquals("Track title must remain Halley's Comet", "Halley's Comet", recorded.trackTitle)
        assertEquals("Position must update to rewound timestamp", 10_000L, recorded.positionMs)
    }

    @Test
    fun `archive and m3u queues resume back into items and an unknown hash resumes nothing`() {
        val ext = ExternalServers()
        ext.start()
        try {
            ext.m3uBody = ExternalServers.M3U_V2
            ExternalSourcesStore.init(ApplicationProvider.getApplicationContext())
            ExternalSourcesStore.clearForTest()
            val m3u = ExternalSourceRef.M3u(ExternalServers.M3U_URL)
            ExternalSourcesStore.upsert(m3u, "Christmas")

            val archiveKey = archiveQueueKey(ExternalServers.ARCHIVE_ID)
            val archiveItems = runBlocking { externalResumeItems(parseQueueKey(archiveKey)!!) }
            assertEquals(63, archiveItems.size)
            assertEquals(archiveKey, archiveItems.first().mediaMetadata.extras?.getString(Keys.QUEUE_KEY))

            val m3uKey = m3uQueueKey(m3u.url)
            val m3uItems = runBlocking { externalResumeItems(parseQueueKey(m3uKey)!!) }
            assertEquals(listOf("Alpha Song", "Gamma Song"), m3uItems.map { it.mediaMetadata.title.toString() })
            assertEquals(m3uKey, m3uItems.first().mediaMetadata.extras?.getString(Keys.QUEUE_KEY))

            val unknown = parseQueueKey("m3u:" + "0".repeat(64))!!
            assertEquals(emptyList<Any>(), runBlocking { externalResumeItems(unknown) })

            // And through the phone's resume path, into the real player.
            val app = ApplicationProvider.getApplicationContext<Application>()
            val vm = PlayerViewModel(app)
            vm.attach(controller)
            vm.resume(
                Progress(
                    queueKey = m3uKey, title = "Christmas", subtitle = "M3U playlist", artUrl = null,
                    trackIndex = 1, positionMs = 12_000L, trackTitle = "Gamma Song", updatedAt = 1L, artist = "Christmas",
                )
            )
            val deadline = System.currentTimeMillis() + 5_000
            while (controller.mediaItemCount == 0 && System.currentTimeMillis() < deadline) {
                Thread.sleep(20)
                shadowOf(Looper.getMainLooper()).idle()
            }
            assertEquals(2, controller.mediaItemCount)
        } finally {
            ext.shutdown()
        }
    }
    // #1087: the record arrived through /sync; this device never opened the playlist itself.
    @Test
    fun `an m3u row resumes from a synced record with no local open`() {
        val ext = ExternalServers()
        ext.start()
        try {
            ext.m3uBody = ExternalServers.M3U_V2
            ExternalSourcesStore.init(ApplicationProvider.getApplicationContext())
            ExternalSourcesStore.clearForTest()
            val m3uKey = m3uQueueKey(ExternalServers.M3U_URL)
            ExternalSourcesStore.applyFromSync(
                listOf(ExternalSourceRecord(m3uKey, "m3u", ExternalServers.M3U_URL, "Christmas", false, 1L, 2L))
            )

            val app = ApplicationProvider.getApplicationContext<Application>()
            val vm = PlayerViewModel(app)
            vm.attach(controller)
            vm.resume(
                Progress(
                    queueKey = m3uKey, title = "Christmas", subtitle = "M3U playlist", artUrl = null,
                    trackIndex = 1, positionMs = 12_000L, trackTitle = "Gamma Song", updatedAt = 1L, artist = "Christmas",
                )
            )
            val deadline = System.currentTimeMillis() + 5_000
            while (controller.mediaItemCount == 0 && System.currentTimeMillis() < deadline) {
                Thread.sleep(20)
                shadowOf(Looper.getMainLooper()).idle()
            }
            assertEquals(2, controller.mediaItemCount)
            assertEquals(1, controller.currentMediaItemIndex)
        } finally {
            ext.shutdown()
        }
    }

    @Test
    fun `an m3u row with neither a local nor a synced record says so instead of failing silently`() {
        ExternalSourcesStore.init(ApplicationProvider.getApplicationContext())
        ExternalSourcesStore.clearForTest()
        org.robolectric.shadows.ShadowToast.reset()
        val app = ApplicationProvider.getApplicationContext<Application>()
        val vm = PlayerViewModel(app)
        vm.attach(controller)
        vm.resume(
            Progress(
                queueKey = "m3u:" + "0".repeat(64), title = "Christmas", subtitle = "M3U playlist", artUrl = null,
                trackIndex = 1, positionMs = 12_000L, trackTitle = "Gamma Song", updatedAt = 1L, artist = "Christmas",
            )
        )
        val deadline = System.currentTimeMillis() + 5_000
        while (org.robolectric.shadows.ShadowToast.getTextOfLatestToast() == null && System.currentTimeMillis() < deadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }
        assertEquals(M3U_MISSING_RECORD_MESSAGE, org.robolectric.shadows.ShadowToast.getTextOfLatestToast())
        assertEquals(0, controller.mediaItemCount)
    }

    private fun withEditedM3u(block: (m3uKey: String) -> Unit) {
        val ext = ExternalServers()
        ext.start()
        try {
            ext.m3uBody = ExternalServers.M3U_V2
            ExternalSourcesStore.init(ApplicationProvider.getApplicationContext())
            ExternalSourcesStore.clearForTest()
            val m3u = ExternalSourceRef.M3u(ExternalServers.M3U_URL)
            ExternalSourcesStore.upsert(m3u, "Christmas")
            block(m3uQueueKey(m3u.url))
        } finally {
            ext.shutdown()
        }
    }

    // Saved while the list was M3U_V1 ([Alpha, Beta]); upstream now serves M3U_V2
    // ([Alpha, Gamma]), so "Beta Song" is gone and index 1 now holds a different track.
    private fun staleBetaProgress(key: String) = Progress(
        queueKey = key, title = "Christmas", subtitle = "M3U playlist", artUrl = null,
        trackIndex = 1, positionMs = 12_000L, trackTitle = "Beta Song", updatedAt = 1L, artist = "Christmas",
    )

    @Test
    fun `m3u resume whose saved track was removed upstream starts from the top on the phone`() {
        withEditedM3u { key ->
            val app = ApplicationProvider.getApplicationContext<Application>()
            val vm = PlayerViewModel(app)
            vm.attach(controller)
            vm.resume(staleBetaProgress(key))
            val deadline = System.currentTimeMillis() + 5_000
            while (controller.mediaItemCount == 0 && System.currentTimeMillis() < deadline) {
                Thread.sleep(20)
                shadowOf(Looper.getMainLooper()).idle()
            }
            assertEquals(2, controller.mediaItemCount)
            assertEquals("must not land on Gamma Song at the stale index", 0, controller.currentMediaItemIndex)
            assertEquals(0L, controller.currentPosition)
        }
    }

    @Test
    fun `m3u resume whose saved track was removed upstream starts from the top in Auto`() {
        withEditedM3u { key ->
            val items = runBlocking {
                ExternalSourcesStore.init(ApplicationProvider.getApplicationContext())
                PhishInDb.get(ApplicationProvider.getApplicationContext()).progressDao().put(staleBetaProgress(key))
                service.resumeChildren(key)
            }
            assertEquals(listOf("Alpha Song", "Gamma Song"), items.map { it.mediaMetadata.title.toString() })
        }
    }

    @Test
    fun `m3u resume follows the saved track to its new index in Auto`() {
        withEditedM3u { key ->
            val items = runBlocking {
                PhishInDb.get(ApplicationProvider.getApplicationContext()).progressDao()
                    .put(staleBetaProgress(key).copy(trackIndex = 0, trackTitle = "Gamma Song"))
                service.resumeChildren(key)
            }
            assertEquals(listOf("Gamma Song"), items.map { it.mediaMetadata.title.toString() })
        }
    }

    @Test
    fun `position change before service destroy is saved to database`() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val dao = PhishInDb.get(app).progressDao()

        val saved = Progress(
            queueKey = queueKey,
            title = "1997-11-22",
            subtitle = "Hampton Coliseum",
            artUrl = null,
            trackIndex = 0,
            positionMs = 10_000L,
            trackTitle = "Tweezer",
            updatedAt = 1_000L,
            artist = "Phish",
        )
        runBlocking { dao.put(saved) }

        val vm = PlayerViewModel(app)
        vm.attach(controller)
        vm.resume(saved)

        val loadDeadline = System.currentTimeMillis() + 5_000
        while (controller.mediaItemCount == 0 && System.currentTimeMillis() < loadDeadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }
        assertEquals("Queue should be loaded into player", 3, controller.mediaItemCount)

        // Seek within the same track so onMediaItemTransition does not save beforehand;
        // only onDestroy's saveNow(enqueuePrefetch = true) will persist the new position.
        val newPositionMs = 42_000L
        service.session!!.player.seekTo(newPositionMs)
        shadowOf(Looper.getMainLooper()).idle()

        serviceDestroyedInTest = true
        controller.release()
        serviceController.destroy()
        shadowOf(Looper.getMainLooper()).idle()

        val saveDeadline = System.currentTimeMillis() + 2_000
        var recorded: Progress? = null
        while (System.currentTimeMillis() < saveDeadline) {
            recorded = runBlocking { dao.get(queueKey) }
            if (recorded?.positionMs == newPositionMs) break
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }
        assertNotNull("Progress should be saved in DB", recorded)
        assertEquals("Last position before destroy should be saved", newPositionMs, recorded!!.positionMs)
    }

    @Test
    fun `resume and auto resumeChildren land on Ghost across skipFiller states`() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val dao = PhishInDb.get(app).progressDao()
        val fillerShowKey = "show:1997-11-17"
        PlaybackSettings.init(app)
        try {
            val vm = PlayerViewModel(app)
            vm.attach(controller)

            // 1. Saved with skipFiller=true (filtered index 1 = Ghost), resumed with skipFiller=true
            PlaybackSettings.setSkipFiller(true)
            val savedFiltered = Progress(
                queueKey = fillerShowKey,
                title = "1997-11-17",
                subtitle = "McNichols Arena",
                artUrl = null,
                trackIndex = 1,
                positionMs = 45_000L,
                trackTitle = "Ghost",
                updatedAt = 2_000L,
                artist = "Phish",
            )
            runBlocking { dao.put(savedFiltered) }

            vm.resume(savedFiltered)
            val d1 = System.currentTimeMillis() + 5_000
            while (controller.mediaItemCount == 0 && System.currentTimeMillis() < d1) {
                Thread.sleep(20)
                shadowOf(Looper.getMainLooper()).idle()
            }
            assertEquals(3, controller.mediaItemCount)
            assertEquals("Ghost", controller.currentMediaItem?.mediaMetadata?.title?.toString())
            assertEquals(1, controller.currentMediaItemIndex)
            assertEquals(
                listOf("Ghost", "YEM"),
                runBlocking { service.resumeChildren(fillerShowKey) }.map { it.mediaMetadata.title.toString() },
            )

            // 2. Saved with skipFiller=true (index 1 = Ghost), resumed with skipFiller=false
            PlaybackSettings.setSkipFiller(false)
            controller.clearMediaItems()
            shadowOf(Looper.getMainLooper()).idle()
            vm.resume(savedFiltered)
            val d2 = System.currentTimeMillis() + 5_000
            while (controller.mediaItemCount == 0 && System.currentTimeMillis() < d2) {
                Thread.sleep(20)
                shadowOf(Looper.getMainLooper()).idle()
            }
            assertEquals(5, controller.mediaItemCount)
            assertEquals("Ghost", controller.currentMediaItem?.mediaMetadata?.title?.toString())
            assertEquals(3, controller.currentMediaItemIndex)
            assertEquals(
                listOf("Ghost", "YEM"),
                runBlocking { service.resumeChildren(fillerShowKey) }.map { it.mediaMetadata.title.toString() },
            )

            // 3. Saved with skipFiller=false (index 3 = Ghost), resumed with skipFiller=true
            PlaybackSettings.setSkipFiller(true)
            val savedUnfiltered = savedFiltered.copy(trackIndex = 3, updatedAt = 3_000L)
            runBlocking { dao.put(savedUnfiltered) }
            controller.clearMediaItems()
            shadowOf(Looper.getMainLooper()).idle()
            vm.resume(savedUnfiltered)
            val d3 = System.currentTimeMillis() + 5_000
            while (controller.mediaItemCount == 0 && System.currentTimeMillis() < d3) {
                Thread.sleep(20)
                shadowOf(Looper.getMainLooper()).idle()
            }
            assertEquals(3, controller.mediaItemCount)
            assertEquals("Ghost", controller.currentMediaItem?.mediaMetadata?.title?.toString())
            assertEquals(1, controller.currentMediaItemIndex)
            assertEquals(
                listOf("Ghost", "YEM"),
                runBlocking { service.resumeChildren(fillerShowKey) }.map { it.mediaMetadata.title.toString() },
            )
        } finally {
            PlaybackSettings.setSkipFiller(false)
        }
    }
}
