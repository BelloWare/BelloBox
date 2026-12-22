import Foundation

/// The only place that reads and writes stored favorites and recents. They hold
/// tool IDs, never text or anything about the source app.
enum LauncherStoredLists {
    private static let favoritesKey = "launcherFavorites", recentsKey = "launcherRecents"
    static let defaultFavorites: Set<String> = ["json", "compare", "screenshot", "worldClock"]

    static func favorites(in defaults: UserDefaults) -> Set<String> {
        defaults.stringArray(forKey: favoritesKey).map(Set.init) ?? defaultFavorites
    }
    static func recents(in defaults: UserDefaults) -> [String] { defaults.stringArray(forKey: recentsKey) ?? [] }
    static func save(favorites: Set<String>, in defaults: UserDefaults) { defaults.set(favorites.sorted(), forKey: favoritesKey) }
    static func save(recents: [String], in defaults: UserDefaults) { defaults.set(recents, forKey: recentsKey) }
}
