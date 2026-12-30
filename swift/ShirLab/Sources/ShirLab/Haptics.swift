import UIKit

/// Light taps like Spotify's: a click when the tab changes, a soft bump when you like a song.
@MainActor enum Haptics {
    private static let select = UISelectionFeedbackGenerator()
    private static let light = UIImpactFeedbackGenerator(style: .light)
    static func tab() { select.selectionChanged() }
    static func like() { light.impactOccurred() }
}

/// One entry in Recent searches: something you searched for and then opened or played (like Spotify), or a typed query.
struct RecentItem: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case song, artist, album, query }
    var kind: Kind
    var id: String
    var title: String
    var subtitle: String = ""
    var thumb: String = ""
    var track: Track? = nil
    static func song(_ t: Track) -> RecentItem { RecentItem(kind: .song, id: t.id, title: t.title, subtitle: "Song • " + t.artistLine, thumb: t.art, track: t) }
    static func artist(_ id: String, _ name: String, _ thumb: String) -> RecentItem { RecentItem(kind: .artist, id: id, title: name, subtitle: "Artist", thumb: thumb) }
    static func album(_ a: AlbumItem) -> RecentItem { RecentItem(kind: .album, id: a.id, title: a.title, subtitle: "Album • " + a.artists.map(\.name).joined(separator: ", "), thumb: a.thumb) }
    static func query(_ q: String) -> RecentItem { RecentItem(kind: .query, id: "q:" + q.lowercased(), title: q) }
}

/// Recent searches (newest first), kept on this phone only.
@MainActor final class RecentSearches: ObservableObject {
    static let shared = RecentSearches()
    @Published private(set) var items: [RecentItem] = RecentSearches.load()
    private static func load() -> [RecentItem] {
        if let d = UserDefaults.standard.data(forKey: "recentSearchItems"), let v = try? JSONDecoder().decode([RecentItem].self, from: d) { return v }
        return (UserDefaults.standard.stringArray(forKey: "recentSearches") ?? []).map(RecentItem.query)   // older versions kept text only
    }
    func reload() { items = Self.load() }
    func add(_ q: String) {
        let t = q.trimmingCharacters(in: .whitespaces); guard t.count >= 2 else { return }
        add(.query(t))
    }
    func add(_ item: RecentItem) {
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0); items = Array(items.prefix(20)); save()
    }
    func remove(_ item: RecentItem) { items.removeAll { $0.id == item.id }; save() }
    func clear() { items = []; save() }
    func tidyOwn() {
        guard items.contains(where: { i in i.track.map { Uploads.shared.still($0)?.id != $0.id } ?? false }) else { return }
        var seen = Set<String>()
        items = items.compactMap { i in guard let t = i.track, OwnSongs.isOwn(t.id) else { return i }; return Uploads.shared.still(t).map(RecentItem.song) }.filter { seen.insert($0.id).inserted }
        save()
    }
    /// Used by account sync (another phone's list).
    func replaceAll(_ v: [RecentItem]) { items = v; if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: "recentSearchItems") } }
    private func save() { if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: "recentSearchItems") }; Account.shared.localChanged() }
}
