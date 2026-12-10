package dev.mike.couchtour

import android.app.Application
import android.content.ComponentName
import android.content.Context
import android.os.Bundle
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.test.core.app.ApplicationProvider
import androidx.work.ListenableWorker
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.testing.TestListenableWorkerBuilder
import androidx.work.testing.WorkManagerTestInitHelper
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ServiceController
import org.robolectric.annotation.Config
import java.io.File

/**
 * #1051: the ListenBrainz core (#1049) wired into PlaybackService's player listener, the
 * encrypted settings, and the background drain worker.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ListenBrainzWiringTest {

    @get:Rule val tmp = TemporaryFolder()

    private val token = "lb-secret-token-0123456789abcdef"
    private lateinit var app: Application
    private lateinit var server: MockWebServer
    private lateinit var settings: ListenBrainzSettings
    private lateinit var queue: ListenQueue
    private var serviceController: ServiceController<PlaybackService>? = null
    private var nowMs = 1_000_000L

    @Before fun setUp() {
        app = ApplicationProvider.getApplicationContext()
        WorkManagerTestInitHelper.initializeTestWorkManager(app)
        server = MockWebServer().also { it.start() }
        settings = ListenBrainzSettings(app.getSharedPreferences("lb-test", Context.MODE_PRIVATE))
        settings.token = token
        settings.enabled = true
        queue = ListenQueue(File(tmp.root, "queue.json"))
        ListenBrainz.install(settings, queue, ListenBrainzClient(server.url("/").toString().trimEnd('/')))
        DiagnosticsLog.resetForTest()
        DiagnosticsLog.initDirectory(tmp.newFolder("diagnostics"), "test")
    }

    @After fun tearDown() {
        serviceController?.destroy()
        server.shutdown()
        DiagnosticsLog.clear()
        DiagnosticsLog.resetForTest()
    }

    private fun service(): PlaybackService {
        shadowOf(app).declareComponentUnbindable(ComponentName(app, PlaybackService::class.java))
        val controller = Robolectric.buildService(PlaybackService::class.java).create()
        serviceController = controller
        return controller.get().also {
            it.listenElapsedMs = { nowMs }
            it.listenEpochSec = { 1_700_000_000L }
        }
    }

    private fun track(id: String, title: String = "Tweezer") = MediaItem.Builder()
        .setMediaId(id)
        .setMediaMetadata(
            MediaMetadata.Builder()
                .setTitle(title)
                .setArtist("Phish")
                .setExtras(Bundle().apply {
                    putString(Keys.TRACK_ID, id)
                    putString(Keys.QUEUE_KEY, "show:1997-11-22")
                    putString(Keys.ARTIST_NAME, "Phish")
                    putString(Keys.SHOW_DATE, "1997-11-22")
                    putString(Keys.VENUE_NAME, "Hampton Coliseum")
                    putString(Keys.BACKEND, "phishin")
                    putLong(Keys.DURATION_MS, 600_000L)
                    putInt(Keys.TRACK_POSITION, 3)
                })
                .build()
        )
        .build()

    /** Plays the current item for [seconds], with the service's 5 s tick, then pauses. */
    private fun PlaybackService.play(seconds: Int) {
        playerListener.onIsPlayingChanged(true)
        var elapsed = 0
        while (elapsed < seconds) {
            val step = minOf(5, seconds - elapsed)
            nowMs += step * 1000L
            elapsed += step
        }
        playerListener.onIsPlayingChanged(false)
    }

    private fun PlaybackService.start(item: MediaItem, reason: Int = Player.MEDIA_ITEM_TRANSITION_REASON_PLAYLIST_CHANGED) =
        playerListener.onMediaItemTransition(item, reason)

    private fun diagnosticsText(): String {
        DiagnosticsLog.flushBlocking()
        return DiagnosticsLog.tailLines(10_000).joinToString("\n")
    }

    @Test fun `35 second play enqueues exactly one listen with extras-derived metadata`() {
        val s = service()
        s.start(track("t-1"))
        s.play(35)

        val queued = queue.peekBatch(10)
        assertEquals(1, queued.size)
        val l = queued[0]
        assertEquals("t-1|1700000000", l.id)
        assertEquals(1_700_000_000L, l.listenedAt)
        assertEquals("Phish", l.artistName)
        assertEquals("Tweezer", l.trackName)
        assertEquals("1997-11-22 Hampton Coliseum", l.releaseName)
        assertEquals("1997-11-22", l.showDate)
        assertEquals("phish.in", l.source)
        assertEquals("phish.in", l.musicServiceName)
        assertEquals(600_000L, l.durationMs)
        assertEquals(3, l.trackNumber)
        assertEquals(1, ListenBrainz.pending.value)
    }

    @Test fun `25 second play then skip enqueues nothing`() {
        val s = service()
        s.start(track("t-1"))
        s.play(25)
        s.start(track("t-2", "Black-Eyed Katy"), Player.MEDIA_ITEM_TRANSITION_REASON_SEEK)
        assertEquals(0, queue.size())
    }

    @Test fun `toggle off enqueues nothing`() {
        settings.enabled = false
        ListenBrainz.refresh()
        val s = service()
        s.start(track("t-1"))
        s.play(60)
        assertEquals(0, queue.size())
    }

    @Test fun `no token enqueues nothing even when switched on`() {
        settings.token = null
        ListenBrainz.refresh()
        val s = service()
        s.start(track("t-1"))
        s.play(60)
        assertEquals(0, queue.size())
    }

    @Test fun `same-track handoff does not create a second listen`() {
        val s = service()
        s.start(track("t-1"))
        s.play(35)
        // A cast switch reloads the same queue on the other player: same item, new transition.
        s.start(track("t-1"))
        s.play(35)
        assertEquals(1, queue.size())
    }

    private fun queueOne() {
        queue.enqueue(
            PendingListen(
                "t-1|1700000000", 1_700_000_000L, "Phish", "Tweezer", "1997-11-22 Hampton Coliseum",
                "phish.in", "1997-11-22", 600_000L, 3, "phish.in", "1.0",
            )
        )
        ListenBrainz.refresh()
    }

    private fun runWorker(): ListenableWorker.Result = runBlocking {
        TestListenableWorkerBuilder<ListenBrainzWorker>(app).build().doWork()
    }

    @Test fun `worker drains a queued listen and empties the queue`() {
        queueOne()
        server.enqueue(MockResponse().setResponseCode(200).setBody("""{"status":"ok"}"""))

        assertEquals(ListenableWorker.Result.success(), runWorker())

        assertEquals(0, queue.size())
        assertEquals(0, ListenBrainz.pending.value)
        val req = server.takeRequest()
        assertEquals("/1/submit-listens", req.path)
        assertEquals("Token $token", req.getHeader("Authorization"))
        assertTrue(req.body.readUtf8().contains("\"show_date\":\"1997-11-22\""))
    }

    @Test fun `worker keeps the listen and reschedules when the server returns 503`() {
        queueOne()
        server.enqueue(MockResponse().setResponseCode(503))

        runWorker()

        assertEquals(1, queue.size())
        assertEquals(1, server.requestCount)
        val infos = WorkManager.getInstance(app).getWorkInfosForUniqueWork(ListenBrainzWorker.WORK_NAME).get()
        val retry = infos.single { it.state == WorkInfo.State.ENQUEUED }
        assertEquals(LISTEN_BACKOFF_BASE_MS, retry.initialDelayMillis)
    }

    @Test fun `worker sends nothing while switched off`() {
        queueOne()
        settings.enabled = false
        server.enqueue(MockResponse().setResponseCode(200))

        runWorker()

        assertEquals(0, server.requestCount)
        assertEquals(1, queue.size())
    }

    @Test fun `settings store round-trips the token and defaults to off`() {
        val prefs = app.getSharedPreferences("lb-roundtrip", Context.MODE_PRIVATE)
        val first = ListenBrainzSettings(prefs)
        assertFalse(first.enabled)
        assertNull(first.token)
        first.token = "  $token\n"
        first.enabled = true
        first.lastValidation = "Valid for mkny13"

        val reopened = ListenBrainzSettings(prefs)
        assertEquals(token, reopened.token)
        assertTrue(reopened.enabled)
        assertEquals("Valid for mkny13", reopened.lastValidation)

        reopened.token = ""
        assertNull(ListenBrainzSettings(prefs).token)
    }

    @Test fun `diagnostics log never contains the token after a play and a submit`() {
        val s = service()
        s.start(track("t-1"))
        s.play(35)
        server.enqueue(MockResponse().setResponseCode(200).setBody("""{"status":"ok"}"""))
        runWorker()
        assertEquals(1, server.requestCount)

        val log = diagnosticsText()
        assertTrue("the drain must have logged something", log.contains("listenbrainz.drain"))
        assertFalse("token leaked into diagnostics", log.contains(token))
    }
}
