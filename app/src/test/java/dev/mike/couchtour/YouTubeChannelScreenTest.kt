package dev.mike.couchtour

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import kotlinx.coroutines.flow.flowOf
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], qualifiers = UI_TEST_QUALIFIERS)
class YouTubeChannelScreenTest {
    private val ui = ComposeUiRule()

    @get:Rule
    val rules = ui.chain

    private lateinit var vm: PlayerViewModel

    @Before
    fun setUp() {
        vm = playerViewModelForTest()
    }

    private fun sampleUploads(): List<ChannelVideo> = listOf(
        ChannelVideo("vid_0000006", "Upload 6 (Newest)", publishedAtMs = 6_000L, position = 0),
        ChannelVideo("vid_0000005", "Upload 5", publishedAtMs = 5_000L, position = 1),
        ChannelVideo("vid_0000004", "Upload 4", publishedAtMs = 4_000L, position = 2),
        ChannelVideo("vid_0000003", "Upload 3", publishedAtMs = 3_000L, position = 3),
        ChannelVideo("vid_0000002", "Upload 2", publishedAtMs = 2_000L, position = 4),
        ChannelVideo("vid_0000001", "Upload 1 (Oldest)", publishedAtMs = 1_000L, position = 5),
    )

    private class FakeChannelPort(
        private val info: ChannelInfo = ChannelInfo("UCDEPOd0RCvw8iSTqFpSBZLA", "Phish", null),
        private val uploadsList: List<ChannelVideo> = emptyList(),
        private val playlistsList: List<ChannelPlaylist> = emptyList(),
        private val playlistVideosMap: Map<String, List<ChannelVideo>> = emptyMap(),
        private val error: Exception? = null,
    ) : ChannelExtractorPort {
        var shouldFail: Exception? = error
        var playlistsError: Exception? = null
        var playlistVideosError: Exception? = null
        var playlistsCalls: Int = 0
        var playlistVideosCalls: Int = 0

        override suspend fun channel(locator: YouTubeChannelLocator): ChannelInfo {
            shouldFail?.let { throw it }
            return info
        }

        override suspend fun uploads(channelId: String, max: Int): List<ChannelVideo> {
            shouldFail?.let { throw it }
            return uploadsList.take(max)
        }

        override suspend fun playlists(channelId: String): List<ChannelPlaylist> {
            playlistsCalls++
            (playlistsError ?: shouldFail)?.let { throw it }
            return playlistsList
        }

        override suspend fun playlistVideos(playlistId: String, max: Int): List<ChannelVideo> {
            playlistVideosCalls++
            (playlistVideosError ?: shouldFail)?.let { throw it }
            return playlistVideosMap[playlistId].orEmpty().take(max)
        }
    }

    @Test
    fun `header shows 2 of 6 heard, uploads are oldest first, and finished videos show listened indicator`() {
        val uploads = sampleUploads()
        val source = YouTubeChannelSource(FakeChannelPort(uploadsList = uploads), cacheDir = null)
        val finished = flowOf(listOf("youtube:vid_0000001", "youtube:vid_0000004"))

        ui.setScreen { nav ->
            YouTubeChannelScreen(
                locator = YouTubeChannelLocator.Handle("phish"),
                vm = vm,
                nav = nav,
                source = source,
                finishedKeysFlow = finished,
            )
        }

        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_HEARD).fetchSemanticsNodeOrNull() != null
        }

        ui.compose.onNodeWithText("Phish").assertIsDisplayed()
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_HEARD).assertIsDisplayed()
        ui.compose.onNodeWithText("2 of 6 heard").assertIsDisplayed()

        // Uploads tab lists oldest first by default
        val titlesOldestFirst = listOf(
            "Upload 1 (Oldest)",
            "Upload 2",
            "Upload 3",
            "Upload 4",
            "Upload 5",
            "Upload 6 (Newest)",
        )
        assertEquals(titlesOldestFirst, ui.compose.onScreenOrder(titlesOldestFirst))

        // Listened indicator shows only on finished videos
        ui.compose.onNodeWithTag(A11yTags.youtubeChannelVideoHeard("vid_0000001"), useUnmergedTree = true).assertIsDisplayed()
        ui.compose.onNodeWithTag(A11yTags.youtubeChannelVideoHeard("vid_0000004"), useUnmergedTree = true).assertIsDisplayed()
        ui.compose.onNodeWithTag(A11yTags.youtubeChannelVideoHeard("vid_0000002"), useUnmergedTree = true).assertDoesNotExist()
    }

    @Test
    fun `playlists tab opens playlist videos and order toggle switches uploads order without changing scope`() {
        val uploads = sampleUploads()
        val playlists = listOf(ChannelPlaylist("PLtest123", "Live Highlights", 2))
        val plVideos = listOf(
            ChannelVideo("vid_0000006", "Highlight 1", publishedAtMs = 6_000L, position = 0),
            ChannelVideo("vid_0000001", "Highlight 2", publishedAtMs = 1_000L, position = 1),
        )
        val source = YouTubeChannelSource(
            FakeChannelPort(
                uploadsList = uploads,
                playlistsList = playlists,
                playlistVideosMap = mapOf("PLtest123" to plVideos),
            ),
            cacheDir = null,
        )
        val finished = flowOf(listOf("youtube:vid_0000001"))

        ui.setScreen { nav ->
            YouTubeChannelScreen(
                locator = YouTubeChannelLocator.ChannelId("UCDEPOd0RCvw8iSTqFpSBZLA"),
                vm = vm,
                nav = nav,
                source = source,
                finishedKeysFlow = finished,
            )
        }

        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_ORDER_TOGGLE).fetchSemanticsNodeOrNull() != null
        }

        // Toggle display order to newest first; heard count remains 1 of 6
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_ORDER_TOGGLE).performClick()
        assertEquals(
            listOf(
                "Upload 6 (Newest)",
                "Upload 5",
                "Upload 4",
                "Upload 3",
                "Upload 2",
                "Upload 1 (Oldest)",
            ),
            ui.compose.onScreenOrder(
                listOf(
                    "Upload 1 (Oldest)",
                    "Upload 2",
                    "Upload 3",
                    "Upload 4",
                    "Upload 5",
                    "Upload 6 (Newest)",
                )
            ),
        )
        ui.compose.onNodeWithText("1 of 6 heard").assertIsDisplayed()

        // Switch to Playlists tab and tap a playlist
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TAB_PLAYLISTS).performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).fetchSemanticsNodeOrNull() != null
        }
        ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_PLAYLIST_PLAY).fetchSemanticsNodeOrNull() != null
        }
        ui.compose.onNodeWithText("Highlight 1").assertIsDisplayed()
        ui.compose.onNodeWithText("Highlight 2").assertIsDisplayed()
    }

    @Test
    fun `error state shows inline error with Retry and recovers when port succeeds`() {
        val port = FakeChannelPort(
            uploadsList = sampleUploads(),
            error = ChannelExtractionException("YouTube changed internals"),
        )
        val source = YouTubeChannelSource(port, cacheDir = null)

        ui.setScreen { nav ->
            YouTubeChannelScreen(
                locator = YouTubeChannelLocator.Handle("phish"),
                vm = vm,
                nav = nav,
                source = source,
                finishedKeysFlow = flowOf(emptyList()),
            )
        }

        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_ERROR).fetchSemanticsNodeOrNull() != null
        }
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_RETRY).assertIsDisplayed()

        port.shouldFail = null
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_RETRY).performClick()

        ui.waitFor {
            ui.compose.onNodeWithText("0 of 6 heard").fetchSemanticsNodeOrNull() != null
        }
        ui.compose.onNodeWithText("Phish").assertIsDisplayed()
    }

    @Test
    fun `pasting youtube handle and channel URLs in external source box navigates to channel route`() {
        val navHolder = ui.setScreen { nav ->
            OpenUrlContent(
                onDismiss = {},
                onOpen = { ref -> nav.navigate(externalRoute(ref)) },
            )
        }

        ui.compose.onNodeWithTag(A11yTags.OPEN_URL_FIELD).performTextInput("https://www.youtube.com/@phish")
        ui.compose.onNodeWithTag(A11yTags.OPEN_URL_CONFIRM).performClick()

        assertEquals(YOUTUBE_CHANNEL_ROUTE, navHolder().currentRoute)
        assertEquals("handle:phish", navHolder().arg("locator"))

        // Also check /channel/UC...
        val channelRef = parseExternalSourceUrl("https://www.youtube.com/channel/UCDEPOd0RCvw8iSTqFpSBZLA")!!
        assertTrue(externalRoute(channelRef).startsWith("youtubeChannel/"))
    }

    @Test
    fun `playlists tab revisit after retry uses cache instead of forcing refresh`() {
        val playlists = listOf(ChannelPlaylist("PLtest123", "Live Highlights", 1))
        val port = FakeChannelPort(
            uploadsList = sampleUploads(),
            playlistsList = playlists,
        ).apply { playlistsError = ChannelExtractionException("temporary failure") }
        val source = YouTubeChannelSource(port, cacheDir = null)

        ui.setScreen { nav ->
            YouTubeChannelScreen(
                locator = YouTubeChannelLocator.ChannelId("UCDEPOd0RCvw8iSTqFpSBZLA"),
                vm = vm,
                nav = nav,
                source = source,
                finishedKeysFlow = flowOf(emptyList()),
            )
        }

        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TAB_PLAYLISTS).fetchSemanticsNodeOrNull() != null
        }
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TAB_PLAYLISTS).performClick()

        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_RETRY).fetchSemanticsNodeOrNull() != null
        }
        assertEquals(1, port.playlistsCalls)

        port.playlistsError = null
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_RETRY).performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).fetchSemanticsNodeOrNull() != null
        }
        assertEquals(2, port.playlistsCalls)

        // Switch away to Uploads and back to Playlists; should use 6h cache without re-fetching
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TAB_UPLOADS).performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_ORDER_TOGGLE).fetchSemanticsNodeOrNull() != null
        }
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TAB_PLAYLISTS).performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).fetchSemanticsNodeOrNull() != null
        }
        assertEquals(2, port.playlistsCalls)
    }

    @Test
    fun `playlists tab revisit after header refresh uses cache instead of forcing refresh`() {
        val playlists = listOf(ChannelPlaylist("PLtest123", "Live Highlights", 1))
        val port = FakeChannelPort(
            uploadsList = sampleUploads(),
            playlistsList = playlists,
        )
        val source = YouTubeChannelSource(port, cacheDir = null)

        ui.setScreen { nav ->
            YouTubeChannelScreen(
                locator = YouTubeChannelLocator.ChannelId("UCDEPOd0RCvw8iSTqFpSBZLA"),
                vm = vm,
                nav = nav,
                source = source,
                finishedKeysFlow = flowOf(emptyList()),
            )
        }

        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TAB_PLAYLISTS).fetchSemanticsNodeOrNull() != null
        }
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TAB_PLAYLISTS).performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).fetchSemanticsNodeOrNull() != null
        }
        assertEquals(1, port.playlistsCalls)

        ui.compose.onNodeWithContentDescription("Refresh").performClick()
        // Idle explicitly: a condition that short-circuits on the port counter never fetches
        // semantics, so nothing drives the recomposition that relaunches the effects.
        ui.compose.waitForIdle()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).fetchSemanticsNodeOrNull() != null &&
                port.playlistsCalls == 2
        }
        assertEquals(2, port.playlistsCalls)

        // Switch away to Uploads and back to Playlists; should use 6h cache without re-fetching
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TAB_UPLOADS).performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_ORDER_TOGGLE).fetchSemanticsNodeOrNull() != null
        }
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TAB_PLAYLISTS).performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).fetchSemanticsNodeOrNull() != null
        }
        assertEquals(2, port.playlistsCalls)
    }

    @Test
    fun `playlist reopen after retry uses cache instead of forcing refresh`() {
        val playlists = listOf(ChannelPlaylist("PLtest123", "Live Highlights", 1))
        val plVideos = listOf(ChannelVideo("vid_0000001", "Highlight 1", publishedAtMs = 1_000L, position = 0))
        val port = FakeChannelPort(
            uploadsList = sampleUploads(),
            playlistsList = playlists,
            playlistVideosMap = mapOf("PLtest123" to plVideos),
        ).apply { playlistVideosError = ChannelExtractionException("temporary failure") }
        val source = YouTubeChannelSource(port, cacheDir = null)

        ui.setScreen { nav ->
            YouTubeChannelScreen(
                locator = YouTubeChannelLocator.ChannelId("UCDEPOd0RCvw8iSTqFpSBZLA"),
                vm = vm,
                nav = nav,
                source = source,
                finishedKeysFlow = flowOf(emptyList()),
            )
        }

        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TAB_PLAYLISTS).fetchSemanticsNodeOrNull() != null
        }
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TAB_PLAYLISTS).performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).fetchSemanticsNodeOrNull() != null
        }
        ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_RETRY).fetchSemanticsNodeOrNull() != null
        }
        assertEquals(1, port.playlistVideosCalls)

        port.playlistVideosError = null
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_RETRY).performClick()
        ui.waitFor {
            ui.compose.onNodeWithText("Highlight 1").fetchSemanticsNodeOrNull() != null
        }
        assertEquals(2, port.playlistVideosCalls)

        // Back to playlists and reopen; should use 6h cache without re-fetching
        ui.compose.onNodeWithContentDescription("Back to playlists").performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).fetchSemanticsNodeOrNull() != null
        }
        ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).performClick()
        ui.waitFor {
            ui.compose.onNodeWithText("Highlight 1").fetchSemanticsNodeOrNull() != null
        }
        assertEquals(2, port.playlistVideosCalls)
    }

    @Test
    fun `playlist reopen after header refresh uses cache instead of forcing refresh`() {
        val playlists = listOf(ChannelPlaylist("PLtest123", "Live Highlights", 1))
        val plVideos = listOf(ChannelVideo("vid_0000001", "Highlight 1", publishedAtMs = 1_000L, position = 0))
        val port = FakeChannelPort(
            uploadsList = sampleUploads(),
            playlistsList = playlists,
            playlistVideosMap = mapOf("PLtest123" to plVideos),
        )
        val source = YouTubeChannelSource(port, cacheDir = null)

        ui.setScreen { nav ->
            YouTubeChannelScreen(
                locator = YouTubeChannelLocator.ChannelId("UCDEPOd0RCvw8iSTqFpSBZLA"),
                vm = vm,
                nav = nav,
                source = source,
                finishedKeysFlow = flowOf(emptyList()),
            )
        }

        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TAB_PLAYLISTS).fetchSemanticsNodeOrNull() != null
        }
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TAB_PLAYLISTS).performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).fetchSemanticsNodeOrNull() != null
        }
        ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).performClick()
        ui.waitFor {
            ui.compose.onNodeWithText("Highlight 1").fetchSemanticsNodeOrNull() != null
        }
        assertEquals(1, port.playlistVideosCalls)

        ui.compose.onNodeWithContentDescription("Refresh").performClick()
        // Idle explicitly: a condition that short-circuits on the port counter never fetches
        // semantics, so nothing drives the recomposition that relaunches the effects.
        ui.compose.waitForIdle()
        ui.waitFor {
            ui.compose.onNodeWithText("Highlight 1").fetchSemanticsNodeOrNull() != null &&
                port.playlistVideosCalls == 2
        }
        assertEquals(2, port.playlistVideosCalls)

        // Back to playlists and reopen; should use 6h cache without re-fetching
        ui.compose.onNodeWithContentDescription("Back to playlists").performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).fetchSemanticsNodeOrNull() != null
        }
        ui.compose.onNodeWithTag(A11yTags.youtubeChannelPlaylistRow("PLtest123")).performClick()
        ui.waitFor {
            ui.compose.onNodeWithText("Highlight 1").fetchSemanticsNodeOrNull() != null
        }
        assertEquals(2, port.playlistVideosCalls)
    }
}

private fun androidx.compose.ui.test.SemanticsNodeInteraction.fetchSemanticsNodeOrNull() =
    runCatching { fetchSemanticsNode() }.getOrNull()
