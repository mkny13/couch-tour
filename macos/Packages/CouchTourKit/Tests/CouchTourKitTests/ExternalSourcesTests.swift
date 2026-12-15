import XCTest
@testable import CouchTourKit

final class ExternalSourcesTests: XCTestCase {
    private func fixtureQueue() throws -> ExternalQueue {
        try parseArchiveMetadata(
            identifier: "stnickspicks2024.flac16",
            data: fixtureData("archive_stnickspicks2024_metadata.json"))
    }

    func testFixtureYields63TracksInFourSets() throws {
        let q = try fixtureQueue()
        XCTAssertEqual("Saint Nick's Picks - Christmas Compilation 2024", q.title)
        XCTAssertEqual(63, q.tracks.count)
        var sets: [String] = []
        for t in q.tracks where sets.last != t.setName { sets.append(t.setName) }
        XCTAssertEqual(["Set 1", "Set 2", "Set 3", "Set 4"], sets)
        let first = q.tracks[0]
        XCTAssertEqual(149_000, first.durationMs)
        XCTAssertEqual("https://archive.org/download/stnickspicks2024.flac16/stnickspicks2024s1t01.mp3", first.url)
        XCTAssertEqual("https://archive.org/download/stnickspicks2024.flac16/stnickspicks2024s1t01.png", first.waveformURL)
        XCTAssertTrue(first.title.hasPrefix("Christmas Times a Comin'"))
        XCTAssertEqual(Array(0..<63), q.tracks.map(\.position))
    }

    private func meta(_ files: String, title: String? = "T") -> Data {
        let t = title.map { "\"title\":\"\($0)\"," } ?? ""
        return Data("{\"metadata\":{\(t)\"identifier\":\"x\"},\"files\":[\(files)]}".utf8)
    }

    func testLengthFormats() throws {
        func ms(_ len: String) throws -> Int64 {
            try parseArchiveMetadata(identifier: "x", data: meta("{\"name\":\"a.mp3\",\"length\":\"\(len)\"}")).tracks[0].durationMs
        }
        XCTAssertEqual(149_310, try ms("149.31"))
        XCTAssertEqual(149_000, try ms("149"))
        XCTAssertEqual(149_000, try ms("02:29"))
        XCTAssertEqual(3_749_000, try ms("1:02:29"))
        XCTAssertEqual(0, try ms("garbage"))
        let none = try parseArchiveMetadata(identifier: "x", data: meta("{\"name\":\"a.mp3\"}"))
        XCTAssertEqual(0, none.tracks[0].durationMs)
    }

    func testFallbacksAndNonPatternOrdering() throws {
        let q = try parseArchiveMetadata(identifier: "my.id", data: meta(
            "{\"name\":\"b b.MP3\",\"track\":\"2\"},{\"name\":\"a.mp3\",\"track\":\"10\",\"title\":\"Ten\"},{\"name\":\"c.mp3\",\"track\":\"1\"},{\"name\":\"c.flac\"}",
            title: nil))
        XCTAssertEqual("my.id", q.title)
        XCTAssertEqual(["c", "b b", "Ten"], q.tracks.map(\.title))
        XCTAssertTrue(q.tracks.allSatisfy { $0.setName == "" })
        XCTAssertEqual("https://archive.org/download/my.id/b%20b.MP3", q.tracks[1].url)
    }

    // #1080: each MP3 track carries its FLAC original so Lossless plays it.
    func testFlacPairing() throws {
        let q = try parseArchiveMetadata(identifier: "my.id", data: meta("""
            {"name":"t01.flac","format":"Flac","track":"1"},{"name":"t01.mp3","format":"VBR MP3","track":"1"},\
            {"name":"x.flac","format":"Flac"},{"name":"y.mp3","format":"VBR MP3","original":"x.flac","track":"2"},\
            {"name":"z.mp3","format":"VBR MP3","track":"3"},\
            {"name":"w.flac","format":"Flac"},{"name":"w_64kb.mp3","format":"64Kbps MP3","track":"4"},{"name":"w.mp3","format":"VBR MP3","track":"4"},\
            {"name":"a b.flac","format":"Flac"},{"name":"a b.mp3","format":"VBR MP3","track":"5"}
            """))
        XCTAssertEqual(["t01.mp3", "y.mp3", "z.mp3", "w.mp3", "a b.mp3"], q.tracks.map(\.id))
        let base = "https://archive.org/download/my.id/"
        XCTAssertEqual(["t01.mp3", "y.mp3", "z.mp3", "w.mp3", "a%20b.mp3"].map { base + $0 }, q.tracks.map(\.url))
        XCTAssertEqual([base + "t01.flac", base + "x.flac", nil, base + "w.flac", base + "a%20b.flac"], q.tracks.map(\.flacUrl))
    }

    func testPrefersVbrOver64Kbps() throws {
        let q = try parseArchiveMetadata(identifier: "x", data: meta(
            "{\"name\":\"s1t01_64kb.mp3\",\"format\":\"64Kbps MP3\",\"original\":\"s1t01.flac\"},{\"name\":\"s1t01.mp3\",\"format\":\"VBR MP3\",\"original\":\"s1t01.flac\"}"))
        XCTAssertEqual(1, q.tracks.count)
        XCTAssertTrue(q.tracks[0].url.hasSuffix("/s1t01.mp3"))
    }

    func testNoMp3FilesIsEmptyNotError() throws {
        XCTAssertEqual(0, try parseArchiveMetadata(identifier: "x", data: meta("{\"name\":\"a.flac\"}")).tracks.count)
    }

    // MARK: M3U

    func testM3uExtinfPairing() {
        let r = parseM3u("#EXTM3U\n#EXTINF:120,Artist - One\nhttps://a.example/x/one.mp3\n#EXTINF:-1,Two\nhttps://a.example/two.mp3\nhttps://a.example/th%20ree.mp3\n#EXTINF:abc, Four \nhttps://a.example/four.mp3\n#EXTVLCOPT:foo\n")
        XCTAssertEqual(4, r.entries.count)
        XCTAssertEqual(0, r.rejectedCount)
        XCTAssertFalse(r.unsupportedHls)
        // #1082: an `Artist - Title` label splits so the artist shows per track.
        XCTAssertEqual(["One", "Two", "th ree", "Four"], r.entries.map(\.title))
        XCTAssertEqual(["Artist", nil, nil, nil], r.entries.map(\.artist))
        XCTAssertEqual([120_000, 0, 0, 0], r.entries.map(\.durationMs))
        XCTAssertEqual("https://a.example/x/one.mp3", r.entries[0].url)
    }

    func testM3uArtistSplitSkipsDatesAndEmptyParts() {
        let r = parseM3u("#EXTINF:1,Phish - 1997-12-31 Set 2\nhttps://a.example/a.mp3\n#EXTINF:1, - Lonely\nhttps://a.example/b.mp3\n#EXTINF:1,Band Name - Song - Live\nhttps://a.example/c.mp3\n")
        XCTAssertEqual(["Phish - 1997-12-31 Set 2", "- Lonely", "Song - Live"], r.entries.map(\.title))
        XCTAssertEqual([nil, nil, "Band Name"], r.entries.map(\.artist))
    }

    // #1082: Mistletapes-style items carry the artist per file, not in the title.
    func testArchivePerFileArtistThenCreatorThenNil() throws {
        let q = try parseArchiveMetadata(identifier: "x", data: meta(
            "{\"name\":\"01.mp3\",\"track\":\"1\",\"title\":\"Song A\",\"artist\":\" Band A \",\"creator\":\"Ignored\"}," +
            "{\"name\":\"02.mp3\",\"track\":\"2\",\"title\":\"Song B\",\"creator\":\"Band B\"}," +
            "{\"name\":\"03.mp3\",\"track\":\"3\",\"title\":\"Song C\",\"artist\":\"  \"}," +
            "{\"name\":\"04.mp3\",\"track\":\"4\",\"title\":\"Song D\"}"))
        XCTAssertEqual(["Song A", "Song B", "Song C", "Song D"], q.tracks.map(\.title))
        XCTAssertEqual(["Band A", "Band B", nil, nil], q.tracks.map(\.artist))
    }

    func testFixtureFallsBackToPerFileCreator() throws {
        // stnickspicks has no per-file `artist`, only `creator`.
        XCTAssertEqual(["Saint Nick Picks"], Set(try fixtureQueue().tracks.map(\.artist)).map { $0 })
    }

    func testM3uCrlfAndBom() {
        let r = parseM3u("\u{FEFF}#EXTM3U\r\n#EXTINF:5,A\r\nhttps://a.example/a.mp3\r\n")
        XCTAssertEqual(1, r.entries.count)
        XCTAssertEqual("A", r.entries[0].title)
        XCTAssertEqual(5_000, r.entries[0].durationMs)
    }

    func testM3uRejectsRelativeHttpAndMalformedAndCounts() {
        let r = parseM3u("a/b.mp3\nhttp://a.example/x.mp3\nhttps://\nnot a url\nhttps://ok.example/ok.mp3\n")
        XCTAssertEqual(1, r.entries.count)
        XCTAssertEqual(4, r.rejectedCount)
    }

    func testM3uRejectsHls() {
        for marker in ["#EXT-X-TARGETDURATION:10", "#EXT-X-STREAM-INF:BANDWIDTH=1"] {
            let r = parseM3u("#EXTM3U\n\(marker)\nhttps://a.example/seg.ts\n")
            XCTAssertTrue(r.unsupportedHls)
            XCTAssertTrue(r.entries.isEmpty)
        }
    }

    func testM3uArchiveEntriesGetWaveform() {
        let r = parseM3u("https://archive.org/download/id/f.mp3\nhttps://a.example/g.mp3\n")
        XCTAssertEqual("https://archive.org/download/id/f.png", r.entries[0].waveformURL)
        XCTAssertNil(r.entries[1].waveformURL)
    }

    // MARK: URL recognition

    func testUrlRecognitionTable() {
        let cases: [(String, ExternalSourceRef?)] = [
            ("https://archive.org/details/stnickspicks2024.flac16", .archive("stnickspicks2024.flac16")),
            ("  https://www.archive.org/details/abc/def?x=1#frag  ", .archive("abc")),
            ("https://archive.org/details/abc?tab=x", .archive("abc")),
            ("http://archive.org/details/abc", nil),
            ("https://archive.org/details/", nil),
            ("https://archive.org/details/bad%20id", nil),
            ("https://archive.org/download/abc/x.mp3", nil),
            ("https://example.com/p.m3u", .m3u("https://example.com/p.m3u")),
            ("https://example.com/P.M3U8?token=1", .m3u("https://example.com/P.M3U8?token=1")),
            ("http://example.com/p.m3u", nil),
            ("https://example.com/p.mp3", nil),
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", .youtube(.video("dQw4w9WgXcQ"))),
            ("https://youtu.be/dQw4w9WgXcQ", .youtube(.video("dQw4w9WgXcQ"))),
            ("https://www.youtube.com/playlist?list=PL123456", .youtube(.playlist("PL123456", startVideoId: nil))),
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123456", .youtube(.playlist("PL123456", startVideoId: "dQw4w9WgXcQ"))),
            ("hello", nil),
            ("", nil),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(expected, parseExternalSourceUrl(input), input)
        }
    }

    func testIdentifierValidation() {
        XCTAssertTrue(isValidArchiveIdentifier("a.B_c-1"))
        XCTAssertFalse(isValidArchiveIdentifier("a/b"))
        XCTAssertFalse(isValidArchiveIdentifier(""))
        XCTAssertFalse(isValidArchiveIdentifier("a b"))
    }

    func testFetchRejectsBadIdentifierBeforeNetwork() async {
        do {
            _ = try await fetchArchiveItem(identifier: "../etc")
            XCTFail("expected throw")
        } catch {
            XCTAssertEqual(error as? ExternalSourceError, .invalidIdentifier)
        }
    }
}
