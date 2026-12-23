import CouchTourKit
import SwiftUI

/// Deterministic in-app surface for XCUITest coverage of macOS UI flows that are otherwise
/// network/database-backed in normal runs.
struct UITestHarnessView: View {
    @State private var sortOption: ShowSortOption = .dateDesc
    @State private var selectedTag: String = "All"
    @State private var contextAction = "None"

    /// Isolated defaults so the seeded like never touches the real library.
    @StateObject private var harnessLikes: LikedTracks = {
        let defaults = UserDefaults(suiteName: "dev.mike.couchtour.uitest-harness")!
        defaults.removePersistentDomain(forName: "dev.mike.couchtour.uitest-harness")
        let likes = LikedTracks(defaults: defaults)
        likes.toggle(LikedTrackRecord(
            trackId: "uih-liked-1", backend: "relisten", showDate: "1977-05-08",
            artistSlug: "grateful-dead", recordingId: "gd77-05-08", title: "Harness Liked Track",
            durationMs: 300_000, likedAt: 1))
        return likes
    }()

    private let sampleArtist = ArtistRef(backend: .relisten, id: "grateful-dead", name: "Grateful Dead")
    private let sampleShows: [ShowSummary] = [
        ShowSummary(
            artist: ArtistRef(backend: .relisten, id: "grateful-dead", name: "Grateful Dead"),
            date: "1998-12-31",
            venue: "Madison Square Garden",
            location: "New York, NY",
            rating: 4.9,
            tags: [Tag(name: "jam", priority: 10), Tag(name: "sbd", priority: 7)]
        ),
        ShowSummary(
            artist: ArtistRef(backend: .relisten, id: "grateful-dead", name: "Grateful Dead"),
            date: "1997-11-22",
            venue: "Hampton Coliseum",
            location: "Hampton, VA",
            rating: 4.2,
            tags: [Tag(name: "aud", priority: 6)]
        ),
    ]

    private var availableTags: [String] {
        let names = Set(sampleShows.flatMap(\.tags).map(\.name)).sorted()
        return ["All"] + names
    }

    private var filteredShows: [ShowSummary] {
        let base = selectedTag == "All"
            ? sampleShows
            : sampleShows.filter { show in show.tags.contains(where: { $0.name == selectedTag }) }
        return sortShows(base, by: sortOption)
    }

    var body: some View {
        // Its own screen: stacked under the show list it squeezed that list to zero height.
        if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_SCREEN"] == "library" {
            // A liked track whose resolution returns no tracks (#545).
            LocalPlaylistsView(resolveTracks: { _ in [] })
                .environmentObject(harnessLikes)
                .accessibilityIdentifier("uih.library")
        } else if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_SCREEN"] == "resume_transient_error" {
            ResumeTransientErrorHarnessView()
        } else if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_SCREEN"] == "resume_start_index" {
            ResumeStartIndexHarnessView()
        } else if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_SCREEN"] == "idle_sync" {
            IdleSyncHarnessView()
        } else if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_SCREEN"] == "m3u_resume" {
            M3uResumeHarnessView()
        } else if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_SCREEN"] == "external_rail" {
            ExternalRailHarnessView()
        } else if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_SCREEN"] == "show_tag" {
            ShowTagHarnessView(unresolvedCatalog: false)
        } else if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_SCREEN"] == "show_tag_async" {
            ShowTagHarnessView(unresolvedCatalog: true)
        } else if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_SCREEN"] == "show_detail_layout" {
            ShowDetailLayoutHarnessView()
        } else if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_SCREEN"] == "nowplaying_links" {
            NowPlayingLinksHarnessView()
        } else {
            showsHarness
        }
    }

    private var showsHarness: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("UI Test Harness")
                    .font(.title2.weight(.semibold))
                    .accessibilityIdentifier("uih.title")

                HStack(spacing: 16) {
                    Picker("Sort", selection: $sortOption) {
                        ForEach(ShowSortOption.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("uih.sort")

                    Picker("Tag", selection: $selectedTag) {
                        ForEach(availableTags, id: \.self) { tag in
                            Text(tag).tag(tag)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("uih.tag")
                }

                List(filteredShows, id: \.self) { show in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(show.date)
                            .font(.headline)
                        Text(show.where_)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            ForEach(show.tags, id: \.name) { tag in
                                TagBadge(tag)
                            }
                        }
                    }
                    .contextMenu {
                        Button("Open Show") { contextAction = "open" }
                        Button("Mark Completed") { contextAction = "completed" }
                        Button("Remove from List", role: .destructive) { contextAction = "removed" }
                    }
                    .accessibilityIdentifier("uih.show.\(show.date)")
                }
                .accessibilityIdentifier("uih.showList")

                Text("Context action: \(contextAction)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("uih.contextAction")

                Divider()

                Text("Artwork/date badge")
                    .font(.headline)

                HStack(spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Large artwork")
                            .font(.caption)
                        ArtworkView(
                            url: nil,
                            artist: sampleArtist.name,
                            date: "1980-01-02",
                            size: 120
                        )
                        .accessibilityIdentifier("uih.artwork.large")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Small artwork")
                            .font(.caption)
                        ArtworkView(
                            url: nil,
                            artist: sampleArtist.name,
                            date: "1980-01-02",
                            size: 36
                        )
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Small artwork")
                        .accessibilityIdentifier("uih.artwork.small")
                    }
                }
            }
            .padding(20)
        }
    }
}

private struct ExternalRailHarnessView: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var appModel: AppModel
    @StateObject private var player = Player(progressStore: nil, syncSession: nil)
    @StateObject private var store = ExternalSourcesStore(defaults: UserDefaults(suiteName: "dev.mike.couchtour.uitest-external")!)
    @State private var audioReady = false

    private var ref: ExternalSourceRef {
        ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_SOURCE"] == "archive"
            ? .archive("ui-test-item") : .m3u("https://example.com/ui-test.m3u")
    }

    private func loadFixtureSource(_ ref: ExternalSourceRef) async throws -> (title: String, tracks: [PlayableTrack], skipped: Int) {
        switch ref {
        case .archive(let id):
            let data = Data(#"""
            {
              "metadata": {"title": "Archive fixture"},
              "files": [
                {"name": "s1t01.mp3", "title": "External fixture track", "artist": "Artist One"},
                {"name": "s1t02.mp3", "title": "Second set-one track", "artist": "Artist Two"},
                {"name": "s2t01.mp3", "title": "Set two opener", "artist": "Artist Three"},
                {"name": "s2t02.mp3", "title": "Set two closer", "artist": "Artist Four"}
              ]
            }
            """#.utf8)
            let queue = try parseArchiveMetadata(identifier: id, data: data)
            // archive.org files must be .mp3 to parse; play the cached fixture instead.
            let tracks = queue.tracks.map {
                PlayableTrack(id: $0.id, title: $0.title, setName: $0.setName,
                              position: $0.position, durationMs: $0.durationMs,
                              url: UITestAudioFixture.externalURL, artist: $0.artist)
            }
            return (queue.title, tracks, 0)
        case .m3u:
            let result = parseM3u("""
            #EXTM3U
            #EXTINF:120,External fixture track
            \(UITestAudioFixture.externalURL)
            #EXTINF:120,Second M3U track
            \(UITestAudioFixture.externalURL)
            """)
            return ("M3U fixture", result.entries, result.rejectedCount)
        case .youtube:
            throw ExternalSourceLoadError.noPlayableEntries
        }
    }

    var body: some View {
        HStack {
            NavigationStack(path: $appModel.path) {
                VStack {
                    // Lets UI tests confirm the theme launch argument took effect (#957).
                    Text(colorScheme == .dark ? "dark" : "light")
                        .accessibilityIdentifier("uih.color_scheme")
                    // Shown once the fixture audio is cached, so a click always plays a loadable file.
                    if audioReady {
                        Button("Play phish.in fixture") {
                            let artist = ArtistRef(backend: .phishin, id: "phish", name: "Phish")
                            let track = PlayableTrack(id: "123", title: "Native fixture track", durationMs: 120_000,
                                                      url: UITestAudioFixture.nativeURL)
                            player.play(detail: ShowDetail(summary: ShowSummary(artist: artist, date: "1998-12-31"),
                                                           tracks: [track]))
                        }
                        Button("Play long-title fixture") {
                            let artist = ArtistRef(backend: .phishin, id: "phish", name: "Phish")
                            let track = PlayableTrack(
                                id: "456",
                                title: "s2t02 Brick Fields - Sweet Little Sixteen (Live at The Capitol Theatre, 1971)",
                                durationMs: 120_000,
                                url: UITestAudioFixture.nativeURL
                            )
                            player.play(detail: ShowDetail(summary: ShowSummary(artist: artist, date: "1998-12-31"),
                                                           tracks: [track]))
                        }
                    }
                    ExternalSourceView(ref: ref, initialTitle: "External fixture", loadSource: loadFixtureSource)
                }
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .externalSource(let r, let title):
                        ExternalSourceView(ref: r, initialTitle: title, loadSource: loadFixtureSource)
                    case .show(let show):
                        ShowDetailView(show: show)
                    default:
                        EmptyView()
                    }
                }
            }
            PlayerRailView()
        }
        .sheet(isPresented: $appModel.showNowPlaying) {
            ExpandedNowPlayingView()
        }
        .environmentObject(player)
        .environmentObject(store)
        .task {
            player.audioCache = await UITestAudioFixture.makeCache()
            audioReady = true
        }
    }
}

/// Serves the external-rail fixture streams from a silent local WAV via the player's audio
/// cache. A remote fixture URL fails to load at once; AVQueuePlayer then drops the item, the
/// queue ends and the rail loses its current track (and heart) before a test can look (#938).
private enum UITestAudioFixture {
    static let nativeURL = "https://example.com/native.wav"
    static let externalURL = "https://example.com/fixture.wav"

    static func makeCache(for urls: [String] = [nativeURL, externalURL]) async -> AudioCache {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("couchtour-uitest-audio-\(UUID().uuidString)", isDirectory: true)
        let cache = AudioCache(directory: root.appendingPathComponent("cache", isDirectory: true))
        let targets = urls.enumerated().map { index, url in
            AudioCacheTarget(url: URL(string: url)!, queueKey: "uitest", trackIndex: index)
        }
        await cache.prefetch(targets, downloader: SilentWavDownloader(directory: root))
        return cache
    }

    private struct SilentWavDownloader: AudioDownloader {
        let directory: URL

        func download(_ url: URL) async throws -> URL {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("\(UUID().uuidString).wav")
            try silentWav(seconds: 180).write(to: file)
            return file
        }
    }

    /// 16-bit mono PCM silence, long enough to outlast any test that plays it.
    static func silentWav(seconds: Int, sampleRate: Int = 8000) -> Data {
        let dataSize = seconds * sampleRate * 2
        var wav = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { wav.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataSize); wav.append(contentsOf: Array("WAVE".utf8))
        wav.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(sampleRate); u32(sampleRate * 2); u16(2); u16(16)
        wav.append(contentsOf: Array("data".utf8)); u32(dataSize)
        wav.append(Data(count: dataSize))
        return wav
    }
}

private struct ResumeTransientErrorHarnessView: View {
    @State private var errorResult: String = "pending"
    @State private var invalidIdResult: String = "pending"
    @State private var missingTrackResult: String = "pending"
    @State private var unplayableTrackResult: String = "pending"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Resume Transient Error Harness")
                .font(.title2.weight(.semibold))

            Text(errorResult)
                .accessibilityIdentifier("uih.resume_status")

            Text(invalidIdResult)
                .accessibilityIdentifier("uih.invalid_id_status")

            Text(missingTrackResult)
                .accessibilityIdentifier("uih.missing_track_status")

            Text(unplayableTrackResult)
                .accessibilityIdentifier("uih.unplayable_track_status")
        }
        .padding(20)
        .task {
            await runChecks()
        }
    }

    private func runChecks() async {
        // 1. Transient error: injected URLError must propagate unchanged.
        let progress = PlaybackProgress(
            queueKey: phishinLikedTrackQueueKey(12345),
            title: "Ghost",
            subtitle: "1997-11-17",
            artUrl: nil,
            trackIndex: 0,
            positionMs: 0,
            trackTitle: "Ghost",
            updatedAt: 1000,
            finished: false,
            dismissed: false,
            artist: "Phish"
        )
        do {
            _ = try await resolveShowDetail(
                for: progress,
                localPlaylistStore: nil,
                likedTracks: nil,
                fetchPhishInLikedTracks: {
                    throw URLError(.notConnectedToInternet)
                }
            )
            errorResult = "unexpected_success"
        } catch let urlError as URLError {
            errorResult = "URLError:\(urlError.code.rawValue)"
        } catch ResumeError.unresumable {
            errorResult = "ResumeError.unresumable"
        } catch {
            errorResult = "other:\(error)"
        }

        // 2. Invalid liked-track ID (non-numeric ID)
        let invalidIdProgress = PlaybackProgress(
            queueKey: "liked:phishin-notanumber",
            title: "Ghost",
            subtitle: "1997-11-17",
            artUrl: nil,
            trackIndex: 0,
            positionMs: 0,
            trackTitle: "Ghost",
            updatedAt: 1000,
            finished: false,
            dismissed: false,
            artist: "Phish"
        )
        do {
            _ = try await resolveShowDetail(
                for: invalidIdProgress,
                localPlaylistStore: nil,
                likedTracks: nil,
                fetchPhishInLikedTracks: { [] }
            )
            invalidIdResult = "unexpected_success"
        } catch ResumeError.unresumable {
            invalidIdResult = "ResumeError.unresumable"
        } catch {
            invalidIdResult = "other:\(error)"
        }

        // 3. Missing track (ID not present in fetched tracks)
        do {
            _ = try await resolveShowDetail(
                for: progress,
                localPlaylistStore: nil,
                likedTracks: nil,
                fetchPhishInLikedTracks: { [] }
            )
            missingTrackResult = "unexpected_success"
        } catch ResumeError.unresumable {
            missingTrackResult = "ResumeError.unresumable"
        } catch {
            missingTrackResult = "other:\(error)"
        }

        // 4. Unplayable track (track present but playable == false)
        let unplayableTrack = Track(
            id: 12345,
            title: "Ghost"
        )
        do {
            _ = try await resolveShowDetail(
                for: progress,
                localPlaylistStore: nil,
                likedTracks: nil,
                fetchPhishInLikedTracks: { [unplayableTrack] }
            )
            unplayableTrackResult = "unexpected_success"
        } catch ResumeError.unresumable {
            unplayableTrackResult = "ResumeError.unresumable"
        } catch {
            unplayableTrackResult = "other:\(error)"
        }
    }
}


/// An `m3u:` progress row from another device (#1086): one whose record arrived only through
/// sync must resume, and one with no record anywhere must say to open the playlist here.
private struct M3uResumeHarnessView: View {
    @StateObject private var store: ExternalSourcesStore = {
        let suite = "dev.mike.couchtour.uitest-m3u-resume"
        UserDefaults(suiteName: suite)!.removePersistentDomain(forName: suite)
        return ExternalSourcesStore(defaults: UserDefaults(suiteName: suite)!)
    }()
    @State private var syncedResult = "pending"
    @State private var missingResult = "pending"
    @State private var missingOpenResult = "pending"

    private let syncedURL = "https://example.com/synced/lilsaintjerry.m3u"
    private let missingURL = "https://example.com/never-opened.m3u"

    private func row(_ url: String, title: String) -> PlaybackProgress {
        PlaybackProgress(
            queueKey: m3uQueueKey(playlistURL: url), title: title, subtitle: "", artUrl: nil,
            trackIndex: 1, positionMs: 5_000, trackTitle: "Track 2",
            updatedAt: 1000, finished: false, dismissed: false, artist: title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("M3U Resume Harness").font(.title2.weight(.semibold))
            Text(syncedResult).accessibilityIdentifier("uih.m3u_synced_resume")
            Text(missingResult).accessibilityIdentifier("uih.m3u_missing_resume")
            Text(missingOpenResult).accessibilityIdentifier("uih.m3u_missing_open")
            ForEach([row(syncedURL, title: "Synced list"), row(missingURL, title: "Missing list")], id: \.queueKey) { r in
                ProgressRow(
                    row: r, isResolvingNavigation: false,
                    missingRecordNotice: store.isMissingM3uRecord(queueKey: r.queueKey) ? m3uMissingRecordMessage : nil,
                    onOpen: {}, onPlay: {}, onLink: { _ in })
            }
        }
        .padding(20)
        .task { await run() }
    }

    private func run() async {
        // Only ever pulled from sync: this device never opened the playlist.
        store.applyFromSync([ExternalSourceRecord(
            queueKey: m3uQueueKey(playlistURL: syncedURL), kind: "m3u", value: syncedURL,
            title: "lilsaintjerry", saved: false, addedAt: 10, updatedAt: 20)])
        let fixture: (ExternalSourceRef) async throws -> (title: String, tracks: [PlayableTrack], skipped: Int) = { ref in
            guard case .m3u(let url) = ref, url == syncedURL else { throw URLError(.badURL) }
            let parsed = parseM3u("#EXTM3U\n#EXTINF:60,Track 1\nhttps://example.com/1.mp3\n#EXTINF:60,Track 2\nhttps://example.com/2.mp3")
            return ("lilsaintjerry", parsed.entries, 0)
        }
        do {
            let synced = row(syncedURL, title: "Synced list")
            let detail = try await resolveShowDetail(
                for: synced, localPlaylistStore: nil, externalSources: store, loadSource: fixture)
            syncedResult = "resolved:\(detail.queueKey == synced.queueKey):\(detail.tracks.count)"
        } catch {
            syncedResult = "error:\(error)"
        }
        do {
            _ = try await resolveShowDetail(
                for: row(missingURL, title: "Missing list"), localPlaylistStore: nil, externalSources: store,
                loadSource: fixture)
            missingResult = "unexpected_success"
        } catch {
            missingResult = error.localizedDescription
        }
        do {
            _ = try await resolveNavigationTarget(
                for: row(missingURL, title: "Missing list"), localPlaylistStore: nil, externalSources: store)
            missingOpenResult = "unexpected_success"
        } catch {
            missingOpenResult = error.localizedDescription
        }
    }
}

/// Exercises `resumeStartIndex` against an edited (re-fetched) queue (#886).
private struct ResumeStartIndexHarnessView: View {
    @State private var insertResult = "pending"
    @State private var removedResult = "pending"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Resume Start Index Harness").font(.title2.weight(.semibold))
            Text(insertResult).accessibilityIdentifier("uih.start_index_insert")
            Text(removedResult).accessibilityIdentifier("uih.start_index_removed")
        }
        .padding(20)
        .task { run() }
    }

    private func progress(index: Int, title: String) -> PlaybackProgress {
        PlaybackProgress(
            queueKey: "m3u:harness", title: "List", subtitle: "", artUrl: nil,
            trackIndex: index, positionMs: 1000, trackTitle: title,
            updatedAt: 1000, finished: false, dismissed: false, artist: "Phish"
        )
    }

    private func run() {
        // Was [A, B, C] playing B (index 1); an edit inserted X at the front: B is now index 2.
        let inserted = ["X", "A", "B", "C"]
        insertResult = "\(resumeStartIndex(for: progress(index: 1, title: "B"), titles: inserted))"
        // B was removed and the list shrank: fall back to the clamped stored index.
        let removed = ["A", "C"]
        removedResult = "\(resumeStartIndex(for: progress(index: 5, title: "B"), titles: removed))"
    }
}

/// Exercises `Player.applyRemoteProgressIfIdle` (#912): an idle player holding an earlier sync
/// point must move to the newer synced track, and the real resolver must get the stores a
/// local playlist (or liked track / M3U) row needs.
private struct IdleSyncHarnessView: View {
    @StateObject private var player = Player(progressStore: nil, syncSession: nil)
    @State private var loadedResult = "pending"
    @State private var forwardedResult = "pending"
    @State private var missingStoreResult = "pending"

    private let artist = ArtistRef(backend: .phishin, id: "phish", name: "Phish")
    private let queueKey = "show:1998-12-31"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Idle Sync Harness").font(.title2.weight(.semibold))
            Text(loadedResult).accessibilityIdentifier("uih.idle_sync_loaded")
            Text(forwardedResult).accessibilityIdentifier("uih.idle_sync_forwarded")
            Text(missingStoreResult).accessibilityIdentifier("uih.idle_sync_missing_store")
        }
        .padding(20)
        .task { await run() }
    }

    private func progress(queueKey: String, index: Int, title: String) -> PlaybackProgress {
        PlaybackProgress(
            queueKey: queueKey, title: "1998-12-31", subtitle: "", artUrl: nil,
            trackIndex: index, positionMs: 60_000, trackTitle: title,
            updatedAt: 2000, finished: false, dismissed: false, artist: "Phish"
        )
    }

    private func run() async {
        let tracks = ["Burlap Sack and Pumps", "Tweezer", "It Makes No Difference"].enumerated().map { i, title in
            PlayableTrack(id: "idle-\(i)", title: title, durationMs: 300_000, url: "https://example.com/idle-\(i).wav")
        }
        let detail = ShowDetail(summary: ShowSummary(artist: artist, date: "1998-12-31"), tracks: tracks, queueKey: queueKey)
        player.remoteDetailResolver = { _ in detail }
        // Loading the fake URLs races the check below: once one fails, the queue ends (#938).
        player.audioCache = await UITestAudioFixture.makeCache(for: tracks.map(\.url))
        // The earlier sync point: paused on the first track.
        player.play(detail: detail, startIndex: 0, resumePositionMs: 1000, autoplay: false)
        player.applyRemoteProgressIfIdle(progress(queueKey: queueKey, index: 2, title: "It Makes No Difference"))
        for _ in 0..<50 where player.currentIndex != 2 {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let title = player.currentIndex.flatMap { player.tracks.indices.contains($0) ? player.tracks[$0].title : nil } ?? "none"
        loadedResult = "\(player.queueKey ?? "nil"):\(player.currentIndex.map(String.init) ?? "nil"):\(title):playing=\(player.isPlaying)"

        // The real resolver, with and without the stores. An empty local playlist resolves
        // offline, so success proves the store reached `resolveShowDetail`.
        let dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("uih-idle-sync-\(UUID().uuidString).sqlite")
        do {
            let progressStore = try ProgressStore(url: dbURL)
            let playlistStore = try LocalPlaylistStore(sharing: progressStore)
            let playlist = try playlistStore.createPlaylist(name: "Harness mix", now: 1)
            let row = progress(queueKey: localPlaylistQueueKey(playlist.id), index: 0, title: "")
            let wired = Player(progressStore: nil, syncSession: nil, localPlaylistStore: playlistStore)
            let resolved = try await wired.resolveRemoteDetail(for: row)
            forwardedResult = resolved.queueKey == row.queueKey ? "forwarded" : "wrong:\(resolved.queueKey ?? "nil")"

            let bare = Player(progressStore: nil, syncSession: nil)
            do {
                _ = try await bare.resolveRemoteDetail(for: row)
                missingStoreResult = "unexpected_success"
            } catch ResumeError.unresumable {
                missingStoreResult = "ResumeError.unresumable"
            }
        } catch {
            forwardedResult = "error:\(error)"
        }
    }
}

/// Deterministic phish.in show with resolvable tags and stubbed TagView loaders (#988).
private struct ShowTagHarnessView: View {
    let unresolvedCatalog: Bool
    @State private var path: [Route] = []

    private let fixtureShow = ShowSummary(
        artist: PHISH,
        date: "1997-11-17",
        venue: "McNichols Sports Arena",
        location: "Denver, CO",
        rating: 4.9,
        tags: [Tag(name: "Lore", priority: 22)]
    )

    private var fixtureDetail: ShowDetail {
        let track = PlayableTrack(
            id: "uih-tag-track-1",
            title: "Tweezer",
            setName: "Set 1",
            position: 1,
            durationMs: 900_000,
            url: "https://example.com/tweezer.mp3",
            showDate: "1997-11-17",
            venueName: "McNichols Sports Arena",
            tags: [Tag(name: "Jamcharts", priority: 4)]
        )
        return ShowDetail(summary: fixtureShow, tracks: [track])
    }

    private let catalog = [
        TagInfo(slug: "lore", name: "Lore", description: "Notable show lore", priority: 22, showsCount: 1, tracksCount: 0, group: "Lore"),
        TagInfo(slug: "jamcharts", name: "Jamcharts", description: "Notable jams", priority: 4, showsCount: 0, tracksCount: 1, group: "Performance"),
    ]

    var body: some View {
        NavigationStack(path: $path) {
            ShowDetailView(
                show: fixtureShow,
                initialDetail: fixtureDetail,
                tagCatalogOverride: unresolvedCatalog ? [] : catalog,
                resolveTagSlugAsync: unresolvedCatalog ? { name in
                    resolveTagSlug(name: name, in: catalog)
                } : nil,
                onOpenTag: { path.append(.tag($0)) }
            )
            .navigationDestination(for: Route.self) { route in
                if case .tag(let tag) = route {
                    TagView(
                        tag: tag,
                        loadShows: { _, _ in
                            TagShowsPage(shows: [fixtureShow], hasMore: false)
                        },
                        loadTracks: { _, _ in
                            TagTracksPage(tracks: [], hasMore: false)
                        }
                    )
                }
            }
        }
    }
}

/// Deterministic multi-set show for narrow vs wide layout XCUITests (#990).
private struct ShowDetailLayoutHarnessView: View {
    @State private var isNarrow = true

    private let fixtureShow = ShowSummary(
        artist: PHISH,
        date: "1995-12-31",
        venue: "Madison Square Garden",
        location: "New York, NY",
        rating: 4.9,
        tags: [Tag(name: "Lore", priority: 22)]
    )

    private var fixtureDetail: ShowDetail {
        let tracks = [
            PlayableTrack(
                id: "uih-layout-1",
                title: "You Enjoy Myself",
                setName: "Set 1",
                position: 1,
                durationMs: 1_200_000,
                url: "https://example.com/yem.mp3",
                showDate: "1995-12-31",
                venueName: "Madison Square Garden",
                tags: [Tag(name: "Jamcharts", priority: 4)]
            ),
            PlayableTrack(
                id: "uih-layout-2",
                title: "Fluffhead -> Who Do? We Do! -> Clod -> Bundle of Joy",
                setName: "Set 1",
                position: 2,
                durationMs: 930_000,
                url: "https://example.com/fluffhead.mp3",
                showDate: "1995-12-31",
                venueName: "Madison Square Garden",
                tags: []
            ),
            PlayableTrack(
                id: "uih-layout-3",
                title: "Tweezer",
                setName: "Set 2",
                position: 3,
                durationMs: 1_040_000,
                url: "https://example.com/tweezer.mp3",
                showDate: "1995-12-31",
                venueName: "Madison Square Garden",
                tags: [Tag(name: "Jam", priority: 10)]
            ),
            PlayableTrack(
                id: "uih-layout-4",
                title: "Mike's Song -> I Am Hydrogen -> Weekapaug Groove",
                setName: "Set 2",
                position: 4,
                durationMs: 1_110_000,
                url: "https://example.com/mikes.mp3",
                showDate: "1995-12-31",
                venueName: "Madison Square Garden",
                tags: []
            ),
            PlayableTrack(
                id: "uih-layout-5",
                title: "Slave to the Traffic Light",
                setName: "Encore",
                position: 5,
                durationMs: 790_000,
                url: "https://example.com/slave.mp3",
                showDate: "1995-12-31",
                venueName: "Madison Square Garden",
                tags: [Tag(name: "Jam", priority: 8)]
            ),
        ]
        return ShowDetail(summary: fixtureShow, tracks: tracks)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(isNarrow ? "Switch to Wide" : "Switch to Narrow") {
                    isNarrow.toggle()
                }
                .accessibilityIdentifier("uih.show_detail_layout.toggle_width")
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            ShowDetailView(
                show: fixtureShow,
                initialDetail: fixtureDetail,
                tagCatalogOverride: []
            )
            .frame(width: isNarrow ? 550 : 1000, height: 760)
        }
        .frame(width: 1020, height: 820, alignment: .topLeading)
    }
}

/// Deterministic expanded Now Playing sheet with artist, date, and venue links (#1198).
private struct NowPlayingLinksHarnessView: View {
    @EnvironmentObject private var appModel: AppModel
    @StateObject private var player = Player(progressStore: nil, syncSession: nil)

    private let fixtureShow = ShowSummary(
        artist: ArtistRef(backend: .relisten, id: "grateful-dead", name: "Grateful Dead"),
        date: "1977-05-08",
        venue: "Barton Hall, Cornell University",
        location: "Ithaca, NY",
        rating: 4.9
    )

    private var fixtureDetail: ShowDetail {
        let track = PlayableTrack(
            id: "uih-np-1",
            title: "Scarlet Begonias",
            setName: "Set 2",
            position: 1,
            durationMs: 600_000,
            url: UITestAudioFixture.nativeURL,
            showDate: fixtureShow.date,
            venueName: fixtureShow.venue
        )
        return ShowDetail(summary: fixtureShow, tracks: [track])
    }

    var body: some View {
        NavigationStack(path: $appModel.path) {
            VStack {
                Text("Now Playing Links Harness")
                    .accessibilityIdentifier("uih.nowplaying_links.root")
                Button("Open Now Playing") {
                    appModel.showNowPlaying = true
                }
                .accessibilityIdentifier("uih.nowplaying_links.open")
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .show:
                    ShowDetailView(
                        show: fixtureShow,
                        initialDetail: fixtureDetail,
                        tagCatalogOverride: []
                    )
                case .artist(let artist):
                    Text(artist.name)
                        .accessibilityIdentifier(AXIdentifiers.artistScreen)
                case .venue(let venue):
                    Text(venue.name)
                        .accessibilityIdentifier(AXIdentifiers.venueScreen)
                default:
                    EmptyView()
                }
            }
        }
        .sheet(isPresented: $appModel.showNowPlaying) {
            ExpandedNowPlayingView()
        }
        .environmentObject(player)
        .task {
            player.audioCache = await UITestAudioFixture.makeCache()
            _ = player.restoreQueue(detail: fixtureDetail, startIndex: 0, positionMs: 0, onReady: {})
            appModel.showNowPlaying = true
        }
    }
}
