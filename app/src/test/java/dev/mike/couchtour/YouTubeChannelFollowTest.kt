package dev.mike.couchtour

import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], qualifiers = UI_TEST_QUALIFIERS)
class YouTubeChannelFollowTest {
    private val ui = ComposeUiRule()

    @get:Rule
    val rules = ui.chain

    private lateinit var vm: PlayerViewModel

    @Before
    fun setUp() {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        context.getSharedPreferences("favorites", android.content.Context.MODE_PRIVATE).edit().clear().commit()
        Favorites.init(context)
        vm = playerViewModelForTest()
    }

    private fun sampleUploads(): List<ChannelVideo> = listOf(
        ChannelVideo("vid_0000006", "Upload 6", publishedAtMs = 6_000L, position = 0),
        ChannelVideo("vid_0000005", "Upload 5", publishedAtMs = 5_000L, position = 1),
        ChannelVideo("vid_0000004", "Upload 4", publishedAtMs = 4_000L, position = 2),
        ChannelVideo("vid_0000003", "Upload 3", publishedAtMs = 3_000L, position = 3),
        ChannelVideo("vid_0000002", "Upload 2", publishedAtMs = 2_000L, position = 4),
        ChannelVideo("vid_0000001", "Upload 1", publishedAtMs = 1_000L, position = 5),
    )

    private class FakeChannelPort(
        private val info: ChannelInfo = ChannelInfo("UCDEPOd0RCvw8iSTqFpSBZLA", "Phish", null),
        private val uploadsList: List<ChannelVideo> = emptyList(),
        private val playlistsList: List<ChannelPlaylist> = emptyList(),
        private val playlistVideosMap: Map<String, List<ChannelVideo>> = emptyMap(),
    ) : ChannelExtractorPort {
        override suspend fun channel(locator: YouTubeChannelLocator): ChannelInfo = info
        override suspend fun uploads(channelId: String, max: Int): List<ChannelVideo> = uploadsList.take(max)
        override suspend fun playlists(channelId: String): List<ChannelPlaylist> = playlistsList
        override suspend fun playlistVideos(playlistId: String, max: Int): List<ChannelVideo> =
            playlistVideosMap[playlistId].orEmpty().take(max)
    }

    @Test
    fun `toggling Follow adds and removes youtube channel key in Favorites and changedSince emits row`() {
        val channelId = "UCDEPOd0RCvw8iSTqFpSBZLA"
        val channelKey = youtubeChannelArtistKey(channelId)
        val source = YouTubeChannelSource(FakeChannelPort(uploadsList = sampleUploads()), cacheDir = null)

        ui.setScreen { nav ->
            YouTubeChannelScreen(
                locator = YouTubeChannelLocator.ChannelId(channelId),
                vm = vm,
                nav = nav,
                source = source,
                finishedKeysFlow = flowOf(emptyList()),
            )
        }

        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_FOLLOW).exists()
        }

        ui.compose.onNodeWithText("Follow").assertIsDisplayed()
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_FOLLOW).performClick()

        ui.waitFor { channelKey in Favorites.keys.value }
        ui.compose.onNodeWithText("Following").assertIsDisplayed()
        val addedRow = Favorites.changedSince(0).single { it.artistKey == channelKey }
        assertNull(addedRow.deletedAt)

        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_FOLLOW).performClick()
        ui.waitFor { channelKey !in Favorites.keys.value }
        ui.compose.onNodeWithText("Follow").assertIsDisplayed()
        val deletedRow = Favorites.changedSince(addedRow.updatedAt).single { it.artistKey == channelKey }
        assertNotNull(deletedRow.deletedAt)
    }

    @Test
    fun `followed channel appears on Home with cached name and opens channel screen`() {
        val channelId = "UCDEPOd0RCvw8iSTqFpSBZLA"
        val channelKey = youtubeChannelArtistKey(channelId)
        val source = YouTubeChannelSource(
            FakeChannelPort(info = ChannelInfo(channelId, "Phish Live Channel", null)),
            cacheDir = null,
        )
        runBlocking { source.resolveChannel(YouTubeChannelLocator.ChannelId(channelId)) }
        Favorites.toggle(channelKey)

        val getNav = ui.setScreen { nav ->
            HomeScreen(vm = vm, nav = nav, channelSource = source)
        }

        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.favoritesRow(channelKey)).exists()
        }

        ui.compose.onNodeWithTag(A11yTags.favoritesRow(channelKey))
            .performScrollTo()
            .assertIsDisplayed()
            .assert(hasText("Phish Live Channel"))
        ui.compose.onNodeWithTag(A11yTags.favoritesRow(channelKey)).performClick()

        ui.waitFor { getNav().currentRoute == YOUTUBE_CHANNEL_ROUTE }
        assertEquals("channel:$channelId", getNav().arg("locator"))
    }

    @Test
    fun `picking a playlist scope persists preference and updates N of M heard`() {
        val channelId = "UCDEPOd0RCvw8iSTqFpSBZLA"
        val channelKey = youtubeChannelArtistKey(channelId)
        val playlistId = "PLtest123"
        val playlists = listOf(ChannelPlaylist(playlistId, "Live Highlights", 2))
        val playlistVideos = listOf(
            ChannelVideo("vid_0000001", "Highlight 1", publishedAtMs = 1_000L, position = 0),
            ChannelVideo("vid_0000006", "Highlight 2", publishedAtMs = 6_000L, position = 1),
        )
        val source = YouTubeChannelSource(
            FakeChannelPort(
                uploadsList = sampleUploads(),
                playlistsList = playlists,
                playlistVideosMap = mapOf(playlistId to playlistVideos),
            ),
            cacheDir = null,
        )
        val finished = flowOf(listOf("youtube:vid_0000001", "youtube:vid_0000002"))

        ui.setScreen { nav ->
            YouTubeChannelScreen(
                locator = YouTubeChannelLocator.ChannelId(channelId),
                vm = vm,
                nav = nav,
                source = source,
                finishedKeysFlow = finished,
            )
        }

        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_HEARD).exists()
        }
        ui.compose.onNodeWithText("2 of 6 heard").assertIsDisplayed()

        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TOUR_CHIP).performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.youtubeChannelTourOption(playlistId)).exists()
        }
        ui.compose.onNodeWithTag(A11yTags.youtubeChannelTourOption(playlistId)).performClick()

        ui.waitFor {
            runBlocking { vm.artistTourPreferenceDao.getPreference(channelKey)?.tourName == "playlist:$playlistId" }
        }
        ui.waitFor {
            ui.compose.onNodeWithText("1 of 2 heard").exists()
        }
        ui.compose.onNodeWithText("1 of 2 heard").assertIsDisplayed()

        // Picking Uploads clears the preference and restores uploads scope
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TOUR_CHIP).performClick()
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TOUR_OPTION_UPLOADS).exists()
        }
        ui.compose.onNodeWithTag(A11yTags.YOUTUBE_CHANNEL_TOUR_OPTION_UPLOADS).performClick()

        ui.waitFor {
            runBlocking { vm.artistTourPreferenceDao.getPreference(channelKey) == null }
        }
        ui.waitFor {
            ui.compose.onNodeWithText("2 of 6 heard").exists()
        }
        assertTrue(true)
    }

    @Test
    fun `Home Next Stop shelf shows followed channel oldest unheard video and tapping plays it`() {
        val channelId = "UCDEPOd0RCvw8iSTqFpSBZLA"
        val channelKey = youtubeChannelArtistKey(channelId)
        val source = YouTubeChannelSource(
            FakeChannelPort(
                info = ChannelInfo(channelId, "Phish"),
                uploadsList = sampleUploads(),
            ),
            cacheDir = null,
        )
        runBlocking { source.resolveChannel(YouTubeChannelLocator.ChannelId(channelId)) }
        Favorites.toggle(channelKey)

        val getNav = ui.setScreen { nav ->
            HomeScreen(vm = vm, nav = nav, channelSource = source)
        }

        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.homeNextTourStopRow(channelKey)).exists()
        }
        ui.compose.onNodeWithText("Upload 1").assertIsDisplayed()
        ui.compose.onNodeWithTag(A11yTags.homeNextTourStopRow(channelKey)).performClick()

        ui.waitFor {
            getNav().currentRoute?.startsWith("youtube/") == true
        }
        assertEquals("vid_0000001", getNav().arg("videoId"))
    }
}
