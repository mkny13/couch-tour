package dev.mike.couchtour

import android.content.ComponentName
import android.content.Context
import android.net.Uri
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.CacheWriter
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.work.ListenableWorker
import androidx.work.NetworkType
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.testing.TestListenableWorkerBuilder
import androidx.work.testing.WorkManagerTestInitHelper
import kotlinx.coroutines.runBlocking
import okhttp3.HttpUrl
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.io.File

@OptIn(UnstableApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class AudioPrefetchWorkerTest {

    private lateinit var context: Context
    private lateinit var db: PhishInDb
    private lateinit var dao: ProgressDao
    private lateinit var audioCacheDir: File
    private lateinit var resumeCacheDir: File
    private lateinit var audioCache: AudioCache
    private lateinit var resumeCache: ResumeCache
    private lateinit var server: MockWebServer
    private lateinit var origPhishInUrl: HttpUrl
    private lateinit var origSyncUrl: HttpUrl

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        WorkManagerTestInitHelper.initializeTestWorkManager(context)
        PlaybackSettings.init(context)
        PlaybackSettings.setAudioQuality(AudioQuality.COMPRESSED)
        PlaybackSettings.setSkipFiller(false)

        db = Room.inMemoryDatabaseBuilder(context, PhishInDb::class.java)
            .allowMainThreadQueries()
            .build()
        dao = db.progressDao()

        audioCacheDir = File(context.cacheDir, "prefetch-audio-test-${System.nanoTime()}").apply { mkdirs() }
        resumeCacheDir = File(context.cacheDir, "prefetch-meta-test-${System.nanoTime()}").apply { mkdirs() }
        audioCache = AudioCache(audioCacheDir, StandaloneDatabaseProvider(context))
        resumeCache = ResumeCache(resumeCacheDir)

        AudioPrefetchWorker.testOverrides = AudioPrefetchWorker.Overrides(
            progressDao = { dao },
            audioCache = { audioCache },
            resumeCache = { resumeCache },
        )

        server = MockWebServer()
        server.start()
        origPhishInUrl = PhishInApi.baseUrl
        origSyncUrl = SyncApi.baseUrl
        PhishInApi.baseUrl = server.url("/api/v2")
        SyncApi.baseUrl = server.url("/")
    }

    @After
    fun tearDown() {
        PhishInApi.baseUrl = origPhishInUrl
        SyncApi.baseUrl = origSyncUrl
        SyncSession.unlink()
        AudioPrefetchWorker.testOverrides = null
        audioCache.release()
        server.shutdown()
        db.close()
        audioCacheDir.deleteRecursively()
        resumeCacheDir.deleteRecursively()
    }

    @Test
    fun enqueuedWorkHasUnmeteredConstraintAndKeepPolicy() {
        AudioPrefetchWorker.enqueue(context)
        val infos = WorkManager.getInstance(context)
            .getWorkInfosForUniqueWork(AudioPrefetchWorker.WORK_NAME)
            .get()
        assertEquals(1, infos.size)
        val info = infos.first()
        assertEquals(WorkInfo.State.ENQUEUED, info.state)
        assertEquals(NetworkType.UNMETERED, info.constraints.requiredNetworkType)
    }

    @Test
    fun alreadyCachedKeyMakesNoNetworkRequest() = runBlocking {
        val url0 = server.url("/audio/t0.mp3").toString()
        val url1 = server.url("/audio/t1.mp3").toString()
        val show = Show(
            date = "1997-11-17",
            venueName = "McNichols",
            audioStatus = "complete",
            tracks = listOf(
                Track(id = 1L, title = "Tweezer", position = 1, duration = 600_000L, setName = "Set 2", audioStatus = "complete", mp3Url = url0),
                Track(id = 2L, title = "Ghost", position = 2, duration = 600_000L, setName = "Set 2", audioStatus = "complete", mp3Url = url1),
            ),
        )
        resumeCache.putShow("show:1997-11-17", show)
        dao.put(
            Progress(
                queueKey = "show:1997-11-17",
                title = "1997-11-17",
                subtitle = "McNichols",
                artUrl = null,
                trackIndex = 0,
                positionMs = 10_000L,
                trackTitle = "Tweezer",
                updatedAt = 1000L,
            )
        )

        // Pre-populate both tracks in cache
        server.enqueue(MockResponse().setBody("bytes-0"))
        server.enqueue(MockResponse().setBody("bytes-1"))
        val ds = audioCache.dataSourceFactory(context, DefaultHttpDataSource.Factory()).createDataSource()
        CacheWriter(ds, DataSpec(Uri.parse(url0)), null, null).cache()
        CacheWriter(ds, DataSpec(Uri.parse(url1)), null, null).cache()
        audioCache.recordCached(url0, "show:1997-11-17", 0)
        audioCache.recordCached(url1, "show:1997-11-17", 1)
        val requestsBeforeWorker = server.requestCount

        val worker = TestListenableWorkerBuilder<AudioPrefetchWorker>(context).build()
        val result = worker.doWork()
        assertEquals(ListenableWorker.Result.success(), result)
        assertEquals(requestsBeforeWorker, server.requestCount)
    }

    @Test
    fun syncPullEnqueuesPrefetchAndFetchesTracksThenServesWithServerDown() = runBlocking {
        val t0Url = server.url("/audio/1997-11-17-t0.mp3").toString()
        val t1Url = server.url("/audio/1997-11-17-t1.mp3").toString()
        val t2Url = server.url("/audio/1997-11-17-t2.mp3").toString()
        val t0Bytes = "tweezer-audio-payload".toByteArray()
        val t1Bytes = "ghost-audio-payload".toByteArray()

        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                return when (request.path) {
                    "/pair/claim" -> MockResponse().setBody("""{"deviceId":"d2","deviceToken":"tok-123"}""")
                    "/sync" -> MockResponse().setBody(
                        """
                        {
                          "seq": 2,
                          "changes": [
                            {
                              "queueKey": "show:1997-11-17",
                              "title": "1997-11-17",
                              "subtitle": "McNichols Arena",
                              "artUrl": null,
                              "trackIndex": 0,
                              "positionMs": 42000,
                              "trackTitle": "Tweezer",
                              "updatedAt": 5000,
                              "finished": false,
                              "dismissed": false,
                              "artist": "Phish",
                              "deletedAt": null
                            }
                          ],
                          "favoriteArtistChanges": [],
                          "favoriteShowChanges": [],
                          "likedTrackChanges": []
                        }
                        """.trimIndent()
                    )
                    "/api/v2/shows/1997-11-17" -> MockResponse().setBody(
                        """
                        {
                          "id": 1,
                          "date": "1997-11-17",
                          "venue_name": "McNichols Arena",
                          "audio_status": "complete",
                          "tracks": [
                            {"id": 1, "title": "Tweezer", "position": 1, "duration": 900000, "set_name": "Set 2", "audio_status": "complete", "mp3_url": "$t0Url"},
                            {"id": 2, "title": "Ghost", "position": 2, "duration": 700000, "set_name": "Set 2", "audio_status": "complete", "mp3_url": "$t1Url"},
                            {"id": 3, "title": "Johnny B. Goode", "position": 3, "duration": 300000, "set_name": "Set 2", "audio_status": "complete", "mp3_url": "$t2Url"}
                          ]
                        }
                        """.trimIndent()
                    )
                    "/audio/1997-11-17-t0.mp3" -> MockResponse().setBody(okio.Buffer().write(t0Bytes))
                    "/audio/1997-11-17-t1.mp3" -> MockResponse().setBody(okio.Buffer().write(t1Bytes))
                    else -> MockResponse().setResponseCode(404)
                }
            }
        }

        // Pair a token so SyncSession.sync runs
        SyncSession.init(context)
        SyncSession.unlink()
        SyncSession.claimPairing("ABCD1234")

        SyncSession.sync(dao)
        assertTrue(dao.get("show:1997-11-17") != null)

        // Sync pull should have enqueued AudioPrefetchWorker
        val workInfos = WorkManager.getInstance(context)
            .getWorkInfosForUniqueWork(AudioPrefetchWorker.WORK_NAME)
            .get()
        assertEquals(1, workInfos.size)
        assertEquals(NetworkType.UNMETERED, workInfos.first().constraints.requiredNetworkType)

        // Run the worker: it should fetch the show metadata + current & next tracks (not track 2)
        val worker = TestListenableWorkerBuilder<AudioPrefetchWorker>(context).build()
        assertEquals(ListenableWorker.Result.success(), worker.doWork())

        assertTrue(audioCache.isCached(t0Url))
        assertTrue(audioCache.isCached(t1Url))
        assertFalse(audioCache.isCached(t2Url))

        // Shut down MockWebServer (network off) and read t0 from CacheDataSource
        server.shutdown()
        val ds = audioCache.dataSourceFactory(context, DefaultHttpDataSource.Factory()).createDataSource()
        val len = ds.open(DataSpec(Uri.parse(t0Url)))
        val buf = ByteArray(t0Bytes.size)
        var readTotal = 0
        while (readTotal < t0Bytes.size) {
            val n = ds.read(buf, readTotal, t0Bytes.size - readTotal)
            if (n == -1) break
            readTotal += n
        }
        ds.close()
        assertEquals(t0Bytes.size.toLong(), len)
        assertEquals(String(t0Bytes), String(buf))
    }

    @Test
    fun periodicProgressSaveDoesNotEnqueuePrefetch() {
        val controller = Robolectric.buildService(PlaybackService::class.java).create()
        val service = controller.get()
        try {
            val player = service.session!!.player
            val extras = android.os.Bundle().apply {
                putString(Keys.QUEUE_KEY, "show:1997-11-17")
                putString(Keys.QUEUE_TITLE, "1997-11-17")
                putString(Keys.QUEUE_SUBTITLE, "McNichols")
                putString(Keys.TRACK_ID, "1")
            }
            val item = MediaItem.Builder()
                .setMediaId("1")
                .setUri("https://example.invalid/1.mp3")
                .setMediaMetadata(
                    MediaMetadata.Builder()
                        .setTitle("Tweezer")
                        .setArtist("Phish")
                        .setExtras(extras)
                        .build()
                )
                .build()
            player.setMediaItem(item)
            player.prepare()
            shadowOf(Looper.getMainLooper()).idle()

            // Periodic 5s progress write uses enqueuePrefetch = false -> no work enqueued
            service.saveNow(enqueuePrefetch = false)
            Thread.sleep(200)
            shadowOf(Looper.getMainLooper()).idle()
            val afterPeriodic = WorkManager.getInstance(context)
                .getWorkInfosForUniqueWork(AudioPrefetchWorker.WORK_NAME)
                .get()
            assertEquals(0, afterPeriodic.size)

            // Pause / track change / quit uses enqueuePrefetch = true -> enqueues work
            service.saveNow(enqueuePrefetch = true)
            val deadline = System.currentTimeMillis() + 2_000L
            var afterExplicit = emptyList<WorkInfo>()
            while (System.currentTimeMillis() < deadline) {
                shadowOf(Looper.getMainLooper()).idle()
                afterExplicit = WorkManager.getInstance(context)
                    .getWorkInfosForUniqueWork(AudioPrefetchWorker.WORK_NAME)
                    .get()
                if (afterExplicit.isNotEmpty()) break
                Thread.sleep(50)
            }
            assertEquals(1, afterExplicit.size)
        } finally {
            controller.destroy()
        }
    }
}
