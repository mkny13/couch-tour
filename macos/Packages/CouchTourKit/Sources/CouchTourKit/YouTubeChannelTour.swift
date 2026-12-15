import Foundation

/// Pure tour-progress math for a YouTube channel (#1109, D389).
/// Callers cap the uploads window to `maxChannelTourVideos`; these functions stay pure.
public let maxChannelTourVideos = 500

private let playlistScopePrefix = "playlist:"

public struct ChannelVideo: Codable, Equatable, Hashable, Sendable {
    public let videoId: String
    public let title: String
    public let publishedAtMs: Int64?
    public let position: Int

    public init(
        videoId: String,
        title: String,
        publishedAtMs: Int64? = nil,
        position: Int = 0
    ) {
        self.videoId = videoId
        self.title = title
        self.publishedAtMs = publishedAtMs
        self.position = position
    }
}

public enum ChannelTourScope: Equatable, Hashable, Sendable {
    case uploads
    case playlist(String)
}

/// Orders the active tour scope:
/// - `playlist == nil`: `uploads` sorted oldest-first by `publishedAtMs`, null dates last,
///   ties broken by `videoId`.
/// - `playlist != nil`: the playlist's own videos in `position` order.
public func tourScopeVideos(
    uploads: [ChannelVideo],
    playlist: [ChannelVideo]? = nil
) -> [ChannelVideo] {
    if let playlist {
        return playlist.sorted { $0.position < $1.position }
    }
    return uploads.sorted { a, b in
        switch (a.publishedAtMs, b.publishedAtMs) {
        case let (la?, rb?):
            if la != rb { return la < rb }
            return a.videoId < b.videoId
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return a.videoId < b.videoId
        }
    }
}

/// Returns `(heard, total)` for `scope` against `finishedKeys` (using `youtube:<videoId>` keys).
public func heardCount(scope: [ChannelVideo], finishedKeys: Set<String>) -> (heard: Int, total: Int) {
    let heard = scope.reduce(0) { count, video in
        count + (finishedKeys.contains(youtubeQueueKey(video.videoId)) ? 1 : 0)
    }
    return (heard, scope.count)
}

/// First video in `scope` (in scope order) whose `youtube:<videoId>` key is not in `finishedKeys`.
public func nextUnheard(scope: [ChannelVideo], finishedKeys: Set<String>) -> ChannelVideo? {
    scope.first { !finishedKeys.contains(youtubeQueueKey($0.videoId)) }
}

/// Encodes `scope` for `ArtistTourPreference.tourName`: `"playlist:<id>"` for a valid playlist
/// scope, or `nil` for `.uploads` (and invalid playlist ids).
public func encodeChannelScopePreference(_ scope: ChannelTourScope) -> String? {
    switch scope {
    case .uploads:
        return nil
    case let .playlist(playlistId):
        return isValidYouTubePlaylistId(playlistId) ? "\(playlistScopePrefix)\(playlistId)" : nil
    }
}

/// Decodes `tourName` from `ArtistTourPreference.tourName`; `nil` or invalid values fall back
/// to `.uploads`.
public func decodeChannelScopePreference(_ tourName: String?) -> ChannelTourScope {
    guard let tourName, tourName.hasPrefix(playlistScopePrefix) else { return .uploads }
    let playlistId = String(tourName.dropFirst(playlistScopePrefix.count))
    return isValidYouTubePlaylistId(playlistId) ? .playlist(playlistId) : .uploads
}

public func decodeChannelScopePreference(_ preference: ArtistTourPreference?) -> ChannelTourScope {
    decodeChannelScopePreference(preference?.tourName)
}
