import CouchTourKit
import SwiftUI

/// Shows and tracks carrying a phish.in tag (#988). Reached via `Route.tag`.
struct TagView: View {
    let tag: TagRef
    var loadShows: ((String, Int) async throws -> TagShowsPage)? = nil
    var loadTracks: ((String, Int) async throws -> TagTracksPage)? = nil

    private enum SectionTab: String, CaseIterable, Identifiable {
        case shows = "Shows"
        case tracks = "Tracks"
        var id: String { rawValue }
    }

    @State private var selectedTab: SectionTab = .shows
    @State private var shows: [ShowSummary] = []
    @State private var showsPage = 1
    @State private var showsHasMore = false
    @State private var isLoadingMoreShows = false

    @State private var tracks: [PlayableTrack] = []
    @State private var tracksPage = 1
    @State private var tracksHasMore = false
    @State private var isLoadingMoreTracks = false

    @State private var loadState: LoadState = .loading

    private var availableTabs: [SectionTab] {
        var tabs: [SectionTab] = []
        if !shows.isEmpty { tabs.append(.shows) }
        if !tracks.isEmpty { tabs.append(.tracks) }
        return tabs
    }

    var body: some View {
        Group {
            switch loadState {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ErrorView(message: message) { await loadInitial() }
            case .loaded:
                if availableTabs.isEmpty {
                    ContentUnavailableView(
                        "No shows or tracks",
                        systemImage: "tag.slash",
                        description: Text("Nothing on phish.in is tagged \"\(tag.name)\".")
                    )
                } else {
                    VStack(spacing: 0) {
                        if availableTabs.count > 1 {
                            Picker("Section", selection: $selectedTab) {
                                ForEach(availableTabs) { tab in
                                    Text(tab.rawValue).tag(tab)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .padding(.horizontal)
                            .padding(.vertical, 8)
                        }
                        sectionList
                    }
                }
            }
        }
        .overlay(alignment: .topLeading) {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier(AXIdentifiers.tagScreen)
        }
        .navigationTitle(tag.name)
        .task(id: tag.slug) { await loadInitial() }
    }

    @ViewBuilder
    private var sectionList: some View {
        if selectedTab == .shows && !shows.isEmpty {
            List {
                ForEach(Array(shows.enumerated()), id: \.element) { index, show in
                    NavigationLink(value: Route.show(show)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(show.date)
                                .font(.headline)
                                .accessibilityIdentifier("\(AXIdentifiers.tagRowShow).\(show.date)")
                            let venuePart = show.where_.isEmpty ? show.artist.name : "\(show.where_) · \(show.artist.name)"
                            Text(venuePart)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .onAppear {
                        if showsHasMore && !isLoadingMoreShows && index >= shows.count - 5 {
                            Task { await loadMoreShows() }
                        }
                    }
                }
                if isLoadingMoreShows {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
        } else {
            List {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    if let showDate = track.showDate, !showDate.isEmpty {
                        let destination = ShowSummary(artist: PHISH, date: showDate, venue: track.venueName)
                        NavigationLink(value: Route.show(destination)) {
                            trackRowContent(track: track)
                        }
                    } else {
                        trackRowContent(track: track)
                    }
                }
                if isLoadingMoreTracks {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
        }
    }

    private func trackRowContent(track: PlayableTrack) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(track.title)
                .font(.headline)
                .accessibilityIdentifier("\(AXIdentifiers.tagRowTrack).\(track.id)")
            let subtitle = [track.showDate, track.venueName]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            if tracksHasMore && !isLoadingMoreTracks,
               let index = tracks.firstIndex(where: { $0.id == track.id }),
               index >= tracks.count - 5 {
                Task { await loadMoreTracks() }
            }
        }
    }

    private func fetchShows(page: Int) async throws -> TagShowsPage {
        if let loadShows {
            return try await loadShows(tag.slug, page)
        }
        return try await TagShows.loadShows(slug: tag.slug, page: page)
    }

    private func fetchTracks(page: Int) async throws -> TagTracksPage {
        if let loadTracks {
            return try await loadTracks(tag.slug, page)
        }
        return try await TagShows.loadTracks(slug: tag.slug, page: page)
    }

    private func loadInitial() async {
        loadState = .loading
        shows = []
        tracks = []
        showsPage = 1
        tracksPage = 1
        showsHasMore = false
        tracksHasMore = false
        do {
            async let showsResult = fetchShows(page: 1)
            async let tracksResult = fetchTracks(page: 1)
            let (s, t) = try await (showsResult, tracksResult)
            shows = s.shows
            showsHasMore = s.hasMore
            tracks = t.tracks
            tracksHasMore = t.hasMore
            selectedTab = shows.isEmpty && !tracks.isEmpty ? .tracks : .shows
            loadState = .loaded
        } catch {
            loadState = .failed("Couldn't load \(tag.name): \(error.localizedDescription)")
        }
    }

    private func loadMoreShows() async {
        guard showsHasMore, !isLoadingMoreShows else { return }
        isLoadingMoreShows = true
        defer { isLoadingMoreShows = false }
        let nextPage = showsPage + 1
        do {
            let page = try await fetchShows(page: nextPage)
            let existing = Set(shows.map(\.date))
            shows += page.shows.filter { !existing.contains($0.date) }
            showsPage = nextPage
            showsHasMore = page.hasMore
        } catch {
            showsHasMore = false
        }
    }

    private func loadMoreTracks() async {
        guard tracksHasMore, !isLoadingMoreTracks else { return }
        isLoadingMoreTracks = true
        defer { isLoadingMoreTracks = false }
        let nextPage = tracksPage + 1
        do {
            let page = try await fetchTracks(page: nextPage)
            let existing = Set(tracks.map(\.id))
            tracks += page.tracks.filter { !existing.contains($0.id) }
            tracksPage = nextPage
            tracksHasMore = page.hasMore
        } catch {
            tracksHasMore = false
        }
    }
}
