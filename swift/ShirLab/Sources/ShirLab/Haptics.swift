import UIKit

/// Light taps like Spotify's: a click when the tab changes, a soft bump when you like a song.
@MainActor enum Haptics {
    private static let select = UISelectionFeedbackGenerator()
    private static let light = UIImpactFeedbackGenerator(style: .light)
    static func tab() { select.selectionChanged() }
    static func like() { light.impactOccurred() }
}

/// Recent searches (newest first), kept on this phone only.
@MainActor final class RecentSearches: ObservableObject {
    static let shared = RecentSearches()
    @Published private(set) var items: [String] = UserDefaults.standard.stringArray(forKey: "recentSearches") ?? []
    func add(_ q: String) {
        let t = q.trimmingCharacters(in: .whitespaces); guard t.count >= 2 else { return }
        items.removeAll { $0.caseInsensitiveCompare(t) == .orderedSame }
        items.insert(t, at: 0); items = Array(items.prefix(15)); save()
    }
    func remove(_ q: String) { items.removeAll { $0 == q }; save() }
    func clear() { items = []; save() }
    private func save() { UserDefaults.standard.set(items, forKey: "recentSearches") }
}
