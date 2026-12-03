import Foundation

/// The idle rule (D362), shared by both clients and pure so it can be unit-tested without a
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
}
