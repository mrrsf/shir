import WidgetKit
import SwiftUI
import AppIntents

// Shir's widgets: what's playing (Home Screen and Lock Screen), quick play buttons, and Control Center buttons.
// The app writes what's playing into the shared app group (WidgetShared.swift); the buttons run in the app.

@main
struct ShirWidgetBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingWidget()
        QuickPlayWidget()
        PlayPauseControl()
        NextControl()
        LikedControl()
    }
}

// MARK: - Data

struct NowEntry: TimelineEntry {
    var date = Date()
    var state: ShirNowState
    var art: UIImage?
}

struct NowProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowEntry {
        var s = ShirNowState(); s.songId = "x"; s.title = "Shir"; s.artist = "Your music"
        return NowEntry(state: s)
    }
    func getSnapshot(in context: Context, completion: @escaping (NowEntry) -> Void) {
        let e = load()
        completion(context.isPreview && e.state.title.isEmpty ? placeholder(in: context) : e)
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<NowEntry>) -> Void) {
        completion(Timeline(entries: [load()], policy: .never))   // the app reloads it when the song changes
    }
    private func load() -> NowEntry {
        let s = ShirShared.read()
        var img: UIImage?
        if !s.songId.isEmpty, s.artId == s.songId, let u = ShirShared.artURL { img = UIImage(contentsOfFile: u.path) }
        return NowEntry(state: s, art: img)
    }
}

private let shirGreen = Color(red: 0.11, green: 0.73, blue: 0.33)
private let playerURL = URL(string: "shir://player")!

private struct Background: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.16, green: 0.16, blue: 0.17), Color(red: 0.07, green: 0.07, blue: 0.08)], startPoint: .top, endPoint: .bottom)
    }
}

private struct Cover: View {
    let image: UIImage?
    let size: CGFloat
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { ZStack { Color.white.opacity(0.1); Image(systemName: "music.note").font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(.white.opacity(0.6)) } }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.1, style: .continuous))
    }
}

private struct ControlButton: View {
    let action: ShirWidgetAction
    let symbol: String
    var size: CGFloat = 18
    var tint: Color = .white
    var body: some View {
        Button(intent: ShirWidgetIntent(action)) {
            Image(systemName: symbol).font(.system(size: size, weight: .bold)).foregroundStyle(tint).frame(minWidth: 30, minHeight: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Now Playing

struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ShirShared.nowKind, provider: NowProvider()) { e in NowView(e: e) }
            .configurationDisplayName("Now Playing")
            .description("What's playing in Shir, with play, skip and like.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct NowView: View {
    @Environment(\.widgetFamily) var family
    let e: NowEntry
    var s: ShirNowState { e.state }
    var nothing: Bool { s.songId.isEmpty }
    var title: String { !s.signedIn ? "Sign in to Shir" : nothing ? "Shir" : s.title }
    var subtitle: String { !s.signedIn ? "Open the app to sign in" : nothing ? "Tap play for your liked songs" : s.artist }
    var playSymbol: String { s.playing ? "pause.fill" : "play.fill" }

    var body: some View {
        content
            .widgetURL(playerURL)
            .containerBackground(for: .widget) {
                switch family {
                case .accessoryCircular, .accessoryRectangular, .accessoryInline: Color.clear
                default: Background()
                }
            }
    }

    @ViewBuilder var content: some View {
        switch family {
        case .accessoryInline:
            Label(nothing ? "Shir" : "\(s.title) • \(s.artist)", systemImage: s.playing ? "waveform" : "music.note")
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                if s.signedIn { ControlButton(action: .toggle, symbol: playSymbol, size: 22) }
                else { Image(systemName: "music.note").font(.system(size: 22, weight: .bold)) }
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label("Shir", systemImage: s.playing ? "waveform" : "music.note").font(.caption2.weight(.semibold)).widgetAccentable()
                Text(title).font(.headline).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            HStack(spacing: 14) {
                Cover(image: e.art, size: 118)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(.white).lineLimit(2)
                    Text(subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    Spacer(minLength: 6)
                    if s.signedIn {
                        HStack {
                            ControlButton(action: .like, symbol: s.liked ? "heart.fill" : "heart", tint: s.liked ? shirGreen : .white.opacity(0.8)).opacity(nothing ? 0 : 1)
                            Spacer()
                            ControlButton(action: .previous, symbol: "backward.fill")
                            Spacer()
                            Button(intent: ShirWidgetIntent(.toggle)) {
                                Image(systemName: playSymbol).font(.system(size: 18, weight: .bold)).foregroundStyle(.black)
                                    .frame(width: 40, height: 40).background(Circle().fill(.white))
                            }.buttonStyle(.plain)
                            Spacer()
                            ControlButton(action: .next, symbol: "forward.fill")
                        }
                    }
                }
            }
        default:
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Cover(image: e.art, size: 62)
                    Spacer()
                    if s.signedIn {
                        Button(intent: ShirWidgetIntent(.toggle)) {
                            Image(systemName: playSymbol).font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                                .frame(width: 34, height: 34).background(Circle().fill(.white))
                        }.buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 6)
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                if s.signedIn, !nothing {
                    HStack {
                        ControlButton(action: .previous, symbol: "backward.fill", size: 14)
                        Spacer()
                        ControlButton(action: .like, symbol: s.liked ? "heart.fill" : "heart", size: 14, tint: s.liked ? shirGreen : .white.opacity(0.8))
                        Spacer()
                        ControlButton(action: .next, symbol: "forward.fill", size: 14)
                    }
                    .padding(.top, 4)
                }
            }
        }
    }
}

// MARK: - Quick play

struct QuickPlayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ShirShared.quickKind, provider: NowProvider()) { e in QuickView(e: e) }
            .configurationDisplayName("Quick Play")
            .description("Start your liked songs, a shuffle, your downloads or what you played lately with one tap.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct QuickView: View {
    @Environment(\.widgetFamily) var family
    let e: NowEntry
    private let items: [(ShirWidgetAction, String, String, Color)] = [
        (.liked, "heart.fill", "Liked Songs", Color(red: 0.45, green: 0.3, blue: 0.95)),
        (.shuffleLiked, "shuffle", "Shuffle", shirGreen),
        (.downloads, "arrow.down.circle.fill", "Downloaded", Color(red: 0.1, green: 0.55, blue: 0.45)),
        (.recent, "clock.fill", "Recently Played", Color(red: 0.85, green: 0.45, blue: 0.2)),
    ]
    var body: some View {
        Group {
            if !e.state.signedIn {
                VStack(spacing: 6) {
                    Image(systemName: "music.note").font(.title2.weight(.bold))
                    Text("Sign in to Shir").font(.subheadline.weight(.semibold))
                }.foregroundStyle(.white)
            } else {
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow { tile(items[0]); tile(items[1]) }
                    GridRow { tile(items[2]); tile(items[3]) }
                }
            }
        }
        .widgetURL(playerURL)
        .containerBackground(for: .widget) { Background() }
    }

    func tile(_ i: (ShirWidgetAction, String, String, Color)) -> some View {
        Button(intent: ShirWidgetIntent(i.0)) {
            HStack(spacing: 6) {
                Image(systemName: i.1).font(.system(size: family == .systemSmall ? 20 : 16, weight: .bold))
                if family != .systemSmall { Text(i.2).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8) }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(i.3.opacity(0.85)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Control Center (and the Lock Screen and Action button)

struct PlayPauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "ShirPlayPause") {
            ControlWidgetButton(action: ShirWidgetIntent(.toggle)) { Label("Play or Pause Shir", systemImage: "playpause.fill") }
        }
        .displayName("Play or Pause")
        .description("Plays or pauses Shir.")
    }
}

struct NextControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "ShirNext") {
            ControlWidgetButton(action: ShirWidgetIntent(.next)) { Label("Next Song", systemImage: "forward.fill") }
        }
        .displayName("Next Song")
        .description("Skips to the next song in Shir.")
    }
}

struct LikedControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "ShirShuffleLiked") {
            ControlWidgetButton(action: ShirWidgetIntent(.shuffleLiked)) { Label("Shuffle Liked Songs", systemImage: "heart.fill") }
        }
        .displayName("Shuffle Liked Songs")
        .description("Shuffles your liked songs in Shir.")
    }
}
