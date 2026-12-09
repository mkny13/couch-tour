package dev.mike.couchtour

import android.content.Context
import android.net.Uri
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.CacheWriter
import androidx.test.core.app.ApplicationProvider
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File

@OptIn(UnstableApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class AudioCacheTest {

    private lateinit var context: Context
    private lateinit var cacheDir: File
    private lateinit var dbProvider: StandaloneDatabaseProvider
    private lateinit var cache: AudioCache
    private lateinit var server: MockWebServer
    private var nowMs = 1_000_000_000L

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        cacheDir = File(context.cacheDir, "audio-cache-test-${System.nanoTime()}").apply { mkdirs() }
        dbProvider = StandaloneDatabaseProvider(context)
        nowMs = 1_000_000_000L
        cache = AudioCache(cacheDir, dbProvider) { nowMs }
        server = MockWebServer()
        server.start()
    }

    @After
    fun tearDown() {
        cache.release()
        server.shutdown()
        cacheDir.deleteRecursively()
    }

    private fun progress(
        key: String,
        trackIndex: Int = 0,
        updatedAt: Long = 100L,
        finished: Boolean = false,
        dismissed: Boolean = false,
        deletedAt: Long? = null,
    ) = Progress(
        queueKey = key,
        title = key,
        subtitle = "Venue",
        artUrl = null,
        trackIndex = trackIndex,
        positionMs = 10_000L,
        trackTitle = "Track $trackIndex",
        updatedAt = updatedAt,
        finished = finished,
        dismissed = dismissed,
        artist = "Phish",
        deletedAt = deletedAt,
    )

    private fun trackUrls(prefix: String, count: Int, withFlac: Boolean = true): List<AudioCache.TrackUrls> =
        (0 until count).map { i ->
            AudioCache.TrackUrls(
                mp3Url = server.url("/$prefix/track-$i.mp3").toString(),
                flacUrl = if (withFlac) server.url("/$prefix/track-$i.flac").toString() else null,
            )
        }

    private fun writeToCache(url: String, bytes: ByteArray) {
        server.enqueue(MockResponse().setBody(okio.Buffer().write(bytes)))
        val ds = cache.dataSourceFactory(context, DefaultHttpDataSource.Factory()).createDataSource()
        CacheWriter(ds, DataSpec(Uri.parse(url)), null, null).cache()
    }

    @Test
    fun desiredEntriesPicksTop3ByRecencyAndCurrentPlusNextWithQuality() {
        val rows = listOf(
            progress("show:1997-11-17", trackIndex = 1, updatedAt = 400L),
            progress("show:1997-11-22", trackIndex = 0, updatedAt = 300L),
            progress("show:1995-12-31", trackIndex = 2, updatedAt = 200L),
            progress("show:1999-12-31", trackIndex = 0, updatedAt = 100L),
            progress("show:1998-04-03", trackIndex = 0, updatedAt = 500L, finished = true),
            progress("youtube:abc123", trackIndex = 0, updatedAt = 600L),
        )
        val metadata = mapOf(
            "show:1997-11-17" to trackUrls("1997-11-17", 4, withFlac = true),
            "show:1997-11-22" to trackUrls("1997-11-22", 4, withFlac = false),
            "show:1995-12-31" to trackUrls("1995-12-31", 3, withFlac = true),
            "show:1999-12-31" to trackUrls("1999-12-31", 4, withFlac = true),
        )

        val lossless = AudioCache.desiredEntries(rows, metadata, AudioQuality.LOSSLESS, nowMs)
        assertEquals(3, lossless.size)
        assertEquals(listOf("show:1997-11-17", "show:1997-11-22", "show:1995-12-31"), lossless.map { it.queueKey })

        // 1997-11-17 at index 1: FLAC for track 1 and 2
        assertEquals(server.url("/1997-11-17/track-1.flac").toString(), lossless[0].currentUrl)
        assertEquals(server.url("/1997-11-17/track-2.flac").toString(), lossless[0].nextUrl)

        // 1997-11-22 has no FLAC URL -> falls back to MP3
        assertEquals(server.url("/1997-11-22/track-0.mp3").toString(), lossless[1].currentUrl)
        assertEquals(server.url("/1997-11-22/track-1.mp3").toString(), lossless[1].nextUrl)

        // 1995-12-31 at last track (index 2 of 3) -> nextUrl is null
        assertEquals(server.url("/1995-12-31/track-2.flac").toString(), lossless[2].currentUrl)
        assertEquals(null, lossless[2].nextUrl)

        // COMPRESSED setting uses MP3 even when FLAC is present
        val compressed = AudioCache.desiredEntries(rows, metadata, AudioQuality.COMPRESSED, nowMs)
        assertEquals(server.url("/1997-11-17/track-1.mp3").toString(), compressed[0].currentUrl)
        assertEquals(server.url("/1997-11-17/track-2.mp3").toString(), compressed[0].nextUrl)
    }

    @Test
    fun evictDeletes14DayOldEntryEvenWhenStillInProgress() {
        val tracks = trackUrls("1997-11-17", 3, withFlac = false)
        val rows = listOf(progress("show:1997-11-17", trackIndex = 0, updatedAt = nowMs))
        val metadata = mapOf("show:1997-11-17" to tracks)

        writeToCache(tracks[0].mp3Url, "audio-0".toByteArray())
        cache.recordCached(tracks[0].mp3Url, "show:1997-11-17", 0, nowMs)
        assertTrue(cache.isCached(tracks[0].mp3Url))

        // Just before 14 days: still kept
        val almostExpired = nowMs + AudioCache.TTL_MS - 1_000L
        cache.evict(rows, metadata, AudioQuality.COMPRESSED, almostExpired)
        assertTrue(cache.isCached(tracks[0].mp3Url))

        // At 14 days: deleted even though show is still in progress
        val expired = nowMs + AudioCache.TTL_MS
        cache.evict(rows, metadata, AudioQuality.COMPRESSED, expired)
        assertFalse(cache.isCached(tracks[0].mp3Url))
    }

    @Test
    fun evictDeletesOnFinishDropOutOfTop3AndTrackAdvance() {
        val s1 = trackUrls("s1", 4, withFlac = false)
        val s2 = trackUrls("s2", 2, withFlac = false)
        val s3 = trackUrls("s3", 2, withFlac = false)
        val s4 = trackUrls("s4", 2, withFlac = false)
        val metadata = mapOf(
            "show:s1" to s1,
            "show:s2" to s2,
            "show:s3" to s3,
            "show:s4" to s4,
        )

        // Cache s1 track 0 & 1, s2 track 0, s3 track 0
        writeToCache(s1[0].mp3Url, "s1-0".toByteArray())
        writeToCache(s1[1].mp3Url, "s1-1".toByteArray())
        writeToCache(s2[0].mp3Url, "s2-0".toByteArray())
        writeToCache(s3[0].mp3Url, "s3-0".toByteArray())
        cache.recordCached(s1[0].mp3Url, "show:s1", 0, nowMs)
        cache.recordCached(s1[1].mp3Url, "show:s1", 1, nowMs)
        cache.recordCached(s2[0].mp3Url, "show:s2", 0, nowMs)
        cache.recordCached(s3[0].mp3Url, "show:s3", 0, nowMs)

        // 1. Track advance on s1 from index 0 -> 1: s1[0] is no longer current or next
        val afterAdvance = listOf(
            progress("show:s1", trackIndex = 1, updatedAt = 300L),
            progress("show:s2", trackIndex = 0, updatedAt = 200L),
            progress("show:s3", trackIndex = 0, updatedAt = 100L),
        )
        cache.evict(afterAdvance, metadata, AudioQuality.COMPRESSED, nowMs)
        assertFalse(cache.isCached(s1[0].mp3Url))
        assertTrue(cache.isCached(s1[1].mp3Url))

        // 2. s3 drops out of top 3 when s4 becomes more recent
        val afterDropOut = listOf(
            progress("show:s4", trackIndex = 0, updatedAt = 400L),
            progress("show:s1", trackIndex = 1, updatedAt = 300L),
            progress("show:s2", trackIndex = 0, updatedAt = 200L),
            progress("show:s3", trackIndex = 0, updatedAt = 100L),
        )
        cache.evict(afterDropOut, metadata, AudioQuality.COMPRESSED, nowMs)
        assertFalse(cache.isCached(s3[0].mp3Url))
        assertTrue(cache.isCached(s2[0].mp3Url))

        // 3. s2 finishes
        val afterFinish = listOf(
            progress("show:s4", trackIndex = 0, updatedAt = 400L),
            progress("show:s1", trackIndex = 1, updatedAt = 300L),
            progress("show:s2", trackIndex = 0, updatedAt = 200L, finished = true),
        )
        cache.evict(afterFinish, metadata, AudioQuality.COMPRESSED, nowMs)
        assertFalse(cache.isCached(s2[0].mp3Url))
        assertTrue(cache.isCached(s1[1].mp3Url))
    }

    @Test
    fun cacheMissFallsBackToUpstreamStreaming() {
        val payload = "streamed-audio-bytes-12345".toByteArray()
        val url = server.url("/stream/miss.mp3").toString()
        server.enqueue(MockResponse().setBody(okio.Buffer().write(payload)))

        val ds = cache.dataSourceFactory(context, DefaultHttpDataSource.Factory()).createDataSource()
        val spec = DataSpec(Uri.parse(url))
        val length = ds.open(spec)
        val buffer = ByteArray(payload.size)
        var totalRead = 0
        while (totalRead < payload.size) {
            val read = ds.read(buffer, totalRead, payload.size - totalRead)
            if (read == -1) break
            totalRead += read
        }
        ds.close()

        assertEquals(payload.size.toLong(), length)
        assertEquals(payload.size, totalRead)
        assertEquals(String(payload), String(buffer))
        assertEquals(1, server.requestCount)
        assertTrue(cache.isCached(url))
    }

    @Test
    fun streamingBeyondMaxCacheBytesEvictsOldestAtWriteTimeWithoutPrefetchWorker() {
        val ceiling = 110L
        val boundedDir = File(context.cacheDir, "audio-cache-bounded-${System.nanoTime()}").apply { mkdirs() }
        val boundedDb = StandaloneDatabaseProvider(context)
        val boundedCache = AudioCache(boundedDir, boundedDb, maxCacheBytes = ceiling) { nowMs }
        try {
            val urls = (0 until 3).map { i -> server.url("/bounded/track-$i.flac").toString() }
            val chunk = ByteArray(50) { ('a'.code + it % 26).toByte() }
            for (url in urls) {
                server.enqueue(MockResponse().setBody(okio.Buffer().write(chunk)))
                val ds = boundedCache.dataSourceFactory(context, DefaultHttpDataSource.Factory()).createDataSource()
                val spec = DataSpec(Uri.parse(url))
                ds.open(spec)
                val buf = ByteArray(chunk.size)
                var readTotal = 0
                while (readTotal < chunk.size) {
                    val n = ds.read(buf, readTotal, chunk.size - readTotal)
                    if (n == -1) break
                    readTotal += n
                }
                ds.close()
                assertEquals(chunk.size, readTotal)
            }

            assertTrue(
                "Expected cacheSpace (${boundedCache.simpleCache.cacheSpace}) <= $ceiling",
                boundedCache.simpleCache.cacheSpace <= ceiling,
            )
            assertFalse("Oldest streamed entry should be evicted", boundedCache.isCached(urls[0]))
            assertTrue("Newest streamed entry should remain cached", boundedCache.isCached(urls[2]))
        } finally {
            boundedCache.release()
            boundedDir.deleteRecursively()
        }
    }
}
