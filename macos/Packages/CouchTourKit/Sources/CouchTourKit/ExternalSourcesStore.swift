import Foundation

/// One archive.org item or M3U URL the user has opened (#878/#882). `queueKey` is the
/// `archive:`/`m3u:` progress key; the m3u key only carries a hash, so the URL has to live
/// here for Resume to map hash → URL.
public struct ExternalSourceRecord: Codable, Equatable, Sendable, Identifiable {
    public var queueKey: String
    /// "archive" or "m3u".
    public var kind: String
    /// The archive.org identifier (archive) or the playlist URL (m3u).
    public var value: String
    public var title: String
    public var saved: Bool
    /// Epoch ms of first open.
    public var addedAt: Int64

    public var id: String { queueKey }

    public var ref: ExternalSourceRef {
        kind == "archive" ? .archive(value) : .m3u(value)
    }
}

/// Opened and saved external sources, in `UserDefaults` JSON like `Favorites` — a handful of
/// rows, so no GRDB migration (D31 already lets `Progress` carry the display fields). Every
/// open upserts so `m3u:` resume can find its URL; `saved` decides whether it shows in Library.
@MainActor
public final class ExternalSourcesStore: ObservableObject {
    private let defaults: UserDefaults
    private static let storageKey = "external_sources_json"

    @Published public private(set) var records: [ExternalSourceRecord]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([ExternalSourceRecord].self, from: data) {
            records = decoded
        } else {
            records = []
        }
    }

    public var savedRecords: [ExternalSourceRecord] { records.filter(\.saved) }

    public func record(queueKey: String) -> ExternalSourceRecord? {
        records.first { $0.queueKey == queueKey }
    }

    nonisolated public static func queueKey(for ref: ExternalSourceRef) -> String {
        switch ref {
        case .archive(let id): return archiveQueueKey(id)
        case .m3u(let url): return m3uQueueKey(playlistURL: url)
        }
    }

    /// Records an open. An existing row keeps its `saved` flag and `addedAt`; only the title
    /// is refreshed, since an M3U's or item's title can change between opens.
    @discardableResult
    public func upsert(_ ref: ExternalSourceRef, title: String, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> ExternalSourceRecord {
        let key = Self.queueKey(for: ref)
        if let i = records.firstIndex(where: { $0.queueKey == key }) {
            records[i].title = title
            persist()
            return records[i]
        }
        let (kind, value): (String, String)
        switch ref {
        case .archive(let id): (kind, value) = ("archive", id)
        case .m3u(let url): (kind, value) = ("m3u", url.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let r = ExternalSourceRecord(queueKey: key, kind: kind, value: value, title: title, saved: false, addedAt: now)
        records.append(r)
        persist()
        return r
    }

    public func setSaved(queueKey: String, _ saved: Bool) {
        guard let i = records.firstIndex(where: { $0.queueKey == queueKey }) else { return }
        records[i].saved = saved
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: Self.storageKey) }
    }
}

/// An opened source as a `ShowDetail`, so it flows through `Player.play(detail:)` and
/// `ProgressRecorder` like every other queue. The source's title and track count stand in for
/// artist and date, the same trick public playlists use.
public func externalSourceShowDetail(_ ref: ExternalSourceRef, title: String, tracks: [PlayableTrack]) -> ShowDetail {
    let idPart: String
    switch ref {
    case .archive(let id): idPart = id
    case .m3u(let url): idPart = String(ExternalSourcesStore.queueKey(for: .m3u(url)).dropFirst("m3u:".count))
    }
    let artist = ArtistRef(backend: .phishin, id: "external:\(idPart)", name: title)
    let label = "\(tracks.count) \(plural(tracks.count, "track"))"
    return ShowDetail(
        summary: ShowSummary(artist: artist, date: label), tracks: tracks,
        queueKey: ExternalSourcesStore.queueKey(for: ref))
}

public enum ExternalSourceLoadError: Error, Equatable {
    case hls
    case noPlayableEntries
}

/// Fetches fresh and returns the title, playable tracks, and how many M3U lines were skipped.
public func loadExternalSource(_ ref: ExternalSourceRef) async throws -> (title: String, tracks: [PlayableTrack], skipped: Int) {
    switch ref {
    case .archive(let id):
        let q = try await fetchArchiveItem(identifier: id)
        guard !q.tracks.isEmpty else { throw ExternalSourceLoadError.noPlayableEntries }
        return (q.title, q.tracks, 0)
    case .m3u(let url):
        let r = try await fetchM3u(url: url)
        if r.unsupportedHls { throw ExternalSourceLoadError.hls }
        guard !r.entries.isEmpty else { throw ExternalSourceLoadError.noPlayableEntries }
        let name = URLComponents(string: url)?.path.split(separator: "/").last.map(String.init) ?? url
        let title = (name.removingPercentEncoding ?? name).replacingOccurrences(of: ".m3u8", with: "").replacingOccurrences(of: ".m3u", with: "")
        return (title.isEmpty ? url : title, r.entries, r.rejectedCount)
    }
}

/// True for an `archive:`/`m3u:` queue. Local playlists resolve their rows through a
/// backend + show date, which an external track has neither of, so adding one would persist a
/// row that silently drops out of playlist playback; the player hides "add to playlist" for these.
public func isExternalSourceQueueKey(_ key: String?) -> Bool {
    guard let key, let kind = parseQueueKey(key)?.kind else { return false }
    return kind == .archive || kind == .m3u
}
