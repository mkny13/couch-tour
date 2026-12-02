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

    public static func queueKey(for ref: ExternalSourceRef) -> String {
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
