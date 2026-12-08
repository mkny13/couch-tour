package dev.mike.couchtour

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The show view's "now playing" row matcher (#968). */
class PlayerIsCurrentTrackTest {
    @Test
    fun matchesByTrackIdNotQueueIndex() {
        // Queue index 2 because filler/unplayable tracks were dropped; the row is the 4th track.
        val state = PlayerState(trackIndex = 2, trackId = "42", backend = Backend.PHISHIN.id)
        assertTrue(state.isCurrentTrack(Backend.PHISHIN, "42"))
        assertFalse(state.isCurrentTrack(Backend.PHISHIN, "41"))
    }

    @Test
    fun sameIdOnOtherBackendIsNotCurrent() {
        val state = PlayerState(trackId = "42", backend = Backend.RELISTEN.id)
        assertFalse(state.isCurrentTrack(Backend.PHISHIN, "42"))
        assertTrue(state.isCurrentTrack(Backend.RELISTEN, "42"))
    }

    @Test
    fun nothingLoadedMatchesNothing() {
        assertFalse(PlayerState().isCurrentTrack(Backend.RELISTEN, "42"))
    }
}
