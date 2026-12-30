import AppKit
import CouchTourKit
import SwiftUI

/// High-fidelity macOS Show Detail view (Screen 2C).
/// Matches Couch Tour macOS handoff specifications:
/// - Top breadcrumb navigation
/// - 160×160 artwork with conic glow blur
/// - Show title & venue metadata
/// - Stats row (ratings, sets/tracks/duration, tour name, tape/source picker)
/// - Action pills (Resume with remaining time, Like, Add to playlist)
/// - Multi-column setlist with gradient hairlines, compact set durations, and active track highlight
struct ShowDetailView: View {
    let show: ShowSummary
    var initialDetail: ShowDetail? = nil
    var tagCatalogOverride: [TagInfo]? = nil
    var resolveTagSlugAsync: ((String) async -> String?)? = nil
    var onOpenTag: ((TagRef) -> Void)? = nil

    @State private var detail: ShowDetail?
    @State private var loadState: LoadState = .loading
    @State private var showSourcePicker = false
    @State private var savedProgress: PlaybackProgress?
    @State private var tagCatalog: [TagInfo] = []
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.ledgerColors) private var colors

    private var yearString: String {
        String(show.date.prefix(4))
    }

    private var totalDurationMs: Int64 {
        detail?.tracks.reduce(0) { $0 + $1.durationMs } ?? 0
    }

    var body: some View {
        Group {
            switch loadState {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ErrorView(message: message) { await load() }
            case .loaded:
                if let detail {
                    loadedContent(detail)
                        .accessibilityIdentifier(AXIdentifiers.showDetail)
                }
            }
        }
        .background(colors.background)
        .overlay(alignment: .topLeading) {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier(AXIdentifiers.showDetail)
        }
        .task {
            await load()
            await loadTagCatalog()
            checkSavedAndProgress()
        }
        .onChange(of: player.currentTrack) { _, _ in
            checkSavedAndProgress()
        }
    }

    private func checkSavedAndProgress() {
        if let key = detail?.queueKey {
            savedProgress = try? appModel.progressStore?.get(key: key)
        }
    }

    // MARK: - Loaded View

    @ViewBuilder
    private func loadedContent(_ detail: ShowDetail) -> some View {
        let groups = trackGroups(detail.tracks)

        GeometryReader { proxy in
            let containerWidth = max(0, proxy.size.width - 48)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Breadcrumbs header
                    breadcrumbBar

                    // Show Header Area
                    headerSection(detail, groups: groups)

                    // Track Sets Multi-Column Grid
                    // Measure the outer ScrollView width directly so toggling window/container
                    // width switches between stacked and side-by-side in the same layout pass (#938).
                    trackSetsSection(detail, groups: groups, containerWidth: containerWidth)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24)
                        .padding(.top, 14)
                        .padding(.bottom, 32)
                }
            }
        }
    }

    // MARK: - Breadcrumbs

    private var breadcrumbBar: some View {
        HStack(spacing: 8) {
            Button {
                if !appModel.path.isEmpty {
                    appModel.path.removeLast()
                }
            } label: {
                Image(systemName: "chevron.left")
                Text("Shows")
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(colors.textSubtle)
            .buttonStyle(.plain)

            Text(ArtistAbbreviations.label(for: show.artist.name))
                .font(.system(size: 12))
                .foregroundStyle(colors.textSubtle)

            Text("/")
                .font(.system(size: 12))
                .foregroundStyle(colors.controlOutline)

            Text(yearString)
                .font(.system(size: 12))
                .foregroundStyle(colors.textSubtle)

            Text("/")
                .font(.system(size: 12))
                .foregroundStyle(colors.controlOutline)

            Text(formatShowDate(show.date))
                .font(.system(size: 12))
                .foregroundStyle(colors.textPrimary)

            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 4)
    }

    // MARK: - Header Section

    @ViewBuilder
    private func headerSection(_ detail: ShowDetail, groups: [TrackGroup]) -> some View {
        HStack(alignment: .top, spacing: 20) {
            // 160×160 artwork tile with conic glow
            ConicGlowArtwork(
                url: detail.tracks.first?.artURL,
                artist: show.artist.name,
                date: show.date,
                size: 160,
                cornerRadius: 12,
                glowPadding: 10,
                blurRadius: 20
            )

            // Right column: title, venue, stats, actions
            VStack(alignment: .leading, spacing: 0) {
                // Title
                HStack(spacing: 12) {
                    EntityLink.artist(show.artist, text: ArtistAbbreviations.label(for: show.artist.name),
                                      id: AXIdentifiers.showLinkArtist, appModel: appModel)
                        .font(.system(size: 30, weight: .medium))
                        .tracking(-0.6)
                        .foregroundStyle(colors.textPrimary)

                    // The date is the page the user is already on, so it stays plain text.
                    Text(formatShowDate(show.date))
                        .font(.system(size: 30, weight: .medium))
                        .tracking(-0.6)
                        .foregroundStyle(colors.textPrimary)
                }

                // Venue & Location
                Group {
                    let venueText = detail.tracks.first?.venueName ?? show.where_
                    if let link = EntityLink.venue(show, text: venueText, id: AXIdentifiers.showLinkVenue, appModel: appModel) {
                        link
                    } else {
                        Text(venueText)
                    }
                }
                .font(.system(size: 15))
                .foregroundStyle(colors.textSecondary)
                .padding(.top, 5)

                // Stats row
                statsRow(detail, groups: groups)
                    .padding(.top, 10)

                // Show-level tags (priority-sorted)
                let headerTags = detail.tags.sorted { $0.priority > $1.priority }
                if !headerTags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(headerTags, id: \.name) { tag in
                                tagBadgeView(tag)
                            }
                        }
                    }
                    .padding(.top, 10)
                }

                Spacer(minLength: 16)

                // Action buttons
                actionPillsRow(detail)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    // MARK: - Stats Row

    @ViewBuilder
    private func statsRow(_ detail: ShowDetail, groups: [TrackGroup]) -> some View {
        HStack(spacing: 16) {
            // Rating
            if show.rating > 0 {
                Text(String(format: "★ %.1f", show.rating))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color(red: 0xF2 / 255.0, green: 0xA9 / 255.0, blue: 0x3B / 255.0))
            }

            // Sets · Tracks · Duration
            let countStr = "\(groups.count) \(plural(groups.count, "set")) · \(detail.tracks.count) tracks · \(formatCompactDuration(ms: totalDurationMs))"
            Text(countStr)
                .font(.system(size: 14))
                .foregroundStyle(colors.textSubtle)

            // Tour Name
            if let tourName = show.tourName, !tourName.isEmpty {
                Text(tourName)
                    .font(.system(size: 14))
                    .foregroundStyle(colors.textSubtle)
            }

            // Tape Source Pill
            sourceBadgeButton(detail)
        }
    }

    @ViewBuilder
    private func sourceBadgeButton(_ detail: ShowDetail) -> some View {
        // A source with no label renders as unlabeled — this used to fall back to
        // "SBD · Paluska · FLAC", stamping a real taper's credit onto sources that never
        // carried it (#148).
        let label = detail.recording?.label ?? "Unlabeled source"
        let sources = allSources(detail)

        Button {
            if hasRealAlternates(detail) {
                showSourcePicker = true
            }
        } label: {
            HStack(spacing: 5) {
                Text(label)
                    .font(.system(size: 14))
                    .foregroundStyle(colors.textSubtle)

                if hasRealAlternates(detail) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(colors.textMuted)
                }
            }
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showSourcePicker) {
            SourcePicker(
                sources: sources,
                currentID: detail.recording?.id,
                taperPreferences: appModel.taperPreferences,
                onSelect: selectSource
            )
        }
    }

    // MARK: - Action Pills Row

    @ViewBuilder
    private func actionPillsRow(_ detail: ShowDetail) -> some View {
        HStack(spacing: 10) {
            // Resume or Play from start
            if let progress = savedProgress, progress.positionMs > 0, !progress.finished {
                let currentTrack = detail.tracks.indices.contains(progress.trackIndex) ? detail.tracks[progress.trackIndex] : nil
                let remainingLabel = currentTrack != nil
                    ? formatRemainingTime(positionMs: Int64(progress.positionMs), durationMs: currentTrack!.durationMs)
                    : "Resume"

                Button {
                    player.play(detail: detail, startIndex: progress.trackIndex, resumePositionMs: Int64(progress.positionMs))
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13))
                        Text("Resume \(remainingLabel)")
                            .font(.system(size: 14, weight: .medium))
                    }
                    .frame(height: 38)
                    .padding(.horizontal, 16)
                    .foregroundStyle(colors.accentTintText)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(colors.accentIcon, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AXIdentifiers.showPlayResume)
            } else {
                Button {
                    player.play(detail: detail, startIndex: 0)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13))
                        Text("Play Show")
                            .font(.system(size: 14, weight: .medium))
                    }
                    .frame(height: 38)
                    .padding(.horizontal, 16)
                    .foregroundStyle(colors.accentTintText)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(colors.accentIcon, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AXIdentifiers.showPlay)
            }

            if let release = detail.summary.externalRelease {
                ExternalLinkButton(externalRelease: release)
            }

            // Like (#148) — the replacement for the removed Save/bookmark pill. A phish.in
            // server-side show like; hidden for Relisten shows, which have none.
            ShowLikeButton(
                showID: detail.summary.id,
                likesCount: detail.summary.likesCount,
                likedByUser: detail.summary.likedByUser
            )

            // Local heart for Relisten shows (#917), where ShowLikeButton hides itself.
            if detail.summary.id == 0 {
                FavoriteShowButton(summary: detail.summary)
            }

            // Add to Playlist — the whole show (#148), not just its first track the way
            // this used to. Individual tracks add themselves from their own dots menus.
            AddToPlaylistButton {
                detail.tracks.map { track in
                    LocalPlaylistTrack(
                        playlistId: "",
                        backend: show.artist.backend.rawValue,
                        trackId: track.id,
                        showDate: show.date,
                        artistSlug: show.artist.backend == .relisten ? show.artist.id : nil,
                        recordingId: detail.recording?.id,
                        title: track.title,
                        durationMs: track.durationMs,
                        venueName: track.venueName,
                        artUrl: track.artURL
                    )
                }
            }
            .frame(height: 38)
            .padding(.horizontal, 14)
            .foregroundStyle(colors.textSubtle)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(colors.controlOutline, lineWidth: 1)
            )
        }
    }

    // MARK: - Track Sets Section

    private static let minSetColumnWidth: CGFloat = 280
    private static let setColumnSpacing: CGFloat = 28
    private static let stackedSetSpacing: CGFloat = 24

    private func useSideBySideSets(count: Int, containerWidth: CGFloat) -> Bool {
        guard count > 1 else { return false }
        let required = CGFloat(count) * Self.minSetColumnWidth
            + CGFloat(count - 1) * Self.setColumnSpacing
        return containerWidth >= required
    }

    @ViewBuilder
    private func trackSetsSection(_ detail: ShowDetail, groups: [TrackGroup], containerWidth: CGFloat) -> some View {
        if groups.count <= 1 {
            // Single Set
            ForEach(groups, id: \.setName) { group in
                setColumn(detail: detail, group: group, setIndex: 0)
            }
        } else if useSideBySideSets(count: groups.count, containerWidth: containerWidth) {
            // Multi-set columns side by side when each column has at least 280 pt
            HStack(alignment: .top, spacing: Self.setColumnSpacing) {
                ForEach(Array(groups.enumerated()), id: \.element.setName) { index, group in
                    setColumn(detail: detail, group: group, setIndex: index)
                        .frame(maxWidth: .infinity)
                }
            }
        } else {
            // Stack vertically when narrow so titles and badges stay readable
            VStack(alignment: .leading, spacing: Self.stackedSetSpacing) {
                ForEach(Array(groups.enumerated()), id: \.element.setName) { index, group in
                    setColumn(detail: detail, group: group, setIndex: index)
                }
            }
        }
    }

    @ViewBuilder
    private func setColumn(detail: ShowDetail, group: TrackGroup, setIndex: Int) -> some View {
        let setMs = group.tracks.reduce(0) { $0 + $1.durationMs }
        let setName = group.setName.isEmpty ? "SET \(setIndex + 1)" : group.setName.uppercased()

        VStack(alignment: .leading, spacing: 0) {
            // Set Header
            HStack(spacing: 8) {
                Text(setName)
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.3)
                    .foregroundStyle(colors.textMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                Text(formatCompactDuration(ms: setMs))
                    .font(.system(size: 12))
                    .foregroundStyle(colors.textMuted)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.bottom, 8)

            // Gradient Hairline
            setGradientHairline(setIndex: setIndex)
                .frame(height: 1)

            // Tracks
            VStack(spacing: 0) {
                ForEach(Array(group.tracks.enumerated()), id: \.element.id) { trackIdx, track in
                    let isPlaying = player.queueKey == detail.queueKey && player.currentTrack?.id == track.id
                    TrackTableRow(
                        trackNumber: trackIdx + 1,
                        track: track,
                        backend: show.artist.backend,
                        artistSlug: show.artist.backend == .relisten ? show.artist.id : nil,
                        artistName: show.artist.backend == .relisten && !show.artist.name.isEmpty ? show.artist.name : nil,
                        recordingId: detail.recording?.id,
                        isPlaying: isPlaying,
                        tagSlugResolver: { name in
                            guard show.artist.backend == .phishin else { return nil }
                            return resolveTagSlug(name: name, in: tagCatalog)
                        },
                        onOpenTag: { ref in
                            if let onOpenTag {
                                onOpenTag(ref)
                            } else {
                                appModel.path.append(.tag(ref))
                            }
                        }
                    ) {
                        guard let globalIdx = detail.tracks.firstIndex(of: track) else { return }
                        player.play(detail: detail, startIndex: globalIdx)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func setGradientHairline(setIndex: Int) -> some View {
        if setIndex == 0 {
            LinearGradient(
                colors: [
                    Color(red: 0x5B / 255.0, green: 0x8C / 255.0, blue: 1.0),
                    Color(red: 0x91 / 255.0, green: 0x84 / 255.0, blue: 0xD9 / 255.0).opacity(0.45),
                    Color.clear
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        } else {
            LinearGradient(
                colors: [
                    Color(red: 0xF2 / 255.0, green: 0xA9 / 255.0, blue: 0x3B / 255.0),
                    Color(red: 0xF0 / 255.0, green: 0x6B / 255.0, blue: 0xB0 / 255.0).opacity(0.45),
                    Color.clear
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }

    // MARK: - Source Helpers

    private func hasRealAlternates(_ detail: ShowDetail) -> Bool {
        show.artist.hasMultipleSources && !detail.alternates.isEmpty
    }

    private func allSources(_ detail: ShowDetail) -> [RecordingRef] {
        // Stable sort: preferred tapers float to the top, avoided sink to the bottom, and
        // within each band the rating order is preserved (#173).
        func prefScore(_ source: RecordingRef) -> Int {
            switch appModel.taperPreferences[source.taper ?? source.label] {
            case TaperPreference.preferred: return -1
            case TaperPreference.avoided: return 1
            default: return 0
            }
        }
        return ([detail.recording].compactMap { $0 } + detail.alternates)
            .sorted { a, b in
                let scoreA = prefScore(a)
                let scoreB = prefScore(b)
                if scoreA != scoreB { return scoreA < scoreB }
                return a.rating > b.rating
            }
    }

    private func selectSource(_ recordingID: String) {
        showSourcePicker = false
        guard recordingID != detail?.recording?.id else { return }
        Task { await switchSource(to: recordingID) }
    }

    private func switchSource(to recordingID: String) async {
        let queueKeyBeforeSwitch = detail?.queueKey
        await load(recordingID: recordingID)

        guard let detail, let queueKeyBeforeSwitch, player.queueKey == queueKeyBeforeSwitch else { return }
        let index = min(player.currentIndex ?? 0, max(detail.tracks.count - 1, 0))
        player.play(detail: detail, startIndex: index, resumePositionMs: player.positionMs)
    }

    private func load(recordingID: String? = nil) async {
        if let initialDetail {
            detail = initialDetail
            loadState = .loaded
            return
        }
        if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_NEXT_STOP"] == "1" {
            if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_THREE_PANE_AUDIT"] == "1" {
                let tracks = [
                    PlayableTrack(
                        id: "audit-track-1",
                        title: "Sample Jam",
                        setName: "Set 1",
                        position: 1,
                        durationMs: 360_000,
                        url: UITestAudioFixture.nativeURL,
                        showDate: show.date,
                        venueName: show.venue
                    ),
                    PlayableTrack(
                        id: "audit-track-2",
                        title: "Tweezer",
                        setName: "Set 2",
                        position: 2,
                        durationMs: 420_000,
                        url: UITestAudioFixture.nativeURL,
                        showDate: show.date,
                        venueName: show.venue
                    ),
                ]
                detail = ShowDetail(summary: show, tracks: tracks)
            } else {
                detail = ShowDetail(summary: show)
            }
            loadState = .loaded
            return
        }
        loadState = .loading
        do {
            detail = try await sourceFor(show.artist.backend).show(
                artist: show.artist, date: show.date, recordingId: recordingID
            )
            loadState = .loaded
        } catch {
            loadState = .failed("Couldn't load this show: \(error.localizedDescription)")
        }
    }

    private func loadTagCatalog() async {
        guard show.artist.backend == .phishin else { return }
        if let tagCatalogOverride {
            tagCatalog = tagCatalogOverride
            return
        }
        tagCatalog = (try? await TagCatalog.shared.tags()) ?? []
    }

    private func openTag(slug: String, name: String) {
        let ref = TagRef(slug: slug, name: name)
        if let onOpenTag {
            onOpenTag(ref)
        } else {
            appModel.path.append(.tag(ref))
        }
    }

    @ViewBuilder
    private func tagBadgeView(_ tag: Tag) -> some View {
        if show.artist.backend == .phishin,
           let slug = resolveTagSlug(name: tag.name, in: tagCatalog) {
            TagBadge(tag) {
                openTag(slug: slug, name: tag.name)
            }
            .accessibilityIdentifier("\(AXIdentifiers.showLinkTag).\(slug)")
        } else if show.artist.backend == .phishin {
            // Fallback: resolve the slug lazily (catalog may not have loaded
            // yet) and navigate when tapped, so the badge stays clickable.
            let fallbackIdentifier = "\(AXIdentifiers.showLinkTag).\(tag.name.lowercased().replacingOccurrences(of: " ", with: "-"))"
            TagBadge(tag) {
                Task {
                    let slug: String?
                    if let resolveTagSlugAsync {
                        slug = await resolveTagSlugAsync(tag.name)
                    } else {
                        slug = await TagCatalog.shared.resolveSlug(name: tag.name)
                    }
                    if let slug {
                        openTag(slug: slug, name: tag.name)
                    }
                }
            }
            .accessibilityIdentifier(fallbackIdentifier)
        } else {
            TagBadge(tag)
        }
    }
}

/// A popover rather than a sheet — the macOS analogue of Android's `ModalBottomSheet`: anchored
/// to the row that opened it, dismissed by clicking away, lighter than a modal sheet for what
/// is fundamentally a picker.
private struct SourcePicker: View {
    let sources: [RecordingRef]
    let currentID: String?
    let taperPreferences: [String: String]
    let onSelect: (String) -> Void

    var body: some View {
        List(sources, id: \.id) { source in
            let taperName = source.taper ?? source.label
            Button {
                onSelect(source.id)
            } label: {
                SourceRow(
                    source: source,
                    isCurrent: source.id == currentID,
                    preference: taperPreferences[taperName],
                    onCyclePreference: { appModel.cycleTaperPreference(taperName) }
                )
            }
            .buttonStyle(.plain)
        }
        .listStyle(.plain)
        .frame(width: 340)
        .frame(minHeight: 80, maxHeight: 420)
    }

    @EnvironmentObject private var appModel: AppModel
}

private struct SourceRow: View {
    let source: RecordingRef
    let isCurrent: Bool
    var preference: String? = nil
    var onCyclePreference: () -> Void = {}

    private var isPreferred: Bool { preference == TaperPreference.preferred }
    private var isAvoided: Bool { preference == TaperPreference.avoided }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark")
                .font(.caption)
                .foregroundStyle(.tint)
                .opacity(isCurrent ? 1 : 0)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(source.label)
                        .font(.subheadline)
                        .fontWeight(isPreferred ? .bold : .semibold)
                        .foregroundStyle(isPreferred ? Color.accentColor : .primary)
                        .lineLimit(1)
                    if let preference {
                        Button(action: onCyclePreference) {
                            Image(systemName: isPreferred ? "hand.thumbsup.fill" : "hand.thumbsdown.fill")
                                .font(.caption)
                                .foregroundStyle(isPreferred ? Color.accentColor : Color.red)
                        }
                        .buttonStyle(.plain)
                        .help(isPreferred ? "Preferred — tap to mark avoided" : "Avoided — tap to clear")
                    } else {
                        // Owner picked a visible icon (issue #173 comment): tapping cycles
                        // neutral -> preferred -> avoided -> neutral.
                        Button(action: onCyclePreference) {
                            Image(systemName: "hand.thumbsup")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Tap to mark this taper preferred")
                    }
                    if source.hasFlac {
                        sourceBadge("FLAC", color: .green)
                    } else {
                        sourceBadge("MP3", color: .secondary)
                    }
                    if source.isSoundboard {
                        sourceBadge("SBD", color: .accentColor)
                    }
                    // The "?" is deliberate — looksLikeMatrix is a text heuristic, not a
                    // guaranteed signal (Relisten has no structured matrix flag).
                    if source.looksLikeMatrix {
                        sourceBadge("Matrix?", color: .purple)
                    }
                }
                if source.rating > 0 {
                    Text(ratingLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // Suppressed when it would just repeat the label — the label already
                // defaults to the taper's name.
                if let taper = source.taper, taper != source.label {
                    Text("Taper: \(taper)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let lineage = source.lineage {
                    Text("Lineage: \(lineage)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(
            // Preferred rows get a subtle accent wash; avoided rows stay readable but
            // read as demoted (Android mirrors this with alpha).
            RoundedRectangle(cornerRadius: 6)
                .fill(isPreferred ? Color.accentColor.opacity(0.10) : Color.clear)
        )
        .opacity(isAvoided ? 0.6 : 1.0)
        .contentShape(Rectangle())
    }

    private var ratingLine: String {
        var parts = [String(format: "★ %.1f", source.rating)]
        if source.reviewCount > 0 {
            parts.append("\(source.reviewCount) \(plural(source.reviewCount, "review"))")
        }
        return parts.joined(separator: " · ")
    }
}

private func sourceBadge(_ text: String, color: Color) -> some View {
    Text(text)
        .font(.caption2)
        .fontWeight(.bold)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
        .foregroundStyle(color)
}

// MARK: - Track Table Row (Screen 2C Specification)

private struct TrackTableRow: View {
    let trackNumber: Int
    let track: PlayableTrack
    let backend: Backend
    let artistSlug: String?
    let artistName: String?
    let recordingId: String?
    let isPlaying: Bool
    let tagSlugResolver: (String) -> String?
    let onOpenTag: (TagRef) -> Void
    let onTap: () -> Void

    @Environment(\.ledgerColors) private var colors

    private var isJamChart: Bool {
        track.tags.contains { $0.name.localizedCaseInsensitiveContains("jam") }
    }

    private var titleAndBadges: some View {
        // Track Title + Badges
        HStack(spacing: 8) {
            Text(track.title)
                .font(.system(size: 15, weight: isPlaying ? .medium : .regular))
                .foregroundStyle(isPlaying ? colors.accent : colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)

            if isJamChart {
                Text("JAM CHART")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(0.9)
                    .foregroundStyle(colors.accentTintText)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(colors.accentIcon.opacity(0.45), lineWidth: 1)
                    )
            }

            let rowTags = Array(track.tags.sorted { $0.priority > $1.priority }.prefix(3))
            ForEach(rowTags, id: \.name) { tag in
                if let slug = tagSlugResolver(tag.name) {
                    TagBadge(tag) {
                        onOpenTag(TagRef(slug: slug, name: tag.name))
                    }
                    .accessibilityIdentifier("\(AXIdentifiers.showLinkTag).\(slug)")
                } else {
                    TagBadge(tag)
                }
            }

            if isPlaying {
                Text("PLAYING")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(1.1)
                    .foregroundStyle(Color(red: 0xF2 / 255.0, green: 0xA9 / 255.0, blue: 0x3B / 255.0))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private var trackMenu: some View {
        // Dots Menu
        Menu {
            Button("Play Track", action: onTap)
            TrackLikeButton(backend: backend, trackID: track.id, likesCount: track.likesCount, likedByUser: track.likedByUser,
                           record: LikedTrackRecord(
                               trackId: track.id, backend: backend.rawValue, showDate: track.showDate ?? "",
                               artistSlug: artistSlug, artistName: artistName, recordingId: recordingId,
                               title: track.title, durationMs: track.durationMs, venueName: track.venueName,
                               artUrl: track.artURL
                           ))
            AddToPlaylistButton {
                [LocalPlaylistTrack(
                    playlistId: "", backend: backend.rawValue, trackId: track.id,
                    showDate: track.showDate ?? "", artistSlug: artistSlug, recordingId: recordingId,
                    title: track.title, durationMs: track.durationMs, venueName: track.venueName, artUrl: track.artURL
                )]
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13))
                .foregroundStyle(colors.textMuted)
                .frame(width: 30, height: 30, alignment: .trailing)
        }
        .menuStyle(.borderlessButton)
    }

    var body: some View {
        HStack(spacing: 14) {
            // Track Number
            Text("\(trackNumber)")
                .font(.system(size: 13))
                .foregroundStyle(isPlaying ? colors.accent : colors.textMuted)
                .frame(width: 26, alignment: .trailing)

            titleAndBadges
                .layoutPriority(1)

            Spacer(minLength: 0)

            // Duration
            Text(fmt(track.durationMs))
                .font(.system(size: 13))
                .foregroundStyle(colors.textSubtle)
                .frame(width: 52, alignment: .trailing)

            trackMenu
        }
        .padding(.vertical, 9)
        .padding(.horizontal, isPlaying ? 8 : 0)
        .background(
            Group {
                if isPlaying {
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
        .overlay(
            VStack {
                Spacer()
                Divider().overlay(colors.divider)
            }
        )
        .clickableRow(action: onTap)
    }
}
