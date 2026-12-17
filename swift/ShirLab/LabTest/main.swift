import AVFoundation
// Plays the test song through LongSong's playlist, like the app does with a long song, and says what happens.
let file = URL(fileURLWithPath: "test.m4a"), data = try! Data(contentsOf: file)
guard let m = LongSong.make(data.prefix(262_144), URL(string: "http://127.0.0.1:8765/test.m4a")!, length: data.count) else { print("RESULT no playlist"); exit(1) }
let p = AVPlayer(playerItem: m.item)
p.automaticallyWaitsToMinimizeStalling = true
let t0 = Date(); p.play()
var started: Double?
for i in 0..<80 {
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    if started == nil, p.currentTime().seconds > 0.05 { started = Date().timeIntervalSince(t0); print("RESULT sound after", started!) }
    if i % 10 == 0 { print("t", p.currentTime().seconds, "status", m.item.status.rawValue, m.item.error?.localizedDescription ?? "", "dur", m.item.duration.seconds) }
}
var seeked = false
p.seek(to: CMTime(seconds: 100, preferredTimescale: 600)) { ok in seeked = ok }
RunLoop.main.run(until: Date().addingTimeInterval(4))
print("RESULT after seek to 100:", p.currentTime().seconds, "ok", seeked, "duration", m.item.duration.seconds)
print("RESULT", started != nil && p.currentTime().seconds > 100 ? "PASS" : "FAIL", m.loader)
