import AppKit
import CouchTourKit
import SwiftUI

/// macOS parity with Android's bug report form (#87, D180, #902). The button opens an in-app
/// sheet (title + description, diagnostics attached automatically) that POSTs to the sync
/// Worker, which files the GitHub issue with its own token — so a reporter with no GitHub
/// account, or a managed one that can't post on this repo, still gets through. On failure the
/// report goes to the clipboard and the sheet says so.
struct FeedbackButton: View {
    /// The breadcrumb's leaf (ThreePaneRootView.swift). `SidebarSection` used to supply this and went
    /// away with the sidebar (D203) — no loss: "1997-11-17" or "Grateful Dead" tells you far
    /// more about where a report came from than "Artists" ever did.
    let currentScreen: String
    @EnvironmentObject private var appModel: AppModel
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            Image(systemName: "questionmark.bubble")
        }
        .buttonStyle(.borderless)
        .help("Send Feedback")
        .accessibilityIdentifier(AXIdentifiers.feedbackButton)
        .sheet(isPresented: $showing) {
            BugReportSheet(currentScreen: currentScreen) { showing = false }
                .environmentObject(appModel)
        }
    }
}

private struct BugReportSheet: View {
    let currentScreen: String
    let onClose: () -> Void
    @EnvironmentObject private var appModel: AppModel
    @State private var title = ""
    @State private var details = ""
    @State private var sending = false
    @State private var outcome: BugReportOutcome?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Report a problem").font(.headline)
            switch outcome {
            case .filed(let result):
                Text("Thanks! Filed as issue #\(result.number).")
                if let url = URL(string: result.url) { Link(result.url, destination: url) }
            case .copiedInstead(_, let reason):
                Text("\(reason), so your report was copied to the clipboard. You can paste it into an issue at github.com/mkny13/couch-tour.")
            case nil:
                TextField("Title", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier(AXIdentifiers.feedbackTitle)
                TextEditor(text: $details)
                    .frame(minHeight: 120)
                    .border(Color.secondary.opacity(0.3))
                    .accessibilityIdentifier(AXIdentifiers.feedbackDescription)
                if appModel.playbackSettings.includeDiagnostics {
                    Text("Recent diagnostics are attached automatically.").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                if outcome == nil {
                    Button("Cancel", action: onClose).disabled(sending)
                    Button(sending ? "Sending…" : "Send") { Task { await send() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(sending || title.trimmingCharacters(in: .whitespaces).isEmpty
                                  || details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier(AXIdentifiers.feedbackSend)
                } else {
                    Button("Done", action: onClose).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func send() async {
        sending = true
        defer { sending = false }
        var summary = ""
        var tail = ""
        if appModel.playbackSettings.includeDiagnostics, let log = Diagnostics.log {
            log.flush()
            tail = log.tailLines(200).joined(separator: "\n")
            summary = log.summaryLines()
        }
        let report = BugReport(
            title: String(title.trimmingCharacters(in: .whitespaces).prefix(200)),
            description: String(details.trimmingCharacters(in: .whitespacesAndNewlines).prefix(8000)),
            appVersion: Bundle.main.appMarketingVersion,
            device: hardwareModel(),
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            screen: currentScreen,
            channel: buildChannel,
            diagnosticsSummary: summary,
            diagnosticsTail: tail)
        let result = await submitBugReport(report, token: appModel.syncSession.feedbackToken)
        if case .copiedInstead(let clipboard, _) = result {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(clipboard, forType: .string)
        }
        outcome = result
    }

    private var buildChannel: String {
        #if BETA
        "Beta"
        #else
        "Production"
        #endif
    }

    private func hardwareModel() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Unknown Mac" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }
}
