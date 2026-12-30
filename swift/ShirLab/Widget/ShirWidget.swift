import SwiftUI
import WidgetKit
import AppIntents

/// Shir's Home Screen widget: what's playing, with play/pause, previous and next.
struct NowEntry: TimelineEntry {
    var date = Date()
    var info: ShirShared.NowPlaying?
    var art: UIImage?
}

struct NowProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowEntry { NowEntry(info: .init(id: "", title: "Shir", artist: "Kosher music", playing: false)) }
    func getSnapshot(in context: Context, completion: @escaping (NowEntry) -> Void) { completion(load()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<NowEntry>) -> Void) {
        completion(Timeline(entries: [load()], policy: .never))      // the app asks for a refresh whenever the song changes
    }
    private func load() -> NowEntry {
        let art = ShirShared.artURL.flatMap { try? Data(contentsOf: $0) }.flatMap { UIImage(data: $0) }
        return NowEntry(info: ShirShared.read(), art: art)
    }
}

struct NowView: View {
    var entry: NowEntry
    @Environment(\.widgetFamily) var family

    var cover: some View {
        Group {
            if let a = entry.art { Image(uiImage: a).resizable().aspectRatio(contentMode: .fill) }
            else { ZStack { Color.white.opacity(0.08); Image(systemName: "music.note").font(.title2).foregroundStyle(.secondary) } }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
    var controls: some View {
        HStack(spacing: family == .systemSmall ? 14 : 24) {
            if family != .systemSmall {
                Button(intent: ShirWidgetPrevious()) { Image(systemName: "backward.fill") }
            }
            Button(intent: ShirWidgetToggle()) { Image(systemName: entry.info?.playing == true ? "pause.fill" : "play.fill").font(.title3) }
            Button(intent: ShirWidgetNext()) { Image(systemName: "forward.fill") }
        }
        .buttonStyle(.plain).foregroundStyle(.white)
    }
    var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.info?.title ?? "Nothing playing").font(.headline).lineLimit(1)
            Text(entry.info?.artist ?? "Open Shir to start a song").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    var body: some View {
        Group {
            if family == .systemSmall {
                VStack(alignment: .leading, spacing: 8) {
                    cover.frame(width: 56, height: 56)
                    titles
                    Spacer(minLength: 0)
                    controls
                }
            } else {
                HStack(spacing: 14) {
                    cover.aspectRatio(1, contentMode: .fit)
                    VStack(alignment: .leading, spacing: 10) {
                        titles
                        Spacer(minLength: 0)
                        controls
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .foregroundStyle(.white)
        .containerBackground(for: .widget) {
            ZStack {
                Color.black
                if let a = entry.art { Image(uiImage: a).resizable().aspectRatio(contentMode: .fill).blur(radius: 30).opacity(0.55) }
            }
        }
    }
}

struct ShirNowWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ShirNowPlaying", provider: NowProvider()) { NowView(entry: $0) }
            .configurationDisplayName("Now playing")
            .description("What's playing in Shir, with play/pause and skip.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct ShirWidgets: WidgetBundle {
    var body: some Widget { ShirNowWidget() }
}
