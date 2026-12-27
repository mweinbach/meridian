/// Scene times stay on the 60 Hz clock. Encode each absolute frame boundary
/// once, never by adding rounded frame lengths. At 24 fps the ticks are
/// 0, 3, 5, 8, 10, ... and at 25 fps they are 0, 2, 5, 7, 10, 12, ...
package struct EditFrameGrid: Equatable, Sendable {
    package let rate: PictureRate
    /// Legacy whole-rate callers. New timing math uses both rate components.
    package var fps: Int { rate.numerator }

    package init(_ fps: Int) { rate = PictureRate(fps) }
    package init(_ rate: PictureRate) { self.rate = rate }

    package func tick(_ frame: Int) -> Int {
        PictureRate.nearest(frame * 60 * rate.denominator, rate.numerator)
    }

    package func frame(_ tick: Int) -> Int {
        PictureRate.nearest(tick * rate.numerator, 60 * rate.denominator)
    }

    /// Legacy scenes may contain arbitrary tick positions. Keep off-grid
    /// values distinct so conform can report them instead of moving a cut.
    package func boundary(_ ticks: Int) -> Int? {
        let index = frame(ticks)
        return tick(index) == ticks ? index : nil
    }

    package func display(_ ticks: Int) -> Int {
        boundary(ticks) ?? ticks * rate.numerator / (60 * rate.denominator)
    }

    /// A snapped audio cue belongs to the exact picture edge. An off-grid
    /// cue remains at its authored simulation time.
    func sample(at tick: Int) -> Int {
        boundary(tick).map(rate.sample) ?? tick * EditAudioMixer.framesPerTick
    }

    package func shifted(_ ticks: Int, by frames: Int) -> Int {
        tick(frame(ticks) + frames)
    }

    /// A frame duration starts at a particular boundary. For example 3..<5
    /// and 0..<3 both cover one frame of 24 fps material.
    package func length(_ ticks: Range<Int>) -> Int? {
        guard let start = boundary(ticks.lowerBound), let end = boundary(ticks.upperBound) else { return nil }
        return end - start
    }

    package func offset(_ start: Int, by duration: Int) -> Int {
        guard let edge = boundary(start), let frames = boundary(duration) else { return start + duration }
        return tick(edge + frames)
    }

    /// The tick fields for trims, transitions and handles store durations
    /// measured from zero. Their actual width depends on the starting frame.
    package func duration(from start: Int, to end: Int) -> Int {
        guard let a = boundary(start), let b = boundary(end) else { return end - start }
        return tick(b - a)
    }

    package func padded(_ shot: Shot, handles: Int, duration: Int) -> Range<Int> {
        max(0, offset(shot.start, by: -handles))..<min(duration, offset(shot.end, by: handles))
    }
}
