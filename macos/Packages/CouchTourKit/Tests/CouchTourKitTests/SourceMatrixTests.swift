import XCTest
@testable import CouchTourKit

/// Parameterized multi-source matrix gate (#1231, from audit #1225).
///
/// Exercises all 5 queue/track source combinations (`phish.in`, `relisten`, `archive:`, `m3u:`,
/// and mixed-backend `local-playlist:`) across like-target routing, leveling-key isolation, and
/// Now Playing route/title resolution so non-default sources cannot silently fall through.
@MainActor
final class SourceMatrixTests: XCTestCase {

    private struct MatrixCase {
        let name: String
        let queueKey: String
        let show: ShowSummary
        let track: PlayableTrack
        let recordingId: String?
        let expectedLikeTarget: LikeTarget
        let expectedLikeKey: String?
        let expectedLevelingKey: String
        let expectPerTrackLeveling: Bool
        let expectedCrumbTitle: String
    }

    private var suite: String!
    private var defaults: UserDefaults!
    private var externalSources: ExternalSourcesStore!

    private let m3uUrl = "https://example.com/mix.m3u"
    private let archiveId = "stnickspicks2024.flac16"

    override func setUp() {
        suite = "SourceMatrixTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        externalSources = ExternalSourcesStore(defaults: defaults)
        _ = externalSources.upsert(.archive(archiveId), title: "St. Nick's Picks", now: 100)
        _ = externalSources.upsert(.m3u(m3uUrl), title: "Road Mix", now: 200)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private func buildMatrix() -> [MatrixCase] {
        let m3uKey = m3uQueueKey(playlistURL: m3uUrl)
        let gdArtist = ArtistRef(backend: .relisten, id: "grateful-dead", name: "Grateful Dead")
        let relistenRec = RecordingId(artistSlug: "grateful-dead", date: "1977-05-08", sourceId: "gd77-05-08.sbd")
        let syntheticLocalShow = ShowSummary(
            artist: ArtistRef(backend: .phishin, id: "local:road-trip", name: "Road Trip"),
            date: "2 tracks"
        )
        let localRelistenRec = RecordingId(artistSlug: "grateful-dead", date: "1969-02-27", sourceId: "gd69-02-27.sbd")

        return [
            MatrixCase(
                name: "phish.in",
                queueKey: showQueueKey("2023-07-14"),
                show: ShowSummary(artist: PHISH, date: "2023-07-14", venue: "Alpharetta"),
                track: PlayableTrack(
                    id: "12345",
                    title: "Tweezer",
                    durationMs: 600_000,
                    url: "https://phish.in/tweezer.mp3",
                    showDate: "2023-07-14"
                ),
                recordingId: nil,
                expectedLikeTarget: .phishIn,
                expectedLikeKey: nil,
                expectedLevelingKey: "show:2023-07-14",
                expectPerTrackLeveling: false,
                expectedCrumbTitle: "2023-07-14"
            ),
            MatrixCase(
                name: "relisten",
                queueKey: recordingQueueKey("grateful-dead", "1977-05-08", "gd77-05-08.sbd"),
                show: ShowSummary(artist: gdArtist, date: "1977-05-08", venue: "Barton Hall"),
                track: PlayableTrack(
                    id: "6f1c9a2e-0000-4000-8000-000000000001",
                    title: "Scarlet Begonias",
                    durationMs: 540_000,
                    url: "https://relisten.net/scarlet.mp3",
                    showDate: "1977-05-08",
                    recordingId: relistenRec
                ),
                recordingId: "gd77-05-08.sbd",
                expectedLikeTarget: .relisten,
                expectedLikeKey: nil,
                expectedLevelingKey: "relisten:grateful-dead/1977-05-08/gd77-05-08.sbd",
                expectPerTrackLeveling: false,
                expectedCrumbTitle: "1977-05-08"
            ),
            MatrixCase(
                name: "archive:",
                queueKey: "archive:\(archiveId)",
                show: ShowSummary(artist: ArtistRef(backend: .phishin, id: "", name: "St. Nick's Picks"), date: ""),
                track: PlayableTrack(
                    id: "stnickspicks2024s1t04.mp3",
                    title: "Track 1",
                    position: 0,
                    durationMs: 240_000,
                    url: "https://archive.org/download/\(archiveId)/stnickspicks2024s1t04.mp3"
                ),
                recordingId: nil,
                expectedLikeTarget: .external,
                expectedLikeKey: "archive:\(archiveId)/stnickspicks2024s1t04.mp3",
                expectedLevelingKey: "archive:\(archiveId)/stnickspicks2024s1t04.mp3",
                expectPerTrackLeveling: true,
                expectedCrumbTitle: "St. Nick's Picks"
            ),
            MatrixCase(
                name: "m3u:",
                queueKey: m3uKey,
                show: ShowSummary(artist: ArtistRef(backend: .phishin, id: "", name: "Road Mix"), date: ""),
                track: PlayableTrack(
                    id: "0",
                    title: "Track 0",
                    position: 0,
                    durationMs: 210_000,
                    url: "https://example.com/0.mp3"
                ),
                recordingId: nil,
                expectedLikeTarget: .external,
                expectedLikeKey: "\(m3uKey)/0",
                expectedLevelingKey: "\(m3uKey)/0",
                expectPerTrackLeveling: true,
                expectedCrumbTitle: "Road Mix"
            ),
            MatrixCase(
                name: "local-playlist: (phishin track)",
                queueKey: localPlaylistQueueKey("road-trip"),
                show: syntheticLocalShow,
                track: PlayableTrack(
                    id: "98765",
                    title: "Ghost",
                    durationMs: 480_000,
                    url: "https://phish.in/ghost.mp3",
                    showDate: "1997-11-17"
                ),
                recordingId: nil,
                expectedLikeTarget: .phishIn,
                expectedLikeKey: nil,
                expectedLevelingKey: "show:1997-11-17",
                expectPerTrackLeveling: false,
                expectedCrumbTitle: "1997-11-17"
            ),
            MatrixCase(
                name: "local-playlist: (relisten track)",
                queueKey: localPlaylistQueueKey("road-trip"),
                show: syntheticLocalShow,
                track: PlayableTrack(
                    id: "a1b2c3d4-0000-4000-8000-000000000002",
                    title: "Dark Star",
                    durationMs: 720_000,
                    url: "https://relisten.net/darkstar.mp3",
                    showDate: "1969-02-27",
                    recordingId: localRelistenRec
                ),
                recordingId: nil,
                expectedLikeTarget: .relisten,
                expectedLikeKey: nil,
                expectedLevelingKey: "relisten:grateful-dead/1969-02-27/gd69-02-27.sbd",
                expectPerTrackLeveling: false,
                expectedCrumbTitle: "1969-02-27"
            ),
        ]
    }

    func testLikeTargetAndPlayerLikeInfoAcrossAllFiveSources() {
        for entry in buildMatrix() {
            let target = likeTargetFor(
                backend: entry.show.artist.backend,
                trackId: entry.track.id,
                queueKey: entry.queueKey,
                recordingId: entry.track.recordingId
            )
            XCTAssertNotEqual(.none, target, "\(entry.name): must not fall back to .none")
            XCTAssertEqual(entry.expectedLikeTarget, target, "\(entry.name): likeTargetFor mismatch")

            let info = playerLikeInfo(
                show: entry.show,
                track: entry.track,
                queueKey: entry.queueKey,
                recordingId: entry.recordingId,
                externalSources: externalSources
            )
            XCTAssertEqual(entry.expectedLikeTarget, info.target, "\(entry.name): playerLikeInfo target mismatch")
            XCTAssertEqual(entry.expectedLikeKey, info.likeKey, "\(entry.name): playerLikeInfo likeKey mismatch")
            if entry.expectedLikeTarget == .external {
                XCTAssertFalse(info.likeKey?.isEmpty ?? true, "\(entry.name): external likeKey must be non-empty")
            }
        }
    }

    func testLevelingKeyIsolationAcrossAllFiveSources() {
        let matrix = buildMatrix()
        var resolvedKeys: [String] = []

        for entry in matrix {
            let key = levelingKey(queueKey: entry.queueKey, track: entry.track)
            XCTAssertNotNil(key, "\(entry.name): levelingKey must not be nil")
            XCTAssertFalse(key?.isEmpty ?? true, "\(entry.name): levelingKey must not be empty")
            XCTAssertEqual(entry.expectedLevelingKey, key, "\(entry.name): levelingKey mismatch")
            XCTAssertEqual(
                entry.expectPerTrackLeveling,
                isPerTrackLevelingKey(key),
                "\(entry.name): isPerTrackLevelingKey mismatch"
            )
            if let key {
                resolvedKeys.append(key)
            }
        }

        XCTAssertEqual(
            matrix.count,
            Set(resolvedKeys).count,
            "All 5 source combinations (including both backends in local-playlist) must produce distinct leveling keys"
        )
    }

    func testNowPlayingDestinationAndTitleResolutionAcrossAllFiveSources() {
        let gdArtist = ArtistRef(backend: .relisten, id: "grateful-dead", name: "Grateful Dead")
        for entry in buildMatrix() {
            let parsed = parseQueueKey(entry.queueKey)
            XCTAssertNotNil(parsed, "\(entry.name): parseQueueKey must not return nil")

            let destination: PlayerBarDestination
            switch parsed?.kind {
            case .archive, .m3u:
                let ref = externalSourceRef(forQueueKey: entry.queueKey, externalSources: externalSources)
                XCTAssertNotNil(ref, "\(entry.name): externalSourceRef must not return nil")
                destination = .externalSource(ref!, title: entry.expectedCrumbTitle)
            case .localPlaylist:
                let playlistRoute = Route.localPlaylist(
                    LocalPlaylist(id: "road-trip", name: "Road Trip", trackCount: 2, createdAt: 1, updatedAt: 1)
                )
                XCTAssertEqual("Road Trip", playlistRoute.crumbTitle)
                let trackShow = if let rec = entry.track.recordingId {
                    ShowSummary(artist: gdArtist, date: rec.date)
                } else {
                    ShowSummary(artist: PHISH, date: entry.track.showDate ?? "")
                }
                destination = .show(trackShow)
            case .show, .recording:
                destination = .show(entry.show)
            default:
                XCTFail("\(entry.name): unexpected queue kind \(String(describing: parsed?.kind))")
                continue
            }

            let resolvedRoutes = routes(for: destination)
            XCTAssertFalse(resolvedRoutes.isEmpty, "\(entry.name): routes(for:) must not be empty")
            let title = resolvedRoutes.last?.crumbTitle ?? ""
            XCTAssertFalse(title.isEmpty, "\(entry.name): Route.crumbTitle must not be empty")
            XCTAssertEqual(entry.expectedCrumbTitle, title, "\(entry.name): Route.crumbTitle mismatch")
        }
    }
}
