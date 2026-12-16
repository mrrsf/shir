import SwiftUI
import WebKit

@main
struct ShirLabApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

/// Keeps the hidden web view in the window so WebKit keeps running its JavaScript.
struct HiddenWeb: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { Engine.shared.webView }
    func updateUIView(_ v: WKWebView, context: Context) {}
}

struct ContentView: View {
    @ObservedObject var e = Engine.shared
    @LabState private var q = "Shmueli Ungar"
    @LabState private var showLog = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                HStack {
                    TextField("Search songs", text: $q).textFieldStyle(.roundedBorder)
                        .onSubmit { e.search(q) }
                    Button("Search") { e.search(q) }.buttonStyle(.borderedProminent)
                }.padding(.horizontal)
                Text(e.status).font(.footnote).foregroundStyle(.secondary)
                List(e.results) { s in
                    Button { e.play(s) } label: {
                        HStack {
                            AsyncImage(url: URL(string: s.thumb)) { $0.resizable() } placeholder: { Color.gray.opacity(0.2) }
                                .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading) {
                                Text(s.title).lineLimit(1)
                                Text(s.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }.listStyle(.plain)
                if !e.nowPlaying.isEmpty {
                    HStack {
                        Text(e.nowPlaying).lineLimit(1)
                        Spacer()
                        Button { e.togglePause() } label: { Image(systemName: e.isPlaying ? "pause.fill" : "play.fill").font(.title2) }
                    }.padding().background(.thinMaterial)
                }
                HiddenWeb().frame(width: 1, height: 1).opacity(0.01)
            }
            .navigationTitle("Shir Lab")
            .toolbar { Button("Log") { showLog = true } }
            .sheet(isPresented: $showLog) {
                ScrollView { Text(e.log.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled).padding() }
            }
        }
    }
}
