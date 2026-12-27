import Foundation

extension CompositeTrack {
    /// Stream one CPU frame at a time. A seed replaces the reference patches,
    /// measured frames never do, so an occluder cannot train the next search.
    public func analyzed(through end: Int, read: (Int) throws -> HDRFrame) throws -> Self {
        try validate()
        let seeds = samples.filter { $0.state == .seed }
        let start = seeds[0].frame
        guard end >= seeds.last!.frame, end <= Int(Int32.max), end - start < 21600 else {
            throw CompositeError("track: analysis must include all seed frames and span at most 21600 frames")
        }
        var result = self
        result.samples = []
        var dimensions = V2.zero, held = [V2](), templates = [TrackPatch]()
        var nextSeed = 0
        for index in start...end {
            try Task.checkCancellation()
            let image = try read(index)
            let size = V2(Float(image.width), Float(image.height))
            if index == start { dimensions = size }
            guard size == dimensions else { throw CompositeError("track: image size changed at frame \(index)") }
            if nextSeed < seeds.count, seeds[nextSeed].frame == index {
                let seed = seeds[nextSeed]
                held = seed.points
                templates = try held.map { point in
                    guard let template = TrackPatch(image, at: point * size, radius: patchRadius) else {
                        throw CompositeError("track frame \(index): choose a textured point away from the edge or reduce patch radius")
                    }
                    return template
                }
                result.samples.append(seed)
                nextSeed += 1
                continue
            }
            var points = [V2](), confidence: Float = 1
            for (patch, point) in zip(templates, held) {
                let match = try patch.search(image, around: point * size, distance: searchRadius)
                confidence = min(confidence, match.score)
                points.append(match.position / size)
            }
            if !Self.valid(points) { confidence = 0 }
            let lost = confidence < minimumConfidence
            if !lost { held = points }
            result.samples.append(.init(frame: index, points: held, state: lost ? .lost : .tracked,
                                      confidence: confidence))
        }
        return result
    }
}

/// Zero-mean normalized correlation removes constant exposure bias and gain.
/// Scan in row-major order. A second, equally strong peak is an ambiguous match.
private struct TrackPatch {
    let radius: Int
    let values: [Float]
    let offset: V2

    init?(_ image: HDRFrame, at point: V2, radius: Int) {
        let x = Int(point.x), y = Int(point.y)
        guard x >= radius, x + radius < image.width, y >= radius, y + radius < image.height else { return nil }
        self.radius = radius
        offset = point - V2(Float(x), Float(y))
        var data = [Float]()
        for row in (y - radius)...(y + radius) {
            for col in (x - radius)...(x + radius) {
                data.append(CompositeOps.luminance(image.pixels[row * image.width + col]))
            }
        }
        let mean = data.reduce(0, +) / Float(data.count)
        let centered = data.map { $0 - mean }
        let energy = centered.reduce(Float(0)) { $0 + $1 * $1 }
        guard energy.isFinite && energy > 1e-8 else { return nil }
        let norm = sqrtf(energy)
        values = centered.map { $0 / norm }
    }

    private func correlation(_ image: HDRFrame, _ x: Int, _ y: Int) -> Float {
        var sum: Float = 0, squares: Float = 0, product: Float = 0, i = 0
        for row in (y - radius)...(y + radius) {
            var index = row * image.width + x - radius
            for _ in 0...(2 * radius) {
                let value = CompositeOps.luminance(image.pixels[index])
                sum += value
                squares += value * value
                product += values[i] * value
                index += 1
                i += 1
            }
        }
        let energy = squares - sum * sum / Float(values.count)
        guard energy > 1e-8 else { return 0 }
        return CompositeOps.clamp01(product / sqrtf(energy))
    }

    func search(_ image: HDRFrame, around point: V2, distance: Int) throws -> (position: V2, score: Float) {
        let cx = Int((point.x - offset.x).rounded()), cy = Int((point.y - offset.y).rounded())
        let left = max(radius, cx - distance), right = min(image.width - 1 - radius, cx + distance)
        let top = max(radius, cy - distance), bottom = min(image.height - 1 - radius, cy + distance)
        let stride = right - left + 1
        var scores = [Float](), best: Float = 0, x = cx, y = cy
        scores.reserveCapacity(stride * (bottom - top + 1))
        for v in top...bottom {
            try Task.checkCancellation()
            for u in left...right {
                let score = correlation(image, u, v)
                scores.append(score)
                if score > best { best = score; x = u; y = v }
            }
        }
        guard best > 0 else { return (point, 0) }
        var second: Float = 0
        for v in top...bottom {
            for u in left...right where abs(u - x) > 2 || abs(v - y) > 2 {
                second = max(second, scores[(v - top) * stride + u - left])
            }
        }
        // Fit the peak along each axis. Preserve exact integer translations.
        let center = (y - top) * stride + x - left
        func refine(_ step: Int) -> Float {
            guard best < 0.99999 else { return 0 }
            let a = scores[center - step], b = scores[center + step]
            let d = 2 * best - a - b
            return d > 1e-5 ? (b - a) * 0.5 / d : 0
        }
        let u = Float(x) + (x > left && x < right ? refine(1) : 0)
        let v = Float(y) + (y > top && y < bottom ? refine(stride) : 0)
        return (V2(u, v) + offset, min(best, max(0, (best - second) * 5)))
    }
}
