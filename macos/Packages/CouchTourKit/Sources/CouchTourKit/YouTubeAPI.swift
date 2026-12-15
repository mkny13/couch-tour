import Foundation

// YouTube Data API v3 client, mirroring the PhishInAPI/RelistenAPI shape: a stateless enum
// with a test-overridable `baseURL`, a private `get()` wrapping `URLSession.shared`, and
// DTOs that decode defensively. Only `search.list` is implemented — Part 1 (#229) fetches a
// channel's video list; duration needs a separate `videos.list` call and is deferred to the
// playback work (#231), which is why `YouTubeVideo.durationMs` stays optional here.

public struct YouTubeSearchResponse: Decodable, Equatable {
    public let items: [YouTubeVideoDTO]

    enum CodingKeys: String, CodingKey {
        case items
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([YouTubeVideoDTO].self, forKey: .items) ?? []
    }

    public init(items: [YouTubeVideoDTO] = []) {
        self.items = items
    }
}

/// Flattened `search.list` item: `id.videoId` plus the `snippet` fields the catalog needs.
/// Every field decodes with `decodeIfPresent` and a safe default, so a trimmed or extended
/// real-world payload never throws — the same style as `Show`/`Track` in PhishInAPI.swift.
public struct YouTubeVideoDTO: Decodable, Equatable {
    public let videoId: String
    public let title: String
    public let description: String?
    public let publishedAt: String?
    public let channelId: String?
    public let thumbnailURL: String?

    enum TopKeys: String, CodingKey {
        case id, snippet
    }

    enum IDKeys: String, CodingKey {
        case videoId
    }

    enum SnippetKeys: String, CodingKey {
        case title, description, publishedAt, channelId, thumbnails
    }

    enum ThumbKeys: String, CodingKey {
        case high, medium, `default`
    }

    enum ThumbURLKeys: String, CodingKey {
        case url
    }

    public init(from decoder: Decoder) throws {
        let top = try decoder.container(keyedBy: TopKeys.self)
        let id = try top.nestedContainer(keyedBy: IDKeys.self, forKey: .id)
        videoId = try id.decodeIfPresent(String.self, forKey: .videoId) ?? ""

        guard let snippet = try? top.nestedContainer(keyedBy: SnippetKeys.self, forKey: .snippet) else {
            title = ""
            description = nil
            publishedAt = nil
            channelId = nil
            thumbnailURL = nil
            return
        }
        title = try snippet.decodeIfPresent(String.self, forKey: .title) ?? ""
        description = try snippet.decodeIfPresent(String.self, forKey: .description)
        publishedAt = try snippet.decodeIfPresent(String.self, forKey: .publishedAt)
        channelId = try snippet.decodeIfPresent(String.self, forKey: .channelId)
        // Prefer the largest size present; search.list omits sizes unpredictably.
        thumbnailURL = try? Self.thumbnailURL(in: snippet)
    }

    private static func thumbnailURL(in snippet: KeyedDecodingContainer<SnippetKeys>) throws -> String? {
        guard let thumbs = try? snippet.nestedContainer(keyedBy: ThumbKeys.self, forKey: .thumbnails) else {
            return nil
        }
        for size in [ThumbKeys.high, .medium, .default] {
            if let thumb = try? thumbs.nestedContainer(keyedBy: ThumbURLKeys.self, forKey: size),
               let url = try thumb.decodeIfPresent(String.self, forKey: .url) {
                return url
            }
        }
        return nil
    }

    public init(
        videoId: String, title: String, description: String? = nil, publishedAt: String? = nil,
        channelId: String? = nil, thumbnailURL: String? = nil
    ) {
        self.videoId = videoId
        self.title = title
        self.description = description
        self.publishedAt = publishedAt
        self.channelId = channelId
        self.thumbnailURL = thumbnailURL
    }

    /// `search.list`'s `publishedAt` is an ISO-8601 string; nil (rather than a throw) on
    /// anything unparseable, so one malformed timestamp can't fail a whole channel listing.
    public var publishedAtDate: Date? {
        publishedAt.flatMap { Self.iso8601.date(from: $0) }
    }

    private static let iso8601 = ISO8601DateFormatter()
}

extension YouTubeVideoDTO {
    /// The `channelId` parameter is the seam Part 2 (#230) resolves through: the artist→
    /// channel mapping happens upstream of this mapping, falling back to the snippet's own.
    public func toYouTubeVideo(channelId overrideChannelId: String? = nil) -> YouTubeVideo {
        YouTubeVideo(
            id: videoId,
            title: title,
            thumbnailURL: thumbnailURL,
            durationMs: nil,
            publishedAt: publishedAtDate,
            channelId: overrideChannelId ?? self.channelId ?? "",
            description: description
        )
    }
}

public enum YouTubeAPI {
    private static let defaultBase = URL(string: "https://www.googleapis.com/youtube/v3")!

    /// Overridden by tests to point at a local mock server.
    public static var baseURL: URL = defaultBase

    /// Owner-supplied credential (D44 precedent — the builder does not register a Google
    /// Cloud project). Sent as `?key=` only when non-nil; the app target wires the real key.
    public static var apiKey: String?

    private static let decoder = JSONDecoder()

    private static func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIException("No HTTP response") }
        guard (200...299).contains(http.statusCode) else {
            throw APIException("HTTP \(http.statusCode)", code: http.statusCode)
        }
        return data
    }

    public static func search(channelId: String) async throws -> [YouTubeVideo] {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("search"), resolvingAgainstBaseURL: false
        )!
        var query = [
            URLQueryItem(name: "part", value: "snippet"),
            URLQueryItem(name: "channelId", value: channelId),
            URLQueryItem(name: "type", value: "video"),
            URLQueryItem(name: "maxResults", value: "50"),
            URLQueryItem(name: "order", value: "date"),
        ]
        if let apiKey {
            query.append(URLQueryItem(name: "key", value: apiKey))
        }
        components.queryItems = query

        let data = try await get(components.url!)
        let response = try decoder.decode(YouTubeSearchResponse.self, from: data)
        return response.items.map { $0.toYouTubeVideo() }
    }

    // MARK: - Channel & Playlist Data API v3 (#1112)

    private static func requireApiKey() throws -> String {
        guard let trimmed = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            throw YouTubeAPIError.missingApiKey
        }
        return trimmed
    }

    public static func channel(locator: YouTubeChannelLocator) async throws -> ChannelInfo {
        let key = try requireApiKey()
        switch locator {
        case .channelId(let id):
            if let info = try await fetchChannel(queryParam: ("id", id), key: key) {
                return info
            }
            throw YouTubeAPIError.notFound
        case .handle(let handle):
            let normalized = handle.hasPrefix("@") ? handle : "@\(handle)"
            if let info = try await fetchChannel(queryParam: ("forHandle", normalized), key: key) {
                return info
            }
            throw YouTubeAPIError.notFound
        case .user(let username):
            if let info = try await fetchChannel(queryParam: ("forUsername", username), key: key) {
                return info
            }
            throw YouTubeAPIError.notFound
        case .custom(let name):
            let normalized = name.hasPrefix("@") ? name : "@\(name)"
            if let info = try await fetchChannel(queryParam: ("forHandle", normalized), key: key) {
                return info
            }
            if let info = try await fetchChannel(queryParam: ("forUsername", name), key: key) {
                return info
            }
            throw YouTubeAPIError.notFound
        }
    }

    private static func fetchChannel(queryParam: (String, String), key: String) async throws -> ChannelInfo? {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("channels"), resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "part", value: "snippet,contentDetails"),
            URLQueryItem(name: queryParam.0, value: queryParam.1),
            URLQueryItem(name: "key", value: key),
        ]
        let data = try await get(components.url!)
        let response = try decoder.decode(YouTubeChannelsResponse.self, from: data)
        return response.items.first?.toChannelInfo()
    }

    public static func playlistVideos(playlistId: String, max: Int = maxChannelTourVideos) async throws -> [ChannelVideo] {
        let key = try requireApiKey()
        guard max > 0 else { return [] }

        var collected: [ChannelVideo] = []
        var pageToken: String? = nil

        repeat {
            var components = URLComponents(
                url: baseURL.appendingPathComponent("playlistItems"), resolvingAgainstBaseURL: false
            )!
            var query = [
                URLQueryItem(name: "part", value: "snippet,contentDetails"),
                URLQueryItem(name: "playlistId", value: playlistId),
                URLQueryItem(name: "maxResults", value: "50"),
                URLQueryItem(name: "key", value: key),
            ]
            if let pageToken {
                query.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            components.queryItems = query

            let data = try await get(components.url!)
            let response = try decoder.decode(YouTubePlaylistItemsResponse.self, from: data)
            for item in response.items {
                if let video = item.toChannelVideo() {
                    collected.append(video)
                    if collected.count >= max {
                        return collected
                    }
                }
            }
            pageToken = response.nextPageToken
        } while pageToken != nil

        return collected
    }

    public static func playlists(channelId: String) async throws -> [ChannelPlaylist] {
        let key = try requireApiKey()

        var collected: [ChannelPlaylist] = []
        var pageToken: String? = nil

        repeat {
            var components = URLComponents(
                url: baseURL.appendingPathComponent("playlists"), resolvingAgainstBaseURL: false
            )!
            var query = [
                URLQueryItem(name: "part", value: "snippet,contentDetails"),
                URLQueryItem(name: "channelId", value: channelId),
                URLQueryItem(name: "maxResults", value: "50"),
                URLQueryItem(name: "key", value: key),
            ]
            if let pageToken {
                query.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            components.queryItems = query

            let data = try await get(components.url!)
            let response = try decoder.decode(YouTubePlaylistsResponse.self, from: data)
            collected.append(contentsOf: response.items.compactMap { $0.toChannelPlaylist() })
            pageToken = response.nextPageToken
        } while pageToken != nil

        return collected
    }
}

public enum YouTubeAPIError: Error, Equatable, Sendable {
    case missingApiKey
    case notFound
}

public struct ChannelInfo: Codable, Equatable, Hashable, Sendable {
    public let channelId: String
    public let title: String
    public let thumbnailURL: String?
    public let uploadsPlaylistId: String

    public init(channelId: String, title: String, thumbnailURL: String?, uploadsPlaylistId: String) {
        self.channelId = channelId
        self.title = title
        self.thumbnailURL = thumbnailURL
        self.uploadsPlaylistId = uploadsPlaylistId
    }
}

public struct ChannelPlaylist: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let thumbnailURL: String?
    public let itemCount: Int

    public init(id: String, title: String, thumbnailURL: String?, itemCount: Int) {
        self.id = id
        self.title = title
        self.thumbnailURL = thumbnailURL
        self.itemCount = itemCount
    }
}

// MARK: - Defensive DTOs for channels.list, playlistItems.list, playlists.list

private enum YouTubeThumbnailDecoder {
    enum ThumbKeys: String, CodingKey { case high, medium, `default` }
    enum URLKeys: String, CodingKey { case url }

    static func decodeURL<K: CodingKey>(from container: KeyedDecodingContainer<K>, key: K) -> String? {
        guard let thumbs = try? container.nestedContainer(keyedBy: ThumbKeys.self, forKey: key) else {
            return nil
        }
        for size in [ThumbKeys.high, .medium, .default] {
            if let thumb = try? thumbs.nestedContainer(keyedBy: URLKeys.self, forKey: size),
               let url = try? thumb.decodeIfPresent(String.self, forKey: .url) {
                return url
            }
        }
        return nil
    }
}

private enum YouTubeDateParser {
    private static let basic = ISO8601DateFormatter()
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func parseMs(_ isoString: String?) -> Int64? {
        guard let isoString else { return nil }
        guard let date = basic.date(from: isoString) ?? fractional.date(from: isoString) else {
            return nil
        }
        return Int64((date.timeIntervalSince1970 * 1000.0).rounded())
    }
}

private struct YouTubeChannelsResponse: Decodable {
    let items: [YouTubeChannelDTO]

    enum CodingKeys: String, CodingKey { case items }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decodeIfPresent([YouTubeChannelDTO].self, forKey: .items)) ?? []
    }
}

private struct YouTubeChannelDTO: Decodable {
    let id: String
    let title: String
    let thumbnailURL: String?
    let uploadsPlaylistId: String

    enum TopKeys: String, CodingKey { case id, snippet, contentDetails }
    enum SnippetKeys: String, CodingKey { case title, thumbnails }
    enum ContentDetailsKeys: String, CodingKey { case relatedPlaylists }
    enum RelatedPlaylistsKeys: String, CodingKey { case uploads }

    init(from decoder: Decoder) throws {
        let top = try decoder.container(keyedBy: TopKeys.self)
        id = (try? top.decodeIfPresent(String.self, forKey: .id)) ?? ""
        if let snippet = try? top.nestedContainer(keyedBy: SnippetKeys.self, forKey: .snippet) {
            title = (try? snippet.decodeIfPresent(String.self, forKey: .title)) ?? ""
            thumbnailURL = YouTubeThumbnailDecoder.decodeURL(from: snippet, key: .thumbnails)
        } else {
            title = ""
            thumbnailURL = nil
        }
        if let details = try? top.nestedContainer(keyedBy: ContentDetailsKeys.self, forKey: .contentDetails),
           let related = try? details.nestedContainer(keyedBy: RelatedPlaylistsKeys.self, forKey: .relatedPlaylists) {
            uploadsPlaylistId = (try? related.decodeIfPresent(String.self, forKey: .uploads)) ?? ""
        } else {
            uploadsPlaylistId = ""
        }
    }

    func toChannelInfo() -> ChannelInfo? {
        guard !id.isEmpty else { return nil }
        return ChannelInfo(
            channelId: id,
            title: title,
            thumbnailURL: thumbnailURL,
            uploadsPlaylistId: uploadsPlaylistId
        )
    }
}

private struct YouTubePlaylistItemsResponse: Decodable {
    let nextPageToken: String?
    let items: [YouTubePlaylistItemDTO]

    enum CodingKeys: String, CodingKey { case nextPageToken, items }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nextPageToken = try? c.decodeIfPresent(String.self, forKey: .nextPageToken)
        items = (try? c.decodeIfPresent([YouTubePlaylistItemDTO].self, forKey: .items)) ?? []
    }
}

private struct YouTubePlaylistItemDTO: Decodable {
    let videoId: String
    let title: String
    let position: Int
    let videoPublishedAt: String?

    enum TopKeys: String, CodingKey { case snippet, contentDetails }
    enum SnippetKeys: String, CodingKey { case title, position, resourceId }
    enum ResourceIdKeys: String, CodingKey { case videoId }
    enum ContentDetailsKeys: String, CodingKey { case videoId, videoPublishedAt }

    init(from decoder: Decoder) throws {
        let top = try decoder.container(keyedBy: TopKeys.self)
        let snippet = try? top.nestedContainer(keyedBy: SnippetKeys.self, forKey: .snippet)
        let details = try? top.nestedContainer(keyedBy: ContentDetailsKeys.self, forKey: .contentDetails)

        let snippetResourceId = snippet.flatMap { try? $0.nestedContainer(keyedBy: ResourceIdKeys.self, forKey: .resourceId) }
        let detailsVideoId = details.flatMap { try? $0.decodeIfPresent(String.self, forKey: .videoId) }
        let resourceVideoId = snippetResourceId.flatMap { try? $0.decodeIfPresent(String.self, forKey: .videoId) }

        videoId = detailsVideoId ?? resourceVideoId ?? ""
        title = (snippet.flatMap { try? $0.decodeIfPresent(String.self, forKey: .title) }) ?? ""
        position = (snippet.flatMap { try? $0.decodeIfPresent(Int.self, forKey: .position) }) ?? 0
        videoPublishedAt = details.flatMap { try? $0.decodeIfPresent(String.self, forKey: .videoPublishedAt) }
    }

    func toChannelVideo() -> ChannelVideo? {
        guard !videoId.isEmpty else { return nil }
        return ChannelVideo(
            videoId: videoId,
            title: title,
            publishedAtMs: YouTubeDateParser.parseMs(videoPublishedAt),
            position: position
        )
    }
}

private struct YouTubePlaylistsResponse: Decodable {
    let nextPageToken: String?
    let items: [YouTubePlaylistDTO]

    enum CodingKeys: String, CodingKey { case nextPageToken, items }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nextPageToken = try? c.decodeIfPresent(String.self, forKey: .nextPageToken)
        items = (try? c.decodeIfPresent([YouTubePlaylistDTO].self, forKey: .items)) ?? []
    }
}

private struct YouTubePlaylistDTO: Decodable {
    let id: String
    let title: String
    let thumbnailURL: String?
    let itemCount: Int

    enum TopKeys: String, CodingKey { case id, snippet, contentDetails }
    enum SnippetKeys: String, CodingKey { case title, thumbnails }
    enum ContentDetailsKeys: String, CodingKey { case itemCount }

    init(from decoder: Decoder) throws {
        let top = try decoder.container(keyedBy: TopKeys.self)
        id = (try? top.decodeIfPresent(String.self, forKey: .id)) ?? ""
        if let snippet = try? top.nestedContainer(keyedBy: SnippetKeys.self, forKey: .snippet) {
            title = (try? snippet.decodeIfPresent(String.self, forKey: .title)) ?? ""
            thumbnailURL = YouTubeThumbnailDecoder.decodeURL(from: snippet, key: .thumbnails)
        } else {
            title = ""
            thumbnailURL = nil
        }
        if let details = try? top.nestedContainer(keyedBy: ContentDetailsKeys.self, forKey: .contentDetails) {
            itemCount = (try? details.decodeIfPresent(Int.self, forKey: .itemCount)) ?? 0
        } else {
            itemCount = 0
        }
    }

    func toChannelPlaylist() -> ChannelPlaylist? {
        guard !id.isEmpty else { return nil }
        return ChannelPlaylist(id: id, title: title, thumbnailURL: thumbnailURL, itemCount: itemCount)
    }
}
