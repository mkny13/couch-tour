import XCTest
@testable import CouchTour
import CouchTourKit
import Network

/// Verifies `CastDiscovery` requests Bonjour TXT records so Google Home-assigned
/// device and speaker group names surface in the Cast list instead of raw
/// Bonjour service/model names (#1055).
@MainActor
final class CastDiscoveryTests: XCTestCase {

    func testStartDiscoveryConfiguresBonjourWithTXTRecord() throws {
        var capturedDescriptor: NWBrowser.Descriptor?
        let discovery = CastDiscovery(makeBrowser: { descriptor, _ in
            capturedDescriptor = descriptor
            return NWBrowser(for: descriptor, using: NWParameters())
        })

        discovery.startDiscovery()
        discovery.stopDiscovery()

        let descriptor = try XCTUnwrap(capturedDescriptor)
        // `NWBrowser.Descriptor` is a non-Equatable enum, so distinguish the
        // `bonjour` and `bonjourWithTXTRecord` cases via their associated-value
        // label, which is part of the public API surface.
        let caseLabel = Mirror(reflecting: descriptor).children.first?.label
        XCTAssertEqual(caseLabel, "bonjourWithTXTRecord")
    }
}
