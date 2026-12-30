import NaturalLanguage
import SwiftUI
import Translation

// Translated lyrics, a line under each line. Shir's own server translates the whole song together, so a line fits the ones
// around it ("Creator of…", not "Creates…"). Without it (offline, signed out) iOS's own translator does it, line by line.
// Hebrew and Yiddish songs go to the phone's language, English ones to Hebrew.

@MainActor final class LyricsTranslation: ObservableObject {
    static let shared = LyricsTranslation()
    /// Stays on for the next songs too, until turned off.
    @Published private(set) var on = UserDefaults.standard.bool(forKey: "translateLyrics")
    @Published private(set) var busy = false
    /// Why it couldn't, said once to someone who has just tapped the button.
    @Published var problem: String?
    struct Pair: Equatable { var from: Locale.Language; var to: Locale.Language }
    /// What the view with the translator has to do next.
    struct Job: Equatable { var key: String; var lines: [String]; var pair: Pair }
    @Published private(set) var job: Job?
    @Published private var done: [String: [String: String]] = [:]
    private var asked = false, running: String?, looking: Task<Void, Never>?

    var possible: Bool { if #available(iOS 18.0, *) { return true } else { return false } }
    static let icon = UIImage(systemName: "translate") != nil ? "translate" : "character.bubble"

    private static func hebrew(_ s: String) -> Bool { s.unicodeScalars.contains { (0x05D0...0x05EA).contains($0.value) } }
    private static func key(_ r: LyricsResult, _ id: String) -> String {
        let text = r.synced ?? r.plain ?? "", k = id + "|" + r.source + "|" + String(text.count)
        if let y = isYiddish[k] { return y ? k + "|yi" : k }
        if isYiddish.count > 200 { isYiddish = [:] }
        let y = yiddish(text); isYiddish[k] = y
        return y ? k + "|yi" : k          // a name of its own: until 10.84 these were translated as if they were Hebrew
    }
    private static var isYiddish: [String: Bool] = [:]
    /// Yiddish has Hebrew's letters: told apart by its everyday words, none of which are Hebrew ones ("איך" is, so it doesn't count). The server has the same list.
    private static let yiddishWords = Set("און איז נישט נישטא דער דאס דיר מיר מיך דיך מיט פון זיך וואס האב האט האבן קען קענען דיין מיין אויף אויך אונז אונדז אונזער ביסט וועט וועל ווען יעדער יעדע טאטע טאטעשי הארץ נאך אלע אלעס געווען זענען קיין איינער גאר ווייל אבער מענטש וועלט ליכט אידן אידישע".split(separator: " ").map(String.init))
    private static func yiddish(_ s: String) -> Bool {
        let words = bare(s).unicodeScalars.split { !(0x05D0...0x05F2).contains($0.value) }.map { String(String.UnicodeScalarView($0)) }
        let n = words.filter(yiddishWords.contains).count
        return n >= 3 && Double(n) >= Double(words.count) * 0.06
    }

    func toggle() {
        on.toggle(); UserDefaults.standard.set(on, forKey: "translateLyrics")
        asked = on
        if !on { busy = false }
        prepare()
    }
    /// The translation of a line, if it's on and there is one.
    func line(_ s: String) -> String? {
        guard on, let r = LyricsStore.shared.current, let id = LyricsStore.shared.forId, let t = done[Self.key(r, id)]?[s] else { return nil }
        return t.caseInsensitiveCompare(s) == .orderedSame ? nil : t
    }
    /// Called whenever other lyrics are shown.
    func prepare() {
        looking?.cancel()
        guard possible, on, let r = LyricsStore.shared.current, let id = LyricsStore.shared.forId else { job = nil; busy = false; return }
        let key = Self.key(r, id)
        if done[key] != nil { busy = false; return }
        if let kept = Self.kept(key) { done[key] = kept; busy = false; return }
        guard let (from, to, todo) = Self.plan(r, key) else { return }
        busy = true
        let song = Player.shared.current.flatMap { $0.id == id ? $0 : nil }
        looking = Task {
            if let out = await Self.ask(key, todo, from, to, song) {
                guard !Task.isCancelled else { return }
                if done.count > 60 { done = [:] }
                withAnimation(.easeOut(duration: 0.3)) { done[key] = out }
                busy = false; asked = false; job = nil
                return
            }
            guard !Task.isCancelled else { return }
            // iOS doesn't know Yiddish, and would take it for Hebrew.
            if from == "yi" { fail("Yiddish songs are translated by Shir's server, and it didn't answer. Try again in a little while."); return }
            guard let pair = await Self.pair(from, to) else {
                guard !Task.isCancelled else { return }
                fail("iOS's translator doesn't do \(Self.name(from)) to \(Self.name(to)) on this phone. Hebrew needs iOS 27."); return
            }
            guard !Task.isCancelled else { return }
            job = Job(key: key, lines: todo, pair: pair)
        }
    }
    /// The next song's, while this one plays, so it's there when that one starts.
    func ahead(_ r: LyricsResult, _ t: Track) {
        guard possible, on else { return }
        let key = Self.key(r, t.id)
        guard done[key] == nil, Self.kept(key) == nil, let (from, to, todo) = Self.plan(r, key) else { return }
        Task { _ = await Self.ask(key, todo, from, to, t) }
    }
    private static var asking: [String: Task<[String: String]?, Never>] = [:]
    /// One request per song: a song that starts while its translation is on the way waits for that one.
    private static func ask(_ key: String, _ lines: [String], _ from: String, _ to: String, _ song: Track?) async -> [String: String]? {
        if let t = asking[key] { return await t.value }
        let t = Task { await whole(lines, from, to, song) }
        asking[key] = t
        let out = await t.value
        asking[key] = nil
        if let out { keep(out, key) }
        return out
    }
    /// From which language to which, and the lines to translate.
    private static func plan(_ r: LyricsResult, _ key: String) -> (String, String, [String])? {
        let all: [String]
        if let syn = r.synced, case let l = LRC.parse(syn), !l.isEmpty { all = l.map(\.text) } else { all = (r.plain ?? r.synced ?? "").components(separatedBy: "\n") }
        var seen = Set<String>()
        let lines = all.filter { $0.contains { $0.isLetter } && seen.insert($0).inserted }
        let he = lines.filter(Self.hebrew)
        // Hebrew lines (also in a song that's partly English) into the phone's language; a song without any, into Hebrew.
        let mine = Locale.preferredLanguages.first.map { Locale.Language(identifier: $0).languageCode?.identifier ?? "en" } ?? "en"
        let from: String, to: String, todo: [String]
        if he.count >= 2 { 
            let yi = key.hasSuffix("|yi")
            (from, to, todo) = (yi ? "yi" : "he", mine == "he" || mine == "iw" ? (yi ? "he" : "en") : mine, he)
        }
        else {
            let n = NLLanguageRecognizer(); n.languageHints = [.english: 5]; n.processString(lines.joined(separator: "\n"))
            let l = n.dominantLanguage?.rawValue ?? "en"
            (from, to, todo) = (l, l == mine ? "he" : mine, lines)
        }
        return todo.isEmpty ? nil : (from, to, todo)
    }
    /// Vowel points only confuse a translator.
    private static func bare(_ s: String) -> String { s.replacingOccurrences(of: "[\u{0591}-\u{05C7}]", with: "", options: .regularExpression) }
    /// The whole song at once, from Shir's server; nil if it can't right now.
    private static func whole(_ lines: [String], _ from: String, _ to: String, _ song: Track?) async -> [String: String]? {
        guard lines.count <= 250, let token = try? await Account.shared.token() else { return nil }
        struct Answer: Decodable { var lines: [String] }
        let code = { (c: String) in c == "iw" ? "he" : String(c.prefix { $0 != "-" }) }
        var r = URLRequest(url: URL(string: "https://words.shir.invalid/translate")!)
        r.httpMethod = "POST"; r.timeoutInterval = 30
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization"); r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["from": code(from), "to": code(to), "title": song?.title ?? "", "artist": song?.artistLine ?? "", "lines": lines.map(bare)] as [String: Any])
        let start = Date()
        guard let (d, resp) = try? await URLSession.shared.data(for: r) else { return nil }
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let a = try? JSONDecoder().decode(Answer.self, from: d), a.lines.count == lines.count else {
            Backend.shared.addLog("translate: server said \((resp as? HTTPURLResponse)?.statusCode ?? 0), using iOS's translator"); return nil
        }
        Backend.shared.addLog(String(format: "translate: %d lines together in %.1f s", lines.count, Date().timeIntervalSince(start)))
        return Dictionary(zip(lines, a.lines).filter { !$0.1.isEmpty }, uniquingKeysWith: { a, _ in a })
    }
    // Kept on the phone, so a song is only translated once.
    private static func file(_ key: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("translations", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let to = Locale.preferredLanguages.first ?? "en"
        return dir.appendingPathComponent(String((key + "|" + to).map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }.prefix(120)) + ".json")
    }
    private static func kept(_ key: String) -> [String: String]? { (try? Data(contentsOf: file(key))).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } }
    private static func keep(_ t: [String: String], _ key: String) { if let d = try? JSONEncoder().encode(t) { try? d.write(to: file(key), options: .atomic) } }
    private static func name(_ c: String) -> String { Locale(identifier: "en").localizedString(forLanguageCode: c) ?? c }
    private static func pair(_ from: String, _ to: String) async -> Pair? {
        guard #available(iOS 18.0, *) else { return nil }
        let a = LanguageAvailability(), regions = ["he": "he-IL", "en": "en-US"]
        for f in [from, regions[from]].compactMap({ $0 }) { for t in [to, regions[to]].compactMap({ $0 }) {
            let p = Pair(from: Locale.Language(identifier: f), to: Locale.Language(identifier: t))
            if await a.status(from: p.from, to: p.to) != .unsupported { return p }
        } }
        return nil
    }
    private func fail(_ why: String) {
        busy = false
        Backend.shared.addLog("translate: " + why)
        if asked { problem = why; asked = false }
    }
    @available(iOS 18.0, *) func run(_ session: TranslationSession) async {
        guard on, let j = job, done[j.key] == nil, running != j.key else { return }
        running = j.key; defer { if running == j.key { running = nil } }
        // Vowel points only confuse it.
        let asks = j.lines.enumerated().map { TranslationSession.Request(sourceText: $0.element.replacingOccurrences(of: "[\u{0591}-\u{05C7}]", with: "", options: .regularExpression), clientIdentifier: String($0.offset)) }
        do {
            let start = Date()
            var out: [String: String] = [:]
            for r in try await session.translations(from: asks) {
                if let i = r.clientIdentifier.flatMap({ Int($0) }), j.lines.indices.contains(i) { out[j.lines[i]] = r.targetText.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            if done.count > 60 { done = [:] }
            withAnimation(.easeOut(duration: 0.3)) { done[j.key] = out }
            Backend.shared.addLog(String(format: "translate: %d lines in %.1f s", out.count, Date().timeIntervalSince(start)))
            if job?.key == j.key { busy = false; asked = false }
        } catch is CancellationError { if job?.key == j.key { busy = false } }
        catch { if job?.key == j.key { fail("The translation didn't work. If iOS asks to download a language, allow it, then try again. (\(error.localizedDescription))") } }
    }
}

/// Where the translating happens: iOS only lends its translator to a view on the screen (it may ask there to download a language).
struct Translates: ViewModifier {
    @ObservedObject var t = LyricsTranslation.shared
    @ObservedObject var s = LyricsStore.shared
    /// The full-screen words are in a window of their own, above the others: only the top one translates.
    var full = false
    @ObservedObject var stage = FullStage.shared
    private var top: Bool { full || stage.kind != .lyrics }
    func body(content: Content) -> some View {
        Group {
            if #available(iOS 18.0, *) { content.modifier(Session(job: top && t.on ? t.job : nil)) } else { content }
        }
        .onChange(of: "\(s.forId ?? "")|\(s.current?.source ?? "")|\(s.loading)", initial: true) { _, _ in if top { t.prepare() } }
        .alert("Can't translate this", isPresented: Binding(get: { top && t.problem != nil }, set: { if !$0 { t.problem = nil } })) { Button("OK", role: .cancel) {} } message: { Text(t.problem ?? "") }
    }
    @available(iOS 18.0, *) struct Session: ViewModifier {
        let job: LyricsTranslation.Job?
        @LabState private var config: TranslationSession.Configuration?
        func body(content: Content) -> some View {
            content
                .translationTask(config) { session in await LyricsTranslation.shared.run(session) }
                .onChange(of: job, initial: true) { _, j in
                    guard let j else { return }
                    if var c = config, c.source == j.pair.from, c.target == j.pair.to { c.invalidate(); config = c }
                    else if #available(iOS 26.4, *) { config = TranslationSession.Configuration(source: j.pair.from, target: j.pair.to, preferredStrategy: .highFidelity) }
                    else { config = TranslationSession.Configuration(source: j.pair.from, target: j.pair.to) }
                }
        }
    }
}

/// Turns the translation on or off: a round button, or with its name (at the foot of the words, like Spotify's).
struct TranslateButton: View {
    var named = false
    var size: CGFloat = 43
    @ObservedObject var t = LyricsTranslation.shared
    @ObservedObject var s = LyricsStore.shared
    /// The same words on Google Translate's own page, to compare (it takes up to 5000 letters).
    private func google() {
        guard let r = s.current else { return }
        var text = r.plain ?? ""
        if let syn = r.synced, case let l = LRC.parse(syn), !l.isEmpty { text = l.map(\.text).joined(separator: "\n") }
        let mostlyHebrew = lyricsAreRTL(text.components(separatedBy: "\n"))
        var c = URLComponents(string: "https://translate.google.com/")!
        c.queryItems = [URLQueryItem(name: "sl", value: "auto"), URLQueryItem(name: "tl", value: mostlyHebrew ? "en" : "iw"), URLQueryItem(name: "op", value: "translate"), URLQueryItem(name: "text", value: String(text.prefix(4900)))]
        if let u = c.url { UIApplication.shared.open(u) }
    }
    var body: some View {
        if t.possible, s.current != nil {
            Button { Haptics.tab(); withAnimation(.easeOut(duration: 0.25)) { t.toggle() } } label: {
                Group {
                    if named {
                        HStack(spacing: 7) { Image(systemName: LyricsTranslation.icon); Text(t.busy ? "Translating…" : "Translate").fixedSize() }
                            .font(.system(size: 14, weight: .semibold)).padding(.horizontal, 13).frame(height: 36)
                    } else { Image(systemName: LyricsTranslation.icon).font(.system(size: size * 0.38, weight: .semibold)).frame(width: size, height: size) }
                }
                .opacity(t.busy ? 0.5 : 1)
                .foregroundStyle(t.on ? Color.black.opacity(0.75) : .white)
                .background { if t.on { Capsule().fill(.white.opacity(0.92)) } }
                .modifier(Glass(shape: Capsule()))
                .contentShape(Capsule())
            }
            .buttonStyle(Press())
            .contextMenu { Button { google() } label: { Label("Open in Google Translate", systemImage: "safari") } }
            .accessibilityLabel("Translate lyrics").accessibilityAddTraits(t.on ? .isSelected : [])
        }
    }
}
