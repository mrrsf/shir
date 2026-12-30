import SwiftUI
import ShirKosher

/// Several singers on one song or album: which one to open, as in Spotify (photo, name, arrow).
struct ArtistChoice: Identifiable { let id = UUID(); let artists: [ArtistRef] }

struct ArtistRows: View {
    let artists: [ArtistRef]
    let pick: (ArtistRef) -> Void
    var body: some View { ForEach(Array(artists.enumerated()), id: \.offset) { _, a in ArtistRow(a: a, pick: pick) } }
}

private struct ArtistRow: View {
    let a: ArtistRef
    let pick: (ArtistRef) -> Void
    @LabState private var photo = ""
    @LabState private var found: ArtistRef?          // YouTube gave only the name: his page, looked up
    private var ref: ArtistRef { found ?? a }
    var body: some View {
        Button { if !ref.id.isEmpty { pick(ref) } } label: {
            HStack(spacing: 14) {
                Artwork(url: photo, size: 52, round: true)
                    .background { if photo.isEmpty { Image(systemName: "person.fill").font(.system(size: 22)).foregroundStyle(.secondary) } }
                Text(a.name).font(.system(size: 17)).foregroundStyle(.white).lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 17, weight: .medium)).foregroundStyle(spGray).opacity(ref.id.isEmpty ? 0 : 1)
            }
            .padding(.horizontal, 20).frame(height: 70).contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .task(id: a) { await look() }
    }
    private func look() async {
        if a.id.isEmpty {
            let n = KosherWhitelist.normalize(a.name)
            guard let hit = try? await Backend.shared.search(a.name, "artist").artists.first(where: { KosherWhitelist.normalize($0.name) == n && Kosher.shared.ok($0) }) else { return }
            found = ArtistRef(name: a.name, id: hit.id); photo = hit.thumb
        } else if let t = Hints.artists[a.id]?.thumb ?? Backend.shared.cachedArtist(a.id)?.thumb, !t.isEmpty { photo = t }
        else if let p = try? await Backend.shared.artist(a.id) { photo = p.thumb; Hints.note(ArtistItem(id: a.id, name: a.name, thumb: p.thumb)) }
    }
}

struct ArtistSheet: View {
    let choice: ArtistChoice
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            Text("Artists").font(.system(size: 17, weight: .bold)).foregroundStyle(.white).padding(.top, 34).padding(.bottom, 16)
            Divider().overlay(Color.white.opacity(0.12))
            ScrollView {
                VStack(spacing: 0) {
                    ArtistRows(artists: choice.artists) { a in
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { Nav.shared.openArtist(a) }
                    }
                }.padding(.vertical, 6)
            }.scrollBounceBehavior(.basedOnSize)
        }
        // As tall as the names need; iOS draws the glass behind it.
        .presentationDetents([.height(min(CGFloat(choice.artists.count) * 70 + 110, 520))])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }
}

/// Shows the sheet from whatever is in front: the full-screen player when it's open, otherwise the page.
struct ArtistPicking: ViewModifier {
    var player = false
    @ObservedObject private var nav = Nav.shared
    func body(content: Content) -> some View {
        content
            .onAppear { if player { nav.playerInFront = true } }
            .onDisappear { if player { nav.playerInFront = false } }
            .sheet(item: Binding(get: { nav.playerInFront == player ? nav.choosing : nil }, set: { if $0 == nil, nav.playerInFront == player { nav.choosing = nil } })) { ArtistSheet(choice: $0) }
    }
}
