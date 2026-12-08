package dev.mike.couchtour

import kotlinx.coroutines.runBlocking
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

class TagShowsTest {

    private lateinit var server: MockWebServer

    @Before
    fun setUp() {
        server = MockWebServer()
        server.start()
        PhishInApi.baseUrl = server.url("/api/v2")
        TagCatalog.resetCache()
    }

    @After
    fun tearDown() {
        TagCatalog.resetCache()
        PhishInApi.baseUrl = "https://phish.in/api/v2".toHttpUrl()
        server.shutdown()
    }

    @Test
    fun `slug resolution matches case-insensitively and returns null for unknown or synthetic`() = runBlocking {
        server.enqueue(
            MockResponse().setBody(
                """
                {
                  "tags": [
                    {"slug": "sbd", "name": "SBD", "description": "Soundboard", "priority": 10, "shows_count": 50, "tracks_count": 0, "group": "Recording"},
                    {"slug": "jamcharts", "name": "Jamcharts", "description": "Notable jams", "priority": 5, "shows_count": 0, "tracks_count": 400, "group": "Performance"}
                  ],
                  "total_entries": 2,
                  "total_pages": 1,
                  "current_page": 1
                }
                """.trimIndent()
            )
        )

        TagCatalog.ensureLoaded()

        assertEquals("sbd", TagCatalog.resolveTagSlug("SBD"))
        assertEquals("sbd", TagCatalog.resolveTagSlug("sbd"))
        assertEquals("jamcharts", TagCatalog.resolveTagSlug("JAMCHARTS"))
        assertNull(TagCatalog.resolveTagSlug("UnknownTag"))
        assertNull(TagCatalog.resolveTagSlug("Matrix"))
    }

    @Test
    fun `shows loader sends tag_slug and sort=date desc and requests page 2`() = runBlocking {
        server.enqueue(
            MockResponse().setBody(
                """
                {
                  "shows": [
                    {"date": "2024-08-18", "venue_name": "Mondegreen", "audio_status": "complete"}
                  ],
                  "total_entries": 2,
                  "total_pages": 2,
                  "current_page": 1
                }
                """.trimIndent()
            )
        )
        server.enqueue(
            MockResponse().setBody(
                """
                {
                  "shows": [
                    {"date": "1997-11-22", "venue_name": "Hampton Coliseum", "audio_status": "complete"}
                  ],
                  "total_entries": 2,
                  "total_pages": 2,
                  "current_page": 2
                }
                """.trimIndent()
            )
        )

        val page1 = loadTagShows("sbd", page = 1)
        assertTrue(page1.hasMore)
        assertEquals(listOf("2024-08-18"), page1.items.map { it.date })

        val req1 = server.takeRequest()
        assertEquals("sbd", req1.requestUrl?.queryParameter("tag_slug"))
        assertEquals("date:desc", req1.requestUrl?.queryParameter("sort"))
        assertEquals("1", req1.requestUrl?.queryParameter("page"))

        val page2 = loadTagShows("sbd", page = 2)
        assertFalse(page2.hasMore)
        assertEquals(listOf("1997-11-22"), page2.items.map { it.date })

        val req2 = server.takeRequest()
        assertEquals("2", req2.requestUrl?.queryParameter("page"))
    }

    @Test
    fun `tracks loader maps show_date and venue_name and requests page 2`() = runBlocking {
        server.enqueue(
            MockResponse().setBody(
                """
                {
                  "tracks": [
                    {"id": 1, "title": "Tweezer", "duration": 900000, "audio_status": "complete", "mp3_url": "https://example.invalid/1.mp3", "show_date": "1997-11-22", "venue_name": "Hampton Coliseum"}
                  ],
                  "total_entries": 2,
                  "total_pages": 2,
                  "current_page": 1
                }
                """.trimIndent()
            )
        )
        server.enqueue(
            MockResponse().setBody(
                """
                {
                  "tracks": [
                    {"id": 2, "title": "Ghost", "duration": 800000, "audio_status": "complete", "mp3_url": "https://example.invalid/2.mp3", "show_date": "1997-11-17", "venue_name": "McNichols Arena"}
                  ],
                  "total_entries": 2,
                  "total_pages": 2,
                  "current_page": 2
                }
                """.trimIndent()
            )
        )

        val page1 = loadTagTracks("jamcharts", page = 1)
        assertTrue(page1.hasMore)
        assertEquals("1997-11-22", page1.items.first().showDate)
        assertEquals("Hampton Coliseum", page1.items.first().venueName)

        val req1 = server.takeRequest()
        assertEquals("jamcharts", req1.requestUrl?.queryParameter("tag_slug"))
        assertEquals("date:desc", req1.requestUrl?.queryParameter("sort"))
        assertEquals("1", req1.requestUrl?.queryParameter("page"))

        val page2 = loadTagTracks("jamcharts", page = 2)
        assertFalse(page2.hasMore)
        assertEquals("1997-11-17", page2.items.first().showDate)

        val req2 = server.takeRequest()
        assertEquals("2", req2.requestUrl?.queryParameter("page"))
    }
}
