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
                        Text("Playing in Now Playing")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button {
                            player.playYoutube(ref: yt, initialTitle: title.isEmpty ? initialTitle : title)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier(AXIdentifiers.externalSourcePlay)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                    header
                    ForEach(trackGroups(tracks), id: \.setName) { group in
                        if !group.setName.isEmpty {
                            Text(group.setName)
                                .font(.headline)
                                .padding(.top, 8)
                                .accessibilityIdentifier("\(AXIdentifiers.externalSourceSetHeader).\(group.setName)")
                        }
                        ForEach(group.tracks, id: \.position) { track in
                            // Position, not id, identifies an entry here (the ForEach does the same).
                            let isCurrent = player.queueKey == queueKey && player.currentTrack?.position == track.position
                            Button { play(startingAt: track) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(track.title)
                                            .fontWeight(isCurrent ? .medium : .regular)
                                            .foregroundStyle(isCurrent ? colors.accent : colors.textPrimary)
                                        // Mixed-artist items (#1082) name the performer per track.
                                        if let artist = track.artist, !artist.isEmpty {
                                            Text(artist).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    if isCurrent && player.isPlaying {
                                        Text("PLAYING")
                                            .font(.system(size: 9, weight: .semibold))
                                            .tracking(1.1)
                                            .foregroundStyle(colors.accent)
                                    }
                                    Spacer()
                                    if track.durationMs > 0 {
                                        Text(fmt(track.durationMs)).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(isCurrent ? colors.accent.opacity(colors.isDark ? 0.28 : 0.12) : nil)
                        }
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
        if case .youtube(let yt) = ref {
            title = initialTitle
            player.playYoutube(ref: yt, initialTitle: initialTitle)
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
