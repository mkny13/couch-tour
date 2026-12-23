import Combine
import CouchTourKit
import Foundation
import Network

/// `URLSession.downloadTask` behind the kit's `AudioDownloader` seam. The temp file URL a
/// download delegate receives is deleted when the callback returns, so it is moved to a path
/// we own before handing back.
struct URLSessionAudioDownloader: AudioDownloader {
    func download(_ url: URL) async throws -> URL {
        let (temp, response) = try await URLSession.shared.download(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: temp)
            throw URLError(.badServerResponse)
        }
        let owned = FileManager.default.temporaryDirectory.appendingPathComponent("couchtour-audio-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: temp, to: owned)
        return owned
    }
}

/// Keeps `AudioCache` filled with the current + next track of the 3 most recent in-progress
/// shows (#965, part of #961). Triggered on forced progress saves (pause, quit, track change),
/// launch after `startupRestored`, and sync pulls — never on the 5-second periodic write.
/// One download at a time; repeated triggers while a pass runs coalesce into one re-run.
///
/// Skips while the network path is expensive (hotspot / cellular tether): the cache is a
/// convenience, so it never spends metered data. Purge still runs.
@MainActor
final class AudioPrefetcher {
    private let cache: AudioCache
    private let resumeCache: ResumeCache
    private let progressStore: ProgressStore?
    private let playbackSettings: PlaybackSettings
    private let startupGate: StartupGate
    private let fetcher: @Sendable (PlaybackProgress) async throws -> ShowDetail
    private let downloader: AudioDownloader
    private let monitor = NWPathMonitor()
    private var expensive = false
    private var running = false
    private var rerun = false
    private var syncObservation: AnyCancellable?

    init(
        cache: AudioCache, resumeCache: ResumeCache, progressStore: ProgressStore?,
        playbackSettings: PlaybackSettings, syncSession: SyncSession, startupGate: StartupGate,
        fetcher: @escaping @Sendable (PlaybackProgress) async throws -> ShowDetail,
        downloader: AudioDownloader = URLSessionAudioDownloader()
    ) {
        self.cache = cache
        self.resumeCache = resumeCache
        self.progressStore = progressStore
        self.playbackSettings = playbackSettings
        self.startupGate = startupGate
        self.fetcher = fetcher
        self.downloader = downloader
        monitor.pathUpdateHandler = { [weak self] path in
            let isExpensive = path.isExpensive
            Task { @MainActor in self?.expensive = isExpensive }
        }
        monitor.start(queue: DispatchQueue(label: "dev.mike.couchtour.audioprefetch.path"))
        // A sync pull that brings in another device's in-progress show: prefetch it too.
        syncObservation = syncSession.$lastPulledProgress
            .compactMap { $0 }
            .sink { [weak self] _ in Task { @MainActor in self?.trigger() } }
    }

    deinit { monitor.cancel() }

    /// Launch trigger. Waits for the startup restore so Now Playing is never delayed by it.
    func startAfterRestore() {
        Task { [startupGate] in
            await startupGate.wait()
            self.trigger()
        }
    }

    func trigger() {
        guard progressStore != nil else { return }
        if running { rerun = true; return }
        running = true
        Task {
            repeat {
                rerun = false
                await pass()
            } while rerun
            running = false
        }
    }

    private func pass() async {
        guard let store = progressStore, let rows = try? store.inProgress() else { return }
        let quality = playbackSettings.audioQuality
        let top = rows.filter { !$0.dismissed && !$0.finished }
            .sorted { $0.updatedAt > $1.updatedAt }.prefix(AudioCache.maxShows)
        var metadata: [String: [PlayableTrack]] = [:]
        for row in top {
            if let detail = resumeCache.load(queueKey: row.queueKey) {
                metadata[row.queueKey] = detail.tracks
            } else if !expensive, let detail = try? await fetcher(row) {
                // A pulled show this device never opened: fetch its track list once so the
                // desired URLs are known. `put` also seeds the #963 restore-first cache.
                resumeCache.put(detail, queueKey: row.queueKey, inProgress: rows)
                metadata[row.queueKey] = detail.tracks
            }
        }
        let desired = cache.desiredEntries(
            progress: rows, metadata: metadata, quality: quality, skipFiller: playbackSettings.skipFiller)
        cache.purge(keeping: desired)
        guard !expensive else { return }
        await cache.prefetch(desired, downloader: downloader)
        // Re-purge: the show may have advanced or finished while files were downloading.
        if let fresh = try? store.inProgress() {
            cache.purge(keeping: cache.desiredEntries(
                progress: fresh, metadata: metadata, quality: quality, skipFiller: playbackSettings.skipFiller))
        }
    }
}
