package dev.mike.couchtour

import android.app.Application
import androidx.media3.common.MediaItem
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class YouTubePlaylistQueueTest {

    private val testDispatcher = StandardTestDispatcher()
    private val app get() = ApplicationProvider.getApplicationContext<Application>()

    @Before
    fun setUp() {
        Dispatchers.setMain(testDispatcher)
        ExternalSourcesStore.init(app)
        ExternalSourcesStore.clearForTest()
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    private fun samplePlaylist(id: String = "PL123", count: Int = 3) = ResolvedYouTubePlaylist(
        id = id,
        title = "Summer Tour Mix",
        entries = (1..count).map { i ->
            YouTubePlaylistEntry(
                id = "vid_${i.toString().padStart(7, '0')}",
                title = "Track $i",
                thumbnailUrl = "https://img.youtube.com/vi/vid_$i/hqdefault.jpg",
                durationMs = i * 60_000L,
            )
        },
    )

    @Test
    fun `youtubePlaylistQueue preserves order, sets ytlist key, and picks startVideoId`() {
        val playlist = samplePlaylist(count = 4)
        val queue = youtubePlaylistQueue(playlist, startVideoId = "vid_0000003")

        assertEquals(2, queue.startIndex)
        assertEquals(4, queue.items.size)
        assertEquals(
            listOf("vid_0000001", "vid_0000002", "vid_0000003", "vid_0000004"),
            queue.items.map { it.mediaId },
        )
        assertTrue(queue.items.all { it.mediaMetadata.extras?.getString(Keys.QUEUE_KEY) == "ytlist:PL123" })
    }

    @Test
    fun `youtubePlaylistQueue falls back to 0 when startVideoId is missing or null`() {
        val playlist = samplePlaylist(count = 3)
        assertEquals(0, youtubePlaylistQueue(playlist, startVideoId = "missing_id").startIndex)
        assertEquals(0, youtubePlaylistQueue(playlist, startVideoId = null).startIndex)
    }

    @Test
    fun `youtubePlaylistQueue caps entries at 200`() {
        val playlist = samplePlaylist(count = 250)
        val queue = youtubePlaylistQueue(playlist, startVideoId = null)
        assertEquals(200, queue.items.size)
        assertEquals("vid_0000200", queue.items.last().mediaId)
    }

    @Test
    fun `throwing playlist resolver sets playbackError and does not crash`() = runTest(testDispatcher) {
        val vm = PlayerViewModel(app)
        val player = FakePlayer()
        vm.attachForTest(player)
        vm.youtubePlaylistResolver = object : YouTubePlaylistResolver {
            override suspend fun resolve(playlistId: String): ResolvedYouTubePlaylist {
                throw StreamResolutionException("playlist boom")
            }
        }

        vm.playYouTubePlaylist(YouTubeRef.Playlist("PLfail"))
        advanceUntilIdle()

        assertNotNull(vm.playbackError.value)
        assertEquals(0, player.items.size)
    }

    @Test
    fun `throwing per-item stream resolver skips item 2 and sets playbackError`() = runTest(testDispatcher) {
        val vm = PlayerViewModel(app)
        val player = FakePlayer()
        vm.attachForTest(player)
        vm.youtubePlaylistResolver = object : YouTubePlaylistResolver {
            override suspend fun resolve(playlistId: String) = samplePlaylist(count = 3)
        }
        vm.youtubeStreamResolver = object : YouTubeStreamResolver {
            override suspend fun resolve(videoId: String): ResolvedStreams {
                if (videoId == "vid_0000002") throw StreamResolutionException("blocked")
                return ResolvedStreams(
                    audioStreamUrl = "https://example.com/$videoId/audio.m4a",
                    videoStreamUrl = "https://example.com/$videoId/video.mp4",
                    durationMs = 120_000L,
                )
            }
        }

        vm.playYouTubePlaylist(YouTubeRef.Playlist("PL123"))
        advanceUntilIdle()

        // Item 1 started, and one-ahead tried item 2 which failed and was skipped.
        assertNotNull(vm.playbackError.value)
        assertEquals(listOf("vid_0000001", "vid_0000003"), player.items.map { it.mediaId })
        assertEquals(0, player.index)
        assertEquals("https://example.com/vid_0000001/audio.m4a", player.items[0].localConfiguration?.uri.toString())
        assertEquals(
            YouTubePlaybackMode.AUDIO.id,
            player.items[0].mediaMetadata.extras?.getString(Keys.YOUTUBE_MODE),
        )
    }

    @Test
    fun `ExternalSourcesStore writes no record for a YouTube ref`() {
        val ytVideo = ExternalSourceRef.YouTube(YouTubeRef.Video("dQw4w9WgXcQ"))
        val ytList = ExternalSourceRef.YouTube(YouTubeRef.Playlist("PLabc123"))

        assertNull(ExternalSourcesStore.upsert(ytVideo, "Video Title"))
        assertNull(ExternalSourcesStore.upsert(ytList, "Playlist Title"))
        assertTrue(ExternalSourcesStore.records.value.isEmpty())
    }
}
