package dev.mike.couchtour

import android.app.Application
import android.content.ComponentName
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.session.MediaController
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowLooper

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class CompareSourcesTest {

    @Test
    fun `CompareSourcesState round trips the original queue and play state`() {
        val q1 = MediaItem.Builder().setMediaId("q1").build()
        val q2 = MediaItem.Builder().setMediaId("q2").build()
        val originalQueue = listOf(q1, q2)

        val detail = ShowDetail(
            summary = ShowSummary(artist = PHISH, date = "1997-11-17", venue = "McNichols", location = null, tourName = null),
            recording = RecordingRef("r1", "SBD")
        )

        val state = CompareSourcesState(
            detail = detail,
            activeRecordingId = "r1",
            isComparing = true,
            originalQueue = originalQueue,
            originalTrackIndex = 1,
            originalPositionMs = 15000L,
            originalPlayWhenReady = true,
            comparisonItems = mapOf("r1" to q1, "r2" to q2)
        )

        assertEquals("r1", state.activeRecordingId)
        assertTrue(state.isComparing)
        assertEquals(2, state.originalQueue.size)
        assertEquals(1, state.originalTrackIndex)
        assertEquals(15000L, state.originalPositionMs)
        assertTrue(state.originalPlayWhenReady)
        assertEquals(2, state.comparisonItems.size)
    }

    @Test
    fun `SNIPPET_MS is exactly 15 seconds`() {
        assertEquals(15_000L, SNIPPET_MS)
    }

    @Test
    fun `comparing tapes does not overwrite saved progress or create row for alternate tape, and resumes saving on exit`() {
        val servers = CatalogServers(
            relisten = mapOf(
                "/v3/artists" to """[{"uuid":"a-1","name":"Widespread Panic","slug":"widespread-panic","show_count":100}]""",
                "/v2/artists/widespread-panic/shows/2000-05-06" to """{
                    "id":1001,"display_date":"2000-05-06",
                    "sources":[
                        {
                            "id":2001,"uuid":"src-1234",
                            "sets":[{
                                "index":1,"name":"Set 1",
                                "tracks":[
                                    {"uuid":"t-3001","title":"Chilly Water","duration":400,"mp3_url":"https://example.invalid/rec1-1.mp3"},
                                    {"uuid":"t-3002","title":"Space Wrangler","duration":500,"mp3_url":"https://example.invalid/rec1-2.mp3"},
                                    {"uuid":"t-3003","title":"Pigeons","duration":600,"mp3_url":"https://example.invalid/rec1-3.mp3"}
                                ]
                            }]
                        },
                        {
                            "id":2002,"uuid":"src-5678",
                            "sets":[{
                                "index":1,"name":"Set 1",
                                "tracks":[
                                    {"uuid":"t-4001","title":"Chilly Water","duration":400,"mp3_url":"https://example.invalid/rec2-1.mp3"},
                                    {"uuid":"t-4002","title":"Space Wrangler","duration":500,"mp3_url":"https://example.invalid/rec2-2.mp3"},
                                    {"uuid":"t-4003","title":"Pigeons","duration":600,"mp3_url":"https://example.invalid/rec2-3.mp3"}
                                ]
                            }]
                        }
                    ]
                }""",
            ),
        )
        servers.start()
        val app = ApplicationProvider.getApplicationContext<Application>()
        shadowOf(app).declareComponentUnbindable(ComponentName(app, PlaybackService::class.java))
        val serviceController = Robolectric.buildService(PlaybackService::class.java).create()
        val service = serviceController.get()
        val future = MediaController.Builder(app, service.session!!.token).buildAsync()
        shadowOf(Looper.getMainLooper()).idle()
        val controller = future.get()

        try {
            val artist = ArtistRef(Backend.RELISTEN, "widespread-panic", "Widespread Panic")
            val primaryKey = recordingQueueKey(artist.id, "2000-05-06", "src-1234")
            val alternateKey = recordingQueueKey(artist.id, "2000-05-06", "src-5678")
            val dao = PhishInDb.get(app).progressDao()

            val detail = ShowDetail(
                summary = ShowSummary(artist = artist, date = "2000-05-06", venue = "Oak Mountain", location = null, tourName = null),
                recording = RecordingRef("src-1234", "SBD"),
                alternates = listOf(RecordingRef("src-5678", "AUD")),
                tracks = listOf(
                    PlayableTrack("t-3001", "Chilly Water", "Set 1", 1, 400_000L, "https://example.invalid/rec1-1.mp3"),
                    PlayableTrack("t-3002", "Space Wrangler", "Set 1", 2, 500_000L, "https://example.invalid/rec1-2.mp3"),
                    PlayableTrack("t-3003", "Pigeons", "Set 1", 3, 600_000L, "https://example.invalid/rec1-3.mp3"),
                ),
            )

            val saved = Progress(
                queueKey = primaryKey,
                title = "2000-05-06",
                subtitle = "Oak Mountain",
                artUrl = null,
                trackIndex = 2,
                positionMs = 60_000L,
                trackTitle = "Pigeons",
                updatedAt = 1_000L,
                artist = "Widespread Panic",
            )
            runBlocking { dao.put(saved) }

            val vm = PlayerViewModel(app)
            vm.attach(controller)
            vm.playRecording(detail, startIndex = 2, startPositionMs = 60_000L, isResume = false, autoplay = false)

            val queueDeadline = System.currentTimeMillis() + 5_000
            while ((controller.mediaItemCount == 0 || vm.state.value.trackTitle != "Pigeons") && System.currentTimeMillis() < queueDeadline) {
                Thread.sleep(20)
                ShadowLooper.runUiThreadTasksIncludingDelayedTasks()
                shadowOf(Looper.getMainLooper()).idle()
            }
            assertEquals(3, controller.mediaItemCount)
            assertEquals("Pigeons", vm.state.value.trackTitle)

            // Re-seed exact saved row before entering compare mode so updatedAt/position are known.
            runBlocking { dao.put(saved) }

            vm.enterCompareSourcesMode(detail)
            val compareDeadline = System.currentTimeMillis() + 5_000
            while ((vm.compareState.value?.comparisonItems?.size ?: 0) < 2 && System.currentTimeMillis() < compareDeadline) {
                Thread.sleep(20)
                shadowOf(Looper.getMainLooper()).idle()
            }
            assertEquals(2, vm.compareState.value?.comparisonItems?.size)

            // Switch to alternate tape and back, triggering saveNow() each time.
            vm.switchComparisonSource("src-5678")
            shadowOf(Looper.getMainLooper()).idle()
            service.saveNow(enqueuePrefetch = false)
            ShadowLooper.runUiThreadTasksIncludingDelayedTasks()
            shadowOf(Looper.getMainLooper()).idle()

            vm.switchComparisonSource("src-1234")
            shadowOf(Looper.getMainLooper()).idle()
            service.saveNow(enqueuePrefetch = false)
            ShadowLooper.runUiThreadTasksIncludingDelayedTasks()
            shadowOf(Looper.getMainLooper()).idle()

            val afterCompare = runBlocking { dao.get(primaryKey) }
            assertNotNull("Original progress row should still exist", afterCompare)
            assertEquals(2, afterCompare!!.trackIndex)
            assertEquals(60_000L, afterCompare.positionMs)
            assertEquals("Pigeons", afterCompare.trackTitle)
            assertEquals(1_000L, afterCompare.updatedAt)

            assertNull("Alternate tape should not have a progress row", runBlocking { dao.get(alternateKey) })

            // Exit compare mode and verify normal progress saving resumes.
            vm.exitCompareSourcesMode()
            shadowOf(Looper.getMainLooper()).idle()
            assertNull(vm.compareState.value)

            controller.seekTo(2, 75_000L)
            shadowOf(Looper.getMainLooper()).idle()
            service.saveNow(enqueuePrefetch = false)

            val saveDeadline = System.currentTimeMillis() + 5_000
            var afterExit = runBlocking { dao.get(primaryKey) }
            while ((afterExit?.positionMs ?: 0L) != 75_000L && System.currentTimeMillis() < saveDeadline) {
                Thread.sleep(20)
                ShadowLooper.runUiThreadTasksIncludingDelayedTasks()
                shadowOf(Looper.getMainLooper()).idle()
                afterExit = runBlocking { dao.get(primaryKey) }
            }
            assertNotNull(afterExit)
            assertEquals(2, afterExit!!.trackIndex)
            assertEquals(75_000L, afterExit.positionMs)
            assertEquals("Pigeons", afterExit.trackTitle)
        } finally {
            controller.release()
            serviceController.destroy()
            servers.shutdown()
        }
    }
}
