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
    let likedTracks: LikedTracks
    /// Opened/saved archive.org items and M3U playlists (#882).
    let externalSources: ExternalSourcesStore
    let playbackSettings: PlaybackSettings
    let themeSettings: ThemeSettings
    #if BETA
    let phishInSession = PhishInSession(store: PhishInTokenStore(keychain: SystemKeychain(service: "dev.mike.couchtour.beta.phishin")))
    #else
    let phishInSession = PhishInSession()
    #endif
    let updater = UpdaterViewModel()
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
    @Published var path: [Route] = []
    /// The `Player` Now Playing surface, set by `CouchTourApp` after both are constructed so a
    /// completed sync can refresh it without yanking active playback (D362).
    var player: Player?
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

    init() {
        #if BETA
        let appSupportDirName = "dev.mike.couchtour.beta"
        let bundleID = "dev.mike.couchtour.mac.beta"
        #else
        let appSupportDirName = "dev.mike.couchtour"
        let bundleID = "dev.mike.couchtour.mac"
        #endif
        let databaseURL = ProgressStore.defaultURL(appSupportDirName: appSupportDirName)
        UnsandboxedMigration.migrateIfNeeded(
            bundleID: bundleID, appSupportDirName: appSupportDirName, destinationDatabase: databaseURL)

        favorites = Favorites()
        likedTracks = LikedTracks()
        externalSources = ExternalSourcesStore()
        playbackSettings = PlaybackSettings()
        themeSettings = ThemeSettings()
        #if BETA
        SyncAPI.baseURL = SyncConfig.resolveBaseURL(defaultBase: SyncConfig.stagingBaseURL)
        syncSession = SyncSession(store: SyncTokenStore(keychain: SystemKeychain(service: "dev.mike.couchtour.beta.sync")))
        #else
        SyncAPI.baseURL = SyncConfig.resolveBaseURL(defaultBase: SyncConfig.prodBaseURL)
        syncSession = SyncSession()
        #endif
        syncSession.favorites = favorites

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
        reloadTaperPreferences()
    }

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
            try? await syncSession.sync(progressStore, favorites: favorites)
            // After a successful pull, refresh Now Playing from the most-recent pulled live
            // row — but never yank active playback (the idle rule, D362).
            if let pulled = syncSession.lastPulledProgress {
                player?.applyRemoteProgressIfIdle(pulled)
            }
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
