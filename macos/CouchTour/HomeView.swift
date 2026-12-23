import CouchTourKit
import SwiftUI

/// Center ledger pane for macOS 3-pane layout (Screen 2A).
/// Contains the Top bar with Date and In Progress header,
/// In-Progress Shelf of 236px cards with 2px top progress bars,
/// NEXT TOUR STOPS card table with top accent bar, and
/// DISCOVER shelf of 236px cards.
struct HomeView: View {
    @EnvironmentObject private var appModel: AppModel
    @EnvironmentObject private var player: Player
    @Environment(\.ledgerColors) private var colors

    @State private var relistenArtists: [ArtistRef] = []
    @State private var recent: [PlaybackProgress] = []
    @State private var historyCount: Int = 0
    @State private var discoverCandidates: [ShowSummary] = []
    @State private var startedShowIds: Set<String> = []
    @State private var nextStopShows: [ShowSummary] = []
    @State private var youtubeNextStopRows: [YouTubeNextStop] = []
    @State private var followedChannels: [SidebarFollowedChannel] = []
    @State private var tourPreferences: [ArtistTourPreference] = []

    @State private var discoverError: Bool = false
    @State private var nextStopError: Bool = false
    @State private var finishedKeys: Set<String> = []

    @State private var artistsError: String?
    @State private var progressError: String?
    @State private var isFindingSurprise = false
    /// True until the first `reloadArtists()` resolves (success or failure), so a cold launch
    /// shows a spinner instead of empty shelves (#903).
    @State private var isLoadingHome = true
    @State private var alertMessage: String?
    @State private var tourPickerArtist: ArtistRef?
    @State private var resolvingResumeRow: String?

    private var mergedArtists: [ArtistRef] {
        mergeArtists(relistenArtists: relistenArtists, favorites: appModel.favorites.keys)
    }

    private var favoritedArtists: [ArtistRef] {
        mergedArtists.filter { appModel.favorites.keys.contains($0.key) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var today: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    private var formattedLedgerDate: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE, MMM d"
        return formatter.string(from: Date()).uppercased()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Top Ledger Bar (Date, In progress, Surprise Me, Filter pills)
                topLedgerBar

                if isLoadingHome {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                        .accessibilityIdentifier(AXIdentifiers.homeLoading)
                }

                // In Progress Shelf
                inProgressShelf
                    .padding(.bottom, 20)
                    .accessibilityIdentifier(AXIdentifiers.homeInProgress)

                // Next Tour Stops Card
                nextTourStopsCard
                    .padding(.bottom, 20)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(AXIdentifiers.homeNextTourStops)

                // Discover Shelf
                discoverShelf
                    .padding(.bottom, 24)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(AXIdentifiers.homeDiscover)

                if !followedChannels.isEmpty {
                    followedChannelsSection
                        .padding(.bottom, 24)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier(AXIdentifiers.homeFollowedChannels)
                }

                browsePlaylistsRow
                    .padding(.bottom, 24)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .background(colors.background)
        .accessibilityIdentifier(AXIdentifiers.homeScreen)
        .sheet(item: $tourPickerArtist, onDismiss: {
            Task {
                await reloadProgress()
                await reloadDiscovery()
            }
        }) { artist in
            TourPickerSheet(artist: artist)
        }
        .task {
            await reloadAll()
        }
        .onChange(of: appModel.favorites.keys) { _, _ in
            Task {
                await reloadFollowedChannels()
                await reloadDiscovery()
            }
        }
        .onChange(of: player.queueKey) { _, _ in
            Task {
                await reloadProgress()
                await reloadYouTubeNextStops()
            }
        }
        .onChange(of: player.isPlaying) { _, _ in
            Task {
                await reloadProgress()
                await reloadYouTubeNextStops()
            }
        }
        .onChange(of: player.youtubeVideo?.id) { _, _ in
            Task {
                await reloadProgress()
                await reloadYouTubeNextStops()
            }
        }
        .onChange(of: appModel.syncSession.lastSyncedAt) { _, _ in
            Task {
                await reloadProgress()
                await reloadFollowedChannels()
                await reloadYouTubeNextStops()
            }
        }
        .alert(
            "Couch Tour",
            isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            ),
            actions: { Button("OK") { alertMessage = nil } },
            message: { Text(alertMessage ?? "") }
        )
    }

    // MARK: - Browse Playlists (#428)

    private var browsePlaylistsRow: some View {
        Button {
            appModel.path.append(.publicPlaylists)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 16))
                    .foregroundStyle(colors.accentIcon)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Browse playlists")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(colors.textPrimary)
                    Text("Public playlists on phish.in")
                        .font(.system(size: 12))
                        .foregroundStyle(colors.textMuted)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(colors.textMuted)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(colors.surface)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(colors.panelBorder, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 24)
        .accessibilityIdentifier(AXIdentifiers.homeBrowsePlaylists)
    }

    // MARK: - Top Ledger Bar

    private var topLedgerBar: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(formattedLedgerDate)
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(colors.textMuted)
                    .lineLimit(1)

                Button {
                    appModel.path.append(.listening)
                } label: {
                    HStack(spacing: 6) {
                        Text("In progress")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(colors.textPrimary)
                            .lineLimit(1)

                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(colors.textMuted)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("In progress — open History")
            }
            .fixedSize(horizontal: true, vertical: false)

            Spacer()

            // Surprise Me Pill
            Button {
                Task { await surpriseMe() }
            } label: {
                HStack(spacing: 8) {
                    if isFindingSurprise {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "shuffle")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 16, height: 16)
                    }
                    Text("Surprise me")
                        .font(.system(size: 14, weight: .medium))
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .frame(height: 38)
                .foregroundStyle(colors.accentTintText)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(colors.accent, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(isFindingSurprise || mergedArtists.isEmpty)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 14)
    }

    // MARK: - In Progress Shelf

    @ViewBuilder
    private var inProgressShelf: some View {
        if recent.isEmpty {
            ContentUnavailableView(
                "Nothing in progress",
                systemImage: "play.circle",
                description: Text("Shows you start playing will show up here.")
            )
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(recent, id: \.queueKey) { item in
                        inProgressCard(item)
                            // Without a container the card's identifier replaces the ones on its
                            // links and menu, so nothing inside it can be found by its own.
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("\(AXIdentifiers.homeInProgressCard).\(item.queueKey)")
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 2)
                .padding(.bottom, 6)
            }
        }
    }

    private func inProgressCard(_ item: PlaybackProgress) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top 2px Progress Bar Overlay
            let frac: Double = {
                if player.queueKey == item.queueKey, let dur = player.currentTrack?.durationMs, dur > 0 {
                    return progressFraction(positionMs: player.positionMs, durationMs: dur)
                }
                return 0.45
            }()
            ProgressBarOverlay(fraction: frac)

            VStack(alignment: .leading, spacing: 0) {
                inProgressHeader(item)

                // Track Title
                Text(item.trackTitle.isEmpty ? "Track" : item.trackTitle)
                    .font(.system(size: 14))
                    .foregroundStyle(colors.textSecondary)
                    .padding(.top, 8)
                    .lineLimit(1)

                // Venue: only a show's tape stores one (as the subtitle); other queues keep the
                // generic line.
                Group {
                    if rowNamesAShow(item), !item.subtitle.isEmpty {
                        EntityLink(item.subtitle, identifier: AXIdentifiers.homeInProgressLinkVenue) {
                            Task { alertMessage = await appModel.open(.venue, of: item) }
                        }
                    } else if appModel.externalSources.isMissingM3uRecord(queueKey: item.queueKey) {
                        // An M3U started on another device whose record hasn't synced in (#1086).
                        Text(m3uMissingRecordMessage)
                            .accessibilityIdentifier(AXIdentifiers.homeInProgressMissingM3uRecord)
                    } else {
                        Text("Live recording")
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(colors.textMuted)
                .padding(.top, 2)
                .lineLimit(1)

                inProgressPlayRow(item)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 13)
        }
        .frame(width: 236)
        .background(colors.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(colors.panelBorder, lineWidth: 1)
        )
    }

    /// Artist + date on the left, the row actions menu on the right.
    private func inProgressHeader(_ item: PlaybackProgress) -> some View {
        // Header: Artist + Date + Menu
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Group {
                    if rowNamesAShow(item) {
                        EntityLink(ArtistAbbreviations.label(for: item.artist), identifier: AXIdentifiers.homeInProgressLinkArtist) {
                            Task { alertMessage = await appModel.open(.artist, of: item) }
                        }
                    } else {
                        Text(ArtistAbbreviations.label(for: item.artist))
                    }
                }
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(colors.textPrimary)
                .lineLimit(1)

                Group {
                    if rowNamesAShow(item) {
                        EntityLink(formatShowDate(item.title), identifier: AXIdentifiers.homeInProgressLinkDate) {
                            Task { alertMessage = await appModel.open(.date, of: item) }
                        }
                    } else {
                        Text(formatShowDate(item.title))
                    }
                }
                .font(.system(size: 15))
                .foregroundStyle(colors.textPrimary)
                .lineLimit(1)
            }

            Spacer()

            Menu {
                Button("Open show") { Task { await openResumeRow(item) } }
                Button("Play from start") { Task { await tapResume(item) } }
                Button("Mark completed") { Task { await markResumeRowCompleted(item) } }
                Button("Remove from in progress") { Task { await removeResumeRow(item) } }
                    .accessibilityIdentifier(AXIdentifiers.homeInProgressClear)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13))
                    .foregroundStyle(colors.textMuted)
                    .frame(width: 26, height: 26)
            }
            .menuStyle(.borderlessButton)
            .frame(width: 26, height: 26)
            .accessibilityIdentifier(AXIdentifiers.homeInProgressMenu)
        }
    }

    /// Elapsed time on the left, the resume button on the right.
    private func inProgressPlayRow(_ item: PlaybackProgress) -> some View {
        // Bottom Row: Elapsed time + Play button
        HStack(alignment: .center) {
            let posMs = (player.queueKey == item.queueKey) ? player.positionMs : item.positionMs
            let timeLabel = "\(fmt(posMs)) elapsed"
            Text(timeLabel)
                .font(.system(size: 12))
                .foregroundStyle(colors.textSubtle)

            Spacer()

            Button {
                Task { await tapResume(item) }
            } label: {
                Circle()
                    .stroke(colors.accentIcon, lineWidth: 1)
                    .frame(width: 30, height: 30)
                    .overlay(
                        Image(systemName: "play.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(colors.accentTintText)
                    )
                    // A stroke-only circle under .plain has no hit area inside the ring (#802).
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play \(item.trackTitle)")
        }
        .padding(.top, 12)
    }

    // MARK: - Next Tour Stops Card

    /// One row per favorite artist, each its next unplayed tour show (#833).
    private var nextStopRows: [ShowSummary] {
        nextStopPerArtist(candidates: nextStopShows, played: playedShowIds(from: finishedKeys))
    }

    private var nextTourStopsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top 2px Accent Bar: #f2a93b -> #f06bb0
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0xF2 / 255.0, green: 0xA9 / 255.0, blue: 0x3B / 255.0),
                            Color(red: 0xF0 / 255.0, green: 0x6B / 255.0, blue: 0xB0 / 255.0),
                            Color.clear
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(height: 2)

            // Header Row
            HStack {
                Text("NEXT TOUR STOPS")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(colors.textMuted)

                Spacer()

                NavigationLink(value: Route.artists) {
                    HStack(spacing: 4) {
                        Text("Favorite artists")
                            .font(.system(size: 12))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10))
                    }
                    .foregroundStyle(colors.accentTintText)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)

            // Table rows
            if nextStopError && youtubeNextStopRows.isEmpty {
                VStack(spacing: 12) {
                    ContentUnavailableView(
                        "Couldn't load tour stops",
                        systemImage: "exclamationmark.triangle",
                        description: Text("There was a problem loading tour stops.")
                    )
                    Button("Retry") {
                        Task { await reloadDiscovery() }
                    }
                }
                .padding(.vertical, 24)
            } else if !nextStopRows.isEmpty || !youtubeNextStopRows.isEmpty {
                ForEach(nextStopRows, id: \.artist.key) { show in
                    tourStopRow(show: show)
                }
                ForEach(youtubeNextStopRows, id: \.channel.channelId) { stop in
                    youtubeTourStopRow(stop: stop)
                }
            } else {
                ContentUnavailableView(
                    "No upcoming tour stops",
                    systemImage: "mappin.and.ellipse",
                    description: Text("Dates for your favorite artists will show up here.")
                )
                .padding(.vertical, 24)
            }
        }
        .padding(.horizontal, 0)
        .background(colors.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(colors.panelBorder, lineWidth: 1)
        )
        .padding(.horizontal, 24)
    }

    private func tourStopRow(show: ShowSummary) -> some View {
        HStack(spacing: 10) {
            // The row is clickable behind its links: the artist, date and venue are their own
            // targets and the rest of the row (tour, rating, gaps) still opens the show.
            do {
                HStack(spacing: 10) {
                    EntityLink.artist(show.artist, text: ArtistAbbreviations.label(for: show.artist.name),
                                      id: AXIdentifiers.homeNextStopLinkArtist, appModel: appModel)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(colors.textPrimary)
                        .frame(minWidth: 55, maxWidth: 140, alignment: .leading)
                        .lineLimit(1)

                    EntityLink.date(show, id: AXIdentifiers.homeNextStopLinkDate, appModel: appModel)
                        .font(.system(size: 15))
                        .foregroundStyle(colors.textPrimary)
                        .frame(minWidth: 75, maxWidth: 110, alignment: .leading)
                        .lineLimit(1)

                    HStack(spacing: 0) {
                        if !show.where_.isEmpty,
                           let link = EntityLink.venue(show, text: show.where_, id: AXIdentifiers.homeNextStopLinkVenue, appModel: appModel) {
                            link
                        } else if !show.where_.isEmpty {
                            Text(show.where_)
                        }
                        if let tour = show.tourName, !tour.isEmpty {
                            Text(show.where_.isEmpty ? tour : " · \(tour)")
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(colors.textMuted)
                    // Keep a floor so the venue link never collapses to zero width on a narrow row.
                    .frame(minWidth: 60, maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)

                    if show.rating > 0 {
                        Text(String(format: "★ %.1f", show.rating))
                            .font(.system(size: 13))
                            .foregroundStyle(colors.ratingAmber)
                            .frame(minWidth: 40, maxWidth: 64, alignment: .trailing)
                            .lineLimit(1)
                    } else {
                        Spacer().frame(minWidth: 0, maxWidth: 64)
                    }
                }
                // No contentShape here: it made the HStack itself take clicks on the row's empty
                // space, so they never reached the clickableRow button behind it (#938).
                .clickableRow(identifier: "\(AXIdentifiers.homeNextStopChip).\(show.artist.backend.rawValue).\(show.artist.id)") {
                    appModel.path.append(.show(show))
                }
            }

            // Target resolution for "Track tour…" is direct (`show.artist`) since the control lives
            // directly on the per-artist `tourStopRow`, unlike Android's header action which resolves
            // across focused artist / show / favorites (#354). Extracting a one-line getter into CouchTourKit
            // is not worth it (and NextStop.swift is out of scope for #361); verified via UAT (uat-078)
            // and build checks.
            Button {
                tourPickerArtist = show.artist
            } label: {
                Text("Track tour…")
                    .font(.system(size: 12))
                    .foregroundStyle(colors.accentTintText)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(AXIdentifiers.homeTrackTour)
            .accessibilityLabel("Track tour for \(show.artist.name)")

            Button {
                Task {
                    await tapPlayShow(show)
                }
            } label: {
                Circle()
                    .stroke(colors.accentIcon, lineWidth: 1)
                    .frame(width: 30, height: 30)
                    .overlay(
                        Image(systemName: "play.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(colors.accentTintText)
                    )
            }
            .buttonStyle(.plain)
            .frame(minWidth: 30, maxWidth: 40, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .border(width: 1, edges: [.top], color: colors.divider)
        .contextMenu {
            Button {
                tourPickerArtist = show.artist
            } label: {
                Label("Track tour…", systemImage: "mappin.and.ellipse")
            }
        }
    }

    private func youtubeTourStopRow(stop: YouTubeNextStop) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    appModel.path.append(.youtubeChannel(.channelId(stop.channel.channelId), title: stop.channel.title))
                } label: {
                    Text(stop.channel.title.isEmpty ? stop.channel.channelId : stop.channel.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(colors.textPrimary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .frame(minWidth: 55, maxWidth: 140, alignment: .leading)

                Text(stop.video.title)
                    .font(.system(size: 14))
                    .foregroundStyle(colors.textSecondary)
                    .lineLimit(1)
                    .frame(minWidth: 60, maxWidth: .infinity, alignment: .leading)

                Text("YouTube")
                    .font(.system(size: 12))
                    .foregroundStyle(colors.textMuted)
                    .frame(minWidth: 44, maxWidth: 64, alignment: .trailing)
                    .lineLimit(1)
            }
            .clickableRow(identifier: "\(AXIdentifiers.homeNextStopYouTubeRow).\(stop.channel.channelId)") {
                tapPlayYouTubeStop(stop)
            }

            Button {
                tapPlayYouTubeStop(stop)
            } label: {
                Circle()
                    .stroke(colors.accentIcon, lineWidth: 1)
                    .frame(width: 30, height: 30)
                    .overlay(
                        Image(systemName: "play.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(colors.accentTintText)
                    )
            }
            .buttonStyle(.plain)
            .frame(minWidth: 30, maxWidth: 40, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .border(width: 1, edges: [.top], color: colors.divider)
    }

    // MARK: - Followed Channels (#1113)

    private var followedChannelsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("FOLLOWED CHANNELS")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(colors.textMuted)

                Spacer()

                Text("\(followedChannels.count) \(followedChannels.count == 1 ? "channel" : "channels")")
                    .font(.system(size: 12))
                    .foregroundStyle(colors.textMuted)
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 8)

            GradientHairline(height: 1, opacity: 0.85)
                .padding(.horizontal, 24)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(followedChannels, id: \.channelId) { channel in
                        Button {
                            appModel.path.append(.youtubeChannel(.channelId(channel.channelId), title: channel.title))
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkView(url: channel.thumbnailURL, artist: channel.title, size: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(channel.title)
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(colors.textPrimary)
                                        .lineLimit(1)
                                    Text("YouTube channel")
                                        .font(.system(size: 12))
                                        .foregroundStyle(colors.textMuted)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .frame(width: 236)
                            .background(colors.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(colors.panelBorder, lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("\(AXIdentifiers.homeFollowedChannelCard).\(channel.channelId)")
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 6)
            }
        }
    }

    // MARK: - Discover Shelf

    /// Applied live rather than cached with the candidates, so a show leaves the shelf as soon
    /// as it's started instead of at midnight.
    private var discoverShows: [ShowSummary] {
        pickDiscoverShows(candidates: discoverCandidates, started: startedShowIds, today: today)
    }

    private var discoverShelf: some View {
        let discoverShows = discoverShows
        return VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                Text("DISCOVER")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(colors.textMuted)

                Spacer()

                Text("\(discoverShows.count) shows")
                    .font(.system(size: 12))
                    .foregroundStyle(colors.textMuted)
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 8)

            GradientHairline(height: 1, opacity: 0.85)
                .padding(.horizontal, 24)

            if discoverError {
                VStack(spacing: 12) {
                    ContentUnavailableView(
                        "Couldn't load shows",
                        systemImage: "exclamationmark.triangle",
                        description: Text("There was a problem loading shows.")
                    )
                    Button("Retry") {
                        Task { await reloadDiscovery() }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
            } else if discoverShows.isEmpty {
                ContentUnavailableView(
                    "Nothing to discover",
                    systemImage: "sparkles",
                    description: Text("Top-rated shows from your favorites that you haven't started will show up here.")
                )
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(discoverShows, id: \.self) { show in
                            discoverCard(show: show)
                                .contentShape(Rectangle())
                                .onTapGesture { appModel.path.append(.show(show)) }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
                    .padding(.bottom, 12)
                }
            }
        }
    }

    private func discoverCard(show: ShowSummary) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                EntityLink.artist(show.artist, text: ArtistAbbreviations.label(for: show.artist.name),
                                  id: AXIdentifiers.homeDiscoverLinkArtist, appModel: appModel)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(colors.textPrimary)
                    .lineLimit(1)
                Spacer()
            }

            EntityLink.date(show, id: AXIdentifiers.homeDiscoverLinkDate, appModel: appModel)
                .font(.system(size: 15))
                .foregroundStyle(colors.textPrimary)
                .padding(.top, 1)

            Group {
                if let link = EntityLink.venue(show, text: show.where_, id: AXIdentifiers.homeDiscoverLinkVenue, appModel: appModel) {
                    link
                } else {
                    Text(show.where_.isEmpty ? "Live Venue" : show.where_)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(colors.textMuted)
            .padding(.top, 8)
            .lineLimit(1)

            HStack {
                if show.rating > 0 {
                    Text(String(format: "★ %.1f", show.rating))
                        .font(.system(size: 12))
                        .foregroundStyle(colors.ratingAmber)
                } else if show.likesCount > 0 {
                    Text("♥ \(show.likesCount)")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(red: 0xF0 / 255.0, green: 0x6B / 255.0, blue: 0xB0 / 255.0))
                }
                Spacer()
                Button {
                    Task { await tapPlayShow(show) }
                } label: {
                    Circle()
                        .stroke(colors.accentIcon, lineWidth: 1)
                        .frame(width: 30, height: 30)
                        .overlay(
                            Image(systemName: "play.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(colors.accentTintText)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play \(show.artist.name) \(show.date)")
            }
            .padding(.top, 12)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 236)
        .background(colors.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(colors.panelBorder, lineWidth: 1)
        )
    }

    private func tapPlayShow(_ show: ShowSummary) async {
        do {
            let detail = try await sourceFor(show.artist.backend).show(
                artist: show.artist, date: show.date, recordingId: nil
            )
            if !detail.tracks.isEmpty {
                player.play(detail: detail, startIndex: 0)
                appModel.showNowPlaying = true
            }
        } catch {
            alertMessage = "Couldn't play show: \(error.localizedDescription)"
        }
    }

    private func tapPlayYouTubeStop(_ stop: YouTubeNextStop) {
        player.playYoutube(video: YouTubeVideo(
            id: stop.video.videoId,
            title: stop.video.title,
            thumbnailURL: stop.channel.thumbnailURL,
            durationMs: nil,
            publishedAt: stop.video.publishedAtMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) },
            channelId: stop.channel.channelId,
            description: nil
        ))
        appModel.showNowPlaying = true
    }
    // MARK: - Actions & Data Loading

    private func surpriseMe() async {
        guard !mergedArtists.isEmpty else { return }
        isFindingSurprise = true
        do {
            let show = try await pickRandomShow(artists: surpriseMeArtists(favorited: favoritedArtists, merged: mergedArtists))
            let detail = try await sourceFor(show.artist.backend).show(
                artist: show.artist, date: show.date, recordingId: nil
            )
            if !detail.tracks.isEmpty {
                player.play(detail: detail, startIndex: 0)
                appModel.showNowPlaying = true
            }
        } catch {
            alertMessage = "Couldn't find a random show: \(error.localizedDescription)"
        }
        isFindingSurprise = false
    }

    private func tapResume(_ row: PlaybackProgress) async {
        do {
            try await resume(
                row,
                player: player,
                localPlaylistStore: appModel.localPlaylistStore,
                likedTracks: appModel.likedTracks,
                externalSources: appModel.externalSources
            )
        } catch {
            alertMessage = "Couldn't resume \(row.title): \(error.localizedDescription)"
        }
    }

    private func openResumeRow(_ row: PlaybackProgress) async {
        resolvingResumeRow = row.queueKey
        do {
            switch try await resolveNavigationTarget(
                for: row,
                localPlaylistStore: appModel.localPlaylistStore,
                likedTracks: appModel.likedTracks,
                externalSources: appModel.externalSources
            ) {
            case .show(let show): appModel.path.append(.show(show))
            case .localPlaylist(let playlist): appModel.path.append(.localPlaylist(playlist))
            case .publicPlaylist(let playlist): appModel.path.append(.publicPlaylist(playlist))
            case .externalSource(let ref, let title): appModel.path.append(.externalSource(ref, title: title))
            }
        } catch {
            alertMessage = "Couldn't open \(row.title): \(error.localizedDescription)"
        }
        resolvingResumeRow = nil
    }

    private func markResumeRowCompleted(_ row: PlaybackProgress) async {
        guard let store = appModel.progressStore else { return }
        do {
            try store.markFinished(key: row.queueKey)
            appModel.syncSession.requestDebouncedPush(store)
            await reloadProgress()
        } catch {
            alertMessage = "Couldn't update \(row.title): \(error.localizedDescription)"
        }
    }

    private func removeResumeRow(_ row: PlaybackProgress) async {
        guard let store = appModel.progressStore else { return }
        do {
            try store.dismiss(key: row.queueKey)
            appModel.syncSession.requestDebouncedPush(store)
            await reloadProgress()
        } catch {
            alertMessage = "Couldn't remove \(row.title): \(error.localizedDescription)"
        }
    }

    private func reloadAll() async {
        // UI-test hook: hold the loading state so the spinner can be asserted deterministically.
        if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_HOME_LOADING"] == "1" { return }
        defer { isLoadingHome = false }
        // Home discovery waits for startup restore so it can't compete with Now Playing (#963).
        await appModel.startupRestored()
        await reloadArtists()
        await reloadProgress()
        await reloadFollowedChannels()
        await reloadDiscovery()
    }

    private func reloadFollowedChannels() async {
        followedChannels = await resolveSidebarFollowedChannels(
            favoriteKeys: appModel.favorites.keys,
            cache: appModel.youtubeChannelCache
        )
    }

    private func reloadYouTubeNextStops() async {
        let channelIds = appModel.favorites.followedYouTubeChannelIds()
        guard !channelIds.isEmpty else {
            youtubeNextStopRows = []
            return
        }
        let prefsMap = Dictionary(uniqueKeysWithValues: tourPreferences.map { ($0.artistKey, $0) })
        let source = CachedYouTubeChannelSource(cache: appModel.youtubeChannelCache)
        youtubeNextStopRows = await youtubeNextStops(
            followedChannels: channelIds,
            source: source,
            finishedKeys: finishedKeys,
            preferences: prefsMap
        )
    }

    private func reloadArtists() async {
        do {
            relistenArtists = try await RelistenCatalogSource.shared.artists()
            artistsError = nil
        } catch {
            artistsError = "Couldn't load artists: \(error.localizedDescription)"
        }
    }

    private func reloadProgress() async {
        if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_IN_PROGRESS"] == "1" {
            recent = [
                PlaybackProgress(
                    queueKey: "show:2024-10-25",
                    title: "2024-10-25",
                    subtitle: "Madison Square Garden · New York, NY",
                    trackIndex: 0,
                    positionMs: 120_000,
                    trackTitle: "Sample Jam",
                    updatedAt: 1_700_000_000_000,
                    artist: "Phish"
                )
            ]
            return
        }
        guard let store = appModel.progressStore else {
            progressError = appModel.progressStoreError
            return
        }
        do {
            recent = try store.inProgress()
            let history = try store.history()
            historyCount = history.count
            startedShowIds = playedShowIds(from: history.map(\.queueKey))
            finishedKeys = Set(history.filter(\.finished).map(\.queueKey))
            tourPreferences = try store.getAllTourPreferences()
            progressError = nil
        } catch {
            progressError = "Couldn't load your listening history: \(error.localizedDescription)"
        }
    }

    private func reloadDiscovery() async {
        await appModel.startupRestored()
        if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_NEXT_STOP"] == "1" {
            let sample = ShowSummary(
                artist: ArtistRef(backend: .phishin, id: "phish", name: "Phish"),
                date: "2024-10-25",
                venue: "Madison Square Garden",
                location: "New York, NY",
                tourName: "Fall 2024"
            )
            nextStopShows = [sample]
            return
        }

        let favs = favoritedArtists
        let dateStr = today

        discoverError = false
        nextStopError = false

        if !favs.isEmpty {
            do {
                discoverCandidates = try await Discover.load(favorites: favs, today: dateStr)
            } catch {
                discoverError = true
                discoverCandidates = []
            }
        } else {
            discoverCandidates = []
        }

        if !favs.isEmpty {
            do {
                let candidateShows = try await NextStop.load(
                    favorites: favs, today: dateStr, preferences: tourPreferences
                )
                nextStopShows = candidateShows
            } catch {
                nextStopError = true
                nextStopShows = []
            }
        } else {
            nextStopShows = []
        }

        await reloadYouTubeNextStops()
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

