package dev.mike.couchtour

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ResumeCacheTest {

    private lateinit var context: Context
    private lateinit var db: PhishInDb
    private lateinit var dao: ProgressDao
    private lateinit var cacheDir: File
    private var nowMs = 1_000_000_000L

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        db = Room.inMemoryDatabaseBuilder(context, PhishInDb::class.java)
            .allowMainThreadQueries()
            .build()
        dao = db.progressDao()
        cacheDir = File(context.cacheDir, "resume-meta-test-${System.nanoTime()}").apply { mkdirs() }
        nowMs = 1_000_000_000L
    }

    @After
    fun tearDown() {
        if (::db.isInitialized) db.close()
        cacheDir.deleteRecursively()
    }

    private fun sampleShow(date: String) = Show(
        date = date,
        venueName = "McNichols Arena",
        tourName = "Fall 1997",
        audioStatus = "complete",
        tracks = listOf(
            Track(
                id = 1L,
                title = "Tweezer",
                position = 1,
                duration = 900_000L,
                setName = "Set 2",
                audioStatus = "complete",
                mp3Url = "https://example.com/$date/tweezer.mp3",
            )
        ),
    )

    private fun progress(key: String, updatedAt: Long, finished: Boolean = false) = Progress(
        queueKey = key,
        title = key,
        subtitle = "McNichols Arena · Denver, CO",
        artUrl = null,
        trackIndex = 0,
        positionMs = 12_000L,
        trackTitle = "Tweezer",
        updatedAt = updatedAt,
        finished = finished,
        artist = "Phish",
    )

    @Test
    fun `top-3 selection by updatedAt keeps three most recent and evicts older`() = runBlocking {
        val cache = ResumeCache(cacheDir, clock = { nowMs })
        val dates = listOf("1997-11-14", "1997-11-15", "1997-11-16", "1997-11-17")
        dates.forEachIndexed { idx, date ->
            val key = showQueueKey(date)
            dao.put(progress(key, updatedAt = (idx + 1) * 1_000L))
            cache.putShow(key, sampleShow(date))
        }

        cache.prune(dao)

        assertNull(cache.getShow(showQueueKey("1997-11-14")))
        assertFalse(cache.entryFile(showQueueKey("1997-11-14")).exists())
        assertNotNull(cache.getShow(showQueueKey("1997-11-15")))
        assertNotNull(cache.getShow(showQueueKey("1997-11-16")))
        assertNotNull(cache.getShow(showQueueKey("1997-11-17")))
    }

    @Test
    fun `14-day-old entry for still-in-progress show is deleted`() = runBlocking {
        val cache = ResumeCache(cacheDir, clock = { nowMs })
        val key = showQueueKey("1997-11-17")
        dao.put(progress(key, updatedAt = nowMs))
        cache.putShow(key, sampleShow("1997-11-17"))

        assertNotNull(cache.getShow(key))
        assertTrue(cache.entryFile(key).exists())

        nowMs += 14L * 24 * 60 * 60 * 1000L

        assertNull(cache.getShow(key))
        assertFalse(cache.entryFile(key).exists())
    }

    @Test
    fun `entries are evicted on finish`() = runBlocking {
        val cache = ResumeCache(cacheDir, clock = { nowMs })
        val key = showQueueKey("1997-11-17")
        dao.put(progress(key, updatedAt = nowMs))
        cache.putShow(key, sampleShow("1997-11-17"))
        assertNotNull(cache.getShow(key))

        dao.markFinished(key, now = nowMs + 1000L)
        cache.prune(dao)

        assertNull(cache.getShow(key))
        assertFalse(cache.entryFile(key).exists())
    }

    @Test
    fun `entries are evicted when a show drops out of top 3`() = runBlocking {
        val cache = ResumeCache(cacheDir, clock = { nowMs })
        listOf("1997-11-14", "1997-11-15", "1997-11-16").forEachIndexed { idx, date ->
            val key = showQueueKey(date)
            dao.put(progress(key, updatedAt = (idx + 1) * 1_000L))
            cache.putShow(key, sampleShow(date))
        }
        cache.prune(dao)
        assertNotNull(cache.getShow(showQueueKey("1997-11-14")))

        val fourth = showQueueKey("1997-11-17")
        dao.put(progress(fourth, updatedAt = 10_000L))
        cache.putShow(fourth, sampleShow("1997-11-17"))
        cache.prune(dao)

        assertNull(cache.getShow(showQueueKey("1997-11-14")))
        assertFalse(cache.entryFile(showQueueKey("1997-11-14")).exists())
        assertNotNull(cache.getShow(fourth))
    }

    @Test
    fun `YouTube and external-source keys are skipped`() {
        val cache = ResumeCache(cacheDir, clock = { nowMs })
        val ytKey = youtubeProgressKey("dQw4w9WgXcQ")
        val ytListKey = ytlistQueueKey("PLabc123")
        val archiveKey = archiveQueueKey("gd1977-05-08")
        val m3uKey = m3uQueueKey("https://example.com/list.m3u")

        cache.putShow(ytKey, sampleShow("1997-11-17"))
        cache.putShow(ytListKey, sampleShow("1997-11-17"))
        cache.putShow(archiveKey, sampleShow("1997-11-17"))
        cache.putShow(m3uKey, sampleShow("1997-11-17"))

        assertEquals(0, cacheDir.listFiles()?.count { it.name != "index.json" } ?: 0)
        assertNull(cache.getShow(ytKey))
        assertNull(cache.getShow(ytListKey))
        assertNull(cache.getShow(archiveKey))
        assertNull(cache.getShow(m3uKey))
    }

    @Test
    fun `Relisten ShowDetail round-trips via putRecording and getRecording and skips non-recording keys`() {
        val cache = ResumeCache(cacheDir, clock = { nowMs })
        val artist = ArtistRef(
            backend = Backend.RELISTEN,
            id = "grateful-dead",
            name = "Grateful Dead",
            hasSets = true,
            hasMultipleSources = true,
        )
        val recId = RecordingId("grateful-dead", "1977-05-08", "src-1")
        val detail = ShowDetail(
            summary = ShowSummary(
                artist = artist,
                date = "1977-05-08",
                venue = "Barton Hall",
                location = "Ithaca, NY",
            ),
            recording = RecordingRef(
                id = "src-1",
                label = "SBD",
                isSoundboard = true,
                hasFlac = true,
            ),
            tracks = listOf(
                PlayableTrack(
                    id = "t-1",
                    title = "Scarlet Begonias",
                    setName = "Set 2",
                    position = 1,
                    durationMs = 600_000L,
                    url = "https://example.com/scarlet.mp3",
                    flacUrl = "https://example.com/scarlet.flac",
                    showDate = "1977-05-08",
                    venueName = "Barton Hall",
                    recordingId = recId,
                ),
            ),
        )
        val recKey = requireNotNull(detail.queueKey)

        cache.putRecording(recKey, detail)
        assertEquals(detail, cache.getRecording(recKey))

        val showKey = showQueueKey("1997-11-17")
        val ytKey = youtubeProgressKey("dQw4w9WgXcQ")
        cache.putRecording(showKey, detail)
        cache.putRecording(ytKey, detail)
        assertNull(cache.getRecording(showKey))
        assertNull(cache.getRecording(ytKey))
    }
}
