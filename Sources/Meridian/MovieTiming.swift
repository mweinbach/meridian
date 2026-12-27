/// One range in the original picture and audio clocks. Output starts at zero
/// but two adjacent exports must take disjoint, contiguous slices of the mix.
struct MovieTiming: Sendable {
    let rate: PictureRate
    let samples: Range<Int>
    let duration: Int64
    // Common exact timebase for every supported picture rate, 60 Hz and 48 kHz.
    static let scale = 240_000

    init(_ schedule: MovieShutter, frames: Range<Int>) {
        let clock = schedule.rate
        rate = clock
        let start = clock.sample(frames.lowerBound)
        if frames.upperBound == schedule.frames && schedule.alignedCount == nil {
            // A tick-limited gameplay capture can end partway through a frame.
            samples = start..<(schedule.ticks * 800)
            duration = Int64(schedule.ticks * (Self.scale / 60))
                - clock.timestamp(frames.lowerBound) * Int64(Self.scale / clock.numerator)
        } else {
            samples = start..<clock.sample(frames.upperBound)
            duration = clock.timestamp(frames.count) * Int64(Self.scale / clock.numerator)
        }
    }
}

#if os(macOS)
import CoreMedia

extension MovieTiming {
    func presentation(_ outputIndex: Int) -> CMTime {
        CMTime(value: rate.timestamp(outputIndex), timescale: Int32(rate.numerator))
    }
    var end: CMTime { CMTime(value: duration, timescale: Int32(Self.scale)) }
    var audioEnd: CMTime { CMTime(value: Int64(samples.count), timescale: 48_000) }
}
#endif
