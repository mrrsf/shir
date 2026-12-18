import CarPlay
import Combine
import MediaPlayer
import ShirKosher
import UIKit

// Shir on the car screen (CarPlay), laid out like Spotify: Home with rows of covers, Recents, Browse and Your Library.
// CarPlay draws everything itself from templates; this file only fills them in. It needs Apple's CarPlay audio
// permission (com.apple.developer.carplay-audio) in the signing profile. Without it, iOS never starts any of this.

/// Started by iOS when the car connects (named in Info.plist).
@objc(ShirCarPlaySceneDelegate)
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var car: CarApp?
    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect controller: CPInterfaceController) {
        car?.stop()
        car = CarApp(controller)
        car?.start()
    }
    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController controller: CPInterfaceController) {
        car?.stop(); car = nil
    }
    func sceneWillEnterForeground(_ scene: UIScene) { car?.wake() }
}

// MARK: - Pictures

/// Covers cut to the car screen's exact size off the main thread, so CarPlay never has to shrink a big picture.
@MainActor enum CarArt {
    static var scale: CGFloat = 2
    private static let cache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 600; c.totalCostLimit = 60 << 20; return c }()
    private static func key(_ s: String, _ size: CGSize, _ round: Bool) -> NSString { "\(s)|\(Int(size.width))x\(Int(size.height))@\(scale)|\(round)" as NSString }

    static func cached(_ s: String, _ size: CGSize, round: Bool) -> UIImage? { cache.object(forKey: key(s, size, round)) }

    static func load(_ s: String, _ size: CGSize, round: Bool) async -> UIImage? {
        if let c = cached(s, size, round: round) { return c }
        let k = key(s, size, round), scale = scale
        let px = Int(min(600, max(120, max(size.width, size.height) * scale)))
        guard let url = artURL(s, px), let src = await ImageStore.shared.load(url) else { return nil }
        let zoom: CGFloat = round && betterPhoto(s) != nil ? 1.4 : 1      // an album cover in a circle: zoom in on the face
        let img = await Task.detached(priority: .userInitiated) { draw(src, size, scale, round, zoom) }.value
        cache.setObject(img, forKey: k, cost: Int(size.width * scale * size.height * scale) * 4)
        return img
    }
    private nonisolated static func format(_ scale: CGFloat) -> UIGraphicsImageRendererFormat {
        let f = UIGraphicsImageRendererFormat(); f.scale = scale; f.opaque = false; return f
    }
    private nonisolated static func clip(_ r: CGRect, _ round: Bool) -> UIBezierPath {
        round ? UIBezierPath(ovalIn: r) : UIBezierPath(roundedRect: r, cornerRadius: r.width * 0.05)
    }
    private nonisolated static func draw(_ img: UIImage, _ size: CGSize, _ scale: CGFloat, _ round: Bool, _ zoom: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: size, format: format(scale)).image { _ in
            let r = CGRect(origin: .zero, size: size)
            clip(r, round).addClip()
            let k = max(size.width / max(1, img.size.width), size.height / max(1, img.size.height)) * zoom
            let w = img.size.width * k, h = img.size.height * k
            img.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) * (zoom > 1 ? 0.18 : 0.5), width: w, height: h))
        }
    }
    /// A coloured square with a symbol (Liked Songs, Downloaded, categories, and covers still on their way).
    static func tile(_ symbol: String, _ colors: [UIColor], _ size: CGSize, round: Bool = false) -> UIImage {
        let k = key("tile:\(symbol):\(colors.map(\.description).joined())", size, round)
        if let c = cache.object(forKey: k) { return c }
        let img = UIGraphicsImageRenderer(size: size, format: format(scale)).image { ctx in
            let r = CGRect(origin: .zero, size: size)
            clip(r, round).addClip()
            if colors.count > 1, let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors.map(\.cgColor) as CFArray, locations: nil) {
                ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            } else { (colors.first ?? .darkGray).setFill(); ctx.fill(r) }
            let conf = UIImage.SymbolConfiguration(pointSize: size.width * 0.38, weight: .semibold)
            if let s = UIImage(systemName: symbol, withConfiguration: conf)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                s.draw(at: CGPoint(x: (size.width - s.size.width) / 2, y: (size.height - s.size.height) / 2))
            }
        }
        cache.setObject(img, forKey: k, cost: Int(size.width * scale * size.height * scale) * 4)
        return img
    }
    static func placeholder(_ size: CGSize, round: Bool) -> UIImage {
        tile(round ? "person.fill" : "music.note", [UIColor(white: 0.16, alpha: 1)], size, round: round)
    }
}

// MARK: - The app

@MainActor
final class CarApp: NSObject, CPNowPlayingTemplateObserver {
    private enum Tab: CaseIterable { case home, recents, browse, library }
    private final class Weak { weak var item: CPListItem?; init(_ i: CPListItem) { item = i } }
    /// A picture still to be fetched for a row.
    private struct Art { let item: Weak; let url: String; let round: Bool }
    /// What a page shows, plus the pictures to fetch once it's on screen.
    private struct Filled { var sections: [CPListSection] = []; var art: [Art] = []; var isEmpty: Bool { sections.allSatisfy { $0.items.isEmpty } } }
    private enum Card {
        case song([Track], Int), album(AlbumItem), artist(ArtistItem), mix(String, [Track])
        var id: String { switch self { case let .song(l, i): l[i].id; case let .album(a): a.id; case let .artist(a): a.id; case let .mix(t, l): t + (l.first?.id ?? "") } }
        var title: String { switch self { case let .song(l, i): l[i].title; case let .album(a): a.title; case let .artist(a): a.name; case let .mix(t, _): t } }
        var subtitle: String {
            switch self {
            case let .song(l, i): l[i].artistLine
            case let .album(a): a.artists.isEmpty ? [a.kind ?? "Album", a.year ?? ""].filter { !$0.isEmpty }.joined(separator: " • ") : a.artists.map(\.name).joined(separator: ", ")
            case .artist: "Artist"
            case let .mix(_, l): "\(l.count) songs"
            }
        }
        var art: String { switch self { case let .song(l, i): l[i].art; case let .album(a): a.thumb; case let .artist(a): a.thumb; case let .mix(_, l): l.first?.art ?? "" } }
        var round: Bool { if case .artist = self { true } else { false } }
    }
    private struct Shelf { var title: String; var cards: [Card] }

    private static let maxDepth = 5        // CarPlay's limit for audio apps, the tab bar included
    private static let maxSongs = 200

    private let ic: CPInterfaceController
    private let k = Kosher.shared, lib = Library.shared, p = Player.shared, acct = Account.shared
    private var bar: CPTabBarTemplate?
    private var tabs: [(tab: Tab, page: CPListTemplate)] = []
    private var shown: [Tab: String] = [:]      // what each tab shows now, so nothing is redrawn without a reason
    private var pictures: [Tab: Task<Void, Never>] = [:]
    private var subs = Set<AnyCancellable>()
    private var refreshTask: Task<Void, Never>?
    private var pages: [Task<Void, Never>] = []
    private var moving: Date?
    private var songRows: [(row: Weak, id: String)] = []
    private var lastWake = Date.distantPast
    private var running = false

    init(_ controller: CPInterfaceController) { ic = controller; super.init() }

    // MARK: Start / stop

    func start() {
        running = true
        Backend.shared.addLog("carplay: connected")
        let s = ic.carTraitCollection.displayScale
        CarArt.scale = s >= 1 ? s : 2
        ic.prefersDarkUserInterfaceStyle = true       // always dark, like Spotify
        lastWake = Date()
        Connect.shared.start()
        if k.home == nil { k.loadHome() } else if k.pendingHome != nil { k.applyPending() }
        setUpNowPlaying()
        showRoot()
        // With the phone locked, iOS stops the hidden page that fetches from YouTube if it's in the phone's (sleeping)
        // window, and pages in the car stay empty. Out of any window it keeps running while the car is connected.
        let phoneAway = !UIApplication.shared.connectedScenes.contains { $0 is UIWindowScene && $0.activationState == .foregroundActive }
        Backend.shared.carMode(phoneAway)
        let nc = NotificationCenter.default
        nc.publisher(for: UIScene.didEnterBackgroundNotification).filter { $0.object is UIWindowScene }.receive(on: DispatchQueue.main)
            .sink { _ in Backend.shared.carMode(true) }.store(in: &subs)
        nc.publisher(for: UIScene.willEnterForegroundNotification).filter { $0.object is UIWindowScene }.receive(on: DispatchQueue.main)
            .sink { _ in Backend.shared.carMode(false) }.store(in: &subs)

        // Anything that changes what's on screen. `receive(on:)` because @Published reports just before the change.
        let changes: [AnyPublisher<Void, Never>] = [
            k.$home.map { _ in }.eraseToAnyPublisher(), k.$rulesVersion.map { _ in }.eraseToAnyPublisher(),
            k.$femaleMusic.map { _ in }.eraseToAnyPublisher(), k.$filterEnabled.map { _ in }.eraseToAnyPublisher(),
            lib.$recent.map { _ in }.eraseToAnyPublisher(), lib.$liked.map { _ in }.eraseToAnyPublisher(),
            lib.$playlists.map { _ in }.eraseToAnyPublisher(), lib.$downloads.map { _ in }.eraseToAnyPublisher(),
            lib.$followed.map { _ in }.eraseToAnyPublisher(), RecentSearches.shared.$items.map { _ in }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes).receive(on: DispatchQueue.main).sink { [weak self] in self?.refreshSoon() }.store(in: &subs)
        acct.$uid.map { _ in }.merge(with: acct.$emailVerified.map { _ in }).dropFirst(2).receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.showRoot() }.store(in: &subs)
        NowID.shared.$id.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.songChanged() }.store(in: &subs)
        lib.$liked.map { _ in }.receive(on: DispatchQueue.main).sink { [weak self] in self?.updateButtons() }.store(in: &subs)
        p.$shuffle.map { _ in }.merge(with: p.$repeatOne.map { _ in }, p.$repeatAll.map { _ in }).receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.syncModes() }.store(in: &subs)
        p.$error.compactMap { $0 }.receive(on: DispatchQueue.main).sink { [weak self] in self?.alert($0) }.store(in: &subs)
    }

    func stop() {
        running = false
        Backend.shared.addLog("carplay: disconnected")
        subs = []
        Backend.shared.carMode(false)
        refreshTask?.cancel(); pictures.values.forEach { $0.cancel() }; pages.forEach { $0.cancel() }
        CPNowPlayingTemplate.shared.remove(self)
    }

    /// Shir came to the front on the car screen: iOS may have dropped its connections meanwhile.
    func wake() {
        guard Date().timeIntervalSince(lastWake) > 60 else { return }
        lastWake = Date()
        Backend.shared.freshSession(); Backend.shared.checkAlive()
        Connect.shared.start()
        refreshSoon()
    }

    // MARK: Tabs

    private var allowed: Bool { acct.signedIn && acct.emailVerified }

    private func showRoot() {
        guard running else { return }
        guard allowed else {
            bar = nil; tabs = []; shown = [:]
            let t = CPListTemplate(title: "Shir", sections: [])
            t.emptyViewTitleVariants = [acct.signedIn ? "Your email isn't verified yet" : "You're not signed in"]
            t.emptyViewSubtitleVariants = ["Your music appears here after you've signed in to Shir. Please do this when parked.", "Sign in to Shir when you're parked."]
            ic.setRootTemplate(t, animated: false) { _, e in Self.log("root", e) }
            return
        }
        guard bar == nil else { return }
        let room = CPTabBarTemplate.maximumTabCount
        tabs = Tab.allCases.filter { room >= 4 || $0 != .recents }.prefix(max(1, room)).map { ($0, page($0)) }
        for t in tabs { fill(t.tab, t.page) }
        let b = CPTabBarTemplate(templates: tabs.map(\.page))
        bar = b
        ic.setRootTemplate(b, animated: false) { _, e in Self.log("root", e) }
    }

    private func page(_ tab: Tab) -> CPListTemplate {
        let (title, icon): (String, String) = switch tab {
        case .home: ("Home", "house.fill")
        case .recents: ("Recents", "clock.fill")
        case .browse: ("Browse", "square.grid.2x2.fill")
        case .library: ("Your Library", "books.vertical.fill")
        }
        let t = CPListTemplate(title: title, sections: [])
        t.tabTitle = title; t.tabImage = UIImage(systemName: icon)
        switch tab {
        case .home:
            t.emptyViewTitleVariants = ["Building your kosher home page…", "Loading…"]
            if #available(iOS 18.4, *) { t.showsSpinnerWhileEmpty = true }
        case .recents: t.emptyViewTitleVariants = ["Nothing played yet"]; t.emptyViewSubtitleVariants = ["Songs you play appear here."]
        default: break
        }
        return t
    }

    /// Several changes often come together (a song starting changes three lists): redraw once.
    private func refreshSoon() {
        guard running, refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let self, !Task.isCancelled else { return }
            self.refreshTask = nil
            self.refresh()
        }
    }
    /// Never redraws the list you're looking at (it would jump under your finger): that one waits until it's covered.
    private func refresh() {
        guard running, let bar, !tabs.isEmpty else { return }
        let covered = !(ic.topTemplate is CPTabBarTemplate)
        for t in tabs where covered || t.page.itemCount == 0 || bar.selectedTemplate !== t.page { fill(t.tab, t.page) }
    }

    private func fill(_ tab: Tab, _ page: CPListTemplate) {
        switch tab {
        case .home:
            let shelves = homeShelves()
            let sig = shelves.map { $0.title + $0.cards.map(\.id).joined(separator: ",") }.joined(separator: "|")
            guard shown[tab] != sig else { return }
            shown[tab] = sig
            let rows = shelves.map(shelfRow)
            page.updateSections(rows.isEmpty ? [] : [CPListSection(items: rows.map(\.row))])
            pictures[tab]?.cancel()
            pictures[tab] = Task { [weak self] in
                for r in rows { if Task.isCancelled { return }; await self?.loadRow(r) }
            }
        case .recents: show(tab, page, sig: lib.recent.map(\.id)) { [self] in songs(Array(lib.recent.prefix(50))) }
        case .browse:
            let seen = recentSearches(), artists = featuredArtists()
            show(tab, page, sig: seen.map(\.id) + ["/"] + artists.map(\.id)) { [self] in browse(seen, artists) }
        case .library:
            let sig = ["\(lib.liked.count)", "\(lib.downloads.count)"] + lib.playlists.map { "\($0.id)\($0.name)\($0.tracks.count)\($0.tracks.first?.id ?? "")" } + lib.followed.map(\.id)
            show(tab, page, sig: sig) { [self] in library() }
        }
    }
    private func show(_ tab: Tab, _ page: CPListTemplate, sig: [String], _ make: () -> Filled) {
        let s = sig.joined(separator: ",")
        guard shown[tab] != s else { return }
        shown[tab] = s
        let f = make()
        page.updateSections(f.isEmpty ? [] : f.sections)
        pictures[tab]?.cancel()
        pictures[tab] = Task { [weak self] in await self?.loadArt(f.art) }
    }

    // MARK: Home

    private func homeShelves() -> [Shelf] {
        var out: [Shelf] = []
        func add(_ title: String, _ cards: [Card]) { if !cards.isEmpty { out.append(Shelf(title: title, cards: cards)) } }
        func songCards(_ l: [Track]) -> [Card] { l.indices.map { .song(l, $0) } }
        let plays = lib.jumpBackIn, played = plays.compactMap(\.track)
        add("Jump back in", plays.compactMap { x in
            switch x {
            case let .album(a): .album(a)
            case let .song(t): played.firstIndex { $0.id == t.id }.map { .song(played, $0) }
            }
        })
        guard let h = k.home else { return out }
        add("Made for you", songCards(h.quickPicks.filter(k.okSong).map(Kosher.track)))
        add("New releases for you", h.latestReleases.filter(k.okAlbum).map { .album(Kosher.album($0)) })
        add("Your mixes", h.mixes.compactMap { m in
            let l = m.songs.filter(k.okSong).map(Kosher.track)
            return l.isEmpty ? nil : .mix(m.title, l)
        })
        add("Top songs", songCards(h.topSongs.filter(k.okSong).map(Kosher.track)))
        add("Popular albums", h.featuredAlbums.filter(k.okAlbum).map { .album(Kosher.album($0)) })
        for s in h.sections where s.title != "Featured albums" && s.title != "Featured videos" {      // already there as Popular albums
            let items = s.items.filter(k.okItem)
            let list = items.compactMap { i -> Track? in if case let .song(x) = i { Kosher.track(x) } else { nil } }
            add(s.title, items.compactMap { i in
                switch i {
                case let .artist(a): .artist(ArtistItem(id: a.id, name: a.title, thumb: a.thumbnail ?? ""))
                case let .album(a): .album(Kosher.album(a))
                case let .song(x): list.firstIndex { $0.id == x.id }.map { .song(list, $0) }
                }
            })
        }
        return Array(out.prefix(Int(CPListTemplate.maximumItemCount)))
    }

    private struct Row { let row: CPListImageRowItem; let cards: [Card]; let size: CGSize }
    private var rowSize: CGSize {
        let s: CGSize
        if #available(iOS 26.0, *) { s = CPListImageRowItemRowElement.maximumImageSize } else { s = CPListImageRowItem.maximumImageSize }
        return s.width > 1 && s.height > 1 ? s : CGSize(width: 90, height: 90)
    }
    /// One row of covers. Tap a cover to open or play it, or the row's name for the whole list.
    private func shelfRow(_ s: Shelf) -> Row {
        let cards = Array(s.cards.prefix(max(1, Int(CPMaximumNumberOfGridImages)))), size = rowSize
        let images = cards.map { CarArt.cached($0.art, size, round: $0.round) ?? CarArt.placeholder(size, round: $0.round) }
        let row: CPListImageRowItem
        if #available(iOS 26.0, *) { row = CPListImageRowItem(text: s.title, elements: Self.elements(cards, images), allowsMultipleLines: false) }
        else if #available(iOS 17.4, *) { row = CPListImageRowItem(text: s.title, images: images, imageTitles: cards.map(\.title)) }
        else { row = CPListImageRowItem(text: s.title, images: images) }
        row.handler = { [weak self] _, done in self?.openShelf(s); done() }
        row.listImageRowHandler = { [weak self] _, i, done in if cards.indices.contains(i) { self?.open(cards[i]) }; done() }
        return Row(row: row, cards: cards, size: size)
    }
    @available(iOS 26.0, *)
    private static func elements(_ cards: [Card], _ images: [UIImage]) -> [CPListImageRowItemRowElement] {
        zip(cards, images).map { CPListImageRowItemRowElement(image: $1, title: $0.title, subtitle: $0.subtitle) }
    }
    /// Fetches a row's covers together and shows them in one go, so the row doesn't flicker cover by cover.
    private func loadRow(_ r: Row) async {
        guard r.cards.contains(where: { CarArt.cached($0.art, r.size, round: $0.round) == nil }) else { return }
        let jobs = r.cards.map { c in Task { await CarArt.load(c.art, r.size, round: c.round) } }
        var images: [UIImage] = []
        for (c, j) in zip(r.cards, jobs) { images.append(await j.value ?? CarArt.placeholder(r.size, round: c.round)) }
        guard running, !Task.isCancelled else { return }
        if #available(iOS 26.0, *) { r.row.elements = Self.elements(r.cards, images) } else { r.row.update(images) }
    }

    // MARK: Lists

    private var listSize: CGSize { let s = CPListItem.maximumImageSize; return s.width > 1 && s.height > 1 ? s : CGSize(width: 60, height: 60) }

    private func row(_ title: String, _ detail: String?, art: String, round: Bool = false, arrow: Bool = false, into f: inout Filled, tap: @escaping () -> Void) -> CPListItem {
        let size = listSize, have = CarArt.cached(art, size, round: round)
        let it = CPListItem(text: title, detailText: detail, image: have ?? CarArt.placeholder(size, round: round), accessoryImage: nil, accessoryType: arrow ? .disclosureIndicator : .none)
        it.handler = { _, done in tap(); done() }
        if have == nil && !art.isEmpty { f.art.append(Art(item: Weak(it), url: art, round: round)) }
        return it
    }
    private func tileRow(_ title: String, _ detail: String?, _ symbol: String, _ colors: [UIColor], arrow: Bool = true, tap: @escaping () -> Void) -> CPListItem {
        let it = CPListItem(text: title, detailText: detail, image: CarArt.tile(symbol, colors, listSize), accessoryImage: nil, accessoryType: arrow ? .disclosureIndicator : .none)
        it.handler = { _, done in tap(); done() }
        return it
    }
    private func shuffleRow(_ list: [Track]) -> CPListItem {
        tileRow("Shuffle play", nil, "shuffle", [Self.green], arrow: false) { [weak self] in
            guard let self, !list.isEmpty else { return }
            self.p.shuffle = true; self.p.play(list.shuffled()); self.showNowPlaying()
        }
    }
    private func songItem(_ list: [Track], _ i: Int, detail: String? = nil, into f: inout Filled) -> CPListItem {
        let t = list[i]
        let it = row(t.title, detail ?? t.artistLine, art: t.art, into: &f) { [weak self] in self?.play(list, i) }
        mark(it, t.id)
        return it
    }
    private func songs(_ list: [Track], shuffle: Bool = false) -> Filled {
        var f = Filled()
        guard !list.isEmpty else { return f }
        let n = min(list.count, Self.maxSongs, max(1, Int(CPListTemplate.maximumItemCount) - 1))
        var items = (0..<n).map { songItem(list, $0, into: &f) }
        if shuffle && list.count > 1 { items.insert(shuffleRow(list), at: 0) }
        f.sections = [CPListSection(items: items)]
        return f
    }
    private func cardItem(_ c: Card, into f: inout Filled) -> CPListItem {
        if case let .song(l, i) = c { return songItem(l, i, into: &f) }
        return row(c.title, c.subtitle, art: c.art, round: c.round, arrow: true, into: &f) { [weak self] in self?.open(c) }
    }
    private func cardList(_ cards: [Card]) -> Filled {
        var f = Filled()
        f.sections = [CPListSection(items: cards.map { cardItem($0, into: &f) })]
        return f
    }
    /// Fetches covers from the top of the list down, six at a time. Stops by itself once the page is gone.
    private func loadArt(_ art: [Art]) async {
        let size = listSize
        var i = 0
        while i < art.count {
            let part = art[i..<min(art.count, i + 6)].filter { $0.item.item != nil }; i += 6
            if part.isEmpty { continue }
            let jobs = part.map { a in (a, Task { await CarArt.load(a.url, size, round: a.round) }) }
            for (a, j) in jobs {
                let img = await j.value
                guard running, !Task.isCancelled else { return }
                if let img { a.item.item?.setImage(img) }
            }
        }
    }

    // MARK: Browse

    private static let green = UIColor(red: 0.11, green: 0.73, blue: 0.33, alpha: 1)
    private static let tiles: [(UIColor, String)] = [       // same colours as Search on the phone
        (UIColor(red: 0.86, green: 0.15, blue: 0.53, alpha: 1), "flame.fill"), (UIColor(red: 0.12, green: 0.45, blue: 0.33, alpha: 1), "star.fill"),
        (UIColor(red: 0.12, green: 0.2, blue: 0.4, alpha: 1), "guitars.fill"), (UIColor(red: 0.46, green: 0.11, blue: 0.86, alpha: 1), "party.popper.fill"),
        (UIColor(red: 0.86, green: 0.2, blue: 0.2, alpha: 1), "music.mic"), (UIColor(red: 0.47, green: 0.47, blue: 0.47, alpha: 1), "opticaldisc"),
        (UIColor(red: 0.9, green: 0.45, blue: 0.1, alpha: 1), "music.quarternote.3"), (UIColor(red: 0.05, green: 0.45, blue: 0.75, alpha: 1), "music.note.list"),
    ]
    private func featuredArtists() -> [ArtistItem] {
        (k.home?.sections ?? []).flatMap(\.items).compactMap { i in
            guard k.okItem(i), case let .artist(a) = i else { return nil }
            return ArtistItem(id: a.id, name: a.title, thumb: a.thumbnail ?? "")
        }
    }
    private func recentSearches() -> [RecentItem] {
        Array(RecentSearches.shared.items.filter { r in
            switch r.kind {
            case .song: r.track.map(k.ok) ?? false
            case .artist: k.ok(ArtistItem(id: r.id, name: r.title, thumb: r.thumb))
            case .album, .query: true      // what they lead to goes through the filter
            }
        }.prefix(8))
    }
    private func browse(_ seen: [RecentItem], _ artists: [ArtistItem]) -> Filled {
        var f = Filled()
        let themes = KosherHomeFeed.themes.enumerated().map { i, t -> CPListItem in
            let (c, s) = Self.tiles[i % Self.tiles.count]
            return tileRow(t.title, nil, s, [c]) { [weak self] in self?.openTheme(t.title, t.query) }
        }
        f.sections.append(CPListSection(items: themes, header: "Browse all", sectionIndexTitle: nil))
        if !seen.isEmpty {
            let items = seen.map { r -> CPListItem in
                switch r.kind {
                case .song: return songItem([r.track!], 0, into: &f)
                case .artist: return cardItem(.artist(ArtistItem(id: r.id, name: r.title, thumb: r.thumb)), into: &f)
                case .album: return row(r.title, r.subtitle, art: r.thumb, arrow: true, into: &f) { [weak self] in self?.openAlbum(r.id, r.title) }
                case .query: return tileRow(r.title, "Search", "magnifyingglass", [UIColor(white: 0.2, alpha: 1)]) { [weak self] in self?.openSearch(r.title) }
                }
            }
            f.sections.append(CPListSection(items: items, header: "Recent searches", sectionIndexTitle: nil))
        }
        if !artists.isEmpty {
            f.sections.append(CPListSection(items: artists.map { cardItem(.artist($0), into: &f) }, header: "Featured artists", sectionIndexTitle: nil))
        }
        return f
    }

    // MARK: Your Library

    private func count(_ n: Int) -> String { n == 1 ? "1 song" : "\(n) songs" }
    private func library() -> Filled {
        var f = Filled()
        var top = [
            tileRow("Liked Songs", "Playlist • " + count(lib.liked.count), "heart.fill",
                    [UIColor(red: 0.27, green: 0.13, blue: 0.95, alpha: 1), UIColor(red: 0.6, green: 0.75, blue: 0.95, alpha: 1)]) { [weak self] in
                        guard let self else { return }
                        self.push("Liked Songs", self.songs(self.lib.liked, shuffle: true), empty: "No liked songs yet") },
            tileRow("Downloaded", count(lib.downloads.count), "arrow.down.circle.fill",
                    [UIColor(red: 0.05, green: 0.45, blue: 0.3, alpha: 1), Self.green]) { [weak self] in
                        guard let self else { return }
                        self.push("Downloaded", self.songs(self.lib.downloads, shuffle: true), empty: "No downloads yet") },
        ]
        for pl in lib.playlists {
            let id = pl.id
            top.append(row(pl.name, "Playlist • " + count(pl.tracks.count), art: pl.tracks.first?.art ?? "", arrow: true, into: &f) { [weak self] in
                guard let self, let now = self.lib.playlists.first(where: { $0.id == id }) else { return }
                self.push(now.name, self.songs(now.tracks, shuffle: true), empty: "This playlist is empty")
            })
        }
        f.sections = [CPListSection(items: top)]
        if !lib.followed.isEmpty {
            f.sections.append(CPListSection(items: lib.followed.map { cardItem(.artist($0), into: &f) }, header: "Artists", sectionIndexTitle: nil))
        }
        return f
    }

    // MARK: Opening things

    private func open(_ c: Card) {
        switch c {
        case let .song(l, i): play(l, i)
        case let .album(a): openAlbum(a.id, a.title)
        case let .artist(a): openArtist(a.id, a.name)
        case let .mix(t, l): push(t, songs(l, shuffle: true))
        }
    }
    private func openShelf(_ s: Shelf) { push(s.title, cardList(s.cards)) }

    private func openTheme(_ title: String, _ query: String) {
        // The home page's own mix for this category is there at once; otherwise look it up.
        let mix = (k.home?.mixes.first { $0.title == title }?.songs ?? []).filter(k.okSong).map(Kosher.track)
        if !mix.isEmpty { push(title, songs(mix, shuffle: true)); return }
        openSearch(query, title: title)
    }
    private func openSearch(_ q: String, title: String? = nil) {
        push(title ?? q, empty: "No kosher results") { [weak self] in
            let r = try await Backend.shared.search(q, "song")
            guard let self else { return Filled() }
            let l = self.k.filter(r).songs
            Backend.shared.prepare(l)
            return self.songs(l, shuffle: true)
        }
    }
    private func openAlbum(_ id: String, _ title: String) {
        if let c = Backend.shared.cachedAlbum(id) { push(c.title, album(id, c), empty: "No kosher songs on this album"); return }
        push(title, empty: "No kosher songs on this album") { [weak self] in
            let a = try await Backend.shared.album(id)
            return self?.album(id, a) ?? Filled()
        }
    }
    private func album(_ id: String, _ a: AlbumPage) -> Filled {
        let item = AlbumItem(id: id, title: a.title, artists: a.artists, year: a.year, thumb: a.thumb)
        var list = k.ok(item) ? a.songs.filter(k.ok) : []
        for i in list.indices where list[i].thumb.isEmpty { list[i].thumb = a.thumb }
        Backend.shared.prepare(list)
        return songs(list, shuffle: true)
    }
    private func openArtist(_ id: String, _ name: String) {
        if let c = Backend.shared.cachedArtist(id) { push(c.name.isEmpty ? name : c.name, artist(id, name, c), empty: "No kosher music here"); return }
        push(name, empty: "No kosher music here") { [weak self] in
            let a = try await Backend.shared.artist(id)
            return self?.artist(id, name, a) ?? Filled()
        }
    }
    private func artist(_ id: String, _ name: String, _ a: ArtistPage) -> Filled {
        var f = Filled()
        let me = a.name.isEmpty ? name : a.name
        let list = a.songs.filter(k.ok)
        // Albums on an artist page come without artist names; they are this artist's.
        let albums = a.albums.filter { x in var x = x; if x.artists.isEmpty { x.artists = [ArtistRef(name: me, id: id)] }; return k.ok(x) }
        let alike = a.artists.filter(k.ok)
        Backend.shared.prepare(list)
        if !list.isEmpty {
            var items = list.indices.prefix(10).map { songItem(list, $0, into: &f) }
            if list.count > 1 { items.insert(shuffleRow(list), at: 0) }
            if list.count > 10 { items.append(tileRow("See all songs", nil, "music.note.list", [UIColor(white: 0.2, alpha: 1)]) { [weak self] in self.map { $0.push(me, $0.songs(list, shuffle: true)) } }) }
            f.sections.append(CPListSection(items: items, header: "Popular", sectionIndexTitle: nil))
        }
        if !albums.isEmpty { f.sections.append(CPListSection(items: albums.map { cardItem(.album($0), into: &f) }, header: "Albums and singles", sectionIndexTitle: nil)) }
        if !alike.isEmpty { f.sections.append(CPListSection(items: alike.map { cardItem(.artist($0), into: &f) }, header: "Fans also like", sectionIndexTitle: nil)) }
        return f
    }

    /// Opens a page whose contents are ready.
    private func push(_ title: String, _ f: Filled, empty: String = "Nothing here yet") {
        let t = CPListTemplate(title: title, sections: f.isEmpty ? [] : f.sections)
        t.emptyViewTitleVariants = [empty]
        guard navigate(to: t) else { return }
        work { [weak self] in await self?.loadArt(f.art) }
    }
    /// Opens the page straight away with a spinner and fills it in when the answer comes.
    private func push(_ title: String, empty: String, _ load: @escaping () async throws -> Filled) {
        let t = CPListTemplate(title: title, sections: [])
        t.emptyViewTitleVariants = ["Loading…"]          // set before it's on screen, or CarPlay may show nothing at all
        if #available(iOS 18.4, *) { t.showsSpinnerWhileEmpty = true }
        guard navigate(to: t) else { return }
        fetch(t, empty, load)
    }
    private func fetch(_ t: CPListTemplate, _ empty: String, _ load: @escaping () async throws -> Filled) {
        t.emptyViewTitleVariants = ["Loading…"]
        if #available(iOS 18.4, *) { t.showsSpinnerWhileEmpty = true }
        work { [weak self, weak t] in
            do {
                let f = try await withTimeout(20) { try await load() }      // never a blank page for ever
                guard let self, let t, self.running, !Task.isCancelled else { return }
                if #available(iOS 18.4, *) { t.showsSpinnerWhileEmpty = false }
                t.emptyViewTitleVariants = [empty]
                if f.isEmpty {
                    let none = CPListItem(text: empty, detailText: nil); none.isEnabled = false
                    t.updateSections([CPListSection(items: [none])])
                } else { t.updateSections(f.sections) }
                await self.loadArt(f.art)
            } catch {
                guard let self, let t, self.running, !Task.isCancelled else { return }
                Backend.shared.addLog("carplay: page failed: \(error is EngineTimeout ? "no answer in 20 s" : error.localizedDescription)")
                if #available(iOS 18.4, *) { t.showsSpinnerWhileEmpty = false }
                let again = self.tileRow("Try again", "Couldn't load this. Check your signal.", "arrow.clockwise", [UIColor(white: 0.2, alpha: 1)], arrow: false) { [weak self, weak t] in
                    guard let self, let t else { return }
                    t.updateSections([]); self.fetch(t, empty, load)
                }
                t.updateSections([CPListSection(items: [again])])
            }
        }
    }
    private func work(_ job: @escaping @MainActor () async -> Void) {
        pages.append(Task { await job() })
        if pages.count > 12 { pages.removeFirst(pages.count - 12) }      // the old ones end by themselves
    }

    /// Every page goes through here: ignores a second tap while a page is still opening, and never goes past
    /// CarPlay's depth limit (that would crash the app).
    @discardableResult
    private func navigate(to t: CPTemplate) -> Bool {
        if let m = moving, Date().timeIntervalSince(m) < 2 { return false }
        guard running else { return false }
        moving = Date()
        func go() {
            ic.pushTemplate(t, animated: true) { [weak self] _, e in self?.moving = nil; Self.log("open", e); self?.refreshSoon() }
        }
        if ic.templates.count >= Self.maxDepth { ic.popToRootTemplate(animated: false) { _, _ in go() } } else { go() }
        return true
    }
    private static func log(_ what: String, _ e: Error?) { if let e { Backend.shared.addLog("carplay: \(what) failed: \(e.localizedDescription)") } }

    private func alert(_ text: String) {
        guard running, ic.presentedTemplate == nil else { return }
        let ok = CPAlertAction(title: "OK", style: .cancel) { [weak self] _ in self?.ic.dismissTemplate(animated: true) { _, _ in } }
        ic.presentTemplate(CPAlertTemplate(titleVariants: [text], actions: [ok]), animated: true) { _, e in Self.log("alert", e) }
    }

    // MARK: Playing

    private func play(_ list: [Track], _ i: Int) {
        guard list.indices.contains(i) else { return }
        // Tapping the song that's already on just opens it, without starting it again.
        if p.current?.id == list[i].id, p.queue.count >= list.count, p.queue.prefix(list.count).map(\.id) == list.map(\.id), p.index == i {
            if !p.isPlaying { p.resume() }
        } else { p.play(list, at: i) }
        showNowPlaying()
    }
    private func showNowPlaying() {
        if ic.topTemplate is CPNowPlayingTemplate { return }
        if let np = ic.templates.first(where: { $0 is CPNowPlayingTemplate }) { ic.pop(to: np, animated: true) { _, e in Self.log("back to player", e) } }
        else { navigate(to: CPNowPlayingTemplate.shared) }
    }

    private func mark(_ it: CPListItem, _ id: String) {
        it.playingIndicatorLocation = .trailing
        it.isPlaying = NowID.shared.id == id
        songRows.append((Weak(it), id))
        if songRows.count > 1500 { songRows.removeAll { $0.row.item == nil } }
    }
    private func songChanged() {
        songRows.removeAll { $0.row.item == nil }
        for r in songRows { if let it = r.row.item, it.isPlaying != (r.id == NowID.shared.id) { it.isPlaying.toggle() } }
        updateButtons()
    }

    // MARK: Now Playing screen

    private func setUpNowPlaying() {
        Self.addModeCommands()
        let np = CPNowPlayingTemplate.shared
        np.remove(self); np.add(self)
        np.isUpNextButtonEnabled = true
        np.upNextTitle = "Queue"
        syncModes(); updateButtons()
    }
    private var buttonsFor: String?
    private func updateButtons() {
        let t = p.current, liked = t.map(lib.isLiked) ?? false
        let key = "\(t?.id ?? "")|\(liked)"
        guard buttonsFor != key else { return }
        buttonsFor = key
        let np = CPNowPlayingTemplate.shared
        np.isAlbumArtistButtonEnabled = t?.artists.contains { !$0.id.isEmpty } ?? false
        let conf = UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        let heart = UIImage(systemName: liked ? "checkmark.circle.fill" : "plus.circle", withConfiguration: conf) ?? UIImage()
        let like = CPNowPlayingImageButton(image: heart) { [weak self] _ in
            guard let self, let t = self.p.current else { return }
            self.lib.toggleLike(t)
        }
        like.isSelected = liked; like.isEnabled = t != nil
        np.updateNowPlayingButtons([
            CPNowPlayingShuffleButton { [weak self] _ in self?.p.shuffle.toggle() },
            like,
            CPNowPlayingRepeatButton { [weak self] _ in self?.p.cycleRepeat() },
        ])
    }
    /// Tells CarPlay whether shuffle and repeat are on (it draws those two buttons itself).
    private func syncModes() {
        let c = MPRemoteCommandCenter.shared()
        c.changeShuffleModeCommand.currentShuffleType = p.shuffle ? .items : .off
        c.changeRepeatModeCommand.currentRepeatType = p.repeatOne ? .one : p.repeatAll ? .all : .off
    }
    private static var modesAdded = false
    static func addModeCommands() {     // also used by Player: the Watch's Now Playing and the Lock Screen use them too
        guard !modesAdded else { return }
        modesAdded = true
        let c = MPRemoteCommandCenter.shared()
        c.changeShuffleModeCommand.addTarget { e in
            guard let e = e as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            Player.shared.shuffle = e.shuffleType != .off; return .success
        }
        c.changeRepeatModeCommand.addTarget { e in
            guard let e = e as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            Player.shared.repeatOne = e.repeatType == .one; Player.shared.repeatAll = e.repeatType == .all; return .success
        }
    }

    func nowPlayingTemplateUpNextButtonTapped(_ np: CPNowPlayingTemplate) {
        var f = Filled()
        let q = p.queue, i = p.index
        func item(_ n: Int) -> CPListItem {
            let t = q[n]
            let it = row(t.title, t.artistLine, art: t.art, into: &f) { [weak self] in
                guard let self else { return }
                // The queue may have moved on since this page opened.
                let at = self.p.queue.indices.contains(n) && self.p.queue[n].id == t.id ? n : self.p.queue.firstIndex { $0.id == t.id }
                if let at, at != self.p.index { self.p.jump(to: at) } else if !self.p.isPlaying { self.p.resume() }
                self.showNowPlaying()
            }
            mark(it, t.id); return it
        }
        if q.indices.contains(i) {
            f.sections.append(CPListSection(items: [item(i)], header: "Now playing", sectionIndexTitle: nil))
            let next = (i + 1..<max(i + 1, min(q.count, i + 100))).map(item)
            if !next.isEmpty { f.sections.append(CPListSection(items: next, header: p.shuffle ? "In this queue (shuffled)" : "Next up", sectionIndexTitle: nil)) }
        }
        push("Queue", f, empty: "Your queue is empty")
    }
    func nowPlayingTemplateAlbumArtistButtonTapped(_ np: CPNowPlayingTemplate) {
        guard let a = p.current?.artists.first(where: { !$0.id.isEmpty }) else { return }
        openArtist(a.id, a.name)
    }
}
