package dev.mike.couchtour

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class YouTubeUrlTest {

    @Test
    fun `valid YouTube URLs parse to expected refs`() {
        val cases = listOf(
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ" to YouTubeRef.Video("dQw4w9WgXcQ"),
            "  https://youtube.com/watch?v=abc_DEF-123  " to YouTubeRef.Video("abc_DEF-123"),
            "https://m.youtube.com/watch?v=dQw4w9WgXcQ&t=42s&si=track123" to YouTubeRef.Video("dQw4w9WgXcQ"),
            "https://music.youtube.com/watch?v=dQw4w9WgXcQ&feature=share" to YouTubeRef.Video("dQw4w9WgXcQ"),
            "https://youtu.be/dQw4w9WgXcQ" to YouTubeRef.Video("dQw4w9WgXcQ"),
            "https://youtu.be/dQw4w9WgXcQ?si=share123&t=90" to YouTubeRef.Video("dQw4w9WgXcQ"),
            "https://www.youtube.com/shorts/dQw4w9WgXcQ?feature=share" to YouTubeRef.Video("dQw4w9WgXcQ"),
            "https://www.youtube.com/live/dQw4w9WgXcQ?si=live123" to YouTubeRef.Video("dQw4w9WgXcQ"),
            "https://www.youtube.com/playlist?list=PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf" to
                YouTubeRef.Playlist("PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf", null),
            "https://music.youtube.com/playlist?list=OLAK5uy_n9abcdefghijklmno&si=xyz" to
                YouTubeRef.Playlist("OLAK5uy_n9abcdefghijklmno", null),
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLabc123_def&index=3&pp=iAQB" to
                YouTubeRef.Playlist("PLabc123_def", "dQw4w9WgXcQ"),
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=RDdQw4w9WgXcQ&start_radio=1" to
                YouTubeRef.Video("dQw4w9WgXcQ"),
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=" to
                YouTubeRef.Video("dQw4w9WgXcQ"),
            "https://www.youtube.com/playlist?list=WL" to
                YouTubeRef.Playlist("WL", null),
            "https://www.youtube.com/playlist?list=${"a".repeat(64)}" to
                YouTubeRef.Playlist("a".repeat(64), null),
        )
        for ((input, expected) in cases) {
            assertEquals("Failed for: $input", expected, parseYouTubeUrl(input))
        }
    }

    @Test
    fun `invalid YouTube URLs return null`() {
        val cases = listOf(
            "",
            "http://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://vimeo.com/12345678901",
            "https://notyoutube.com/watch?v=dQw4w9WgXcQ",
            "https://www.youtube.com/watch?v=1234567890",
            "https://www.youtube.com/watch?v=123456789012",
            "https://www.youtube.com/watch?v=dQw4w9Wg%20Q",
            "https://www.youtube.com/watch?v=dQw4w9Wg.cQ",
            "https://www.youtube.com/watch?v=dQw4w9Wg!cQ",
            "https://www.youtube.com/playlist?list=",
            "https://www.youtube.com/playlist?list=RDdQw4w9WgXcQ",
            "https://www.youtube.com/playlist?list=PLbad%20id",
            "https://www.youtube.com/playlist?list=A",
            "https://www.youtube.com/playlist?list=${"a".repeat(65)}",
            "https://www.youtube.com/@phish",
            "https://youtu.be/",
            "https://youtu.be/dQw4w9WgXcQ/extra",
        )
        for (input in cases) {
            assertNull("Expected null for: $input", parseYouTubeUrl(input))
        }
    }
}
