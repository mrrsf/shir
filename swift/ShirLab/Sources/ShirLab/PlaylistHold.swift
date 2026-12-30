import SwiftUI

/// Holding one of your own playlists: play, rename or delete it, the same in every theme.
struct PlaylistHold: ViewModifier {
    let p: Playlist
    @LabState private var renaming = false
    @LabState private var deleting = false
    @LabState private var asking = false
    @LabState private var name = ""
    func body(content: Content) -> some View {
        content
            .contextMenu {
                if !p.tracks.isEmpty {
                    Button { Player.shared.play(p.tracks.filter(Kosher.shared.ok)) } label: { Label("Play", systemImage: "play.fill") }
                    Button { Player.shared.play(p.tracks.filter(Kosher.shared.ok).shuffled()) } label: { Label("Shuffle", systemImage: "shuffle") }
                    Button { p.tracks.forEach(Library.shared.download) } label: { Label("Download", systemImage: "arrow.down.circle") }
                }
                Button { name = p.name; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                if !SpotifyImport.shared.missing(from: p.id).isEmpty { Button { asking = true } label: { Label("What's Missing from Spotify", systemImage: "questionmark.circle") } }
                Button(role: .destructive) { deleting = true } label: { Label("Delete Playlist", systemImage: "trash") }
            }
            .sheet(isPresented: $asking) { NavigationStack { SpotifyMissingView(id: p.id, name: p.name) }.preferredColorScheme(.dark) }
            .confirmationDialog("Delete “\(p.name)”?", isPresented: $deleting, titleVisibility: .visible) {
                Button("Delete Playlist", role: .destructive) { withAnimation { Library.shared.deletePlaylist(p) } }
            } message: { Text("The songs stay in Shir. Only this playlist goes.") }
            .alert("Rename playlist", isPresented: $renaming) {
                TextField("Name", text: $name)
                Button("Save") { if let i = Library.shared.playlists.firstIndex(where: { $0.id == p.id }), !name.isEmpty { Library.shared.playlists[i].name = name } }
                Button("Cancel", role: .cancel) {}
            }
    }
}
extension View {
    /// Only playlists get the menu; anything else stays as it is.
    @ViewBuilder func holdPlaylist(_ p: Playlist?) -> some View { if let p { modifier(PlaylistHold(p: p)) } else { self } }
}

/// In the library while music is coming over from Spotify, or when it has a question about it.
struct SpotifyImportRow: View {
    @ObservedObject var im = SpotifyImport.shared
    private var text: String? {
        if im.s.step == .running { return im.working ? (im.left > 0 ? "Bringing over your Spotify music: \(im.left.formatted()) to go" : "Bringing over your Spotify music…") : "Your Spotify music is paused" }
        if im.s.step == .ready { return "Your Spotify music is ready to bring over" }
        if let c = im.s.check?.count, c > 0 { return c == 1 ? "Check one song from Spotify" : "Check \(c) songs from Spotify" }
        let n = im.s.empty?.count ?? 0
        return n > 0 ? (n == 1 ? "Shir has none of the music in one Spotify playlist" : "Shir has none of the music in \(n) Spotify playlists") : nil
    }
    var body: some View {
        if let text {
            NavigationLink { SpotifyImportView() } label: {
                HStack(spacing: 12) {
                    if im.working { ProgressView().tint(.white) } else { Image(systemName: "music.note.list") }
                    Text(text).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }.foregroundStyle(.white).padding(12).background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(Press())
        }
    }
}
