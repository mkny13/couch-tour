package dev.mike.couchtour

import org.junit.Assert.assertEquals
import org.junit.Test

class NowPlayingLikeTargetTest {
    @Test
    fun `archive ids route to External even though the queue reports backend phishin`() {
        assertEquals(
            LikeTarget.External,
            likeTargetFor("phishin", "archive:stnickspicks2024.flac16/stnickspicks2024s1t04.mp3"),
        )
    }

    @Test
    fun `m3u ids route to External`() {
        assertEquals(LikeTarget.External, likeTargetFor("phishin", "m3u:abc123/3"))
    }

    @Test
    fun `relisten uuid routes to Relisten`() {
        assertEquals(LikeTarget.Relisten, likeTargetFor("relisten", "6f1c9a2e-0000-4000-8000-000000000001"))
    }

    @Test
    fun `numeric phishin id routes to PhishIn`() {
        assertEquals(LikeTarget.PhishIn, likeTargetFor("phishin", "12345"))
    }

    @Test
    fun `missing or unrecognised ids get no control`() {
        assertEquals(LikeTarget.None, likeTargetFor("phishin", null))
        assertEquals(LikeTarget.None, likeTargetFor("phishin", "not-numeric"))
    }
}
