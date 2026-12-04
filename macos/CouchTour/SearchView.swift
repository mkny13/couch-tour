import CouchTourKit
import SwiftUI

/// Debounced search view matching macOS Screen 2B.
/// Features prominent query header, stagelight hairline, count tabs with underline,
/// filter chips, and fixed-column ledger table layout with Type and Jam Chart badges.
struct SearchView: View {
    @EnvironmentObject private var appModel: AppModel
    @EnvironmentObject private var player: Player
    @Environment(\.ledgerColors) private var colors

    @State private var hits: SearchHits?
    @State private var selectedArtist: ArtistRef?
    @State private var soundboardOnly = false
    @State private var jamChartOnly = false
    @State private var selectedTab: SearchTab = .all
    @State private var sortMode: SearchSortMode = .relevance

    enum SearchTab: String, CaseIterable {
        case all = "All"
        case artists = "Artists"
        case tracks = "Tracks"
        case shows = "Shows"
        case songs = "Songs"
        case venues = "Venues"
        case playlists = "Playlists"
    }

    private var term: String { appModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var filteredHits: SearchHits? {
        guard let hits else { return nil }
        let h = hits.filteredTo(selectedArtist)
        var tracks = h.tracks.sortedForSearch(by: sortMode)
        var shows = h.shows.sortedForSearch(by: sortMode)
        let slices = h.slices

        if soundboardOnly {
            shows = shows.filter { show in
                show.tags.contains { $0.name.localizedCaseInsensitiveContains("sbd") }
            }
            tracks = tracks.filter { track in
                track.tags.contains { $0.name.localizedCaseInsensitiveContains("sbd") }
            }
        }

        if jamChartOnly {
            tracks = tracks.filter { track in
                track.tags.contains { $0.name.localizedCaseInsensitiveContains("jam") }
            }
            shows = shows.filter { show in
                show.tags.contains { $0.name.localizedCaseInsensitiveContains("jam") }
            }
        }

        return SearchHits(
            artists: h.artists,
            shows: shows,
            slices: slices,
            tracks: tracks,
            playlists: h.playlists,
            failed: h.failed
        )
    }

    var body: some View {
        let activeHits = filteredHits
        return VStack(spacing: 0) {
            queryHeader
            stagelightHairline
            searchTabs(activeHits)
            filterChips
            columnHeaders
            Divider()
                .overlay(colors.divider)
                .padding(.horizontal, 24)
            resultsList(activeHits)
        }
        .frame(maxWidth: .infinity)
        .background(colors.background)
        .task(id: term) {
            guard term.count >= 3 else {
                hits = nil
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            hits = await searchAll(term)
        }
    }

    private var queryHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18))
                .foregroundStyle(colors.textMuted)

            TextField("Search artists, shows, tracks…", text: $appModel.searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(colors.textPrimary)
                .accessibilityIdentifier(AXIdentifiers.searchField)

            if !appModel.searchQuery.isEmpty {
                Button {
                    appModel.searchQuery = ""
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14))
                        .foregroundStyle(colors.textMuted)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AXIdentifiers.searchClear)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 14)
    }

    /// Stagelight gradient hairline under the query field.
    private var stagelightHairline: some View {
        Rectangle()
            .fill(
                LinearGradient(
                    colors: [
                        Color.clear,
                        Color(red: 0x5B / 255.0, green: 0x8C / 255.0, blue: 1.0).opacity(0.8),
                        Color(red: 0x91 / 255.0, green: 0x84 / 255.0, blue: 0xD9 / 255.0),
                        Color(red: 0xF0 / 255.0, green: 0x6B / 255.0, blue: 0xB0 / 255.0),
                        Color(red: 0xF2 / 255.0, green: 0xA9 / 255.0, blue: 0x3B / 255.0).opacity(0.8),
                        Color.clear
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .frame(height: 1)
    }

    /// Tabs with counts and underline.
    private func searchTabs(_ activeHits: SearchHits?) -> some View {
        HStack(spacing: 12) {
            let artistCount = activeHits?.artists.count ?? 0
            let trackCount = activeHits?.tracks.count ?? 0
            let showCount = activeHits?.shows.count ?? 0
            let songSlices = activeHits?.slices.filter { $0.kind == .song } ?? []
            let venueSlices = activeHits?.slices.filter { $0.kind == .venue } ?? []
            let songCount = songSlices.count
            let venueCount = venueSlices.count
            let playlistCount = activeHits?.playlists.count ?? 0
            let allCount = artistCount + trackCount + showCount + songCount + venueCount + playlistCount

            searchTabItem(title: "All", count: allCount, tab: .all, identifier: AXIdentifiers.searchTabAll)
            searchTabItem(title: "Artists", count: artistCount, tab: .artists, identifier: AXIdentifiers.searchTabArtists)
            searchTabItem(title: "Tracks", count: trackCount, tab: .tracks, identifier: AXIdentifiers.searchTabTracks)
            searchTabItem(title: "Shows", count: showCount, tab: .shows, identifier: AXIdentifiers.searchTabShows)
            searchTabItem(title: "Songs", count: songCount, tab: .songs, identifier: AXIdentifiers.searchTabSongs)
            searchTabItem(title: "Venues", count: venueCount, tab: .venues, identifier: AXIdentifiers.searchTabVenues)
            searchTabItem(title: "Playlists", count: playlistCount, tab: .playlists, identifier: AXIdentifiers.searchTabPlaylists)

            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var filterChips: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(SearchSortMode.allCases, id: \.self) { mode in
                    Button {
                        sortMode = mode
                    } label: {
                        HStack {
                            Text(mode.displayName)
                            if sortMode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                filterPill("Sort: \(sortMode.displayName) ▾", isSelected: sortMode != .relevance)
            }
            .menuStyle(.borderlessButton)

            if let artists = hits?.artistsPresent, artists.count > 1 {
                Menu {
                    Button("All Artists") {
                        selectedArtist = nil
                    }
                    Divider()
                    ForEach(artists, id: \.self) { artist in
                        Button(artist.name) {
                            selectedArtist = artist
                        }
                    }
                } label: {
                    filterPill(selectedArtist != nil ? "\(selectedArtist!.name) ▾" : "Artist ▾", isSelected: selectedArtist != nil)
                }
                .menuStyle(.borderlessButton)
            }

            Button {
                soundboardOnly.toggle()
            } label: {
                filterPill("Soundboard", isSelected: soundboardOnly)
            }
            .buttonStyle(.plain)

            Button {
                jamChartOnly.toggle()
            } label: {
                filterPill("Jam chart only", isSelected: jamChartOnly)
            }
            .buttonStyle(.plain)

            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
    }

    private var columnHeaders: some View {
        HStack(spacing: 10) {
            Text("ARTIST")
                .frame(minWidth: 50, maxWidth: 110, alignment: .leading)
                .lineLimit(1)
            Text("DATE")
                .frame(minWidth: 60, maxWidth: 100, alignment: .leading)
                .lineLimit(1)
            Text("TITLE / TRACK")
                .frame(minWidth: 70, maxWidth: 150, alignment: .leading)
                .lineLimit(1)
            Text("VENUE")
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
            Text("TIME · LIKES")
                .frame(minWidth: 50, maxWidth: 90, alignment: .trailing)
                .lineLimit(1)
            Spacer()
                .frame(minWidth: 0, maxWidth: 34)
        }
        .font(.system(size: 11, weight: .semibold))
        .tracking(1.4)
        .foregroundStyle(colors.textMuted)
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
    }

    private func resultsList(_ activeHits: SearchHits?) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if term.count < 3 {
                    VStack(spacing: 12) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 32))
                            .foregroundStyle(colors.textMuted)
                        Text("Type at least 3 characters to search artists, shows, and tracks")
                            .font(.system(size: 14))
                            .foregroundStyle(colors.textMuted)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else if let activeHits {
                    let songSlices = activeHits.slices.filter { $0.kind == .song }
                    let venueSlices = activeHits.slices.filter { $0.kind == .venue }
                    let totalHits = activeHits.artists.count + activeHits.tracks.count + activeHits.shows.count + activeHits.slices.count + activeHits.playlists.count
                    if totalHits == 0 {
                        VStack(spacing: 12) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 32))
                                .foregroundStyle(colors.textMuted)
                            Text("No results found for \"\(term)\"")
                                .font(.system(size: 14))
                                .foregroundStyle(colors.textMuted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                    } else {
                        switch selectedTab {
                        case .all:
                            ForEach(activeHits.artists, id: \.self) { artist in
                                searchArtistRow(artist: artist)
                            }
                            ForEach(activeHits.tracks, id: \.id) { track in
                                searchTrackRow(track: track)
                            }
                            ForEach(activeHits.shows, id: \.self) { show in
                                searchShowRow(show: show)
                            }
                            ForEach(songSlices, id: \.self) { slice in
                                searchSliceRow(slice: slice)
                            }
                            ForEach(venueSlices, id: \.self) { slice in
                                searchSliceRow(slice: slice)
                            }
                            ForEach(activeHits.playlists, id: \.self) { playlist in
                                searchPlaylistRow(playlist: playlist)
                            }
                        case .artists:
                            ForEach(activeHits.artists, id: \.self) { artist in
                                searchArtistRow(artist: artist)
                            }
                        case .tracks:
                            ForEach(activeHits.tracks, id: \.id) { track in
                                searchTrackRow(track: track)
                            }
                        case .shows:
                            ForEach(activeHits.shows, id: \.self) { show in
                                searchShowRow(show: show)
                            }
                        case .songs:
                            ForEach(songSlices, id: \.self) { slice in
                                searchSliceRow(slice: slice)
                            }
                        case .venues:
                            ForEach(venueSlices, id: \.self) { slice in
                                searchSliceRow(slice: slice)
                            }
                        case .playlists:
                            ForEach(activeHits.playlists, id: \.self) { playlist in
                                searchPlaylistRow(playlist: playlist)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
        }
    }

    private func searchTabItem(title: String, count: Int, tab: SearchTab, identifier: String) -> some View {
        Button {
            selectedTab = tab
        } label: {
            VStack(spacing: 6) {
                Text("\(title) \(count)")
                    .font(.system(size: 13, weight: selectedTab == tab ? .medium : .regular))
                    .foregroundStyle(selectedTab == tab ? colors.textPrimary : colors.textMuted)

                Rectangle()
                    .fill(selectedTab == tab ? colors.accentIcon : Color.clear)
                    .frame(height: 2)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        // The smoke journeys read the hit count off the tab; a plain-style Button over a
        // VStack exposes an empty AXTitle, so publish the count as the AXValue.
        .accessibilityValue("\(count)")
    }

    private func filterPill(_ title: String, isSelected: Bool = false) -> some View {
        Text(title)
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .frame(height: 30)
            .foregroundStyle(isSelected ? colors.accentTintText : colors.textSubtle)
            .background(isSelected ? (colors.isDark ? colors.accent.opacity(0.14) : colors.accentTintText.opacity(0.10)) : Color.clear, in: Capsule())
            .overlay(
                Capsule().stroke(isSelected ? colors.accentIcon : colors.controlOutline, lineWidth: 1)
            )
    }

    private func searchTrackRow(track: Track) -> some View {
        let trackShow: ShowSummary? = track.showDate.map {
            ShowSummary(artist: PHISH, date: $0, venue: track.venueName, location: track.venueLocation)
        }
        return HStack(spacing: 10) {
            EntityLink.artist(PHISH, text: ArtistAbbreviations.label(for: "Phish"),
                              id: AXIdentifiers.searchLinkArtist, appModel: appModel)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(colors.textPrimary)
                .frame(minWidth: 50, maxWidth: 110, alignment: .leading)
                .lineLimit(1)

            Group {
                if let trackShow {
                    EntityLink.date(trackShow, id: AXIdentifiers.searchLinkDate, appModel: appModel)
                } else {
                    Text(formatShowDate(track.showDate ?? ""))
                }
            }
                .font(.system(size: 15))
                .foregroundStyle(colors.textPrimary)
                .frame(minWidth: 60, maxWidth: 100, alignment: .leading)
                .lineLimit(1)

            Text(track.title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(colors.textPrimary)
                .frame(minWidth: 70, maxWidth: 150, alignment: .leading)
                .lineLimit(1)
                
            ForEach(track.tags.sorted(by: { $0.priority > $1.priority }).prefix(2), id: \.name) { tag in
                TagBadge(tag) {
                    appModel.searchQuery = tag.name
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Group {
                    if let trackShow, let link = EntityLink.venue(trackShow, text: track.venueName, id: AXIdentifiers.searchLinkVenue, appModel: appModel) {
                        link
                    } else {
                        Text(track.venueName ?? "Live Venue")
                    }
                }
                    .font(.system(size: 14))
                    .foregroundStyle(colors.textSecondary)
                    .lineLimit(1)

                Text(track.venueLocation ?? "")
                    .font(.system(size: 12))
                    .foregroundStyle(colors.textMuted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Text(fmt(track.duration))
                    .font(.system(size: 13))
                    .foregroundStyle(colors.textSubtle)

                if track.likesCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(red: 0xF0 / 255.0, green: 0x6B / 255.0, blue: 0xB0 / 255.0))
                        Text("\(track.likesCount)")
                            .font(.system(size: 11))
                            .foregroundStyle(colors.textMuted)
                    }
                }
            }
            .frame(minWidth: 50, maxWidth: 90, alignment: .trailing)
            .lineLimit(1)

            Button {
                guard let showDate = track.showDate else { return }
                Task {
                    do {
                        let detail = try await sourceFor(.phishin).show(artist: PHISH, date: showDate, recordingId: nil)
                        if let idx = detail.tracks.firstIndex(where: { $0.id == String(track.id) }) {
                            player.play(detail: detail, startIndex: idx)
                            appModel.showNowPlaying = true
                        }
                    } catch {}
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
            .frame(minWidth: 0, maxWidth: 34, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let showDate = track.showDate {
                let summary = ShowSummary(artist: PHISH, date: showDate, venue: track.venueName, location: track.venueLocation)
                appModel.path.append(.show(summary))
            }
        }
        .padding(.vertical, 10)
        .border(width: 1, edges: [.bottom], color: colors.divider)
    }

    private func searchShowRow(show: ShowSummary) -> some View {
        HStack(spacing: 10) {
            EntityLink.artist(show.artist, text: ArtistAbbreviations.label(for: show.artist.name),
                              id: AXIdentifiers.searchLinkArtist, appModel: appModel)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(colors.textPrimary)
                .frame(minWidth: 50, maxWidth: 110, alignment: .leading)
                .lineLimit(1)

            EntityLink.date(show, id: AXIdentifiers.searchLinkDate, appModel: appModel)
                .font(.system(size: 15))
                .foregroundStyle(colors.textPrimary)
                .frame(minWidth: 60, maxWidth: 100, alignment: .leading)
                .lineLimit(1)

            Text(show.tourName ?? "Show")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(colors.textPrimary)
                .frame(minWidth: 70, maxWidth: 150, alignment: .leading)
                .lineLimit(1)
                
            ForEach(show.tags.sorted(by: { $0.priority > $1.priority }).prefix(2), id: \.name) { tag in
                TagBadge(tag) {
                    appModel.searchQuery = tag.name
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Group {
                    if let link = EntityLink.venue(show, text: show.venue, id: AXIdentifiers.searchLinkVenue, appModel: appModel) {
                        link
                    } else {
                        Text(show.venue ?? "Live Venue")
                    }
                }
                    .font(.system(size: 14))
                    .foregroundStyle(colors.textSecondary)
                    .lineLimit(1)

                Text(show.location ?? "")
                    .font(.system(size: 12))
                    .foregroundStyle(colors.textMuted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if show.rating > 0 {
                    Text(String(format: "★ %.1f", show.rating))
                        .font(.system(size: 13))
                        .foregroundStyle(colors.ratingAmber)
                }

                if show.likesCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(red: 0xF0 / 255.0, green: 0x6B / 255.0, blue: 0xB0 / 255.0))
                        Text("\(show.likesCount)")
                            .font(.system(size: 11))
                            .foregroundStyle(colors.textMuted)
                    }
                }
            }
            .frame(minWidth: 50, maxWidth: 90, alignment: .trailing)
            .lineLimit(1)

            Button {
                Task {
                    do {
                        let detail = try await sourceFor(show.artist.backend).show(artist: show.artist, date: show.date, recordingId: nil)
                        player.play(detail: detail, startIndex: 0)
                        appModel.showNowPlaying = true
                    } catch {}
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
            .frame(minWidth: 0, maxWidth: 34, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            appModel.path.append(.show(show))
        }
        .padding(.vertical, 10)
        .border(width: 1, edges: [.bottom], color: colors.divider)
    }

    private func searchArtistRow(artist: ArtistRef) -> some View {
        HStack(spacing: 10) {
            Text(artist.name)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(colors.textPrimary)
                .frame(minWidth: 50, maxWidth: 110, alignment: .leading)
                .lineLimit(1)

            Spacer()
                .frame(minWidth: 0, maxWidth: 100)

            Spacer()
                .frame(minWidth: 0, maxWidth: 150)

            Spacer()
                .frame(maxWidth: .infinity)

            Group {
                if artist.showCount > 0 {
                    Text("\(artist.showCount) \(plural(artist.showCount, "show"))")
                        .font(.system(size: 13))
                        .foregroundStyle(colors.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 50, maxWidth: 90, alignment: .trailing)

            Image(systemName: "chevron.right")
                .font(.system(size: 12))
                .foregroundStyle(colors.textMuted)
                .frame(minWidth: 0, maxWidth: 34, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            appModel.path.append(.artist(artist))
        }
        .padding(.vertical, 10)
        .border(width: 1, edges: [.bottom], color: colors.divider)
    }

    private func playlistSubtitle(_ p: PublicPlaylistSummary) -> String {
        var parts = ["\(p.tracksCount) \(plural(p.tracksCount, "track"))", formatCompactDuration(ms: p.durationMs)]
        if let author = p.author, !author.isEmpty { parts.append("by \(author)") }
        return parts.joined(separator: " · ")
    }

    private func searchPlaylistRow(playlist: PublicPlaylistSummary) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(colors.textPrimary)
                    .lineLimit(1)
                Text(playlistSubtitle(playlist))
                    .font(.system(size: 13))
                    .foregroundStyle(colors.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                Task {
                    do {
                        let full = try await PhishInAPI.publicPlaylist(playlist.slug)
                        guard !full.playableEntries.isEmpty else { return }
                        player.play(detail: full.toShowDetail(), startIndex: 0)
                        appModel.showNowPlaying = true
                    } catch {}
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
            .frame(minWidth: 0, maxWidth: 34, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            appModel.path.append(.publicPlaylist(playlist))
        }
        .padding(.vertical, 10)
        .border(width: 1, edges: [.bottom], color: colors.divider)
    }

    private func searchSliceRow(slice: SliceHit) -> some View {
        HStack(spacing: 10) {
            EntityLink.artist(slice.artist, text: ArtistAbbreviations.label(for: slice.artist.name),
                              id: AXIdentifiers.searchLinkArtist, appModel: appModel)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(colors.textPrimary)
                .frame(minWidth: 50, maxWidth: 110, alignment: .leading)
                .lineLimit(1)

            Spacer()
                .frame(minWidth: 0, maxWidth: 100)

            Text(slice.period.label)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(colors.textPrimary)
                .frame(minWidth: 70, maxWidth: 150, alignment: .leading)
                .lineLimit(1)

            Spacer()
                .frame(maxWidth: .infinity)

            Group {
                if slice.period.showCount > 0 {
                    Text("\(slice.period.showCount) \(plural(slice.period.showCount, "show"))")
                        .font(.system(size: 13))
                        .foregroundStyle(colors.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 50, maxWidth: 90, alignment: .trailing)

            Image(systemName: "chevron.right")
                .font(.system(size: 12))
                .foregroundStyle(colors.textMuted)
                .frame(minWidth: 0, maxWidth: 34, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            appModel.path.append(.period(artist: slice.artist, period: slice.period))
        }
        .padding(.vertical, 10)
        .border(width: 1, edges: [.bottom], color: colors.divider)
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

