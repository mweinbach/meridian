import Foundation

extension Array where Element: TimelineKey {
    /// `segment(at:)` at a fractional tick. A cut still holds until the next
    /// key's exact tick; whole ticks give exactly what the integer form gives.
    func segment(at time: Double, loop: Int? = nil, defaultInterpolation: Interpolation = .linear) -> (Element, Element, Float) {
        let tick = Int(time.rounded(.down))
        guard time != Double(tick) else { return segment(at: tick, loop: loop, defaultInterpolation: defaultInterpolation) }
        var lo = 0, hi = count
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if self[mid].tick <= tick { lo = mid } else { hi = mid }
        }
        let a = self[lo]
        let interpolation = a.interpolation ?? defaultInterpolation
        if interpolation == .cut || (hi == count && loop == nil) { return (a, a, 0) }
        let b = hi == count ? self[0] : self[hi]
        let end = hi == count ? loop! : b.tick
        let t = Float((time - Double(a.tick)) / Double(end - a.tick))
        return (a, b, interpolation == .smooth ? t * t * (3 - 2 * t) : t)
    }
}
