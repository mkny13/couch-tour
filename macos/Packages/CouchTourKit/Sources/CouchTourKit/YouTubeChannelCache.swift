import CryptoKit
import Foundation

public struct ChannelMetadata: Codable, Equatable, Sendable {
    public let channelId: String
    public let title: String
    public let thumbnailURL: String?

    public init(channelId: String, title: String, thumbnailURL: String?) {
        self.channelId = channelId
        self.title = title
        self.thumbnailURL = thumbnailURL
    }
}

public struct CachedChannelData: Codable, Equatable, Sendable {
    public let info: ChannelInfo
    public let uploads: [ChannelVideo]
    public let playlists: [ChannelPlaylist]

    public init(info: ChannelInfo, uploads: [ChannelVideo], playlists: [ChannelPlaylist]) {
        self.info = info
        self.uploads = uploads
        self.playlists = playlists
    }
}

/// Caches YouTube channel uploads and playlists in memory and under
/// `~/Library/Caches/dev.mike.couchtour/youtube-channels/` for 6 hours to save Data API quota (#1112).
/// Channel title and thumbnail per `channelId` are persisted without expiry for Home rows (#1113).
public actor YouTubeChannelCache {
    public static let defaultTTL: TimeInterval = 6 * 60 * 60

    private struct ChannelEntry: Codable {
        let data: CachedChannelData
        let cachedAt: Date
    }

    private struct PlaylistEntry: Codable {
        let videos: [ChannelVideo]
        let cachedAt: Date
    }

    private let directory: URL
    private let ttl: TimeInterval
    private let now: @Sendable () -> Date

    private var channels: [String: ChannelEntry] = [:]
    private var playlists: [String: PlaylistEntry] = [:]
    private var metadataByChannelId: [String: ChannelMetadata]?

    public static func defaultDirectory(cachesDirName: String = "dev.mike.couchtour") -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent(cachesDirName, isDirectory: true)
            .appendingPathComponent("youtube-channels", isDirectory: true)
    }

    public init(
        directory: URL = YouTubeChannelCache.defaultDirectory(),
        ttl: TimeInterval = YouTubeChannelCache.defaultTTL,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directory = directory
        self.ttl = ttl
        self.now = now
    }

    public func getChannel(_ channelId: String, forceRefresh: Bool = false) -> CachedChannelData? {
        guard !forceRefresh else { return nil }
        if let entry = channels[channelId] {
            if now().timeIntervalSince(entry.cachedAt) < ttl {
                return entry.data
            }
            channels.removeValue(forKey: channelId)
            return nil
        }
        let url = channelFileURL(channelId)
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(ChannelEntry.self, from: data),
              now().timeIntervalSince(entry.cachedAt) < ttl else {
            return nil
        }
        channels[channelId] = entry
        return entry.data
    }

    public func putChannel(info: ChannelInfo, uploads: [ChannelVideo], playlists: [ChannelPlaylist]) {
        let cached = CachedChannelData(info: info, uploads: uploads, playlists: playlists)
        let entry = ChannelEntry(data: cached, cachedAt: now())
        channels[info.channelId] = entry
        writeJSON(entry, to: channelFileURL(info.channelId))
        saveMetadata(ChannelMetadata(channelId: info.channelId, title: info.title, thumbnailURL: info.thumbnailURL))
    }

    public func getPlaylistVideos(_ playlistId: String, forceRefresh: Bool = false) -> [ChannelVideo]? {
        guard !forceRefresh else { return nil }
        if let entry = playlists[playlistId] {
            if now().timeIntervalSince(entry.cachedAt) < ttl {
                return entry.videos
            }
            playlists.removeValue(forKey: playlistId)
            return nil
        }
        let url = playlistFileURL(playlistId)
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(PlaylistEntry.self, from: data),
              now().timeIntervalSince(entry.cachedAt) < ttl else {
            return nil
        }
        playlists[playlistId] = entry
        return entry.videos
    }

    public func putPlaylistVideos(playlistId: String, videos: [ChannelVideo]) {
        let entry = PlaylistEntry(videos: videos, cachedAt: now())
        playlists[playlistId] = entry
        writeJSON(entry, to: playlistFileURL(playlistId))
    }

    public func channelMetadata(for channelId: String) -> ChannelMetadata? {
        loadMetadataIfNeeded()[channelId]
    }

    private func saveMetadata(_ metadata: ChannelMetadata) {
        var map = loadMetadataIfNeeded()
        map[metadata.channelId] = metadata
        metadataByChannelId = map
        writeJSON(map, to: metadataFileURL)
    }

    private func loadMetadataIfNeeded() -> [String: ChannelMetadata] {
        if let metadataByChannelId {
            return metadataByChannelId
        }
        guard let data = try? Data(contentsOf: metadataFileURL),
              let decoded = try? JSONDecoder().decode([String: ChannelMetadata].self, from: data) else {
            metadataByChannelId = [:]
            return [:]
        }
        metadataByChannelId = decoded
        return decoded
    }

    private var metadataFileURL: URL {
        directory.appendingPathComponent("channel-metadata.json")
    }

    private func channelFileURL(_ channelId: String) -> URL {
        directory.appendingPathComponent("channel-\(sha1(channelId)).json")
    }

    private func playlistFileURL(_ playlistId: String) -> URL {
        directory.appendingPathComponent("playlist-\(sha1(playlistId)).json")
    }

    private func sha1(_ value: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
