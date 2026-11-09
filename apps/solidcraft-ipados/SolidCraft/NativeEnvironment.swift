import Foundation

/// The app's preferences and project storage share one launch environment.
struct NativeEnvironment {
    let preferences: UserDefaults?
    let diagnosticDirectory: URL?

    static let current: Self = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--") && $0.hasSuffix("-check") }) {
            let identifier = Bundle.main.bundleIdentifier ?? "com.solidcraft.ipados"
            return diagnostic(suite: identifier + ".diagnostics")
        }
        #endif
        return Self(preferences: .standard, diagnosticDirectory: nil)
    }()

    #if DEBUG
    // A killed check may leave its suite behind. Reset only that suite, and
    // never fall through to the app's standard defaults if it cannot be opened.
    static func diagnostic(suite: String) -> Self {
        let preferences = UserDefaults(suiteName: suite)
        preferences?.removePersistentDomain(forName: suite)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SolidCraft-Check-" + UUID().uuidString, isDirectory: true)
        return Self(preferences: preferences, diagnosticDirectory: directory)
    }
    #endif

    func supportDirectory() throws -> URL {
        if let diagnosticDirectory { return diagnosticDirectory }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    }
}
