package dev.mike.couchtour

import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Separate from the tall-screen source tests (an 8000dp screen plus a dialog window exhausts the heap). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], qualifiers = UI_TEST_QUALIFIERS)
class OpenUrlDialogUiTest {
    private val ui = ComposeUiRule()

    @get:Rule
    val rules = ui.chain

    private lateinit var vm: PlayerViewModel

    @Before
    fun setUp() {
        vm = playerViewModelForTest()
    }

    // Clicking it opens a dialog window, which never reads as idle under Robolectric (Compose
    // times out after 60s), so only its presence is asserted; the dialog is a UAT item.
    @Test
    fun `library offers the open url action`() {
        ui.setScreen { LibraryScreen(vm, it) }
        ui.compose.onNodeWithTag(A11yTags.LIBRARY_OPEN_URL).assertExists()
    }

    // The body is rendered without its dialog window, for the reason above.
    @Test
    fun `open url dialog rejects junk inline and hands back a recognised ref`() {
        var opened: ExternalSourceRef? = null
        ui.setScreen { OpenUrlContent(onDismiss = {}, onOpen = { opened = it }, initialText = "not a url") }
        ui.compose.onNodeWithTag(A11yTags.OPEN_URL_CONFIRM).performClick()
        ui.compose.onNodeWithTag(A11yTags.OPEN_URL_ERROR).assertExists()
        assertNull(opened)
    }

    @Test
    fun `open url dialog accepts an archive link and an m3u link`() {
        var opened: ExternalSourceRef? = null
        ui.setScreen {
            OpenUrlContent(
                onDismiss = {}, onOpen = { opened = it },
                initialText = " https://archive.org/details/${ExternalServers.ARCHIVE_ID}",
            )
        }
        ui.compose.onNodeWithTag(A11yTags.OPEN_URL_CONFIRM).performClick()
        assertEquals(ExternalSourceRef.Archive(ExternalServers.ARCHIVE_ID), opened)
        assertEquals(0, ui.compose.onAllNodesWithTag(A11yTags.OPEN_URL_ERROR).fetchSemanticsNodes().size)
        assertEquals(ExternalSourceRef.M3u(ExternalServers.M3U_URL), parseExternalSourceUrl(ExternalServers.M3U_URL))
    }

    @Test
    fun `open url field requests focus on open and accepts typed archive url`() {
        var opened: ExternalSourceRef? = null
        ui.setScreen { OpenUrlContent(onDismiss = {}, onOpen = { opened = it }) }
        ui.compose.onNodeWithTag(A11yTags.OPEN_URL_FIELD).assertIsFocused()
        ui.compose.onNodeWithTag(A11yTags.OPEN_URL_FIELD).performTextInput("https://archive.org/details/${ExternalServers.ARCHIVE_ID}")
        ui.compose.onNodeWithTag(A11yTags.OPEN_URL_CONFIRM).performClick()
        assertEquals(ExternalSourceRef.Archive(ExternalServers.ARCHIVE_ID), opened)
        assertEquals(0, ui.compose.onAllNodesWithTag(A11yTags.OPEN_URL_ERROR).fetchSemanticsNodes().size)
    }

    @Test
    fun `open url field requests focus on open and accepts typed m3u url`() {
        val m3uUrl = "https://archive.org/download/${ExternalServers.ARCHIVE_ID}/stnickspicks2024.flac16_vbr.m3u"
        var opened: ExternalSourceRef? = null
        ui.setScreen { OpenUrlContent(onDismiss = {}, onOpen = { opened = it }) }
        ui.compose.onNodeWithTag(A11yTags.OPEN_URL_FIELD).assertIsFocused()
        ui.compose.onNodeWithTag(A11yTags.OPEN_URL_FIELD).performTextInput(m3uUrl)
        ui.compose.onNodeWithTag(A11yTags.OPEN_URL_CONFIRM).performClick()
        assertEquals(ExternalSourceRef.M3u(m3uUrl), opened)
        assertEquals(0, ui.compose.onAllNodesWithTag(A11yTags.OPEN_URL_ERROR).fetchSemanticsNodes().size)
    }
}
