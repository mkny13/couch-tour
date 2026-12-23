import AppKit
import CouchTourKit
import SwiftUI

/// Right player rail (392px fixed) for macOS 3-pane desktop layout (Screen 2A).
/// Embeds ambient blur wash, 344x344 artwork tile with conic glow,
/// Tape FLAC and Show rating row, track block with Jam Chart note card,
/// 64px waveform scrubber, and 5-item transport row with 72x72 circle play button.
struct PlayerRailView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var appModel: AppModel
    @EnvironmentObject private var externalSources: ExternalSourcesStore
    @Environment(\.ledgerColors) private var colors

    @State private var dragPositionMs: Double?
    @State private var showJamChartNote: Bool = false
    @State private var showComparePopover = false

    var body: some View {
        ZStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 0) {
                headerBar

                if let show = player.show {
                    ConicGlowArtwork(
                        url: player.artURL,
                        artist: trackArtist ?? show.artist.name,
                        date: show.date,
                        size: 344,
                        cornerRadius: 14,
                        glowPadding: 14,
                        blurRadius: 24
                    )
                    .padding(.horizontal, 24)
                    .padding(.top, 22)
                    showMetadata(show)

                    Spacer(minLength: 16)

                    trackBlock

                    scrubberSection
                    timestampsRow
                    transportRow(show)

                    volumeControl
                        .padding(.top, 12)
                        .padding(.bottom, 26)

                } else if let ytVideo = player.youtubeVideo {
                    youtubeRailContent(ytVideo)
                } else {
                    // Empty state fallback when no show is loaded
                    fallbackRailContent
                }
            }
        }
        .frame(width: 392)
        // The 392pt wash is a background, not a ZStack sibling: as a sibling or 440pt overlay it
        // widened the layout/accessibility frame past 392pt (#957, #938). Hidden from accessibility.
        .background(alignment: .top) {
            colors.elevated
                .overlay(alignment: .top) {
                    if colors.isDark {
                        ambientWash
                    }
                }
                .frame(width: 392)
                .clipped()
                .accessibilityHidden(true)
        }
        .border(width: 1, edges: [.leading], color: colors.panelBorder)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXIdentifiers.playerRail)
    }

    private var ambientWash: some View {
                ZStack {
                    RadialGradient(
                        colors: [Color(red: 0x5B / 255.0, green: 0x8C / 255.0, blue: 1.0).opacity(0.45), Color.clear],
                        center: UnitPoint(x: 0.22, y: 0.30),
                        startRadius: 0,
                        endRadius: 180
                    )
                    RadialGradient(
                        colors: [Color(red: 0xF0 / 255.0, green: 0x6B / 255.0, blue: 0xB0 / 255.0).opacity(0.40), Color.clear],
                        center: UnitPoint(x: 0.80, y: 0.20),
                        startRadius: 0,
                        endRadius: 180
                    )
                    RadialGradient(
                        colors: [Color(red: 0xF2 / 255.0, green: 0xA9 / 255.0, blue: 0x3B / 255.0).opacity(0.28), Color.clear],
                        center: UnitPoint(x: 0.55, y: 0.62),
                        startRadius: 0,
                        endRadius: 200
                    )
                }
                .frame(width: 392, height: 460)
                .blur(radius: 30)
                .offset(y: -40)
                .allowsHitTesting(false)
    }

    private var headerBar: some View {
                HStack {
                    Text("NOW PLAYING")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.4)
                        .foregroundStyle(colors.textMuted)

                    Spacer()

                    Button {
                        appModel.showNowPlaying = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 10))
                            Text("Expand")
                                .font(.system(size: 12))
                        }
                        .foregroundStyle(colors.textSubtle)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .overlay(
                            Capsule().stroke(colors.controlOutline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Expand Now Playing to fill the window")
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
    }

    /// The playing track's own performer (mixed-artist archive.org/M3U items, #1082), nil otherwise.
    private var trackArtist: String? {
        guard let a = player.currentTrack?.artist, !a.isEmpty else { return nil }
        return a
    }

    @ViewBuilder
    private func externalSourceTitleLink(_ title: String) -> some View {
        if let ref = externalSourceRef(forQueueKey: player.queueKey, externalSources: externalSources) {
            EntityLink(title, identifier: AXIdentifiers.playerbarLinkDate, destination: .externalSource(ref, title: title), appModel: appModel)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(colors.textPrimary)
        } else {
            Text(title)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(colors.textPrimary)
        }
    }

    private func showMetadata(_ show: ShowSummary) -> some View {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 10) {
                            if isExternalSourceQueueKey(player.queueKey) {
                                if let trackArtist {
                                    Text(trackArtist)
                                        .font(.system(size: 24, weight: .medium))
                                        .foregroundStyle(colors.textPrimary)
                                }
                                externalSourceTitleLink(show.artist.name)
                            } else {
                                // A per-track artist (#1082) isn't the show's artist, so it isn't a link.
                                if let trackArtist {
                                    Text(trackArtist)
                                        .font(.system(size: 24, weight: .medium))
                                        .foregroundStyle(colors.textPrimary)
                                } else {
                                    EntityLink.artist(show.artist, id: AXIdentifiers.playerbarLinkArtist, appModel: appModel)
                                        .font(.system(size: 24, weight: .medium))
                                        .foregroundStyle(colors.textPrimary)
                                }
                                EntityLink.date(show, id: AXIdentifiers.playerbarLinkDate, appModel: appModel)
                                    .font(.system(size: 24, weight: .medium))
                                    .foregroundStyle(colors.textPrimary)
                            }
                        }

                        Group {
                            if let link = EntityLink.venue(show, text: show.where_, id: AXIdentifiers.playerbarLinkVenue, appModel: appModel) {
                                link
                            } else {
                                Text(show.where_.isEmpty ? "Live Concert" : show.where_)
                            }
                        }
                        .font(.system(size: 14))
                        .foregroundStyle(colors.textSecondary)
                        .padding(.top, 5)

                        let tapeLabel: String = {
                            if let rec = player.recording {
                                var parts: [String] = []
                                parts.append(rec.isSoundboard ? "SBD" : "AUD")
                                if let taper = rec.taper, !taper.isEmpty {
                                    parts.append(taper)
                                }
                                return parts.joined(separator: " · ")
                            }
                            let isSbd = show.tags.contains { $0.name.localizedCaseInsensitiveContains("sbd") }
                            return isSbd ? "SBD" : "AUD"
                        }()

                        // TAPE & SHOW RATING Row
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("TAPE")
                                    .font(.system(size: 10, weight: .semibold))
                                    .tracking(1.4)
                                    .foregroundStyle(colors.textMuted)

                                HStack(spacing: 6) {
                                    Text(tapeLabel)
                                        .font(.system(size: 14))
                                        .foregroundStyle(colors.textPrimary)
                                        .lineLimit(1)
                                    // The codec of the stream actually playing, MP3 included (#1079).
                                    if player.currentTrack != nil {
                                        StatusPill.codec(isFlac: player.playsFlac(player.currentTrack))
                                            .fixedSize()
                                            .accessibilityElement(children: .combine)
                                            .accessibilityIdentifier(AXIdentifiers.playerRailCodec)
                                    }
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 10))
                                        .foregroundStyle(colors.textMuted)

                                    if player.hasRealAlternates {
                                        Button {
                                            if let currentTrack = player.currentTrack {
                                                let allSources = ([player.recording].compactMap { $0 } + player.alternates).sorted { $0.rating > $1.rating }
                                                player.enterCompareSourcesMode(sources: allSources, currentTrack: currentTrack, positionMs: player.positionMs)
                                                showComparePopover = true
                                            }
                                        } label: {
                                            Text("Compare")
                                                .font(.system(size: 9, weight: .semibold))
                                                .foregroundStyle(colors.accentTintText)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(colors.accentIcon.opacity(0.45), lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                        .popover(isPresented: $showComparePopover) {
                                            CompareSourcesView()
                                        }
                                    }
                                }
                            }

                            Spacer()

                            VStack(alignment: .trailing, spacing: 2) {
                                Text("SHOW RATING")
                                    .font(.system(size: 10, weight: .semibold))
                                    .tracking(1.4)
                                    .foregroundStyle(colors.textMuted)

                                if show.rating > 0 {
                                    Text(String(format: "★ %.1f", show.rating))
                                        .font(.system(size: 14))
                                        .foregroundStyle(colors.ratingAmber)
                                } else {
                                    Text("—")
                                        .font(.system(size: 14))
                                        .foregroundStyle(colors.textMuted)
                                }
                            }
                        }
                        .padding(.top, 14)
                        .overlay(
                            Rectangle()
                                .fill(colors.divider)
                                .frame(height: 1),
                            alignment: .top
                        )
                    }
        .padding(.horizontal, 24)
        .padding(.top, 22)
    }

    private var trackBlock: some View {
                    VStack(alignment: .leading, spacing: 0) {
                        let currentIdx = (player.currentIndex ?? 0) + 1
                        let eyebrow = formatSetAndTrackEyebrow(
                            setName: player.currentTrack?.setName,
                            trackPosition: player.currentTrack?.position,
                            fallbackIndex: currentIdx
                        )
                        Text(eyebrow)
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(1.6)
                            .foregroundStyle(colors.textMuted)

                        MarqueeText(
                            text: player.currentTrack?.title ?? "—",
                            font: .system(size: 23, weight: .medium),
                            foregroundColor: colors.textPrimary
                        )
                        .padding(.top, 4)
                        .accessibilityIdentifier(AXIdentifiers.playerRailTrackTitle)

                        let jamChartNotes = player.currentTrack?.jamChartNote
                        let isJamChart = jamChartNotes != nil

                        HStack(spacing: 6) {
                            if isJamChart {
                                Button {
                                    showJamChartNote.toggle()
                                } label: {
                                    HStack(spacing: 4) {
                                        Text("JAM CHART")
                                            .font(.system(size: 10, weight: .semibold))
                                            .tracking(1.0)
                                        Image(systemName: showJamChartNote ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 8))
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .foregroundStyle(colors.accentTintText)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4)
                                            .stroke(colors.accentIcon.opacity(0.45), lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            if let dur = player.currentTrack?.durationMs, dur > 0 {
                                Text(formatCompactDuration(ms: dur))
                                    .font(.system(size: 10, weight: .semibold))
                                    .tracking(1.0)
                                    .foregroundStyle(colors.textSubtle)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4)
                                            .stroke(colors.controlOutline, lineWidth: 1)
                                    )
                            }
                        }
                        .padding(.top, 10)

                        if isJamChart && showJamChartNote, let note = jamChartNotes, !note.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                JamChartNoteCard(
                                    note: note,
                                    onDismiss: { showJamChartNote = false }
                                )

                                let date = player.show?.date ?? player.currentTrack?.showDate
                                if let date, let slug = player.currentTrack?.slug,
                                   let url = URL(string: trackSourceUrl(date: date, slug: slug)) {
                                    Button {
                                        NSWorkspace.shared.open(url)
                                    } label: {
                                        HStack(spacing: 4) {
                                            Text("View on phish.in")
                                            Image(systemName: "arrow.up.right")
                                                .font(.system(size: 9, weight: .semibold))
                                        }
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(colors.accent)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier(AXIdentifiers.jamChartSource)
                                }
                            }
                            .padding(.top, 10)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 16)
    }

    private var duration: Double { Double(player.currentTrack?.durationMs ?? 0) }
    private var currentPos: Double { dragPositionMs ?? Double(player.positionMs) }
    private var progressFrac: Double { duration > 0 ? (currentPos / duration) : 0.0 }

    private var scrubberSection: some View {
                    WaveformScrubber(
                        progressFraction: progressFrac,
                        waveformURL: player.currentTrack?.waveformURL
                    ) { seekFrac in
                        dragPositionMs = nil
                        let targetMs = Int64(seekFrac * duration)
                        player.seek(toMs: targetMs)
                    }
                    .frame(height: 64)
                    .padding(.horizontal, 24)
    }

    private var timestampsRow: some View {
                    HStack {
                        Text(fmt(Int64(currentPos)))
                            .font(.system(size: 12))
                            .foregroundStyle(colors.textMuted)
                        Spacer()
                        let remaining = max(Int64(duration - currentPos), 0)
                        Text("-\(fmt(remaining))")
                            .font(.system(size: 12))
                            .foregroundStyle(colors.textMuted)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 6)
    }

    private func transportRow(_ show: ShowSummary) -> some View {
                    HStack(spacing: 10) {
                        if let currentTrack = player.currentTrack {
                            let info = TrackLikeButton.playerRecord(
                                show: show, track: currentTrack, queueKey: player.queueKey,
                                recordingId: player.recording?.id, externalSources: appModel.externalSources
                            )
                            if info.target != .none {
                                TrackLikeButton(
                                    backend: info.target == .relisten ? .relisten : .phishin,
                                    trackID: currentTrack.id,
                                    likesCount: currentTrack.likesCount,
                                    likedByUser: currentTrack.likedByUser,
                                    record: info.record,
                                    likeKey: info.likeKey
                                )
                                .frame(width: 58, height: 58)
                                .accessibilityIdentifier(AXIdentifiers.playerRailLike)
                            } else {
                                Spacer().frame(width: 58, height: 58)
                            }
                        } else {
                            Spacer().frame(width: 58, height: 58)
                        }

                        // Previous button
                        Button {
                            player.skipToPrevious()
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(colors.textPrimary)
                                .frame(width: 58, height: 58)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Previous track")

                        // 72x72 Filled Circle Play/Pause Button
                        Button {
                            player.togglePlayPause()
                        } label: {
                            Circle()
                                .fill(colors.isDark ? Color(red: 0xF3 / 255.0, green: 0xF5 / 255.0, blue: 0xFE / 255.0) : Color(red: 0x20 / 255.0, green: 0x22 / 255.0, blue: 0x2C / 255.0))
                                .frame(width: 72, height: 72)
                                .overlay(
                                    Group {
                                        if player.isBuffering {
                                            ProgressView().controlSize(.regular)
                                                .accessibilityIdentifier(AXIdentifiers.playerRailBuffering)
                                        } else {
                                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                                .font(.system(size: 26))
                                        }
                                    }
                                    .foregroundStyle(colors.isDark ? Color(red: 0x16 / 255.0, green: 0x18 / 255.0, blue: 0x26 / 255.0) : Color.white)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                        // Next button
                        Button {
                            player.skipToNext()
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(colors.textPrimary)
                                .frame(width: 58, height: 58)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Next track")

                        // Add to playlist button
                        if let currentTrack = player.currentTrack, !isExternalSourceQueueKey(player.queueKey) {
                            AddToPlaylistButton {
                                [LocalPlaylistTrack(
                                    playlistId: "",
                                    backend: show.artist.backend.rawValue,
                                    trackId: currentTrack.id,
                                    showDate: show.date,
                                    artistSlug: show.artist.backend == .relisten ? show.artist.id : nil,
                                    recordingId: player.recording?.id,
                                    title: currentTrack.title,
                                    durationMs: currentTrack.durationMs,
                                    venueName: show.where_,
                                    artUrl: currentTrack.artURL
                                )]
                            }
                            .frame(width: 58, height: 58)
                        } else {
                            Spacer().frame(width: 58, height: 58)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 16)
    }

    private var volumeControl: some View {
        HStack(spacing: 6) {
            Button {
                player.toggleMute()
            } label: {
                Image(systemName: volumeSymbol)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.volume == 0 ? "Unmute" : "Mute")

            Slider(value: $player.volume, in: 0...1)
                .frame(width: 72)
                .accessibilityLabel("Volume")
        }
        .foregroundStyle(colors.textMuted)
    }

    private var volumeSymbol: String {
        switch player.volume {
        case 0: return "speaker.slash.fill"
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    private var isYouTubePlaylist: Bool {
        if case .playlist = player.youtubeSession?.ref { return true }
        return false
    }

    private func youtubeRailContent(_ video: YouTubeVideo) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if !appModel.showNowPlaying {
                    YouTubePlayerView()
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.black.opacity(0.6))
                        VStack(spacing: 6) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 18))
                                .foregroundStyle(colors.textMuted)
                            Text("Playing in Expanded Player")
                                .font(.system(size: 12))
                                .foregroundStyle(colors.textMuted)
                        }
                    }
                    .aspectRatio(16 / 9, contentMode: .fit)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)

            VStack(alignment: .leading, spacing: 4) {
                Text(isYouTubePlaylist ? "YOUTUBE PLAYLIST" : "YOUTUBE")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.6)
                    .foregroundStyle(colors.textMuted)
                Text(video.title.isEmpty ? "YouTube" : video.title)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(colors.textPrimary)
                    .lineLimit(2)
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)

            Spacer(minLength: 16)

            HStack(spacing: 16) {
                Spacer()
                if isYouTubePlaylist {
                    Button {
                        player.skipToPrevious()
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(colors.textPrimary)
                            .frame(width: 58, height: 58)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Previous video")
                }

                Button {
                    player.togglePlayPause()
                } label: {
                    Circle()
                        .fill(colors.isDark ? Color(red: 0xF3 / 255.0, green: 0xF5 / 255.0, blue: 0xFE / 255.0) : Color(red: 0x20 / 255.0, green: 0x22 / 255.0, blue: 0x2C / 255.0))
                        .frame(width: 72, height: 72)
                        .overlay(
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 26))
                                .foregroundStyle(colors.isDark ? Color(red: 0x16 / 255.0, green: 0x18 / 255.0, blue: 0x26 / 255.0) : Color.white)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                if isYouTubePlaylist {
                    Button {
                        player.skipToNext()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(colors.textPrimary)
                            .frame(width: 58, height: 58)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Next video")
                }
                Spacer()
            }
            .padding(.top, 16)

            volumeControl
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                .padding(.bottom, 26)
        }
    }

    @ViewBuilder
    private var fallbackRailContent: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "music.note")
                .font(.system(size: 40))
                .foregroundStyle(colors.textMuted)

            if let placeholder = player.restorePlaceholder {
                Text(placeholder.trackTitle.isEmpty ? placeholder.title : placeholder.trackTitle)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(colors.textPrimary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)

                Text("\(placeholder.title) · Loading…")
                    .font(.system(size: 13))
                    .foregroundStyle(colors.textMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            } else {
                Text("Nothing playing")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(colors.textPrimary)

                Text("Select a show or track to start listening.")
                    .font(.system(size: 13))
                    .foregroundStyle(colors.textMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Spacer()
        }
    }
}

private extension View {
    func border(width: CGFloat, edges: [Edge], color: Color) -> some View {
        overlay(EdgeBorder(width: width, edges: edges).foregroundColor(color))
    }
}

private struct EdgeBorder: Shape {
    var width: CGFloat
    var edges: [Edge]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for edge in edges {
            var x: CGFloat {
                switch edge {
                case .top, .bottom, .leading: return rect.minX
                case .trailing: return rect.maxX - width
                }
            }
            var y: CGFloat {
                switch edge {
                case .top, .leading, .trailing: return rect.minY
                case .bottom: return rect.maxY - width
                }
            }
            var w: CGFloat {
                switch edge {
                case .top, .bottom: return rect.width
                case .leading, .trailing: return width
                }
            }
            var h: CGFloat {
                switch edge {
                case .top, .bottom: return width
                case .leading, .trailing: return rect.height
                }
            }
            path.addRect(CGRect(x: x, y: y, width: w, height: h))
        }
        return path
    }
}
