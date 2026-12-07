import CryptoKit
import Foundation

/// On-disk copy of the show metadata behind the few queues the user is most likely to resume,
/// so startup can put Now Playing back without a network round trip (#963, part of #961).
///
/// Deliberately a plain directory of JSON files, not a GRDB table: `phishin.db` is the shared
/// sync contract with Android and a schema change there is a migration on both sides. The files
/// live under Caches, so the OS may discard them; a miss just falls back to the network path.
///
/// Same rules as Android's resume-meta cache: written after a successful fetch of an
/// in-progress queue; dropped 14 days after `cachedAt`, when the queue finishes, or when it
/// falls out of the 3 most recently played in-progress queues.
public final class ResumeCache: @unchecked Sendable {
    public static let maxEntries = 3
    public static let maxAgeMs: Int64 = 14 * 24 * 60 * 60 * 1000

    public struct Entry: Codable, Equatable, Sendable {
        public var queueKey: String
        public var cachedAt: Int64
        public var kind: String
    }

    private let directory: URL
    private let now: @Sendable () -> Date
    private let lock = NSLock()

    /// `~/Library/Caches/<dirName>/resume-meta`. The beta passes its own bundle's name so it
    /// never reads or evicts the regular app's files.
    public static func defaultDirectory(cachesDirName: String = "dev.mike.couchtour") -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent(cachesDirName, isDirectory: true)
            .appendingPathComponent("resume-meta", isDirectory: true)
    }

    public init(directory: URL = ResumeCache.defaultDirectory(), now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.now = now
    }

    /// The queue kinds whose `ShowDetail` can be rebuilt from a cached snapshot. YouTube and
    /// external (archive.org / M3U) queues are out of scope: they re-resolve on resume.
    static func cacheKind(for queueKey: String) -> String? {
        switch parseQueueKey(queueKey)?.kind {
        case .show: return "show"
        case .recording: return "recording"
        case .localPlaylist: return "localPlaylist"
        default: return nil
        }
    }

    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    private func fileURL(_ queueKey: String) -> URL {
        let digest = Insecure.SHA1.hash(data: Data(queueKey.utf8))
        return directory.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined() + ".json")
    }

    private var nowMs: Int64 { Int64(now().timeIntervalSince1970 * 1000) }

    // MARK: - Public API

    /// Stores `detail`, then evicts per the rules against `inProgress` (the live In Progress
    /// rows, newest first or not — they are re-sorted here).
    public func put(_ detail: ShowDetail, queueKey: String, inProgress: [PlaybackProgress]) {
        guard let kind = Self.cacheKind(for: queueKey), !detail.tracks.isEmpty,
              let data = try? JSONEncoder().encode(detail) else { return }
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard (try? data.write(to: fileURL(queueKey), options: .atomic)) != nil else { return }
        var index = readIndex().filter { $0.queueKey != queueKey }
        index.append(Entry(queueKey: queueKey, cachedAt: nowMs, kind: kind))
        writeIndex(index)
        pruneLocked(inProgress: inProgress)
    }

    /// The cached detail, or nil when absent, unreadable or past its 14 days.
    public func load(queueKey: String) -> ShowDetail? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = readIndex().first(where: { $0.queueKey == queueKey }),
              nowMs - entry.cachedAt < Self.maxAgeMs,
              let data = try? Data(contentsOf: fileURL(queueKey)) else { return nil }
        return try? JSONDecoder().decode(ShowDetail.self, from: data)
    }

    /// Applies the eviction rules without writing anything new.
    public func prune(inProgress: [PlaybackProgress]) {
        lock.lock(); defer { lock.unlock() }
        pruneLocked(inProgress: inProgress)
    }

    public func entries() -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        return readIndex()
    }

    // MARK: - Internals

    private func pruneLocked(inProgress: [PlaybackProgress]) {
        let keep = Set(
            inProgress
                .filter { !$0.finished && !$0.dismissed && $0.deletedAt == nil && Self.cacheKind(for: $0.queueKey) != nil }
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(Self.maxEntries)
                .map(\.queueKey)
        )
        let index = readIndex()
        var kept: [Entry] = []
        for entry in index {
            if keep.contains(entry.queueKey), nowMs - entry.cachedAt < Self.maxAgeMs {
                kept.append(entry)
            } else {
                try? FileManager.default.removeItem(at: fileURL(entry.queueKey))
            }
        }
        if kept.count != index.count { writeIndex(kept) }
    }

    private func readIndex() -> [Entry] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    private func writeIndex(_ index: [Entry]) {
        guard let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
