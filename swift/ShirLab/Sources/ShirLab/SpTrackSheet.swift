import SwiftUI

/// Spotify-style "…" sheet for a song: big rows with icons, slides up from the bottom, drag to close.
struct SpTrackSheet: View {
    let t: Track
    var onLyrics: (() -> Void)? = nil
    var onQueue: (() -> Void)? = nil
    @ObservedObject var lib = Library.shared
    @ObservedObject var p = Player.shared
    @Environment(\.dismiss) private var dismiss
    enum Page { case main, playlists, sleep, credits, artists }
    @LabState private var page = Page.main

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Artwork(url: t.art, size: 52).clipShape(RoundedRectangle(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 3) {
                    Text(t.title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    Text([t.artistLine, t.album?.name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " • "))
                        .font(.system(size: 14)).foregroundStyle(spGray).lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.top, 44).padding(.bottom, 14)   // room for the drag handle above the title
            Divider().overlay(Color.white.opacity(0.12))
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch page {
                    case .main: mainRows
                    case .playlists: playlistRows
                    case .sleep: sleepRows
                    case .credits: creditRows
                    case .artists: artistRows
                    }
                }.padding(.vertical, 6)
            }
        }
        .foregroundStyle(.white)
        // No custom background: iOS draws it in Liquid Glass (half height) and turns it solid when pulled up,
        // and on the big screen it opens as a glass popover next to the … button, just like Spotify.
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: page)
    }

    func row(_ icon: String, _ title: String, tint: Color = .white, chevron: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 18) {
                Image(systemName: icon).font(.system(size: 22)).foregroundStyle(tint).frame(width: 30)
                Text(title).font(.system(size: 17))
                Spacer()
                if chevron { Image(systemName: "chevron.right").foregroundStyle(spGray) }
            }
            .padding(.horizontal, 22).frame(height: 58).contentShape(Rectangle())
        }.buttonStyle(Press())
    }
    func back(_ title: String) -> some View {
        row("chevron.left", title) { page = .main }
    }
    func close(then f: @escaping () -> Void) { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: f) }

    @ViewBuilder var mainRows: some View {
        ShareLink(item: songLink(t.id)) {
            HStack(spacing: 18) {
                Image(systemName: "square.and.arrow.up").font(.system(size: 22)).frame(width: 30)
                Text("Share").font(.system(size: 17)); Spacer()
            }.padding(.horizontal, 22).frame(height: 58).contentShape(Rectangle())
        }.buttonStyle(Press())
        if p.current?.id == t.id, p.videoFor == t.id, !p.videoOn { row("play.rectangle", "Switch to video") { close { p.switchToVideo() } } }
        if let onLyrics { row("quote.bubble", "Lyrics") { close(then: onLyrics) } }
        row(lib.isLiked(t) ? "heart.fill" : "heart", lib.isLiked(t) ? "Remove from Liked Songs" : "Add to Liked Songs", tint: lib.isLiked(t) ? spGreen : .white) { lib.toggleLike(t) }
        row("plus.circle", "Add to playlist", chevron: true) { page = .playlists }
        row(lib.isDownloaded(t) ? "arrow.down.circle.fill" : "arrow.down.circle", lib.isDownloaded(t) ? "Remove download" : "Download",
            tint: lib.isDownloaded(t) ? spGreen : .white) { lib.isDownloaded(t) ? lib.removeDownload(t) : lib.download(t) }
        if p.current?.id != t.id { row("text.insert", "Play next") { p.playNext(t); dismiss() } }
        row("text.append", "Add to queue") { p.addToQueue(t); dismiss() }
        if let onQueue { row("list.bullet", "Go to queue") { close(then: onQueue) } }
        row("dot.radiowaves.left.and.right", "Go to radio") {
            if p.current?.id == t.id { p.startSongRadio() } else { p.play(t); DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { p.startSongRadio() } }
            dismiss()
        }
        if let a = t.album, !a.id.isEmpty {
            row("opticaldisc", "Go to album") { close { NotificationCenter.default.post(name: .init("shirClosePlayer"), object: nil); Nav.shared.open(.album(a.id)) } }
        }
        if t.artists.contains(where: { !$0.id.isEmpty }) {
            let several = Nav.choices(t.artists).count > 1
            row("person", several ? "Go to artists" : "Go to artist", chevron: several) { if several { page = .artists } else { close { Nav.shared.openArtist(of: t) } } }
        }
        row("music.note.list", "View song credits", chevron: true) { page = .credits }
        if p.current?.id == t.id {
            row("timer", p.sleepLabel.map { "Sleep timer: \($0)" } ?? "Sleep timer", tint: p.sleepLabel == nil ? .white : spGreen, chevron: true) { page = .sleep }
            row("infinity", p.radio ? "Autoplay: on" : "Autoplay: off", tint: p.radio ? spGreen : .white) { p.radio.toggle() }
        }
    }
    @ViewBuilder var playlistRows: some View {
        back("Add to playlist")
        row("plus", "New playlist") { lib.add(t, to: lib.newPlaylist("Playlist \(lib.playlists.count + 1)")); dismiss() }
        ForEach(lib.playlists) { pl in row("music.note.list", pl.name) { lib.add(t, to: pl); dismiss() } }
    }
    @ViewBuilder var sleepRows: some View {
        back("Sleep timer")
        ForEach([5, 15, 30, 45, 60], id: \.self) { m in row("moon.zzz", "\(m) minutes") { p.setSleep(minutes: m); dismiss() } }
        row("music.note", "End of song") { p.setSleepAtSongEnd(); dismiss() }
        if p.sleepLabel != nil { row("xmark.circle", "Turn off timer", tint: .red) { p.setSleep(minutes: nil); dismiss() } }
    }
    @ViewBuilder var artistRows: some View {
        back("Artists")
        ArtistRows(artists: Nav.choices(t.artists)) { a in close { Nav.shared.openArtist(a) } }
    }
    @ViewBuilder var creditRows: some View {
        back("Song credits")
        ForEach(Array(t.artists.enumerated()), id: \.offset) { _, a in
            row("person.circle", a.name, chevron: !a.id.isEmpty) {
                guard !a.id.isEmpty else { return }
                close { NotificationCenter.default.post(name: .init("shirClosePlayer"), object: nil); Nav.shared.open(.artist(a.id, a.name)) }
            }
        }
        if let a = t.album, !a.name.isEmpty { row("opticaldisc", "Album: \(a.name)") {} }
    }
}

extension View {
    /// Shows the song menu for `item`. `beside`: which side of the screen the button's free space is, for a popover next
    /// to it on big screens (.leading = opens to its right, .trailing = to its left); nil slides a sheet up instead.
    @ViewBuilder func trackSheet(_ item: Binding<Track?>, beside: Edge? = nil, onLyrics: (() -> Void)? = nil, onQueue: (() -> Void)? = nil) -> some View {
        if let beside {
            popover(item: item, arrowEdge: beside) { t in
                SpTrackSheet(t: t, onLyrics: onLyrics, onQueue: onQueue)
                    .frame(minWidth: 340, idealWidth: 420, minHeight: 420, idealHeight: 640)
                    .presentationCompactAdaptation(.sheet)
            }
        } else {
            sheet(item: item) { t in SpTrackSheet(t: t, onLyrics: onLyrics, onQueue: onQueue) }
        }
    }
}
