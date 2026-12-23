import Foundation

/// The only place that reads and writes stored favorites and recents. They hold
/// tool IDs, never text or anything about the source app.
enum LauncherStoredLists {
    private static let favoritesKey = "launcherFavorites", recentsKey = "launcherRecents"
    static let defaultFavorites: Set<String> = ["json", "compare", "screenshot", "worldClock"]

    static func favorites(in defaults: UserDefaults) -> Set<String> {
        ids(favoritesKey, in: defaults).map(Set.init) ?? defaultFavorites
    }
    static func recents(in defaults: UserDefaults) -> [String] { ids(recentsKey, in: defaults) ?? [] }
    static func save(favorites: Set<String>, in defaults: UserDefaults) { save(favorites.sorted(), favoritesKey, in: defaults) }
    static func save(recents: [String], in defaults: UserDefaults) { save(recents, recentsKey, in: defaults) }

#if DEBUG
    private static var reviewLists: [String: [String]] = [:]
#endif

    private static func ids(_ key: String, in defaults: UserDefaults) -> [String]? {
#if DEBUG
        if defaults.belongsToThePersonDuringReview { return reviewLists[key] }
#endif
        return defaults.stringArray(forKey: key)
    }

    private static func save(_ ids: [String], _ key: String, in defaults: UserDefaults) {
#if DEBUG
        if defaults.belongsToThePersonDuringReview {
            reviewLists[key] = ids
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults) // Home follows it
            return
        }
#endif
        defaults.set(ids, forKey: key)
    }
}

#if DEBUG
extension UserDefaults {
    /// Tests and review fixtures sometimes run the real controllers under the app's own
    /// bundle ID. What they open must stay in memory, never in the person's settings.
    var belongsToThePersonDuringReview: Bool {
        self === UserDefaults.standard && (
            ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("BELLOBOX_E2E_") || $0 == "XCTestConfigurationFilePath" }
            || NSClassFromString("XCTestCase") != nil)
    }
}
#endif
