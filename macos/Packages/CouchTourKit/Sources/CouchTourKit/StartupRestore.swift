import Foundation

/// Where a resume starts. A re-fetched queue (an edited M3U) can shift tracks, so the stored
/// numeric index may now point at a different track; match by title first and only fall back
/// to the clamped index when that track is gone. Prefers the match nearest the stored index so
/// repeated titles resolve to the right occurrence.
public func resumeStartIndex(for progress: PlaybackProgress, in tracks: [PlayableTrack]) -> Int {
    resumeStartIndex(for: progress, titles: tracks.map(\.title))
}

public func resumeStartIndex(for progress: PlaybackProgress, titles: [String]) -> Int {
    guard !titles.isEmpty else { return 0 }
    let matches = titles.indices.filter { titles[$0] == progress.trackTitle }
    if let best = matches.min(by: { abs($0 - progress.trackIndex) < abs($1 - progress.trackIndex) }) {
        return best
    }
    return min(max(progress.trackIndex, 0), titles.count - 1)
}

/// What the startup restore found for the most recent in-progress queue.
public enum StartupRestoreResult: Equatable, Sendable {
    /// Rebuilt from the on-disk cache with no network call.
    case cached(ShowDetail, startIndex: Int, positionMs: Int64)
    /// Cache miss, and the fetch that followed succeeded.
    case fetched(ShowDetail, startIndex: Int, positionMs: Int64)
    /// Cache miss and the fetch failed (offline): only the progress row is known.
    case placeholder(PlaybackProgress)
    /// Nothing in progress to restore.
    case nothing
}

/// Picks the most recent in-progress queue and rebuilds it, cache first. On a hit the fetcher
/// is never called. On a miss `onPlaceholder` publishes the row's own display fields (so the
/// rail isn't empty during the round trip) and the fetch runs *first* — startup's other loads
/// wait on `StartupGate` behind this.
public func startupRestore(
    store: ProgressStore,
    cache: ResumeCache,
    fetcher: @Sendable (PlaybackProgress) async throws -> ShowDetail,
    onPlaceholder: @Sendable (PlaybackProgress) async -> Void
) async -> StartupRestoreResult {
    guard let rows = try? store.inProgress() else { return .nothing }
    // YouTube (and unparseable) rows can't be resumed from history at all.
    guard let row = rows.first(where: {
        parseQueueKey($0.queueKey).map { $0.kind != .youtube && $0.kind != .youtubePlaylist } ?? false
    }) else {
        return .nothing
    }
    if let detail = cache.load(queueKey: row.queueKey), !detail.tracks.isEmpty {
        return .cached(detail, startIndex: resumeStartIndex(for: row, in: detail.tracks), positionMs: row.positionMs)
    }
    await onPlaceholder(row)
    do {
        let detail = try await fetcher(row)
        guard !detail.tracks.isEmpty else { return .placeholder(row) }
        cache.put(detail, queueKey: row.queueKey, inProgress: rows)
        return .fetched(detail, startIndex: resumeStartIndex(for: row, in: detail.tracks), positionMs: row.positionMs)
    } catch {
        return .placeholder(row)
    }
}

/// Background refresh after a cache hit: re-fetch and rewrite the cache file. Never touches
/// the player, so the restored index and position stay put.
public func revalidateResumeCache(
    _ row: PlaybackProgress,
    store: ProgressStore,
    cache: ResumeCache,
    fetcher: @Sendable (PlaybackProgress) async throws -> ShowDetail
) async {
    guard let detail = try? await fetcher(row), !detail.tracks.isEmpty else { return }
    cache.put(detail, queueKey: row.queueKey, inProgress: (try? store.inProgress()) ?? [])
}

/// Holds back the startup loads (sync, favorites, Home discovery, update check, loudness
/// measurement) until the restore has run. Opens exactly once and never closes.
public final class StartupGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public var opened: Bool { lock.lock(); defer { lock.unlock() }; return isOpen }

    public func open() {
        lock.lock()
        isOpen = true
        let pending = waiters
        waiters = []
        lock.unlock()
        pending.forEach { $0.resume() }
    }

    public func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isOpen { lock.unlock(); c.resume() } else { waiters.append(c); lock.unlock() }
        }
    }
}

/// Runs the restore and opens the gate afterwards no matter how it ends — a failed restore
/// must never leave sync and discovery blocked.
public func runStartup(gate: StartupGate, _ restore: () async throws -> Void) async {
    defer { gate.open() }
    do { try await restore() } catch {}
}
