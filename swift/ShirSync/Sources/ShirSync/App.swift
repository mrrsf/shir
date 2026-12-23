import SwiftUI
import UIKit
import UniformTypeIdentifiers

@propertyWrapper struct LabState<Value>: DynamicProperty {      // plain @State (the Pi's compiler can't expand the new macro)
    private var box: SwiftUI.State<Value>
    init(wrappedValue: Value) { box = SwiftUI.State(initialValue: wrappedValue) }
    init() where Value: ExpressibleByNilLiteral { box = SwiftUI.State(initialValue: nil) }
    var wrappedValue: Value { get { box.wrappedValue } nonmutating set { box.wrappedValue = newValue } }
    var projectedValue: Binding<Value> { box.projectedValue }
}

@main struct ShirSyncApp: App {
    init() { _ = Backend.shared; _ = Kosher.shared; _ = AlbumIndex.shared; Demo.start() }
    var body: some Scene { WindowGroup { Root() } }
}

/// Apple's design language as written up in awesome-design-md: white or black canvas with quiet grey cards, one blue for everything
/// you can press, pill buttons, tight semibold headlines, and a single soft shadow kept for artwork. Follows the phone's light/dark setting.
enum UI {
    private static func c(_ l: UInt32, _ d: UInt32) -> Color {
        func u(_ v: UInt32) -> UIColor { UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? u(d) : u(l) })
    }
    static let bg = c(0xFFFFFF, 0x000000), card = c(0xF5F5F7, 0x1D1D1F), ink = c(0x1D1D1F, 0xFFFFFF), soft = c(0x6E6E73, 0xA1A1A6), line = c(0xE0E0E0, 0x333336)
    static let fill = c(0x0066CC, 0x0071E3), link = c(0x0066CC, 0x2997FF), bad = c(0xC9252D, 0xFF6961), off = c(0xE8E8ED, 0x2A2A2C)
    static func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    static func songs(_ n: Int) -> String { n == 1 ? "1 song" : "\(n) songs" }
    /// Hebrew and English side by side without swapping places.
    static func join(_ p: [String]) -> String { "\u{200E}" + p.filter { !$0.isEmpty }.map { "\u{2068}\($0)\u{2069}" }.joined(separator: " · ") }
}
extension Font {
    static func apple(_ size: CGFloat, _ w: Font.Weight = .regular, _ style: Font.TextStyle = .body) -> Font { .system(size: UIFontMetrics(forTextStyle: .body).scaledValue(for: size), weight: w) }
}
struct Press: ButtonStyle { func makeBody(configuration c: Configuration) -> some View { c.label.contentShape(Rectangle()).scaleEffect(c.isPressed ? 0.95 : 1).animation(.easeOut(duration: 0.12), value: c.isPressed) } }

@MainActor final class Nav: ObservableObject { static let shared = Nav(); @Published var tab = 0; @Published var send = false; @Published var path = NavigationPath(); @Published var device = NavigationPath(); @Published var query = "" }

/// Looks for a newer Shir Sync on its install page and offers it with one tap, as Shir does.
@MainActor final class Updater: ObservableObject {
    static let shared = Updater()
    @Published var newVersion: String?
    @Published var hidden: String?
    private let manifest = "https://shirsync.web.app/manifest.plist"
    var mine: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
    func check() {
        Task {
            var r = URLRequest(url: URL(string: manifest + "?t=\(Int(Date().timeIntervalSince1970))")!); r.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (d, _) = try? await URLSession.shared.data(for: r), let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
                  let v = ((p["items"] as? [[String: Any]])?.first?["metadata"] as? [String: Any])?["bundle-version"] as? String else { return }
            newVersion = v.compare(mine, options: .numeric) == .orderedDescending ? v : nil
        }
    }
    func install() {
        guard !Sync.shared.running, let u = URL(string: "itms-services://?action=download-manifest&url=" + (manifest.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? manifest)) else { return }
        UIApplication.shared.open(u) { ok in
            guard ok else { return }
            Task { @MainActor in      // iOS only replaces an app that isn't running: go to the Home Screen, then quit. Picked songs are saved.
                try? await Task.sleep(nanoseconds: 1_200_000_000); UIApplication.shared.perform(NSSelectorFromString("suspend"))
                try? await Task.sleep(nanoseconds: 800_000_000); exit(0)
            }
        }
    }
}
struct UpdateBanner: View {
    @ObservedObject var u = Updater.shared
    @ObservedObject var sync = Sync.shared
    var body: some View {
        if let v = u.newVersion, u.hidden != v, !sync.running {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) { Text("Update available").font(.apple(17, .semibold)).tracking(-0.37).foregroundStyle(UI.ink); Text("Shir Sync \(v)").font(.apple(14)).foregroundStyle(UI.soft) }
                Spacer(); Pill(title: "Update") { u.install() }
                Button { u.hidden = v } label: { Image(systemName: "xmark").font(.apple(14, .semibold)).foregroundStyle(UI.soft).frame(width: 36, height: 44) }.buttonStyle(.plain).accessibilityLabel("Not now")
            }.padding(.leading, 18).padding(.trailing, 6).padding(.vertical, 8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(UI.line, lineWidth: 0.5) }.frame(maxWidth: 560).padding(.horizontal, 14).padding(.top, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

struct Root: View {
    @ObservedObject var acct = Account.shared
    @ObservedObject var nav = Nav.shared
    var body: some View {
        Group {
            if !acct.checked { ZStack { UI.bg.ignoresSafeArea(); ProgressView() } }
            else if !acct.signedIn { SignIn() }
            else {
                TabView(selection: $nav.tab) {
                    MusicTab().tabItem { Label("Music", systemImage: "music.note") }.tag(0)
                    DeviceTab().tabItem { Label("My device", systemImage: "cable.connector") }.tag(1)
                    SettingsTab().tabItem { Label("Settings", systemImage: "gearshape") }.tag(2)
                }
                .sheet(isPresented: $nav.send) { SendSheet() }
            }
        }
        .overlay(alignment: .top) { UpdateBanner() }
        .animation(.snappy, value: Updater.shared.newVersion)
        .onAppear { Updater.shared.check() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in Updater.shared.check() }
        .background(HiddenWeb().frame(width: 2, height: 2).opacity(0.01).accessibilityHidden(true))
        .tint(UI.link)
    }
}
struct HiddenWeb: UIViewRepresentable { func makeUIView(context: Context) -> UIView { Backend.shared.holder }; func updateUIView(_ v: UIView, context: Context) {} }

// MARK: Sign in

struct SignIn: View {
    @LabState private var email = ""
    @LabState private var pw = ""
    @LabState private var busy = false
    @LabState private var note: String?
    @FocusState private var onPw: Bool
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Logo(size: 104).padding(.top, 56)
                Text("Shir Sync").font(.apple(40, .semibold)).tracking(-0.6)
                Text("Put your Shir songs on an MP3 player, a memory card or an Android phone, with just a cable.").multilineTextAlignment(.center).foregroundStyle(UI.soft).padding(.bottom, 12)
                field { TextField("Email", text: $email).textContentType(.username).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.next).onSubmit { onPw = true } }
                field { SecureField("Password", text: $pw).textContentType(.password).focused($onPw).submitLabel(.go).onSubmit(go) }
                BigButton(title: busy ? "Signing in…" : "Sign in", icon: nil, on: !busy && !email.isEmpty && !pw.isEmpty, action: go)
                if let note { Text(note).font(.callout).multilineTextAlignment(.center) }
                Button("Forgot password?") { Task { do { try await Account.shared.reset(email); note = "Check your email for a link to choose a new password." } catch { note = "Type your email first." } } }
                Text("Use your Shir account. Don't have one? Make it in the Shir app.").font(.footnote).foregroundStyle(UI.soft).multilineTextAlignment(.center)
            }.padding(24).frame(maxWidth: 460).frame(maxWidth: .infinity)
        }.scrollDismissesKeyboard(.interactively).background(UI.bg.ignoresSafeArea())
    }
    private func field<C: View>(@ViewBuilder _ c: () -> C) -> some View { c().padding(16).background(UI.card, in: RoundedRectangle(cornerRadius: 14)) }
    private func go() {
        guard !busy, !email.isEmpty, !pw.isEmpty else { return }
        busy = true; note = nil
        Task { do { try await Account.shared.signIn(email.trimmingCharacters(in: .whitespaces), pw) } catch { note = error.localizedDescription }; busy = false }
    }
}
struct Logo: View { var size: CGFloat
    var body: some View {
        Group { if let u = Backend.resourceBundle.url(forResource: "logo", withExtension: "png"), let i = UIImage(contentsOfFile: u.path) { Image(uiImage: i).resizable() } else { UI.card } }
            .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)).accessibilityHidden(true)
    }
}
struct BigButton: View { var title: String; var icon: String?; var on = true; var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) { if let icon { Image(systemName: icon) }; Text(title) }.font(.apple(17, .semibold)).tracking(-0.37).foregroundStyle(on ? .white : UI.soft).frame(maxWidth: .infinity).padding(.vertical, 15)
                .background(on ? UI.fill : UI.off, in: Capsule())
        }.buttonStyle(Press()).disabled(!on)
    }
}

struct Empty: View { var icon: String, title: String, text: String
    var body: some View { VStack(spacing: 10) { Image(systemName: icon).font(.system(size: 38)).foregroundStyle(UI.link); Text(title).font(.headline); Text(text).font(.subheadline).foregroundStyle(UI.soft).multilineTextAlignment(.center) }.frame(maxWidth: .infinity).padding(.vertical, 34) } }
extension View { func row() -> some View { listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20)) } }
struct Flow: Layout { var gap: CGFloat = 9
    private func place(_ w: CGFloat, _ s: Subviews) -> ([CGPoint], CGFloat) { var p: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, h: CGFloat = 0
        for v in s { let z = v.sizeThatFits(.unspecified); if x > 0, x + z.width > w { x = 0; y += h + gap; h = 0 }; p.append(CGPoint(x: x, y: y)); x += z.width + gap; h = max(h, z.height) }; return (p, y + h) }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { let w = proposal.width ?? 320; return CGSize(width: w, height: place(w, subviews).1) }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) { for (v, p) in zip(subviews, place(b.width, subviews).0) { v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified) } }
}

// MARK: Sending

struct SendSheet: View {
    @ObservedObject var sync = Sync.shared
    @ObservedObject var d = Devices.shared
    @ObservedObject var prefs = Prefs.shared
    @Environment(\.dismiss) private var dismiss
    @LabState private var clear = false
    private var fits: Bool { !d.ready || d.free == 0 || sync.bytes < d.free }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header.padding(20)
                List {
                    ForEach(sync.picks) { p in
                        HStack(spacing: 12) {
                            Art(thumb: p.track.art, size: 44)
                            VStack(alignment: .leading, spacing: 2) { Text(p.track.title).font(.body.weight(.medium)).lineLimit(1); note(p) }
                            Spacer(); mark(p)
                        }.row().swipeActions { if !sync.running { Button("Remove", role: .destructive) { sync.remove([p.id]) } } }
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden)
                footer.padding(.horizontal, 20).padding(.vertical, 12)
            }
            .background(UI.bg.ignoresSafeArea()).navigationTitle("Songs to send").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { if !sync.running, sync.phase != .finished, !sync.picks.isEmpty { Button("Clear") { clear = true } } }
                ToolbarItem(placement: .confirmationAction) { Button("Close") { dismiss() } }
            }
            .confirmationDialog("Take all songs off this list?", isPresented: $clear, titleVisibility: .visible) { Button("Clear the list", role: .destructive) { sync.empty(); dismiss() } } message: { Text("Songs already on your device stay there.") }
        }.tint(UI.link)
    }
    @ViewBuilder private func note(_ p: Pick) -> some View {
        if case let .failed(m)? = sync.marks[p.id] { Text(m).font(.footnote).foregroundStyle(UI.bad).lineLimit(2) }
        else { Text(sync.marks[p.id] == .already ? "Already on it" : p.playlist ?? p.track.artistLine).font(.footnote).foregroundStyle(UI.soft).lineLimit(1) }
    }
    @ViewBuilder private func mark(_ p: Pick) -> some View {
        switch sync.marks[p.id] {
        case .getting, .copying: ProgressView().accessibilityLabel("Copying")
        case .done, .already: Image(systemName: "checkmark.circle.fill").foregroundStyle(UI.link).accessibilityLabel("Done")
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(UI.bad).accessibilityLabel("Failed")
        case .waiting: Image(systemName: "circle").foregroundStyle(UI.soft).accessibilityLabel("Waiting")
        case nil: Button { sync.remove([p.id]) } label: { Image(systemName: "xmark").font(.subheadline.bold()).foregroundStyle(UI.soft).frame(width: 40, height: 40) }.buttonStyle(.plain).accessibilityLabel("Remove \(p.track.title)")
        }
    }
    private var header: some View {
        VStack(spacing: 14) {
            switch sync.phase {
            case .running:
                Text("\(min(sync.finished + 1, sync.picks.count)) of \(sync.picks.count)").font(.system(size: 44, weight: .semibold, design: .default)).monospacedDigit().contentTransition(.numericText())
                ProgressView(value: Double(sync.finished), total: Double(max(1, sync.picks.count))).tint(UI.link)
                Text("Keep the cable in and this app open").font(.subheadline).foregroundStyle(UI.soft)
            case .finished:
                let all = sync.sent == sync.picks.count
                Image(systemName: all ? "checkmark.circle.fill" : "exclamationmark.circle.fill").font(.system(size: 58)).foregroundStyle(all ? UI.link : UI.bad)
                Text(all ? "All done" : sync.sent == 0 ? "No songs were sent" : "\(sync.sent) of \(sync.picks.count) sent").font(.apple(24, .semibold)).tracking(-0.4)
                Text(sync.sent == sync.picks.count ? "You can unplug \(d.name.isEmpty ? "it" : d.name) now." : "The ones that didn't work are marked below. They stay on your list, so you can try again.").font(.subheadline).foregroundStyle(UI.soft).multilineTextAlignment(.center)
                if let p = d.target as? PhoneTarget, sync.sent > 0 { AuxioHelp(home: p.home, lists: sync.madeLists) }
            case let .stopped(m):
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 40)).foregroundStyle(UI.bad); Text(m).font(.subheadline).multilineTextAlignment(.center)
            case .idle:
                HStack { stat(UI.songs(sync.picks.count), "about \(UI.size(sync.bytes))"); Divider().frame(height: 40); stat(d.ready ? d.name : "Not plugged in", d.ready ? "\(UI.size(d.free)) free" : "\(sync.readyCount) of \(sync.picks.count) ready") }
                    .padding(16).background(UI.card, in: RoundedRectangle(cornerRadius: 18))
            }
        }.frame(maxWidth: .infinity).animation(.snappy, value: sync.finished)
    }
    private func stat(_ a: String, _ b: String) -> some View { VStack(spacing: 4) { Text(a).font(.headline).lineLimit(1).minimumScaleFactor(0.7); Text(b).font(.footnote).foregroundStyle(UI.soft) }.frame(maxWidth: .infinity) }
    @ViewBuilder private var footer: some View {
        switch sync.phase {
        case .running: Button("Stop") { sync.stop() }.font(.headline).padding(12)
        case .finished:
            VStack(spacing: 10) {
                if sync.sent < sync.picks.count, d.ready { BigButton(title: "Try those again", icon: "arrow.clockwise") { sync.finish(); sync.start() } ; Button("Done") { sync.finish(); dismiss() }.font(.headline).padding(8) }
                else { BigButton(title: "Done", icon: nil) { sync.finish(); dismiss() } }
            }
        default:
            VStack(spacing: 10) {
                if !fits { Text("These need more space than there is. Take some off, or choose “Save space” in Settings.").font(.footnote).foregroundStyle(UI.bad).multilineTextAlignment(.center) }
                if d.ready { BigButton(title: "Send to \(d.name)", icon: "arrow.down.to.line", on: !sync.picks.isEmpty && fits) { sync.start() } }
                else { BigButton(title: "Plug in your device", icon: "cable.connector") { dismiss(); Nav.shared.tab = 1 } }
            }
        }
    }
}

// MARK: Device

struct DeviceTab: View {
    @ObservedObject var nav = Nav.shared
    @ObservedObject var d = Devices.shared
    @ObservedObject var sync = Sync.shared
    @LabState private var pick = false
    @LabState private var remove: [DeviceSong] = []
    @LabState private var ask = false
    @LabState private var note: String?
    @LabState private var last: URL?
    private var groups: [(String, [DeviceSong])] { Dictionary(grouping: d.songs, by: \.folder).sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending } }
    var body: some View {
        NavigationStack(path: $nav.device) {
            List {
                Picker("What are you plugging in?", selection: Binding(get: { d.kind }, set: { d.choose($0) })) { Text("MP3 player or card").tag(Devices.Kind.player); Text("Android phone").tag(Devices.Kind.phone) }
                    .pickerStyle(.segmented).disabled(sync.running).row()
                if d.ready { connected } else if d.kind == .player { player } else { phone }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).background(UI.bg.ignoresSafeArea()).navigationTitle("My device")
            .refreshable { await d.refresh() }.safeAreaInset(edge: .bottom) { SendBar() }
            .navigationDestination(for: Folder.self) { FilesView(folder: $0.item) }
            .onAppear { if d.kind == .phone { d.startPhone() } }
            .fileImporter(isPresented: $pick, allowedContentTypes: [.folder]) { if case let .success(u) = $0 { last = u; d.pick(u) } }
            .alert("That folder is on this iPhone", isPresented: $d.warnOnPhone) { Button("Choose again") { pick = true }; Button("Use it anyway") { if let last { d.pick(last, anyway: true) } }; Button("Cancel", role: .cancel) {} } message: { Text("Pick the player in the list under Locations instead. If it isn't there, check the cable.") }
            .alert(remove.count == 1 ? "Remove this song?" : "Remove \(remove.count) songs?", isPresented: $ask) { Button("Remove", role: .destructive) { let r = remove; Task { note = await d.remove(r) } }; Button("Cancel", role: .cancel) {} } message: { Text("They come off \(d.name). You can send them again any time.") }
            .alert("Something didn't come off", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) { Button("OK") {} } message: { Text(note ?? "") }
        }
    }
    @ViewBuilder private var connected: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: d.kind == .phone ? "candybarphone" : "ipod").font(.system(size: 34)).frame(width: 60, height: 60).background(UI.bg, in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) { Text(d.name).font(.apple(21, .semibold)).tracking(-0.3).lineLimit(1); Label("Connected", systemImage: "checkmark.circle.fill").font(.subheadline).foregroundStyle(UI.link) }
            }
            if d.total > 0 {
                ProgressView(value: Double(max(0, d.total - d.free)), total: Double(d.total)).tint(UI.link)
                Text("\(UI.size(d.free)) free of \(UI.size(d.total)) · room for about \(max(0, d.free / (Int64(Prefs.shared.kbps) * 30_000)).formatted()) songs").font(.footnote).foregroundStyle(UI.soft)
            }
            if d.phoneStorages.count > 1 { Menu("Save songs to…") { ForEach(d.phoneStorages, id: \.id) { s in Button(s.name.isEmpty ? "Storage" : s.name) { d.useStorage(s.id) } } } }
            NavigationLink(value: Folder(item: nil)) { Label("Browse all files", systemImage: "folder").font(.apple(17)).foregroundStyle(UI.link).frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 44).contentShape(Rectangle()) }.disabled(sync.running)
            if d.kind == .player { Button("Use a different player") { pick = true }.font(.subheadline).disabled(sync.running) }
        }.padding(18).background(UI.card, in: RoundedRectangle(cornerRadius: 18)).buttonStyle(.borderless).row()
        if d.loading && d.songs.isEmpty { ProgressView().frame(maxWidth: .infinity).padding().row() }
        else if d.songs.isEmpty { Empty(icon: "music.note", title: "No Shir songs on it yet", text: "Pick some in Music, then tap Review.").row() }
        else {
            Heading("\(UI.songs(d.songs.count)) from Shir").row()
            ForEach(groups, id: \.0) { g, s in
                DisclosureGroup {
                    ForEach(s) { x in Text(x.title).lineLimit(1).swipeActions { Button("Remove", role: .destructive) { remove = [x]; ask = true } } }
                    Button("Remove all of these", role: .destructive) { remove = s; ask = true }.disabled(sync.running)
                } label: { VStack(alignment: .leading, spacing: 2) { Text(g).font(.body.weight(.medium)).lineLimit(1); Text(UI.songs(s.count)).font(.footnote).foregroundStyle(UI.soft) } }.row()
            }
        }
    }
    private func hero(_ icon: String) -> some View {
        HStack(spacing: 14) { Image(systemName: "iphone"); Image(systemName: "cable.connector.horizontal").foregroundStyle(UI.link); Image(systemName: icon) }.font(.system(size: 46, weight: .light)).frame(maxWidth: .infinity).padding(.vertical, 26).accessibilityHidden(true)
    }
    @ViewBuilder private var player: some View {
        VStack(spacing: 18) {
            hero("ipod")
            Step(1, "Plug the player into this iPhone with a USB-C cable. For a memory card, use a card reader.")
            Step(2, "If the player asks, choose USB drive or file transfer.")
            Step(3, "Tap the button and pick the player under Locations. If its name isn't there, tap Browse first. Then tap Open.")
            BigButton(title: "Choose my player", icon: "folder") { pick = true }
            Text("Next time it connects by itself. If it doesn't, choose it again here. iPhones with a Lightning port need Apple's Camera Adapter.").font(.footnote).foregroundStyle(UI.soft).multilineTextAlignment(.center)
        }.row()
    }
    @ViewBuilder private var phone: some View {
        VStack(spacing: 18) {
            hero("candybarphone")
            Step(1, "Unlock the Android phone and plug it into this iPhone.")
            Step(2, "On the Android, pull down the notifications and tap the USB one.")
            Step(3, "Choose Photo transfer (PTP). If that doesn't work, try File transfer.")
            switch d.state {
            case .connecting: HStack(spacing: 10) { ProgressView(); Text("Connecting to \(d.name)…") }.padding()
            case let .trouble(m): Text(m).font(.callout).foregroundStyle(UI.bad).multilineTextAlignment(.center); BigButton(title: "Try again", icon: "arrow.clockwise") { d.retryPhone() }
            default: HStack(spacing: 10) { ProgressView(); Text("Looking for the phone…").foregroundStyle(UI.soft) }.padding(6); Button("Look again") { d.retryPhone() }
            }
            Text("Nothing gets installed on the Android phone. Songs show up in its music player, such as Auxio. Some kosher phones block this. A memory card works for those.").font(.footnote).foregroundStyle(UI.soft).multilineTextAlignment(.center)
        }.buttonStyle(.borderless).row()
    }
}
/// How the songs show up in Auxio, the music player on many kosher phones.
struct AuxioHelp: View { var home: String; var lists: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("On the phone").font(.apple(17, .semibold))
            Text("Open Auxio. If the songs aren't there yet, go to Settings, then Refresh music.")
            if home != "Music" { Text("Still missing? In Auxio's Settings, open Music sources and add the folder \(home)/Shir.") }
            if !lists.isEmpty { Text("For \(lists.count == 1 ? "the playlist \u{2068}\(lists[0])\u{2069}" : "the playlists"), look in Auxio's Genres tab: it's there already. To keep the songs in order, use Import playlist in the Playlists tab and pick it in \(home)/Shir/Playlists.") }
            Text("Tip: turn on Volume normalization in Auxio's Settings, and every Shir song plays equally loud.")
        }.font(.apple(14)).foregroundStyle(UI.ink).frame(maxWidth: .infinity, alignment: .leading).padding(16).background(UI.card, in: RoundedRectangle(cornerRadius: 18))
    }
}
struct Step: View { var n: Int, t: String; init(_ n: Int, _ t: String) { self.n = n; self.t = t }
    var body: some View { HStack(alignment: .top, spacing: 14) { Text("\(n)").font(.headline).frame(width: 32, height: 32).background(UI.card, in: Circle()); Text(t).fixedSize(horizontal: false, vertical: true).padding(.top, 5); Spacer(minLength: 0) }.accessibilityElement(children: .combine) } }

// MARK: Settings

struct SettingsTab: View {
    @ObservedObject var p = Prefs.shared
    @ObservedObject var k = Kosher.shared
    @ObservedObject var a = Account.shared
    @LabState private var out = false
    @LabState private var copied = false
    var body: some View {
        NavigationStack {
            Form {
                Section { Picker("Sound quality", selection: $p.kbps) { Text("Best").tag(192); Text("Save space").tag(128) } } footer: { Text("Best uses about 6 MB a song, Save space about 4 MB.") }
                Section { Toggle("Hebrew names in English letters", isOn: $p.latin) } footer: { Text("Turn this on only if Hebrew songs show as boxes or question marks on your player.") }
                Section { Toggle("Female music", isOn: $k.female) } footer: { Text("Off: songs with women singing are left out. The kosher filter is always on.") }
                Section("Account") { Text(a.email ?? ""); if !a.verified { Text("Tap the link in Shir's email to confirm your address.").foregroundStyle(UI.bad) }; Button("Sign out of Shir Sync", role: .destructive) { out = true } }
                Section { Button(copied ? "Copied" : "Copy the log") { UIPasteboard.general.string = "Shir Sync \(Updater.shared.mine)\n" + Backend.shared.log.joined(separator: "\n"); copied = true } } footer: { Text("Send this to whoever gave you the app if something doesn't work.\n\nVersion \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")") }
            }.scrollContentBackground(.hidden).background(UI.bg.ignoresSafeArea()).navigationTitle("Settings").disabled(Sync.shared.running)
            .confirmationDialog("Sign out of Shir Sync?", isPresented: $out, titleVisibility: .visible) { Button("Sign out", role: .destructive) { a.signOut() } } message: { Text("The Shir app stays signed in.") }
        }
    }
}

/// Only for the automatic pictures on GitHub's simulator; not in the app people install.
@MainActor enum Demo {
    #if DEBUG
    /// A sound file to use instead of YouTube, which refuses GitHub's machines.
    static let file: URL? = { let a = ProcessInfo.processInfo.arguments; return a.firstIndex(of: "-file").flatMap { a.indices.contains($0 + 1) ? URL(fileURLWithPath: a[$0 + 1]) : nil } }()
    static func start() {
        guard ProcessInfo.processInfo.arguments.contains("-demo") else { return }
        Task {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            func shot(_ n: String, wait: Double = 3) async {      // GitHub's Mac leaves a file here once the picture is taken
                try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)); print("SHOT", n); fflush(stdout)
                for _ in 0..<300 where !FileManager.default.fileExists(atPath: docs.appendingPathComponent("shot-" + n).path) { try? await Task.sleep(nanoseconds: 300_000_000) }
            }
            Account.shared.demo(.init()); let s = Sync.shared; s.empty()
            await Backend.shared.waitReady(); try? await Task.sleep(nanoseconds: 4_000_000_000)
            let r = try? await Backend.shared.search("Ishay Ribo", nil), more = try? await Backend.shared.search("Ishay Ribo", "song"), all = ((more?.songs ?? []) + (r?.songs ?? [])).filter(Kosher.shared.ok), al = (r?.albums ?? []).filter(Kosher.shared.ok)
            print("FOUND", all.count, al.count)
            Account.shared.demo(.init(liked: all, playlists: [LibPlaylist(id: "a", name: "Shabbos Table", tracks: Array(all.prefix(3)))], downloads: Array(all.prefix(2)), followed: (r?.artists ?? []).filter(Kosher.shared.ok)))
            Suggest.shared.demo(all); Suggest.shared.start()
            for _ in 0..<60 where Suggest.shared.ready.count < 3 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            await shot("1-music"); Updater.shared.newVersion = "9.9"; await shot("1b-update"); Updater.shared.newVersion = nil
            if let w = try? await Backend.shared.search("Whispers Of The Heart 2", "album") { print("SEARCH", w.albums.filter(Kosher.shared.ok).map { $0.title + "/" + $0.artists.map(\.name).joined() }) }
            Nav.shared.query = "Whispers of the heart"; try? await Task.sleep(nanoseconds: 14_000_000_000); await shot("1c-search"); Nav.shared.query = ""; try? await Task.sleep(nanoseconds: 1_000_000_000)
            for a in al { if let p = try? await Backend.shared.album(a.id) { print("ALBUM", a.title, p.songs.filter(Kosher.shared.ok).count, "of", p.songs.count) } }
            if let a = al.first { Nav.shared.path.append(Route.album(a)); await shot("2-album"); Nav.shared.path = NavigationPath() }
            if let a = (r?.artists ?? []).first(where: Kosher.shared.ok) {
                Nav.shared.path.append(Route.artist(a)); await shot("2b-artist", wait: 1.5); let c = Catalog.of(a)
                for _ in 0..<60 where !c.done { try? await Task.sleep(nanoseconds: 500_000_000) }
                print("CATALOG", c.artist.name, c.releases.count, "releases", c.count, "songs", c.missed, "missed", c.groups.prefix(4).map { ($0.title, $0.picks.count) })
                await shot("2c-artist-done"); Nav.shared.path.append(Route.everything(a)); await shot("2d-all"); Nav.shared.path = NavigationPath()
            }
            Nav.shared.path.append(Route.mix(Suggest.themes[0])); await shot("2e-mix", wait: 5); print("THEME", await Suggest.shared.songs(Suggest.themes[0]).map { $0.title + "/" + $0.artistLine }); Nav.shared.path = NavigationPath()
            Nav.shared.tab = 1; await shot("3-player"); Devices.shared.choose(.phone); await shot("4-phone")
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ECHO MINI"); try? FileManager.default.removeItem(at: dir); try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            Devices.shared.choose(.player); await Devices.shared.demo(DriveTarget(dir), "ECHO MINI")
            s.add(all.prefix(3).map { Pick(track: $0, album: $0.album?.name ?? "") }); s.add(all.prefix(1).enumerated().map { Pick(track: $1, number: $0 + 1, playlist: "Shabbos Table") })
            Nav.shared.send = true; await shot("5-review"); s.start(); await shot("6-sending", wait: 0.4)
            for _ in 0..<120 where s.running { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            print("RESULT", s.phase, s.sent, s.marks.values); await shot("7-done"); Nav.shared.send = false; s.finish()
            for x in Devices.shared.songs { print("FILE", x.id, x.size) }
            let out = docs.appendingPathComponent("sent"); try? FileManager.default.removeItem(at: out); try? FileManager.default.copyItem(at: dir, to: out)
            await shot("8-device")
            let pics = dir.appendingPathComponent("Photos"); try? FileManager.default.createDirectory(at: pics, withIntermediateDirectories: true); try? Data("Shopping list".utf8).write(to: dir.appendingPathComponent("Notes.txt")); try? Data(count: 2_400_000).write(to: pics.appendingPathComponent("IMG_0001.jpg")); try? Data(count: 54_000_000).write(to: dir.appendingPathComponent("Chasunah.mp4"))
            Nav.shared.device.append(Folder(item: nil)); await shot("8b-files"); if let t = Devices.shared.target, let l = try? await t.list(nil, soFar: { _ in }) {
                print("FILES", l.map { "\($0.name) \($0.isFolder) \($0.size)" }.sorted())
                if let n = l.first(where: { $0.name == "Notes.txt" }) { let c = try? await t.fetch(n); print("OPENED", c.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "nothing"); print("ERASE", await Devices.shared.erase([n]) ?? "ok", (try? await t.list(nil, soFar: { _ in }).count) ?? -1) } }
            Nav.shared.device = NavigationPath(); if let f = Devices.shared.songs.first { _ = await Devices.shared.remove([f]); print("AFTER REMOVE", Devices.shared.songs.count) }
            s.add(all.prefix(3).map { Pick(track: $0, album: $0.album?.name ?? "") }); s.start(); while s.running { try? await Task.sleep(nanoseconds: 300_000_000) }
            print("AGAIN", s.sent, s.marks.values.filter { $0 == .already }.count, "already,", Devices.shared.songs.count, "on it"); s.finish(); s.empty()
            Nav.shared.tab = 2; await shot("9-settings"); Account.shared.signOut(); await shot("10-signin")
            Backend.shared.log.suffix(40).forEach { print("LOG", $0) }; print("DEMO DONE"); fflush(stdout)
        }
    }
    #else
    static func start() {}
    #endif
}
