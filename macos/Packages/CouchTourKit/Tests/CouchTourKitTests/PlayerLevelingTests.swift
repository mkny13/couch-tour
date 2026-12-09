import XCTest
@testable import CouchTourKit

/// Covers the shared-gain rule `Player` uses for non-per-track queues (#1025): a fresh
/// queue plays at unity until its own measurement lands, never at the previous show's gain.
final class PlayerLevelingTests: XCTestCase {

    private func linear(_ db: Double) -> Float { Float(pow(10.0, db / 20.0)) }

    func testStartsAtUnity() {
        XCTAssertEqual(SharedLevelingGain().linear, 1.0)
    }

    func testKeyedQueueToUnkeyedQueueReturnsToUnity() {
        var gain = SharedLevelingGain()
        gain.apply(db: 9)
        XCTAssertEqual(gain.linear, linear(9), accuracy: 1e-5)
        // Unkeyed queue: scheduleLeveling returns early, so only the reset can fix it.
        gain.reset()
        XCTAssertEqual(gain.linear, 1.0)
    }

    func testKeyedAToKeyedBCacheMissStaysUnityUntilBMeasured() {
        var gain = SharedLevelingGain()
        gain.apply(db: -7)
        gain.reset()
        XCTAssertEqual(gain.linear, 1.0, "taps attached during B's measurement must start at 0 dB")
        gain.apply(db: 4)
        XCTAssertEqual(gain.linear, linear(4), accuracy: 1e-5)
    }
}
