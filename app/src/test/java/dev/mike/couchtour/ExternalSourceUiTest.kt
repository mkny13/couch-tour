package dev.mike.couchtour

import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.longClick
import androidx.compose.ui.semantics.getOrNull
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], qualifiers = "w400dp-h8000dp")
class ExternalSourceUiTest {
    private val ui = ComposeUiRule()

    @get:Rule
    val rules = ui.chain

    private val servers = ExternalServers()
    private lateinit var vm: PlayerViewModel

    @Before
    fun setUp() {
        ExternalSourcesStore.init(androidx.test.core.app.ApplicationProvider.getApplicationContext())
        ExternalSourcesStore.clearForTest()
        servers.start()
        vm = playerViewModelForTest()
    }

    @After
    fun tearDown() = servers.shutdown()

    private fun tracksShown() = ui.compose.onAllNodes(hasTestTagStartingWith("external.track.")).fetchSemanticsNodes().size

    @Test
    fun `archive item renders four set headers and 63 rows`() {
        ui.setScreen { ExternalSourceScreen(ExternalSourceRef.Archive(ExternalServers.ARCHIVE_ID), vm, it) }
        ui.waitFor { ui.compose.onAllNodesWithTag(A11yTags.externalSetHeader("Set 4")).fetchSemanticsNodes().isNotEmpty() }
        listOf("Set 1", "Set 2", "Set 3", "Set 4").forEach {
            ui.compose.onNodeWithTag(A11yTags.externalSetHeader(it)).assertExists()
        }
        assertEquals(63, tracksShown())
        ui.compose.onNodeWithText("Saint Nick's Picks - Christmas Compilation 2024").assertExists()
    }

    @Test
    fun `m3u lists its https entries and reports the skipped line`() {
        servers.m3uBody = ExternalServers.M3U_V1
        ui.setScreen { ExternalSourceScreen(ExternalSourceRef.M3u(ExternalServers.M3U_URL), vm, it) }
        ui.waitFor { ui.compose.onNodeWithText("Beta Song").exists() }
        assertEquals(2, tracksShown())
        ui.compose.onNodeWithText("1 entry skipped", substring = true).assertExists()
    }

    @Test
    fun `an unreachable source shows an error instead of an empty list`() {
        servers.archiveBody = "{}"
        ui.setScreen { ExternalSourceScreen(ExternalSourceRef.Archive(ExternalServers.ARCHIVE_ID), vm, it) }
        ui.waitFor { ui.compose.onNodeWithTag(A11yTags.EXTERNAL_ERROR).exists() }
        assertEquals(0, tracksShown())
    }

    @Test
    fun `save puts the source in the library and reopening an m3u re-fetches it`() {
        servers.m3uBody = ExternalServers.M3U_V1
        var reopen by mutableIntStateOf(0)
        ui.setScreen { nav ->
            key(reopen) { ExternalSourceScreen(ExternalSourceRef.M3u(ExternalServers.M3U_URL), vm, nav) }
        }
        ui.waitFor { ui.compose.onNodeWithText("Beta Song").exists() }
        val key = m3uQueueKey(ExternalServers.M3U_URL)
        assertTrue(ExternalSourcesStore.saved().isEmpty())
        assertEquals(false, ExternalSourcesStore.record(key)?.saved)

        ui.compose.onNodeWithTag(A11yTags.EXTERNAL_SAVE).performClick()
        ui.waitFor { ExternalSourcesStore.saved().any { it.queueKey == key } }
        ui.compose.onNodeWithText("Saved").assertExists()

        // The source changed upstream; reopening must show the new entries.
        servers.m3uBody = ExternalServers.M3U_V2
        val before = servers.m3uRequests.get()
        reopen++
        ui.waitFor { ui.compose.onNodeWithText("Gamma Song").exists() }
        assertTrue(servers.m3uRequests.get() > before)
        assertEquals(0, ui.compose.onAllNodes(hasText("Beta Song")).fetchSemanticsNodes().size)
        assertTrue("reopen keeps the saved flag", ExternalSourcesStore.record(key)!!.saved)
    }

    @Test
    fun `library lists a saved source and tapping it opens the source screen`() {
        val ref = ExternalSourceRef.M3u(ExternalServers.M3U_URL)
        ExternalSourcesStore.upsert(ref, "Christmas Mix")
        ExternalSourcesStore.setSaved(m3uQueueKey(ref.url), true)
        val nav = ui.setScreen { LibraryScreen(vm, it) }
        ui.waitFor { ui.compose.onNodeWithText("Christmas Mix").exists() }
        ui.compose.onNodeWithText("Christmas Mix").performClick()
        ui.waitFor { nav().currentRoute == EXTERNAL_ROUTE }
        assertEquals("m3u", nav().arg("kind"))
        assertEquals(ref.url, nav().arg("value"))
    }

    @Test
    fun `long-press removes a saved source from the library`() {
        val ref = ExternalSourceRef.Archive(ExternalServers.ARCHIVE_ID)
        ExternalSourcesStore.upsert(ref, "Saint Nick")
        ExternalSourcesStore.setSaved(archiveQueueKey(ref.identifier), true)
        ui.setScreen { LibraryScreen(vm, it) }
        ui.waitFor { ui.compose.onNodeWithText("Saint Nick").exists() }
        ui.compose.onNodeWithText("Saint Nick").performTouchInput { longClick() }
        ui.compose.onNodeWithText("Remove from Library").performClick()
        ui.waitFor { ExternalSourcesStore.saved().isEmpty() }
        assertEquals(false, ExternalSourcesStore.record(archiveQueueKey(ref.identifier))?.saved)
    }

    @Test
    fun `a shared text with surrounding words opens the source screen`() {
        val text = "Check this out https://archive.org/details/${ExternalServers.ARCHIVE_ID}?foo=1 so good"
        assertEquals(ExternalSourceRef.Archive(ExternalServers.ARCHIVE_ID), sharedExternalRef(text))
        assertNull(sharedExternalRef("no links here"))
        assertNull(sharedExternalRef("see https://example.com/page.html"))
        assertNull(sharedExternalRef(null))

        val pending = mutableStateOf<ExternalSourceRef?>(null)
        val nav = ui.setScreen { OpenSharedSourceEffect(pending, it) }
        pending.value = sharedExternalRef(text)
        ui.waitFor { nav().currentRoute == EXTERNAL_ROUTE }
        assertEquals(ExternalServers.ARCHIVE_ID, nav().arg("value"))
        assertNull("consumed once", pending.value)
    }

    private fun hasTestTagStartingWith(prefix: String) = androidx.compose.ui.test.SemanticsMatcher(
        "testTag startsWith $prefix"
    ) { node ->
        node.config.getOrNull(androidx.compose.ui.semantics.SemanticsProperties.TestTag)?.startsWith(prefix) == true
    }
}
