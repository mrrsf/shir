import AVKit
import MediaPlayer
import SwiftUI

/// Music videos: Apple's own full-screen player (picture in picture, AirPlay, turning the phone), streaming straight
/// from YouTube. The music pauses meanwhile. Only opens what the kosher filter and the Music videos switch allow.
@MainActor final class VideoScreen: NSObject, AVPlayerViewControllerDelegate {
    static let shared = VideoScreen()
    private var vc: Screen?
    private var player: AVPlayer?
    private var track: Track?
    private var small = false            // playing in the little picture-in-picture window
    private var subs: [NSObjectProtocol] = []
    private var rate: NSKeyValueObservation?, status: NSKeyValueObservation?
    var isOpen: Bool { vc != nil }

    private final class Screen: AVPlayerViewController {
        var closed: (() -> Void)?
        override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); if isBeingDismissed || presentingViewController == nil { closed?() } }
    }

    func open(_ t: Track) {
        guard Kosher.shared.ok(t), let top = Self.top() else { return }
        close()
        Player.shared.pause()
        let v = Screen()
        v.delegate = self
        v.allowsPictureInPicturePlayback = true
        v.canStartPictureInPictureAutomaticallyFromInline = true
        v.updatesNowPlayingInfoCenter = false       // done here, so the lock screen buttons go to the video
        v.modalPresentationStyle = .fullScreen
        v.closed = { [weak self, weak v] in if let self, self.vc === v, !self.small { self.finish() } }
        vc = v; track = t
        let p = AVPlayer(); player = p; v.player = p
        rate = p.observe(\.timeControlStatus) { [weak self] _, _ in Task { @MainActor in self?.nowPlaying() } }
        top.present(v, animated: true)
        Task {
            struct Link: Codable { var url: String; var duration: Double }
            let l = try? await Backend.shared.call("videoLink", [t.id], as: Link?.self)
            guard vc === v else { return }
            guard let l, let u = URL(string: l.url) else { failed("no link"); return }
            let item = AVPlayerItem(url: u)
            item.externalMetadata = [Self.meta(.commonIdentifierTitle, t.title), Self.meta(.iTunesMetadataTrackSubTitle, t.artistLine)]
            status = item.observe(\.status) { [weak self] i, _ in
                let bad = i.status == .failed, why = i.error?.localizedDescription ?? ""
                Task { @MainActor in if bad, self?.vc === v { self?.failed(why) } else { self?.nowPlaying() } }
            }
            subs.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            })
            try? AVAudioSession.sharedInstance().setActive(true)
            p.replaceCurrentItem(with: item)
            p.play()
        }
    }
    func close() {
        guard let v = vc else { return }
        if v.presentingViewController != nil { v.dismiss(animated: true) }
        finish()
    }
    private func finish() {
        player?.pause(); player?.replaceCurrentItem(with: nil)
        subs.forEach(NotificationCenter.default.removeObserver); subs = []
        rate = nil; status = nil; player = nil; vc = nil; track = nil; small = false
        Player.shared.refreshNowPlaying()
    }
    private func failed(_ why: String) {
        Backend.shared.addLog("video \(track?.id ?? ""): \(why)")
        let a = UIAlertController(title: "Couldn't play this video", message: "Check your connection and try again.", preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .cancel) { [weak self] _ in self?.close() })
        vc?.present(a, animated: true)
    }

    // Lock screen and headphone buttons, sent here by Player while a video is open.
    func play() { player?.play() }
    func pause() { player?.pause() }
    func toggle() { if player?.timeControlStatus == .paused { play() } else { pause() } }
    func seek(_ s: Double) { player?.seek(to: CMTime(seconds: s, preferredTimescale: 600)) { [weak self] _ in Task { @MainActor in self?.nowPlaying() } } }
    private func nowPlaying() {
        guard let t = track, let p = player, let item = p.currentItem else { return }
        let d = item.duration.seconds
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: t.title, MPMediaItemPropertyArtist: t.artistLine,
            MPMediaItemPropertyPlaybackDuration: d.isFinite ? d : Double(t.duration),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, p.currentTime().seconds.isFinite ? p.currentTime().seconds : 0),
            MPNowPlayingInfoPropertyPlaybackRate: p.timeControlStatus == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
    }

    // Picture in picture.
    func playerViewControllerWillStartPictureInPicture(_ c: AVPlayerViewController) { small = true }
    func playerViewController(_ c: AVPlayerViewController, failedToStartPictureInPictureWithError error: Error) { small = false }
    func playerViewController(_ c: AVPlayerViewController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        small = false
        guard c.presentingViewController == nil, let top = Self.top() else { done(true); return }
        top.present(c, animated: true) { done(true) }
    }
    func playerViewControllerDidStopPictureInPicture(_ c: AVPlayerViewController) {
        small = false
        if c.presentingViewController == nil, vc === c { finish() }      // closed from the little window
    }

    private static func meta(_ id: AVMetadataIdentifier, _ v: String) -> AVMetadataItem {
        let m = AVMutableMetadataItem(); m.identifier = id; m.value = v as NSString; m.extendedLanguageTag = "und"; return m
    }
    private static func top() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let w = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.windows.first { $0.isKeyWindow }
        var v = w?.rootViewController
        while let n = v?.presentedViewController, !n.isBeingDismissed { v = n }
        return v
    }
}
