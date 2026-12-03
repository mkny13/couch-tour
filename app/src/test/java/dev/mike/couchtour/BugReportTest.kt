package dev.mike.couchtour

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** In-app bug report (#902): request building and the POST to the sync Worker's /feedback. */
class BugReportTest {

    private lateinit var server: MockWebServer

    @Before
    fun setUp() {
        server = MockWebServer()
        server.start()
        SyncApi.baseUrl = server.url("/")
    }

    @After
    fun tearDown() {
        server.shutdown()
        SyncApi.baseUrl = "https://couch-tour-sync.mkastellec.workers.dev".toHttpUrl()
    }

    private fun report(title: String = "Search broken", description: String = "Nothing shows") = BugReport(
        title = title,
        description = description,
        appVersion = "0.91",
        device = "Google Pixel 8",
        osVersion = "14 (API 34)",
        screen = "library",
        diagnosticsSummary = "last sync result: ok",
        diagnosticsTail = "line1\nline2",
    )

    @Test
    fun `request json carries every field the Worker expects and no labels or repo`() {
        val obj = Json.parseToJsonElement(report().toRequestJson()).jsonObject
        assertEquals("Search broken", obj["title"]!!.jsonPrimitive.content)
        assertEquals("Nothing shows", obj["description"]!!.jsonPrimitive.content)
        assertEquals("Android", obj["platform"]!!.jsonPrimitive.content)
        assertEquals("0.91", obj["appVersion"]!!.jsonPrimitive.content)
        assertEquals("Google Pixel 8", obj["device"]!!.jsonPrimitive.content)
        assertEquals("14 (API 34)", obj["osVersion"]!!.jsonPrimitive.content)
        assertEquals("library", obj["screen"]!!.jsonPrimitive.content)
        assertEquals("last sync result: ok", obj["diagnosticsSummary"]!!.jsonPrimitive.content)
        assertEquals("line1\nline2", obj["diagnosticsTail"]!!.jsonPrimitive.content)
        assertFalse(obj.containsKey("labels"))
        assertFalse(obj.containsKey("repo"))
    }

    @Test
    fun `diagnostics tail is capped to the Worker limit keeping the newest lines`() {
        val big = (1..5000).joinToString("\n") { "line_$it " + "x".repeat(20) }
        val obj = Json.parseToJsonElement(report().copy(diagnosticsTail = big).toRequestJson()).jsonObject
        val tail = obj["diagnosticsTail"]!!.jsonPrimitive.content
        assertTrue(tail.length <= BUG_REPORT_MAX_TAIL_CHARS)
        assertTrue(tail.contains("line_5000"))
        assertFalse(tail.contains("line_1 "))
    }

    @Test
    fun `clipboard text holds title description and diagnostics so nothing is lost`() {
        val text = report().toClipboardText()
        assertTrue(text.contains("Search broken"))
        assertTrue(text.contains("Nothing shows"))
        assertTrue(text.contains("line1\nline2"))
        assertTrue(text.contains("0.91"))
    }

    @Test
    fun `submit posts to feedback and returns the issue number and url`() = runBlocking {
        server.enqueue(MockResponse().setBody("""{"number":42,"url":"https://github.com/mkny13/couch-tour/issues/42"}"""))
        val result = SyncApi.submitFeedback(report().toRequestJson(), token = "tok123")
        assertEquals(42, result.number)
        assertEquals("https://github.com/mkny13/couch-tour/issues/42", result.url)
        val recorded = server.takeRequest()
        assertEquals("POST", recorded.method)
        assertEquals("/feedback", recorded.path)
        assertEquals("Bearer tok123", recorded.getHeader("Authorization"))
    }

    @Test
    fun `submit works without a sync token and sends no Authorization header`() = runBlocking {
        server.enqueue(MockResponse().setBody("""{"number":1,"url":"https://github.com/x/y/issues/1"}"""))
        SyncApi.submitFeedback(report().toRequestJson(), token = null)
        assertNull(server.takeRequest().getHeader("Authorization"))
    }

    @Test
    fun `rate limit and server errors surface as SyncException with the code`() = runBlocking {
        server.enqueue(MockResponse().setResponseCode(429).setBody("""{"error":"too many reports; try again in a minute"}"""))
        try {
            SyncApi.submitFeedback(report().toRequestJson(), token = null)
            org.junit.Assert.fail("expected SyncException")
        } catch (e: SyncException) {
            assertEquals(429, e.code)
        }
    }
}

class BugReportFallbackTest {
    private lateinit var server: MockWebServer

    @Before fun setUp() { server = MockWebServer(); server.start(); SyncApi.baseUrl = server.url("/") }
    @After fun tearDown() { server.shutdown(); SyncApi.baseUrl = "https://couch-tour-sync.mkastellec.workers.dev".toHttpUrl() }

    private val report = BugReport("T", "D", "0.91", "Pixel", "14", "home", "", "log")

    @Test
    fun `failure copies the report to the clipboard and says so`() = runBlocking {
        server.enqueue(MockResponse().setResponseCode(502).setBody("""{"error":"could not file the report"}"""))
        var copied: String? = null
        val outcome = submitBugReport(report, token = null) { copied = it }
        assertTrue(outcome is BugReportOutcome.CopiedInstead)
        assertTrue(copied!!.contains("D") && copied!!.contains("log"))
    }

    @Test
    fun `success leaves the clipboard alone and returns the link`() = runBlocking {
        server.enqueue(MockResponse().setBody("""{"number":7,"url":"https://github.com/mkny13/couch-tour/issues/7"}"""))
        var copied: String? = null
        val outcome = submitBugReport(report, token = null) { copied = it }
        assertEquals(7, (outcome as BugReportOutcome.Filed).result.number)
        assertNull(copied)
    }
}
