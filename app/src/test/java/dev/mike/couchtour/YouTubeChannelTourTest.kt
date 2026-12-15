package dev.mike.couchtour

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class YouTubeChannelTourTest {

    private val v3 = ChannelVideo("vid_0000003", "Show 3", publishedAtMs = 3_000L, position = 0)
    private val v1b = ChannelVideo("vid_000001b", "Show 1b", publishedAtMs = 1_000L, position = 1)
    private val v1a = ChannelVideo("vid_000001a", "Show 1a", publishedAtMs = 1_000L, position = 2)
    private val vNull = ChannelVideo("vid_000null", "Show Null", publishedAtMs = null, position = 3)
    private val v2 = ChannelVideo("vid_0000002", "Show 2", publishedAtMs = 2_000L, position = 4)
    private val v4 = ChannelVideo("vid_0000004", "Show 4", publishedAtMs = 4_000L, position = 5)

    private val uploads = listOf(v3, v1b, v1a, vNull, v2, v4)

    // 3-item playlist out of date order (newest, oldest, middle), passed scrambled.
    private val playlist = listOf(
        v2.copy(position = 2),
        v4.copy(position = 0),
        v1a.copy(position = 1),
    )

    @Test
    fun `tourScopeVideos orders uploads oldest-first with null last and playlist by position`() {
        assertEquals(500, MAX_CHANNEL_TOUR_VIDEOS)
        assertEquals(
            listOf(v1a, v1b, v2, v3, v4, vNull),
            tourScopeVideos(uploads, playlist = null),
        )
        assertEquals(
            listOf(v4.copy(position = 0), v1a.copy(position = 1), v2.copy(position = 2)),
            tourScopeVideos(uploads, playlist = playlist),
        )
    }

    @Test
    fun `heardCount and nextUnheard track 0, some, all, and ignore out-of-scope keys`() {
        val scope = tourScopeVideos(uploads, playlist = null)

        assertEquals(0 to 6, heardCount(scope, emptySet()))
        assertEquals(v1a, nextUnheard(scope, emptySet()))

        val outsideOnly = setOf("youtube:outside_vid", "show:1997-11-17")
        assertEquals(0 to 6, heardCount(scope, outsideOnly))
        assertEquals(v1a, nextUnheard(scope, outsideOnly))

        val someHeard = setOf("youtube:${v1a.videoId}", "youtube:${v2.videoId}", "youtube:outside_vid")
        assertEquals(2 to 6, heardCount(scope, someHeard))
        assertEquals(v1b, nextUnheard(scope, someHeard))

        val allHeard = scope.map { "youtube:${it.videoId}" }.toSet()
        assertEquals(6 to 6, heardCount(scope, allHeard))
        assertNull(nextUnheard(scope, allHeard))
    }

    @Test
    fun `playlist scope ignores heard videos outside playlist`() {
        val scope = tourScopeVideos(uploads, playlist = playlist)
        val heardOutsidePlaylist = setOf("youtube:${v3.videoId}", "youtube:${v1b.videoId}")
        assertEquals(0 to 3, heardCount(scope, heardOutsidePlaylist))
        assertEquals(v4.copy(position = 0), nextUnheard(scope, heardOutsidePlaylist))

        val heardFirstInPlaylist = setOf("youtube:${v4.videoId}")
        assertEquals(1 to 3, heardCount(scope, heardFirstInPlaylist))
        assertEquals(v1a.copy(position = 1), nextUnheard(scope, heardFirstInPlaylist))

        val allPlaylistHeard = scope.map { "youtube:${it.videoId}" }.toSet()
        assertEquals(3 to 3, heardCount(scope, allPlaylistHeard))
        assertNull(nextUnheard(scope, allPlaylistHeard))
    }

    @Test
    fun `scope preference codec round-trips and rejects junk`() {
        assertNull(encodeChannelScopePreference(ChannelTourScope.Uploads))
        assertEquals(
            "playlist:PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf",
            encodeChannelScopePreference(ChannelTourScope.Playlist("PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf")),
        )
        assertNull(encodeChannelScopePreference(ChannelTourScope.Playlist("RD12345")))
        assertNull(encodeChannelScopePreference(ChannelTourScope.Playlist("A")))

        val pref = ArtistTourPreferenceEntity(
            artistKey = youtubeChannelArtistKey("UCDEPOd0RCvw8iSTqFpSBZLA"),
            tourName = encodeChannelScopePreference(ChannelTourScope.Playlist("PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf")),
        )
        assertEquals(
            ChannelTourScope.Playlist("PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf"),
            decodeChannelScopePreference(pref),
        )
        assertEquals(ChannelTourScope.Uploads, decodeChannelScopePreference(null as ArtistTourPreferenceEntity?))
        assertEquals(
            ChannelTourScope.Uploads,
            decodeChannelScopePreference(ArtistTourPreferenceEntity("youtube:UCDEPOd0RCvw8iSTqFpSBZLA", tourName = null)),
        )

        val junkValues = listOf(
            "Spring 1977",
            "playlist:",
            "playlist:A",
            "playlist:RDdQw4w9WgXcQ",
            "playlist:bad id",
            "playlist:${"a".repeat(65)}",
        )
        for (junk in junkValues) {
            assertEquals("Expected Uploads for junk: $junk", ChannelTourScope.Uploads, decodeChannelScopePreference(junk))
        }
    }
}
