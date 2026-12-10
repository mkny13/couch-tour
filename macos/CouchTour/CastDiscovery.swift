import CouchTourKit
import Foundation
import Network

/// Discovers Google Cast devices on the local network using Bonjour mDNS (`_googlecast._tcp`).
@MainActor
public final class CastDiscovery: ObservableObject {
    @Published public private(set) var devices: [CastDevice] = []

    private var browser: NWBrowser?
    private var isBrowsing = false

    /// Bonjour service type for Google Cast devices and speaker groups.
    internal static let castServiceType = "_googlecast._tcp"
    internal static let castDomain = "local."

    /// Creates the browse descriptor used for discovery. Uses `bonjourWithTXTRecord`
    /// so the browser requests Bonjour TXT records (`fn`, `md`, `id`) carrying the
    /// Google Home-assigned friendly/group names. Internal for testing.
    internal static func makeCastBrowserDescriptor() -> NWBrowser.Descriptor {
        NWBrowser.Descriptor.bonjourWithTXTRecord(type: castServiceType, domain: castDomain)
    }

    /// Injects the browser constructor so tests can observe which descriptor
    /// `startDiscovery` configures without touching the network.
    private var makeBrowser: (NWBrowser.Descriptor, NWParameters) -> NWBrowser = {
        NWBrowser(for: $0, using: $1)
    }

    public init() {}

    internal init(makeBrowser: @escaping (NWBrowser.Descriptor, NWParameters) -> NWBrowser) {
        self.makeBrowser = makeBrowser
    }

    public func startDiscovery() {
        guard !isBrowsing else { return }
        isBrowsing = true

        let descriptor = Self.makeCastBrowserDescriptor()
        let parameters = NWParameters()
        parameters.includePeerToPeer = true

        let newBrowser = makeBrowser(descriptor, parameters)
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                self?.handleBrowseResults(results)
            }
        }

        newBrowser.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                Task { @MainActor [weak self] in
                    self?.stopDiscovery()
                }
            }
        }

        newBrowser.start(queue: .main)
        self.browser = newBrowser
    }

    public func stopDiscovery() {
        guard isBrowsing else { return }
        isBrowsing = false
        browser?.cancel()
        browser = nil
    }

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>) {
        var discovered: [CastDevice] = []

        for result in results {
            var friendlyName: String?
            var modelName: String?
            var deviceId: String?

            // NWTXTRecord exposes fields via getEntry(for:) which returns Entry?, not String?.
            // Entry conforms to CustomStringConvertible; string interpolation extracts the value.
            // Cast receivers advertise friendly name in "fn", model in "md", unique id in "id".
            if case let .bonjour(txtRecord) = result.metadata {
                if let e = txtRecord.getEntry(for: "fn") { friendlyName = "\(e)" }
                if let e = txtRecord.getEntry(for: "md") { modelName = "\(e)" }
                if let e = txtRecord.getEntry(for: "id") { deviceId = "\(e)" }
            }

            var host = ""
            var port = 8009
            var serviceName = ""

            switch result.endpoint {
            case let .service(name, _, _, _):
                serviceName = name
                host = "\(name)._googlecast._tcp.local."
            case let .hostPort(hostEndpoint, portEndpoint):
                host = hostEndpoint.debugDescription
                port = Int(portEndpoint.rawValue)
            default:
                break
            }

            // Retain every _googlecast._tcp result (devices and speaker groups alike),
            // refreshing it whenever updated TXT records arrive.
            guard !host.isEmpty else { continue }

            let device = CastDevice.fromBonjour(
                serviceName: serviceName,
                friendlyName: friendlyName,
                modelName: modelName,
                deviceId: deviceId,
                host: host,
                port: port
            )
            discovered.append(device)
        }

        self.devices = discovered.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
