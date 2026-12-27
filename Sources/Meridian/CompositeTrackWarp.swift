import Foundation

extension CompositeTrack {
    /// Inverse sampling puts a reference-space element on the moving plate.
    /// Swapping the two spaces stabilizes the plate without a second resample.
    func warp(_ image: HDRFrame, at frame: Int) -> HDRFrame {
        let reference = samples[0].points, current = sample(at: frame)!.points
        if reference == current && mode != .cornerPin { return image }
        let size = V2(Float(image.width), Float(image.height))
        let half = V2(repeating: 0.5)
        let source = mode == .stabilize ? current : reference
        let destination = mode == .stabilize ? reference : current
        let translation = (source[0] - destination[0]) * size
        let from = source.count == 4 ? QuadMap(source) : nil
        let to = destination.count == 4 ? QuadMap(destination) : nil
        var pixels = [V3](repeating: .zero, count: image.pixels.count)
        for y in 0..<image.height {
            for x in 0..<image.width {
                let p = V2(Float(x), Float(y))
                let uv: V2
                if let from, let to {
                    let unit = to.inverse((p + half) / size)
                    if mode == .cornerPin {
                        guard (0...1).contains(unit.x), (0...1).contains(unit.y) else { continue }
                        uv = unit * size - half
                    } else {
                        uv = from.project(unit) * size - half
                    }
                } else {
                    uv = p + translation
                }
                pixels[y * image.width + x] = image.trackPixel(uv)
            }
        }
        return HDRFrame(width: image.width, height: image.height, pixels: pixels)
    }
}

/// Projective map from the unit square to ordered screen-space corners.
/// Solving the two linear equations in inverse() avoids a platform SIMD dependency.
private struct QuadMap {
    let a, b, c, perspective: V2

    init(_ corners: [V2]) {
        let d1 = corners[1] - corners[2], d2 = corners[3] - corners[2]
        let d3 = corners[0] - corners[1] + corners[2] - corners[3]
        let g = Self.solve(d1, d2, d3)
        perspective = g
        c = corners[0]
        a = corners[1] * (1 + g.x) - corners[0]
        b = corners[3] * (1 + g.y) - corners[0]
    }

    static func solve(_ a: V2, _ b: V2, _ y: V2) -> V2 {
        let det = a.x * b.y - a.y * b.x
        return V2(y.x * b.y - y.y * b.x, a.x * y.y - a.y * y.x) / det
    }

    func project(_ p: V2) -> V2 {
        (a * p.x + b * p.y + c) / (1 + perspective.x * p.x + perspective.y * p.y)
    }

    func inverse(_ p: V2) -> V2 {
        Self.solve(a - p * perspective.x, b - p * perspective.y, p - c)
    }
}

private extension HDRFrame {
    func trackPixel(_ uv: V2) -> V3 {
        // Also excludes projective poles before converting to integer indices.
        guard uv.x > -1, uv.y > -1, uv.x < Float(width), uv.y < Float(height) else { return .zero }
        let x = Int(floorf(uv.x)), y = Int(floorf(uv.y))
        let fx = uv.x - Float(x), fy = uv.y - Float(y)
        func read(_ x: Int, _ y: Int) -> V3 {
            guard x >= 0, y >= 0, x < width, y < height else { return .zero }
            return pixels[y * width + x]
        }
        let top = read(x, y) * (1 - fx) + read(x + 1, y) * fx
        let bottom = read(x, y + 1) * (1 - fx) + read(x + 1, y + 1) * fx
        return top * (1 - fy) + bottom * fy
    }
}
