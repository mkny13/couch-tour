import Foundation

/// The idle rule (D364), shared by both clients and pure so it can be unit-tested without a
/// real player.
///
/// When a sync pull writes newer progress into the local store, Home's In Progress list
/// updates, but the Now Playing surface must only be refreshed when the local player is idle.
/// While the user is actively playing locally, sync never yanks playback.
///
/// - Parameter playerIsPlaying: whether the local player is actively playing
///   (`isPlaying` on macOS, `playWhenReady`/`isPlaying` on Android).
/// - Parameter remoteUpdatedAt: the pulled row's `updatedAt`.
/// - Parameter loadedQueueUpdatedAt: the currently-loaded queue's row `updatedAt`, or zero
///   when no queue is loaded (any pulled row is then treated as newer).
public enum NowPlayingSyncPolicy {
    public static func shouldApply(
        playerIsPlaying: Bool,
        remoteUpdatedAt: Int64,
        loadedQueueUpdatedAt: Int64
    ) -> Bool {
        // Never yank active playback.
        guard !playerIsPlaying else { return false }
        // No queue loaded, or the pulled row is newer than the loaded queue's row.
        return loadedQueueUpdatedAt == 0 || remoteUpdatedAt > loadedQueueUpdatedAt
    }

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
        guard shouldApply(playerIsPlaying: playerIsActive, remoteUpdatedAt: remote.updatedAt, loadedQueueUpdatedAt: 0)
        else { return false }
        guard loadedQueueKey == remote.queueKey else { return true }
        guard loadedTrackIndex == remote.trackIndex else { return true }
        return abs(loadedPositionMs - remote.positionMs) > positionToleranceMs
    }
}
