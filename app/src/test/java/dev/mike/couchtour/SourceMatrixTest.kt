package dev.mike.couchtour

import android.os.Bundle
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Parameterized multi-source matrix gate (#1231, from audit #1225).
 *
 * Exercises all 5 queue/track source combinations (`phish.in`, `relisten`, `archive:`, `m3u:`,
 * and mixed-backend `local-playlist:`) across like-target routing, leveling-key isolation, and
 * Now Playing route/identity resolution so non-default sources cannot silently fall through.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SourceMatrixTest {

    private data class MatrixCase(
        val name: String,
        val queueKey: String,
        val expectedQueueKind: QueueKind,
        val queueBackend: String,
        val trackId: String,
        val expectedLikeTarget: LikeTarget,
        val expectedLevelingKey: String?,
        val expectPerTrackLeveling: Boolean,
        val expectedArtistRef: ArtistRef?,
        val expectedRoute: String?,
    )

    private val m3uUrl = "https://example.com/mix.m3u"
    private val m3uKey = m3uQueueKey(m3uUrl)
    private val archiveId = "stnickspicks2024.flac16"
    private val archiveTrackId = "archive:$archiveId/stnickspicks2024s1t04.mp3"
    private val m3uTrackId = "$m3uKey/0"

    private val phishInShowDate = "2023-07-14"
    private val relistenArtist = "grateful-dead"
    private val relistenDate = "1977-05-08"
    private val relistenSourceId = "gd77-05-08.sbd"
    private val relistenQueueKey = recordingQueueKey(relistenArtist, relistenDate, relistenSourceId)

    private val matrix: List<MatrixCase> = listOf(
        MatrixCase(
            name = "phish.in",
            queueKey = showQueueKey(phishInShowDate),
            expectedQueueKind = QueueKind.SHOW,
            queueBackend = Backend.PHISHIN.id,
            trackId = "12345",
            expectedLikeTarget = LikeTarget.PhishIn,
            expectedLevelingKey = showQueueKey(phishInShowDate),
            expectPerTrackLeveling = false,
            expectedArtistRef = PHISH,
            expectedRoute = "show/$phishInShowDate",
        ),
        MatrixCase(
            name = "relisten",
            queueKey = relistenQueueKey,
            expectedQueueKind = QueueKind.RECORDING,
            queueBackend = Backend.RELISTEN.id,
            trackId = "6f1c9a2e-0000-4000-8000-000000000001",
            expectedLikeTarget = LikeTarget.Relisten,
            expectedLevelingKey = relistenQueueKey,
            expectPerTrackLeveling = false,
            expectedArtistRef = ArtistRef(Backend.RELISTEN, relistenArtist, "Grateful Dead"),
            expectedRoute = "recording/relisten/$relistenArtist/$relistenDate",
        ),
        MatrixCase(
            name = "archive:",
            queueKey = "archive:$archiveId",
            expectedQueueKind = QueueKind.ARCHIVE,
            queueBackend = Backend.PHISHIN.id,
            trackId = archiveTrackId,
            expectedLikeTarget = LikeTarget.External,
            expectedLevelingKey = archiveTrackId,
            expectPerTrackLeveling = true,
            expectedArtistRef = null,
            expectedRoute = "external?kind=archive&value=$archiveId",
        ),
        MatrixCase(
            name = "m3u:",
            queueKey = m3uKey,
            expectedQueueKind = QueueKind.M3U,
            queueBackend = Backend.PHISHIN.id,
            trackId = m3uTrackId,
            expectedLikeTarget = LikeTarget.External,
            expectedLevelingKey = m3uTrackId,
            expectPerTrackLeveling = true,
            expectedArtistRef = null,
            expectedRoute = "external?kind=m3u&value=https%3A%2F%2Fexample.com%2Fmix.m3u",
        ),
        MatrixCase(
            name = "local-playlist: (phishin track)",
            queueKey = localPlaylistQueueKey("road-trip"),
            expectedQueueKind = QueueKind.LOCAL_PLAYLIST,
            queueBackend = Backend.PHISHIN.id,
            trackId = "98765",
            expectedLikeTarget = LikeTarget.PhishIn,
            expectedLevelingKey = "show:1997-11-17",
            expectPerTrackLeveling = false,
            expectedArtistRef = null,
            expectedRoute = "show/1997-11-17",
        ),
        MatrixCase(
            name = "local-playlist: (relisten track)",
            queueKey = localPlaylistQueueKey("road-trip"),
            expectedQueueKind = QueueKind.LOCAL_PLAYLIST,
            queueBackend = Backend.RELISTEN.id,
            trackId = "a1b2c3d4-0000-4000-8000-000000000002",
            expectedLikeTarget = LikeTarget.Relisten,
            expectedLevelingKey = null,
            expectPerTrackLeveling = false,
            expectedArtistRef = null,
            expectedRoute = "recording/relisten/$relistenArtist/1969-02-27",
        ),
    )

    @Test
    fun `likeTargetFor routes all 5 source combinations without falling back to None`() {
        for (entry in matrix) {
            val actual = likeTargetFor(entry.queueBackend, entry.trackId)
            assertNotEquals("${entry.name}: must not fall back to LikeTarget.None", LikeTarget.None, actual)
            assertEquals("${entry.name}: likeTargetFor mismatch", entry.expectedLikeTarget, actual)
        }
    }

    @Test
    fun `leveling keys and levelingSamplesForKey isolate all 5 source combinations`() {
        val phishTrack = PlayableTrack(
            id = "12345",
            title = "Tweezer",
            durationMs = 600_000L,
            url = "https://phish.in/tweezer.mp3",
            showDate = phishInShowDate,
        )
        val relistenTrack = PlayableTrack(
            id = "6f1c9a2e-0000-4000-8000-000000000001",
            title = "Scarlet Begonias",
            durationMs = 540_000L,
            url = "https://relisten.net/scarlet.mp3",
            showDate = relistenDate,
            recordingId = RecordingId(relistenArtist, relistenDate, relistenSourceId),
        )
        val archiveItems = externalTrackItems(
            queueKey = "archive:$archiveId",
            title = "St. Nick's Picks",
            subtitle = "archive.org",
            tracks = listOf(
                PlayableTrack(
                    id = archiveTrackId,
                    title = "Track 1",
                    position = 0,
                    durationMs = 240_000L,
                    url = "https://archive.org/download/$archiveId/t01.mp3",
                ),
            ),
        )
        val m3uItems = externalTrackItems(
            queueKey = m3uKey,
            title = "Road Mix",
            subtitle = "M3U",
            tracks = listOf(
                PlayableTrack(
                    id = m3uTrackId,
                    title = "Track 0",
                    position = 0,
                    durationMs = 210_000L,
                    url = "https://example.com/0.mp3",
                ),
            ),
        )
        val localItems = localPlaylistTrackItems(
            playlistId = "road-trip",
            name = "Road Trip",
            resolved = listOf(
                ResolvedLocalTrack(
                    id = "98765",
                    title = "Ghost",
                    url = "https://phish.in/ghost.mp3",
                    waveformUrl = null,
                    showDate = "1997-11-17",
                    venueName = "McNichols Arena",
                    artUrl = null,
                    artistName = "Phish",
                    backend = Backend.PHISHIN.id,
                ),
                ResolvedLocalTrack(
                    id = "a1b2c3d4-0000-4000-8000-000000000002",
                    title = "Dark Star",
                    url = "https://relisten.net/darkstar.mp3",
                    waveformUrl = null,
                    showDate = "1969-02-27",
                    venueName = "Fillmore West",
                    artUrl = null,
                    artistName = "Grateful Dead",
                    backend = Backend.RELISTEN.id,
                ),
            ),
        )

        assertEquals(showQueueKey(phishInShowDate), phishTrack.levelingKey)
        assertEquals(relistenQueueKey, relistenTrack.levelingKey)
        assertEquals(archiveTrackId, archiveItems.single().mediaMetadata.extras?.getString(Keys.LEVELING_KEY))
        assertEquals(m3uTrackId, m3uItems.single().mediaMetadata.extras?.getString(Keys.LEVELING_KEY))
        assertEquals("show:1997-11-17", localItems[0].mediaMetadata.extras?.getString(Keys.LEVELING_KEY))
        assertNull(
            "local-playlist Relisten rows without recordingId must keep null levelingKey",
            localItems[1].mediaMetadata.extras?.getString(Keys.LEVELING_KEY),
        )

        val combinedItems = listOf(
            mediaItem(phishTrack.url, phishTrack.levelingKey, phishTrack.durationMs),
            mediaItem(relistenTrack.url, relistenTrack.levelingKey, relistenTrack.durationMs),
        ) + archiveItems + m3uItems + localItems

        val expectedUrlByKey = mapOf(
            showQueueKey(phishInShowDate) to phishTrack.url,
            relistenQueueKey to relistenTrack.url,
            archiveTrackId to "https://archive.org/download/$archiveId/t01.mp3",
            m3uTrackId to "https://example.com/0.mp3",
            "show:1997-11-17" to "https://phish.in/ghost.mp3",
        )

        for (entry in matrix) {
            val key = entry.expectedLevelingKey
            if (key == null) {
                assertTrue(
                    "${entry.name}: null levelingKey must produce no samples",
                    levelingSamplesForKey(null, combinedItems).isEmpty(),
                )
                continue
            }
            assertEquals(
                "${entry.name}: isPerTrackLevelingKey mismatch",
                entry.expectPerTrackLeveling,
                isPerTrackLevelingKey(key),
            )
            val samples = levelingSamplesForKey(key, combinedItems)
            assertEquals("${entry.name}: expected exactly 1 isolated sample", 1, samples.size)
            assertEquals("${entry.name}: sample leaked across sources", expectedUrlByKey.getValue(key), samples.single().url)
        }
    }

    @Test
    fun `Now Playing route and identity resolution cover all 5 source combinations`() {
        for (entry in matrix) {
            val parsed = parseQueueKey(entry.queueKey)
            assertNotNull("${entry.name}: parseQueueKey must not return null", parsed)
            assertEquals("${entry.name}: QueueKind mismatch", entry.expectedQueueKind, parsed!!.kind)

            val actualRoute = when (parsed.kind) {
                QueueKind.SHOW -> showRouteFor(Backend.PHISHIN, "phish", parsed.id)
                QueueKind.RECORDING -> {
                    val artistRef = artistRefForQueue(entry.queueKey, "Grateful Dead")
                    assertEquals("${entry.name}: artistRefForQueue mismatch", entry.expectedArtistRef, artistRef)
                    val rec = parseRecordingId(parsed.id)!!
                    showRouteFor(Backend.RELISTEN, rec.artistSlug, rec.date)
                }
                QueueKind.ARCHIVE -> externalRoute(ExternalSourceRef.Archive(parsed.id))
                QueueKind.M3U -> externalRoute(ExternalSourceRef.M3u(m3uUrl))
                QueueKind.LOCAL_PLAYLIST -> {
                    if (entry.queueBackend == Backend.PHISHIN.id) {
                        showRouteFor(Backend.PHISHIN, "phish", "1997-11-17")
                    } else {
                        showRouteFor(Backend.RELISTEN, relistenArtist, "1969-02-27")
                    }
                }
                else -> null
            }

            assertNotNull("${entry.name}: resolved route must not be null", actualRoute)
            assertFalse("${entry.name}: resolved route must not be blank", actualRoute!!.isBlank())
            assertEquals("${entry.name}: route mismatch", entry.expectedRoute, actualRoute)

            if (parsed.kind == QueueKind.SHOW) {
                assertEquals("${entry.name}: artistRefForQueue mismatch", entry.expectedArtistRef, artistRefForQueue(entry.queueKey, "Phish"))
            }
        }
    }

    private fun mediaItem(url: String, levelingKey: String?, durationMs: Long): MediaItem {
        val extras = Bundle().apply {
            if (levelingKey != null) putString(Keys.LEVELING_KEY, levelingKey)
            putLong(Keys.DURATION_MS, durationMs)
        }
        return MediaItem.Builder()
            .setUri(url)
            .setMediaMetadata(MediaMetadata.Builder().setExtras(extras).build())
            .build()
    }
}
