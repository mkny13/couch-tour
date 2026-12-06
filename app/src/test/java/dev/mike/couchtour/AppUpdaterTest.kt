package dev.mike.couchtour

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class AppUpdaterTest {

    private lateinit var server: MockWebServer
    private lateinit var context: Context
    private var nowMs: Long = 1_700_000_000_000L
    private val enqueuedDownloads = mutableListOf<Triple<String, String, String>>()

    @Before
    fun setUp() {
        server = MockWebServer()
        server.start()
        context = ApplicationProvider.getApplicationContext()
        context.getSharedPreferences("app_updater_test", Context.MODE_PRIVATE)
            .edit()
            .clear()
            .commit()
        enqueuedDownloads.clear()
    }

    @After
    fun tearDown() {
        server.shutdown()
    }

    private fun client(
        applicationId: String = "dev.mike.couchtour",
        currentVersionName: String = "v0.99",
    ): AppUpdaterClient {
        val prefs = context.getSharedPreferences("app_updater_test", Context.MODE_PRIVATE)
        return AppUpdaterClient(
            prefs = prefs,
            httpClient = OkHttpClient(),
            baseUrl = server.url("/").toString().trimEnd('/'),
            applicationId = applicationId,
            currentVersionName = currentVersionName,
            clock = { nowMs },
            downloader = ApkDownloader { url, fileName, tagName ->
                enqueuedDownloads += Triple(url, fileName, tagName)
                42L
            },
        )
    }

    @Test
    fun `queries public GitHub releases with Accept header and no Authorization header`() = runBlocking {
        server.enqueue(MockResponse().setResponseCode(200).setBody("[]"))
        val updater = client()

        updater.checkOnLaunch()

        val req = server.takeRequest()
        assertEquals("GET", req.method)
        assertEquals("/repos/mkny13/couch-tour/releases", req.path)
        assertEquals("application/vnd.github+json", req.getHeader("Accept"))
        assertNull(req.getHeader("Authorization"))
    }

    @Test
    fun `production channel ignores prereleases and drafts`() = runBlocking {
        server.enqueue(
            MockResponse().setResponseCode(200).setBody(
                """
                [
                  {
                    "tag_name": "v0.102",
                    "name": "Draft",
                    "body": "Draft notes",
                    "prerelease": false,
                    "draft": true,
                    "assets": [
                      {"name": "couch-tour-v0.102.apk", "browser_download_url": "https://example.com/v0.102.apk"}
                    ]
                  },
                  {
                    "tag_name": "v0.101",
                    "name": "Beta",
                    "body": "Beta notes",
                    "prerelease": true,
                    "draft": false,
                    "assets": [
                      {"name": "couch-tour-v0.101.apk", "browser_download_url": "https://example.com/v0.101.apk"}
                    ]
                  },
                  {
                    "tag_name": "v0.100",
                    "name": "Stable",
                    "body": "Stable notes",
                    "prerelease": false,
                    "draft": false,
                    "assets": [
                      {"name": "couch-tour-v0.100.apk", "browser_download_url": "https://example.com/v0.100.apk"}
                    ]
                  }
                ]
                """.trimIndent()
            )
        )
        val updater = client(applicationId = "dev.mike.couchtour", currentVersionName = "v0.99")

        updater.checkOnLaunch()

        val update = updater.availableUpdate.value
        assertNotNull(update)
        assertEquals("v0.100", update?.tagName)
        assertEquals("Stable notes", update?.releaseNotes)
    }

    @Test
    fun `beta channel includes prereleases but ignores drafts`() = runBlocking {
        server.enqueue(
            MockResponse().setResponseCode(200).setBody(
                """
                [
                  {
                    "tag_name": "v0.102",
                    "draft": true,
                    "prerelease": true,
                    "assets": [
                      {"name": "couch-tour-v0.102.apk", "browser_download_url": "https://example.com/v0.102.apk"}
                    ]
                  },
                  {
                    "tag_name": "v0.101",
                    "body": "Beta 101",
                    "draft": false,
                    "prerelease": true,
                    "assets": [
                      {"name": "couch-tour-v0.101.apk", "browser_download_url": "https://example.com/v0.101.apk"}
                    ]
                  }
                ]
                """.trimIndent()
            )
        )
        val updater = client(applicationId = "dev.mike.couchtour.beta", currentVersionName = "v0.99-beta")

        updater.checkOnLaunch()

        val update = updater.availableUpdate.value
        assertNotNull(update)
        assertEquals("v0.101", update?.tagName)
        assertEquals("Beta 101", update?.releaseNotes)
    }

    @Test
    fun `numeric version comparison handles v0_100 vs v0_99 and beta suffix`() = runBlocking {
        // v0.100 > v0.99 (would fail under lexicographical string comparison)
        assertTrue(AppUpdaterClient.isNewerVersion("v0.100", "v0.99"))
        assertTrue(AppUpdaterClient.isNewerVersion("v0.100", "0.99-beta"))
        assertTrue(AppUpdaterClient.isNewerVersion("v1.0.0", "v0.99"))
        // Beta build installed at v0.99-beta must not self-nag on v0.99
        assertTrue(!AppUpdaterClient.isNewerVersion("v0.99", "v0.99-beta"))
        assertTrue(!AppUpdaterClient.isNewerVersion("v0.98", "v0.99"))
        // Non-numeric tags (e.g. mac-v0.100) are ignored
        assertTrue(!AppUpdaterClient.isNewerVersion("mac-v0.100", "v0.99"))
    }

    @Test
    fun `asset selection picks apk and ignores mac zip`() = runBlocking {
        server.enqueue(
            MockResponse().setResponseCode(200).setBody(
                """
                [
                  {
                    "tag_name": "v0.100",
                    "body": "Mixed assets",
                    "prerelease": false,
                    "draft": false,
                    "assets": [
                      {"name": "CouchTour-v0.100.zip", "browser_download_url": "https://example.com/CouchTour-v0.100.zip"},
                      {"name": "couch-tour-v0.100.apk", "browser_download_url": "https://example.com/couch-tour-v0.100.apk"}
                    ]
                  }
                ]
                """.trimIndent()
            )
        )
        val updater = client(currentVersionName = "v0.99")

        updater.checkOnLaunch()

        val update = updater.availableUpdate.value
        assertNotNull(update)
        assertEquals("couch-tour-v0.100.apk", update?.apkName)
        assertEquals("https://example.com/couch-tour-v0.100.apk", update?.apkUrl)
    }

    @Test
    fun `release without apk asset is treated as not downloadable`() = runBlocking {
        server.enqueue(
            MockResponse().setResponseCode(200).setBody(
                """
                [
                  {
                    "tag_name": "v0.100",
                    "body": "Mac only",
                    "prerelease": false,
                    "draft": false,
                    "assets": [
                      {"name": "CouchTour-v0.100.zip", "browser_download_url": "https://example.com/CouchTour-v0.100.zip"}
                    ]
                  }
                ]
                """.trimIndent()
            )
        )
        val updater = client(currentVersionName = "v0.99")

        updater.checkManually()

        assertNull(updater.availableUpdate.value)
        assertEquals("Up to date", updater.manualStatus.value)
    }

    @Test
    fun `launch check is throttled to once per 24 hours`() = runBlocking {
        server.enqueue(MockResponse().setResponseCode(200).setBody("[]"))
        server.enqueue(MockResponse().setResponseCode(200).setBody("[]"))
        val updater = client()

        updater.checkOnLaunch()
        assertEquals(1, server.requestCount)

        // 23 hours later: throttled, no network request
        nowMs += 23L * 60L * 60L * 1000L
        updater.checkOnLaunch()
        assertEquals(1, server.requestCount)

        // 1 hour + 1 ms later (24h+ total): allowed
        nowMs += 60L * 60L * 1000L + 1L
        updater.checkOnLaunch()
        assertEquals(2, server.requestCount)
    }

    @Test
    fun `skip version suppresses launch check while manual check bypasses skip and throttle`() = runBlocking {
        val releaseJson = """
            [
              {
                "tag_name": "v0.100",
                "body": "Notes",
                "prerelease": false,
                "draft": false,
                "assets": [
                  {"name": "couch-tour-v0.100.apk", "browser_download_url": "https://example.com/couch-tour-v0.100.apk"}
                ]
              }
            ]
        """.trimIndent()
        server.enqueue(MockResponse().setResponseCode(200).setBody(releaseJson))
        server.enqueue(MockResponse().setResponseCode(200).setBody(releaseJson))
        server.enqueue(MockResponse().setResponseCode(200).setBody(releaseJson))

        val updater = client(currentVersionName = "v0.99")
        updater.checkOnLaunch()
        assertEquals("v0.100", updater.availableUpdate.value?.tagName)

        updater.skipVersion("v0.100")
        assertNull(updater.availableUpdate.value)

        // Advance >24h and run launch check: skipped tag is suppressed
        nowMs += 25L * 60L * 60L * 1000L
        updater.checkOnLaunch()
        assertEquals(2, server.requestCount)
        assertNull(updater.availableUpdate.value)

        // Immediately run manual check (within 24h): bypasses throttle AND skip
        updater.checkManually()
        assertEquals(3, server.requestCount)
        assertEquals("v0.100", updater.availableUpdate.value?.tagName)
        assertEquals("Update available: v0.100", updater.manualStatus.value)
    }

    @Test
    fun `rate limit and network errors fail silently on launch and surface message on manual check`() = runBlocking {
        server.enqueue(MockResponse().setResponseCode(403).setBody("""{"message":"API rate limit exceeded"}"""))
        val updater = client()

        updater.checkOnLaunch()
        assertNull(updater.availableUpdate.value)
        assertNull(updater.manualStatus.value)

        server.enqueue(MockResponse().setResponseCode(429).setBody("""{"message":"Too Many Requests"}"""))
        updater.checkManually()
        assertNotNull(updater.manualStatus.value)
        assertTrue(
            updater.manualStatus.value!!.contains("rate limit", ignoreCase = true)
        )

        server.enqueue(MockResponse().setResponseCode(200).setBody("not-json"))
        updater.checkManually()
        assertNotNull(updater.manualStatus.value)
        assertTrue(updater.manualStatus.value!!.isNotBlank())
    }

    @Test
    fun `downloadUpdate enqueues apk and clears availableUpdate`() = runBlocking {
        server.enqueue(
            MockResponse().setResponseCode(200).setBody(
                """
                [
                  {
                    "tag_name": "v0.100",
                    "body": "Notes",
                    "prerelease": false,
                    "draft": false,
                    "assets": [
                      {"name": "couch-tour-v0.100.apk", "browser_download_url": "https://example.com/couch-tour-v0.100.apk"}
                    ]
                  }
                ]
                """.trimIndent()
            )
        )
        val updater = client(currentVersionName = "v0.99")
        updater.checkOnLaunch()
        val update = updater.availableUpdate.value!!

        updater.downloadUpdate(update)

        assertNull(updater.availableUpdate.value)
        assertEquals(1, enqueuedDownloads.size)
        assertEquals(
            Triple("https://example.com/couch-tour-v0.100.apk", "couch-tour-v0.100.apk", "v0.100"),
            enqueuedDownloads.single()
        )
    }

    @Test
    fun `manifest does not declare REQUEST_INSTALL_PACKAGES`() {
        val manifest = listOf(
            File("src/main/AndroidManifest.xml"),
            File("app/src/main/AndroidManifest.xml")
        ).first { it.exists() }.readText()
        assertTrue(!manifest.contains("REQUEST_INSTALL_PACKAGES"))
    }
}
