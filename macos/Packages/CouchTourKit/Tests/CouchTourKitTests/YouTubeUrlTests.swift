import XCTest
@testable import CouchTourKit

final class YouTubeUrlTests: XCTestCase {

    func testValidYouTubeUrlsParseToExpectedRefs() {
        let cases: [(String, YouTubeRef)] = [
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", .video("dQw4w9WgXcQ")),
            ("  https://youtube.com/watch?v=abc_DEF-123  ", .video("abc_DEF-123")),
            ("https://m.youtube.com/watch?v=dQw4w9WgXcQ&t=42s&si=track123", .video("dQw4w9WgXcQ")),
            ("https://music.youtube.com/watch?v=dQw4w9WgXcQ&feature=share", .video("dQw4w9WgXcQ")),
            ("https://youtu.be/dQw4w9WgXcQ", .video("dQw4w9WgXcQ")),
            ("https://youtu.be/dQw4w9WgXcQ?si=share123&t=90", .video("dQw4w9WgXcQ")),
            ("https://www.youtube.com/shorts/dQw4w9WgXcQ?feature=share", .video("dQw4w9WgXcQ")),
            ("https://www.youtube.com/live/dQw4w9WgXcQ?si=live123", .video("dQw4w9WgXcQ")),
            ("https://www.youtube.com/playlist?list=PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf",
             .playlist("PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf", startVideoId: nil)),
            ("https://music.youtube.com/playlist?list=OLAK5uy_n9abcdefghijklmno&si=xyz",
             .playlist("OLAK5uy_n9abcdefghijklmno", startVideoId: nil)),
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLabc123_def&index=3&pp=iAQB",
             .playlist("PLabc123_def", startVideoId: "dQw4w9WgXcQ")),
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=RDdQw4w9WgXcQ&start_radio=1",
             .video("dQw4w9WgXcQ")),
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=",
             .video("dQw4w9WgXcQ")),
            ("https://www.youtube.com/playlist?list=WL",
             .playlist("WL", startVideoId: nil)),
            ("https://www.youtube.com/playlist?list=\(String(repeating: "a", count: 64))",
             .playlist(String(repeating: "a", count: 64), startVideoId: nil)),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(expected, parseYouTubeUrl(input), "Failed for: \(input)")
        }
    }

    func testInvalidYouTubeUrlsReturnNil() {
        let cases = [
            "",
            "http://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "https://vimeo.com/12345678901",
            "https://notyoutube.com/watch?v=dQw4w9WgXcQ",
            "https://www.youtube.com/watch?v=1234567890",
            "https://www.youtube.com/watch?v=123456789012",
            "https://www.youtube.com/watch?v=dQw4w9Wg%20Q",
            "https://www.youtube.com/watch?v=dQw4w9Wg.cQ",
            "https://www.youtube.com/watch?v=dQw4w9Wg!cQ",
            "https://www.youtube.com/playlist?list=",
            "https://www.youtube.com/playlist?list=RDdQw4w9WgXcQ",
            "https://www.youtube.com/playlist?list=PLbad%20id",
            "https://www.youtube.com/playlist?list=A",
            "https://www.youtube.com/playlist?list=\(String(repeating: "a", count: 65))",
            "https://www.youtube.com/@phish",
            "https://youtu.be/",
            "https://youtu.be/dQw4w9WgXcQ/extra",
        ]
        for input in cases {
            XCTAssertNil(parseYouTubeUrl(input), "Expected nil for: \(input)")
        }
    }
}
