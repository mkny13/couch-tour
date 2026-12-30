import AppKit
import Combine
import CouchTourKit
import Foundation

/// Which form ⌘, shows. Home's Settings & status tiles each name one (D203) — the duplicate
/// Account and Sync sheets Home used to carry are gone, so this is how a tile still lands
/// somewhere specific.
enum SettingsTab: Hashable {
    case playback
    case account
    case sync
}

/// Holds the one `ProgressStore` for the app's lifetime. A failure to open the on-disk
/// database is surfaced rather than crashing the app outright — the browse and playback
/// screens don't depend on it, only Listening does.
@MainActor
final class AppModel: ObservableObject {
    let progressStore: ProgressStore?
    let progressStoreError: String?
    /// nil under the same condition `progressStore` is — local playlists share its
    /// `phishin.db` connection (#59), so there's nothing to open independently.
    let localPlaylistStore: LocalPlaylistStore?
    let syncSession: SyncSession
    /// `UserDefaults.standard` is already per-bundle-id, so the beta target's favorites don't
    /// need the explicit namespacing Keychain services and the GRDB file do (Player.swift's
    /// volume setting relies on the same fact). Assigned in `init` because the unsandboxed
    /// migration (#345) has to run before any of them read `UserDefaults`.
    let favorites: Favorites
    let favoriteShows: FavoriteShows
    let likedTracks: LikedTracks
    /// Opened/saved archive.org items and M3U playlists (#882).
    let externalSources: ExternalSourcesStore
    let playbackSettings: PlaybackSettings
    let themeSettings: ThemeSettings
    let phishInSession: PhishInSession
    let listenBrainz: ListenBrainzService
    let updater = UpdaterViewModel()
    /// Opens once startup restore has run (or failed). Sync, favorites, Home discovery, the
    /// Sparkle check and loudness measurement all wait on it so Now Playing is ready first (#963).
    let startupGate = StartupGate()
    /// On-disk show metadata for the most recent in-progress queues (#963).
    let resumeCache: ResumeCache
    /// Current + next track of the 3 most recent in-progress shows, on disk (#965).
    let audioCache: AudioCache
    /// Cached YouTube channel uploads and playlists (#1112).
    let youtubeChannelCache: YouTubeChannelCache
    private(set) var audioPrefetcher: AudioPrefetcher?
    private var loggedStartupTiming = false
    /// Whether the Now Playing inspector is open. Lives here, not as local `@State` in
    /// ThreePaneRootView, because CouchTourApp's View-menu toggle needs to reach it too.
    @Published var showNowPlaying = false
    /// Presents `OpenURLSheet`. Here rather than in the Library view so ⌘⇧O works anywhere.
    @Published var showOpenURL = false
    /// The window's one navigation path (D203). Empty is Home. Lives here rather than as
    /// `@State` in ThreePaneRootView for the same reason `showNowPlaying` does — the menu bar's ⌘1–⌘4
    /// and the player bar both move the window from outside ThreePaneRootView.
    ///
    /// A typed `[Route]` rather than a `NavigationPath` because the toolbar breadcrumb has to
    /// read the trail back out, and `NavigationPath` is type-erased.
    @Published var path: [Route] = [] {
        // Every write that isn't Back/Forward is new navigation — views push with
        // `path.append` directly, so this is the one place that sees all of them (#1083).
        didSet {
            guard !applyingHistory else { return }
            var history = NavigationHistory(path: oldValue, forward: forwardStack)
            history.navigate(to: path)
            if history.forward != forwardStack { forwardStack = history.forward }
        }
    }
    /// Screens Back has left, nearest first (#1083). Cleared by any other navigation.
    @Published private(set) var forwardStack: [Route] = []
    private var applyingHistory = false
    /// The persistent toolbar search field's text. Shared rather than owned by SearchView
    /// because the field is now chrome that outlives the results screen it pushes.
    @Published var searchQuery = ""
    /// Set true to ask the toolbar's search field to take focus, then cleared once it does — a
    /// one-shot rather than persistent state, so it doesn't fight the field's own focus once
    /// the user starts typing. Still needed with the sidebar gone: a `Commands` scene can't
    /// reach a `@FocusState` directly. What it no longer needs is the section hop ⌘F used to
    /// take through `selection` (D169).
    @Published var focusSearchField = false
    /// Which tab ⌘, opens on. Home's Settings & status tiles set this before opening the
    /// window, so a tile lands on the form it names.
    @Published var settingsTab: SettingsTab = .playback
    /// Taper name -> "PREFERRED"/"AVOIDED" (tapers with no entry are neutral). Reloaded from
    /// GRDB after every write; there is no cross-process writer to observe (#173).
    @Published var taperPreferences: [String: String] = [:]
    private var themeCancellable: AnyCancellable?

    /// Whether the current launch should use the in-memory keychain instead of the real
    /// system keychain. UI-test and unit-test launches never touch the login keychain, so
    /// they don't trigger macOS password prompts on every token read (#1053).
    static func shouldUseInMemoryKeychain(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment["COUCHTOUR_UI_TEST_MODE"] == "1"
        || environment["COUCHTOUR_IN_MEMORY_KEYCHAIN"] == "1"
        || environment["XCTestConfigurationFilePath"] != nil
    }

    /// Returns the `KeychainStoring` for the phish.in and sync token stores for `environment`.
    /// Test-mode launches (`COUCHTOUR_UI_TEST_MODE == "1"`, `COUCHTOUR_IN_MEMORY_KEYCHAIN == "1"`,
    /// or an `XCTestConfigurationFilePath`) use `InMemoryKeychain`; normal launches use
    /// `SystemKeychain` with the same service names as before (#1053).
    static func makeKeychains(environment: [String: String]) -> (phishIn: KeychainStoring, sync: KeychainStoring, listenBrainz: KeychainStoring) {
        let inMemory = shouldUseInMemoryKeychain(environment: environment)
        #if BETA
        let phishIn: KeychainStoring = inMemory ? InMemoryKeychain() : SystemKeychain(service: "dev.mike.couchtour.beta.phishin")
        let sync: KeychainStoring = inMemory ? InMemoryKeychain() : SystemKeychain(service: "dev.mike.couchtour.beta.sync")
        let listenBrainz: KeychainStoring = inMemory ? InMemoryKeychain() : SystemKeychain(service: "dev.mike.couchtour.beta.listenbrainz")
        #else
        let phishIn: KeychainStoring = inMemory ? InMemoryKeychain() : SystemKeychain(service: "dev.mike.couchtour.phishin")
        let sync: KeychainStoring = inMemory ? InMemoryKeychain() : SystemKeychain(service: "dev.mike.couchtour.sync")
        let listenBrainz: KeychainStoring = inMemory ? InMemoryKeychain() : SystemKeychain(service: "dev.mike.couchtour.listenbrainz")
        #endif
        return (phishIn, sync, listenBrainz)
    }

    /// The test profile this launch runs in, or nil for the owner's own data. The sidebar shows it,
    /// and the smoke runner refuses to touch an app that doesn't.
    let launchProfile: LaunchProfile?

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        #if BETA
        let baseDirName = "dev.mike.couchtour.beta"
        let bundleID = "dev.mike.couchtour.mac.beta"
        let profile = LaunchProfile.forLaunch(environment: environment, honorsOverride: true)
        #else
        let baseDirName = "dev.mike.couchtour"
        let bundleID = "dev.mike.couchtour.mac"
        let profile = LaunchProfile.forLaunch(environment: environment, honorsOverride: false)
        #endif
        launchProfile = profile
        // Before anything below opens a file or reads a default.
        let defaults = profile?.reset(base: baseDirName) ?? .standard
        let dirName = profile?.scoped(baseDirName) ?? baseDirName
        let databaseURL = ProgressStore.defaultURL(appSupportDirName: dirName)
        if profile == nil {
            UnsandboxedMigration.migrateIfNeeded(
                bundleID: bundleID, appSupportDirName: dirName, destinationDatabase: databaseURL)
        }

        resumeCache = ResumeCache(directory: ResumeCache.defaultDirectory(cachesDirName: dirName))
        audioCache = AudioCache(directory: AudioCache.defaultDirectory(cachesDirName: dirName))
        youtubeChannelCache = YouTubeChannelCache(directory: YouTubeChannelCache.defaultDirectory(cachesDirName: dirName))
        favorites = Favorites(defaults: defaults)
        favoriteShows = FavoriteShows(defaults: defaults)
        likedTracks = LikedTracks(defaults: defaults)
        externalSources = ExternalSourcesStore(defaults: defaults)
        playbackSettings = PlaybackSettings(defaults: defaults)
        themeSettings = ThemeSettings(defaults: defaults)

        // A profile's sign-ins and pairing last only as long as the launch, so it can neither read
        // the owner's keychain items nor leave its own behind.
        let keychains = Self.makeKeychains(
            environment: profile == nil ? environment : ["COUCHTOUR_IN_MEMORY_KEYCHAIN": "1"])
        phishInSession = PhishInSession(store: PhishInTokenStore(keychain: keychains.phishIn))
        let listenBrainzQueueURL = databaseURL.deletingLastPathComponent()
            .appendingPathComponent("listenbrainz-queue.json")
        listenBrainz = ListenBrainzService(
            tokenStore: ListenBrainzTokenStore(keychain: keychains.listenBrainz),
            queue: ListenQueue(fileURL: listenBrainzQueueURL),
            defaults: defaults,
            diagnostics: Diagnostics.log
        )
        #if BETA
        SyncAPI.baseURL = SyncConfig.resolveBaseURL(defaultBase: SyncConfig.stagingBaseURL)
        #else
        SyncAPI.baseURL = SyncConfig.resolveBaseURL(defaultBase: SyncConfig.prodBaseURL)
        #endif
        syncSession = SyncSession(store: SyncTokenStore(keychain: keychains.sync, defaults: defaults))
        syncSession.favorites = favorites
        syncSession.favoriteShows = favoriteShows
        syncSession.likedTracks = likedTracks
        syncSession.externalSources = externalSources

        do {
            progressStore = try ProgressStore(url: databaseURL)
            progressStoreError = nil
        } catch {
            progressStore = nil
            progressStoreError = "Couldn't open the listening history database: \(error)"
        }
        localPlaylistStore = progressStore.flatMap { try? LocalPlaylistStore(sharing: $0) }
        themeCancellable = themeSettings.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // Wired after every stored property is set: the closure captures self.
        favoriteShows.onLocalChange = { [weak self] in self?.syncNow() }
        likedTracks.onLocalChange = { [weak self] in self?.syncNow() }
        // Debounced: opening a source upserts it, and a save follows right behind.
        externalSources.onLocalChange = { [weak self] in
            guard let self, let progressStore = self.progressStore else { return }
            self.syncSession.requestDebouncedPush(progressStore)
        }
        reloadTaperPreferences()
        Task { [updater, listenBrainz, startupGate] in
            await startupGate.wait()
            updater.start()
            listenBrainz.start()
        }
        if ProcessInfo.processInfo.environment["COUCHTOUR_UI_TEST_MODE"] != "1" {
            let playlists = localPlaylistStore, liked = likedTracks, external = externalSources
            audioPrefetcher = AudioPrefetcher(
                cache: audioCache, resumeCache: resumeCache, progressStore: progressStore,
                playbackSettings: playbackSettings, syncSession: syncSession, startupGate: startupGate,
                fetcher: { row in
                    try await resolveShowDetail(
                        for: row, localPlaylistStore: playlists, likedTracks: liked, externalSources: external)
                })
            audioPrefetcher?.startAfterRestore()
        }
    }

    /// Suspends until startup restore has finished (it always does, even on failure).
    func startupRestored() async { await startupGate.wait() }

    /// Puts the most recent in-progress queue into the player, paused at its saved track and
    /// position — from the on-disk cache when it has the show, so no network call is needed —
    /// then opens `startupGate`. Re-run on activation only while the player has no queue.
    func restoreNowPlaying(player: Player) async {
        guard let progressStore, player.canRestoreQueue else {
            startupGate.open()
            return
        }
        let localPlaylistStore = localPlaylistStore, likedTracks = likedTracks, externalSources = externalSources
        let fetcher: @Sendable (PlaybackProgress) async throws -> ShowDetail = { row in
            try await resolveShowDetail(
                for: row, localPlaylistStore: localPlaylistStore, likedTracks: likedTracks,
                externalSources: externalSources)
        }
        let cache = resumeCache
        var revalidate: PlaybackProgress?
        await runStartup(gate: startupGate) {
            let result = await startupRestore(
                store: progressStore, cache: cache, fetcher: fetcher,
                onPlaceholder: { row in await MainActor.run { player.showRestorePlaceholder(row) } })
            switch result {
            case .cached(let detail, let index, let position):
                if player.restoreQueue(detail: detail, startIndex: index, positionMs: position, onReady: { [weak self] in
                    self?.logNowPlayingReady(cacheHit: true)
                }) {
                    revalidate = detail.queueKey.flatMap { try? progressStore.get(key: $0) }
                }
            case .fetched(let detail, let index, let position):
                player.restoreQueue(detail: detail, startIndex: index, positionMs: position, onReady: { [weak self] in
                    self?.logNowPlayingReady(cacheHit: false)
                })
            case .placeholder, .nothing:
                break
            }
        }
        if let row = revalidate {
            // The cache file is refreshed; the player's index and position are never touched.
            Task { await revalidateResumeCache(row, store: progressStore, cache: cache, fetcher: fetcher) }
        }
    }

    /// `startup: now-playing ready in <ms>ms (cache=hit|miss)`, once per launch, measured from
    /// process start to the AVPlayer item being ready.
    private func logNowPlayingReady(cacheHit: Bool) {
        guard !loggedStartupTiming else { return }
        loggedStartupTiming = true
        let ms = Int(Date().timeIntervalSince(Self.processStartDate) * 1000)
        let line = "startup: now-playing ready in \(ms)ms (cache=\(cacheHit ? "hit" : "miss"))"
        Diagnostics.log?.log(.info, line)
        NSLog("%@", line)
    }

    /// When this process started (kernel start time), so the timing includes pre-`main` launch.
    private static let processStartDate: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return Date() }
        let tv = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000)
    }()

    func reloadTaperPreferences() {
        guard let progressStore else { return }
        if let list = try? progressStore.getTaperPreferences() {
            taperPreferences = Dictionary(uniqueKeysWithValues: list.map { ($0.taperName, $0.preference) })
        }
    }

    /// Cycles a taper's preference: neutral -> PREFERRED -> AVOIDED -> neutral (#173).
    func cycleTaperPreference(_ taperName: String) {
        guard let progressStore else { return }
        do {
            switch taperPreferences[taperName] {
            case TaperPreference.preferred:
                try progressStore.saveTaperPreference(taperName: taperName, preference: TaperPreference.avoided)
            case TaperPreference.avoided:
                try progressStore.deleteTaperPreference(taperName: taperName)
            default:
                try progressStore.saveTaperPreference(taperName: taperName, preference: TaperPreference.preferred)
            }
            reloadTaperPreferences()
        } catch {
            // A failed write leaves the previous state on disk and in the UI; nothing here
            // is worth blocking playback over, so the error stays in the log only.
            NSLog("Couldn't save taper preference: \(error)")
        }
    }

    /// One push-then-pull cycle. Fire-and-forget: `sync` is a no-op if unpaired, and any
    /// network failure here is caught and dropped — nothing surfaces a sync error to the UI
    /// in this MVP, matching macOS's own "Task on activate plus a timer" cadence rather than
    /// a guaranteed-background mechanism.
    func syncNow() {
        guard let progressStore else { return }
        Task {
            await startupGate.wait()
            try? await syncSession.sync(progressStore, favorites: favorites)
        }
    }

    func checkForUpdates() {
        updater.checkForUpdates()
    }

    /// Sends the window to a destination clicked in the player bar or the Now Playing
    /// inspector, both of which sit outside the `NavigationStack`.
    ///
    /// Replaces the path rather than appending to it, so the click always lands on exactly the
    /// destination named — not on top of whatever the user had already drilled into (D202's
    /// reasoning, which survives the sidebar's removal intact). `routes(for:)` supplies the
    /// levels above it so Back walks up through them.
    func navigate(to destination: PlayerBarDestination) {
        showNowPlaying = false
        path = routes(for: destination)
    }

    /// Jumps to a top-level destination — the ⌘1–⌘4 menu items, and Home's own tiles. Same
    /// replace-don't-append rule as `navigate(to:)`.
    func jump(to route: Route?) {
        path = route.map { [$0] } ?? []
    }

    /// Truncates the path to `count` levels, which is what clicking a breadcrumb does.
    func popTo(depth count: Int) {
        guard count < path.count else { return }
        path = Array(path.prefix(count))
    }

    // MARK: Back / Forward (#1083)

    var canGoBack: Bool { !path.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var backHistoryItems: [NavigationHistory.MenuItem] { history.backMenuItems }
    var forwardHistoryItems: [NavigationHistory.MenuItem] { history.forwardMenuItems }

    func goBack() { applyHistory { $0.goBack() } }
    func goForward() { applyHistory { $0.goForward() } }
    /// A Back history-menu choice: `depth` levels, 0 being Home.
    func jumpBack(to depth: Int) { applyHistory { $0.jumpBack(toDepth: depth) } }
    /// A Forward history-menu choice: `offset` into `forwardStack`.
    func jumpForward(to offset: Int) { applyHistory { $0.jumpForward(toOffset: offset) } }

    private var history: NavigationHistory { NavigationHistory(path: path, forward: forwardStack) }

    private func applyHistory(_ step: (inout NavigationHistory) -> Void) {
        var next = history
        step(&next)
        guard next != history else { return }
        applyingHistory = true
        defer { applyingHistory = false }
        forwardStack = next.forward
        path = next.path
    }

    static func launchUpdateScript() {
        #if BETA
        let scriptName = "scripts/install-beta.command"
        #else
        let scriptName = "scripts/install.command"
        #endif
        let baseURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let scriptURL = baseURL.appendingPathComponent(scriptName)
        NSWorkspace.shared.open(scriptURL)
    }
}
