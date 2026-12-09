import XCTest
@testable import CouchTourKit

final class LibrarySourcesTests: XCTestCase {
    private func playlist(_ id: String, _ name: String, count: Int = 2, updated: Int64) -> LocalPlaylist {
        LocalPlaylist(id: id, name: name, trackCount: count, createdAt: 0, updatedAt: updated)
    }

    private func record(_ id: String, title: String = "Tweezer", likedAt: Int64? = nil) -> LikedTrackRecord {
        LikedTrackRecord(
            trackId: id, backend: "relisten", showDate: "1997-11-22", artistSlug: "phish",
            title: title, durationMs: 1000, venueName: "Hampton", likedAt: likedAt
        )
    }

    func testFavoriteShowsAppearInShowsCategory() {
        let fav = FavoriteShowSyncRow(
            showKey: "billy-strings/2026-11-21", artistKey: "billy-strings", artistName: "Billy Strings",
            date: "2026-11-21", venue: "Hall", location: "Nashville, TN", updatedAt: 5, deletedAt: nil)
        let items = LibrarySources.items(
            playlists: [], playlistTracks: [], likedTracks: [], favoriteShows: [fav])
        XCTAssertEqual(1, items.count)
        XCTAssertEqual(.show, items[0].kind)
        XCTAssertEqual("Billy Strings · 2026-11-21", items[0].name)
        XCTAssertEqual("Hall · Nashville, TN", items[0].subtitle)
        XCTAssertEqual(fav, items[0].favoriteShow)
        XCTAssertEqual(5, items[0].addedAt)
    }

    func testPlaylistsMapWithCountSubtitle() {
        let items = LibrarySources.items(
            playlists: [playlist("a", "Jams", count: 1, updated: 5), playlist("b", "Ballads", updated: 9)],
            playlistTracks: [], likedTracks: []
        )
        XCTAssertEqual(["Jams", "Ballads"], items.map(\.name))
        XCTAssertEqual(["1 track", "2 tracks"], items.map(\.subtitle))
        XCTAssertTrue(items.allSatisfy { $0.kind == .playlist })
    }

    func testPlaylistTracksMapAsTrackRows() {
        let row = LocalPlaylistTrack(
            rowId: 3, playlistId: "a", backend: "phishin", trackId: "9", showDate: "2000-01-01",
            title: "Divided Sky", durationMs: 1, venueName: "MSG"
        )
        let items = LibrarySources.items(playlists: [], playlistTracks: [row], likedTracks: [])
        XCTAssertEqual(1, items.count)
        XCTAssertEqual(.track, items[0].kind)
        XCTAssertEqual("2000-01-01 · MSG", items[0].subtitle)
        XCTAssertEqual("phishin", items[0].artist)
    }

    func testLikedRecordsBecomeTrackRowsAndMetadataLessOnesAreOmitted() {
        let bare = LikedTrackRecord(trackId: "uuid-123", backend: "relisten", showDate: "", title: "", durationMs: 0)
        let items = LibrarySources.items(playlists: [], playlistTracks: [], likedTracks: [record("t1"), bare])
        XCTAssertEqual(["Tweezer"], items.map(\.name))
        XCTAssertFalse(items.contains { $0.name.contains("uuid-123") || $0.subtitle.contains("uuid-123") })
        XCTAssertEqual("t1", items[0].likedTrack?.trackId)
    }

    func testRecentlyAddedSortsUndatedLastAndIsStable() {
        let items = LibrarySources.items(
            playlists: [playlist("a", "Old", updated: 1), playlist("b", "New", updated: 9)],
            playlistTracks: [
                LocalPlaylistTrack(rowId: 1, playlistId: "a", backend: "phishin", trackId: "1", showDate: "d", title: "U1", durationMs: 0),
                LocalPlaylistTrack(rowId: 2, playlistId: "a", backend: "phishin", trackId: "2", showDate: "d", title: "U2", durationMs: 0),
            ],
            likedTracks: [record("t1", title: "Liked", likedAt: 5)]
        )
        let sorted = LibrarySources.sorted(items, by: .recentlyAdded)
        XCTAssertEqual(["New", "Liked", "Old", "U1", "U2"], sorted.map(\.name))
    }

    func testTitleAndArtistSorts() {
        let items = LibrarySources.items(
            playlists: [playlist("a", "zebra", updated: 1), playlist("b", "Apple", updated: 2)],
            playlistTracks: [], likedTracks: []
        )
        XCTAssertEqual(["Apple", "zebra"], LibrarySources.sorted(items, by: .title).map(\.name))
        XCTAssertEqual(["zebra", "Apple"], LibrarySources.sorted(items, by: .artist).map(\.name))
    }

    func testExternalLikedTracksUseSourceTitleAsSubtitle() {
        let archiveRec = LikedTrackRecord(
            trackId: "archive:stnickspicks2024.flac16/s1t01.mp3",
            backend: "archive",
            showDate: "",
            title: "Christmas Times",
            durationMs: 149_000,
            likedAt: 100,
            streamUrl: "https://archive.org/download/stnickspicks2024.flac16/s1t01.mp3",
            sourceTitle: "Saint Nick's Picks 2024"
        )
        let m3uRec = LikedTrackRecord(
            trackId: "m3u:abc123/0",
            backend: "m3u",
            showDate: "",
            title: "Stream Track",
            durationMs: 60_000,
            likedAt: 200,
            streamUrl: "https://example.com/t.mp3",
            sourceUrl: "https://example.com/list.m3u",
            sourceTitle: "My M3U Mix"
        )
        let items = LibrarySources.items(
            playlists: [], playlistTracks: [], likedTracks: [archiveRec, m3uRec]
        )
        XCTAssertEqual(2, items.count)
        XCTAssertEqual("Christmas Times", items[0].name)
        XCTAssertEqual("Saint Nick's Picks 2024", items[0].subtitle)
        XCTAssertEqual("Stream Track", items[1].name)
        XCTAssertEqual("My M3U Mix", items[1].subtitle)
    }

    func testLikedTrackUsesArtistNameWhenPresentAndFallsBackToSlug() {
        let withName = LikedTrackRecord(
            trackId: "t1", backend: "relisten", showDate: "1977-05-08",
            artistSlug: "grateful-dead", artistName: "Grateful Dead",
            title: "Scarlet Begonias", durationMs: 1000, likedAt: 100
        )
        let withoutName = LikedTrackRecord(
            trackId: "t2", backend: "relisten", showDate: "1997-11-22",
            artistSlug: "phish",
            title: "Tweezer", durationMs: 1000, likedAt: 50
        )
        let items = LibrarySources.items(
            playlists: [], playlistTracks: [], likedTracks: [withName, withoutName]
        )
        XCTAssertEqual("Grateful Dead", items.first { $0.id == "liked-t1" }?.artist)
        XCTAssertEqual("phish", items.first { $0.id == "liked-t2" }?.artist)
    }
}
