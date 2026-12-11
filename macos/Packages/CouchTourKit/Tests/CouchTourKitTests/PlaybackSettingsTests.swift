import Combine
import CouchTourKit
import XCTest

@MainActor
final class PlaybackSettingsTests: XCTestCase {

    private var defaults: UserDefaults!
    /// Unique per test: `swift test --parallel` runs tests concurrently, and a fixed suite
    /// name made them clobber each other's stored values.
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "dev.mike.couchtour.PlaybackSettingsTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testDefaultsAreFalse() {
        let settings = PlaybackSettings(defaults: defaults)
        XCTAssertFalse(settings.skipFiller)
        XCTAssertFalse(settings.levelVolume)
    }

    func testLevelVolumePersistsAcrossInstances() {
        let settings = PlaybackSettings(defaults: defaults)
        settings.levelVolume = true
        XCTAssertTrue(settings.levelVolume)

        let reloaded = PlaybackSettings(defaults: defaults)
        XCTAssertTrue(reloaded.levelVolume)

        settings.levelVolume = false
        let reloaded2 = PlaybackSettings(defaults: defaults)
        XCTAssertFalse(reloaded2.levelVolume)
    }

    func testSkipFillerPersistsAcrossInstances() {
        let settings = PlaybackSettings(defaults: defaults)
        settings.skipFiller = true
        XCTAssertTrue(settings.skipFiller)

        let reloaded = PlaybackSettings(defaults: defaults)
        XCTAssertTrue(reloaded.skipFiller)
    }

    func testClearMeasuredLoudnessEmitsEvent() {
        let settings = PlaybackSettings(defaults: defaults)
        let expectation = expectation(description: "clearCacheSubject received event")

        var cancellables = Set<AnyCancellable>()
        settings.clearCacheSubject.sink {
            expectation.fulfill()
        }.store(in: &cancellables)

        settings.clearMeasuredLoudness()

        wait(for: [expectation], timeout: 1.0)
    }

    func testAudioQualityAndGaplessDefaults() {
        let settings = PlaybackSettings(defaults: defaults)
        XCTAssertEqual(settings.audioQuality, .lossless)
        XCTAssertTrue(settings.gapless)
    }

    func testAudioQualityAndGaplessPersistAcrossInstances() {
        let settings = PlaybackSettings(defaults: defaults)
        settings.audioQuality = .compressed
        settings.gapless = false
        XCTAssertEqual(defaults.string(forKey: "audio_quality"), "compressed")
        let reloaded = PlaybackSettings(defaults: defaults)
        XCTAssertEqual(reloaded.audioQuality, .compressed)
        XCTAssertFalse(reloaded.gapless)
    }

    func testUnknownStoredQualityFallsBackToLossless() {
        defaults.set("opus", forKey: "audio_quality")
        XCTAssertEqual(PlaybackSettings(defaults: defaults).audioQuality, .lossless)
    }

    func testResolveURLHonorsQualityWithFallback() {
        XCTAssertEqual(AudioQuality.lossless.resolveURL(flac: "f", mp3: "m"), "f")
        XCTAssertEqual(AudioQuality.lossless.resolveURL(flac: nil, mp3: "m"), "m")
        XCTAssertEqual(AudioQuality.compressed.resolveURL(flac: "f", mp3: "m"), "m")
        XCTAssertEqual(AudioQuality.compressed.resolveURL(flac: "f", mp3: ""), "f")
        XCTAssertFalse(AudioQuality.compressed.playsFlac(flac: "f", mp3: "m"))
        XCTAssertTrue(AudioQuality.lossless.playsFlac(flac: "f", mp3: "m"))
    }

    /// #1079: archive.org items and M3U entries carry their only stream in `url`, with no
    /// separate `flacUrl`, so the codec pill has to read the stream that will actually play.
    func testPlaysFlacReadsTheResolvedStreamForSingleUrlTracks() {
        let flac = "https://archive.org/download/ph1997-11-22/ph97-11-22d1t01.flac"
        let mp3 = "https://archive.org/download/ph1997-11-22/ph97-11-22d1t01.mp3"
        for quality in AudioQuality.allCases {
            XCTAssertTrue(quality.playsFlac(flac: nil, mp3: flac), "\(quality) FLAC-only url")
            XCTAssertTrue(quality.playsFlac(flac: "", mp3: flac.uppercased()), "\(quality) upper-case extension")
            XCTAssertTrue(quality.playsFlac(flac: nil, mp3: flac + "?download=1"), "\(quality) query string")
            XCTAssertFalse(quality.playsFlac(flac: nil, mp3: mp3), "\(quality) MP3-only url")
        }
        // A FLAC tape played as MP3 under the compressed preference still reads MP3.
        XCTAssertFalse(AudioQuality.compressed.playsFlac(flac: flac, mp3: mp3))
        XCTAssertTrue(AudioQuality.lossless.playsFlac(flac: flac, mp3: mp3))
    }

    func testPlaysFlacForParsedM3uEntries() {
        let result = parseM3u("""
        #EXTM3U
        #EXTINF:300,Tweezer
        https://example.com/a/tweezer.flac
        #EXTINF:200,Reprise
        https://example.com/a/reprise.mp3
        """)
        XCTAssertEqual(result.entries.count, 2)
        let codecs = result.entries.map { AudioQuality.lossless.playsFlac(flac: $0.flacUrl, mp3: $0.url) }
        XCTAssertEqual(codecs, [true, false])
    }

    func testIncludeDiagnosticsDefaultsOnAndPersists() {
        let defaults = UserDefaults(suiteName: "include-diagnostics-\(UUID().uuidString)")!
        let settings = PlaybackSettings(defaults: defaults)
        XCTAssertTrue(settings.includeDiagnostics)
        settings.includeDiagnostics = false
        XCTAssertFalse(PlaybackSettings(defaults: defaults).includeDiagnostics)
    }
}
