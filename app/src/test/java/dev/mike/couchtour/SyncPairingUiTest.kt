package dev.mike.couchtour

import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.runBlocking
import okhttp3.HttpUrl
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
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
class SyncPairingUiTest {
    private val ui = ComposeUiRule()

    @get:Rule
    val rules = ui.chain

    private lateinit var vm: PlayerViewModel
    private lateinit var server: MockWebServer
    private lateinit var previousSyncBaseUrl: HttpUrl

    @Before
    fun setUp() {
        SyncSession.init(ApplicationProvider.getApplicationContext())
        SyncSession.unlink()
        vm = playerViewModelForTest()
        server = MockWebServer()
        server.start()
        previousSyncBaseUrl = SyncApi.baseUrl
        SyncApi.baseUrl = server.url("/")
    }

    @After
    fun tearDown() {
        SyncSession.unlink()
        SyncApi.baseUrl = previousSyncBaseUrl
        server.shutdown()
    }

    @Test
    fun `settings screen exposes sync status and action tags and opens sync screen`() {
        val getNav = ui.setScreen { nav ->
            SettingsScreen(vm, nav)
        }
        ui.compose.onNodeWithTag(A11yTags.SETTINGS_SYNC_STATUS, useUnmergedTree = true).assertExists()
        ui.compose.onNodeWithTag(A11yTags.SETTINGS_SYNC_ACTION, useUnmergedTree = true).assertExists()
        ui.compose.onNodeWithTag(A11yTags.SETTINGS_SYNC_STATUS, useUnmergedTree = true).performClick()
        assertEquals("sync", getNav().currentBackStackEntry?.destination?.route)
    }

    @Test
    fun `sync screen exposes code input and join button when unpaired`() {
        ui.setScreen { nav -> SyncScreen(vm, nav) }
        ui.compose.onNodeWithTag("sync.code_input", useUnmergedTree = true).assertExists()
        ui.compose.onNodeWithTag("sync.join", useUnmergedTree = true).assertExists()
    }

    @Test
    fun `sync screen exposes unlink and sync now when paired`() {
        server.enqueue(
            MockResponse()
                .setResponseCode(200)
                .setBody("""{"deviceId":"d2","deviceToken":"ct_y"}""")
        )
        server.enqueue(
            MockResponse()
                .setResponseCode(200)
                .setBody("""{"devices":[{"deviceId":"d2","name":"Pixel","platform":"android","createdAt":1,"isSelf":true}]}""")
        )
        runBlocking { SyncSession.claimPairing("ABCD1234") }
        assertEquals(true, SyncSession.paired.value)

        ui.setScreen { nav -> SyncScreen(vm, nav) }
        ui.compose.onNodeWithTag("sync.unlink", useUnmergedTree = true).assertExists()
        ui.compose.onNodeWithTag("sync.now", useUnmergedTree = true).assertExists()
    }
}
