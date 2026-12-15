import AppKit
import AVFoundation
import Combine
import CouchTourKit
import MediaPlayer
import MediaToolbox
import WebKit

/// Wraps `AVQueuePlayer` and remote Google Cast client over one show's filtered track list.
/// Like `PlaybackService.kt` on Android, it coordinates platform media players, progress recording,
/// and remote Cast / AirPlay sender integrations.
///
/// Progress writing lives here rather than in the UI, the same call Android's
/// `PlaybackService` makes — the player itself is what knows when a track actually changed or
/// the queue actually drained (D20), not whichever screen happened to trigger playback.
private let volumeDefaultsKey = "playerVolume"

// MARK: - Volume leveling tap (#268)
//
// The playback half of the leveling pipeline: a constant-gain `MTAudioProcessingTap`
// attached to each queue item's audio track. The measurer (in CouchTourKit) hands back a
// `SourceLoudness`; `Player` turns it into a gain with the shared `levelingGainDb` rule and
// pokes it into the tap storage — no re-seek, no queue rebuild, mid-track if necessary.

/// The tap's mutable state, shared between the main actor (writes) and the realtime audio
/// thread (reads). A non-atomic Float is deliberate: the callback reads one word, so a
/// torn read is impossible on every supported architecture and a one-callback-stale value
/// around a gain change is inaudible.
final class GainTapStorage {
    var gain: Float
    init(gain: Float) { self.gain = gain }
}

// C function pointers — they can't capture, so `clientInfo` (the storage) carries the state.

private let gainTapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    // Balances the passRetained handed to `clientInfo` at create time.
    Unmanaged<GainTapStorage>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeRetainedValue()
}

private let gainTapProcess: MTAudioProcessingTapProcessCallback = { tap, _, _, ioBufferList, _, _ in
    let storage = Unmanaged<GainTapStorage>
        .fromOpaque(MTAudioProcessingTapGetStorage(tap))
        .takeUnretainedValue()
    let gain = storage.gain
    guard gain != 1.0 else { return }
    for buffer in UnsafeMutableAudioBufferListPointer(ioBufferList) {
        guard let data = buffer.mData else { continue }
        let floats = data.assumingMemoryBound(to: Float.self)
        let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
        for i in 0..<count { floats[i] *= gain }
    }
}

@MainActor
final class Player: NSObject, ObservableObject {
    @Published private(set) var show: ShowSummary?
    @Published private(set) var recording: RecordingRef?
    @Published private(set) var tracks: [PlayableTrack] = []
    @Published private(set) var queueKey: String?
    @Published private(set) var currentIndex: Int?
    @Published private(set) var isPlaying = false
    /// True from a play request until audio actually starts (rate > 0), and cleared on pause,
    /// error or teardown, so the play buttons can show a spinner instead of looking dead (#903).
    @Published private(set) var isBuffering = false
    /// Milliseconds into the current track.
    @Published private(set) var positionMs: Int64 = 0
    @Published private(set) var artURL: String?
    /// The YouTube video currently loaded, nil when nothing YouTube is loaded.
    /// Set by `playYoutube`; `YouTubePlayerView` consumes `youtubeSession` when non-nil.
    @Published private(set) var youtubeVideo: YouTubeVideo?
    @Published private(set) var youtubeSession: YouTubePlaybackSession?
    @Published private(set) var youtubeError: String?
    private weak var youtubeWebView: WKWebView?
    private var youtubeDurationMs: Int64 = 0
    private var lastYouTubeSaveTime: Date = .distantPast
    private var lastYouTubeArtVideoId: String?

    // MARK: - Comparison Mode State
    @Published private(set) var alternates: [RecordingRef] = []
    @Published private(set) var isComparingSources = false
    @Published private(set) var comparisonSources: [RecordingRef] = []
    private var comparisonPlayers: [String: AVPlayer] = [:]
    @Published private(set) var activeComparisonSourceId: String? = nil

    struct QueueState {
        let tracks: [PlayableTrack]
        let currentIndex: Int?
        let positionMs: Int64
        let isPlaying: Bool
        let queueKey: String?
        let recording: RecordingRef?
    }
    private var originalQueueState: QueueState?

    var hasRealAlternates: Bool {
        guard let show else { return false }
        return show.artist.hasMultipleSources && !alternates.isEmpty
    }


    // MARK: - Cast & Remote Routing State
    @Published private(set) var isCasting = false
    /// The In Progress row shown in the rail while startup restore is still fetching a show
    /// that wasn't in the resume cache (#963). Nil once a real queue loads.
    @Published private(set) var restorePlaceholder: PlaybackProgress?
    @Published private(set) var castDeviceName: String?
    public let castDiscovery = CastDiscovery()
    public let castClient = CastClient()

    /// App-level volume (0...1), independent of system volume — persisted so it survives a
    /// relaunch. `didSet` doesn't fire for the `init` assignment, so `init` also sets
    /// `queuePlayer.volume` directly.
    @Published var volume: Float = UserDefaults.standard.object(forKey: volumeDefaultsKey) as? Float ?? 1.0 {
        didSet {
            queuePlayer.volume = volume
            if isCasting {
                castClient.setVolume(Double(volume))
            }
            if youtubeSession != nil {
                youtubeWebView?.evaluateJavaScript("window.couchTourSetVolume && window.couchTourSetVolume(\(Int((volume * 100).rounded())))", completionHandler: nil)
            }
            UserDefaults.standard.set(volume, forKey: volumeDefaultsKey)
        }
    }
    private var volumeBeforeMute: Float?

    func toggleMute() {
        if let volumeBeforeMute {
            volume = volumeBeforeMute
            self.volumeBeforeMute = nil
        } else {
            volumeBeforeMute = volume
            volume = 0
        }
    }

    var currentTrack: PlayableTrack? {
        guard let currentIndex, tracks.indices.contains(currentIndex) else { return nil }
        return tracks[currentIndex]
    }

    private let queuePlayer = AVQueuePlayer()
    /// On-disk copy of the current + next track of recent in-progress shows (#965). A miss
    /// streams the remote URL as before.
    var audioCache: AudioCache?
    /// Fired after a forced progress save (pause, quit, track change) so the prefetcher can
    /// refill the cache. Never fired by the 5-second periodic write.
    var onProgressForceSaved: (() -> Void)?
    private let recorder: ProgressRecorder
    private var failureObserver: NSObjectProtocol?
    private let progressStore: ProgressStore?
    private let syncSession: SyncSession?
    private let playbackSettings: PlaybackSettings?
    /// Resolution inputs for idle sync (#912): without them a synced local playlist, liked
    /// track or M3U row can't be resolved, and the earlier sync point stays loaded.
    private let localPlaylistStore: LocalPlaylistStore?
    private let likedTracks: LikedTracks?
    private let externalSources: ExternalSourcesStore?
    private let listenBrainz: ListenBrainzService?
    /// Tracks the `AVPlayerItem` we already called `trackStarted` for so `currentItemDidChange`
    /// doesn't double-notify for the initial item or a same-track cast handoff.
    private var lastNotifiedListenItem: ObjectIdentifier?
    /// Feeds sync pulls to `applyRemoteProgressIfIdle`, whichever path ran the sync (the debounced
    /// push after a pause included).
    private var syncObservation: AnyCancellable?
    /// The `NSImage` currently cached for `artURL`, and the URL it belongs to — so a late
    /// asynchronous load can be dropped if the show has changed by the time it finishes.
    private var artworkImage: NSImage?
    private var artworkLoadURL: String?

    /// Indexed identically to `tracks`, even though only a suffix of it is ever inserted into
    /// `queuePlayer` (playback starts mid-show when a track other than the first is tapped) —
    /// this is what lets `currentItemDidChange` map an `AVPlayerItem` back to a `tracks` index.
    private var items: [AVPlayerItem] = []
    /// A stored position to seek to once the current item is ready to play. Playlist
    /// excerpts use the same path even when playback starts at their beginning.
    private var pendingResumeMs: Int64?
    private var pendingReadyPlayback: AVPlayerItem?
    private var playWhenReady = true
    private var preparedItems: Set<ObjectIdentifier> = []
    private var preparingItems: Set<ObjectIdentifier> = []
    private var itemStatusObservations: [NSKeyValueObservation] = []
    private var queueGeneration = 0

    private var timeObserverToken: Any?
    private var currentItemObservation: NSKeyValueObservation?
    private var rateObservation: NSKeyValueObservation?

    // MARK: - Volume leveling (#268)

    /// Background measurement pipeline (30s decode-ahead slices → BS.1770 → `progress` cache).
    /// Only created when a `ProgressStore` exists: without the cache there is nowhere to
    /// record a measurement, and re-measuring every queue from scratch would be pure waste.
    private var loudnessMeasurer: LoudnessMeasurer?
    /// Startup ordering gate (#963): loudness measurement waits so it can't compete with
    /// restoring Now Playing. Nil in tests and the UI harness.
    var startupGate: StartupGate?
    private var restoreReadyObservation: NSKeyValueObservation?
    private var levelingTask: Task<Void, Never>?
    private var activeLevelingKey: String?
    private var levelVolumeObservation: AnyCancellable?
    private var clearCacheObservation: AnyCancellable?
    /// Linear gain held for taps that attach after a measurement lands.
    private(set) var sharedLevelingGain = SharedLevelingGain()
    /// Per-queue-item tap gain storage, keyed by item identity.
    private(set) var gainStorageByItem: [ObjectIdentifier: GainTapStorage] = [:]
    /// Bare-Space play/pause. Not a SwiftUI `keyboardShortcut` — see `SpacePlaybackHotkey`.
    private var spaceKeyMonitor: Any?

    init(
        progressStore: ProgressStore?,
        syncSession: SyncSession?,
        playbackSettings: PlaybackSettings? = nil,
        localPlaylistStore: LocalPlaylistStore? = nil,
        likedTracks: LikedTracks? = nil,
        externalSources: ExternalSourcesStore? = nil,
        startupGate: StartupGate? = nil,
        listenBrainz: ListenBrainzService? = nil
    ) {
        self.startupGate = startupGate
        self.listenBrainz = listenBrainz
        recorder = ProgressRecorder(store: progressStore)
        self.progressStore = progressStore
        self.syncSession = syncSession
        self.playbackSettings = playbackSettings
        self.localPlaylistStore = localPlaylistStore
        self.likedTracks = likedTracks
        self.externalSources = externalSources
        if let progressStore {
            loudnessMeasurer = LoudnessMeasurer(cache: progressStore)
        }
        super.init()
        if let syncSession {
            syncObservation = syncSession.$lastPulledProgress
                .compactMap { $0 }
                .sink { [weak self] row in Task { @MainActor in self?.applyRemoteProgressIfIdle(row) } }
        }
        levelVolumeObservation = playbackSettings?.$levelVolume.sink { [weak self] enabled in
            self?.levelVolumeDidChange(enabled)
        }
        clearCacheObservation = playbackSettings?.clearCacheSubject.sink { [weak self] in
            self?.clearMeasuredLoudness()
        }
        queuePlayer.volume = volume
        configureRemoteCommands()
        configureSpaceKeyMonitor()
        observePlayer()
        configureCastClient()
    }

    deinit {
        if let failureObserver {
            NotificationCenter.default.removeObserver(failureObserver)
        }
        levelingTask?.cancel()
        if let timeObserverToken {
            queuePlayer.removeTimeObserver(timeObserverToken)
        }
        if let spaceKeyMonitor {
            NSEvent.removeMonitor(spaceKeyMonitor)
        }
    }

    // MARK: - Cast Integration

    private func configureCastClient() {
        castClient.onPositionTick = { [weak self] pos in
            guard let self, self.isCasting else { return }
            self.positionMs = pos
            self.saveProgress(force: false)
            self.updateNowPlayingElapsedTime()
        }

        castClient.onPlaybackStateChanged = { [weak self] playing in
            guard let self, self.isCasting else { return }
            // The local rate observer is gated off while casting, so emit the same
            // start/stop diagnostics from the receiver's state transitions.
            if self.isPlaying != playing {
                if playing {
                    Diagnostics.playbackStart(show: self.show?.date, trackIndex: self.currentIndex)
                } else {
                    Diagnostics.playbackStop(show: self.show?.date, trackIndex: self.currentIndex, positionMs: self.positionMs)
                }
            }
            self.isPlaying = playing
            self.updateNowPlayingElapsedTime()
            self.claimNowPlaying(playing: playing)
            self.saveProgress(force: true)
        }

        castClient.onTrackFinished = { [weak self] in
            guard let self, self.isCasting else { return }
            self.handleRemoteTrackFinished()
        }
    }

    public func connectCast(to device: CastDevice) {
        let wasPlaying = isPlaying
        isCasting = true
        castDeviceName = device.name
        queuePlayer.pause()
        if wasPlaying {
            // The rate observer is gated off once casting starts. Clear the local
            // state here so the receiver's first playing callback is not mistaken
            // for a duplicate transition and its playback.start event is recorded.
            Diagnostics.playbackStop(show: show?.date, trackIndex: currentIndex, positionMs: positionMs)
            isPlaying = false
        }
        // Gain decisions are meaningless while the receiver decodes — don't let a
        // in-flight measurement land into the taps mid-cast (#268).
        levelingTask?.cancel()
        levelingTask = nil

        castClient.connect(to: device)
        if let track = currentTrack {
            castClient.load(
                track: track,
                show: show,
                queueKey: queueKey,
                resumePositionMs: positionMs
            )
            castClient.setVolume(Double(volume))
        }
        updateNowPlayingInfo()
    }

    public func disconnectCast() {
        guard isCasting else { return }
        let currentPos = positionMs
        let wasPlaying = isPlaying

        if wasPlaying {
            Diagnostics.playbackStop(show: show?.date, trackIndex: currentIndex, positionMs: currentPos)
        }
        castClient.disconnect()
        isCasting = false
        castDeviceName = nil

        // D62: Coming back from the TV lands paused
        isPlaying = false
        if let currentTrack, let currentIndex {
            startQueue(tracks: tracks, startIndex: currentIndex, resumePositionMs: currentPos, isCastHandoff: true)
            queuePlayer.pause()
        }
        updateNowPlayingInfo()
        saveProgress(force: true)
    }

    private func handleRemoteTrackFinished() {
        guard let currentIndex else { return }
        let nextIndex = currentIndex + 1
        if tracks.indices.contains(nextIndex) {
            seek(toTrack: nextIndex)
        } else {
            // Show finished
            recorder.markFinished(queueKey: queueKey)
            if let syncSession, let progressStore {
                syncSession.requestDebouncedPush(progressStore)
            }
            self.currentIndex = nil
            self.isPlaying = false
            listenBrainz?.trackEnded()
            lastNotifiedListenItem = nil
            showDidEnd()
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
        }
    }

    // MARK: - Compare Sources

    func enterCompareSourcesMode(sources: [RecordingRef], currentTrack: PlayableTrack, positionMs: Int64) {
        guard let show = show else { return }

        // Store current queue state
        originalQueueState = QueueState(
            tracks: tracks,
            currentIndex: currentIndex,
            positionMs: positionMs,
            isPlaying: isPlaying,
            queueKey: queueKey,
            recording: recording
        )

        let wasPlaying = isPlaying
        if wasPlaying {
            if isCasting {
                castClient.pause()
            } else {
                queuePlayer.pause()
            }
        }

        comparisonSources = sources
        isComparingSources = true
        let currentVolume = volume
        let quality = audioQuality

        Task {
            var players: [String: AVPlayer] = [:]
            await withTaskGroup(of: (String, AVPlayer?).self) { group in
                for source in sources {
                    group.addTask {
                        let sourceAPI = sourceFor(show.artist.backend)
                        guard let detail = try? await sourceAPI.show(artist: show.artist, date: show.date, recordingId: source.id) else {
                            return (source.id, nil)
                        }

                        let match = detail.tracks.first { track in
                            track.title == currentTrack.title || track.position == currentTrack.position
                        }
                        guard let match = match else { return (source.id, nil) }

                        let playURL = quality.resolveURL(flac: match.flacUrl, mp3: match.url)
                        let validURL = playURL.lowercased().hasPrefix("https://") ? playURL : "https://invalid.local/blocked"
                        let item = AVPlayerItem(url: URL(string: validURL) ?? URL(string: "https://invalid.local/blocked")!)
                        let player = AVPlayer(playerItem: item)
                        player.volume = currentVolume
                        return (source.id, player)
                    }
                }

                for await (id, player) in group {
                    if let player = player {
                        players[id] = player
                    }
                }
            }

            await MainActor.run {
                self.comparisonPlayers = players
                let time = CMTime(value: positionMs, timescale: 1000)
                for (_, player) in players {
                    player.seek(to: time)
                }
                
                if let first = sources.first?.id, let firstPlayer = players[first] {
                    self.activeComparisonSourceId = first
                    firstPlayer.play()
                }
            }
        }
    }

    func switchComparisonSource(to recordingId: String) {
        guard isComparingSources, activeComparisonSourceId != recordingId else { return }
        
        let oldPlayer = activeComparisonSourceId.flatMap { comparisonPlayers[$0] }
        let newPlayer = comparisonPlayers[recordingId]
        
        oldPlayer?.pause()
        
        let currentTime = oldPlayer?.currentTime() ?? CMTime(value: positionMs, timescale: 1000)
        
        newPlayer?.seek(to: currentTime)
        newPlayer?.play()
        
        activeComparisonSourceId = recordingId
    }

    func exitCompareSourcesMode(confirmSelection: Bool) {
        guard let state = originalQueueState else { return }
        
        let chosenRecordingId = activeComparisonSourceId
        let wasPlaying = state.isPlaying
        let positionMsToRestore: Int64
        
        if let activeId = activeComparisonSourceId, let activePlayer = comparisonPlayers[activeId] {
            positionMsToRestore = Int64(activePlayer.currentTime().seconds * 1000)
        } else {
            positionMsToRestore = state.positionMs
        }
        
        for player in comparisonPlayers.values {
            player.pause()
        }
        comparisonPlayers.removeAll()
        comparisonSources.removeAll()
        isComparingSources = false
        activeComparisonSourceId = nil
        originalQueueState = nil
        
        if confirmSelection, let chosenId = chosenRecordingId, chosenId != state.recording?.id {
            guard let show = show else { return }
            Task {
                let sourceAPI = sourceFor(show.artist.backend)
                guard let detail = try? await sourceAPI.show(artist: show.artist, date: show.date, recordingId: chosenId) else {
                    self.seek(toMs: positionMsToRestore)
                    if wasPlaying {
                        if self.isCasting { self.castClient.play() } else { self.queuePlayer.play() }
                    }
                    return
                }
                
                let matchIndex = detail.tracks.firstIndex { 
                    $0.title == self.currentTrack?.title || $0.position == self.currentTrack?.position
                } ?? state.currentIndex ?? 0
                
                self.play(detail: detail, startIndex: matchIndex, resumePositionMs: positionMsToRestore)
            }
        } else {
            self.seek(toMs: positionMsToRestore)
            if wasPlaying {
                if isCasting {
                    castClient.play()
                } else {
                    queuePlayer.play()
                }
            }
        }
    }

    // MARK: - Post-show prompt (#906)

    /// The artist's next show with a recording, offered when a show plays to its end. Only ever
    /// set here; nothing advances to it until the user clicks Play.
    @Published var postShowPrompt: ShowSummary?

    private func showDidEnd() {
        guard let ended = show else { return }
        Task { [weak self] in
            let next = await findNextShow(artist: ended.artist, currentDate: ended.date)
            guard let self, self.show?.date == ended.date, self.currentIndex == nil else { return }
            self.postShowPrompt = next
        }
    }

    func dismissPostShowPrompt() { postShowPrompt = nil }

    // MARK: - Queue Playback

    /// Starts a queue-key-bearing show or recording. `resumePositionMs`, when non-zero, is
    /// applied once the starting track is actually ready — see `pendingResumeMs`.
    func play(detail: ShowDetail, startIndex: Int = 0, resumePositionMs: Int64 = 0, autoplay: Bool = true) {
        clearYouTubeState()
        postShowPrompt = nil
        restorePlaceholder = nil
        restoreReadyObservation = nil
        show = detail.summary
        recording = detail.recording
        queueKey = detail.queueKey
        alternates = detail.alternates
        artURL = detail.summary.artURL ?? detail.tracks.first?.artURL
        loadArtwork(for: artURL)

        let filtered = filterPlaybackTracks(
            tracks: detail.tracks,
            startIndex: startIndex,
            skipFiller: playbackSettings?.skipFiller ?? false
        )
        self.tracks = filtered.tracks
        self.currentIndex = filtered.startIndex

        if isCasting, let track = currentTrack {
            positionMs = resumePositionMs
            castClient.load(
                track: track,
                show: show,
                queueKey: queueKey,
                resumePositionMs: resumePositionMs
            )
            updateNowPlayingInfo()
            claimNowPlaying(playing: true)
            notifyListenTrackStarted()
            saveProgress(force: true)
        } else {
            startQueue(tracks: detail.tracks, startIndex: startIndex, resumePositionMs: resumePositionMs, autoplay: autoplay)
        }
    }

    /// Startup restore (#963): nothing is loaded and the user hasn't started anything.
    var canRestoreQueue: Bool { tracks.isEmpty && queueKey == nil && youtubeVideo == nil && !isCasting }

    /// Shows the row's own display fields in the rail while the show is fetched.
    func showRestorePlaceholder(_ progress: PlaybackProgress) {
        guard canRestoreQueue else { return }
        restorePlaceholder = progress
    }

    /// Loads the restored queue paused at the saved track and position, and calls `onReady`
    /// once the starting AVPlayer item reports `.readyToPlay` (the startup timing line).
    /// A queue the user started in the meantime always wins.
    @discardableResult
    func restoreQueue(detail: ShowDetail, startIndex: Int, positionMs: Int64, onReady: @escaping () -> Void) -> Bool {
        guard canRestoreQueue, !detail.tracks.isEmpty else { return false }
        play(detail: detail, startIndex: startIndex, resumePositionMs: positionMs, autoplay: false)
        guard let index = currentIndex, items.indices.contains(index) else { return true }
        restoreReadyObservation = items[index].observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .readyToPlay else { return }
            Task { @MainActor [weak self] in
                self?.restoreReadyObservation = nil
                onReady()
            }
        }
        return true
    }

    /// Whether the user is listening: playing, or about to (a resume seek pending with play wanted).
    private var isPlaybackActive: Bool { isPlaying || (pendingReadyPlayback != nil && playWhenReady) }

    private func shouldApplyRemote(_ progress: PlaybackProgress) -> Bool {
        NowPlayingSyncPolicy.shouldApply(
            playerIsActive: isPlaybackActive,
            loadedQueueKey: queueKey,
            loadedTrackIndex: currentIndex,
            loadedPositionMs: positionMs,
            remote: progress
        )
    }

    /// Test seam for idle sync: the UI-test harness swaps in a fixture so the update can be
    /// exercised without the network. Nil in the app.
    var remoteDetailResolver: ((PlaybackProgress) async throws -> ShowDetail)?

    /// Resolves a synced row the way a resume would, with every store a resumable queue kind
    /// may need (#912): leaving them out made local playlist, liked track and M3U rows fail
    /// silently and kept the earlier sync point loaded.
    func resolveRemoteDetail(for progress: PlaybackProgress) async throws -> ShowDetail {
        if let remoteDetailResolver { return try await remoteDetailResolver(progress) }
        return try await resolveShowDetail(
            for: progress,
            localPlaylistStore: localPlaylistStore,
            likedTracks: likedTracks,
            externalSources: externalSources
        )
    }

    /// Applies the In Progress row a sync pull left on top to Now Playing, but only when the local
    /// player is not active and the row differs from what is loaded (D364). Resolves the queue like
    /// a resume, then loads it paused at the remote track and position; never starts playback and
    /// never touches a Cast session.
    func applyRemoteProgressIfIdle(_ progress: PlaybackProgress) {
        guard !isCasting, shouldApplyRemote(progress) else { return }
        let generation = queueGeneration
        Task {
            do {
                let detail = try await resolveRemoteDetail(for: progress)
                guard !detail.tracks.isEmpty else { return }
                // Resolution takes a network round trip: the user may have started something
                // since, and that must win.
                guard queueGeneration == generation, !isCasting, shouldApplyRemote(progress) else { return }
                let startIndex = progress.finished ? 0 : resumeStartIndex(for: progress, in: detail.tracks)
                let resumePositionMs = progress.finished ? 0 : progress.positionMs
                play(detail: detail, startIndex: startIndex, resumePositionMs: resumePositionMs, autoplay: false)
            } catch {
                NSLog("Sync update to Now Playing failed: \(error)")
            }
        }
    }

    /// Routes a YouTube video tap from the artist page into the player (#230, #1108).
    func playYoutube(video: YouTubeVideo) {
        playYoutube(
            ref: .video(video.id),
            initialTitle: video.title,
            thumbnailURL: video.thumbnailURL
        )
    }

    /// Resumes a YouTube video or playlist from its saved `ProgressStore` row if one exists
    /// and isn't finished, otherwise starts from the beginning (#1108).
    func playYoutubeFromSavedProgress(ref: YouTubeRef, initialTitle: String? = nil) {
        let key: String?
        switch ref {
        case .video(let id): key = youtubeQueueKey(id)
        case .playlist(let id, _): key = ytlistQueueKey(id)
        case .channel: key = nil
        }
        if let key, let saved = try? progressStore?.get(key: key), !saved.finished {
            let startIndex: Int
            if case .playlist(_, startVideoId: nil) = ref {
                startIndex = max(0, saved.trackIndex)
            } else {
                startIndex = 0
            }
            let startSeconds = Double(max(0, saved.positionMs)) / 1000.0
            playYoutube(
                ref: ref,
                initialTitle: initialTitle ?? saved.title,
                thumbnailURL: saved.artUrl,
                startIndex: startIndex,
                startSeconds: startSeconds
            )
            return
        }
        playYoutube(ref: ref, initialTitle: initialTitle)
    }

    /// Plays a YouTube video or playlist through the IFrame embed surface (#1108, D256, D388).
    func playYoutube(
        ref: YouTubeRef,
        initialTitle: String? = nil,
        thumbnailURL: String? = nil,
        startIndex: Int = 0,
        startSeconds: Double = 0
    ) {
        stopAudio()
        restorePlaceholder = nil
        postShowPrompt = nil
        show = nil
        recording = nil
        alternativesResetForYouTube()

        let initialVideoId = YouTubeEmbed.embedVideoId(for: ref)
        let fallbackId: String
        switch ref {
        case .video(let id):
            queueKey = youtubeQueueKey(id)
            fallbackId = id
        case .playlist(let id, _):
            queueKey = ytlistQueueKey(id)
            fallbackId = id
        case .channel:
            return
        }

        let resolvedTitle = initialTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = (resolvedTitle?.isEmpty == false ? resolvedTitle! : fallbackId)
        let resolvedThumb = thumbnailURL ?? initialVideoId.map { YouTubeEmbed.thumbnailURL(for: $0) }

        youtubeError = nil
        youtubeDurationMs = 0
        lastYouTubeSaveTime = .distantPast
        lastYouTubeArtVideoId = initialVideoId
        currentIndex = max(0, startIndex)
        positionMs = max(0, Int64((startSeconds * 1000).rounded()))
        isPlaying = true
        artURL = resolvedThumb
        youtubeVideo = YouTubeVideo(
            id: initialVideoId ?? "",
            title: displayTitle,
            thumbnailURL: resolvedThumb,
            channelId: ""
        )
        youtubeSession = YouTubePlaybackSession(
            id: UUID(),
            ref: ref,
            startIndex: max(0, startIndex),
            startSeconds: max(0, startSeconds)
        )
        loadArtwork(for: resolvedThumb)
        updateNowPlayingInfo()
    }

    private func alternativesResetForYouTube() {
        alternates = []
        isComparingSources = false
        comparisonSources = []
        activeComparisonSourceId = nil
    }

    private func clearYouTubeState() {
        youtubeWebView?.evaluateJavaScript("window.couchTourPause && window.couchTourPause()", completionHandler: nil)
        youtubeWebView = nil
        youtubeSession = nil
        youtubeVideo = nil
        youtubeError = nil
        youtubeDurationMs = 0
        lastYouTubeSaveTime = .distantPast
        lastYouTubeArtVideoId = nil
    }

    func attachYouTubeWebView(_ webView: WKWebView) {
        youtubeWebView = webView
        webView.evaluateJavaScript("window.couchTourSetVolume && window.couchTourSetVolume(\(Int((volume * 100).rounded())))", completionHandler: nil)
    }

    func detachYouTubeWebView(_ webView: WKWebView) {
        if youtubeWebView === webView {
            youtubeWebView = nil
        }
    }

    func handleYouTubeEvent(_ event: YouTubePlayerEvent) {
        guard var session = youtubeSession else { return }

        switch event.kind {
        case .ready:
            youtubeError = nil
            youtubeWebView?.evaluateJavaScript("window.couchTourSetVolume && window.couchTourSetVolume(\(Int((volume * 100).rounded())))", completionHandler: nil)
            let resolvedRef = YouTubeEmbed.resolvedPlaylistRef(for: session.ref, event: event)
            if resolvedRef != session.ref {
                session.ref = resolvedRef
                youtubeSession = session
            }
            applyYouTubeMetadata(event, ref: session.ref)
            updateNowPlayingInfo()

        case .stateChange:
            // YT.PlayerState: -1 unstarted, 0 ended, 1 playing, 2 paused, 3 buffering, 5 cued
            if let state = event.state {
                switch state {
                case 1:
                    isPlaying = true
                    isBuffering = false
                    youtubeError = nil
                case 2, 0, 5:
                    isPlaying = false
                    isBuffering = false
                case 3:
                    isBuffering = true
                default:
                    break
                }
            }
            let resolvedRef = YouTubeEmbed.resolvedPlaylistRef(for: session.ref, event: event)
            if resolvedRef != session.ref {
                session.ref = resolvedRef
                youtubeSession = session
            }
            applyYouTubeMetadata(event, ref: session.ref)
            saveYouTubeProgress(ref: session.ref, event: event, force: true)
            if event.state == 0, case .video(let vid) = session.ref {
                try? progressStore?.markFinished(key: youtubeQueueKey(vid))
            }
            updateNowPlayingInfo()

        case .timeUpdate:
            let resolvedRef = YouTubeEmbed.resolvedPlaylistRef(for: session.ref, event: event)
            if resolvedRef != session.ref {
                session.ref = resolvedRef
                youtubeSession = session
            }
            applyYouTubeMetadata(event, ref: session.ref)
            saveYouTubeProgress(ref: session.ref, event: event, force: false)
            updateNowPlayingElapsedTime()

        case .error:
            let code = event.errorCode ?? -1
            let message = YouTubeEmbed.errorMessage(for: code)
            youtubeError = message
            isPlaying = false
            isBuffering = false
            let isPlaylist: Bool
            if case .playlist = session.ref { isPlaylist = true } else { isPlaylist = false }
            if YouTubeEmbed.shouldSkipOnError(code, isPlaylist: isPlaylist) {
                youtubeWebView?.evaluateJavaScript("window.couchTourNext && window.couchTourNext()", completionHandler: nil)
            }
        }
    }

    private func applyYouTubeMetadata(_ event: YouTubePlayerEvent, ref: YouTubeRef) {
        currentIndex = max(0, event.playlistIndex)
        positionMs = max(0, Int64((event.currentTimeSeconds * 1000).rounded()))
        if event.durationSeconds > 0 {
            youtubeDurationMs = Int64((event.durationSeconds * 1000).rounded())
        }
        let newVideoId = event.videoId ?? youtubeVideo?.id ?? ""
        let fallbackTitle = youtubeVideo?.title ?? ""
        let newTitle = event.title ?? (fallbackTitle.isEmpty ? newVideoId : fallbackTitle)
        let newThumb: String?
        if !newVideoId.isEmpty {
            newThumb = YouTubeEmbed.thumbnailURL(for: newVideoId)
        } else {
            newThumb = youtubeVideo?.thumbnailURL
        }
        youtubeVideo = YouTubeVideo(
            id: newVideoId,
            title: newTitle,
            thumbnailURL: newThumb,
            channelId: ""
        )
        if !newVideoId.isEmpty, lastYouTubeArtVideoId != newVideoId {
            lastYouTubeArtVideoId = newVideoId
            artURL = newThumb
            loadArtwork(for: newThumb)
        }
    }

    private func saveYouTubeProgress(ref: YouTubeRef, event: YouTubePlayerEvent, force: Bool) {
        guard let progressStore,
              let update = YouTubeEmbed.youtubeProgressUpdate(for: ref, event: event) else { return }
        guard force || Date().timeIntervalSince(lastYouTubeSaveTime) >= 10 else { return }
        let isPlaylist: Bool
        if case .playlist = ref { isPlaylist = true } else { isPlaylist = false }
        let row = PlaybackProgress(
            queueKey: update.queueKey,
            title: update.title,
            subtitle: isPlaylist ? "YouTube Playlist" : "YouTube",
            artUrl: artURL,
            trackIndex: update.trackIndex,
            positionMs: update.positionMs,
            trackTitle: update.title,
            updatedAt: Int64(Date().timeIntervalSince1970 * 1000),
            finished: false,
            dismissed: false,
            artist: "YouTube"
        )
        do {
            try progressStore.put(row)
            lastYouTubeSaveTime = Date()
            if force, let syncSession {
                syncSession.requestDebouncedPush(progressStore)
            }
        } catch {
            NSLog("[Player] Failed to save YouTube progress: \(error)")
        }
    }

    /// Tears the local queue down without the show-finished side effects of a drained
    /// queue — used when leaving show playback for a different media kind.
    private func stopAudio() {
        listenBrainz?.trackEnded()
        lastNotifiedListenItem = nil
        queueGeneration += 1
        itemStatusObservations.removeAll()
        preparedItems.removeAll()
        preparingItems.removeAll()
        pendingReadyPlayback = nil
        pendingResumeMs = nil
        isBuffering = false
        queuePlayer.pause()
        queuePlayer.removeAllItems()
        gainStorageByItem.removeAll()
        levelingTask?.cancel()
        levelingTask = nil
        activeLevelingKey = nil
        sharedLevelingGain.reset()
        items.removeAll()
        tracks = []
        currentIndex = nil
        isPlaying = false
        positionMs = 0
    }

    private func loadArtwork(for urlString: String?) {
        artworkImage = nil
        guard let urlString, let url = URL(string: urlString) else {
            artworkLoadURL = nil
            return
        }
        artworkLoadURL = urlString
        Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = NSImage(data: data) else { return }
            await MainActor.run {
                guard let self, self.artworkLoadURL == urlString else { return }
                self.artworkImage = image
                self.updateNowPlayingInfo()
            }
        }
    }

    func togglePlayPause() {
        if youtubeSession != nil {
            if isPlaying {
                youtubeWebView?.evaluateJavaScript("window.couchTourPause && window.couchTourPause()", completionHandler: nil)
            } else {
                youtubeWebView?.evaluateJavaScript("window.couchTourPlay && window.couchTourPlay()", completionHandler: nil)
            }
            return
        }
        if isCasting {
            if isPlaying {
                castClient.pause()
            } else {
                castClient.play()
            }
        } else {
            if pendingReadyPlayback != nil {
                playWhenReady.toggle()
                isPlaying = playWhenReady
                isBuffering = playWhenReady
                updateNowPlayingElapsedTime()
                saveProgress(force: true)
                return
            }
            if queuePlayer.rate == 0 {
                queuePlayer.play()
            } else {
                isBuffering = false
                queuePlayer.pause()
            }
        }
    }

    /// Stream preference, defaulting to lossless when no settings are attached.
    var audioQuality: AudioQuality { playbackSettings?.audioQuality ?? .lossless }

    /// Whether `track` plays as FLAC under the current preference (drives the FLAC badge).
    func playsFlac(_ track: PlayableTrack?) -> Bool {
        guard let track else { return false }
        return audioQuality.playsFlac(flac: track.flacUrl, mp3: track.url)
    }

    func skipToNext() {
        if youtubeSession != nil {
            youtubeWebView?.evaluateJavaScript("window.couchTourNext && window.couchTourNext()", completionHandler: nil)
            return
        }
        if isCasting {
            guard let currentIndex, currentIndex < tracks.count - 1 else { return }
            seek(toTrack: currentIndex + 1)
        } else {
            queuePlayer.advanceToNextItem()
        }
    }

    func skipToPrevious() {
        if youtubeSession != nil {
            youtubeWebView?.evaluateJavaScript("window.couchTourPrevious && window.couchTourPrevious()", completionHandler: nil)
            return
        }
        guard let currentIndex, currentIndex > 0 else { return }
        seek(toTrack: currentIndex - 1)
    }

    func seek(toTrack index: Int) {
        guard tracks.indices.contains(index) else { return }
        if isCasting {
            currentIndex = index
            positionMs = 0
            if let track = currentTrack {
                castClient.load(track: track, show: show, queueKey: queueKey, resumePositionMs: 0)
            }
            updateNowPlayingInfo()
            notifyListenTrackStarted()
            saveProgress(force: true)
        } else {
            startQueue(tracks: tracks, startIndex: index)
        }
    }

    func seek(toMs ms: Int64) {
        positionMs = ms
        if youtubeSession != nil {
            let seconds = Double(max(0, ms)) / 1000.0
            youtubeWebView?.evaluateJavaScript("window.couchTourSeek && window.couchTourSeek(\(seconds))", completionHandler: nil)
            updateNowPlayingElapsedTime()
            return
        }
        if isCasting {
            castClient.seek(toMs: ms)
        } else if pendingReadyPlayback != nil {
            // A seek before AVPlayerItem is ready would be dropped. The ready callback
            // uses the latest requested position, including a scrub during loading.
            pendingResumeMs = ms
        } else {
            queuePlayer.seek(to: CMTime(value: ms + clipStartMs, timescale: 1000))
        }
        updateNowPlayingElapsedTime()
        saveProgress(force: true)
    }

    /// Offset of the current track's excerpt inside its file; 0 for whole tracks.
    private var clipStartMs: Int64 { currentTrack?.clipStartMs ?? 0 }

    func startQueue(
        tracks: [PlayableTrack],
        startIndex: Int,
        resumePositionMs: Int64 = 0,
        autoplay: Bool = true,
        isCastHandoff: Bool = false
    ) {
        guard tracks.indices.contains(startIndex) else { return }
        let filtered = filterPlaybackTracks(
            tracks: tracks,
            startIndex: startIndex,
            skipFiller: playbackSettings?.skipFiller ?? false
        )
        self.tracks = filtered.tracks
        queueGeneration += 1
        itemStatusObservations.removeAll()
        preparedItems.removeAll()
        preparingItems.removeAll()
        pendingReadyPlayback = nil
        // A paused load (sync refresh) must not start on its own, and a stale play-when-ready
        // from the previous queue must not leak into the new one.
        playWhenReady = autoplay
        isBuffering = autoplay && !isCasting
        queuePlayer.pause()
        queuePlayer.removeAllItems()
        // New queue → new items → new taps. Drop the old per-item gain state first.
        gainStorageByItem.removeAll()
        levelingTask?.cancel()
        levelingTask = nil
        activeLevelingKey = nil
        sharedLevelingGain.reset()
        items = filtered.tracks.map { track in
            let playURL = audioQuality.resolveURL(flac: track.flacUrl, mp3: track.url)
            let validURL = playURL.lowercased().hasPrefix("https://") ? playURL : "https://invalid.local/blocked"
            let remote = URL(string: validURL) ?? URL(string: "https://invalid.local/blocked")!
            let item = AVPlayerItem(url: audioCache?.localURL(for: remote) ?? remote)
            // Playlist excerpts (D30): start inside the file and end early.
            if let end = track.clipEndMs { item.forwardPlaybackEndTime = CMTime(value: end, timescale: 1000) }
            return item
        }
        currentIndex = filtered.startIndex
        positionMs = resumePositionMs
        pendingResumeMs = resumePositionMs
        let firstItem = items[filtered.startIndex]
        if filtered.tracks[filtered.startIndex].clipStartMs > 0 || resumePositionMs > 0 {
            pendingReadyPlayback = firstItem
            playWhenReady = autoplay
        }
        observeItemsReadyForClipStart(startIndex: filtered.startIndex)
        // Gapless off: queue only the current item; currentItemDidChange loads the next one
        // once this drains, so nothing is preloaded ahead of track end.
        let preloaded = (playbackSettings?.gapless ?? true) ? items[filtered.startIndex...] : items[filtered.startIndex...].prefix(1)
        for item in preloaded {
            queuePlayer.insert(item, after: nil)
        }
        scheduleGainTaps()
        scheduleLeveling()
        if pendingReadyPlayback == nil && autoplay { queuePlayer.play() }
        updateNowPlayingInfo()
        claimNowPlaying(playing: autoplay)
        lastNotifiedListenItem = ObjectIdentifier(firstItem)
        if !isCastHandoff {
            notifyListenTrackStarted()
        }
        // A paused refresh just mirrors another device's row; saving would restamp it as ours.
        if autoplay { saveProgress(force: true) }
    }

    // MARK: - Player observation

    private func observePlayer() {
        currentItemObservation = queuePlayer.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.currentItemDidChange() }
        }
        rateObservation = queuePlayer.observe(\.rate, options: [.new]) { [weak self] _, change in
            Task { @MainActor in
                guard let self, !self.isCasting else { return }
                let newRate = change.newValue ?? 0
                if newRate > 0 { self.isBuffering = false }
                let isPlaying = newRate > 0
                guard self.isPlaying != isPlaying else { return }
                self.isPlaying = isPlaying
                if isPlaying {
                    Diagnostics.playbackStart(show: self.show?.date, trackIndex: self.currentIndex)
                } else {
                    Diagnostics.playbackStop(show: self.show?.date, trackIndex: self.currentIndex, positionMs: self.positionMs)
                }
                self.updateNowPlayingElapsedTime()
                if isPlaying { self.claimNowPlaying(playing: true) }
                self.saveProgress(force: true)
            }
        }
        failureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main
        ) { [weak self] note in
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor in
                guard let self, !self.isCasting else { return }
                self.isBuffering = false
                Diagnostics.playbackError(show: self.show?.date, trackIndex: self.currentIndex, error: error)
            }
        }
        timeObserverToken = queuePlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            // A load failure never reaches the failed-to-play-to-end notification, so clear the
            // spinner here rather than leave it spinning forever.
            if let self, self.isBuffering, self.queuePlayer.currentItem?.status == .failed {
                self.isBuffering = false
            }
            guard let self, !self.isCasting, self.pendingReadyPlayback == nil,
                  time.isValid, !time.isIndefinite else { return }
            self.positionMs = max(Int64(time.seconds * 1000) - self.clipStartMs, 0)
            // AVQueuePlayer keeps firing this observer on its interval even while paused —
            // without this guard, a show left loaded-but-paused (e.g. overnight) got its local
            // progress row re-stamped with a fresh updatedAt every ~5s for no real change. The
            // next sync then saw that row as "changed" and pushed the stale position, clobbering
            // whatever a second device had actually advanced to (last-write-wins). Mirrors
            // Android's `if (active.isPlaying) saveNow()` gate in PlaybackService.kt.
            if self.isPlaying {
                self.saveProgress(force: false)
            }
        }
    }

    private func currentItemDidChange() {
        guard !isCasting else { return }
        guard let item = queuePlayer.currentItem,
              let index = items.firstIndex(where: { $0 === item }) else {
            if playbackSettings?.gapless == false, queuePlayer.currentItem == nil,
               let last = currentIndex, items.indices.contains(last + 1) {
                let nextItem = items[last + 1]
                if tracks[last + 1].clipStartMs > 0 && !preparedItems.contains(ObjectIdentifier(nextItem)) {
                    pendingReadyPlayback = nextItem
                    pendingResumeMs = 0
                    playWhenReady = true
                }
                queuePlayer.insert(nextItem, after: nil)
                if pendingReadyPlayback == nil { queuePlayer.play() }
                return
            }
            recorder.markFinished(queueKey: queueKey)
            if let syncSession, let progressStore {
                syncSession.requestDebouncedPush(progressStore)
            }
            currentIndex = nil
            isPlaying = false
            isBuffering = false
            listenBrainz?.trackEnded()
            lastNotifiedListenItem = nil
            showDidEnd()
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }
        if let pendingReadyPlayback, pendingReadyPlayback !== item {
            self.pendingReadyPlayback = nil
        }
        if tracks[index].clipStartMs > 0 && !preparedItems.contains(ObjectIdentifier(item)) {
            queuePlayer.pause()
            if pendingReadyPlayback !== item {
                pendingReadyPlayback = item
                pendingResumeMs = 0
                playWhenReady = true
            }
        }
        currentIndex = index
        scheduleLeveling()
        positionMs = pendingReadyPlayback === item ? (pendingResumeMs ?? 0) : 0
        updateNowPlayingInfo()
        let itemId = ObjectIdentifier(item)
        if lastNotifiedListenItem != itemId {
            lastNotifiedListenItem = itemId
            notifyListenTrackStarted()
        }
        saveProgress(force: true)
    }

    private func observeItemsReadyForClipStart(startIndex: Int) {
        let generation = queueGeneration
        for (index, item) in items.enumerated() where tracks[index].clipStartMs > 0 ||
            (index == startIndex && (pendingResumeMs ?? 0) > 0) {
            let observation = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
                guard observedItem.status == .readyToPlay else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.queueGeneration == generation else { return }
                    self.prepareItemAtClipStart(observedItem, index: index, generation: generation)
                }
            }
            itemStatusObservations.append(observation)
        }
    }

    private func prepareItemAtClipStart(_ item: AVPlayerItem, index: Int, generation: Int) {
        guard queueGeneration == generation, items.indices.contains(index), items[index] === item else { return }
        let id = ObjectIdentifier(item)
        guard !preparedItems.contains(id), !preparingItems.contains(id) else { return }

        let resumeMs = pendingReadyPlayback === item ? (pendingResumeMs ?? 0) : 0
        let targetMs = tracks[index].clipStartMs + resumeMs
        preparingItems.insert(id)
        item.seek(to: CMTime(value: targetMs, timescale: 1000)) { [weak self, weak item] finished in
            Task { @MainActor [weak self, weak item] in
                guard let self, let item, self.queueGeneration == generation else { return }
                self.preparingItems.remove(id)
                guard finished else { return }
                // A scrub while the first seek was pending must win before playback starts.
                if self.pendingReadyPlayback === item, self.pendingResumeMs != resumeMs {
                    self.prepareItemAtClipStart(item, index: index, generation: generation)
                    return
                }
                self.preparedItems.insert(id)
                if self.pendingReadyPlayback === item {
                    self.pendingReadyPlayback = nil
                    self.pendingResumeMs = nil
                    self.positionMs = resumeMs
                    self.updateNowPlayingElapsedTime()
                    self.saveProgress(force: true)
                    if self.playWhenReady && !self.isCasting { self.queuePlayer.play() }
                }
            }
        }
    }

    private func saveProgress(force: Bool) {
        listenBrainz?.tick(isPlaying: isPlaying)
        let didSave = recorder.saveTick(
            queueKey: queueKey, show: show, track: currentTrack, trackIndex: currentIndex,
            positionMs: positionMs, artURL: artURL, force: force
        )
        if didSave && force, let syncSession, let progressStore {
            syncSession.requestDebouncedPush(progressStore)
        }
        if didSave && force { onProgressForceSaved?() }
    }

    private func notifyListenTrackStarted() {
        guard let listenBrainz else { return }
        guard let track = currentTrack else {
            listenBrainz.trackEnded()
            return
        }
        let backend = show?.artist.backend ?? (queueKey?.hasPrefix("relisten:") == true ? .relisten : .phishin)
        let source = backend == .relisten ? "relisten" : "phish.in"
        let trackId = queueKey.map { "\($0):\(track.id)" } ?? track.id
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        listenBrainz.trackStarted(ListenTrackInfo(
            id: trackId,
            artistName: track.artist ?? show?.artist.name ?? "Phish",
            trackName: track.title,
            showDate: track.showDate ?? show?.date,
            venue: track.venueName ?? show?.venue,
            source: source,
            durationMs: track.durationMs > 0 ? track.durationMs : nil,
            trackNumber: track.position > 0 ? track.position : nil,
            musicServiceName: source,
            clientVersion: version
        ))
    }

    // MARK: - Now Playing / media keys

    private func configureSpaceKeyMonitor() {
        spaceKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard SpacePlaybackHotkey.shouldHandle(event, firstResponder: NSApp.keyWindow?.firstResponder)
            else { return event }
            if !event.isARepeat {
                Task { @MainActor in self?.togglePlayPause() }
            }
            return nil
        }
    }

    private func claimNowPlaying(playing: Bool? = nil) {
        let center = MPNowPlayingInfoCenter.default()
        if let playing {
            center.playbackState = playing ? .playing : .paused
        } else {
            applyPlaybackState()
        }
    }

    private func applyPlaybackState() {
        let center = MPNowPlayingInfoCenter.default()
        if currentTrack == nil && youtubeSession == nil {
            center.playbackState = .stopped
        } else if isPlaying {
            center.playbackState = .playing
        } else {
            center.playbackState = .paused
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.youtubeSession != nil {
                    self.youtubeWebView?.evaluateJavaScript("window.couchTourPlay && window.couchTourPlay()", completionHandler: nil)
                } else if self.isCasting {
                    self.castClient.play()
                } else if self.pendingReadyPlayback != nil {
                    self.playWhenReady = true
                    self.isPlaying = true
                    self.updateNowPlayingElapsedTime()
                } else {
                    self.queuePlayer.play()
                }
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.youtubeSession != nil {
                    self.youtubeWebView?.evaluateJavaScript("window.couchTourPause && window.couchTourPause()", completionHandler: nil)
                } else if self.isCasting {
                    self.castClient.pause()
                } else if self.pendingReadyPlayback != nil {
                    self.playWhenReady = false
                    self.isPlaying = false
                    self.updateNowPlayingElapsedTime()
                } else {
                    self.queuePlayer.pause()
                }
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skipToNext() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.skipToPrevious() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(toMs: Int64(event.positionTime * 1000)) }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        if let ytVideo = youtubeVideo, youtubeSession != nil {
            var info: [String: Any] = [:]
            info[MPMediaItemPropertyTitle] = ytVideo.title.isEmpty ? "YouTube" : ytVideo.title
            info[MPMediaItemPropertyArtist] = "YouTube"
            if youtubeDurationMs > 0 {
                info[MPMediaItemPropertyPlaybackDuration] = Double(youtubeDurationMs) / 1000
            }
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(positionMs) / 1000
            info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
            if let artworkImage {
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artworkImage.size) { _ in artworkImage }
            }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            applyPlaybackState()
            return
        }
        guard let track = currentTrack, let show else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = track.title
        info[MPMediaItemPropertyArtist] = track.artist ?? show.artist.name
        info[MPMediaItemPropertyAlbumTitle] = albumTitle(for: track, show: show)
        info[MPMediaItemPropertyPlaybackDuration] = Double(track.durationMs) / 1000
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(positionMs) / 1000
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        if let artworkImage {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artworkImage.size) { _ in artworkImage }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        applyPlaybackState()
    }

    private func updateNowPlayingElapsedTime() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(positionMs) / 1000
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        applyPlaybackState()
    }

    private func albumTitle(for track: PlayableTrack, show: ShowSummary) -> String {
        let fromTrack = [track.showDate, track.venueName].compactMap { $0 }.joined(separator: " · ")
        if !fromTrack.isEmpty { return fromTrack }
        return "\(show.date) · \(show.where_)"
    }

    // MARK: - Volume leveling (#268)

    /// Queue items from the playhead onward — the ones actually inserted into
    /// `queuePlayer` (playback can start mid-show; see `items`).
    private var liveItems: [AVPlayerItem] {
        guard let currentIndex, items.indices.contains(currentIndex) else { return [] }
        return Array(items[currentIndex...])
    }

    /// Reacts to the Settings toggle. Turning it on attaches taps and kicks off a
    /// measurement (cache hit returns near-instantly); turning it off drops every tap
    /// back to unity gain but leaves them attached — re-enabling on the same queue
    /// then needs no new tap setup, just the cached measurement.
    private func levelVolumeDidChange(_ enabled: Bool) {
        guard !isCasting else { return }
        levelingTask?.cancel()
        levelingTask = nil
        activeLevelingKey = nil
        sharedLevelingGain.reset()
        for storage in gainStorageByItem.values { storage.gain = 1.0 }
        if enabled {
            scheduleGainTaps()
            scheduleLeveling()
        }
    }

    /// Clears all cached loudness measurements from the database, cancels any
    /// in-flight background measurement, and resets active gain to unity (#269).
    public func clearMeasuredLoudness() {
        levelingTask?.cancel()
        levelingTask = nil
        activeLevelingKey = nil
        sharedLevelingGain.reset()
        for storage in gainStorageByItem.values { storage.gain = 1.0 }
        Task { [weak self] in
            guard let self else { return }
            if let measurer = self.loudnessMeasurer {
                try? await measurer.clearAll()
            } else {
                try? self.progressStore?.clearAllSourceLoudness()
            }
        }
    }

    private func scheduleGainTaps() {
        guard playbackSettings?.levelVolume == true, !isCasting else { return }
        for item in liveItems {
            attachGainTap(to: item)
        }
    }

    /// Runs the decode-ahead measurement in the background and applies the resulting
    /// gain in place. One task per source key: a newer `startQueue` cancels the stale
    /// task, and a completed measurement whose source has since changed is discarded
    /// (its cached `SourceLoudness` still benefits the next play of that source).
    private func scheduleLeveling() {
        guard let settings = playbackSettings, settings.levelVolume else { return }
        guard !isCasting else { return }
        guard let measurer = loudnessMeasurer else { return }
        if isPerTrackQueue {
            schedulePerTrackLeveling(measurer: measurer)
            return
        }
        let key = currentTrack?.levelingKey
        if let key, key == activeLevelingKey { return }
        levelingTask?.cancel()
        levelingTask = nil
        activeLevelingKey = key
        sharedLevelingGain.reset()
        for storage in gainStorageByItem.values { storage.gain = 1.0 }
        guard let key else { return }
        let matchingTracks = tracks.filter { $0.levelingKey == key }
        let gate = startupGate
        levelingTask = Task { [weak self] in
            await gate?.wait()
            guard !Task.isCancelled else { return }
            let row = await measurer.measure(key: key, tracks: matchingTracks)
            guard let row, !Task.isCancelled else { return }
            guard let self,
                  self.currentTrack?.levelingKey == key,
                  self.activeLevelingKey == key else { return }
            // `measure` returning nil (segments unfetchable / decode failure) means no
            // trustworthy loudness — stay at 0 dB rather than guess.
            self.applyLevelingGainDb(levelingGainDb(lufs: row.lufs, peakDbfs: row.peakDb))
        }
    }

    /// M3U / archive.org queues can mix tracks from many sources, so one shared gain is the
    /// wrong model (#1023): each track is measured under its own key and its gain goes only
    /// to that item's tap. Unmeasured items stay at unity. Only the playing item and the
    /// preloaded next one are measured; `currentItemDidChange` re-runs this as playback moves.
    private var isPerTrackQueue: Bool {
        guard let first = tracks.first else { return false }
        return isPerTrackLevelingKey(levelingKey(queueKey: queueKey, track: first))
    }

    private func schedulePerTrackLeveling(measurer: LoudnessMeasurer) {
        guard let start = currentIndex, tracks.indices.contains(start) else { return }
        let generation = queueGeneration
        let targets: [(index: Int, itemID: ObjectIdentifier, key: String, track: PlayableTrack)] =
            [start, start + 1].compactMap { i in
                guard tracks.indices.contains(i), items.indices.contains(i),
                      let key = levelingKey(queueKey: queueKey, track: tracks[i]) else { return nil }
                return (i, ObjectIdentifier(items[i]), key, tracks[i])
            }
        levelingTask?.cancel()
        let gate = startupGate
        levelingTask = Task { [weak self] in
            await gate?.wait()
            for target in targets {
                guard !Task.isCancelled else { return }
                let row = await measurer.measure(key: target.key, tracks: [target.track])
                guard let row, !Task.isCancelled, let self else { continue }
                // Drop results whose queue/item is gone or whose key no longer matches.
                guard self.queueGeneration == generation,
                      self.tracks.indices.contains(target.index),
                      levelingKey(queueKey: self.queueKey, track: self.tracks[target.index]) == target.key,
                      let storage = self.gainStorageByItem[target.itemID] else { continue }
                let db = levelingGainDb(lufs: row.lufs, peakDbfs: row.peakDb)
                storage.gain = Float(pow(10.0, db / 20.0))
            }
        }
    }

    func applyLevelingGainDb(_ db: Double) {
        sharedLevelingGain.apply(db: db)
        let linear = sharedLevelingGain.linear
        for storage in gainStorageByItem.values { storage.gain = linear }
    }

    /// Registers `item` for a tap and resolves its audio track asynchronously. The
    /// storage is registered up front so a Settings toggle or a completed measurement
    /// mid-load is not lost; a queue teardown between registration and track load is
    /// detected by identity and abandons the tap.
    private func attachGainTap(to item: AVPlayerItem) {
        let itemID = ObjectIdentifier(item)
        guard gainStorageByItem[itemID] == nil else { return }
        let storage = GainTapStorage(gain: isPerTrackQueue ? 1.0 : sharedLevelingGain.linear)
        gainStorageByItem[itemID] = storage
        Task { [weak self] in
            guard let self else { return }
            guard self.gainStorageByItem[itemID] === storage else { return }
            let audioTracks: [AVAssetTrack]
            do {
                audioTracks = try await item.asset.loadTracks(withMediaType: .audio)
            } catch {
                return
            }
            guard let audioTrack = audioTracks.first,
                  self.gainStorageByItem[itemID] === storage else { return }
            self.installGainTap(storage: storage, audioTrack: audioTrack, on: item)
        }
    }

    private func installGainTap(storage: GainTapStorage, audioTrack: AVAssetTrack, on item: AVPlayerItem) {
        let storageUnmanaged = Unmanaged.passRetained(storage)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: storageUnmanaged.toOpaque(),
            init: nil,
            finalize: gainTapFinalize,
            prepare: nil,
            unprepare: nil,
            process: gainTapProcess
        )
        let tap: MTAudioProcessingTap?
        let status: OSStatus
        #if compiler(>=6.4)
        var tapOut: MTAudioProcessingTap?
        status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tapOut
        )
        tap = tapOut
        #else
        var tapOut: Unmanaged<MTAudioProcessingTap>?
        status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tapOut
        )
        tap = tapOut?.takeRetainedValue()
        #endif
        guard status == noErr, let tap else {
            storageUnmanaged.release()
            return
        }
        let parameters = AVMutableAudioMixInputParameters(track: audioTrack)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
    }
}

struct YouTubePlaybackSession: Equatable {
    let id: UUID
    var ref: YouTubeRef
    let startIndex: Int
    let startSeconds: Double
}
