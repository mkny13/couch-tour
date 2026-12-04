package dev.mike.couchtour

import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], qualifiers = UI_TEST_QUALIFIERS)
class VenueScreenUiTest {

    private val ui = ComposeUiRule()

    @get:Rule
    val rules = ui.chain

    private val servers = CatalogServers(
        relisten = mapOf(
            "/v3/artists" to """[{"uuid":"gd","slug":"grateful-dead","name":"Grateful Dead","show_count":3}]""",
            "/v3/artists/grateful-dead/venues" to """[{"uuid":"v1","name":"The Fillmore","location":"San Francisco, CA"}]""",
            "/v3/artists/grateful-dead/venues/v1" to """{"name":"The Fillmore","shows":[
                {"display_date":"1969-02-27","venue":{"name":"The Fillmore","location":"San Francisco, CA"}},
                {"display_date":"1971-04-26","venue":{"name":"The Fillmore","location":"San Francisco, CA"}}]}""",
        ),
    )

    @Before fun setUp() = servers.start()
    @After fun tearDown() = servers.shutdown()

    @Test
    fun `renders rows newest first and tapping one opens the show`() {
        val nav = ui.setScreen { VenueScreen("The Fillmore", "San Francisco, CA", "relisten/grateful-dead", it) }
        ui.waitFor { ui.compose.onNodeWithText("1971-04-26").exists() }
        assertEquals(listOf("1971-04-26", "1969-02-27"), ui.compose.onScreenOrder(listOf("1969-02-27", "1971-04-26")))
        ui.compose.onNodeWithTag(A11yTags.venueRow("relisten:grateful-dead", "1969-02-27")).performClick()
        ui.waitFor { nav().currentRoute?.startsWith("recording/") == true }
        assertEquals("1969-02-27", nav().arg("date"))
        assertEquals("grateful-dead", nav().arg("artistId"))
    }

    @Test
    fun `venueRoute arguments survive navigation`() {
        val nav = ui.setScreen { }
        val gd = ArtistRef(Backend.RELISTEN, "grateful-dead", "Grateful Dead")
        ui.compose.runOnUiThread { nav().navigate(venueRoute("Bill Graham & Co/Civic", "SF, CA", gd)) }
        ui.waitFor { nav().currentRoute == VENUE_ROUTE }
        assertEquals("Bill Graham & Co/Civic", nav().arg("name"))
        assertEquals("SF, CA", nav().arg("location"))
        assertEquals("relisten/grateful-dead", nav().arg("artist"))
    }
}
