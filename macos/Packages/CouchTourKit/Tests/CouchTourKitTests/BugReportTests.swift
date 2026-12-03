import XCTest
@testable import CouchTourKit

/// In-app bug report (#902): request building and the POST to the sync Worker's /feedback.
final class BugReportTests: XCTestCase {
    private var server: MockServer!

    override func setUp() {
        super.setUp()
        server = MockServer()
        server.start()
        SyncAPI.baseURL = URL(string: "https://mock.test")!
    }

    override func tearDown() {
        server.shutdown()
        SyncAPI.baseURL = SyncConfig.prodBaseURL
        super.tearDown()
    }

    private func report(tail: String = "line1\nline2") -> BugReport {
        BugReport(
            title: "Search broken", description: "Nothing shows", appVersion: "0.91",
            device: "Mac15,6", osVersion: "15.1", screen: "Home", channel: "Beta",
            diagnosticsSummary: "last sync result: ok", diagnosticsTail: tail)
    }

    func testRequestBodyCarriesEveryFieldAndNoLabelsOrRepo() throws {
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: report().requestBody()) as? [String: Any])
        XCTAssertEqual("Search broken", obj["title"] as? String)
        XCTAssertEqual("Nothing shows", obj["description"] as? String)
        XCTAssertEqual("macOS", obj["platform"] as? String)
        XCTAssertEqual("0.91", obj["appVersion"] as? String)
        XCTAssertEqual("Mac15,6", obj["device"] as? String)
        XCTAssertEqual("15.1", obj["osVersion"] as? String)
        XCTAssertEqual("Home", obj["screen"] as? String)
        XCTAssertEqual("Beta", obj["channel"] as? String)
        XCTAssertEqual("last sync result: ok", obj["diagnosticsSummary"] as? String)
        XCTAssertEqual("line1\nline2", obj["diagnosticsTail"] as? String)
        XCTAssertNil(obj["labels"])
        XCTAssertNil(obj["repo"])
    }

    func testDiagnosticsTailIsCappedKeepingNewestLines() throws {
        let big = (1...5000).map { "line_\($0) " + String(repeating: "x", count: 20) }.joined(separator: "\n")
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: report(tail: big).requestBody()) as? [String: Any])
        let tail = try XCTUnwrap(obj["diagnosticsTail"] as? String)
        XCTAssertLessThanOrEqual(tail.count, bugReportMaxTailChars)
        XCTAssertTrue(tail.contains("line_5000"))
        XCTAssertFalse(tail.contains("line_1 "))
    }

    func testClipboardTextHoldsTheWholeReport() {
        let text = report().clipboardText
        for expected in ["Search broken", "Nothing shows", "0.91", "Mac15,6", "line1\nline2"] {
            XCTAssertTrue(text.contains(expected), expected)
        }
    }

    func testSubmitPostsToFeedbackWithTokenAndReturnsIssue() async throws {
        server.enqueue(#"{"number":42,"url":"https://github.com/mkny13/couch-tour/issues/42"}"#)
        let result = try await SyncAPI.submitFeedback(report().requestBody(), token: "tok123")
        XCTAssertEqual(42, result.number)
        XCTAssertEqual("https://github.com/mkny13/couch-tour/issues/42", result.url)
        let req = try XCTUnwrap(server.takeRequest())
        XCTAssertEqual("POST", req.httpMethod)
        XCTAssertEqual("/feedback", req.url?.path)
        XCTAssertEqual("Bearer tok123", req.value(forHTTPHeaderField: "Authorization"))
    }

    func testSubmitWithoutTokenSendsNoAuthorization() async throws {
        server.enqueue(#"{"number":1,"url":"https://github.com/x/y/issues/1"}"#)
        _ = try await SyncAPI.submitFeedback(report().requestBody(), token: nil)
        XCTAssertNil(try XCTUnwrap(server.takeRequest()).value(forHTTPHeaderField: "Authorization"))
    }

    func testFailureFallsBackToClipboardTextAndSaysSo() async {
        server.enqueue(#"{"error":"could not file the report"}"#, code: 502)
        let outcome = await submitBugReport(report(), token: nil)
        guard case .copiedInstead(let clipboard, _) = outcome else { return XCTFail("expected fallback") }
        XCTAssertTrue(clipboard.contains("Nothing shows"))
    }

    func testSuccessReturnsFiled() async {
        server.enqueue(#"{"number":7,"url":"https://github.com/mkny13/couch-tour/issues/7"}"#)
        let outcome = await submitBugReport(report(), token: nil)
        guard case .filed(let result) = outcome else { return XCTFail("expected filed") }
        XCTAssertEqual(7, result.number)
    }
}
