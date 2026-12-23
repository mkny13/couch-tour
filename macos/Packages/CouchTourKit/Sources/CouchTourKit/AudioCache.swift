import CryptoKit
import Foundation

/// Fetches a remote audio file into a temp file the cache then adopts. A protocol so tests
/// never touch the network; the app's implementation wraps `URLSession.downloadTask`.
public protocol AudioDownloader: Sendable {
    func download(_ url: URL) async throws -> URL
}

/// A track the cache wants on disk: the stream URL it replaces plus where it came from.
public struct AudioCacheTarget: Equatable, Sendable {
    public let url: URL
    public let queueKey: String
    public let trackIndex: Int

    public init(url: URL, queueKey: String, trackIndex: Int) {
        self.url = url
        self.queueKey = queueKey
        self.trackIndex = trackIndex
    }
}

/// Small invisible audio cache for resuming the few most recent in-progress shows (#965,
/// part of #961). Not offline downloads (D8): only the current and next track of the 3 most
/// recently played in-progress queues, dropped 14 days after caching.
///
/// Streamed bytes are never written here on macOS — AVPlayer has no simple tee — so every
/// file arrives via prefetch. Files live under Caches, so the OS may discard them; a missing
/// file is just a miss and the player streams as before.
public final class AudioCache: @unchecked Sendable {
    public static let maxShows = 3
    public static let maxAgeMs: Int64 = 14 * 24 * 60 * 60 * 1000

    public struct Entry: Codable, Equatable, Sendable {
        public var url: String
        public var queueKey: String
        public var trackIndex: Int
        public var cachedAt: Int64
        public var fileName: String
        public var complete: Bool
    }

    private let directory: URL
    private let now: @Sendable () -> Date
    private let lock = NSLock()

    /// `~/Library/Caches/<dirName>/audio`. The beta passes its own name so it never evicts
    /// the regular app's files.
    public static func defaultDirectory(cachesDirName: String = "dev.mike.couchtour") -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(cachesDirName, isDirectory: true)
            .appendingPathComponent("audio", isDirectory: true)
    }

    public init(directory: URL = AudioCache.defaultDirectory(), now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.now = now
    }

    private var nowMs: Int64 { Int64(now().timeIntervalSince1970 * 1000) }
    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    // MARK: - Selection

    /// Current + next track of the 3 most recently played in-progress queues, at the quality
    /// the user plays. `metadata` is each queue's track list (from `ResumeCache`); queues
    /// without metadata yield nothing until it is fetched.
    public func desiredEntries(
        progress: [PlaybackProgress], metadata: [String: [PlayableTrack]], quality: AudioQuality,
        skipFiller: Bool = false
    ) -> [AudioCacheTarget] {
        let top = progress
            .filter { !$0.finished && !$0.dismissed && $0.deletedAt == nil }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(Self.maxShows)
        var out: [AudioCacheTarget] = []
        for row in top {
            guard let tracks = metadata[row.queueKey] else { continue }
            // `row.trackIndex` counts the player's queue, which drops filler; find the track
            // in the full list the same way resume does, then the one the player plays next.
            let current = resumeStartIndex(for: row, in: tracks)
            let next = tracks.indices.first { $0 > current && !(skipFiller && isFillerTrack(tracks[$0].title)) }
            for index in [current, next].compactMap({ $0 }) where tracks.indices.contains(index) {
                let t = tracks[index]
                let raw = quality.resolveURL(flac: t.flacUrl, mp3: t.url)
                // Mirror the player's https-only rule: never cache what it would refuse to stream.
                guard raw.lowercased().hasPrefix("https://"), let url = URL(string: raw) else { continue }
                out.append(AudioCacheTarget(url: url, queueKey: row.queueKey, trackIndex: index))
            }
        }
        return out
    }

    // MARK: - Lookup

    /// The local file for `url`, only when its entry is complete and the file still exists.
    public func localURL(for url: URL) -> URL? {
        lock.lock(); defer { lock.unlock() }
        guard let e = readIndex().first(where: { $0.url == url.absoluteString }), e.complete else { return nil }
        let file = directory.appendingPathComponent(e.fileName)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    // MARK: - Fetch

    /// Downloads each target not already complete, one at a time. A failure skips that
    /// target; it is retried on the next trigger.
    public func prefetch(_ targets: [AudioCacheTarget], downloader: AudioDownloader) async {
        for target in targets {
            if localURL(for: target.url) != nil { continue }
            if Task.isCancelled { return }
            guard let temp = try? await downloader.download(target.url) else { continue }
            adopt(temp, for: target)
        }
    }

    private func adopt(_ temp: URL, for target: AudioCacheTarget) {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let digest = Insecure.SHA1.hash(data: Data(target.url.absoluteString.utf8))
        let ext = target.url.pathExtension.isEmpty ? "audio" : target.url.pathExtension
        let name = digest.map { String(format: "%02x", $0) }.joined() + "." + ext
        let dest = directory.appendingPathComponent(name)
        // Atomic: a half-written file is never visible under its final name.
        if fm.fileExists(atPath: dest.path) {
            _ = try? fm.replaceItemAt(dest, withItemAt: temp)
        } else {
            try? fm.moveItem(at: temp, to: dest)
        }
        guard fm.fileExists(atPath: dest.path) else { return }
        var index = readIndex().filter { $0.url != target.url.absoluteString }
        index.append(Entry(
            url: target.url.absoluteString, queueKey: target.queueKey, trackIndex: target.trackIndex,
            cachedAt: nowMs, fileName: name, complete: true))
        writeIndex(index)
    }

    // MARK: - Purge

    /// Deletes entries that are 14 days past `cachedAt` (even for a show still in progress)
    /// or not in `keeping` (finished show, outside the top 3, or no longer current/next),
    /// plus stray files no index entry owns.
    public func purge(keeping: [AudioCacheTarget]) {
        lock.lock(); defer { lock.unlock() }
        let keep = Set(keeping.map(\.url.absoluteString))
        let fm = FileManager.default
        var kept: [Entry] = []
        for e in readIndex() {
            if keep.contains(e.url), nowMs - e.cachedAt < Self.maxAgeMs {
                kept.append(e)
            } else {
                try? fm.removeItem(at: directory.appendingPathComponent(e.fileName))
            }
        }
        writeIndex(kept)
        let owned = Set(kept.map(\.fileName)).union(["index.json"])
        for f in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where !owned.contains(f) {
            try? fm.removeItem(at: directory.appendingPathComponent(f))
        }
    }

    public func entries() -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        return readIndex()
    }

    private func readIndex() -> [Entry] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    private func writeIndex(_ index: [Entry]) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
