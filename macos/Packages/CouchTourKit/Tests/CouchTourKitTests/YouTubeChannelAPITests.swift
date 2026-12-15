import XCTest
@testable import CouchTourKit

final class YouTubeChannelAPITests: XCTestCase {
    private var server: MockServer!

    override func setUp() {
        super.setUp()
        server = MockServer()
        server.start()
        YouTubeAPI.baseURL = URL(string: "https://mock.test/youtube/v3")!
        YouTubeAPI.apiKey = "test-api-key"
    }

    override func tearDown() {
        server.shutdown()
        YouTubeAPI.baseURL = URL(string: "https://www.googleapis.com/youtube/v3")!
        YouTubeAPI.apiKey = nil
        super.tearDown()
    }

    func testChannelDecodesFoundResponse() async throws {
        server.enqueue(#"""
        {
          "items": [
            {
              "id": "UC1234567890abcdef123456",
              "snippet": {
                "title": "Phish",
                "thumbnails": {
                  "default": { "url": "https://yt3.ggpht.com/default.jpg" },
                  "high": { "url": "https://yt3.ggpht.com/high.jpg" }
                }
              },
              "contentDetails": {
                "relatedPlaylists": {
                  "uploads": "UU1234567890abcdef123456"
                }
              }
            }
          ]
        }
        """#)

        let info = try await YouTubeAPI.channel(locator: .channelId("UC1234567890abcdef123456"))

        XCTAssertEqual(
            ChannelInfo(
                channelId: "UC1234567890abcdef123456",
                title: "Phish",
                thumbnailURL: "https://yt3.ggpht.com/high.jpg",
                uploadsPlaylistId: "UU1234567890abcdef123456"
            ),
            info
        )
    }

    func testChannelEmptyItemsThrowsNotFound() async {
        server.enqueue(#"{"items":[]}"#)

        do {
            _ = try await YouTubeAPI.channel(locator: .handle("missing"))
            XCTFail("Expected YouTubeAPIError.notFound")
        } catch let error as YouTubeAPIError {
            XCTAssertEqual(.notFound, error)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testChannelRequestURLsForLocatorKindsAndCustomFallback() async throws {
        let foundJSON = #"""
        {
          "items": [
            {
              "id": "UCabc",
              "snippet": { "title": "Band" },
              "contentDetails": { "relatedPlaylists": { "uploads": "UUabc" } }
            }
          ]
        }
        """#

        // .channelId
        server.enqueue(foundJSON)
        _ = try await YouTubeAPI.channel(locator: .channelId("UCabc"))
        let idReq = try XCTUnwrap(server.takeRequest())
        XCTAssertEqual(["youtube", "v3", "channels"], idReq.pathSegments)
        XCTAssertEqual("snippet,contentDetails", idReq.queryValue("part"))
        XCTAssertEqual("UCabc", idReq.queryValue("id"))
        XCTAssertEqual("test-api-key", idReq.queryValue("key"))

        // .handle
        server.enqueue(foundJSON)
        _ = try await YouTubeAPI.channel(locator: .handle("phish"))
        let handleReq = try XCTUnwrap(server.takeRequest())
        XCTAssertEqual("@phish", handleReq.queryValue("forHandle"))

        // .user
        server.enqueue(foundJSON)
        _ = try await YouTubeAPI.channel(locator: .user("phishuser"))
        let userReq = try XCTUnwrap(server.takeRequest())
        XCTAssertEqual("phishuser", userReq.queryValue("forUsername"))

        // .custom: tries forHandle=@name first, falls back to forUsername=name when empty
        server.enqueue(#"{"items":[]}"#)
        server.enqueue(foundJSON)
        let fallbackInfo = try await YouTubeAPI.channel(locator: .custom("customband"))
        XCTAssertEqual("UCabc", fallbackInfo.channelId)
        let firstCustomReq = try XCTUnwrap(server.takeRequest())
        let secondCustomReq = try XCTUnwrap(server.takeRequest())
        XCTAssertEqual("@customband", firstCustomReq.queryValue("forHandle"))
        XCTAssertEqual("customband", secondCustomReq.queryValue("forUsername"))
    }

    func testPlaylistVideosPagesWithNextPageTokenAndStopsAtCap() async throws {
        server.enqueue(#"""
        {
          "nextPageToken": "PAGE2",
          "items": [
            {
              "snippet": { "title": "First", "position": 0 },
              "contentDetails": { "videoId": "vid1", "videoPublishedAt": "2024-01-01T00:00:00Z" }
            },
            {
              "snippet": { "title": "Second", "position": 1 },
              "contentDetails": { "videoId": "vid2", "videoPublishedAt": "2024-01-02T00:00:00Z" }
            }
          ]
        }
        """#)
        server.enqueue(#"""
        {
          "nextPageToken": "PAGE3",
          "items": [
            {
              "snippet": { "title": "Third", "position": 2 },
              "contentDetails": { "videoId": "vid3", "videoPublishedAt": "2024-01-03T00:00:00Z" }
            },
            {
              "snippet": { "title": "Fourth", "position": 3 },
              "contentDetails": { "videoId": "vid4", "videoPublishedAt": "2024-01-04T00:00:00Z" }
            }
          ]
        }
        """#)

        let videos = try await YouTubeAPI.playlistVideos(playlistId: "UUabc", max: 3)

        XCTAssertEqual(["vid1", "vid2", "vid3"], videos.map(\.videoId))
        XCTAssertEqual([0, 1, 2], videos.map(\.position))
        let expectedMs = Int64(ISO8601DateFormatter().date(from: "2024-01-01T00:00:00Z")!.timeIntervalSince1970 * 1000)
        XCTAssertEqual(expectedMs, videos.first?.publishedAtMs)

        let req1 = try XCTUnwrap(server.takeRequest())
        XCTAssertEqual(["youtube", "v3", "playlistItems"], req1.pathSegments)
        XCTAssertEqual("snippet,contentDetails", req1.queryValue("part"))
        XCTAssertEqual("UUabc", req1.queryValue("playlistId"))
        XCTAssertEqual("50", req1.queryValue("maxResults"))
        XCTAssertNil(req1.queryValue("pageToken"))

        let req2 = try XCTUnwrap(server.takeRequest())
        XCTAssertEqual("PAGE2", req2.queryValue("pageToken"))
        XCTAssertNil(server.takeRequest(), "should stop once max=3 is reached without fetching PAGE3")
    }

    func testPlaylistsDecodesPagedResponse() async throws {
        server.enqueue(#"""
        {
          "nextPageToken": "PL2",
          "items": [
            {
              "id": "PL_one",
              "snippet": {
                "title": "Summer 2024",
                "thumbnails": { "medium": { "url": "https://i.ytimg.com/pl1.jpg" } }
              },
              "contentDetails": { "itemCount": 14 }
            }
          ]
        }
        """#)
        server.enqueue(#"""
        {
          "items": [
            {
              "id": "PL_two",
              "snippet": { "title": "Fall 2024" },
              "contentDetails": { "itemCount": 8 }
            }
          ]
        }
        """#)

        let playlists = try await YouTubeAPI.playlists(channelId: "UCabc")

        XCTAssertEqual(
            [
                ChannelPlaylist(id: "PL_one", title: "Summer 2024", thumbnailURL: "https://i.ytimg.com/pl1.jpg", itemCount: 14),
                ChannelPlaylist(id: "PL_two", title: "Fall 2024", thumbnailURL: nil, itemCount: 8),
            ],
            playlists
        )
        let req1 = try XCTUnwrap(server.takeRequest())
        XCTAssertEqual(["youtube", "v3", "playlists"], req1.pathSegments)
        XCTAssertEqual("UCabc", req1.queryValue("channelId"))
        let req2 = try XCTUnwrap(server.takeRequest())
        XCTAssertEqual("PL2", req2.queryValue("pageToken"))
    }

    func testNoRequestIsMadeWhenApiKeyIsUnsetOrBlank() async {
        for key in [nil, "", "   "] as [String?] {
            YouTubeAPI.apiKey = key

            do {
                _ = try await YouTubeAPI.channel(locator: .channelId("UCabc"))
                XCTFail("Expected missingApiKey")
            } catch let error as YouTubeAPIError {
                XCTAssertEqual(.missingApiKey, error)
            } catch {
                XCTFail("Unexpected error: \(error)")
            }

            do {
                _ = try await YouTubeAPI.playlistVideos(playlistId: "UUabc")
                XCTFail("Expected missingApiKey")
            } catch let error as YouTubeAPIError {
                XCTAssertEqual(.missingApiKey, error)
            } catch {
                XCTFail("Unexpected error: \(error)")
            }

            do {
                _ = try await YouTubeAPI.playlists(channelId: "UCabc")
                XCTFail("Expected missingApiKey")
            } catch let error as YouTubeAPIError {
                XCTAssertEqual(.missingApiKey, error)
            } catch {
                XCTFail("Unexpected error: \(error)")
            }

            XCTAssertNil(server.takeRequest(), "No HTTP request may be sent without an API key")
        }
    }
}
