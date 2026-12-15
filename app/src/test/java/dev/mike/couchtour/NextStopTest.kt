package dev.mike.couchtour

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Home screen's "Next Couch Tour stop" row (#22). Pure functions and a fake [MusicSource],
 * the same split [DiscoverTest] uses — no network call needed to check tour derivation, the
 * unplayed filter, or the request-bounding logic.
 */
class NextStopTest {

    // ------------------------------------------------------------------ recentPeriods

    @Test
    fun `recentPeriods takes the latest two by label, most recent first`() {
        val periods = listOf(
            PeriodRef("uuid-2018", "2018"),
            PeriodRef("uuid-2020", "2020"),
            PeriodRef("uuid-2019", "2019"),
        )
        assertEquals(listOf(PeriodRef("uuid-2020", "2020"), PeriodRef("uuid-2019", "2019")), recentPeriods(periods))
    }

    @Test
    fun `recentPeriods drops a non-year label`() {
        val periods = listOf(PeriodRef(POPULAR_PERIOD_ID, POPULAR_PERIOD_LABEL), PeriodRef("2020", "2020"))
        assertEquals(listOf(PeriodRef("2020", "2020")), recentPeriods(periods))
    }

    @Test
    fun `recentPeriods returns fewer than count when there aren't enough`() {
        assertEquals(listOf(PeriodRef("2020", "2020")), recentPeriods(listOf(PeriodRef("2020", "2020"))))
    }

    // ------------------------------------------------------------------ currentTourShows

    @Test
    fun `currentTourShows picks the most recent show's tour`() {
        val shows = listOf(
            ShowSummary(artist = PHISH, date = "2025-07-01", tourName = "Summer Tour"),
            ShowSummary(artist = PHISH, date = "2025-07-05", tourName = "Summer Tour"),
            ShowSummary(artist = PHISH, date = "2025-03-01", tourName = "Spring Tour"),
        )
        assertEquals(
            listOf(
                ShowSummary(artist = PHISH, date = "2025-07-01", tourName = "Summer Tour"),
                ShowSummary(artist = PHISH, date = "2025-07-05", tourName = "Summer Tour"),
            ),
            currentTourShows(shows),
        )
    }

    @Test
    fun `currentTourShows includes a New Year run's December half`() {
        val shows = listOf(
            ShowSummary(artist = PHISH, date = "2024-12-30", tourName = "NYE Run"),
            ShowSummary(artist = PHISH, date = "2024-12-31", tourName = "NYE Run"),
            ShowSummary(artist = PHISH, date = "2025-01-01", tourName = "NYE Run"),
        )
        assertEquals(shows, currentTourShows(shows))
    }

    @Test
    fun `currentTourShows is empty when the latest show has no tour name`() {
        val shows = listOf(ShowSummary(artist = PHISH, date = "2025-07-01", tourName = null))
        assertTrue(currentTourShows(shows).isEmpty())
    }

    @Test
    fun `currentTourShows treats both backends' Not Part of a Tour sentinel as no tour`() {
        // Confirmed live against both APIs: neither leaves tourName blank for a standalone
        // show, they both send this literal string. Without filtering it out, an inactive
        // artist's whole untoured archive reads as one fake "tour" spanning years.
        val shows = listOf(
            ShowSummary(artist = PHISH, date = "2025-07-01", tourName = "Not Part of a Tour"),
            ShowSummary(artist = PHISH, date = "1994-02-25", tourName = "Not Part of a Tour"),
        )
        assertTrue(currentTourShows(shows).isEmpty())
    }

    @Test
    fun `currentTourShows is empty for no shows`() {
        assertTrue(currentTourShows(emptyList()).isEmpty())
    }

    // ------------------------------------------------------------------ showId / playedShowIds

    @Test
    fun `showId round-trips a phish_in show through its queue key`() {
        val show = ShowSummary(artist = PHISH, date = "1997-11-17")
        assertEquals(showQueueKey("1997-11-17"), showId(show))
    }

    @Test
    fun `playedShowIds matches a phish_in finished key`() {
        val played = playedShowIds(listOf(showQueueKey("1997-11-17")))
        assertEquals(setOf(showQueueKey("1997-11-17")), played)
    }

    @Test
    fun `playedShowIds matches any tape of a Relisten show, not just the one played`() {
        val goose = ArtistRef(Backend.RELISTEN, "goose", "Goose")
        val show = ShowSummary(artist = goose, date = "2023-05-06")
        // Played against tape "abc"; the identity that matters drops the tape id entirely.
        val played = playedShowIds(listOf(recordingQueueKey("goose", "2023-05-06", "abc")))
        assertEquals(setOf(showId(show)), played)
    }

    @Test
    fun `playedShowIds ignores playlist and local-playlist keys`() {
        val played = playedShowIds(listOf(playlistQueueKey("some-slug"), localPlaylistQueueKey("42")))
        assertTrue(played.isEmpty())
    }

    @Test
    fun `playedShowIds ignores youtube and ytlist keys`() {
        val played = playedShowIds(listOf("youtube:dQw4w9WgXcQ", ytlistQueueKey("PLabc123")))
        assertTrue(played.isEmpty())
    }

    @Test
    fun `playedShowIds ignores a malformed key`() {
        assertTrue(playedShowIds(listOf("not-a-real-key")).isEmpty())
    }

    // ------------------------------------------------------------------ oldestUnplayed

    @Test
    fun `oldestUnplayed picks the single oldest candidate across artists`() {
        val goose = ArtistRef(Backend.RELISTEN, "goose", "Goose")
        val candidates = listOf(
            ShowSummary(artist = PHISH, date = "2025-07-05"),
            ShowSummary(artist = goose, date = "2025-06-01"),
            ShowSummary(artist = PHISH, date = "2025-08-01"),
        )
        assertEquals(ShowSummary(artist = goose, date = "2025-06-01"), oldestUnplayed(candidates, played = emptySet()))
    }

    @Test
    fun `oldestUnplayed skips shows with a finished progress row`() {
        val candidates = listOf(
            ShowSummary(artist = PHISH, date = "2025-06-01"),
            ShowSummary(artist = PHISH, date = "2025-07-05"),
        )
        val played = setOf(showId(candidates[0]))
        assertEquals(candidates[1], oldestUnplayed(candidates, played))
    }

    @Test
    fun `oldestUnplayed breaks a same-date tie by artist key`() {
        val a = ArtistRef(Backend.RELISTEN, "a-artist", "A")
        val z = ArtistRef(Backend.RELISTEN, "z-artist", "Z")
        val candidates = listOf(ShowSummary(artist = z, date = "2025-06-01"), ShowSummary(artist = a, date = "2025-06-01"))
        assertEquals(ShowSummary(artist = a, date = "2025-06-01"), oldestUnplayed(candidates, played = emptySet()))
    }

    @Test
    fun `oldestUnplayed is null when everything is played`() {
        val show = ShowSummary(artist = PHISH, date = "2025-06-01")
        assertNull(oldestUnplayed(listOf(show), played = setOf(showId(show))))
    }

    @Test
    fun `oldestUnplayed is null for no candidates`() {
        assertNull(oldestUnplayed(emptyList(), played = emptySet()))
    }

    // ------------------------------------------------------------------ focusedCandidates

    @Test
    fun `focusedCandidates returns the input list unchanged when focus is null`() {
        val shows = listOf(
            ShowSummary(artist = PHISH, date = "2025-06-01"),
            ShowSummary(artist = ArtistRef(Backend.RELISTEN, "moe", "moe."), date = "2025-06-02")
        )
        val result = focusedCandidates(shows, focusedArtistKey = null)
        assertEquals(shows, result)
    }

    @Test
    fun `focusedCandidates returns only the focused artist's shows`() {
        val moe = ArtistRef(Backend.RELISTEN, "moe", "moe.")
        val shows = listOf(
            ShowSummary(artist = PHISH, date = "2025-06-01"),
            ShowSummary(artist = moe, date = "2025-06-02"),
            ShowSummary(artist = PHISH, date = "2025-07-01")
        )
        val result = focusedCandidates(shows, focusedArtistKey = moe.key)
        assertEquals(listOf(ShowSummary(artist = moe, date = "2025-06-02")), result)
    }

    @Test
    fun `focusedCandidates returns an empty list when focus matches no candidate`() {
        val shows = listOf(ShowSummary(artist = PHISH, date = "2025-06-01"))
        val result = focusedCandidates(shows, focusedArtistKey = "relisten:moe")
        assertTrue(result.isEmpty())
    }

    @Test
    fun `focusedCandidates joins on artist key, never falling back to id`() {
        // Phish id is "phish", key is "phishin:phish"
        val shows = listOf(ShowSummary(artist = PHISH, date = "2025-06-01"))
        // Supplying the id ("phish") instead of the key must match nothing.
        val result = focusedCandidates(shows, focusedArtistKey = "phish")
        assertTrue(result.isEmpty())
    }

    @Test
    fun `end-to-end focus filter fixes the reported bug`() {
        val moe = ArtistRef(Backend.RELISTEN, "moe", "moe.")
        val shows = listOf(
            ShowSummary(artist = PHISH, date = "2025-06-01"), // Older unplayed show
            ShowSummary(artist = moe, date = "2025-06-02")
        )
        
        // Without focus, Phish's older show wins
        val unfocused = oldestUnplayed(focusedCandidates(shows, focusedArtistKey = null), played = emptySet())
        assertEquals(shows[0], unfocused)
        
        // With focus on moe., moe.'s show wins even though Phish has an older unplayed one
        val focused = oldestUnplayed(focusedCandidates(shows, focusedArtistKey = moe.key), played = emptySet())
        assertEquals(shows[1], focused)
    }

    // ------------------------------------------------------------------ currentTours

    private class FakeSource(
        private val backendId: Backend,
        private val periodsByArtist: Map<String, List<PeriodRef>>,
        private val showsByPeriod: Map<String, List<ShowSummary>>,
        private val failing: Set<String> = emptySet(),
    ) : MusicSource {
        override val backend = backendId
        override suspend fun artists() = emptyList<ArtistRef>()
        override suspend fun periods(artist: ArtistRef): List<PeriodRef> {
            if (artist.id in failing) error("boom")
            return periodsByArtist.getValue(artist.id)
        }
        override suspend fun shows(artist: ArtistRef, period: PeriodRef) = showsByPeriod.getValue(period.id)
        override suspend fun show(artist: ArtistRef, date: String, recordingId: String?) =
            error("not used by currentTours")
        override suspend fun search(term: String) = SearchHits()
    }

    @Test
    fun `currentTours finds a phish_in artist's current tour across its latest two periods`() = runBlocking {
        val source = FakeSource(
            Backend.PHISHIN,
            periodsByArtist = mapOf(
                "phish" to listOf(PeriodRef("2024", "2024"), PeriodRef("2025", "2025"), PeriodRef("2023", "2023")),
            ),
            showsByPeriod = mapOf(
                "2025" to listOf(ShowSummary(artist = PHISH, date = "2025-07-05", tourName = "Summer Tour")),
                "2024" to listOf(ShowSummary(artist = PHISH, date = "2024-12-31", tourName = "NYE Run")),
            ),
        )
        val result = currentTours(listOf(PHISH)) { source }
        assertEquals(listOf(ShowSummary(artist = PHISH, date = "2025-07-05", tourName = "Summer Tour")), result)
    }

    @Test
    fun `currentTours caps at three artists per backend`() = runBlocking {
        val artists = (1..5).map { ArtistRef(Backend.RELISTEN, "artist-$it", "Artist $it") }
        var periodsRequested = 0
        val source = object : MusicSource {
            override val backend = Backend.RELISTEN
            override suspend fun artists() = emptyList<ArtistRef>()
            override suspend fun periods(artist: ArtistRef): List<PeriodRef> {
                periodsRequested++
                return emptyList()
            }
            override suspend fun shows(artist: ArtistRef, period: PeriodRef) = emptyList<ShowSummary>()
            override suspend fun show(artist: ArtistRef, date: String, recordingId: String?) = error("unused")
            override suspend fun search(term: String) = SearchHits()
        }
        currentTours(artists) { source }
        assertEquals(MAX_TOUR_ARTISTS, periodsRequested)
    }

    @Test
    fun `currentTours ignores a favorited artist whose fetch fails`() = runBlocking {
        val ok = ArtistRef(Backend.RELISTEN, "ok", "Ok Artist")
        val bad = ArtistRef(Backend.RELISTEN, "bad", "Bad Artist")
        val period = PeriodRef("uuid-2025", "2025")
        val source = FakeSource(
            Backend.RELISTEN,
            periodsByArtist = mapOf("ok" to listOf(period)),
            showsByPeriod = mapOf(
                "uuid-2025" to listOf(ShowSummary(artist = ok, date = "2025-07-05", tourName = "Fall Tour")),
            ),
            failing = setOf("bad"),
        )
        val result = currentTours(listOf(ok, bad)) { source }
        assertEquals(listOf(ShowSummary(artist = ok, date = "2025-07-05", tourName = "Fall Tour")), result)
    }

    @Test
    fun `NextStop load does not cache a partial result and retries the failed artist`() = runBlocking {
        val ok = ArtistRef(Backend.RELISTEN, "ok", "Ok Artist")
        val flaky = ArtistRef(Backend.RELISTEN, "flaky", "Flaky Artist")
        val period = PeriodRef("uuid-2025", "2025")
        val okShow = ShowSummary(artist = ok, date = "2025-07-05", tourName = "Fall Tour")
        val flakyShow = ShowSummary(artist = flaky, date = "2025-07-01", tourName = "Fall Tour")
        var flakyFails = true
        val source = object : MusicSource {
            override val backend = Backend.RELISTEN
            override suspend fun artists() = emptyList<ArtistRef>()
            override suspend fun periods(artist: ArtistRef): List<PeriodRef> {
                if (artist.id == "flaky" && flakyFails) error("boom")
                return listOf(period)
            }
            override suspend fun shows(artist: ArtistRef, period: PeriodRef) =
                listOf(if (artist.id == "ok") okShow else flakyShow)
            override suspend fun show(artist: ArtistRef, date: String, recordingId: String?) = error("unused")
            override suspend fun search(term: String) = SearchHits()
        }
        NextStop.cached = null
        val first = NextStop.load(listOf(ok, flaky), today = "2026-11-17") { source }
        assertEquals(listOf(okShow), first)
        assertEquals(null, NextStop.cached)

        flakyFails = false
        val second = NextStop.load(listOf(ok, flaky), today = "2026-11-17") { source }
        assertEquals(setOf(okShow, flakyShow), second.toSet())
        assertEquals(2, second.size)
        assertTrue(NextStop.cached != null)
        NextStop.cached = null
    }

    @Test
    fun `currentTours returns empty for no favorites`() = runBlocking {
        val result = currentTours(emptyList()) { error("not used") }
        assertEquals(emptyList<ShowSummary>(), result)
    }

    // ------------------------------------------------------------------ NextStop cache

    @Test
    fun `NextStop cache key changes with the date and the favorite set`() {
        val a = ArtistRef(Backend.RELISTEN, "a", "A")
        val b = ArtistRef(Backend.RELISTEN, "b", "B")
        val key1 = NextStop.cacheKey(listOf(a), "2026-11-17")
        val key2 = NextStop.cacheKey(listOf(a), "2026-11-18")
        val key3 = NextStop.cacheKey(listOf(a, b), "2026-11-17")
        assertTrue(key1 != key2)
        assertTrue(key1 != key3)
        // Order-independent: the same favorite set produces the same key regardless of order.
        assertEquals(NextStop.cacheKey(listOf(a, b), "2026-11-17"), NextStop.cacheKey(listOf(b, a), "2026-11-17"))
    }

    @Test
    fun `NextStop load returns empty without hitting the network for no favorites`() = runBlocking {
        NextStop.cached = null
        val result = NextStop.load(emptyList(), today = "2026-11-17")
        assertEquals(emptyList<ShowSummary>(), result)
        NextStop.cached = null
    }

    // ------------------------------------------------------------------ post-show tour stop (#85)

    @Test
    fun `resolveNextConsecutiveShow picks the next chronological show in the same tour`() {
        val candidateShows = listOf(
            ShowSummary(artist = PHISH, date = "1997-11-16", tourName = "1997 Fall Tour"),
            ShowSummary(artist = PHISH, date = "1997-11-17", tourName = "1997 Fall Tour"),
            ShowSummary(artist = PHISH, date = "1997-11-19", tourName = "1997 Fall Tour"),
            ShowSummary(artist = PHISH, date = "1997-11-21", tourName = "1997 Fall Tour"),
            ShowSummary(artist = PHISH, date = "1997-12-30", tourName = "1997 NYE Run"),
        )

        val next = resolveNextConsecutiveShow("1997-11-17", "1997 Fall Tour", candidateShows)
        assertEquals("1997-11-19", next?.date)
        assertEquals("1997 Fall Tour", next?.tourName)
    }

    @Test
    fun `resolveNextConsecutiveShow falls back to next chronological show if tour has ended or null`() {
        val candidateShows = listOf(
            ShowSummary(artist = PHISH, date = "1997-11-17", tourName = "1997 Fall Tour"),
            ShowSummary(artist = PHISH, date = "1997-12-30", tourName = "1997 NYE Run"),
            ShowSummary(artist = PHISH, date = "1997-12-31", tourName = "1997 NYE Run"),
        )

        val next = resolveNextConsecutiveShow("1997-11-17", "1997 Fall Tour", candidateShows)
        assertEquals("1997-12-30", next?.date)
    }

    @Test
    fun `resolveNextConsecutiveShow returns null when there are no future shows`() {
        val candidateShows = listOf(
            ShowSummary(artist = PHISH, date = "1997-11-17", tourName = "1997 Fall Tour"),
        )

        val next = resolveNextConsecutiveShow("1997-11-17", "1997 Fall Tour", candidateShows)
        assertNull(next)
    }

    @Test
    fun `findNextTourStop resolves the next show via music source`() = runBlocking {
        val source = FakeSource(
            Backend.PHISHIN,
            periodsByArtist = mapOf(
                "phish" to listOf(PeriodRef("1997", "1997")),
            ),
            showsByPeriod = mapOf(
                "1997" to listOf(
                    ShowSummary(artist = PHISH, date = "1997-11-17", tourName = "1997 Fall Tour"),
                    ShowSummary(artist = PHISH, date = "1997-11-19", tourName = "1997 Fall Tour"),
                )
            ),
        )

        val next = findNextTourStop(PHISH, "1997-11-17", "1997 Fall Tour") { source }
        assertEquals("1997-11-19", next?.date)
    }

    // ------------------------------------------------------------------ findNextShow (#906)

    @Test
    fun `findNextShow picks the chronologically next show with a recording, ignoring tour`() = runBlocking {
        val source = FakeSource(
            Backend.PHISHIN,
            periodsByArtist = mapOf("phish" to listOf(PeriodRef("1997", "1997"))),
            showsByPeriod = mapOf(
                "1997" to listOf(
                    ShowSummary(artist = PHISH, date = "1997-11-17", tourName = "Fall"),
                    ShowSummary(artist = PHISH, date = "1997-11-18", tourName = "Fall", recordingCount = 0),
                    ShowSummary(artist = PHISH, date = "1997-11-30", tourName = "Other"),
                    ShowSummary(artist = PHISH, date = "1997-11-21", tourName = "Other"),
                )
            ),
        )
        assertEquals("1997-11-21", findNextShow(PHISH, "1997-11-17") { source }?.date)
    }

    @Test
    fun `findNextShow crosses into later periods for a non-favorite Relisten artist`() = runBlocking {
        val dead = ArtistRef(Backend.RELISTEN, "grateful-dead", "Grateful Dead")
        val source = FakeSource(
            Backend.RELISTEN,
            periodsByArtist = mapOf(
                "grateful-dead" to listOf(PeriodRef("u1979", "1979"), PeriodRef("u1977", "1977"), PeriodRef("u1978", "1978")),
            ),
            showsByPeriod = mapOf(
                "u1977" to listOf(ShowSummary(artist = dead, date = "1977-12-31")),
                "u1978" to listOf(ShowSummary(artist = dead, date = "1978-01-05", recordingCount = 0)),
                "u1979" to listOf(ShowSummary(artist = dead, date = "1979-02-03")),
            ),
        )
        assertEquals("1979-02-03", findNextShow(dead, "1977-12-31") { source }?.date)
    }

    @Test
    fun `findNextShow returns null at the end of the catalog`() = runBlocking {
        val source = FakeSource(
            Backend.PHISHIN,
            periodsByArtist = mapOf("phish" to listOf(PeriodRef("1997", "1997"))),
            showsByPeriod = mapOf("1997" to listOf(ShowSummary(artist = PHISH, date = "1997-12-31"))),
        )
        assertNull(findNextShow(PHISH, "1997-12-31") { source })
    }

    @Test
    fun `post show prompt text names the date and venue`() {
        val show = ShowSummary(artist = PHISH, date = "1997-11-21", venue = "Hampton Coliseum", location = "Hampton, VA")
        assertEquals("Continue to 1997-11-21 at ${show.where}?", postShowPromptText(show))
    }

    // ------------------------------------------------------------------ defunct artist preferences (#68)

    @Test
    fun `tourFor resolves shows by preference tour name when specified`() = runBlocking {
        val dead = ArtistRef(Backend.RELISTEN, "grateful-dead", "Grateful Dead")
        val p1977 = PeriodRef("uuid-1977", "1977")
        val p1972 = PeriodRef("uuid-1972", "1972")
        val source = FakeSource(
            Backend.RELISTEN,
            periodsByArtist = mapOf("grateful-dead" to listOf(p1977, p1972)),
            showsByPeriod = mapOf(
                "uuid-1977" to listOf(
                    ShowSummary(artist = dead, date = "1977-05-08", tourName = "Spring 1977"),
                    ShowSummary(artist = dead, date = "1977-05-09", tourName = "Spring 1977"),
                    ShowSummary(artist = dead, date = "1977-10-11", tourName = "Fall 1977"),
                ),
                "uuid-1972" to listOf(
                    ShowSummary(artist = dead, date = "1972-04-08", tourName = "Europe '72"),
                ),
            ),
        )

        val pref = ArtistTourPreferenceEntity(artistKey = dead.key, tourName = "Spring 1977")
        val result = tourFor(dead, pref) { source }
        assertEquals(2, result.size)
        assertTrue(result.all { it.tourName == "Spring 1977" })
    }

    @Test
    fun `tourFor resolves shows by preference year when specified`() = runBlocking {
        val dead = ArtistRef(Backend.RELISTEN, "grateful-dead", "Grateful Dead")
        val p1977 = PeriodRef("uuid-1977", "1977")
        val p1972 = PeriodRef("uuid-1972", "1972")
        val source = FakeSource(
            Backend.RELISTEN,
            periodsByArtist = mapOf("grateful-dead" to listOf(p1977, p1972)),
            showsByPeriod = mapOf(
                "uuid-1977" to listOf(
                    ShowSummary(artist = dead, date = "1977-05-08", tourName = "Not Part of a Tour"),
                    ShowSummary(artist = dead, date = "1977-05-09", tourName = "Not Part of a Tour"),
                ),
                "uuid-1972" to listOf(
                    ShowSummary(artist = dead, date = "1972-04-08", tourName = "Europe '72"),
                ),
            ),
        )

        val pref = ArtistTourPreferenceEntity(artistKey = dead.key, year = "1977")
        val result = tourFor(dead, pref) { source }
        assertEquals(2, result.size)
        assertEquals(listOf("1977-05-08", "1977-05-09"), result.map { it.date })
    }

    @Test
    fun `tourFor falls back to empty when defunct artist has no preference and latest show is untoured`() = runBlocking {
        val dead = ArtistRef(Backend.RELISTEN, "grateful-dead", "Grateful Dead")
        val p1995 = PeriodRef("uuid-1995", "1995")
        val source = FakeSource(
            Backend.RELISTEN,
            periodsByArtist = mapOf("grateful-dead" to listOf(p1995)),
            showsByPeriod = mapOf(
                "uuid-1995" to listOf(
                    ShowSummary(artist = dead, date = "1995-07-09", tourName = "Not Part of a Tour"),
                ),
            ),
        )

        val result = tourFor(dead, preference = null) { source }
        assertTrue(result.isEmpty())
    }

    @Test
    fun `currentTours resolves defunct artist shows when preference is provided in preferences map`() = runBlocking {
        val dead = ArtistRef(Backend.RELISTEN, "grateful-dead", "Grateful Dead")
        val p1977 = PeriodRef("uuid-1977", "1977")
        val source = FakeSource(
            Backend.RELISTEN,
            periodsByArtist = mapOf("grateful-dead" to listOf(p1977)),
            showsByPeriod = mapOf(
                "uuid-1977" to listOf(
                    ShowSummary(artist = dead, date = "1977-05-08", tourName = "Spring 1977"),
                ),
            ),
        )

        val prefs = mapOf(dead.key to ArtistTourPreferenceEntity(artistKey = dead.key, tourName = "Spring 1977"))
        val result = currentTours(listOf(dead), preferences = prefs) { source }
        assertEquals(1, result.size)
        assertEquals("1977-05-08", result[0].date)
    }

    @Test
    fun `NextStop cache key changes when preferences change`() {
        val dead = ArtistRef(Backend.RELISTEN, "grateful-dead", "Grateful Dead")
        val pref1 = mapOf(dead.key to ArtistTourPreferenceEntity(artistKey = dead.key, year = "1977"))
        val pref2 = mapOf(dead.key to ArtistTourPreferenceEntity(artistKey = dead.key, year = "1972"))
        val key1 = NextStop.cacheKey(listOf(dead), "2026-11-17", pref1)
        val key2 = NextStop.cacheKey(listOf(dead), "2026-11-17", pref2)
        val keyEmpty = NextStop.cacheKey(listOf(dead), "2026-11-17")
        assertTrue(key1 != key2)
        assertTrue(key1 != keyEmpty)
    }

    @Test
    fun `tourFor filters to exact tour when both year and tourName preferences are supplied`() = runBlocking {
        val dead = ArtistRef(Backend.RELISTEN, "grateful-dead", "Grateful Dead")
        val p1977 = PeriodRef("uuid-1977", "1977")
        val source = FakeSource(
            Backend.RELISTEN,
            periodsByArtist = mapOf("grateful-dead" to listOf(p1977)),
            showsByPeriod = mapOf(
                "uuid-1977" to listOf(
                    ShowSummary(artist = dead, date = "1977-05-08", tourName = "Spring 1977"),
                    ShowSummary(artist = dead, date = "1977-10-11", tourName = "Fall 1977"),
                    ShowSummary(artist = dead, date = "1977-12-31", tourName = NOT_PART_OF_A_TOUR),
                ),
            ),
        )

        val pref = ArtistTourPreferenceEntity(artistKey = dead.key, tourName = "Spring 1977", year = "1977")
        val result = tourFor(dead, preference = pref) { source }
        assertEquals(1, result.size)
        assertEquals("1977-05-08", result[0].date)
        assertEquals("Spring 1977", result[0].tourName)
    }

    @Test
    fun `tourFor returns all shows in year when year preference is supplied without tourName`() = runBlocking {
        val dead = ArtistRef(Backend.RELISTEN, "grateful-dead", "Grateful Dead")
        val p1977 = PeriodRef("uuid-1977", "1977")
        val source = FakeSource(
            Backend.RELISTEN,
            periodsByArtist = mapOf("grateful-dead" to listOf(p1977)),
            showsByPeriod = mapOf(
                "uuid-1977" to listOf(
                    ShowSummary(artist = dead, date = "1977-05-08", tourName = "Spring 1977"),
                    ShowSummary(artist = dead, date = "1977-10-11", tourName = "Fall 1977"),
                    ShowSummary(artist = dead, date = "1977-12-31", tourName = NOT_PART_OF_A_TOUR),
                ),
            ),
        )

        val pref = ArtistTourPreferenceEntity(artistKey = dead.key, tourName = null, year = "1977")
        val result = tourFor(dead, preference = pref) { source }
        assertEquals(3, result.size)
    }

    // ------------------------------------------------------------------ youtubeNextStops

    private class FakeYouTubeChannelPort(
        private val infos: Map<String, ChannelInfo> = emptyMap(),
        private val uploadsByChannel: Map<String, List<ChannelVideo>> = emptyMap(),
        private val playlistVideosById: Map<String, List<ChannelVideo>> = emptyMap(),
        private val failChannels: Set<String> = emptySet(),
    ) : ChannelExtractorPort {
        override suspend fun channel(locator: YouTubeChannelLocator): ChannelInfo {
            val id = (locator as YouTubeChannelLocator.ChannelId).id
            if (id in failChannels) throw ChannelExtractionException("boom")
            return infos[id] ?: ChannelInfo(id, id)
        }

        override suspend fun uploads(channelId: String, max: Int): List<ChannelVideo> {
            if (channelId in failChannels) throw ChannelExtractionException("boom")
            return uploadsByChannel[channelId].orEmpty().take(max)
        }

        override suspend fun playlists(channelId: String): List<ChannelPlaylist> = emptyList()

        override suspend fun playlistVideos(playlistId: String, max: Int): List<ChannelVideo> =
            playlistVideosById[playlistId].orEmpty().take(max)
    }

    @Test
    fun `youtubeNextStops returns oldest unheard video in uploads scope`() = runBlocking {
        val ch = "UCaaaaaaaaaaaaaaaaaaaaaa"
        val source = YouTubeChannelSource(
            FakeYouTubeChannelPort(
                infos = mapOf(ch to ChannelInfo(ch, "Channel A")),
                uploadsByChannel = mapOf(
                    ch to listOf(
                        ChannelVideo("vid_newest", "Newest", publishedAtMs = 3_000L, position = 0),
                        ChannelVideo("vid_oldest", "Oldest", publishedAtMs = 1_000L, position = 2),
                        ChannelVideo("vid_middle", "Middle", publishedAtMs = 2_000L, position = 1),
                    )
                ),
            ),
            cacheDir = null,
        )

        val result = youtubeNextStops(
            followedChannels = listOf(ch),
            source = source,
            finishedKeys = setOf("youtube:vid_oldest"),
        )
        assertEquals(1, result.size)
        assertEquals("Channel A", result[0].channel.name)
        assertEquals("vid_middle", result[0].video.videoId)
    }

    @Test
    fun `youtubeNextStops returns first unheard in playlist order when playlist scope is set`() = runBlocking {
        val ch = "UCaaaaaaaaaaaaaaaaaaaaaa"
        val plId = "PLtestScope01"
        val source = YouTubeChannelSource(
            FakeYouTubeChannelPort(
                infos = mapOf(ch to ChannelInfo(ch, "Channel A")),
                uploadsByChannel = mapOf(
                    ch to listOf(ChannelVideo("vid_upload", "Upload", publishedAtMs = 100L, position = 0))
                ),
                playlistVideosById = mapOf(
                    plId to listOf(
                        ChannelVideo("vid_p1", "Playlist 1", publishedAtMs = 5_000L, position = 0),
                        ChannelVideo("vid_p2", "Playlist 2", publishedAtMs = 2_000L, position = 1),
                    )
                ),
            ),
            cacheDir = null,
        )
        val prefs = mapOf(
            youtubeChannelArtistKey(ch) to ArtistTourPreferenceEntity(
                artistKey = youtubeChannelArtistKey(ch),
                tourName = "playlist:$plId",
            )
        )

        val result = youtubeNextStops(
            followedChannels = listOf(ch),
            source = source,
            finishedKeys = setOf("youtube:vid_p1"),
            preferences = prefs,
        )
        assertEquals(1, result.size)
        assertEquals("vid_p2", result[0].video.videoId)
    }

    @Test
    fun `youtubeNextStops omits channel when all videos heard or fetch fails`() = runBlocking {
        val chHeard = "UCaaaaaaaaaaaaaaaaaaaaaa"
        val chFail = "UCbbbbbbbbbbbbbbbbbbbbbb"
        val source = YouTubeChannelSource(
            FakeYouTubeChannelPort(
                infos = mapOf(chHeard to ChannelInfo(chHeard, "All Heard")),
                uploadsByChannel = mapOf(
                    chHeard to listOf(ChannelVideo("vid_1", "One", publishedAtMs = 1_000L, position = 0))
                ),
                failChannels = setOf(chFail),
            ),
            cacheDir = null,
        )

        val result = youtubeNextStops(
            followedChannels = listOf(chHeard, chFail),
            source = source,
            finishedKeys = setOf("youtube:vid_1"),
        )
        assertTrue(result.isEmpty())
    }

    @Test
    fun `youtubeNextStops caps at MAX_TOUR_ARTISTS (3) channels`() = runBlocking {
        val channels = listOf(
            "UC1111111111111111111111",
            "UC2222222222222222222222",
            "UC3333333333333333333333",
            "UC4444444444444444444444",
        )
        val source = YouTubeChannelSource(
            FakeYouTubeChannelPort(
                infos = channels.associateWith { ChannelInfo(it, "Name $it") },
                uploadsByChannel = channels.associateWith { ch ->
                    listOf(ChannelVideo("vid_${ch.take(4)}", "Video $ch", publishedAtMs = 1_000L, position = 0))
                },
            ),
            cacheDir = null,
        )

        val result = youtubeNextStops(
            followedChannels = channels,
            source = source,
            finishedKeys = emptySet(),
        )
        assertEquals(MAX_TOUR_ARTISTS, result.size)
        assertEquals(channels.take(MAX_TOUR_ARTISTS), result.map { it.channel.channelId })
    }
}
