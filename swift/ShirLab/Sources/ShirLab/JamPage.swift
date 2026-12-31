import SwiftUI

// The Jam's screens, laid out like Spotify's: who's in it, what's playing, the queue with who added what, and under the
// dots at the top its options. There is no bar of its own: the small player, the player and the queue simply are the Jam's.

let jamMint = Color(red: 0.42, green: 0.93, blue: 0.78)

/// Someone's initial in their own colour.
struct JamFace: View {
    let id: String, name: String; var size: CGFloat = 34
    private var hue: Double { Double(id.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % 100) / 100 }
    var body: some View {
        Text(String(name.prefix(1)).uppercased()).font(.system(size: size * 0.44, weight: .bold)).foregroundStyle(.black)
            .frame(width: size, height: size).background(Color(hue: hue, saturation: 0.42, brightness: 0.96), in: Circle())
            .accessibilityLabel(name)
    }
}
/// Everyone in the Jam, one circle over the next.
struct JamFaces: View {
    @ObservedObject var j = Jam.shared
    var size: CGFloat = 34, most = 5
    var body: some View {
        let l = j.people
        HStack(spacing: -size * 0.28) {
            ForEach(l.prefix(most), id: \.id) { p in JamFace(id: p.id, name: p.name, size: size).overlay(Circle().stroke(Color(white: 0.09), lineWidth: 2)) }
            if l.count > most { Text("+\(l.count - most)").font(.system(size: size * 0.36, weight: .bold)).foregroundStyle(.white).frame(width: size, height: size).background(Color(white: 0.3), in: Circle()) }
        }
    }
}
extension Jam {
    struct Person: Identifiable { var id: String; var name: String; var host: Bool }
    /// The host first, then in the order they came.
    var people: [Person] {
        members.map { Person(id: $0.key, name: $0.value.name, host: $0.key == info?.host) }
            .sorted { $0.host != $1.host ? $0.host : (members[$0.id]?.joined ?? 0) < (members[$1.id]?.joined ?? 0) }
    }
}

/// The line under the song's title in the small players: the singer, or the Jam, or the device it plays on.
struct MiniLine: View {
    let t: Track; var color = Color.white.opacity(0.7), font = Font.caption
    @ObservedObject var p = Player.shared
    @ObservedObject var j = Jam.shared
    var body: some View {
        if j.code != nil {
            HStack(spacing: 4) {
                Image(systemName: "person.2.wave.2.fill").font(.system(size: 11))
                Text(j.note ?? (j.hosting ? "Your Jam • \(j.members.count)" : j.title)).lineLimit(1)
            }.font(.system(size: 12, weight: .semibold)).foregroundStyle(jamMint)
        }
        else if let a = p.away { AwayLabel(away: a) }
        else { Text(p.loading ? "Loading…" : (p.error ?? t.artistLine)).font(font).foregroundStyle(color).lineLimit(1) }
    }
}
/// In a Jam where nothing plays yet, this stands where the small player will be.
struct JamMini: View {
    @ObservedObject var j = Jam.shared
    var body: some View {
        Button { j.open = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "person.2.wave.2.fill").font(.system(size: 16)).foregroundStyle(jamMint).frame(width: 40, height: 40).background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 1) {
                    Text(j.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(j.note ?? "Add the first song").font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "plus").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white).frame(width: 40, height: 40)
            }
            .padding(8).background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 8)).frame(maxWidth: 460).padding(.horizontal, 8).frame(maxWidth: .infinity)
        }.buttonStyle(Press())
    }
}
/// Opens the Jam from a queue header; nothing at all when there's no Jam.
struct JamButton: View {
    @ObservedObject var j = Jam.shared
    @LabState private var show = false
    var body: some View {
        if j.code != nil {
            Button { show = true } label: { HStack(spacing: 8) { JamFaces(size: 22, most: 3); Text("Jam").font(.system(size: 14, weight: .bold)).foregroundStyle(jamMint) } }
                .buttonStyle(Press()).accessibilityLabel("Open the Jam").sheet(isPresented: $show) { JamSheet() }
        }
    }
}

/// White, mint or grey pill.
private struct JamPill: View {
    let text: String; var icon: String? = nil; var fill = Color.white, ink = Color.black, wide = false
    var body: some View {
        HStack(spacing: 7) { if let icon { Image(systemName: icon).font(.system(size: 14, weight: .bold)) }; Text(text).font(.system(size: 15, weight: .bold)).lineLimit(1) }
            .foregroundStyle(ink).padding(.horizontal, 18).padding(.vertical, wide ? 14 : 9).frame(maxWidth: wide ? .infinity : nil).background(fill, in: Capsule())
    }
}
private struct JamBack: ViewModifier {
    func body(content: Content) -> some View {
        content.foregroundStyle(.white)
            .background(LinearGradient(stops: [.init(color: Color(red: 0.07, green: 0.27, blue: 0.23), location: 0), .init(color: Color(white: 0.07), location: 0.42)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            .presentationDragIndicator(.visible).presentationCornerRadius(38).preferredColorScheme(.dark)
    }
}

struct JamSheet: View {
    @ObservedObject var j = Jam.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Group { if j.code == nil { JamLobby() } else { JamRoom() } }
            .frame(maxWidth: 680).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .modifier(JamBack())
            .onAppear { j.look(true) }.onDisappear { j.look(false) }
            .onChange(of: j.code) { _, c in j.look(c == nil) }
    }
}

// MARK: Starting and joining

struct JamLobby: View {
    @ObservedObject var j = Jam.shared
    @LabState private var typed = ""
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(spacing: 14) {
                    Image(systemName: "person.2.wave.2.fill").font(.system(size: 44)).foregroundStyle(jamMint)
                    Text("Start a Jam").font(.system(size: 26, weight: .bold))
                    Text("One queue for everyone. The music plays from one phone, and friends choose it from theirs.").font(.system(size: 16)).foregroundStyle(spGray).multilineTextAlignment(.center)
                    if let n = j.note { Text(n).font(.subheadline.weight(.semibold)).foregroundStyle(jamMint).multilineTextAlignment(.center) }
                    Button { Task { await j.start() } } label: { JamPill(text: j.busy ? "One moment…" : "Start a Jam", fill: jamMint, wide: true) }.buttonStyle(Press()).disabled(j.busy).padding(.top, 6)
                }.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) { Text("Close to you").font(.system(size: 18, weight: .bold)); if j.near.isEmpty { ProgressView().controlSize(.small) } }
                    if j.near.isEmpty { Text("Jams on phones near you show up here while Shir is open on them.").font(.system(size: 14)).foregroundStyle(spGray) }
                    ForEach(j.near) { n in
                        HStack(spacing: 12) {
                            JamFace(id: n.code, name: n.host, size: 44)
                            Text("\(n.host)’s Jam").font(.system(size: 16, weight: .semibold)).lineLimit(1)
                            Spacer(minLength: 4)
                            Button { Task { await j.join(n.code) } } label: { JamPill(text: "Join") }.buttonStyle(Press()).disabled(j.busy)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 14) {
                    Text("Join with a code").font(.system(size: 18, weight: .bold))
                    HStack(spacing: 10) {
                        TextField("ABCD 2345", text: $typed).textInputAutocapitalization(.characters).autocorrectionDisabled().font(.system(size: 19, weight: .semibold, design: .monospaced))
                            .padding(12).background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 8)).onSubmit { Task { await j.join(typed) } }
                        Button { Task { await j.join(typed) } } label: { JamPill(text: "Join") }.buttonStyle(Press()).disabled(typed.isEmpty || j.busy).opacity(typed.isEmpty ? 0.5 : 1)
                    }
                    Text("Or point the Camera at the QR code on your friend’s phone.").font(.system(size: 14)).foregroundStyle(spGray)
                }
            }.padding(.horizontal, 20).padding(.top, 44).padding(.bottom, 40)
        }
    }
}

// MARK: In the Jam

struct JamRoom: View {
    @ObservedObject var j = Jam.shared
    @ObservedObject var p = Player.shared
    @Environment(\.dismiss) private var dismiss
    @LabState private var inviting = false
    @LabState private var options = false
    @LabState private var adding = false
    struct Row: Identifiable { var id: String; var at: Int; var t: Track }
    /// The same song twice in the queue still makes two rows.
    private var rows: [Row] {
        var seen: [String: Int] = [:]
        return p.queue.enumerated().dropFirst(p.index + 1).prefix(60).map { i, t in seen[t.id, default: 0] += 1; return Row(id: "\(t.id)#\(seen[t.id]!)", at: i, t: t) }
    }
    private func credit(_ t: Track) -> Jam.Credit? { j.credit[p.listed(t) ?? t.id] ?? j.credit[t.id] }
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(j.title).font(.system(size: 16, weight: .bold)).lineLimit(1).padding(.horizontal, 56)
                HStack {
                    Button { dismiss() } label: { Image(systemName: "chevron.down").font(.system(size: 20, weight: .semibold)).frame(width: 44, height: 44, alignment: .leading) }.accessibilityLabel("Close")
                    Spacer()
                    Button { options = true } label: { Image(systemName: "gearshape").font(.system(size: 20, weight: .semibold)).frame(width: 44, height: 44, alignment: .trailing) }.accessibilityLabel("Jam options")
                }.buttonStyle(Press())
            }.padding(.horizontal, 20).padding(.top, 20)
            list
            controls
        }
        .sheet(isPresented: $inviting) { JamInvite() }
        .sheet(isPresented: $options) { JamOptions() }
        .sheet(isPresented: $adding) { JamAdd() }
        .onAppear { if Lab.on { NotificationCenter.default.addObserver(forName: .init("jamLab"), object: nil, queue: .main) { n in let w = n.object as? String; MainActor.assumeIsolated { options = w == "options"; adding = w == "add"; inviting = w == "invite" } } } }
    }
    private var list: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Button { options = true } label: {
                        HStack(spacing: 12) { JamFaces(); Text(j.members.count == 1 ? "Just you" : "\(j.members.count) people").font(.system(size: 14, weight: .semibold)).foregroundStyle(spGray).lineLimit(1) }
                    }.buttonStyle(Press())
                    Spacer(minLength: 4)
                    Button { inviting = true } label: { JamPill(text: "Invite", icon: "person.badge.plus") }.buttonStyle(Press())
                }
                HStack(spacing: 7) {
                    Image(systemName: j.guest && j.hear ? "headphones" : "hifispeaker.fill")
                    Text(j.note ?? (j.hosting ? "Playing from this phone" : j.hear ? "Playing from \(j.hostFirst)’s phone and this one" : "Playing from \(j.hostFirst)’s phone")).lineLimit(2)
                }.font(.system(size: 13, weight: .semibold)).foregroundStyle(jamMint)
                if let t = p.current {
                    Text("Now playing").font(.system(size: 16, weight: .bold)).padding(.top, 8)
                    song(t, on: true)
                } else {
                    Text("Nothing is playing yet. Add a song to get going.").font(.system(size: 15)).foregroundStyle(spGray).padding(.vertical, 12)
                }
                HStack {
                    Text("Next in queue").font(.system(size: 16, weight: .bold)); Spacer()
                    Button { adding = true } label: { JamPill(text: "Add songs", icon: "plus", fill: Color(white: 0.24), ink: .white) }.buttonStyle(Press())
                }.padding(.top, 8)
            }.modifier(JamRowLook())
            Section {
                ForEach(rows) { r in
                    HStack(spacing: 4) {
                        song(r.t).contentShape(Rectangle()).onTapGesture { p.jump(to: r.at) }
                        if j.canDrop(r.t) {
                            Button { withAnimation { p.removeFromQueue(at: r.at) }; Haptics.tab() } label: { Image(systemName: "minus.circle").font(.system(size: 21)).foregroundStyle(spGray).frame(width: 38, height: 44) }
                                .buttonStyle(.borderless).accessibilityLabel("Remove \(r.t.title)")
                        }
                        if j.may { Image(systemName: "line.3.horizontal").font(.system(size: 17, weight: .medium)).foregroundStyle(spGray).frame(width: 26).accessibilityHidden(true) }
                    }
                    .swipeActions(edge: .trailing) { if j.canDrop(r.t) { Button("Remove", role: .destructive) { p.removeFromQueue(at: r.at) } } }
                    .moveDisabled(!j.may)
                }
                .onMove { from, to in let base = p.index + 1; p.moveInQueue(from: IndexSet(from.map { $0 + base }), to: to + base) }
            }.modifier(JamRowLook())
            if !rows.isEmpty, j.may { Section { Text("Hold a song and drag it to change the order.").font(.system(size: 13)).foregroundStyle(spGray) }.modifier(JamRowLook()) }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 10)
    }
    private func song(_ t: Track, on: Bool = false) -> some View {
        HStack(spacing: 12) {
            Artwork(url: t.art, size: on ? 56 : 46).clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title).font(.system(size: 16, weight: on ? .semibold : .regular)).foregroundStyle(on ? spGreen : .white).lineLimit(1)
                HStack(spacing: 6) {
                    if let c = credit(t) { JamFace(id: c.uid, name: c.name, size: 17) }
                    Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
        }
    }
    /// The same buttons as in the player: they work on the Jam.
    @ViewBuilder private var controls: some View {
        if p.current != nil {
            VStack(spacing: 6) {
                SpSeekBar(duration: p.duration)
                HStack(spacing: 0) {
                    Spacer()
                    Button { p.previous() } label: { Image(systemName: "backward.end.fill").font(.system(size: 26)).frame(width: 60, height: 56) }.accessibilityLabel("Previous")
                    Button { p.toggle() } label: {
                        ZStack { Circle().fill(.white).frame(width: 56, height: 56); Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 24)).foregroundStyle(.black) }
                    }.padding(.horizontal, 22).accessibilityLabel(p.isPlaying ? "Pause" : "Play")
                    Button { p.next() } label: { Image(systemName: "forward.end.fill").font(.system(size: 26)).frame(width: 60, height: 56) }.accessibilityLabel("Next")
                    Spacer()
                }.buttonStyle(Press()).opacity(j.may ? 1 : 0.45)
            }.padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 6).background(Color(white: 0.09).ignoresSafeArea(edges: [.bottom, .horizontal]))
        }
    }
}
private struct JamRowLook: ViewModifier {
    func body(content: Content) -> some View { content.listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 16)) }
}

private struct JamTop: View {
    let title: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack {
            Text(title).font(.system(size: 16, weight: .bold))
            HStack { Spacer(); Button("Done") { dismiss() }.font(.system(size: 16, weight: .bold)).frame(height: 44).buttonStyle(Press()) }
        }.padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 6)
    }
}

struct JamInvite: View {
    @ObservedObject var j = Jam.shared
    var body: some View {
        VStack(spacing: 0) {
            JamTop(title: "Invite friends")
            ScrollView {
                VStack(spacing: 18) {
                    if let link = j.link, let code = j.code {
                        if let i = j.qr(link.absoluteString) { Image(uiImage: i).interpolation(.none).resizable().scaledToFit().frame(width: 210, height: 210).padding(16).background(.white, in: RoundedRectangle(cornerRadius: 16)) }
                        Text("Friends point their Camera at this, or type the code in Shir.").font(.system(size: 15)).foregroundStyle(spGray).multilineTextAlignment(.center)
                        Text(code.prefix(4) + " " + code.suffix(4)).font(.system(size: 26, weight: .bold, design: .monospaced)).textSelection(.enabled)
                        ShareLink(item: link, message: Text("Join my Jam on Shir. Code: \(code)")) { JamPill(text: "Share link", icon: "square.and.arrow.up", fill: jamMint, wide: true) }.buttonStyle(Press())
                        if j.hosting { Text("Phones close by also see your Jam by themselves.").font(.system(size: 13)).foregroundStyle(spGray) }
                    }
                }.padding(24).frame(maxWidth: 460).frame(maxWidth: .infinity)
            }
        }.modifier(JamBack())
    }
}

struct JamOptions: View {
    @ObservedObject var j = Jam.shared
    @Environment(\.dismiss) private var dismiss
    @LabState private var ending = false
    private func option(_ title: String, _ text: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) { VStack(alignment: .leading, spacing: 3) { Text(title).font(.system(size: 16, weight: .semibold)); Text(text).font(.system(size: 13)).foregroundStyle(spGray).fixedSize(horizontal: false, vertical: true) } }.tint(spGreen)
    }
    var body: some View {
        VStack(spacing: 0) {
            JamTop(title: "Jam options")
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if j.hosting {
                        option("Let others change what’s playing", "Play, skip, remove songs and change the order. Off: they can only add songs, and remove their own.", Binding(get: { j.info?.control ?? true }, set: { j.set(control: $0) }))
                    } else {
                        option("Hear it on this phone too", "Off: the music comes only from \(j.hostFirst)’s phone, and yours controls it. On: it also plays here, at the same moment.", Binding(get: { j.hear }, set: { j.set(hear: $0) }))
                        if !j.may { Text("\(j.hostFirst) is choosing what plays. You can add songs, and remove your own.").font(.system(size: 14)).foregroundStyle(spGray) }
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        Text("In this Jam").font(.system(size: 18, weight: .bold))
                        ForEach(j.people) { m in
                            HStack(spacing: 12) {
                                JamFace(id: m.id, name: m.name, size: 42)
                                VStack(alignment: .leading, spacing: 2) { Text(m.name).font(.system(size: 16, weight: .semibold)).lineLimit(1); if m.host { Text("Host").font(.system(size: 13)).foregroundStyle(spGray) } }
                                Spacer(minLength: 4)
                                if j.hosting, !m.host { Button { j.remove(m.id) } label: { JamPill(text: "Remove", fill: Color(white: 0.24), ink: .white) }.buttonStyle(Press()) }
                            }
                        }
                    }
                    Button { ending = true } label: { JamPill(text: j.hosting ? "End Jam" : "Leave Jam", fill: Color(white: 0.22), ink: .white, wide: true) }.buttonStyle(Press())
                }.padding(20).frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
        }
        .modifier(JamBack())
        .confirmationDialog(j.hosting ? "End the Jam for everyone?" : "Leave the Jam?", isPresented: $ending, titleVisibility: .visible) { Button(j.hosting ? "End Jam" : "Leave", role: .destructive) { dismiss(); Task { await j.leave() } } }
    }
}

struct JamAdd: View {
    @ObservedObject var j = Jam.shared
    @ObservedObject var p = Player.shared
    @LabState private var q = ""
    @LabState private var found: [Track] = []
    @LabState private var looking = false
    /// Before you search: what you played lately and what you like.
    private var ideas: [Track] {
        var have = Set<String>()
        return (Library.shared.recent.prefix(15) + Library.shared.liked.prefix(30)).filter { $0.videoType != "video" && Kosher.shared.ok($0) && have.insert($0.id).inserted }
    }
    var body: some View {
        VStack(spacing: 0) {
            JamTop(title: "Add songs")
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(spGray)
                TextField("What do you want to hear?", text: $q).autocorrectionDisabled()
                if looking { ProgressView().controlSize(.small) } else if !q.isEmpty { Button { q = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(spGray) }.accessibilityLabel("Clear") }
            }.padding(13).background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 8)).padding(.horizontal, 20).padding(.vertical, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if q.count < 2 { Text("Your songs").font(.system(size: 18, weight: .bold)).padding(.top, 8) }
                    else if found.isEmpty, !looking { Text("Nothing found for “\(q)”.").foregroundStyle(spGray).padding(.top, 8) }
                    ForEach(q.count < 2 ? ideas : found) { t in
                        let inIt = p.queue.dropFirst(p.index).contains { $0.id == t.id }
                        Button { if !inIt { j.add(t) } } label: {
                            HStack(spacing: 12) {
                                Artwork(url: t.art, size: 48).clipShape(RoundedRectangle(cornerRadius: 4))
                                VStack(alignment: .leading, spacing: 3) { Text(t.title).font(.system(size: 16)).lineLimit(1); Text(t.artistLine).font(.system(size: 13)).foregroundStyle(spGray).lineLimit(1) }
                                Spacer(minLength: 4)
                                Image(systemName: inIt ? "checkmark.circle.fill" : "plus.circle").font(.system(size: 25)).foregroundStyle(inIt ? spGreen : spGray)
                            }
                        }.buttonStyle(Press()).accessibilityLabel(inIt ? "\(t.title), in the queue" : "Add \(t.title)")
                    }
                }.padding(.horizontal, 20).padding(.bottom, 30)
            }.scrollDismissesKeyboard(.immediately)
        }
        .frame(maxWidth: 680).frame(maxWidth: .infinity)
        .modifier(JamBack())
        .task(id: q) {
            guard q.count > 1 else { found = []; looking = false; return }
            looking = true
            try? await Task.sleep(nanoseconds: 350_000_000); guard !Task.isCancelled else { return }
            let r = ((try? await Backend.shared.search(q, "song"))?.songs ?? []).filter(Kosher.shared.ok)
            if !Task.isCancelled { found = r; looking = false }
        }
    }
}
