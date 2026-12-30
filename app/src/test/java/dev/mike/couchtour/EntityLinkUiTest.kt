package dev.mike.couchtour

import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Dates, artists and venues are links on Home's In Progress rows, the mini player and Now
 * Playing (#910), and tapping one doesn't fire the row's own action.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], qualifiers = UI_TEST_QUALIFIERS)
class EntityLinkUiTest {

    private val ui = ComposeUiRule()

    @get:Rule
    val rules = ui.chain

    private lateinit var vm: PlayerViewModel
    private val player = FakePlayer()

    private val progress = Progress(
        queueKey = showQueueKey("1997-11-22"),
        title = "1997-11-22",
        subtitle = "Hampton Coliseum",
        artUrl = null,
        trackIndex = 1,
        positionMs = 42_000,
        trackTitle = "Black-Eyed Katy",
        updatedAt = 1_000,
        artist = "Phish",
    )

    private val show = Show(
        date = "1997-11-22",
        venueName = "Hampton Coliseum",
        audioStatus = "complete",
        tracks = listOf(
            Track(
                id = 100L, title = "Tweezer", position = 1, duration = 600_000,
                setName = "Set 2", audioStatus = "complete", mp3Url = "https://example.invalid/1.mp3",
            ),
        ),
    )

    @Before
    fun setUp() {
        vm = playerViewModelForTest()
        runBlocking { vm.progressDao.put(progress) }
    }

    @After
    fun tearDown() {
        runBlocking { vm.progressDao.clear(progress.queueKey, System.currentTimeMillis()) }
    }

    private fun startShow() {
        ui.compose.runOnUiThread {
            vm.attach(player)
            vm.playShow(show)
        }
        ui.waitFor { vm.state.value.showDate.isNotEmpty() }
    }

    private fun assertRoute(nav: () -> androidx.navigation.NavHostController, route: String) {
        ui.compose.waitForIdle()
        assertEquals(route, nav().currentRoute)
    }

    @Test
    fun `in progress date link opens the show`() {
        val nav = ui.setScreen { InProgressLedgerRow(progress, vm, it) }
        ui.compose.onNodeWithTag(A11yTags.HOME_INPROGRESS_LINK_DATE).performClick()
        assertRoute(nav, "show/{date}")
        assertEquals("1997-11-22", nav().arg("date"))
    }

    @Test
    fun `in progress artist link opens the artist`() {
        val nav = ui.setScreen { InProgressLedgerRow(progress, vm, it) }
        ui.compose.onNodeWithTag(A11yTags.HOME_INPROGRESS_LINK_ARTIST).performClick()
        assertRoute(nav, "artist/{backend}/{id}")
        assertEquals("phishin", nav().arg("backend"))
        assertEquals("phish", nav().arg("id"))
    }

    @Test
    fun `in progress venue link opens the venue`() {
        val nav = ui.setScreen { InProgressLedgerRow(progress, vm, it) }
        ui.compose.onNodeWithTag(A11yTags.HOME_INPROGRESS_LINK_VENUE).performClick()
        assertRoute(nav, VENUE_ROUTE)
        assertEquals("Hampton Coliseum", nav().arg("name"))
    }

    @Test
    fun `in progress phish show venue link splits venue name and location`() {
        val located = progress.copy(
            queueKey = showQueueKey("1995-11-11"),
            title = "1995-11-11",
            subtitle = "Fox Theater · Atlanta, GA",
        )
        val nav = ui.setScreen { InProgressLedgerRow(located, vm, it) }
        ui.compose.onNodeWithTag(A11yTags.HOME_INPROGRESS_LINK_VENUE).performClick()
        assertRoute(nav, VENUE_ROUTE)
        assertEquals("Fox Theater", nav().arg("name"))
        assertEquals("Atlanta, GA", nav().arg("location"))
    }

    @Test
    fun `in progress relisten recording venue link splits venue name and location`() {
        val moe = progress.copy(
            queueKey = recordingQueueKey("moe", "2006-03-04", "src-1"),
            title = "2006-03-04",
            subtitle = "Fox Theater · Atlanta, GA",
            artist = "moe.",
        )
        val nav = ui.setScreen { InProgressLedgerRow(moe, vm, it) }
        ui.compose.onNodeWithTag(A11yTags.HOME_INPROGRESS_LINK_VENUE).performClick()
        assertRoute(nav, VENUE_ROUTE)
        assertEquals("Fox Theater", nav().arg("name"))
        assertEquals("Atlanta, GA", nav().arg("location"))
        assertEquals("relisten/moe", nav().arg("artist"))
    }

    @Test
    fun `tapping the rest of an in progress row still opens the queue`() {
        val nav = ui.setScreen { InProgressLedgerRow(progress, vm, it) }
        ui.compose.onNodeWithText("Black-Eyed Katy").performClick()
        assertRoute(nav, "show/{date}")
        assertEquals("1997-11-22", nav().arg("date"))
    }

    @Test
    fun `now playing links date artist and venue`() {
        val nav = ui.setScreen { NowPlayingScreen(vm, it) }
        startShow()
        ui.compose.onNodeWithTag(A11yTags.NOWPLAYING_LINK_VENUE).performClick()
        assertRoute(nav, VENUE_ROUTE)
        assertEquals("Hampton Coliseum", nav().arg("name"))
    }

    @Test
    fun `now playing phish show venue link passes name and location`() {
        val locatedShow = show.copy(
            date = "1995-11-11",
            venueName = "Fox Theater",
            venue = Venue(name = "Fox Theater", location = "Atlanta, GA"),
        )
        val nav = ui.setScreen { NowPlayingScreen(vm, it) }
        ui.compose.runOnUiThread {
            vm.attach(player)
            vm.playShow(locatedShow)
        }
        ui.waitFor { vm.state.value.showDate == "1995-11-11" }
        ui.compose.onNodeWithTag(A11yTags.NOWPLAYING_LINK_VENUE).performClick()
        assertRoute(nav, VENUE_ROUTE)
        assertEquals("Fox Theater", nav().arg("name"))
        assertEquals("Atlanta, GA", nav().arg("location"))
    }

    @Test
    fun `now playing relisten recording venue link passes name and location`() {
        val moe = ArtistRef(Backend.RELISTEN, "moe", "moe.")
        val detail = ShowDetail(
            summary = ShowSummary(
                artist = moe,
                date = "2006-03-04",
                venue = "Fox Theater",
                location = "Atlanta, GA",
            ),
            recording = RecordingRef(
                id = "src-1",
                label = "SBD",
                isSoundboard = true,
            ),
            tracks = listOf(
                PlayableTrack(
                    id = "t1",
                    title = "Rebubula",
                    url = "https://example.invalid/1.mp3",
                    durationMs = 300_000,
                    showDate = "2006-03-04",
                ),
            ),
        )
        val nav = ui.setScreen { NowPlayingScreen(vm, it) }
        ui.compose.runOnUiThread {
            vm.attach(player)
            vm.playRecording(detail)
        }
        ui.waitFor { vm.state.value.showDate == "2006-03-04" }
        ui.compose.onNodeWithTag(A11yTags.NOWPLAYING_LINK_VENUE).performClick()
        assertRoute(nav, VENUE_ROUTE)
        assertEquals("Fox Theater", nav().arg("name"))
        assertEquals("Atlanta, GA", nav().arg("location"))
        assertEquals("relisten/moe", nav().arg("artist"))
    }

    @Test
    fun `now playing placeholder restore splits venue name and location`() {
        val located = progress.copy(
            queueKey = recordingQueueKey("moe", "2006-03-04", "src-1"),
            title = "2006-03-04",
            subtitle = "Fox Theater · Atlanta, GA",
            artist = "moe.",
        )
        val nav = ui.setScreen { NowPlayingScreen(vm, it) }
        ui.compose.runOnUiThread {
            vm.publishPlaceholder(located)
        }
        ui.waitFor { vm.state.value.showDate == "2006-03-04" }
        ui.compose.onNodeWithTag(A11yTags.NOWPLAYING_LINK_VENUE).performClick()
        assertRoute(nav, VENUE_ROUTE)
        assertEquals("Fox Theater", nav().arg("name"))
        assertEquals("Atlanta, GA", nav().arg("location"))
    }

    @Test
    fun `now playing artist and date links navigate`() {
        val nav = ui.setScreen { NowPlayingScreen(vm, it) }
        startShow()
        ui.compose.onNodeWithTag(A11yTags.NOWPLAYING_LINK_ARTIST).performClick()
        assertRoute(nav, "artist/{backend}/{id}")
        assertEquals("phish", nav().arg("id"))
    }

    @Test
    fun `now playing date link opens the show`() {
        val nav = ui.setScreen { NowPlayingScreen(vm, it) }
        startShow()
        ui.compose.onNodeWithTag(A11yTags.NOWPLAYING_LINK_DATE).performClick()
        assertRoute(nav, "show/{date}")
        assertEquals("1997-11-22", nav().arg("date"))
    }

    @Test
    fun `mini player date and artist are links but the row still opens the player`() {
        val nav = ui.setScreen {
            val state by vm.state.collectAsState()
            MiniPlayer(state, vm, it)
        }
        startShow()
        ui.compose.onNodeWithTag(A11yTags.MINIPLAYER_LINK_ARTIST).performClick()
        assertRoute(nav, "artist/{backend}/{id}")
    }

    @Test
    fun `mini player date link opens the show and track title opens the player`() {
        val nav = ui.setScreen {
            val state by vm.state.collectAsState()
            MiniPlayer(state, vm, it)
        }
        startShow()
        ui.compose.onNodeWithTag(A11yTags.MINIPLAYER_LINK_DATE).performClick()
        assertRoute(nav, "show/{date}")
    }

    @Test
    fun `mini player body tap still opens the player`() {
        val nav = ui.setScreen {
            val state by vm.state.collectAsState()
            MiniPlayer(state, vm, it)
        }
        startShow()
        ui.compose.onNodeWithText("Tweezer").performClick()
        assertRoute(nav, "player")
    }

    @Test
    fun `show header artist link opens phish artist`() {
        val locatedShow = show.copy(
            date = "1995-11-11",
            venueName = "Fox Theater",
            venue = Venue(name = "Fox Theater", location = "Atlanta, GA"),
        )
        val nav = ui.setScreen {
            ShowHeader(show = locatedShow, trackCount = 1, nav = it, catalogTags = emptyList())
        }
        ui.compose.onNodeWithTag(A11yTags.SHOW_LINK_ARTIST).performClick()
        assertRoute(nav, "artist/{backend}/{id}")
        assertEquals("phishin", nav().arg("backend"))
        assertEquals("phish", nav().arg("id"))
    }

    @Test
    fun `show header venue link opens venue with name location and phish artist`() {
        val locatedShow = show.copy(
            date = "1995-11-11",
            venueName = "Fox Theater",
            venue = Venue(name = "Fox Theater", location = "Atlanta, GA"),
        )
        val nav = ui.setScreen {
            ShowHeader(show = locatedShow, trackCount = 1, nav = it, catalogTags = emptyList())
        }
        ui.compose.onNodeWithTag(A11yTags.SHOW_LINK_VENUE).performClick()
        assertRoute(nav, VENUE_ROUTE)
        assertEquals("Fox Theater", nav().arg("name"))
        assertEquals("Atlanta, GA", nav().arg("location"))
        assertEquals("phishin/phish", nav().arg("artist"))
    }
}
