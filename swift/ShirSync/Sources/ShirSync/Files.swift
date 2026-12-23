import SwiftUI
import QuickLook

struct Folder: Hashable { var item: FileItem? }

/// Everything on the player, card or phone: look around, open, save to this iPhone, delete.
struct FilesView: View {
    var folder: FileItem?
    enum Order: String, CaseIterable { case name = "Name", newest = "Newest first", biggest = "Biggest first" }
    @ObservedObject var d = Devices.shared
    @AppStorage("fileOrder") private var order = Order.name.rawValue
    @LabState private var items: [FileItem]?
    @LabState private var loading = false
    @LabState private var trouble: String?
    @LabState private var find = ""
    @LabState private var picking = false
    @LabState private var picked = Set<FileItem.Ref>()
    @LabState private var fetching: String?
    @LabState private var job: Task<Void, Never>?
    @LabState private var open: URL?
    @LabState private var share: Shared?
    @LabState private var doomed: [FileItem] = []
    @LabState private var ask = false
    @LabState private var note: String?
    struct Shared: Identifiable { let id = UUID(); var urls: [URL] }

    private var shown: [FileItem] {
        let f = find.trimmingCharacters(in: .whitespaces), l = (items ?? []).filter { f.isEmpty || $0.name.localizedCaseInsensitiveContains(f) }
        return l.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            switch Order(rawValue: order) ?? .name {
            case .newest where a.date != b.date: return (a.date ?? .distantPast) > (b.date ?? .distantPast)
            case .biggest where a.size != b.size: return a.size > b.size
            default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }
    private var chosen: [FileItem] { (items ?? []).filter { picked.contains($0.ref) } }
    /// Photo transfer mode only opens two folders on Android.
    private var photosOnly: Bool { folder == nil && d.kind == .phone && !(items ?? []).isEmpty && !(items ?? []).contains { $0.name == "Music" || $0.name == "Download" } }

    var body: some View {
        List {
            if !d.ready { Empty(icon: "cable.connector.slash", title: "It's been unplugged", text: "Plug it in again to see its files.").row() }
            else if let trouble { Empty(icon: "exclamationmark.triangle", title: "Couldn't open this folder", text: trouble).row(); Pill(title: "Try again") { Task { await load() } }.frame(maxWidth: .infinity).row() }
            else if items == nil { Wait(t: "Opening…").row() }
            else if shown.isEmpty, !loading { Empty(icon: "folder", title: find.isEmpty ? "Nothing in here" : "No files with that name", text: find.isEmpty ? "This folder is empty." : "This only looks in the folder you're in.").row() }
            else {
                ForEach(shown) { f in row(f) }
                if loading { Wait(t: "\((items ?? []).count) so far…").row() }
                else { Text(count).font(.apple(14)).foregroundStyle(UI.soft).frame(maxWidth: .infinity).padding(.vertical, 14).row() }
                if photosOnly { Text("In Photo transfer mode, Android only shows these folders. To see everything, choose File transfer on the phone. It may not connect to an iPhone that way.").font(.apple(14)).foregroundStyle(UI.soft).row() }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(UI.bg.ignoresSafeArea())
        .navigationTitle(folder?.name ?? d.name).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $find, prompt: "Find in this folder").autocorrectionDisabled()
        .refreshable { await load() }
        .task { if folder == nil { Copies.clear() }; if items == nil { await load() } }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if picking { Button("Done") { picking = false; picked = [] } }
                else {
                    Menu { Picker("Sort by", selection: $order) { ForEach(Order.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) } } } label: { Image(systemName: "arrow.up.arrow.down").accessibilityLabel("Sort") }
                    Button("Select") { picking = true }.disabled(items?.isEmpty ?? true)
                }
            }
        }
        .safeAreaInset(edge: .bottom) { if picking { bar } }
        .overlay { if let fetching { busy(fetching) } }
        .quickLookPreview($open)
        .sheet(item: $share) { ShareSheet(urls: $0.urls) }
        .alert(question, isPresented: $ask) {
            Button("Delete", role: .destructive) { let l = doomed; Task { note = await d.erase(l); picking = false; picked = []; await load() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(doomed.contains(where: \.isFolder) ? "Everything inside goes too. This can't be undone." : "This can't be undone.") }
        .alert("That didn't work", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) { Button("OK") {} } message: { Text(note ?? "") }
    }
    private var count: String {
        let f = shown.filter(\.isFolder).count, n = shown.count - f, size = shown.reduce(Int64(0)) { $0 + Int64($1.size) }
        return UI.join([f == 0 ? "" : f == 1 ? "1 folder" : "\(f) folders", n == 0 ? "" : n == 1 ? "1 file" : "\(n) files", n == 0 ? "" : UI.size(size)])
    }
    private var question: String { doomed.count == 1 ? "Delete \u{2068}\(doomed[0].name)\u{2069}?" : "Delete these \(doomed.count) items?" }

    @ViewBuilder private func row(_ f: FileItem) -> some View {
        let label = HStack(spacing: 14) {
            if picking { Image(systemName: picked.contains(f.ref) ? "checkmark.circle.fill" : "circle").font(.apple(22)).foregroundStyle(picked.contains(f.ref) ? UI.link : UI.soft) }
            Image(systemName: icon(f)).font(.apple(22)).foregroundStyle(f.isFolder ? UI.link : UI.soft).frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(f.name).font(.apple(17)).tracking(-0.37).foregroundStyle(UI.ink).lineLimit(2)
                let info = UI.join([f.isFolder ? "" : UI.size(Int64(f.size)), f.date.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? ""])
                if info.count > 1 { Text(info).font(.apple(14)).foregroundStyle(UI.soft) }
            }
            Spacer(minLength: 0)
        }.frame(minHeight: 48).contentShape(Rectangle())
        Group {
            if picking { Button { if !picked.insert(f.ref).inserted { picked.remove(f.ref) } } label: { label } }
            else if f.isFolder { NavigationLink(value: Folder(item: f)) { label } }
            else { Button { get([f]) { open = $0.first } } label: { label } }
        }
        .buttonStyle(.plain).row()
        .swipeActions { if !picking { Button("Delete", role: .destructive) { doomed = [f]; ask = true }; if !f.isFolder { Button("Share") { get([f]) { share = Shared(urls: $0) } }.tint(UI.fill) } } }
        .contextMenu {
            if !picking {
                if !f.isFolder { Button { get([f]) { open = $0.first } } label: { Label("Open", systemImage: "eye") }; Button { get([f]) { share = Shared(urls: $0) } } label: { Label("Save or share", systemImage: "square.and.arrow.up") } }
                Button(role: .destructive) { doomed = [f]; ask = true } label: { Label("Delete", systemImage: "trash") }
            }
        }
    }
    private var bar: some View {
        HStack(spacing: 12) {
            Text(picked.isEmpty ? "Tap what you want" : "\(picked.count) selected").font(.apple(17)).monospacedDigit().foregroundStyle(UI.ink)
            Spacer()
            Button { let l = chosen; get(l) { share = Shared(urls: $0) } } label: { Image(systemName: "square.and.arrow.up").font(.apple(20)).frame(width: 44, height: 44) }.disabled(picked.isEmpty || chosen.contains(where: \.isFolder)).accessibilityLabel("Save or share")
            Button { doomed = chosen; ask = true } label: { Image(systemName: "trash").font(.apple(20)).foregroundStyle(picked.isEmpty ? UI.soft : UI.bad).frame(width: 44, height: 44) }.disabled(picked.isEmpty).accessibilityLabel("Delete")
        }.padding(.leading, 22).padding(.trailing, 10).padding(.vertical, 6).background(.regularMaterial, in: Capsule()).overlay { Capsule().stroke(UI.line, lineWidth: 0.5) }.frame(maxWidth: 560).padding(.horizontal, 16).padding(.bottom, 8)
    }
    private func busy(_ t: String) -> some View {
        ZStack {
            Color.black.opacity(0.25).ignoresSafeArea()
            VStack(spacing: 14) { ProgressView(); Text(t).font(.apple(17)).foregroundStyle(UI.ink).multilineTextAlignment(.center).lineLimit(3); Button("Cancel") { job?.cancel(); fetching = nil }.font(.apple(17)).foregroundStyle(UI.link).frame(minHeight: 44) }
                .padding(24).frame(width: 270).background(UI.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }
    private func icon(_ f: FileItem) -> String {
        if f.isFolder { return "folder.fill" }
        switch f.ext {
        case "mp3", "m4a", "aac", "flac", "wav", "ogg", "opus", "wma", "amr": return "music.note"
        case "jpg", "jpeg", "png", "heic", "gif", "webp", "bmp", "dng": return "photo"
        case "mp4", "mov", "3gp", "mkv", "avi", "webm": return "film"
        case "m3u", "m3u8": return "music.note.list"
        case "pdf", "doc", "docx", "txt", "rtf", "xls", "xlsx": return "doc.text"
        case "zip", "rar", "7z", "apk": return "archivebox"
        default: return "doc"
        }
    }
    private func load() async {
        guard let t = d.target, !loading else { return }
        loading = true; trouble = nil; defer { loading = false }
        do { items = try await t.list(folder) { items = $0 } }
        catch is CancellationError {} catch { if items == nil { trouble = error.localizedDescription } else { note = error.localizedDescription } }
    }
    /// Copies files over from the device, then does something with the copies.
    private func get(_ l: [FileItem], _ then: @escaping ([URL]) -> Void) {
        guard let t = d.target, fetching == nil, !l.isEmpty else { return }
        job = Task {
            var out: [URL] = []
            do {
                for (i, f) in l.enumerated() {
                    fetching = l.count == 1 ? "Getting \u{2068}\(f.name)\u{2069}…" : "Getting \(i + 1) of \(l.count)…"
                    let u = try await t.fetch(f); try Task.checkCancellation(); out.append(u)
                }
                fetching = nil; then(out)
            } catch { if !Task.isCancelled { fetching = nil; note = error.localizedDescription } }
        }
    }
}
struct ShareSheet: UIViewControllerRepresentable { var urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: urls, applicationActivities: nil) }
    func updateUIViewController(_ v: UIActivityViewController, context: Context) {} }
