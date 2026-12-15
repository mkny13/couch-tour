package dev.mike.couchtour

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class YouTubeChannelUrlTest {

    @Test
    fun `valid YouTube channel URLs parse to expected locators`() {
        val cases = listOf(
            "https://www.youtube.com/@phish" to
                YouTubeRef.Channel(YouTubeChannelLocator.Handle("phish")),
            "  https://youtube.com/@phish/  " to
                YouTubeRef.Channel(YouTubeChannelLocator.Handle("phish")),
            "http://www.youtube.com/@Phish.Official/videos" to
                YouTubeRef.Channel(YouTubeChannelLocator.Handle("Phish.Official")),
            "https://m.youtube.com/@phish_band-1/playlists?si=abc" to
                YouTubeRef.Channel(YouTubeChannelLocator.Handle("phish_band-1")),
            "https://music.youtube.com/@phish/featured" to
                YouTubeRef.Channel(YouTubeChannelLocator.Handle("phish")),
            "https://www.youtube.com/@phish/streams?si=xyz&t=1" to
                YouTubeRef.Channel(YouTubeChannelLocator.Handle("phish")),
            "https://www.youtube.com/channel/UCDEPOd0RCvw8iSTqFpSBZLA" to
                YouTubeRef.Channel(YouTubeChannelLocator.ChannelId("UCDEPOd0RCvw8iSTqFpSBZLA")),
            "https://m.youtube.com/channel/UCDEPOd0RCvw8iSTqFpSBZLA/videos?si=123" to
                YouTubeRef.Channel(YouTubeChannelLocator.ChannelId("UCDEPOd0RCvw8iSTqFpSBZLA")),
            "https://www.youtube.com/c/PhishOfficial" to
                YouTubeRef.Channel(YouTubeChannelLocator.Custom("PhishOfficial")),
            "https://www.youtube.com/c/Phish.Official_1/streams/" to
                YouTubeRef.Channel(YouTubeChannelLocator.Custom("Phish.Official_1")),
            "https://www.youtube.com/user/phish" to
                YouTubeRef.Channel(YouTubeChannelLocator.User("phish")),
            "http://music.youtube.com/user/phish-archive/playlists?si=share" to
                YouTubeRef.Channel(YouTubeChannelLocator.User("phish-archive")),
            "https://www.youtube.com/@abc" to
                YouTubeRef.Channel(YouTubeChannelLocator.Handle("abc")),
            "https://www.youtube.com/@${"a".repeat(30)}" to
                YouTubeRef.Channel(YouTubeChannelLocator.Handle("a".repeat(30))),
            "https://www.youtube.com/c/a" to
                YouTubeRef.Channel(YouTubeChannelLocator.Custom("a")),
            "https://www.youtube.com/user/${"u".repeat(100)}" to
                YouTubeRef.Channel(YouTubeChannelLocator.User("u".repeat(100))),
        )
        for ((input, expected) in cases) {
            assertEquals("Failed for: $input", expected, parseYouTubeUrl(input))
        }
    }

    @Test
    fun `invalid YouTube channel URLs return null`() {
        val cases = listOf(
            "",
            "https://www.youtube.com/channel/UCDEPOd0RCvw8iSTqFpSBZL",
            "https://www.youtube.com/channel/UCDEPOd0RCvw8iSTqFpSBZLAx",
            "https://www.youtube.com/channel/ABDEPOd0RCvw8iSTqFpSBZLA",
            "https://www.youtube.com/@ab",
            "https://www.youtube.com/@${"a".repeat(31)}",
            "https://www.youtube.com/@phish%20band",
            "https://www.youtube.com/@café",
            "https://vimeo.com/@phish",
            "https://notyoutube.com/channel/UCDEPOd0RCvw8iSTqFpSBZLA",
            "https://www.youtube.com/@",
            "https://www.youtube.com/channel/",
            "https://www.youtube.com/c/",
            "https://www.youtube.com/user/",
            "https://www.youtube.com/@phish/about",
            "https://www.youtube.com/c/${"a".repeat(101)}",
        )
        for (input in cases) {
            assertNull("Expected null for: $input", parseYouTubeUrl(input))
        }
    }

    @Test
    fun `video and playlist URLs keep winning over channel parsing`() {
        assertEquals(
            YouTubeRef.Video("dQw4w9WgXcQ"),
            parseYouTubeUrl("https://www.youtube.com/watch?v=dQw4w9WgXcQ"),
        )
        assertEquals(
            YouTubeRef.Playlist("PLabc123", "dQw4w9WgXcQ"),
            parseYouTubeUrl("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLabc123"),
        )
        assertEquals(
            YouTubeRef.Playlist("PLabc123", null),
            parseYouTubeUrl("https://www.youtube.com/playlist?list=PLabc123"),
        )
    }

    @Test
    fun `follow key matches ArtistRef key and guard distinguishes channel from video keys`() {
        val channelId = "UCDEPOd0RCvw8iSTqFpSBZLA"
        val key = youtubeChannelArtistKey(channelId)
        assertEquals("youtube:$channelId", key)
        assertEquals(ArtistRef(Backend.YOUTUBE, channelId, "Phish").key, key)
        assertTrue(isYouTubeChannelArtistKey(key))
        assertFalse(isYouTubeChannelArtistKey("youtube:dQw4w9WgXcQ"))
        assertFalse(isYouTubeChannelArtistKey("phishin:phish"))
        assertFalse(isYouTubeChannelArtistKey("youtube:"))
    }
}
