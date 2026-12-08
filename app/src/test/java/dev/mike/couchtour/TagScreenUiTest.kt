package dev.mike.couchtour

import androidx.compose.ui.test.assertHasNoClickAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onFirst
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
class TagScreenUiTest {

    private val ui = ComposeUiRule()

    @get:Rule
    val rules = ui.chain

    private val vm by lazy { playerViewModelForTest() }

    private val servers = CatalogServers(
        phishIn = mapOf(
            "/tags" to """{
                "tags": [
                    {"slug": "sbd", "name": "SBD", "description": "Soundboard recording", "priority": 10, "shows_count": 2, "tracks_count": 0, "group": "Recording"},
                    {"slug": "jamcharts", "name": "Jamcharts", "description": "Notable jams", "priority": 5, "shows_count": 0, "tracks_count": 1, "group": "Performance"}
                ],
                "total_entries": 2, "total_pages": 1, "current_page": 1
            }""",
            "/years" to """[{"period":"1997","shows_count":1,"shows_with_audio_count":1}]""",
            "/shows/1997-11-22" to """{
                "date": "1997-11-22",
                "venue_name": "Hampton Coliseum",
                "audio_status": "complete",
                "tags": [
                    {"name": "SBD", "priority": 10},
                    {"name": "Matrix", "priority": 1}
                ],
                "tracks": [
                    {
                        "id": 100,
                        "title": "Halley's Comet",
                        "position": 1,
                        "duration": 900000,
                        "set_name": "Set 2",
                        "audio_status": "complete",
                        "mp3_url": "https://example.invalid/1.mp3",
                        "tags": [{"name": "Jamcharts", "priority": 5}]
                    }
                ]
            }""",
            "/shows" to """{
                "shows": [
                    {"date": "2024-08-18", "venue_name": "Mondegreen", "audio_status": "complete"},
                    {"date": "1997-11-22", "venue_name": "Hampton Coliseum", "audio_status": "complete"}
                ],
                "total_entries": 2, "total_pages": 1, "current_page": 1
            }""",
            "/tracks" to """{
                "tracks": [
                    {"id": 100, "title": "Halley's Comet", "duration": 900000, "audio_status": "complete", "mp3_url": "https://example.invalid/1.mp3", "show_date": "1997-11-22", "venue_name": "Hampton Coliseum"}
                ],
                "total_entries": 1, "total_pages": 1, "current_page": 1
            }""",
        ),
        relisten = mapOf(
            "/v3/artists" to """[{"uuid":"gd","slug":"grateful-dead","name":"Grateful Dead","show_count":3}]""",
            "/v3/artists/grateful-dead/years" to """[{"uuid":"y1","year":"1977","show_count":1}]""",
            "/v2/artists/grateful-dead/shows/1977-05-08" to """{
                "display_date": "1977-05-08",
                "venue": {"name": "Barton Hall", "location": "Ithaca, NY"},
                "sources": [{
                    "uuid": "src1",
                    "is_soundboard": true,
                    "has_flac": false,
                    "tracks": [{"uuid": "t1", "title": "Scarlet Begonias", "duration": 600, "mp3_url": "https://example.invalid/gd.mp3"}]
                }]
            }""",
        ),
    )

    @Before fun setUp() = servers.start()
    @After fun tearDown() = servers.shutdown()

    @Test
    fun `show detail resolvable tag opens tag screen and synthetic tag has no click action`() {
        val nav = ui.setScreen { ShowScreen("1997-11-22", vm, it) }
        ui.waitFor { ui.compose.onAllNodesWithTag(A11yTags.SHOW_LINK_TAG).fetchSemanticsNodes().isNotEmpty() }

        ui.compose.onNodeWithText("Matrix").assertHasNoClickAction()
        ui.compose.onNode(hasTestTag(A11yTags.SHOW_LINK_TAG) and hasText("SBD")).performClick()

        ui.waitFor { nav().currentRoute == TAG_ROUTE }
        assertEquals("sbd", nav().arg("slug"))
    }

    @Test
    fun `show detail track tag opens tag screen`() {
        val nav = ui.setScreen { ShowScreen("1997-11-22", vm, it) }
        ui.waitFor { ui.compose.onAllNodesWithTag(A11yTags.SHOW_LINK_TAG).fetchSemanticsNodes().size >= 2 }

        ui.compose.onNode(hasTestTag(A11yTags.SHOW_LINK_TAG) and hasText("Jamcharts")).performClick()

        ui.waitFor { nav().currentRoute == TAG_ROUTE }
        assertEquals("jamcharts", nav().arg("slug"))
    }

    @Test
    fun `relisten show tag has no click action`() {
        ui.setScreen { RecordingScreen("relisten", "grateful-dead", "1977-05-08", null, vm = vm, nav = it) }
        ui.waitFor { ui.compose.onNodeWithText("SBD").exists() }
        ui.compose.onNodeWithText("SBD").assertHasNoClickAction()
    }

    @Test
    fun `tag screen renders shows newest first`() {
        ui.setScreen { TagScreen("sbd", it) }
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.TAG_SCREEN).exists() &&
                ui.compose.onAllNodesWithTag(A11yTags.TAG_ROW_SHOW).fetchSemanticsNodes().isNotEmpty()
        }
        assertEquals(listOf("2024-08-18", "1997-11-22"), ui.compose.onScreenOrder(listOf("1997-11-22", "2024-08-18")))
    }

    @Test
    fun `track-only tag opens on tracks section`() {
        ui.setScreen { TagScreen("jamcharts", it) }
        ui.waitFor { ui.compose.onAllNodesWithTag(A11yTags.TAG_ROW_TRACK).fetchSemanticsNodes().isNotEmpty() }
        ui.compose.onAllNodesWithTag(A11yTags.TAG_ROW_TRACK).onFirst().assertExists()
    }

    @Test
    fun `phish artist screen has Tags entry opening tags index`() {
        val nav = ui.setScreen { ArtistScreen("phishin", "phish", it) }
        ui.waitFor { ui.compose.onNodeWithText("Tags").exists() }
        ui.compose.onNodeWithText("Tags").performClick()
        ui.waitFor { nav().currentRoute == TAGS_ROUTE }
    }

    @Test
    fun `relisten artist screen does not have Tags entry`() {
        ui.setScreen { ArtistScreen("relisten", "grateful-dead", it) }
        ui.waitFor { ui.compose.onNodeWithText("1977").exists() }
        ui.compose.onNodeWithText("Tags").assertDoesNotExist()
    }

    @Test
    fun `tags index screen renders grouped tags with phish in caption`() {
        ui.setScreen { TagsIndexScreen(it) }
        ui.waitFor {
            ui.compose.onNodeWithTag(A11yTags.TAGS_INDEX).exists() &&
                ui.compose.onAllNodesWithTag(A11yTags.TAGS_ROW).fetchSemanticsNodes().isNotEmpty()
        }
        ui.compose.onNodeWithText("Tags from phish.in").assertExists()
        ui.compose.onNodeWithText("RECORDING").assertExists()
        ui.compose.onNodeWithText("PERFORMANCE").assertExists()
    }
}
