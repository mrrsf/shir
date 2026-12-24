import SwiftUI
import PhotosUI

/// What a playlist looked like before each change, for 30 days, so any of it can be brought back.
@MainActor final class PlaylistHistory {
    static let shared = PlaylistHistory()
    struct Entry: Codable, Identifiable { var at: Double; var name: String; var tracks: [Track]; var id: Double { at } }
    private(set) var all: [String: [Entry]] = [:]
    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("playlistHistory.json")
    private var saving: Task<Void, Never>?
    private init() { if let d = try? Data(contentsOf: file), let x = try? JSONDecoder().decode([String: [Entry]].self, from: d) { all = x } }
    func changed(from old: [Playlist], to new: [Playlist]) {
        let now = Date().timeIntervalSince1970, was = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var any = false
        for p in new {
            guard let o = was[p.id], !o.tracks.isEmpty, o.name != p.name || o.tracks.map(\.id) != p.tracks.map(\.id) else { continue }
            var l = (all[p.id] ?? []).filter { now - $0.at < 30 * 86400 }
            // Several changes in a row are one: what it was before the first of them.
            if let last = l.last, now - last.at < 120 { l[l.count - 1].at = now } else { l.append(Entry(at: now, name: o.name, tracks: o.tracks)) }
            all[p.id] = Array(l.suffix(15)); any = true
        }
        guard any else { return }
        saving?.cancel(); let x = all, f = file
        saving = Task.detached(priority: .utility) { try? await Task.sleep(nanoseconds: 2_000_000_000); guard !Task.isCancelled else { return }; if let d = try? JSONEncoder().encode(x) { try? d.write(to: f, options: .atomic) } }
    }
}

/// The picture of a playlist: your own, or its first four covers.
struct PlaylistCover: View {
    let p: Playlist; let size: CGFloat
    static func file(_ id: String) -> URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent(String(id.filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(80)) + ".jpg")
    }
    static var kept: [String: UIImage] = [:]
    static func own(_ p: Playlist) -> UIImage? {
        guard let c = p.cover else { return nil }; let k = p.id + String(c)
        if let i = kept[k] { return i }
        guard let i = UIImage(contentsOfFile: file(p.id).path) else { return nil }
        kept[k] = i; return i
    }
    var body: some View {
        Group {
            if let i = Self.own(p) { Image(uiImage: i).resizable().scaledToFill().frame(width: size, height: size) }
            else {
                let l = arts
                if l.count >= 4 {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) { Artwork(url: l[0], size: size / 2); Artwork(url: l[1], size: size / 2) }
                        HStack(spacing: 0) { Artwork(url: l[2], size: size / 2); Artwork(url: l[3], size: size / 2) }
                    }
                } else if let a = l.first { Artwork(url: a, size: size) }
                else { spCard.overlay(Image(systemName: "music.note").font(.system(size: size * 0.3)).foregroundStyle(spGray)).frame(width: size, height: size) }
            }
        }.frame(width: size, height: size).clipped()
    }
    private var arts: [String] { var seen = Set<String>(), out: [String] = []; for t in p.tracks where out.count < 4 { let a = t.art; if !a.isEmpty, seen.insert(a).inserted { out.append(a) } }; return out }
}

/// Everything the Actions button does. Each one changes the playlist straight away; History brings it back.
@MainActor enum PlaylistActions {
    static func change(_ id: String, _ f: (inout Playlist) -> Void) {
        guard let i = Library.shared.playlists.firstIndex(where: { $0.id == id }) else { return }
        var p = Library.shared.playlists[i]; f(&p); Library.shared.playlists[i] = p
    }
    private static func list(_ id: String) -> Playlist? { Library.shared.playlists.first { $0.id == id } }

    /// Songs next to each other in key and speed, so they mix well.
    static func smart(_ l: [Track]) async -> [Track] {
        await BeatStore.shared.all(l)
        return BeatFinder.order(l.map { BeatStore.shared.info[$0.id] }).map { l[$0] }
    }
    static func builds(_ l: [Track]) async -> [Track] {
        await BeatStore.shared.all(l)
        return l.enumerated().sorted { (BeatStore.shared.info[$0.element.id]?.bpm ?? 999, $0.offset) < (BeatStore.shared.info[$1.element.id]?.bpm ?? 999, $1.offset) }.map(\.element)
    }
    static func leastRecent(_ l: [Track]) -> [Track] {
        var last: [String: Double] = [:]; for e in PlayHistory.shared.events where !e.skip { last[e.t.id] = max(last[e.t.id] ?? 0, e.at) }
        return l.enumerated().sorted { (last[$0.element.id] ?? 0, $0.offset) < (last[$1.element.id] ?? 0, $1.offset) }.map(\.element)
    }
    /// Singers together, those with the most songs first.
    static func bySinger(_ l: [Track]) -> [Track] {
        func who(_ t: Track) -> String { t.artists.first.map { $0.id.isEmpty ? $0.name : $0.id } ?? "" }
        var n: [String: Int] = [:], at: [String: Int] = [:]; for (i, t) in l.enumerated() { n[who(t), default: 0] += 1; if at[who(t)] == nil { at[who(t)] = i } }
        return l.enumerated().sorted { (-n[who($0.element)]!, at[who($0.element)]!, $0.offset) < (-n[who($1.element)]!, at[who($1.element)]!, $1.offset) }.map(\.element)
    }
    /// Kosher songs YouTube Music plays after these, most often named first, none of them in the list already.
    static func fitting(_ l: [Track], _ count: Int) async -> [Track] {
        var score: [String: (Track, Int)] = [:]; let have = Set(l.map(\.id)), names = Set(l.map { SpotifyData.parts($0.title).name })
        for s in l.shuffled().prefix(4) {
            for t in (try? await Backend.shared.upNext(s.id)) ?? [] where !have.contains(t.id) && t.videoType != "video" && Kosher.shared.ok(t) && !names.contains(SpotifyData.parts(t.title).name) { score[t.id] = (t, (score[t.id]?.1 ?? 0) + 1) }
        }
        return score.values.sorted { ($0.1, $1.0.id) > ($1.1, $0.0.id) }.prefix(count).map(\.0)
    }
    /// One song from each decade by the singers in this playlist, the closest in speed to the rest.
    static func decades(_ l: [Track]) async -> [Track] {
        let singers = Set(l.flatMap(\.artists).map(\.id).filter { !$0.isEmpty }), have = Set(l.map(\.id)), k = Kosher.shared
        var out: [Track] = []
        let typical = l.compactMap { BeatStore.shared.info[$0.id]?.bpm }.sorted(); let mid = typical.isEmpty ? nil : typical[typical.count / 2]
        for d in ["198", "199", "200", "201", "202"] {
            let from = AlbumIndex.shared.list.map(\.album).filter { ($0.year ?? "").hasPrefix(d) && k.ok($0) }
            let mine = from.filter { $0.artists.contains { singers.contains($0.id) } }
            guard let a = (mine.isEmpty ? from : mine).randomElement(), let p = try? await Backend.shared.album(a.id) else { continue }
            let songs = p.songs.map { t in var t = t; if t.thumb.isEmpty { t.thumb = p.thumb }; if t.artists.isEmpty { t.artists = p.artists }; return t }.filter { k.ok($0) && !have.contains($0.id) && $0.videoType != "video" }
            let few = Array(songs.prefix(4)); if mid != nil { await BeatStore.shared.all(few) }
            func gap(_ t: Track) -> Double { mid.flatMap { m in BeatStore.shared.info[t.id].map { BeatFinder.tempoGap(m, $0.bpm) } } ?? 9 }
            if let t = few.min(by: { gap($0) < gap($1) }) { out.append(t) }
        }
        return out
    }
    static func add(_ new: [Track], to id: String) { change(id) { p in let h = Set(p.tracks.map(\.id)); p.tracks += new.filter { !h.contains($0.id) } } }

    /// Playlists that get 3 songs every Friday: done the first time Shir is open on or after it.
    static func weekly() async {
        var c = Calendar(identifier: .gregorian); c.timeZone = .current
        let now = Date(), back = (c.component(.weekday, from: now) - 6 + 7) % 7
        let friday = c.startOfDay(for: c.date(byAdding: .day, value: -back, to: now) ?? now).timeIntervalSince1970
        for p in Library.shared.playlists { if let w = p.weekly, w < friday, !p.tracks.isEmpty {
            await Backend.shared.waitReady()
            let new = await fitting(p.tracks, 3); guard !new.isEmpty else { continue }
            add(new, to: p.id); change(p.id) { $0.weekly = now.timeIntervalSince1970 }
        } }
    }
}

// MARK: - Sheets

struct SpSheet<C: View>: View {
    let title: String; var beta = false; @ViewBuilder let content: () -> C
    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.system(size: 17, weight: .bold)).padding(.top, 26).padding(.bottom, 18)
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white).background(Color(white: 0.12).ignoresSafeArea())
        .presentationDragIndicator(.visible).presentationCornerRadius(38).preferredColorScheme(.dark)
    }
}
struct SpSheetRow: View {
    let icon: String; let text: String; var tint = Color(red: 0.93, green: 0.79, blue: 0.5); var trailing = "chevron.right"
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 19)).foregroundStyle(tint).frame(width: 50, height: 50).background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 5))
            Text(text).font(.system(size: 16)).multilineTextAlignment(.leading)
            Spacer(minLength: 4)
            Image(systemName: trailing).font(.system(size: 15, weight: .medium)).foregroundStyle(tint)
        }.contentShape(Rectangle())
    }
}

struct PlaylistActionsSheet: View {
    let id: String
    @ObservedObject var lib = Library.shared
    @ObservedObject var beats = BeatStore.shared
    @LabState private var busy: String?
    @LabState private var said: String?
    @Environment(\.dismiss) private var dismiss
    private func run(_ name: String, _ f: @escaping @MainActor ([Track]) async -> String?) {
        guard busy == nil, let p = lib.playlists.first(where: { $0.id == id }) else { return }
        busy = name; said = nil
        Task { said = await f(p.tracks); busy = nil; Haptics.tab() }
    }
    private func order(_ l: [Track]) { PlaylistActions.change(id) { $0.tracks = l } }
    private func added(_ l: [Track]) -> String { l.isEmpty ? "Nothing found that fits this time." : "Added " + l.map(\.title).joined(separator: ", ") + "." }
    @ViewBuilder private func row(_ icon: String, _ text: String, _ f: @escaping @MainActor ([Track]) async -> String?) -> some View {
        Button { run(text, f) } label: {
            HStack { SpSheetRow(icon: icon, text: text); if busy == text { ProgressView() } }
        }.buttonStyle(Press()).disabled(busy != nil)
    }
    var body: some View {
        SpSheet(title: "Actions") {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if busy != nil, let n = lib.playlists.first(where: { $0.id == id }).map({ beats.left(of: $0.tracks) }), n > 0 { Text("Listening to the songs: \(n) to go").font(.subheadline).foregroundStyle(spGray) }
                    if let said { Text(said).font(.subheadline).foregroundStyle(spGreen) }
                    row("wand.and.stars", "Smart reorder: songs that mix well next to each other") { l in order(await PlaylistActions.smart(l)); return "Done. The order is by key and speed now." }
                    row("chart.line.uptrend.xyaxis", "Reorder by BPM so the energy builds") { l in order(await PlaylistActions.builds(l)); return "Done. Slowest first, fastest last." }
                    row("slider.vertical.3", "Reorder by last played, starting with least recent") { l in order(PlaylistActions.leastRecent(l)); return "Done." }
                    row("person.2", "Put each singer's songs together") { l in order(PlaylistActions.bySinger(l)); return "Done." }
                    row("music.note.list", "Add 3 songs that fit") { l in let n = await PlaylistActions.fitting(l, 3); PlaylistActions.add(n, to: id); return added(n) }
                    row("clock.arrow.circlepath", "Add a song from every decade that fits") { l in let n = await PlaylistActions.decades(l); PlaylistActions.add(n, to: id); return added(n) }
                    Toggle(isOn: Binding(get: { lib.playlists.first { $0.id == id }?.weekly != nil }, set: { on in PlaylistActions.change(id) { $0.weekly = on ? Date().timeIntervalSince1970 : nil } })) {
                        HStack(spacing: 14) {
                            Image(systemName: "calendar.badge.plus").font(.system(size: 19)).foregroundStyle(Color(red: 0.93, green: 0.79, blue: 0.5)).frame(width: 50, height: 50).background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 5))
                            Text("Every Friday, add 3 songs that fit").font(.system(size: 16))
                        }
                    }.tint(spGreen)
                    Text("Changed your mind? History brings the playlist back as it was.").font(.footnote).foregroundStyle(spGray).padding(.top, 6)
                }.padding(.horizontal, 18).padding(.bottom, 40)
            }
        }
    }
}

struct PlaylistHistorySheet: View {
    let p: Playlist
    @Environment(\.dismiss) private var dismiss
    @LabState private var open: PlaylistHistory.Entry?
    private func line(_ t: [Track]) -> String { "\(t.count) songs • \(spLength(t))" }
    private func card(_ q: Playlist, _ top: String?, _ sub: String) -> some View {
        HStack(spacing: 14) {
            PlaylistCover(p: q, size: 52).clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 3) {
                if let top { Text(top).font(.system(size: 14)).foregroundStyle(spGreen) }
                Text(q.name).font(.system(size: 17)); Text(sub).font(.system(size: 13)).foregroundStyle(spGray)
            }
            Spacer()
        }.padding(12).background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 9))
    }
    var body: some View {
        SpSheet(title: "Playlist History") {
            ScrollView {
                VStack(spacing: 14) {
                    card(p, "Now", line(p.tracks))
                    ForEach((PlaylistHistory.shared.all[p.id] ?? []).reversed()) { e in
                        Button { open = e } label: { card(Playlist(id: p.id, name: e.name, tracks: e.tracks), "Until " + Date(timeIntervalSince1970: e.at).formatted(date: .abbreviated, time: .shortened), line(e.tracks)) }.buttonStyle(Press())
                    }
                    Text("End of available history").font(.system(size: 15, weight: .medium)).padding(.top, 12)
                    Text("Changes from the past 30 days can be restored.").font(.footnote).foregroundStyle(spGray)
                }.padding(.horizontal, 18).padding(.bottom, 40)
            }
        }
        .confirmationDialog("Bring back this version?", isPresented: Binding(get: { open != nil }, set: { if !$0 { open = nil } }), titleVisibility: .visible, presenting: open) { e in
            Button("Restore \(e.tracks.count) songs") { PlaylistActions.change(p.id) { $0.name = e.name; $0.tracks = e.tracks }; dismiss() }
        } message: { _ in Text("The playlist as it is now goes into the history too.") }
    }
}

struct PlaylistDetailsSheet: View {
    let p: Playlist; let deleted: () -> Void
    @Environment(\.dismiss) private var dismiss
    @LabState private var name = ""
    @LabState private var about = ""
    @LabState private var photo: PhotosPickerItem?
    @LabState private var picture: UIImage?
    @LabState private var plain = false
    @LabState private var deleting = false
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Button("Cancel") { dismiss() }.fontWeight(.semibold)
                Spacer(); Text("Name & details").font(.system(size: 18, weight: .bold)); Spacer()
                Button("Save") { save() }.fontWeight(.semibold).foregroundStyle(spGreen).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }.padding(.top, 26)
            HStack(alignment: .top, spacing: 16) {
                PhotosPicker(selection: $photo, matching: .images) {
                    Group { if let picture { Image(uiImage: picture).resizable().scaledToFill().frame(width: 118, height: 118) } else { PlaylistCover(p: plain ? { var q = p; q.cover = nil; return q }() : p, size: 118) } }
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(Image(systemName: "pencil").font(.system(size: 17)).frame(width: 36, height: 36).background(.black.opacity(0.55), in: Circle()).padding(6), alignment: .bottomTrailing)
                }
                VStack(spacing: 12) {
                    TextField("Name", text: $name).padding(9).background(Color(white: 0.26), in: RoundedRectangle(cornerRadius: 5))
                    TextField("Add description", text: $about, axis: .vertical).lineLimit(3, reservesSpace: true).padding(9).background(Color(white: 0.26), in: RoundedRectangle(cornerRadius: 5))
                }
            }
            if p.cover != nil || picture != nil { Button { picture = nil; photo = nil; plain = true } label: { Label("Use the songs' covers", systemImage: "square.grid.2x2") } }
            Button(role: .destructive) { deleting = true } label: { Label("Delete playlist", systemImage: "trash").foregroundStyle(.white) }
            Spacer(minLength: 0)
        }
        .font(.system(size: 16)).foregroundStyle(.white).padding(.horizontal, 20)
        .background(Color(white: 0.14).ignoresSafeArea())
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible).presentationCornerRadius(38).preferredColorScheme(.dark)
        .onAppear { name = p.name; about = p.about ?? "" }
        .onChange(of: photo) { _, x in Task { if let d = try? await x?.loadTransferable(type: Data.self), let i = UIImage(data: d) { picture = square(i); plain = false } } }
        .confirmationDialog("Delete “\(p.name)”?", isPresented: $deleting, titleVisibility: .visible) { Button("Delete Playlist", role: .destructive) { dismiss(); deleted() } }
    }
    private func square(_ i: UIImage) -> UIImage {
        let s = min(i.size.width, i.size.height), k = 900 / s
        return UIGraphicsImageRenderer(size: CGSize(width: 900, height: 900), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { _ in
            i.draw(in: CGRect(x: -(i.size.width - s) / 2 * k, y: -(i.size.height - s) / 2 * k, width: i.size.width * k, height: i.size.height * k)) }
    }
    private func save() {
        if let picture, let d = picture.jpegData(compressionQuality: 0.85) { try? d.write(to: PlaylistCover.file(p.id), options: .atomic) }
        let now = Date().timeIntervalSince1970
        PlaylistActions.change(p.id) { q in
            q.name = name.trimmingCharacters(in: .whitespaces); q.about = about.isEmpty ? nil : about
            if picture != nil { q.cover = now } else if plain { q.cover = nil }
        }
        dismiss()
    }
}

/// Picking how one song goes into the next.
struct MixJoinSheet: View {
    let list: String; let songs: [Track]; let i: Int
    @ObservedObject var lib = Library.shared
    @ObservedObject var beats = BeatStore.shared
    private var now: MixJoin { lib.playlists.first { $0.id == list }?.join(songs[i].id, songs[i + 1].id) ?? .auto }
    private func side(_ t: Track) -> some View {
        VStack(spacing: 6) {
            Artwork(url: t.art, size: 84).clipShape(RoundedRectangle(cornerRadius: 6))
            Text(t.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            if let b = beats.info[t.id] { MixLabel(b: b, seconds: nil) }
        }.frame(maxWidth: .infinity)
    }
    var body: some View {
        SpSheet(title: "Transition") {
            VStack(spacing: 14) {
                HStack { side(songs[i]); Image(systemName: "arrow.right").foregroundStyle(spGray); side(songs[i + 1]) }
                ForEach(MixJoin.allCases) { j in
                    Button { PlaylistActions.change(list) { p in var d = p.joins ?? [:]; d[Playlist.joinKey(songs[i].id, songs[i + 1].id)] = j == .auto ? nil : j.rawValue; p.joins = d.isEmpty ? nil : d }; Haptics.tab() } label: {
                        HStack(spacing: 14) {
                            Image(systemName: j.icon).frame(width: 26).foregroundStyle(now == j ? spGreen : .white)
                            VStack(alignment: .leading, spacing: 2) { Text(j.label).font(.system(size: 16, weight: .semibold)).foregroundStyle(now == j ? spGreen : .white); Text(j.about).font(.system(size: 13)).foregroundStyle(spGray).multilineTextAlignment(.leading) }
                            Spacer(minLength: 4)
                            if now == j { Image(systemName: "checkmark").foregroundStyle(spGreen) }
                        }.contentShape(Rectangle())
                    }.buttonStyle(Press())
                }
                Button { Player.shared.hear(songs, change: i, in: list) } label: { Label("Listen to this change", systemImage: "play.fill").font(.system(size: 16, weight: .bold)).foregroundStyle(.black).frame(maxWidth: .infinity).padding(.vertical, 13).background(.white, in: Capsule()) }.buttonStyle(Press())
            }.padding(.horizontal, 20)
        }
        .presentationDetents([.large])
        .onAppear { beats.want([songs[i], songs[i + 1]]) }
    }
}

/// "140 BPM" over the key and the length.
struct MixLabel: View {
    let b: SongBeat?; let seconds: Int?
    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            if let b {
                Text("\(Int(b.bpm.rounded())) BPM").font(.system(size: 14)).foregroundStyle(.white)
                HStack(spacing: 6) {
                    Text(b.camelot).font(.system(size: 12, weight: .bold)).lineLimit(1).fixedSize().foregroundStyle(.black).padding(.horizontal, 5).padding(.vertical, 1).background(camelotColor(b), in: RoundedRectangle(cornerRadius: 4))
                    if let seconds, seconds > 0 { Text(spClock(seconds)).font(.system(size: 13)).foregroundStyle(spGray) }
                }
            } else if let seconds, seconds > 0 { Text(spClock(seconds)).font(.system(size: 13)).foregroundStyle(spGray) }
        }.monospacedDigit().fixedSize()
    }
}
func spClock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
func spLength(_ l: [Track]) -> String { let s = l.reduce(0) { $0 + $1.duration }, h = s / 3600, m = s % 3600 / 60; return h > 0 ? "\(h)h \(m)m" : "\(m)m" }

struct EditPlaylistSheet: View {
    let p: Playlist
    @ObservedObject var beats = BeatStore.shared
    @Environment(\.dismiss) private var dismiss
    @LabState private var songs: [Track] = []
    @LabState private var picking = false
    @LabState private var picked = Set<String>()
    @LabState private var busy = false
    private var changed: Bool { songs.map(\.id) != p.tracks.map(\.id) }
    private func big(_ t: String, _ on: Bool = true) -> some View { Text(t).font(.system(size: 15, weight: .bold)).foregroundStyle(on ? .white : spGray).frame(maxWidth: .infinity).padding(.vertical, 12).background(Color(white: 0.24), in: Capsule()) }
    @ViewBuilder private func row(_ t: Track) -> some View {
        HStack(spacing: 12) {
            if picking { Image(systemName: picked.contains(t.id) ? "checkmark.circle.fill" : "circle").font(.system(size: 20)).foregroundStyle(picked.contains(t.id) ? spGreen : spGray) }
            Button { Player.shared.play(songs, at: songs.firstIndex { $0.id == t.id } ?? 0) } label: { Artwork(url: t.art, size: 50).overlay(Image(systemName: "play.fill").foregroundStyle(.white).shadow(radius: 3)).clipShape(RoundedRectangle(cornerRadius: 4)) }.buttonStyle(Press())
            VStack(alignment: .leading, spacing: 3) { Text(t.title).font(.system(size: 16)).lineLimit(1); Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1) }
            Spacer(minLength: 4)
            MixLabel(b: p.mix == true ? beats.info[t.id] : nil, seconds: t.duration)
        }.contentShape(Rectangle())
        .onTapGesture { if picking { if picked.contains(t.id) { picked.remove(t.id) } else { picked.insert(t.id) }; Haptics.tab() } }
    }
    var body: some View {
        NavigationStack {
            List {
                ForEach(songs) { t in row(t).listRowBackground(Color.clear).listRowSeparator(.hidden) }
                    .onMove { songs.move(fromOffsets: $0, toOffset: $1) }.onDelete { songs.remove(atOffsets: $0) }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).environment(\.editMode, .constant(picking ? .inactive : .active))
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if busy { Text(beats.left(of: p.tracks) > 0 ? "Listening to the songs: \(beats.left(of: p.tracks)) to go" : "Putting them in order…").font(.footnote).foregroundStyle(spGray) }
                    HStack(spacing: 10) {
                        if picking {
                            Button { songs.removeAll { picked.contains($0.id) }; picked = []; picking = false } label: { big("Remove \(picked.count)", !picked.isEmpty) }.disabled(picked.isEmpty)
                            Button { if let f = songs.firstIndex(where: { picked.contains($0.id) }), f > 0 || picked.count > 1 { let up = songs.filter { picked.contains($0.id) }; songs = up + songs.filter { !picked.contains($0.id) } }; picked = []; picking = false } label: { big("Move to top", !picked.isEmpty) }.disabled(picked.isEmpty)
                        } else {
                            Button { withAnimation { picking = true } } label: { big("Select") }
                            Button { busy = true; Task { let l = await PlaylistActions.smart(songs); withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { songs = l }; busy = false } } label: { big("Smart Reorder", !busy) }.disabled(busy || songs.count < 3)
                        }
                    }.buttonStyle(Press())
                }.padding(.horizontal, 18).padding(.vertical, 10).background(Color(white: 0.12))
            }
            .background(Color(white: 0.12)).navigationTitle("Edit playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { let l = songs; PlaylistActions.change(p.id) { $0.tracks = l }; dismiss() }.tint(spGreen).disabled(!changed) }
            }
        }
        .preferredColorScheme(.dark).interactiveDismissDisabled(changed)
        .onAppear { if songs.isEmpty { songs = p.tracks }; if p.mix == true { beats.want(p.tracks) } }
    }
}

struct AddToPlaylistSheet: View {
    let id: String
    @ObservedObject var lib = Library.shared
    @ObservedObject var beats = BeatStore.shared
    @LabState private var tab = 0
    @LabState private var fits: [Track] = []
    @LabState private var found: [Track] = []
    @LabState private var busy = false
    @LabState private var q = ""
    private var p: Playlist? { lib.playlists.first { $0.id == id } }
    private var shown: [Track] {
        let l = tab == 1 ? lib.liked : tab == 2 ? lib.recent : q.isEmpty ? fits : found, w = SpotifyData.plain(q)
        return l.filter { Kosher.shared.ok($0) && (tab == 0 || w.isEmpty || SpotifyData.plain($0.title + $0.artistLine).contains(w)) }
    }
    @ViewBuilder private func row(_ t: Track) -> some View {
        let inIt = p?.tracks.contains { $0.id == t.id } ?? false
        HStack(spacing: 12) {
            Button { Player.shared.play([t]) } label: { Artwork(url: t.art, size: 50).overlay(Image(systemName: "play.fill").foregroundStyle(.white).shadow(radius: 3)).clipShape(RoundedRectangle(cornerRadius: 4)) }.buttonStyle(Press())
            VStack(alignment: .leading, spacing: 3) { Text(t.title).font(.system(size: 16)).lineLimit(1); Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1) }
            Spacer(minLength: 4)
            MixLabel(b: p?.mix == true ? beats.info[t.id] : nil, seconds: t.duration)
            Button { if let p, !inIt { lib.add(t, to: p); Haptics.tab() } } label: { Image(systemName: inIt ? "checkmark.circle.fill" : "plus.circle").font(.system(size: 24)).foregroundStyle(inIt ? spGreen : spGray) }.buttonStyle(Press())
        }
    }
    var body: some View {
        SpSheet(title: "Add to Playlist") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { ForEach(Array(["Songs", "From your Liked songs", "Recently played"].enumerated()), id: \.offset) { i, t in Button { withAnimation { tab = i } } label: { SpChipLabel(text: t, on: tab == i) }.buttonStyle(Press()) } }.padding(.horizontal, 18)
            }.padding(.bottom, 12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if tab == 0 { Text(q.isEmpty ? "Suggested songs" : "Results").font(.system(size: 17, weight: .bold)) }
                    if busy { ProgressView().frame(maxWidth: .infinity) }
                    ForEach(shown) { row($0) }
                    if !busy, shown.isEmpty { Text(tab == 0 && q.isEmpty ? "Search below for songs to add." : "Nothing here.").foregroundStyle(spGray) }
                }.padding(.horizontal, 18).padding(.bottom, 20)
            }
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(spGray)
                TextField("What would you like to add?", text: $q).submitLabel(.search).autocorrectionDisabled()
                if !q.isEmpty { Button { q = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(spGray) } }
            }.padding(14).background(Color(white: 0.18), in: RoundedRectangle(cornerRadius: 22)).padding(.horizontal, 18).padding(.bottom, 12)
        }
        .task { if let p, !p.tracks.isEmpty { busy = true; fits = await PlaylistActions.fitting(p.tracks, 15); busy = false; if p.mix == true { beats.want(fits) } } }
        .task(id: q) {
            guard q.count > 1, tab == 0 else { return }
            try? await Task.sleep(nanoseconds: 350_000_000); guard !Task.isCancelled else { return }
            busy = true; let r = (try? await Backend.shared.search(q, "song"))?.songs ?? []; if !Task.isCancelled { found = r; busy = false }
        }
    }
}
