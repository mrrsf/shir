/// Where in the song each chunk of sound belongs, to the sample. iOS gives a time with every chunk, but rounded: used as it
/// is, the version without the singer slipped a few samples at every chunk, a click twelve times a second. So the samples
/// are counted, and the given time is only believed when it's clearly somewhere else (you moved in the song).
struct TapClock {
    private var next: Int?
    /// More than any rounding, less than any real move.
    static let slack = 1024
    mutating func place(_ time: Int, _ n: Int) -> (at: Int, moved: Bool) {
        let at: Int, moved: Bool
        if let e = next, abs(time - e) <= Self.slack { (at, moved) = (e, false) } else { (at, moved) = (time, true) }
        next = at + n
        return (at, moved)
    }
}
