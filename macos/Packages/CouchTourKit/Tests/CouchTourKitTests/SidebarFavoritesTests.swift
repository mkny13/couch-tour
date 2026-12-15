import XCTest
@testable import CouchTourKit

final class SidebarFavoritesTests: XCTestCase {
    func testLoadingWithArtists() {
        let artists = [ArtistRef(backend: .relisten, id: "goose", name: "Goose", showCount: 412)]
        let state = sidebarFavoritesState(artists: artists, isLoaded: false)
        XCTAssertEqual(state, .loading)
    }

    func testLoadedEmpty() {
        let state = sidebarFavoritesState(artists: [], isLoaded: true)
        XCTAssertEqual(state, .empty)
    }

    func testLoadedNonEmptyOrderingAndVerbatim() {
        let artist1 = ArtistRef(backend: .relisten, id: "grateful-dead", name: "Grateful Dead", showCount: 1102)
        let artist2 = ArtistRef(backend: .relisten, id: "goose", name: "Goose", showCount: 412)
        
        let state = sidebarFavoritesState(artists: [artist1, artist2], isLoaded: true)
        
        if case let .artists(sortedArtists) = state {
            XCTAssertEqual(sortedArtists.count, 2)
            XCTAssertEqual(sortedArtists[0].id, "goose")
            XCTAssertEqual(sortedArtists[1].id, "grateful-dead")
        } else {
            XCTFail("Expected .artists state")
        }
    }

    func testResolveFollowedChannelsUsesCachedTitleAndFallsBackToId() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SidebarFavoritesTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = YouTubeChannelCache(directory: dir)
        let cachedId = "UC1111111111111111111111"
        let uncachedId = "UC2222222222222222222222"
        await cache.putChannel(
            info: ChannelInfo(channelId: cachedId, title: "Phish", thumbnailURL: "https://img/phish.jpg", uploadsPlaylistId: "UU1"),
            uploads: [],
            playlists: []
        )

        let keys: Set<String> = [
            "phishin:phish",
            youtubeChannelArtistKey(cachedId),
            youtubeChannelArtistKey(uncachedId),
        ]
        let channels = await resolveSidebarFollowedChannels(favoriteKeys: keys, cache: cache)
        XCTAssertEqual(channels.count, 2)

        let byId = Dictionary(uniqueKeysWithValues: channels.map { ($0.channelId, $0) })
        XCTAssertEqual(byId[cachedId]?.title, "Phish")
        XCTAssertEqual(byId[cachedId]?.thumbnailURL, "https://img/phish.jpg")
        XCTAssertEqual(byId[uncachedId]?.title, uncachedId)
        XCTAssertNil(byId[uncachedId]?.thumbnailURL)
    }

    func testSidebarFavoritesStateWithFollowedChannelsOnly() {
        let ch = SidebarFollowedChannel(channelId: "UC1111111111111111111111", title: "Phish", thumbnailURL: nil)
        let state = sidebarFavoritesState(artists: [], channels: [ch], isLoaded: true)
        XCTAssertEqual(state, .favorites(artists: [], channels: [ch]))
    }
}
