import SwiftUI
import UIKit
import CoreImage

/// Material You–style dynamic colour: a palette taken from the current song's artwork (like the original Shir).
@MainActor
final class Theme: ObservableObject {
    static let shared = Theme()
    @Published var accent = Color(red: 0.88, green: 0.75, blue: 0.53)          // primary
    @Published var onAccent = Color(red: 0.22, green: 0.16, blue: 0.08)        // text on primary
    @Published var container = Color(red: 0.20, green: 0.17, blue: 0.12)      // tonal surface
    @Published var surface = Color(red: 0.09, green: 0.08, blue: 0.06)         // background tint
    private var lastId: String?
    private let ctx = CIContext(options: [.workingColorSpace: NSNull()])
    private var lastRGB: (CGFloat, CGFloat, CGFloat)?
    /// Deep colour from the current artwork (used by the Spotify-style player and mini player).
    @Published var artColor = Color(red: 0.25, green: 0.22, blue: 0.2)

    /// Stronger, and always light enough for black words and dark enough for white ones (the Spotify theme's lyrics).
    @Published var lyricsColor = Color(red: 0.45, green: 0.42, blue: 0.4)
    private static func forLyrics(_ h: CGFloat, _ s: CGFloat) -> Color {
        func light(_ c: UIColor) -> CGFloat {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            func l(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * l(r) + 0.7152 * l(g) + 0.0722 * l(b)
        }
        var s = s < 0.1 ? s : min(0.85, max(0.4, s * 1.3))
        while true {
            for b in stride(from: CGFloat(0.35), through: 0.92, by: 0.02) where light(UIColor(hue: h, saturation: s, brightness: b, alpha: 1)) >= 0.155 { return Color(hue: h, saturation: s, brightness: b) }
            if s <= 0 { return Color(white: 0.45) }
            s = max(0, s - 0.05)
        }
    }

    enum Style: String, CaseIterable { case materialYou = "Material You", spotify = "Spotify", appleMusic = "Apple Music", youtubeMusic = "YouTube Music" }
    @Published var style: Style = Style(rawValue: (UserDefaults.standard.string(forKey: "themeStyle") ?? "").replacingOccurrences(of: "Bloom", with: "Apple Music")) ?? .materialYou   // called Bloom in Shir 9.7–10.0

    func setStyle(_ st: Style) {
        style = st; UserDefaults.standard.set(st.rawValue, forKey: "themeStyle")
        if st == .materialYou { if let rgb = lastRGB { apply(rgb) } else { fixed(0xE0BF87, 0x382914, 0x332B1F, 0x17140F) } }
        else { applyFixed() }
    }
    private func hex(_ v: Int) -> Color { Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255) }
    private func fixed(_ a: Int, _ on: Int, _ c: Int, _ s: Int) {
        withAnimation(.easeInOut(duration: 0.4)) { accent = hex(a); onAccent = hex(on); container = hex(c); surface = hex(s) }
    }
    private func applyFixed() {
        switch style {
        case .spotify: fixed(0x1DB954, 0x000000, 0x282828, 0x121212)
        case .appleMusic: fixed(0xFA2D48, 0xFFFFFF, 0x1C1C1E, 0x000000)
        case .youtubeMusic: fixed(0xFF0033, 0xFFFFFF, 0x212121, 0x030303)
        case .materialYou: break
        }
    }

    func update(for t: Track?) {
        if style != .materialYou { applyFixed() }
        guard let t, t.id != lastId, let url = artURL(t.art, 120) else { return }
        lastId = t.id
        Task {
            guard let img = await ImageStore.shared.load(url), let rgb = averageColor(img) else { lastId = nil; return }   // try again next time
            apply(rgb)
        }
    }

    /// A deep colour from any artwork (for page backgrounds like Spotify's album header).
    func deepColor(_ thumb: String) async -> Color? {
        guard let url = artURL(thumb, 120), let img = await ImageStore.shared.load(url), let rgb = averageColor(img) else { return nil }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(hue: h, saturation: min(0.65, max(0.12, s)), brightness: min(0.55, max(0.3, b * 0.85)))
    }

    private func averageColor(_ img: UIImage) -> (CGFloat, CGFloat, CGFloat)? {
        guard let ci = CIImage(image: img) else { return nil }
        let f = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: ci, kCIInputExtentKey: CIVector(cgRect: ci.extent)])
        guard let out = f?.outputImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        ctx.render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        return (CGFloat(px[0]) / 255, CGFloat(px[1]) / 255, CGFloat(px[2]) / 255)
    }

    /// Tonal palette from one seed colour: keep its hue, set saturation/brightness per role.
    private func apply(_ rgb: (CGFloat, CGFloat, CGFloat)) {
        lastRGB = rgb
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        withAnimation(.easeInOut(duration: 0.6)) { artColor = Color(hue: h, saturation: min(0.7, max(0.15, s)), brightness: min(0.5, max(0.28, b * 0.8))); lyricsColor = Self.forLyrics(h, s) }
        guard style == .materialYou else { return }
        let sat = s < 0.12 ? 0.10 : min(0.55, max(0.30, s))     // greys stay muted, colours get Material-like chroma
        withAnimation(.easeInOut(duration: 0.6)) {
            accent = Color(hue: h, saturation: sat * 0.75, brightness: 0.90)
            onAccent = Color(hue: h, saturation: sat, brightness: 0.22)
            container = Color(hue: h, saturation: sat * 0.8, brightness: 0.24)
            surface = Color(hue: h, saturation: sat * 0.8, brightness: 0.10)
        }
    }
}

/// Round tonal icon button (Material "filled tonal" style).
struct TonalButton: View {
    let icon: String; var size: CGFloat = 56; var active = false; let action: () -> Void
    @ObservedObject var th = Theme.shared
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size * 0.38, weight: .semibold))
                .frame(width: size, height: size)
                .background(active ? th.accent : th.container, in: RoundedRectangle(cornerRadius: size * 0.36, style: .continuous))
                .foregroundStyle(active ? th.onAccent : th.accent)
        }.buttonStyle(Press())
    }
}

/// Thick rounded progress bar with a draggable split, like the original app's seek bar.
struct SeekBar: View {
    let value: Double; let total: Double; let onSeek: (Double) -> Void
    @ObservedObject var th = Theme.shared
    @LabState private var drag: Double?
    var body: some View {
        GeometryReader { g in
            let frac = CGFloat(min(1, max(0, (drag ?? value) / max(1, total))))
            let w = g.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(th.container).frame(height: 16)
                Capsule().fill(th.accent).frame(width: max(16, w * frac), height: 16)
                Capsule().fill(th.accent).frame(width: 5, height: 36).offset(x: max(0, min(w - 5, w * frac - 2.5)))
            }
            .frame(height: 36)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag = Double(max(0, min(1, $0.location.x / w))) * total }
                .onEnded { _ in if let d = drag { onSeek(d) }; drag = nil })
        }.frame(height: 36)
    }
}
