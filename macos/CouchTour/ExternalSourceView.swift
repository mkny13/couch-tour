import CouchTourKit
import SwiftUI

/// An archive.org item or M3U playlist (#882). Fetches fresh on every open, so an edited M3U
/// shows its current entries; the fetch also upserts the source into `ExternalSourcesStore` so
/// `m3u:` resume can map its hash back to the URL.
struct ExternalSourceView: View {
    let ref: ExternalSourceRef
    let initialTitle: String
    var loadSource: (ExternalSourceRef) async throws -> (title: String, tracks: [PlayableTrack], skipped: Int) = loadExternalSource

    @EnvironmentObject private var player: Player
    @EnvironmentObject private var store: ExternalSourcesStore
    @Environment(\.ledgerColors) private var colors

    private enum Phase { case loading, failed(String), loaded }
    @State private var phase: Phase = .loading
    @State private var title = ""
    @State private var tracks: [PlayableTrack] = []
    @State private var skipped = 0

    private var queueKey: String { ExternalSourcesStore.queueKey(for: ref) }
    private var isSaved: Bool { store.record(queueKey: queueKey)?.saved == true }

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't open this source", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(message)
                } actions: {
                    Button("Retry") { Task { await load() } }
                }
            case .loaded:
                if case .youtube(let yt) = ref {
                    VStack(spacing: 12) {
                        Text(title.isEmpty ? initialTitle : title)
                            .font(.title2.weight(.semibold))
                        Text("Plays in Now Playing")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button {
                            player.playYoutubeFromSavedProgress(ref: yt, initialTitle: title.isEmpty ? initialTitle : title)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier(AXIdentifiers.externalSourcePlay)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            header
                                .padding(.horizontal, 24)
                                .padding(.top, 16)
                                .padding(.bottom, 12)

                            ForEach(trackGroups(tracks), id: \.setName) { group in
                                if !group.setName.isEmpty {
                                    Text(group.setName)
                                        .font(.headline)
                                        .padding(.horizontal, 24)
                                        .padding(.top, 16)
                                        .padding(.bottom, 6)
                                        .accessibilityIdentifier("\(AXIdentifiers.externalSourceSetHeader).\(group.setName)")
                                }
                                ForEach(group.tracks, id: \.position) { track in
                                    let isCurrent = isCurrentExternalTrack(
                                        playerQueueKey: player.queueKey,
                                        currentTrack: player.currentTrack,
                                        queueKey: queueKey,
                                        track: track
                                    )
                                    ExternalTrackRow(
                                        track: track,
                                        isCurrent: isCurrent,
                                        isPlaying: isCurrent && player.isPlaying,
                                        onTap: { play(startingAt: track) }
                                    )
                                    .padding(.horizontal, 24)
                                }
                            }
                            .padding(.bottom, 24)
                        }
                    }
                }
            }
        }
        .task { await load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title2.weight(.semibold))
            Text("\(tracks.count) \(plural(tracks.count, "track"))")
                .font(.callout).foregroundStyle(.secondary)
            if skipped > 0 {
                Text("\(skipped) \(plural(skipped, "entry")) skipped (not absolute https:// URLs)")
                    .font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Button { play(startingAt: nil) } label: { Label("Play", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(AXIdentifiers.externalSourcePlay)
                Button {
                    store.setSaved(queueKey: queueKey, !isSaved)
                } label: {
                    Label(isSaved ? "Saved" : "Save", systemImage: isSaved ? "checkmark" : "plus")
                }
                .accessibilityIdentifier(AXIdentifiers.externalSourceSave)
            }
        }
        .padding(.vertical, 6)
    }

    private func load() async {
        if case .youtube = ref {
            title = initialTitle
            phase = .loaded
            return
        }
        if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_THREE_PANE_AUDIT"] == "1" {
            let fixtureTracks = [
                PlayableTrack(
                    id: "audit-ext-1",
                    title: "Dark Star",
                    setName: "Set 1",
                    position: 1,
                    durationMs: 360_000,
                    url: UITestAudioFixture.externalURL,
                    showDate: "",
                    venueName: "",
                    artist: "UI Test Artist"
                ),
                PlayableTrack(
                    id: "audit-ext-2",
                    title: "St. Stephen",
                    setName: "Set 1",
                    position: 2,
                    durationMs: 300_000,
                    url: UITestAudioFixture.externalURL,
                    showDate: "",
                    venueName: "",
                    artist: "UI Test Artist"
                ),
            ]
            title = "UI Test Archive Item"
            tracks = fixtureTracks
            skipped = 0
            store.upsert(ref, title: title)
            phase = .loaded
            return
        }
        phase = .loading
        do {
            let loaded = try await loadSource(ref)
            title = loaded.title
            tracks = loaded.tracks
            skipped = loaded.skipped
            store.upsert(ref, title: loaded.title)
            phase = .loaded
        } catch {
            phase = .failed(message(for: error))
        }
    }

    private func message(for error: Error) -> String {
        switch error {
        case ExternalSourceLoadError.hls:
            return "This is an HLS stream, not a track list. Only plain M3U playlists are supported."
        case ExternalSourceLoadError.noPlayableEntries:
            return "No playable entries were found."
        case ExternalSourceError.badResponse:
            return "The server didn't return the file (it may not exist or isn't public)."
        case ExternalSourceError.malformedMetadata:
            return "The item's metadata couldn't be read."
        default:
            return "Check your connection and try again."
        }
    }

    private func play(startingAt track: PlayableTrack?) {
        let detail = externalSourceShowDetail(ref, title: title, tracks: tracks)
        let index = track.flatMap { t in tracks.firstIndex { $0.position == t.position } } ?? 0
        player.play(detail: detail, startIndex: index)
    }
}

private struct ExternalTrackRow: View {
    let track: PlayableTrack
    let isCurrent: Bool
    let isPlaying: Bool
    let onTap: () -> Void

    @Environment(\.ledgerColors) private var colors

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .fontWeight(isCurrent ? .medium : .regular)
                    .foregroundStyle(isCurrent ? colors.accent : colors.textPrimary)
                // Mixed-artist items (#1082) name the performer per track.
                if let artist = track.artist, !artist.isEmpty {
                    Text(artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if isPlaying {
                Text("PLAYING")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(1.1)
                    .foregroundStyle(colors.accent)
                    .accessibilityIdentifier(AXIdentifiers.externalSourceTrackPlaying)
            }
            Spacer()
            if track.durationMs > 0 {
                Text(fmt(track.durationMs))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, isCurrent ? 10 : 0)
        // No contentShape here: it made the HStack itself take clicks on the row's empty
        // space, so they never reached the clickableRow button behind it (#1177, cf. #938).
        .background(
            Group {
                if isCurrent {
                    ZStack(alignment: .leading) {
                        colors.accent.opacity(colors.isDark ? 0.28 : 0.12)
                        Rectangle()
                            .fill(colors.accent)
                            .frame(width: 3)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Color.clear
                }
            }
        )
        .overlay(alignment: .bottom) {
            Divider().overlay(colors.divider)
        }
        .clickableRow(action: onTap)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(AXIdentifiers.externalSourceTrack).\(track.position)")
    }
}
