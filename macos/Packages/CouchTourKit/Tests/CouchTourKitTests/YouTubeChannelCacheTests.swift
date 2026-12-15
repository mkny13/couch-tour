import XCTest
@testable import CouchTourKit

final class YouTubeChannelCacheTests: XCTestCase {
    private final class MutableClock: @unchecked Sendable {
        var now: Date
        init(_ initial: Date) { self.now = initial }
    }

    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("YouTubeChannelCacheTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    func testChannelAndPlaylistHitWithinTTL() async {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_000_000))
        let cache = YouTubeChannelCache(directory: tempDir, now: { clock.now })

        let info = ChannelInfo(
            channelId: "UC123",
            title: "Phish",
            thumbnailURL: "https://example.com/thumb.jpg",
            uploadsPlaylistId: "UU123"
        )
        let uploads = [ChannelVideo(videoId: "v1", title: "Jam 1", publishedAtMs: 1000, position: 0)]
        let playlists = [ChannelPlaylist(id: "PL1", title: "Tour", thumbnailURL: nil, itemCount: 1)]

        await cache.putChannel(info: info, uploads: uploads, playlists: playlists)
        await cache.putPlaylistVideos(playlistId: "PL1", videos: uploads)

        clock.now = clock.now.addingTimeInterval(YouTubeChannelCache.defaultTTL - 1)
        let cachedChannel = await cache.getChannel("UC123")
        let cachedPlaylist = await cache.getPlaylistVideos("PL1")

        XCTAssertEqual(info, cachedChannel?.info)
        XCTAssertEqual(uploads, cachedChannel?.uploads)
        XCTAssertEqual(playlists, cachedChannel?.playlists)
        XCTAssertEqual(uploads, cachedPlaylist)
    }

    func testChannelAndPlaylistExpireAfterTTL() async {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_000_000))
        let cache = YouTubeChannelCache(directory: tempDir, now: { clock.now })

        let info = ChannelInfo(channelId: "UC123", title: "Phish", thumbnailURL: nil, uploadsPlaylistId: "UU123")
        let videos = [ChannelVideo(videoId: "v1", title: "Jam 1", publishedAtMs: 1000, position: 0)]
        await cache.putChannel(info: info, uploads: videos, playlists: [])
        await cache.putPlaylistVideos(playlistId: "PL1", videos: videos)

        clock.now = clock.now.addingTimeInterval(YouTubeChannelCache.defaultTTL + 1)
        let channelAfterTTL = await cache.getChannel("UC123")
        let playlistAfterTTL = await cache.getPlaylistVideos("PL1")

        XCTAssertNil(channelAfterTTL)
        XCTAssertNil(playlistAfterTTL)
    }

    func testForceRefreshBypassesValidCache() async {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_000_000))
        let cache = YouTubeChannelCache(directory: tempDir, now: { clock.now })

        let info = ChannelInfo(channelId: "UC123", title: "Phish", thumbnailURL: nil, uploadsPlaylistId: "UU123")
        await cache.putChannel(info: info, uploads: [], playlists: [])
        await cache.putPlaylistVideos(playlistId: "PL1", videos: [])

        let bypassedChannel = await cache.getChannel("UC123", forceRefresh: true)
        let bypassedPlaylist = await cache.getPlaylistVideos("PL1", forceRefresh: true)

        XCTAssertNil(bypassedChannel)
        XCTAssertNil(bypassedPlaylist)
    }

    func testPersistedTitleAndThumbnailSurviveTTLExpiryAndReload() async {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_000_000))
        let writer = YouTubeChannelCache(directory: tempDir, now: { clock.now })

        let info = ChannelInfo(
            channelId: "UC999",
            title: "Goose",
            thumbnailURL: "https://example.com/goose.jpg",
            uploadsPlaylistId: "UU999"
        )
        await writer.putChannel(info: info, uploads: [], playlists: [])

        // Advance well past 6 hours and create a fresh cache instance pointing at the same directory.
        clock.now = clock.now.addingTimeInterval(YouTubeChannelCache.defaultTTL * 10)
        let reloaded = YouTubeChannelCache(directory: tempDir, now: { clock.now })

        let expired = await reloaded.getChannel("UC999")
        XCTAssertNil(expired)

        let metadata = await reloaded.channelMetadata(for: "UC999")
        XCTAssertEqual("UC999", metadata?.channelId)
        XCTAssertEqual("Goose", metadata?.title)
        XCTAssertEqual("https://example.com/goose.jpg", metadata?.thumbnailURL)
    }
}
