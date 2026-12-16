import SwiftUI

struct LyricsResult: Codable, Hashable {
    var source: String
    var synced: String?
    var plain: String?
}

struct LyricLine: Hashable { var t: Double; var text: String }

enum LRC {
    static func parse(_ s: String) -> [LyricLine] {
        var out: [LyricLine] = []
        let re = try! NSRegularExpression(pattern: #"\[(\d+):(\d+(?:\.\d+)?)\]"#)
        for raw in s.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            let ns = line as NSString
            let ms = re.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard let last = ms.last else { continue }
            let text = ns.substring(from: last.range.location + last.range.length)
                .replacingOccurrences(of: #"<\d+:\d+(\.\d+)?>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            for m in ms {
                let t = Double(ns.substring(with: m.range(at: 1)))! * 60 + Double(ns.substring(with: m.range(at: 2)))!
                out.append(LyricLine(t: t, text: text))
            }
        }
        return out.sorted { $0.t < $1.t }
    }
}

@MainActor final class LyricsStore: ObservableObject {
    static let shared = LyricsStore()
    @Published var results: [LyricsResult] = []
    @Published var chosen = 0
    @Published var loading = false
    @Published var forId: String?
    private var cache: [String: [LyricsResult]] = [:]

    func load(_ t: Track) {
        guard forId != t.id else { return }
        forId = t.id; chosen = 0
        if let c = cache[t.id] { results = c; return }
        results = []; loading = true
        Task {
            let artist = t.artists.first?.name ?? ""
            let r = (try? await Backend.shared.call("lyrics", [t.id, t.title, artist, t.duration], as: [LyricsResult].self)) ?? []
            cache[t.id] = r
            if forId == t.id { results = r; loading = false }
        }
    }
}

struct LyricsView: View {
    @ObservedObject var p = Player.shared
    @ObservedObject var s = LyricsStore.shared
    var close: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Lyrics").font(.title2.bold())
                Spacer()
                TonalButton(icon: "chevron.down", size: 44) { withAnimation { close() } }
            }
            if s.results.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(Array(s.results.enumerated()), id: \.offset) { i, r in
                            Button { s.chosen = i } label: {
                                HStack(spacing: 4) {
                                    Text(r.source)
                                    if r.synced != nil { Image(systemName: "clock") }
                                }
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(Capsule().fill(.white.opacity(i == s.chosen ? 0.3 : 0.1)))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            content
        }
        .onAppear { if let t = p.current { s.load(t) } }
        .onChange(of: p.current?.id) { _ in if let t = p.current { s.load(t) } }
    }

    @ViewBuilder var content: some View {
        if s.loading {
            Spacer(); ProgressView("Looking in all sources…"); Spacer()
        } else if s.results.isEmpty {
            Spacer()
            VStack(spacing: 8) {
                Image(systemName: "text.quote").font(.largeTitle)
                Text("No lyrics found for this song").font(.headline)
                Text("Most Jewish songs aren't in the lyrics databases yet.").font(.footnote).foregroundStyle(.secondary)
            }.multilineTextAlignment(.center)
            Spacer()
        } else {
            let r = s.results[min(s.chosen, s.results.count - 1)]
            if let syn = r.synced, case let lines = LRC.parse(syn), !lines.isEmpty {
                synced(lines)
            } else {
                ScrollView {
                    Text(r.plain ?? r.synced ?? "")
                        .font(.title3.weight(.semibold)).lineSpacing(6)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical)
                }
            }
        }
    }

    func synced(_ lines: [LyricLine]) -> some View {
        let cur = lines.lastIndex { $0.t <= p.time + 0.3 } ?? -1
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                        Text(l.text.isEmpty ? "♪" : l.text)
                            .font(.title2.bold())
                            .foregroundStyle(i == cur ? Color.white : Color.white.opacity(i < cur ? 0.45 : 0.3))
                            .scaleEffect(i == cur ? 1.03 : 1, anchor: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { p.seek(l.t) }
                            .id(i)
                    }
                }.padding(.vertical, 120)
            }
            .onChange(of: cur) { c in withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(max(c, 0), anchor: .center) } }
            .onAppear { proxy.scrollTo(max(cur, 0), anchor: .center) }
        }
    }
}
