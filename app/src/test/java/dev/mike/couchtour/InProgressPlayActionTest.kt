package dev.mike.couchtour

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The In Progress card's play button (#912): it may only toggle the loaded player when the
 * player already holds what the card shows. A sync can move the card ahead of a paused,
 * earlier sync point on the same queue; tapping Play then has to resume the card's track and
 * position, not unpause the stale one.
 */
class InProgressPlayActionTest {
    private val queueKey = "show:1995-12-31"

    private fun progress(trackIndex: Int = 7, positionMs: Long = 120_000L, trackTitle: String = "It Makes No Difference") =
        Progress(
            queueKey = queueKey,
            title = "1995-12-31",
            subtitle = "Madison Square Garden",
            artUrl = null,
            trackIndex = trackIndex,
            positionMs = positionMs,
            trackTitle = trackTitle,
            updatedAt = 0L,
        )

    private fun player(
        isPlaying: Boolean = false,
        trackIndex: Int = 7,
        positionMs: Long = 120_000L,
        trackTitle: String = "It Makes No Difference",
        key: String? = queueKey,
    ) = PlayerState(
        hasQueue = true,
        isPlaying = isPlaying,
        queueKey = key,
        trackIndex = trackIndex,
        positionMs = positionMs,
        trackTitle = trackTitle,
    )

    @Test
    fun pausedAtEarlierTrackOfSameQueueDoesNotMatch() {
        val stale = player(trackIndex = 3, positionMs = 60_000L, trackTitle = "Burlap Sack and Pumps")
        assertFalse(inProgressMatchesPlayer(stale, progress()))
    }

    @Test
    fun pausedAtSameTrackButStalePositionDoesNotMatch() {
        val stale = player(positionMs = 120_000L - REMOTE_POSITION_TOLERANCE_MS - 1)
        assertFalse(inProgressMatchesPlayer(stale, progress()))
    }

    @Test
    fun pausedWithDifferentTrackTitleDoesNotMatch() {
        assertFalse(inProgressMatchesPlayer(player(trackTitle = "Burlap Sack and Pumps"), progress()))
    }

    @Test
    fun pausedAtMatchingTrackWithinToleranceMatches() {
        val loaded = player(positionMs = 120_000L + REMOTE_POSITION_TOLERANCE_MS)
        assertTrue(inProgressMatchesPlayer(loaded, progress()))
    }

    @Test
    fun emptyProgressTrackTitleSkipsTitleCheck() {
        assertTrue(inProgressMatchesPlayer(player(trackTitle = "Anything"), progress(trackTitle = "")))
    }

    @Test
    fun activelyPlayingSameQueueMatchesEvenAtDifferentTrack() {
        val playing = player(isPlaying = true, trackIndex = 3, positionMs = 0L, trackTitle = "Burlap Sack and Pumps")
        assertTrue(inProgressMatchesPlayer(playing, progress()))
    }

    @Test
    fun differentQueueOrNoQueueNeverMatches() {
        assertFalse(inProgressMatchesPlayer(player(isPlaying = true, key = "show:other"), progress()))
        assertFalse(inProgressMatchesPlayer(player().copy(hasQueue = false), progress()))
    }
}
