package dev.mike.couchtour

import android.content.Context
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isEnabled
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.runBlocking
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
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
class TrackContextMenuUiTest {

    private val ui = ComposeUiRule()

    @get:Rule
    val rules = ui.chain

    private lateinit var server: MockWebServer
    private lateinit var vm: PlayerViewModel
    private lateinit var playlistId: String

    @Before
    fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        context.getSharedPreferences("liked_tracks", Context.MODE_PRIVATE).edit().clear().commit()
        LikedTracks.init(context)
        server = MockWebServer()
        server.start()
        PhishInApi.baseUrl = server.url("/api/v2")
        Session.init(context)
        Session.logout()
        vm = playerViewModelForTest()
        playlistId = runBlocking { vm.createLocalPlaylist("Tour Picks") }
    }

    @After
    fun tearDown() {
        runBlocking { vm.localPlaylistDao.deletePlaylist(playlistId) }
        Session.logout()
        server.shutdown()
        PhishInApi.baseUrl = "https://phish.in/api/v2".toHttpUrl()
    }

    private fun signIn() {
        server.enqueue(
            MockResponse().setBody("""{"jwt":"the-jwt","username":"tester","email":"t@example.com"}""")
        )
        runBlocking { Session.login("t@example.com", "password") }
        server.takeRequest()
    }

    @Test
    fun `phishin track row long-press favorites, syncs trailing heart, and adds to playlist`() {
        signIn()
        val track = Track(
            id = 42L,
            title = "Ghost",
            likesCount = 5,
            likedByUser = false,
            duration = 720_000L,
            audioStatus = "complete",
            mp3Url = "https://example.com/ghost.mp3",
        )
        ui.setScreen { nav ->
            TrackRow(
                track = track,
                number = 1,
                date = "1997-11-17",
                artUrl = null,
                vm = vm,
                nav = nav,
                catalogTags = emptyList(),
                onClick = {},
            )
        }

        ui.compose.onNodeWithContentDescription("Like").assertExists()
        ui.compose.onNodeWithText("5").assertExists()

        // Long-press to Favorite
        server.enqueue(MockResponse().setBody("{}"))
        ui.compose.onNodeWithText("Ghost").performTouchInput { longClick() }
        ui.compose.onNodeWithText("Favorite").performClick()

        ui.waitFor { ui.compose.onNodeWithContentDescription("Unlike").exists() }
        ui.compose.onNodeWithText("6").assertExists()
        val likeReq = server.takeRequest()
        assertEquals("POST", likeReq.method)
        assertTrue(likeReq.body.readUtf8().contains("42"))

        // Long-press again to Unfavorite
        server.enqueue(MockResponse().setBody("{}"))
        ui.compose.onNodeWithText("Ghost").performTouchInput { longClick() }
        // Wait for the prior like request's coroutine to finish clearing LikeState.busy.
        ui.waitFor { ui.compose.onAllNodes(hasText("Unfavorite") and isEnabled()).fetchSemanticsNodes().isNotEmpty() }
        ui.compose.onNodeWithText("Unfavorite").performClick()

        ui.waitFor { ui.compose.onNodeWithContentDescription("Like").exists() }
        ui.compose.onNodeWithText("5").assertExists()
        val unlikeReq = server.takeRequest()
        assertEquals("DELETE", unlikeReq.method)

        // Long-press to Add to playlist
        ui.compose.onNodeWithText("Ghost").performTouchInput { longClick() }
        ui.compose.onNodeWithText("Add to playlist").performClick()
        ui.waitFor { ui.compose.onNodeWithText("Tour Picks").exists() }
        ui.compose.onNodeWithText("Tour Picks").performClick()

        ui.waitFor { runBlocking { vm.localPlaylistDao.tracksOnce(playlistId) }.size == 1 }
        val saved = runBlocking { vm.localPlaylistDao.tracksOnce(playlistId) }.single()
        assertEquals("42", saved.trackId)
        assertEquals(Backend.PHISHIN.id, saved.backend)
    }

    @Test
    fun `phishin track row when signed out omits favorite but allows add to playlist`() {
        val track = Track(
            id = 43L,
            title = "Bathtub Gin",
            likesCount = 2,
            likedByUser = false,
            duration = 600_000L,
            audioStatus = "complete",
            mp3Url = "https://example.com/gin.mp3",
        )
        ui.setScreen { nav ->
            TrackRow(
                track = track,
                number = 2,
                date = "1997-08-17",
                artUrl = null,
                vm = vm,
                nav = nav,
                catalogTags = emptyList(),
                onClick = {},
            )
        }

        ui.compose.onNodeWithText("Bathtub Gin").performTouchInput { longClick() }
        ui.compose.onNodeWithText("Add to playlist").assertExists()
        ui.compose.onAllNodesWithText("Favorite").assertCountEquals(0)
        ui.compose.onAllNodesWithText("Unfavorite").assertCountEquals(0)
    }

    @Test
    fun `relisten recording track row long-press favorites, syncs trailing heart, and adds to playlist`() {
        val track = PlayableTrack(
            id = "rel-track-1",
            title = "Scarlet Begonias",
            durationMs = 540_000L,
            url = "https://example.com/scarlet.mp3",
            venueName = "Barton Hall",
        )
        val artist = ArtistRef(backend = Backend.RELISTEN, id = "grateful-dead", name = "Grateful Dead")
        ui.setScreen { nav ->
            RecordingTrackRow(
                track = track,
                number = 1,
                artist = artist,
                date = "1977-05-08",
                recordingId = "rec-123",
                vm = vm,
                nav = nav,
                catalogTags = emptyList(),
                onClick = {},
            )
        }

        ui.compose.onNodeWithContentDescription("Like").assertExists()

        // Long-press to Favorite
        ui.compose.onNodeWithText("Scarlet Begonias").performTouchInput { longClick() }
        ui.compose.onNodeWithText("Favorite").performClick()

        ui.waitFor { "rel-track-1" in LikedTracks.ids.value }
        ui.waitFor { ui.compose.onNodeWithContentDescription("Unlike").exists() }
        ui.compose.onAllNodesWithContentDescription("Like").assertCountEquals(0)

        // Long-press again to Unfavorite
        ui.compose.onNodeWithText("Scarlet Begonias").performTouchInput { longClick() }
        ui.compose.onNodeWithText("Unfavorite").performClick()

        ui.waitFor { "rel-track-1" !in LikedTracks.ids.value }
        ui.waitFor { ui.compose.onNodeWithContentDescription("Like").exists() }

        // Long-press to Add to playlist
        ui.compose.onNodeWithText("Scarlet Begonias").performTouchInput { longClick() }
        ui.compose.onNodeWithText("Add to playlist").performClick()
        ui.waitFor { ui.compose.onNodeWithText("Tour Picks").exists() }
        ui.compose.onNodeWithText("Tour Picks").performClick()

        ui.waitFor { runBlocking { vm.localPlaylistDao.tracksOnce(playlistId) }.size == 1 }
        val saved = runBlocking { vm.localPlaylistDao.tracksOnce(playlistId) }.single()
        assertEquals("rel-track-1", saved.trackId)
        assertEquals(Backend.RELISTEN.id, saved.backend)
        assertEquals("rec-123", saved.recordingId)
    }
}
