import Foundation

extension TrackRotation {
    /// Yaw, pitch and roll for this rotation that sit closest to `previous`:
    /// the other solution once the pitch has passed straight up or down, and
    /// each angle moved by whole turns, so keys sampled tick by tick run on
    /// without jumping by a turn. The rotation is the same either way.
    func angles(continuing previous: [Double]?) -> [Double] {
        let base = angles
        guard let previous, previous.count == 3 else { return base }
        var options = [base]
        let flipped = [base[0] + .pi, .pi - base[1], base[2] + .pi]
        if TrackRotation(yaw: flipped[0], pitch: flipped[1], roll: flipped[2]).angle(to: self) < 1e-3 { options.append(flipped) }
        func near(_ v: [Double]) -> [Double] { zip(v, previous).map { a, p in a + 2 * .pi * ((p - a) / (2 * .pi)).rounded() } }
        func cost(_ v: [Double]) -> Double { zip(v, previous).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } }
        return options.map(near).min { cost($0) < cost($1) }!
    }
}
