package dev.mike.couchtour

import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class VenueShowsTest {

    private val gd = ArtistRef(Backend.RELISTEN, "grateful-dead", "Grateful Dead")
    private val jg = ArtistRef(Backend.RELISTEN, "jerry-garcia-band", "Jerry Garcia Band")

    private val venuesJson = """[
        {"uuid":"v1","name":"The Fillmore","location":"San Francisco, CA"},
        {"uuid":"v2","name":"Other Room","location":"Boston, MA"}]"""

    private fun servers(
        phish: Map<String, String> = emptyMap(),
        relisten: Map<String, String> = emptyMap(),
    ) = CatalogServers(phish, relisten).also { it.start(); current = it }

    private var current: CatalogServers? = null

    @Before fun noop() {}
    @After fun tearDown() { current?.shutdown() }

    @Test
    fun `normalization strips punctuation, leading the and extra whitespace`() {
        assertEquals("fillmore", normalizeVenueName("The  Fillmore!"))
        assertEquals("st louis arena", normalizeVenueName("  St. Louis   Arena "))
        assertEquals("bill graham civic", normalizeVenueName("Bill Graham & Civic"))
        assertEquals("theater", normalizeVenueName("Theater"))
    }

    @Test
    fun `location only breaks ties between equal normalized names`() {
        data class V(val n: String, val l: String)
        val vs = listOf(V("The Fillmore", "San Francisco, CA"), V("Fillmore", "Denver, CO"))
        assertEquals(listOf(vs[1]), pickVenueMatches(vs, "fillmore", "Denver CO", { it.n }, { it.l }))
        assertEquals(vs, pickVenueMatches(vs, "fillmore", "Nowhere", { it.n }, { it.l }))
        assertEquals(vs, pickVenueMatches(vs, "fillmore", null, { it.n }, { it.l }))
    }

    @Test
    fun `sole same-named venue with mismatching location returns empty`() {
        data class V(val n: String, val l: String)
        val vs = listOf(V("The Fillmore", "Charlotte, NC"))
        val result = pickVenueMatches(vs, "The Fillmore", "San Francisco, CA", { it.n }, { it.l })
        assertTrue(result.isEmpty())
    }

    @Test
    fun `location matches with or without a country suffix`() {
        data class V(val n: String, val l: String?)
        val vs = listOf(
            V("Fillmore West", "San Francisco, CA"),
            V("Fillmore West", "San Francisco, CA, USA"),
            V("Fillmore West", "Denver, CO"),
            V("Fillmore West", null),
            V("Fillmore West", ""),
        )
        val expected = vs.take(2)
        assertEquals(expected, pickVenueMatches(vs, "Fillmore West", "San Francisco, CA", { it.n }, { it.l }))
        assertEquals(expected, pickVenueMatches(vs, "Fillmore West", "San Francisco, CA, USA", { it.n }, { it.l }))
    }

    @Test
    fun `merges artists newest first and reports a partial failure`() = runBlocking {
        servers(
            relisten = mapOf(
                "/v2/artists/grateful-dead/venues" to venuesJson,
                "/v3/artists/grateful-dead/venues/v1" to
                    """{"name":"The Fillmore","shows":[{"display_date":"1969-02-27","venue":{"name":"The Fillmore","location":"San Francisco, CA"}},{"display_date":"1971-04-26"}]}""",
                // jerry-garcia-band: no fixture -> 404 -> failure
            ),
            phish = mapOf(
                "/venues" to """{"venues":[{"slug":"fillmore","name":"Fillmore","location":"San Francisco, CA"}]}""",
                "/shows" to """{"shows":[{"date":"1970-01-01","venue_name":"Fillmore"}]}""",
            ),
        )
        val r = loadVenueShows("The Fillmore", "San Francisco, CA", listOf(gd, jg, PHISH))
        assertEquals(listOf("1971-04-26", "1970-01-01", "1969-02-27"), r.shows.map { it.date })
        assertEquals(listOf("Grateful Dead", "Phish", "Grateful Dead"), r.shows.map { it.artist.name })
        assertEquals(listOf(jg), r.failedArtists)
    }

    @Test
    fun `no favorites searches just the tapped artist`() = runBlocking {
        val artists = venueArtists(emptySet(), listOf(gd), gd)
        assertEquals(listOf(gd), artists)
        // a favorite equal to the tapped artist isn't duplicated, and Relisten's phish copy is dropped
        val withFav = venueArtists(setOf(gd.key, "relisten:phish", PHISH.key), listOf(gd), gd)
        assertEquals(listOf(gd.key, PHISH.key), withFav.map { it.key })
        servers(relisten = mapOf(
            "/v2/artists/grateful-dead/venues" to venuesJson,
            "/v3/artists/grateful-dead/venues/v1" to """{"name":"x","shows":[{"display_date":"1969-02-27"}]}""",
        ))
        val r = loadVenueShows("Fillmore", null, artists)
        assertEquals(1, r.shows.size)
        assertTrue(r.failedArtists.isEmpty())
    }

    @Test
    fun `phish in venue matches through other_names`() = runBlocking {
        val srv = servers(
            phish = mapOf(
                "/venues" to """{"venues":[{"slug":"boardwalk-hall","name":"Boardwalk Hall","other_names":["Jim Whelan Boardwalk Hall"],"location":"Atlantic City, NJ"}]}""",
                "/shows" to """{"shows":[{"date":"2026-10-02","venue_name":"Jim Whelan Boardwalk Hall"}]}""",
            ),
        )
        val r = loadVenueShows("Jim Whelan Boardwalk Hall", "Atlantic City, NJ", listOf(PHISH))
        assertEquals(listOf("2026-10-02"), r.shows.map { it.date })
        assertTrue(r.failedArtists.isEmpty())
        assertEquals("/api/v2/venues", srv.takePhishInRequest().requestUrl?.encodedPath)
        assertEquals("boardwalk-hall", srv.takePhishInRequest().requestUrl?.queryParameter("venue_slug"))
    }

    @Test
    fun `phish in venue location tie between main name and other_names`() = runBlocking {
        val srv = servers(
            phish = mapOf(
                "/venues" to """{"venues":[{"slug":"great-western-forum","name":"Great Western Forum","other_names":["The Forum"],"location":"Inglewood, CA"},{"slug":"the-forum","name":"The Forum","other_names":[],"location":"Nüremberg, Germany"}]}""",
                "/shows" to """{"shows":[{"date":"2014-10-25","venue_name":"The Forum"}]}""",
            ),
        )
        val r = loadVenueShows("The Forum", "Inglewood, CA", listOf(PHISH))
        assertEquals(listOf("2014-10-25"), r.shows.map { it.date })
        assertTrue(r.failedArtists.isEmpty())
        assertEquals("/api/v2/venues", srv.takePhishInRequest().requestUrl?.encodedPath)
        assertEquals("great-western-forum", srv.takePhishInRequest().requestUrl?.queryParameter("venue_slug"))
    }
}
