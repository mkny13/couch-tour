package dev.mike.couchtour

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ExternalSourcesTest {
    private fun fixture() = javaClass.classLoader!!
        .getResourceAsStream("fixtures/archive_stnickspicks2024_metadata.json")!!
        .bufferedReader().use { it.readText() }

    private val id = "stnickspicks2024.flac16"

    @Test
    fun `fixture yields 63 mp3 tracks in four sets`() {
        val q = parseArchiveMetadata(id, fixture())
        assertEquals("Saint Nick's Picks - Christmas Compilation 2024", q.title)
        assertEquals(63, q.tracks.size)
        val runs = q.tracks.map { it.setName }.fold(mutableListOf<Pair<String, Int>>()) { acc, s ->
            if (acc.lastOrNull()?.first == s) acc[acc.lastIndex] = s to acc.last().second + 1 else acc.add(s to 1)
            acc
        }
        assertEquals(listOf("Set 1" to 16, "Set 2" to 15, "Set 3" to 15, "Set 4" to 17), runs)
        assertTrue(q.tracks.none { it.url.endsWith(".flac") || it.url.endsWith(".png") || it.url.endsWith(".xml") })
        assertEquals((0 until 63).toList(), q.tracks.map { it.position })
    }

    @Test
    fun `first fixture track fields`() {
        val t = parseArchiveMetadata(id, fixture()).tracks.first()
        assertEquals("Christmas Times a Comin' - Tony Trischka and Friends* - 2015-12-12 - Godfrey Daniels, Bethlehem PA", t.title)
        assertEquals(149000L, t.durationMs)
        assertEquals("https://archive.org/download/stnickspicks2024.flac16/stnickspicks2024s1t01.mp3", t.url)
        assertEquals("https://archive.org/download/stnickspicks2024.flac16/stnickspicks2024s1t01.png", t.waveformUrl)
        assertEquals("archive:stnickspicks2024.flac16/stnickspicks2024s1t01.mp3", t.id)
    }

    private fun item(vararg files: String, title: String? = "T") =
        """{"metadata":{${title?.let { "\"title\":\"$it\"" } ?: ""}},"files":[${files.joinToString(",")}]}"""

    private fun f(name: String, length: String? = null, extra: String = "") =
        """{"name":"$name"${length?.let { ",\"length\":\"$it\"" } ?: ""}$extra}"""

    // #1080: each MP3 track carries its FLAC original so Lossless plays it.
    @Test
    fun `mp3 tracks pair with their flac by stem or original`() {
        val q = parseArchiveMetadata(
            "my.id",
            item(
                f("t01.flac", extra = ",\"format\":\"Flac\""),
                f("t01.mp3", extra = ",\"format\":\"VBR MP3\",\"track\":\"1\""),
                f("x.flac", extra = ",\"format\":\"Flac\""),
                f("y.mp3", extra = ",\"format\":\"VBR MP3\",\"original\":\"x.flac\",\"track\":\"2\""),
                f("z.mp3", extra = ",\"format\":\"VBR MP3\",\"track\":\"3\""),
                f("w.flac", extra = ",\"format\":\"Flac\""),
                f("w_64kb.mp3", extra = ",\"format\":\"64Kbps MP3\",\"original\":\"w.flac\",\"track\":\"4\""),
                f("w.mp3", extra = ",\"format\":\"VBR MP3\",\"original\":\"w.flac\",\"track\":\"4\""),
                f("a b.flac", extra = ",\"format\":\"Flac\""),
                f("a b.mp3", extra = ",\"format\":\"VBR MP3\",\"track\":\"5\""),
            ),
        )
        val names = listOf("t01.mp3", "y.mp3", "z.mp3", "w.mp3", "a b.mp3")
        assertEquals(names.map { "archive:my.id/$it" }, q.tracks.map { it.id })
        val base = "https://archive.org/download/my.id/"
        assertEquals(listOf("t01.mp3", "y.mp3", "z.mp3", "w.mp3", "a%20b.mp3").map { base + it }, q.tracks.map { it.url })
        assertEquals(
            listOf(base + "t01.flac", base + "x.flac", null, base + "w.flac", base + "a%20b.flac"),
            q.tracks.map { it.flacUrl },
        )
    }

    @Test
    fun `length formats`() {
        fun ms(l: String?) = parseArchiveMetadata("x", item(f("a.mp3", l))).tracks.single().durationMs
        assertEquals(149000L, ms("02:29"))
        assertEquals(149310L, ms("149.31"))
        assertEquals(149000L, ms("149"))
        assertEquals(3723000L, ms("1:02:03"))
        assertEquals(0L, ms(null))
        assertEquals(0L, ms("abc"))
    }

    @Test
    fun `non-pattern names order by track then name, no set, filename title, identifier title`() {
        val q = parseArchiveMetadata(
            "my.item",
            item(f("b.MP3", extra = ""","track":"2""""), f("a.mp3", extra = ""","track":"10""""), f("c d.mp3", extra = ""","track":"1""""), title = null),
        )
        assertEquals("my.item", q.title)
        assertEquals(listOf("c d", "b", "a"), q.tracks.map { it.title })
        assertTrue(q.tracks.all { it.setName == "" })
        assertEquals("https://archive.org/download/my.item/c%20d.mp3", q.tracks.first().url)
    }

    @Test
    fun `per-file artist, else creator, else null (#1081)`() {
        val q = parseArchiveMetadata(
            "mistletapes2026",
            item(
                f("01.mp3", extra = ""","track":"1","title":"Feliz Navidad","artist":"Southern Culture On The Skids","creator":"Ignored""""),
                f("02.mp3", extra = ""","track":"2","title":"Snow","artist":"  ","creator":" The Creators """"),
                f("03.mp3", extra = ""","track":"3","title":"Bells""""),
            ),
        )
        assertEquals(listOf("Feliz Navidad", "Snow", "Bells"), q.tracks.map { it.title })
        assertEquals(listOf("Southern Culture On The Skids", "The Creators", null), q.tracks.map { it.artist })
    }

    @Test
    fun `m3u Artist - Title labels split, date-bearing and plain labels stay whole (#1081)`() {
        val r = parseM3u(
            "#EXTM3U\n" +
                "#EXTINF:10,Pee Wee Ellis - Last Christmas\n" +
                "https://example.com/a.mp3\n" +
                "#EXTINF:10,Last Christmas - Pee Wee Ellis - 2013-12-xx - Germany\n" +
                "https://example.com/b.mp3\n" +
                "#EXTINF:10,Just A Song\n" +
                "https://example.com/c.mp3\n" +
                "#EXTINF:10,Pee Wee Ellis - 2013-12-15\n" +
                "https://example.com/d.mp3\n",
        )
        val t = r.entries
        assertEquals("Last Christmas", t[0].title)
        assertEquals("Pee Wee Ellis", t[0].artist)
        assertEquals("Last Christmas - Pee Wee Ellis - 2013-12-xx - Germany", t[1].title)
        assertNull(t[1].artist)
        assertEquals("Just A Song", t[2].title)
        assertNull(t[2].artist)
        assertEquals("Pee Wee Ellis - 2013-12-15", t[3].title)
        assertNull(t[3].artist)
    }

    @Test
    fun `prefers VBR over 64Kbps derivative of one stem`() {
        val q = parseArchiveMetadata(
            "x",
            item(
                f("s1t01_64kb.mp3", extra = ""","format":"64Kbps MP3","original":"s1t01.flac""""),
                f("s1t01.mp3", extra = ""","format":"VBR MP3","original":"s1t01.flac""""),
            ),
        )
        assertEquals(listOf("s1t01.mp3"), q.tracks.map { it.url.substringAfterLast('/') })
    }

    @Test
    fun `identifier validation and url recognition`() {
        assertEquals(ExternalSourceRef.Archive("stnickspicks2024.flac16"), parseExternalSourceUrl("  https://archive.org/details/stnickspicks2024.flac16?tab=x#y "))
        assertEquals(ExternalSourceRef.Archive("abc"), parseExternalSourceUrl("https://www.archive.org/details/abc/extra"))
        assertEquals(ExternalSourceRef.M3u("https://example.com/a/list.M3U8"), parseExternalSourceUrl("https://example.com/a/list.M3U8"))
        assertEquals(ExternalSourceRef.M3u("https://example.com/a.m3u?x=1"), parseExternalSourceUrl("https://example.com/a.m3u?x=1"))
        assertEquals(
            ExternalSourceRef.YouTube(YouTubeRef.Video("dQw4w9WgXcQ")),
            parseExternalSourceUrl("https://youtu.be/dQw4w9WgXcQ"),
        )
        assertEquals(
            ExternalSourceRef.YouTube(YouTubeRef.Playlist("PLabc123_def", "dQw4w9WgXcQ")),
            parseExternalSourceUrl("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLabc123_def"),
        )
        assertNull(parseExternalSourceUrl("http://archive.org/details/abc"))
        assertNull(parseExternalSourceUrl("http://example.com/a.m3u"))
        assertNull(parseExternalSourceUrl("https://archive.org/details/bad%20id"))
        assertNull(parseExternalSourceUrl("https://archive.org/details/"))
        assertNull(parseExternalSourceUrl("https://example.com/page.html"))
        assertNull(parseExternalSourceUrl("not a url"))
        assertNull(parseExternalSourceUrl(""))
    }

    @Test
    fun `m3u pairs extinf with urls`() {
        val r = parseM3u(
            "#EXTM3U\n#EXTINF:149,Song A\nhttps://archive.org/download/it/a.mp3\n#EXTINF:-1,Song B\nhttps://example.com/b.mp3\n#EXTINF:zz, Song C , x\nhttps://example.com/c.mp3\n",
        )
        assertEquals(0, r.rejectedCount)
        assertEquals(listOf("Song A", "Song B", "Song C , x"), r.entries.map { it.title })
        assertEquals(listOf(149000L, 0L, 0L), r.entries.map { it.durationMs })
        assertEquals("https://archive.org/download/it/a.png", r.entries[0].waveformUrl)
        assertNull(r.entries[1].waveformUrl)
        assertTrue(r.entries.all { it.id.startsWith("m3u:") && it.setName == "" })
        assertEquals(listOf(0, 1, 2), r.entries.map { it.position })
    }

    @Test
    fun `m3u accepts BOM and CRLF without header`() {
        val r = parseM3u("﻿#EXTINF:5,One\r\nhttps://example.com/one.mp3\r\nhttps://example.com/two%20x.mp3\r\n")
        assertEquals(2, r.entries.size)
        assertEquals("One", r.entries[0].title)
        assertEquals("two x", r.entries[1].title)
        assertEquals("https://example.com/one.mp3", r.entries[0].url)
    }

    @Test
    fun `m3u rejects relative http and garbage lines and counts them`() {
        val r = parseM3u("#EXTM3U\nrel/a.mp3\nhttp://example.com/a.mp3\nfoo bar\nhttps://example.com/ok.mp3\n")
        assertEquals(1, r.entries.size)
        assertEquals(3, r.rejectedCount)
    }

    @Test(expected = UnsupportedPlaylistException::class)
    fun `m3u rejects HLS target duration`() {
        parseM3u("#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\nhttps://example.com/seg.ts\n")
    }

    @Test(expected = UnsupportedPlaylistException::class)
    fun `m3u rejects HLS stream inf`() {
        parseM3u("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nhttps://example.com/v.m3u8\n")
    }

    @Test
    fun `m3u track ids are stable per playlist url`() {
        val a = parseM3u("https://example.com/a.mp3\n", "https://example.com/p.m3u").entries.single().id
        assertEquals("m3u:" + sha256Hex("https://example.com/p.m3u") + "/0", a)
        assertFalse(a == parseM3u("https://example.com/a.mp3\n", "https://example.com/q.m3u").entries.single().id)
    }

    @Test
    fun m3uRejectsMalformedHttpsEntries() {
        val r = parseM3u("#EXTM3U\nhttps:///song.mp3\nhttps://example.com/song%zz.mp3\nhttps://example.com/ok.mp3\n")
        assertEquals(1, r.entries.size)
        assertEquals(2, r.rejectedCount)
    }

    @Test
    fun `archive download m3u url is recognized as m3u and headerless mp3 lines parse`() {
        val url = "https://archive.org/download/stnickspicks2024.flac16/stnickspicks2024.flac16_vbr.m3u"
        assertEquals(ExternalSourceRef.M3u(url), parseExternalSourceUrl(url))
        val r = parseM3u(
            "https://archive.org/download/stnickspicks2024.flac16/stnickspicks2024s1t01.mp3\n" +
                "https://archive.org/download/stnickspicks2024.flac16/stnickspicks2024s1t02.mp3\n",
            url,
        )
        assertEquals(0, r.rejectedCount)
        assertEquals(2, r.entries.size)
        assertEquals("m3u:" + sha256Hex(url) + "/0", r.entries[0].id)
        assertEquals("stnickspicks2024s1t01", r.entries[0].title)
    }
}
