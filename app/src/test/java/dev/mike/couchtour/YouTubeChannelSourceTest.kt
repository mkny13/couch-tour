package dev.mike.couchtour

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class YouTubeChannelSourceTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private class FakeChannelPort : ChannelExtractorPort {
        var channelCalls = 0
        var uploadsCalls = 0
        var playlistsCalls = 0
        var playlistVideosCalls = 0

        var channelResult: ChannelInfo = ChannelInfo(
            channelId = "UCDEPOd0RCvw8iSTqFpSBZLA",
            name = "Phish",
            avatarUrl = "https://yt3.ggpht.com/phish-avatar.jpg",
        )
        var uploadsResult: List<ChannelVideo> = listOf(
            ChannelVideo("vid_0000001", "First", publishedAtMs = 1_000L, position = 0),
            ChannelVideo("vid_0000002", "Second", publishedAtMs = 2_000L, position = 1),
        )
        var playlistsResult: List<ChannelPlaylist> = listOf(
            ChannelPlaylist("PL12345", "Tour 2024", 2),
        )
        var playlistVideosResult: List<ChannelVideo> = uploadsResult
        var failure: Exception? = null

        override suspend fun channel(locator: YouTubeChannelLocator): ChannelInfo {
            channelCalls++
            failure?.let { throw it }
            return channelResult
        }

        override suspend fun uploads(channelId: String, max: Int): List<ChannelVideo> {
            uploadsCalls++
            failure?.let { throw it }
            return uploadsResult.take(max)
        }

        override suspend fun playlists(channelId: String): List<ChannelPlaylist> {
            playlistsCalls++
            failure?.let { throw it }
            return playlistsResult
        }

        override suspend fun playlistVideos(playlistId: String, max: Int): List<ChannelVideo> {
            playlistVideosCalls++
            failure?.let { throw it }
            return playlistVideosResult.take(max)
        }
    }

    @Test
    fun `cache hits within 6h TTL and refetches after expiry`() = runBlocking {
        var now = 1_000_000L
        val port = FakeChannelPort()
        val cacheDir = tempFolder.newFolder("yt-cache")
        val source = YouTubeChannelSource(port, cacheDir, clock = { now })

        val chId = "UCDEPOd0RCvw8iSTqFpSBZLA"
        assertEquals(2, source.loadUploads(chId).getOrThrow().size)
        assertEquals(1, port.uploadsCalls)

        // Within 6h TTL: cache hit
        now += 5L * 60 * 60 * 1000
        assertEquals(2, source.loadUploads(chId).getOrThrow().size)
        assertEquals(1, port.uploadsCalls)

        // Past 6h TTL: refetches
        now += 2L * 60 * 60 * 1000
        assertEquals(2, source.loadUploads(chId).getOrThrow().size)
        assertEquals(2, port.uploadsCalls)
    }

    @Test
    fun `forced refresh bypasses the cache`() = runBlocking {
        var now = 1_000_000L
        val port = FakeChannelPort()
        val cacheDir = tempFolder.newFolder("yt-cache")
        val source = YouTubeChannelSource(port, cacheDir, clock = { now })

        val chId = "UCDEPOd0RCvw8iSTqFpSBZLA"
        source.loadUploads(chId).getOrThrow()
        assertEquals(1, port.uploadsCalls)

        source.loadUploads(chId, forceRefresh = true).getOrThrow()
        assertEquals(2, port.uploadsCalls)

        source.loadPlaylists(chId).getOrThrow()
        assertEquals(1, port.playlistsCalls)
        source.loadPlaylists(chId, forceRefresh = true).getOrThrow()
        assertEquals(2, port.playlistsCalls)
    }

    @Test
    fun `500 video cap is applied to uploads`() = runBlocking {
        val port = FakeChannelPort().apply {
            uploadsResult = (1..650).map { i ->
                ChannelVideo(
                    videoId = "vid_${i.toString().padStart(7, '0')}",
                    title = "Video $i",
                    publishedAtMs = i * 1000L,
                    position = i - 1,
                )
            }
        }
        val source = YouTubeChannelSource(port, tempFolder.newFolder("yt-cache"))
        val uploads = source.loadUploads("UCDEPOd0RCvw8iSTqFpSBZLA").getOrThrow()
        assertEquals(MAX_CHANNEL_TOUR_VIDEOS, uploads.size)
    }

    @Test
    fun `extractor exception surfaces as error result`() = runBlocking {
        val port = FakeChannelPort().apply {
            failure = ChannelNotFoundException("Couldn't find that channel")
        }
        val source = YouTubeChannelSource(port, tempFolder.newFolder("yt-cache"))
        val res = source.resolveChannel(YouTubeChannelLocator.Handle("unknownhandle999"))
        assertTrue(res.isFailure)
        assertEquals("Couldn't find that channel", res.exceptionOrNull()?.message)
    }

    @Test
    fun `persisted channel name and avatar survive a cache reload with no TTL expiry`() = runBlocking {
        var now = 1_000_000L
        val cacheDir = tempFolder.newFolder("yt-cache")
        val port1 = FakeChannelPort()
        val source1 = YouTubeChannelSource(port1, cacheDir, clock = { now })

        val info = source1.resolveChannel(YouTubeChannelLocator.Handle("phish")).getOrThrow()
        assertEquals("Phish", info.name)

        // Advance clock by 30 days and create a brand-new YouTubeChannelSource over the same cacheDir
        now += 30L * 24 * 60 * 60 * 1000
        val port2 = FakeChannelPort()
        val source2 = YouTubeChannelSource(port2, cacheDir, clock = { now })

        val cached = source2.cachedChannelInfo(info.channelId)
        assertNotNull(cached)
        assertEquals("Phish", cached!!.name)
        assertEquals("https://yt3.ggpht.com/phish-avatar.jpg", cached.avatarUrl)
        assertEquals(0, port2.channelCalls)
    }
}
