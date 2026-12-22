import AVKit
import SwiftUI

/// The picture of the music video that's playing. Picture in picture starts by itself when you leave Shir.
struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
        var pip: AVPictureInPictureController?
    }
    func makeUIView(context: Context) -> Surface {
        let v = Surface()
        v.video.videoGravity = .resizeAspect
        v.video.player = player
        if AVPictureInPictureController.isPictureInPictureSupported() {
            v.pip = AVPictureInPictureController(playerLayer: v.video)
            v.pip?.canStartPictureInPictureAutomaticallyFromInline = true
        }
        return v
    }
    func updateUIView(_ v: Surface, context: Context) { if v.video.player !== player { v.video.player = player } }
    static func dismantleUIView(_ v: Surface, coordinator: ()) { v.pip = nil; v.video.player = nil }
}

/// Sits in the player where a song's cover would be.
struct VideoCover: View {
    let t: Track
    let width: CGFloat, maxHeight: CGFloat
    @ObservedObject var p = Player.shared
    @ObservedObject var stage = FullStage.shared
    var body: some View {
        let h = min(width / p.videoAspect, maxHeight), w = h * p.videoAspect
        VStack(spacing: 14) {
            ZStack {
                Color.black
                RemoteImage(url: artURL(t.art)) { $0.resizable().scaledToFill() } placeholder: { Color.clear }.frame(width: w, height: h).clipped()
                if stage.kind != .video { VideoSurface(player: p.player) }
                if p.loading { Color.black.opacity(0.35); ProgressView().tint(.white) }
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
            .overlay(alignment: .bottomTrailing) {
                Button { stage.open(.video) } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 36, height: 36).modifier(Glass(shape: Circle())).padding(8).contentShape(Rectangle())
                }.buttonStyle(Press()).accessibilityLabel("Full screen")
            }
            .animation(.easeInOut(duration: 0.25), value: p.videoAspect)
            Button { p.switchToSong() } label: {
                HStack(spacing: 7) { Image(systemName: "music.note"); Text("Switch to song") }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 14).frame(height: 34)
                    .modifier(Glass(shape: Capsule()))
            }.buttonStyle(Press())
        }
    }
}

/// The same video over the whole screen, with Shir's own controls. Tap to show or hide them; pinch out to fill the
/// screen (the edges are cut off), pinch in for the whole picture.
struct VideoFull: View {
    @ObservedObject var p = Player.shared
    @LabState private var controls = true
    @LabState private var fill = UserDefaults.standard.bool(forKey: "videoFill")
    @LabState private var pinch: CGFloat = 1
    /// How much bigger the picture must be to cover the whole screen.
    private func fillScale(_ s: CGSize) -> CGFloat {
        guard s.width > 0, s.height > 0, p.videoAspect > 0 else { return 1 }
        let screen = s.width / s.height
        return max(screen / p.videoAspect, p.videoAspect / screen)
    }
    @LabState private var hide: Task<Void, Never>?
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { g in
                let top = fillScale(g.size)
                VideoSurface(player: p.player)
                    .frame(width: g.size.width, height: g.size.height)
                    .scaleEffect(min(max((fill ? top : 1) * pinch, 0.9), top * 1.1))
            }.ignoresSafeArea()
            if p.loading { ProgressView().tint(.white) }
            if controls {
                LinearGradient(colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom).ignoresSafeArea().allowsHitTesting(false)
                VStack(spacing: 0) {
                    HStack {
                        Button { FullStage.shared.close() } label: {
                            Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 17, weight: .semibold)).frame(width: 46, height: 46).modifier(Glass(shape: Circle()))
                        }.buttonStyle(Press()).accessibilityLabel("Leave full screen")
                        Spacer()
                        AirPlayButton().frame(width: 34, height: 34)
                    }
                    Spacer()
                    HStack(spacing: 46) {
                        Button { touch(); p.previous() } label: { Image(systemName: "backward.end.fill").font(.system(size: 30)).frame(width: 56, height: 56) }
                        Button { touch(); p.toggle() } label: {
                            Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 44)).frame(width: 72, height: 72).contentTransition(.symbolEffect(.replace))
                        }
                        Button { p.next() } label: { Image(systemName: "forward.end.fill").font(.system(size: 30)).frame(width: 56, height: 56) }
                    }.buttonStyle(Press()).opacity(p.loading ? 0 : 1)
                    Spacer()
                    VStack(alignment: .leading, spacing: 10) {
                        Text(p.current?.title ?? "").font(.headline).lineLimit(1)
                        SpSeekBar(duration: p.duration)
                    }
                }
                .foregroundStyle(.white).padding(24).transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { controls.toggle() }; if controls { touch() } }
        .simultaneousGesture(MagnifyGesture()
            .onChanged { pinch = $0.magnification }
            .onEnded { v in
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    if v.magnification > 1.08 { fill = true } else if v.magnification < 0.92 { fill = false }
                    pinch = 1
                }
                UserDefaults.standard.set(fill, forKey: "videoFill")
            })
        .onAppear { touch() }
        .onChange(of: p.videoOn) { _, on in if !on { FullStage.shared.close() } }      // the next one is a song
        .onDisappear { hide?.cancel() }
        .statusBarHidden().persistentSystemOverlays(.hidden).preferredColorScheme(.dark)
    }
    /// Hides the buttons after a while, as long as it's playing.
    private func touch() {
        hide?.cancel()
        hide = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            if !Task.isCancelled && p.isPlaying { withAnimation(.easeInOut(duration: 0.3)) { controls = false } }
        }
    }
}

// MARK: - App icon

enum AppIcons {
    static let all = ["Automatic", "Original", "Dark", "Midnight", "Black", "Light", "Gold", "Emerald", "Ocean", "Blend", "BlendDark", "Ribbon", "RibbonDark"]
    static func picture(_ n: String) -> UIImage? {
        Backend.resourceBundle.url(forResource: n, withExtension: "png", subdirectory: "icons").flatMap { UIImage(contentsOfFile: $0.path) }
    }
}
struct AppIconPicker: View {
    @LabState private var chosen = UIApplication.shared.alternateIconName?.replacingOccurrences(of: "Icon-", with: "") ?? "Automatic"
    @LabState private var problem = false
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 14)], spacing: 16) {
            ForEach(AppIcons.all, id: \.self) { n in
                Button { pick(n) } label: {
                    VStack(spacing: 6) {
                        if let i = AppIcons.picture(n) {
                            Image(uiImage: i).resizable().interpolation(.high).frame(width: 62, height: 62)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .padding(4)
                                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(chosen == n ? Theme.shared.accent : .clear, lineWidth: 2.5))
                        }
                        Text(n.replacingOccurrences(of: "Dark", with: n == "Dark" ? "Dark" : " dark")).lineLimit(1).font(.caption.weight(chosen == n ? .bold : .regular)).foregroundStyle(chosen == n ? .primary : .secondary)
                    }
                }.buttonStyle(Press()).accessibilityAddTraits(chosen == n ? .isSelected : [])
            }
        }
        .padding(.vertical, 8)
        .alert("Couldn't change the icon", isPresented: $problem) { Button("OK", role: .cancel) {} }
    }
    private func pick(_ n: String) {
        guard n != chosen else { return }
        let old = chosen; chosen = n
        UIApplication.shared.setAlternateIconName(n == "Automatic" ? nil : "Icon-" + n) { e in
            if let e { DispatchQueue.main.async { chosen = old; problem = true; Backend.shared.addLog("icon: \(e.localizedDescription)") } }
        }
    }
}

/// On a song's cover when the song has a music video (and music videos are on in Settings): watch it from the same spot.
struct SwitchToVideo: View {
    @ObservedObject var p = Player.shared
    var inset = true      // on top of the cover; false: in a row of its own
    var body: some View {
        if let t = p.current, p.videoFor == t.id, !p.videoOn {
            Button { p.switchToVideo() } label: {
                HStack(spacing: 7) { Image(systemName: "play.rectangle.fill"); Text("Switch to video") }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 14).frame(height: 34)
                    .modifier(Glass(shape: Capsule()))
            }
            .buttonStyle(Press()).padding(inset ? 12 : 0).padding(.bottom, inset ? 0 : 12).transition(.opacity)
        }
    }
}
