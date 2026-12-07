package dev.mike.couchtour

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ExternalTrackTitlesTest {
    @Test
    fun `compilation title splits into song, artist, date and venue`() {
        assertEquals(
            TitleParts("Last Christmas", "Pee Wee Ellis", "2013-12-xx", "Germany"),
            parseTitleParts("Last Christmas - Pee Wee Ellis - 2013-12-xx - Germany"),
        )
    }

    @Test
    fun `a dash inside the song or venue stays with it`() {
        assertEquals(
            TitleParts("Run - Rudolph Run", "Solid Country Gold", "2023-12-07", "Pour House - Charleston"),
            parseTitleParts("Run - Rudolph Run - Solid Country Gold - 2023-12-07 - Pour House - Charleston"),
        )
    }

    @Test
    fun `artist-date-song shape is a single-show rip with no venue`() {
        assertEquals(
            TitleParts("Tweezer", "Phish", "1997-11-22", ""),
            parseTitleParts("Phish - 1997-11-22 - Tweezer"),
        )
    }

    @Test
    fun `titles without a date or with too few parts don't parse`() {
        assertNull(parseTitleParts("Tweezer"))
        assertNull(parseTitleParts("Tweezer - Reprise"))
        assertNull(parseTitleParts("Phish - 1997-11-22"))
        assertNull(parseTitleParts("1997-11-22 - Tweezer - Phish"))
    }

    @Test
    fun `tracks from different gigs are a compilation`() {
        val layout = classifyExternalTitles(
            listOf(
                "Last Christmas - Pee Wee Ellis - 2013-12-xx - Germany",
                "Blue Christmas - Sol Driven Train - 2012-12-08 - Isle of Palms SC",
            ),
        )
        assertTrue(layout is ExternalLayout.Compilation)
    }

    @Test
    fun `tracks from one gig are a single show with the gig in the header`() {
        val layout = classifyExternalTitles(listOf("Phish - 1997-11-22 - Tweezer", "Phish - 1997-11-22 - Piper"))
        layout as ExternalLayout.SingleShow
        assertEquals(listOf("Phish", "1997-11-22", ""), listOf(layout.artist, layout.date, layout.venue))
        assertEquals(listOf("Tweezer", "Piper"), layout.parts.map { it?.song })
    }

    @Test
    fun `one stray title doesn't undo a structured list but several do`() {
        val gig = (1..5).map { "Song $it - Band $it - 2020-01-0$it - Hall" }
        assertTrue(classifyExternalTitles(gig + "Intro") is ExternalLayout.Compilation)
        assertEquals(ExternalLayout.Plain, classifyExternalTitles(gig.take(2) + listOf("a", "b")))
        assertEquals(ExternalLayout.Plain, classifyExternalTitles(listOf("Tweezer", "Piper")))
    }
}
