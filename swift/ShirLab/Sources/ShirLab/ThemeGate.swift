import SwiftUI

/// The very first screen on a new phone: which look Shir should have. Tapping one shows it at once; Settings can change it.
struct ThemeGate: View {
    @ObservedObject var th = Theme.shared
    var body: some View {
        ZStack {
            Color(white: 0.06).ignoresSafeArea()
            LinearGradient(colors: [th.accent.opacity(0.35), .clear, .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            GeometryReader { g in
                let wide = g.size.width >= 640
                // The Duo's clock column is on the right only: the same room on the left keeps things centred.
                let even = g.size.width >= 560 ? max(0, g.safeAreaInsets.trailing - g.safeAreaInsets.leading) : 0
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 22) {
                        VStack(spacing: 8) {
                            Text("Choose your look").font(.system(size: 32, weight: .heavy)).multilineTextAlignment(.center)
                            Text("Shir can look like the app you're used to. You can change this any time in Settings.")
                                .font(.system(size: 16)).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: wide ? 4 : 2), spacing: 14) {
                            ForEach([Theme.Style.spotify, .appleMusic, .youtubeMusic, .materialYou], id: \.self) { card($0) }
                        }
                        Button { Haptics.tab(); withAnimation { Prefs.shared.themeChosen = true } } label: {
                            Text("Continue").font(.system(size: 17, weight: .bold)).foregroundStyle(th.onAccent)
                                .frame(maxWidth: 420).frame(height: 52).background(th.accent, in: Capsule())
                        }.buttonStyle(Press())
                    }
                    .frame(maxWidth: 760).padding(.horizontal, 24).padding(.vertical, 24).padding(.leading, even)
                    .frame(maxWidth: .infinity).frame(minHeight: g.size.height)
                }.scrollBounceBehavior(.basedOnSize)
            }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }
    func card(_ s: Theme.Style) -> some View {
        let on = th.style == s
        return Button { Haptics.tab(); th.setStyle(s) } label: {
            VStack(spacing: 10) {
                LookPreview(style: s).frame(height: 168).frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                HStack(spacing: 6) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? th.accent : .white.opacity(0.4))
                    Text(s.rawValue).font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .padding(10)
            .background(.white.opacity(on ? 0.12 : 0.05), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(on ? th.accent : .clear, lineWidth: 2.5))
        }
        .buttonStyle(Press()).accessibilityLabel(s.rawValue).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A little drawing of the player in each look: its colours, cover shape and buttons.
private struct LookPreview: View {
    let style: Theme.Style
    private var tint: Color {
        switch style {
        case .spotify: return Color(red: 0.11, green: 0.73, blue: 0.33)
        case .appleMusic: return .white
        case .youtubeMusic: return Color(red: 1, green: 0, blue: 0.2)
        case .materialYou: return Color(red: 0.88, green: 0.75, blue: 0.53)
        }
    }
    private var back: [Color] {
        switch style {
        case .spotify: return [Color(red: 0.2, green: 0.33, blue: 0.27), Color(white: 0.07)]
        case .appleMusic: return [Color(red: 0.55, green: 0.25, blue: 0.35), Color(red: 0.25, green: 0.18, blue: 0.4)]
        case .youtubeMusic: return [Color(white: 0.16), Color(white: 0.02)]
        case .materialYou: return [Color(red: 0.24, green: 0.2, blue: 0.13), Color(red: 0.09, green: 0.08, blue: 0.06)]
        }
    }
    var body: some View {
        ZStack {
            LinearGradient(colors: back, startPoint: .top, endPoint: .bottom)
            VStack(spacing: 9) {
                RoundedRectangle(cornerRadius: style == .materialYou ? 16 : style == .appleMusic ? 8 : 4, style: .continuous)
                    .fill(LinearGradient(colors: [tint.opacity(0.9), tint.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 76, height: 76)
                    .overlay(Image(systemName: "music.note").font(.system(size: 26, weight: .semibold)).foregroundStyle(.black.opacity(0.35)))
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(style == .spotify ? .white : tint).frame(width: 40)
                }.frame(width: 96, height: style == .appleMusic ? 5 : 3)
                switch style {
                case .materialYou:
                    HStack(spacing: 5) {
                        tonal("backward.end.fill", 24); Image(systemName: "play.fill").font(.system(size: 12)).foregroundStyle(.black.opacity(0.75)).frame(width: 44, height: 26).background(tint, in: Capsule()); tonal("forward.end.fill", 24)
                    }
                case .appleMusic:
                    HStack(spacing: 18) { Image(systemName: "backward.fill"); Image(systemName: "play.fill").font(.system(size: 20)); Image(systemName: "forward.fill") }.font(.system(size: 14)).foregroundStyle(.white)
                case .spotify, .youtubeMusic:
                    HStack(spacing: 14) {
                        Image(systemName: "backward.end.fill")
                        Image(systemName: "play.fill").font(.system(size: 12)).foregroundStyle(.black).frame(width: 28, height: 28).background(.white, in: Circle())
                        Image(systemName: "forward.end.fill")
                    }.font(.system(size: 13)).foregroundStyle(.white)
                }
            }
        }.accessibilityHidden(true)
    }
    private func tonal(_ i: String, _ s: CGFloat) -> some View {
        Image(systemName: i).font(.system(size: 9)).foregroundStyle(tint).frame(width: s, height: 26).background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}
