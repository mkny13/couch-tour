package dev.mike.couchtour

import android.app.Application
import android.content.ComponentName
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.session.MediaBrowser
import androidx.test.core.app.ApplicationProvider
import com.google.common.util.concurrent.ListenableFuture
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ServiceController
import org.robolectric.annotation.Config

/** Browses and taps the way Android Auto does: only a media ID ever comes back (#1153). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class PlaybackServiceAutoTest {

    private lateinit var serviceController: ServiceController<PlaybackService>
    private lateinit var service: PlaybackService
    private lateinit var browser: MediaBrowser
    private val ext = ExternalServers()
    private val app get() = ApplicationProvider.getApplicationContext<Application>()
    private val dao get() = PhishInDb.get(app).progressDao()
    private val archiveKey = archiveQueueKey(ExternalServers.ARCHIVE_ID)
    private val m3uKey = m3uQueueKey(ExternalServers.M3U_URL)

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
        ),
        relisten = emptyMap(),
    )

    @Before
    fun setUp() {
        servers.start()
        ext.start()
        ext.m3uBody = ExternalServers.M3U_V2
        ExternalSourcesStore.init(app)
        ExternalSourcesStore.clearForTest()
        ExternalSourcesStore.upsert(ExternalSourceRef.M3u(ExternalServers.M3U_URL), "Christmas")
        shadowOf(app).declareComponentUnbindable(ComponentName(app, PlaybackService::class.java))
        serviceController = Robolectric.buildService(PlaybackService::class.java).create()
        service = serviceController.get()
        browser = await(MediaBrowser.Builder(app, service.session!!.token).buildAsync())
    }

    @After
    fun tearDown() {
        browser.release()
        serviceController.destroy()
        ext.shutdown()
        servers.shutdown()
    }

    private fun waitUntil(condition: () -> Boolean) {
        val deadline = System.currentTimeMillis() + 5_000
        while (!condition() && System.currentTimeMillis() < deadline) {
            Thread.sleep(20)
            shadowOf(Looper.getMainLooper()).idle()
        }
    }

    private fun <T> await(future: ListenableFuture<T>): T {
        waitUntil { future.isDone }
        assertTrue("timed out", future.isDone)
        return future.get()
    }

    private fun children(parentId: String): List<MediaItem> =
        await(browser.getChildren(parentId, 0, 500, null)).value!!

    private fun tap(item: MediaItem) {
        browser.setMediaItem(MediaItem.Builder().setMediaId(item.mediaId).build())
        browser.prepare()
        browser.play()
        waitUntil { service.session!!.player.mediaItemCount > 0 }
    }

    private fun saved(key: String, index: Int, trackTitle: String) = Progress(
        queueKey = key, title = "t", subtitle = "s", artUrl = null, trackIndex = index,
        positionMs = 45_000L, trackTitle = trackTitle, updatedAt = 1L, artist = "a",
    ).also { runBlocking { dao.put(it) } }

    @Test
    fun `tapping a show track plays the whole show from that track`() {
        val listed = children(BrowseNode.ShowNode("1997-11-22").id)
        assertEquals(3, listed.size)
        tap(listed[1])

        val player = service.session!!.player
        assertEquals(3, player.mediaItemCount)
        assertEquals(1, player.currentMediaItemIndex)
        assertEquals("2", player.currentMediaItem!!.mediaId)
        assertEquals("https://example.invalid/2.mp3", player.currentMediaItem!!.localConfiguration!!.uri.toString())
    }

    @Test
    fun `resuming in the car keeps the full queue, the real index and the saved position`() {
        saved("show:1997-11-22", 2, "Halley's Comet")
        val listed = children(BrowseNode.Resume("show:1997-11-22").id)
        assertEquals(listOf("Halley's Comet"), listed.map { it.mediaMetadata.title.toString() })
        tap(listed.single())

        val player = service.session!!.player
        assertEquals(3, player.mediaItemCount)
        assertEquals(2, player.currentMediaItemIndex)
        assertEquals(45_000L, player.currentPosition)
    }

    @Test
    fun `an M3U resumed in the car saves progress against its real track index`() {
        saved(m3uKey, 1, "Gamma Song")
        tap(children(BrowseNode.Resume(m3uKey).id).single())
        assertEquals(1, service.session!!.player.currentMediaItemIndex)

        service.playerListener.onPlaybackStateChanged(Player.STATE_READY)
        waitUntil { runBlocking { dao.get(m3uKey) }!!.updatedAt > 1L }
        val row = runBlocking { dao.get(m3uKey) }!!
        assertTrue("progress was not saved", row.updatedAt > 1L)
        assertEquals(1, row.trackIndex)
        assertEquals("Gamma Song", row.trackTitle)
        assertEquals(45_000L, row.positionMs)
    }

    @Test
    fun `moving to the next archive track in the car advances saved progress`() {
        val titles = runBlocking { externalResumeItems(parseQueueKey(archiveKey)!!) }.map { it.mediaMetadata.title.toString() }
        saved(archiveKey, 24, titles[24])
        tap(children(BrowseNode.Resume(archiveKey).id).first())

        service.session!!.player.seekToNextMediaItem()
        waitUntil { runBlocking { dao.get(archiveKey) }!!.trackIndex == 25 }
        val row = runBlocking { dao.get(archiveKey) }!!
        assertEquals(25, row.trackIndex)
        assertEquals(titles[25], row.trackTitle)
    }

    // Opening the app restores the last queue paused. Re-stamping that row made an old position
    // look newest, so sync let it overwrite where another device had really got to.
    @Test
    fun `restoring a playlist paused does not re-stamp its saved progress`() {
        val row = saved(m3uKey, 1, "Gamma Song")
        val vm = PlayerViewModel(app)
        vm.attachForTest(browser)
        runBlocking { vm.loadQueueForRestore(row, parseQueueKey(m3uKey)!!, 1, 45_000L) }
        val player = service.session!!.player
        waitUntil { player.mediaItemCount > 0 }
        assertEquals(2, player.mediaItemCount)

        service.playerListener.onPlaybackStateChanged(Player.STATE_READY)
        repeat(10) { Thread.sleep(20); shadowOf(Looper.getMainLooper()).idle() }
        assertEquals(row, runBlocking { dao.get(m3uKey) })

        // Scrubbing while paused is a real change and still has to be recorded.
        player.seekTo(1, 60_000L)
        service.saveNow()
        waitUntil { runBlocking { dao.get(m3uKey) }!!.positionMs == 60_000L }
        assertEquals(60_000L, runBlocking { dao.get(m3uKey) }!!.positionMs)
    }

    @Test
    fun `seeking back to the original resume target after advancing saves the rewound position`() {
        val showKey = "show:1997-11-22"
        val row = saved(showKey, 1, "Black-Eyed Katy")
        val vm = PlayerViewModel(app)
        vm.attachForTest(browser)
        runBlocking { vm.loadQueueForRestore(row, parseQueueKey(showKey)!!, 1, 45_000L) }
        val player = service.session!!.player
        waitUntil { player.mediaItemCount > 0 }
        assertEquals(3, player.mediaItemCount)

        service.playerListener.onPlaybackStateChanged(Player.STATE_READY)

        // Play and advance to track 2, then pause so progress saves track 2.
        player.playWhenReady = true
        player.seekTo(2, 10_000L)
        player.playWhenReady = false
        service.saveNow()
        waitUntil { runBlocking { dao.get(showKey) }!!.trackIndex == 2 }
        assertEquals(2, runBlocking { dao.get(showKey) }!!.trackIndex)

        // Seek back to the exact original resume target (1, 45_000L) while paused and save.
        player.seekTo(1, 45_000L)
        service.saveNow()
        waitUntil { runBlocking { dao.get(showKey) }!!.trackIndex == 1 }
        val rewound = runBlocking { dao.get(showKey) }!!
        assertEquals(1, rewound.trackIndex)
        assertEquals("Black-Eyed Katy", rewound.trackTitle)
        assertEquals(45_000L, rewound.positionMs)
    }

    @Test
    fun `track ids survive colons in both the track and its folder`() {
        val id = AutoTrackId(3, "archive:item/a b:c.mp3", BrowseNode.Resume("archive:item").id)
        assertEquals(id, AutoTrackId.parse(id.id))
        assertNull(AutoTrackId.parse("show:1997-11-22"))
        assertNull(AutoTrackId.parse("play:x:1:show:1997-11-22"))
    }
}
