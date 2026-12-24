import Foundation

/// The idle rule (D364), shared by both clients and pure so it can be unit-tested without a
/// real player.
///
/// When a sync pull writes newer progress into the local store, Home's In Progress list
/// updates, but the Now Playing surface must only be refreshed when the local player is idle.
/// While the user is actively playing locally, sync never yanks playback.
public enum NowPlayingSyncPolicy {
    /// How far the loaded position may sit from a pulled row's before Now Playing is refreshed.
    public static let positionToleranceMs: Int64 = 3_000

    /// The decision as the players apply it: `remote` is the row Home's In Progress list now
    /// shows first. The player must not be active (playing, or buffering toward play), and
    /// `remote` must say something different from what is loaded. A timestamp comparison
    /// against the loaded queue's stored row can't work: the pull has already overwritten that
    /// row, so for the same show the stamps are equal and a genuinely newer remote position
    /// would be rejected.
    public static func shouldApply(
        playerIsActive: Bool,
        loadedQueueKey: String?,
        loadedTrackIndex: Int?,
        loadedPositionMs: Int64,
        remote: PlaybackProgress
    ) -> Bool {
        // Never yank active playback.
        guard !playerIsActive else { return false }
        guard loadedQueueKey == remote.queueKey else { return true }
        guard loadedTrackIndex == remote.trackIndex else { return true }
        return abs(loadedPositionMs - remote.positionMs) > positionToleranceMs
    }
}
