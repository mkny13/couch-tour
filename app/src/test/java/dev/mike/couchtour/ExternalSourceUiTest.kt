package dev.mike.couchtour

import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.longClick
import androidx.compose.ui.semantics.getOrNull
import kotlinx.coroutines.runBlocking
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
        val context = androidx.test.core.app.ApplicationProvider.getApplicationContext<android.content.Context>()
        context.getSharedPreferences("liked_tracks", android.content.Context.MODE_PRIVATE).edit().clear().commit()
        LikedTracks.init(context)
        ExternalSourcesStore.init(context)
        ExternalSourcesStore.clearForTest()
        servers.start()
        vm = playerViewModelForTest()
    }

    @After
    fun tearDown() = servers.shutdown()

    private fun tracksShown() = ui.compose.onAllNodes(hasTestTagStartingWith("external.track.")).fetchSemanticsNodes().size

    @Test
    // Compilation rows are three lines tall (#966); all 63 have to be composed to be counted.
    @Config(qualifiers = "w400dp-h16000dp")
    fun `archive item renders four set headers and 63 rows`() {
        ui.setScreen { ExternalSourceScreen(ExternalSourceRef.Archive(ExternalServers.ARCHIVE_ID), vm, it) }
        ui.waitFor { ui.compose.onAllNodesWithTag(A11yTags.externalSetHeader("Set 4")).fetchSemanticsNodes().isNotEmpty() }
        listOf("Set 1", "Set 2", "Set 3", "Set 4").forEach {
            ui.compose.onNodeWithTag(A11yTags.externalSetHeader(it)).assertExists()
        }
        assertEquals(63, tracksShown())
        ui.compose.onNodeWithText("Saint Nick's Picks - Christmas Compilation 2024").assertExists()
        // #966: a compilation row splits song, artist and gig instead of showing one long title.
        listOf("Last Christmas", "Pee Wee Ellis", "2013-12-xx · Germany").forEach {
            assertTrue(it, ui.compose.onAllNodes(hasText(it)).fetchSemanticsNodes().isNotEmpty())
        }
        ui.compose.onNodeWithTag(A11yTags.EXTERNAL_SHOW_INFO).assertDoesNotExist()
    }

    @Test
    fun `m3u lists its https entries and reports the skipped line`() {
        servers.m3uBody = ExternalServers.M3U_V1
        ui.setScreen { ExternalSourceScreen(ExternalSourceRef.M3u(ExternalServers.M3U_URL), vm, it) }
        ui.waitFor { ui.compose.onNodeWithText("Beta Song").exists() }
        ui.compose.onNodeWithTag(A11yTags.EXTERNAL_PLAY).assertExists()
        assertEquals(2, tracksShown())
        ui.compose.onNodeWithText("1 entry skipped", substring = true).assertExists()
    }

    @Test
    fun `plain headerless archive m3u renders external play and track rows`() {
        servers.m3uBody = "https://archive.org/download/${ExternalServers.ARCHIVE_ID}/stnickspicks2024s1t01.mp3\n" +
            "https://archive.org/download/${ExternalServers.ARCHIVE_ID}/stnickspicks2024s1t02.mp3\n"
        ui.setScreen { ExternalSourceScreen(ExternalSourceRef.M3u(ExternalServers.M3U_URL), vm, it) }
        ui.waitFor { ui.compose.onNodeWithTag(A11yTags.EXTERNAL_PLAY).exists() }
        ui.compose.onNodeWithTag(A11yTags.externalTrack(0)).assertExists()
        assertEquals(2, tracksShown())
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
        ui.compose.runOnUiThread { pending.value = sharedExternalRef(text) }
        ui.waitFor { nav().currentRoute == EXTERNAL_ROUTE }
        assertEquals(ExternalServers.ARCHIVE_ID, nav().arg("value"))
        assertNull("consumed once", pending.value)
    }

    private fun track(title: String) = PlayableTrack(id = title, title = title, url = "https://example.com/$title.mp3")

    @Test
    fun `resume index follows the saved track by title when the list shifts`() {
        fun progress(index: Int, title: String) = Progress(
            queueKey = "archive:x", title = "x", subtitle = "archive.org", artUrl = null,
            trackIndex = index, positionMs = 1L, trackTitle = title, updatedAt = 1L,
        )
        val same = listOf("a", "b", "c").map(::track)
        assertEquals(1, externalResumeIndex(same, progress(1, "b")))
        val shifted = listOf("new", "a", "b", "c").map(::track)
        assertEquals(3, externalResumeIndex(shifted, progress(2, "c")))
        assertNull(externalResumeIndex(listOf("a", "b").map(::track), progress(1, "gone")))
        assertNull(externalResumeIndex(emptyList(), progress(0, "a")))
    }

    @Test
    fun `listening history progress shows a resume banner that resumes at the saved track and position`() {
        val ref = ExternalSourceRef.Archive(ExternalServers.ARCHIVE_ID)
        val sixth = parseArchiveMetadata(ExternalServers.ARCHIVE_ID, servers.archiveBody).tracks[5]
        runBlocking {
            vm.progressDao.put(
                Progress(
                    queueKey = externalQueueKey(ref), title = "Saint Nick", subtitle = "archive.org", artUrl = null,
                    trackIndex = 5, positionMs = 61_000L, trackTitle = sixth.title, updatedAt = 1L,
                )
            )
        }
        val player = FakePlayer()
        ui.compose.runOnUiThread { vm.attach(player) }
        ui.setScreen { ExternalSourceScreen(ref, vm, it) }
        ui.waitFor { ui.compose.onNodeWithTag(A11yTags.EXTERNAL_RESUME).exists() }
        ui.compose.onNodeWithText("Resume", substring = true).assertExists()
        ui.compose.onNodeWithTag(A11yTags.EXTERNAL_RESUME).performClick()
        ui.waitFor { player.mediaItemCount == 63 }
        ui.compose.runOnUiThread {
            assertEquals(5, player.currentMediaItemIndex)
            assertEquals(61_000L, player.currentPosition)
        }
        // Process-wide DB and a live player must not leak into the next test.
        ui.compose.runOnUiThread { player.release() }
        runBlocking { vm.progressDao.clear(externalQueueKey(ref), 2L) }
    }

    @Test
    fun `long-pressing an m3u track favorites and unfavorites with full metadata`() {
        servers.m3uBody = ExternalServers.M3U_V1
        val ref = ExternalSourceRef.M3u(ExternalServers.M3U_URL)
        ui.setScreen { ExternalSourceScreen(ref, vm, it) }
        ui.waitFor { ui.compose.onNodeWithText("Beta Song").exists() }

        ui.compose.onNodeWithTag(A11yTags.externalTrack(1)).performTouchInput { longClick() }
        ui.compose.onNodeWithText("Favorite").assertExists()
        assertEquals(0, ui.compose.onAllNodes(hasText("Add to playlist")).fetchSemanticsNodes().size)
        ui.compose.onNodeWithText("Favorite").performClick()

        ui.waitFor { LikedTracks.entries.value.size == 1 }
        val liked = LikedTracks.entries.value.single()
        assertEquals("Beta Song", liked.title)
        assertEquals("m3u", liked.backend)
        assertEquals(ExternalServers.M3U_URL, liked.sourceUrl)
        assertEquals("https://example.com/b.mp3", liked.streamUrl)
        assertEquals(130_000L, liked.durationMs)
        assertTrue(liked.sourceTitle.isNotBlank())

        ui.compose.onNodeWithTag(A11yTags.externalTrack(1)).performTouchInput { longClick() }
        ui.compose.onNodeWithText("Unfavorite").performClick()
        ui.waitFor { LikedTracks.ids.value.isEmpty() }
    }

    @Test
    fun `long-pressing an archive track favorites and unfavorites without add to playlist`() {
        val ref = ExternalSourceRef.Archive(ExternalServers.ARCHIVE_ID)
        ui.setScreen { ExternalSourceScreen(ref, vm, it) }
        ui.waitFor { ui.compose.onNodeWithTag(A11yTags.externalTrack(0)).exists() }

        ui.compose.onNodeWithTag(A11yTags.externalTrack(0)).performTouchInput { longClick() }
        ui.compose.onNodeWithText("Favorite").assertExists()
        assertEquals(0, ui.compose.onAllNodes(hasText("Add to playlist")).fetchSemanticsNodes().size)
        ui.compose.onNodeWithText("Favorite").performClick()

        ui.waitFor { LikedTracks.entries.value.size == 1 }
        val liked = LikedTracks.entries.value.single()
        assertEquals("archive", liked.backend)
        assertNull(liked.sourceUrl)
        assertEquals("Saint Nick's Picks - Christmas Compilation 2024", liked.sourceTitle)
        assertTrue(liked.streamUrl?.startsWith("https://") == true)

        ui.compose.onNodeWithTag(A11yTags.externalTrack(0)).performTouchInput { longClick() }
        ui.compose.onNodeWithText("Unfavorite").performClick()
        ui.waitFor { LikedTracks.ids.value.isEmpty() }
    }

    // #1087: an m3u row synced from another device before its playlist record arrived.
    private val orphanKey = "m3u:" + "1".repeat(64)
    private val orphanProgress = Progress(
        queueKey = orphanKey, title = "Lil Saint Jerry", subtitle = "M3U playlist", artUrl = null,
        trackIndex = 2, positionMs = 30_000L, trackTitle = "Deal", updatedAt = 5L, artist = "Lil Saint Jerry",
    )

    @Test
    fun `continue listening m3u row without a record says how to resume and tapping it explains`() {
        org.robolectric.shadows.ShadowToast.reset()
        val nav = ui.setScreen { InProgressLedgerRow(orphanProgress, vm, it, androidx.compose.ui.Modifier.testTag("orphan.row")) }
        ui.compose.onNodeWithText(M3U_MISSING_RECORD_MESSAGE).assertExists()

        ui.compose.onNodeWithTag("orphan.row").performClick()
        ui.compose.waitForIdle()
        assertEquals(M3U_MISSING_RECORD_MESSAGE, org.robolectric.shadows.ShadowToast.getTextOfLatestToast())
        assertEquals("start", nav().currentRoute)

        // Once the record syncs in, the row turns back into a normal resumable row.
        ui.compose.runOnUiThread {
            ExternalSourcesStore.applyFromSync(
                listOf(ExternalSourceRecord(orphanKey, "m3u", ExternalServers.M3U_URL, "Lil Saint Jerry", false, 1L, 2L))
            )
        }
        ui.compose.waitForIdle()
        ui.compose.onNodeWithText(M3U_MISSING_RECORD_MESSAGE).assertDoesNotExist()
        ui.compose.onNodeWithText("Deal").assertExists()
    }

    @Test
    fun `history m3u row without a record says how to resume`() {
        runBlocking { vm.progressDao.put(orphanProgress) }
        org.robolectric.shadows.ShadowToast.reset()
        val nav = ui.setScreen { HistoryScreen(vm, it) }
        ui.waitFor { ui.compose.onAllNodes(hasText(M3U_MISSING_RECORD_MESSAGE)).fetchSemanticsNodes().isNotEmpty() }
        ui.compose.onNodeWithText(M3U_MISSING_RECORD_MESSAGE).performClick()
        ui.compose.waitForIdle()
        assertEquals(M3U_MISSING_RECORD_MESSAGE, org.robolectric.shadows.ShadowToast.getTextOfLatestToast())
        assertEquals("start", nav().currentRoute)
        runBlocking { vm.progressDao.clear(orphanKey, 10L) }
    }

    private fun hasTestTagStartingWith(prefix: String) = androidx.compose.ui.test.SemanticsMatcher(
        "testTag startsWith $prefix"
    ) { node ->
        node.config.getOrNull(androidx.compose.ui.semantics.SemanticsProperties.TestTag)?.startsWith(prefix) == true
    }
}
