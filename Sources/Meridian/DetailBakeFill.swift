import Foundation

/// Filling a baked image where no ray wrote: every missed texel inside a
/// chart, and the texels up to `margin` beyond the chart edges. Each takes
/// the value of the nearest texel that was baked, found by jump flooding,
/// so the space between two charts is split down the middle and neither
/// bleeds into the other. Values are copied, never averaged.
enum DetailBakeFill {
    static func fill(planes: [TexturePlane], state: UnsafeMutableBufferPointer<UInt8>, width: Int, height: Int, margin: Int) {
        nonisolated(unsafe) let state = state
        let count = width * height
        var baked = false, missed = false
        for i in 0..<count {
            if state[i] == 1 { baked = true } else if state[i] == 2 { missed = true }
        }
        guard baked, missed || margin > 0 else { return }
        let first = UnsafeMutableBufferPointer<Int32>.allocate(capacity: count)
        let second = UnsafeMutableBufferPointer<Int32>.allocate(capacity: count)
        defer {
            first.deallocate()
            second.deallocate()
        }
        for i in 0..<count { first[i] = state[i] == 1 ? Int32(i) : -1 }
        // Missed texels can lie anywhere in a chart, so they need the full reach.
        let reach = missed ? max(width, height) : margin
        var step = 1
        while step * 2 <= reach { step *= 2 }
        var steps: [Int] = []
        while step >= 1 {
            steps.append(step)
            step /= 2
        }
        steps.append(1)
        nonisolated(unsafe) var source = first, target = second
        for step in steps {
            nonisolated(unsafe) let from = source, to = target
            DetailBakeWork.each(height) { y in
                for x in 0..<width {
                    let i = y * width + x
                    var best = from[i], distance = Self.distance(best, x, y, width)
                    for dy in -1...1 {
                        let v = y + dy * step
                        guard v >= 0, v < height else { continue }
                        for dx in -1...1 where dx != 0 || dy != 0 {
                            let u = x + dx * step
                            guard u >= 0, u < width else { continue }
                            let candidate = from[v * width + u]
                            guard candidate >= 0 else { continue }
                            let d = Self.distance(candidate, x, y, width)
                            if d < distance || (d == distance && candidate < best) { (best, distance) = (candidate, d) }
                        }
                    }
                    to[i] = best
                }
            }
            swap(&source, &target)
        }
        nonisolated(unsafe) let nearest = source
        let limit = margin * margin
        DetailBakeWork.each(height) { y in
            for x in 0..<width {
                let i = y * width + x, s = nearest[i]
                guard s >= 0, state[i] == 2 || (state[i] == 0 && Self.distance(s, x, y, width) <= limit) else { continue }
                for plane in planes {
                    for c in plane.channels.indices { plane.channels[c][i] = plane.channels[c][Int(s)] }
                }
                state[i] = 3
            }
        }
    }

    @inline(__always) private static func distance(_ seed: Int32, _ x: Int, _ y: Int, _ width: Int) -> Int {
        guard seed >= 0 else { return .max }
        let dx = Int(seed) % width - x, dy = Int(seed) / width - y
        return dx * dx + dy * dy
    }

    /// Neutral values where nothing was baked or filled: a flat normal, zero
    /// height, no occlusion, flat curvature, and black elsewhere.
    static func background(_ planes: [DetailBakeMap: TexturePlane], state: UnsafeMutableBufferPointer<UInt8>, width: Int, height: Int) {
        nonisolated(unsafe) let state = state
        for (map, plane) in planes {
            let value: V3
            switch map {
            case .normal, .bentNormal: value = V3(0.5, 0.5, 1)
            case .height, .curvature: value = V3(repeating: 0.5)
            case .occlusion, .cavity, .roughness: value = V3(repeating: 1)
            default: value = .zero
            }
            DetailBakeWork.each(height) { y in
                for x in 0..<width where state[y * width + x] == 0 || state[y * width + x] == 2 {
                    for c in plane.channels.indices { plane.channels[c][y * width + x] = value[c] }
                }
            }
        }
    }
}
