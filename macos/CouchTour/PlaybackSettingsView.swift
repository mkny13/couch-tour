import CouchTourKit
import SwiftUI

/// Playback preferences tab in macOS Settings (⌘,) (#49).
struct PlaybackSettingsView: View {
    @ObservedObject var settings: PlaybackSettings
    @ObservedObject var updater: UpdaterViewModel
    @ObservedObject var themeSettings: ThemeSettings
    @ObservedObject var listenBrainz: ListenBrainzService
    var onClearMeasuredLoudness: (() -> Void)? = nil
    @State private var loudnessCleared = false
    @State private var showDiagnostics = false
    @State private var listenBrainzToken = ""
    @State private var isTestingToken = false
    @State private var tokenTestResult: TokenCheckResult?

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $themeSettings.themeMode) {
                    ForEach(ThemeMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
            Section {
                Picker("Audio Quality", selection: $settings.audioQuality) {
                    ForEach(AudioQuality.allCases) { quality in
                        Text(quality.title).tag(quality)
                    }
                }
                Toggle("Gapless playback", isOn: $settings.gapless)
                Text("Takes effect when the next show or track starts. Tracks without the chosen format fall back to the other one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Skip filler tracks", isOn: $settings.skipFiller)
                Text("Automatically bypasses non-music tracks (intros, outros, tuning, stage banter, crowd noise, and stage announcements) during playback.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Level volume across sources", isOn: $settings.levelVolume)
                Text("Measures each recording's loudness in the background (30-second decoded slices, EBU R128 / BS.1770) and plays it back with a constant gain, so a quiet audience tape and a hot soundboard mix play at the same loudness. Google Cast sessions are excluded — the receiver decodes the audio.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Clear Measured Loudness") {
                        if let onClearMeasuredLoudness {
                            onClearMeasuredLoudness()
                        } else {
                            settings.clearMeasuredLoudness()
                        }
                        loudnessCleared = true
                    }
                    if loudnessCleared {
                        Spacer()
                        Text("Cleared")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("ListenBrainz") {
                Toggle("Submit listens to ListenBrainz", isOn: $listenBrainz.isEnabled)
                    .accessibilityIdentifier(AXIdentifiers.settingsListenBrainzToggle)
                SecureField("User token", text: $listenBrainzToken)
                    .onChange(of: listenBrainzToken) { _, newValue in
                        // onAppear loads the stored token, which lands here; re-saving it
                        // would clear a 401's "Invalid token" status (#1066).
                        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        let normalized: String? = trimmed.isEmpty ? nil : trimmed
                        guard normalized != listenBrainz.token else { return }
                        listenBrainz.setToken(newValue)
                        tokenTestResult = nil
                    }
                    .accessibilityIdentifier(AXIdentifiers.settingsListenBrainzToken)
                HStack {
                    Button("Test") {
                        testListenBrainzToken()
                    }
                    .disabled(isTestingToken || listenBrainzToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier(AXIdentifiers.settingsListenBrainzTest)
                    Spacer()
                    if isTestingToken {
                        ProgressView()
                            .controlSize(.small)
                    } else if let statusText = listenBrainzStatusText {
                        Text(statusText)
                            .font(.caption)
                            .foregroundStyle(listenBrainzStatusColor)
                            .accessibilityIdentifier(AXIdentifiers.settingsListenBrainzStatus)
                    }
                }
                if listenBrainz.pendingCount > 0 {
                    Text("\(listenBrainz.pendingCount) pending listen\(listenBrainz.pendingCount == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("Counts a listen after 30 seconds of playback. Your token is stored in the macOS Keychain and never synced.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Software Updates") {
                Toggle("Automatically check for updates", isOn: $updater.automaticallyChecksForUpdates)
                Button("Check for Updates...") {
                    updater.checkForUpdates()
                }
                .disabled(!updater.canCheckForUpdates)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            Section {
                Toggle("Include diagnostics with feedback", isOn: $settings.includeDiagnostics)
                Text("When on, Send Feedback copies the last 200 diagnostics log lines to the clipboard and adds a short summary to the GitHub issue. Tokens and codes are redacted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Diagnostics…") { showDiagnostics = true }
                    .accessibilityIdentifier(AXIdentifiers.settingsDiagnosticsOpen)
                Text(Bundle.main.appVersionString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showDiagnostics) { DiagnosticsView() }
        .onAppear {
            listenBrainzToken = listenBrainz.token ?? ""
        }
    }

    private var listenBrainzStatusText: String? {
        switch tokenTestResult {
        case .valid(let userName):
            return "Valid for \(userName)"
        case .invalid:
            return "Invalid token"
        case .failed(let message):
            return "Test failed (\(message))"
        case nil:
            return listenBrainz.tokenInvalid ? "Invalid token" : nil
        }
    }

    private var listenBrainzStatusColor: Color {
        if case .valid = tokenTestResult { return .green }
        return .red
    }

    private func testListenBrainzToken() {
        guard !isTestingToken else { return }
        isTestingToken = true
        tokenTestResult = nil
        let candidate = listenBrainzToken
        Task {
            tokenTestResult = await listenBrainz.validateToken(candidate)
            isTestingToken = false
        }
    }
}
