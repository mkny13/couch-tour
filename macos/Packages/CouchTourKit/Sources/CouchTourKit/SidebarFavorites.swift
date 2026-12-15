import Foundation

public struct SidebarFollowedChannel: Equatable, Hashable, Sendable {
    public let channelId: String
    public let title: String
    public let thumbnailURL: String?

    public init(channelId: String, title: String, thumbnailURL: String? = nil) {
        self.channelId = channelId
        self.title = title
        self.thumbnailURL = thumbnailURL
    }
}

public enum SidebarFavoritesState: Equatable {
    case loading
    case empty
    case artists([ArtistRef])
    case favorites(artists: [ArtistRef], channels: [SidebarFollowedChannel])
}

public func sidebarFavoritesState(artists: [ArtistRef], isLoaded: Bool) -> SidebarFavoritesState {
    sidebarFavoritesState(artists: artists, channels: [], isLoaded: isLoaded)
}

public func sidebarFavoritesState(
    artists: [ArtistRef],
    channels: [SidebarFollowedChannel],
    isLoaded: Bool
) -> SidebarFavoritesState {
    if !isLoaded {
        return .loading
    }
    if artists.isEmpty && channels.isEmpty {
        return .empty
    }
    let sortedArtists = artists.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    if channels.isEmpty {
        return .artists(sortedArtists)
    }
    let sortedChannels = channels.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    return .favorites(artists: sortedArtists, channels: sortedChannels)
}

/// Resolves `youtube:UC…` favorites to their cached channel title and thumbnail, falling back to the channel id (#1113).
public func resolveSidebarFollowedChannels(
    favoriteKeys: Set<String>,
    cache: YouTubeChannelCache
) async -> [SidebarFollowedChannel] {
    let channelIds = favoriteKeys
        .filter { isYouTubeChannelArtistKey($0) }
        .map { String($0.dropFirst("youtube:".count)) }
    var resolved: [SidebarFollowedChannel] = []
    resolved.reserveCapacity(channelIds.count)
    for channelId in channelIds {
        let meta = await cache.channelMetadata(for: channelId)
        let title = meta?.title.isEmpty == false ? meta!.title : channelId
        resolved.append(SidebarFollowedChannel(
            channelId: channelId,
            title: title,
            thumbnailURL: meta?.thumbnailURL
        ))
    }
    return resolved.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
}
