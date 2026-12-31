import Foundation

/// The songs added on Shir's admin page, read from the account's own database and storage (see Uploads.swift on the iPhone).
@MainActor final class WatchUploads {
    static let shared = WatchUploads()
    struct Song: Codable { var id: String; var title: String; var artists: [WTrack.Ref]; var duration: Int }
    struct Album: Codable { var id: String; var title: String; var artists: [WTrack.Ref]; var year: String; var thumb: String; var songs: [Song] }
    private var list = UserDefaults.standard.data(forKey: "w.uploads").flatMap { try? JSONDecoder().decode([Album].self, from: $0) } ?? []
    private var read = Date.distantPast

    static func isUpload(_ id: String) -> Bool { id.hasPrefix("shirup-") }
    /// Our own singer IDs say nothing about who the singer is: the kosher filter then goes by the name.
    private func plain(_ l: [WTrack.Ref]) -> [WTrack.Ref] { l.map { WTrack.Ref(name: $0.name, id: ($0.id ?? "").hasPrefix("shirup-") ? "" : $0.id) } }
    private func item(_ a: Album) -> WAlbum { WAlbum(id: a.id, title: a.title, artists: plain(a.artists), year: a.year, thumb: a.thumb) }
    private func tracks(_ a: Album) -> [WTrack] { a.songs.map { WTrack(id: $0.id, title: $0.title, artists: plain($0.artists), album: .init(id: a.id, name: a.title), thumb: a.thumb, duration: $0.duration, videoType: "song") } }

    func load() async {
        guard Date().timeIntervalSince(read) > 300, let t = try? await Cloud.shared.token() else { return }
        var r = URLRequest(url: URL(string: "https://firestore.googleapis.com/v1/projects/shir-project/databases/(default)/documents:runQuery")!)
        r.httpMethod = "POST"; r.timeoutInterval = 10; r.setValue("Bearer " + t, forHTTPHeaderField: "Authorization"); r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["structuredQuery": ["from": [["collectionId": "uploads"]], "where": ["fieldFilter": ["field": ["fieldPath": "shared"], "op": "EQUAL", "value": ["booleanValue": true]]]] as [String: Any]])
        guard let (d, h) = try? await URLSession.shared.data(for: r), (h as? HTTPURLResponse)?.statusCode == 200, let rows = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return }
        list = rows.compactMap { row in
            guard let f = (row["document"] as? [String: Any])?["fields"] as? [String: Any], let s = (f["json"] as? [String: Any])?["stringValue"] as? String else { return nil }
            return try? JSONDecoder().decode(Album.self, from: Data(s.utf8))
        }
        read = Date(); UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: "w.uploads")
    }
    private func norm(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }.map(Character.init)).split(separator: " ").joined(separator: " ") }
    func search(_ q: String) -> WSearch {
        let want = norm(q).split(separator: " ")
        func fits(_ title: String, _ who: [WTrack.Ref]) -> Bool { let w = norm(title + " " + who.map(\.name).joined(separator: " ")).split(separator: " "); return !want.isEmpty && want.allSatisfy { x in w.contains { $0.hasPrefix(x) } } }
        return WSearch(songs: Array(list.flatMap(tracks).filter { fits($0.title, $0.artists) }.prefix(8)), albums: Array(list.filter { $0.songs.count > 1 && fits($0.title, $0.artists) }.map(item).prefix(6)))
    }
    func album(_ id: String) -> WAlbumPage? { list.first { $0.id == id }.map { WAlbumPage(title: $0.title, artists: plain($0.artists), year: $0.year, thumb: $0.thumb, songs: tracks($0)) } }
    /// What was added of this singer: by his ID, or by a name of more than one word (many share one word).
    func by(_ id: String, _ name: String) -> (songs: [WTrack], albums: [WAlbum]) {
        let n = norm(name)
        func his(_ l: [WTrack.Ref]) -> Bool { l.contains { $0.id == id || (n.contains(" ") && norm($0.name) == n && !(($0.id ?? "").hasPrefix("UC") && id.hasPrefix("UC"))) } }
        return (list.flatMap { a in zip(a.songs, tracks(a)).filter { his($0.0.artists) }.map(\.1) }, list.filter { his($0.artists) }.map(item))
    }
    func after(_ id: String) -> [WTrack] {
        guard let a = list.first(where: { $0.songs.contains { $0.id == id } }), let who = a.artists.first else { return [] }
        return by(who.id ?? "", who.name).songs.filter { $0.id != id }
    }
    /// The song's file, only for signed-in accounts (the storage rules decide).
    func file(_ id: String) async throws -> (url: URL, headers: [String: String]) {
        (URL(string: "https://firebasestorage.googleapis.com/v0/b/files.shir.invalid/o/uploads%2F\(id).m4a?alt=media")!, ["Authorization": "Firebase " + (try await Cloud.shared.token())])
    }
}
