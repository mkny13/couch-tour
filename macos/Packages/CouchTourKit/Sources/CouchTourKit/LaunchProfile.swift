import Foundation

/// A throwaway data profile, chosen at launch with `COUCHTOUR_PROFILE=<name>`. The sync smoke tests
/// pair, favorite and clear history, so they run in one instead of on the owner's own data.
///
/// Every launch starts empty: `reset` deletes what the last launch of the same profile left behind.
/// Only the beta honours it (see `forLaunch`), so the regular app can't be started without its data.
/// The one exception is the three-pane UI audit, which always gets a profile of its own.
public struct LaunchProfile: Equatable, Sendable {
    public static let environmentKey = "COUCHTOUR_PROFILE"

    public let name: String

    /// Nil when the variable is unset or isn't 1-32 lower-case letters, digits or hyphens. The name
    /// becomes part of a path that `reset` deletes, so nothing else is accepted.
    public init?(environment: [String: String]) {
        guard let raw = environment[Self.environmentKey],
              raw.range(of: "\\A[a-z0-9-]{1,32}\\z", options: .regularExpression) != nil
        else { return nil }
        name = raw
    }

    private init(name: String) { self.name = name }

    /// The profile this launch runs in, or nil for the owner's own data. `honorsOverride` is
    /// true only in the beta.
    public static func forLaunch(environment: [String: String], honorsOverride: Bool) -> LaunchProfile? {
        // Plays fixtures through the real player, which records progress (#1230).
        if environment["COUCHTOUR_UI_TEST_THREE_PANE_AUDIT"] == "1" { return LaunchProfile(name: "ui-audit") }
        return honorsOverride ? LaunchProfile(environment: environment) : nil
    }

    /// The profile's counterpart of `base`, used for its Application Support and Caches folders and
    /// its `UserDefaults` suite. Always a sibling of `base`, never `base` itself or inside it.
    public func scoped(_ base: String) -> String { "\(base).profile-\(name)" }

    /// Deletes this profile's stored data and returns its (now empty) defaults.
    public func reset(
        base: String,
        applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        caches: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    ) -> UserDefaults {
        let scopedName = scoped(base)
        for root in [applicationSupport, caches] {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(scopedName, isDirectory: true))
        }
        // The initializer only fails for the app's own bundle id or the global domain, and a scoped
        // name is neither. Falling back to `.standard` would put test data in the owner's favorites.
        guard let defaults = UserDefaults(suiteName: scopedName) else {
            preconditionFailure("no defaults suite for \(scopedName)")
        }
        defaults.removePersistentDomain(forName: scopedName)
        return defaults
    }
}
