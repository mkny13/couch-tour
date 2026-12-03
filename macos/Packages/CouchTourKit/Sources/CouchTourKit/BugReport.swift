import Foundation

/// Mirrors the sync Worker's cap on `diagnosticsTail` (sync/src/index.ts); the Worker rejects more.
public let bugReportMaxTailChars = 30_000
private let bugReportMaxSummaryChars = 2_000

/// An in-app bug report (#902). It is POSTed to the sync Worker, which files the GitHub issue
/// with its own token, so the reporter needs no GitHub account.
public struct BugReport: Sendable {
    public let title: String
    public let description: String
    public let appVersion: String
    public let device: String
    public let osVersion: String
    public let screen: String
    public let channel: String
    public let diagnosticsSummary: String
    public let diagnosticsTail: String

    public init(
        title: String, description: String, appVersion: String, device: String, osVersion: String,
        screen: String, channel: String, diagnosticsSummary: String = "", diagnosticsTail: String = ""
    ) {
        self.title = title
        self.description = description
        self.appVersion = appVersion
        self.device = device
        self.osVersion = osVersion
        self.screen = screen
        self.channel = channel
        self.diagnosticsSummary = diagnosticsSummary
        self.diagnosticsTail = diagnosticsTail
    }

    public func requestBody() throws -> Data {
        let payload: [String: String] = [
            "title": title,
            "description": description,
            "platform": "macOS",
            "appVersion": appVersion,
            "device": device,
            "osVersion": osVersion,
            "screen": screen,
            "channel": channel,
            "diagnosticsSummary": String(diagnosticsSummary.suffix(bugReportMaxSummaryChars)),
            // Keep the newest lines: the end of the log is where the failure is.
            "diagnosticsTail": String(diagnosticsTail.suffix(bugReportMaxTailChars)),
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    /// What lands on the clipboard if submitting fails, so the report can be filed by hand.
    public var clipboardText: String {
        var text = "\(title)\n\n\(description)\n\nPlatform: macOS\nApp version: \(appVersion)\n"
        text += "Device: \(device)\nOS: \(osVersion)\nScreen: \(screen)\nChannel: \(channel)\n"
        if !diagnosticsSummary.isEmpty { text += "\n\(diagnosticsSummary)\n" }
        if !diagnosticsTail.isEmpty { text += "\n\(diagnosticsTail)\n" }
        return text
    }
}

public struct FeedbackResult: Decodable, Sendable {
    public let number: Int
    public let url: String
}

public enum BugReportOutcome: Sendable {
    case filed(FeedbackResult)
    /// The report did not reach GitHub. The caller copies `clipboard` and shows `reason`.
    case copiedInstead(clipboard: String, reason: String)
}

/// Submits `report`; on any failure hands back the clipboard text instead so nothing is lost.
public func submitBugReport(_ report: BugReport, token: String?) async -> BugReportOutcome {
    do {
        return .filed(try await SyncAPI.submitFeedback(try report.requestBody(), token: token))
    } catch {
        let rateLimited = (error as? SyncException)?.code == 429
        return .copiedInstead(
            clipboard: report.clipboardText,
            reason: rateLimited ? "Too many reports just now" : "Couldn't reach the server")
    }
}
