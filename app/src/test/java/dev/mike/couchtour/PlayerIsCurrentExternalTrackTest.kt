package dev.mike.couchtour

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The M3U / archive.org screen's "now playing" row matcher (#971). */
class PlayerIsCurrentExternalTrackTest {
    private val key = "m3u:abc123"

    @Test
    fun matchesTrackInSameQueue() {
        val state = PlayerState(queueKey = key, trackId = "m3u:abc123/2")
        assertTrue(state.isCurrentExternalTrack(key, "m3u:abc123/2"))
        assertFalse(state.isCurrentExternalTrack(key, "m3u:abc123/1"))
    }

    @Test
    fun otherQueueIsNotCurrent() {
        val state = PlayerState(queueKey = "m3u:other", trackId = "m3u:abc123/2")
        assertFalse(state.isCurrentExternalTrack(key, "m3u:abc123/2"))
    }

    @Test
    fun nothingLoadedMatchesNothing() {
        assertFalse(PlayerState().isCurrentExternalTrack(key, "m3u:abc123/2"))
    }
}
