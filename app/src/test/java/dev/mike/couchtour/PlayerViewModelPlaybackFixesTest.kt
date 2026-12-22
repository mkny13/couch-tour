package dev.mike.couchtour

import android.app.Application
import android.content.ComponentName
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.util.concurrent.TimeUnit

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class PlayerViewModelPlaybackFixesTest {

    private lateinit var server: MockWebServer

    @Before
    fun setUp() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        shadowOf(app).declareComponentUnbindable(ComponentName(app, PlaybackService::class.java))
        server = MockWebServer()
        server.start()
        SyncApi.baseUrl = server.url("/")
        SyncSession.init(app)
        SyncSession.unlink()
    }

    @After
    fun tearDown() {
        SyncSession.unlink()
        server.shutdown()
        SyncApi.baseUrl = "https://couch-tour-sync.mkastellec.workers.dev".toHttpUrl()
    }

    @Test
    fun `togglePlayPause pauses when buffering with playWhenReady true`() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val vm = PlayerViewModel(app)
        val player = FakePlayer()
        vm.attach(player)

        val item = MediaItem.Builder()
            .setMediaId("track-1")
            .setUri("https://example.invalid/1.mp3")
            .setMediaMetadata(MediaMetadata.Builder().setTitle("Tweezer").build())
            .build()
        player.setMediaItems(listOf(item), 0, 0L)
        player.playbackStateOverride = Player.STATE_BUFFERING
        player.play()
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals(Player.STATE_BUFFERING, player.playbackState)
        assertTrue(player.playWhenReady)
        assertFalse(player.isPlaying)

        vm.togglePlayPause()
        shadowOf(Looper.getMainLooper()).idle()

        assertFalse("togglePlayPause while buffering with playWhenReady=true must pause", player.playWhenReady)
    }

    @Test
    @OptIn(ExperimentalCoroutinesApi::class)
    fun `forget triggers debounced sync push for removal`() = runTest {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val dao = PhishInDb.get(app).progressDao()
        val productionScope = SyncSession.debounceScope
        SyncSession.debounceScope = CoroutineScope(UnconfinedTestDispatcher(testScheduler))
        try {
            server.enqueue(MockResponse().setResponseCode(200).setBody("""{"deviceId":"d2","deviceToken":"ct_y"}"""))
            SyncSession.claimPairing("ABCD1234")
            server.takeRequest()

            val progress = Progress(
                queueKey = "show:1997-11-22",
                title = "1997-11-22",
                subtitle = "Hampton Coliseum",
                artUrl = null,
                trackIndex = 0,
                positionMs = 15_000L,
                trackTitle = "Tweezer",
                updatedAt = 5_000L,
                artist = "Phish",
            )
            runBlocking { dao.put(progress) }

            server.enqueue(MockResponse().setResponseCode(200).setBody("""{"seq":1,"changes":[]}"""))

            val vm = PlayerViewModel(app)
            vm.forget(progress)

            // Let viewModelScope.launch (Main) run through progressDao.clear + resumeCache.evict + requestDebouncedPush
            val scheduleDeadline = System.currentTimeMillis() + 2_000
            while (runBlocking { dao.get(progress.queueKey) } != null && System.currentTimeMillis() < scheduleDeadline) {
                Thread.sleep(10)
                shadowOf(Looper.getMainLooper()).idle()
            }
            shadowOf(Looper.getMainLooper()).idle()

            // Fire the 3000ms debounce delay on the virtual test clock
            advanceTimeBy(3_000)
            runCurrent()

            val pushed = server.takeRequest(2, TimeUnit.SECONDS)
            assertNotNull("forget() should trigger a debounced sync push for the removal", pushed)
            val body = pushed!!.body.readUtf8()
            assertTrue("Pushed payload should include the forgotten queueKey", body.contains(""""queueKey":"show:1997-11-22""""))
            assertTrue("Pushed payload should include the deleted tombstone", body.contains(""""deletedAt":"""))
        } finally {
            SyncSession.debounceScope = productionScope
        }
    }
}
