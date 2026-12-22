#if DEBUG
import Foundation

/// Keeps main-App acceptance runs on their own registry and factory library.
nonisolated enum DebugLibraryIsolation {
    static var rootURL: URL? {
        let bundle = Bundle.main
        let fixtureRoot: String?
        if bundle.bundleIdentifier?.hasSuffix(".test") == true,
           bundle.object(forInfoDictionaryKey: "MIUZUpdateReleaseChannel") as? String == "test" {
            fixtureRoot = bundle.object(forInfoDictionaryKey: "MIUZDebugLibraryRoot") as? String
        } else {
            fixtureRoot = nil
        }
        guard let path = fixtureRoot ?? ProcessInfo.processInfo.environment["MIUZ_DEBUG_LIBRARY_ROOT"],
              path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }
}
#endif
