import Foundation

/// Which pixels of a picture an object covers.
public struct Silhouette: Sendable, Equatable {
    public let width, height: Int
    /// Row by row from the top left.
    public let covered: [Bool]

    public init(width: Int, height: Int, covered: [Bool]) {
        precondition(width > 0 && height > 0 && covered.count == width * height)
        self.width = width
        self.height = height
        self.covered = covered
    }

    public var count: Int { covered.reduce(0) { $0 + ($1 ? 1 : 0) } }

    /// The object in a reference picture. Where the picture has clear pixels
    /// its alpha decides; otherwise a pixel belongs to the object when its
    /// colour is more than `tolerance` (0...1, per channel) from `background`,
    /// by default the colour of the top left pixel. Colours are compared as stored.
    public init(picture: Texture2D, background: V3? = nil, tolerance: Float = 0.12) {
        let level = picture.levels[0], pixels = level.pixels
        let clear = pixels.contains { $0.w < 0.5 }
        let back = background ?? pixels[0].xyz
        self.init(width: level.width, height: level.height, covered: pixels.map { p in
            if clear { return p.w >= 0.5 }
            let d = p.xyz - back
            return max(abs(d.x), abs(d.y), abs(d.z)) > tolerance
        })
    }

    /// Lowest and highest covered column and row, or nil when nothing is covered.
    public var box: (x: ClosedRange<Int>, y: ClosedRange<Int>)? {
        var x0 = Int.max, x1 = -1, y0 = Int.max, y1 = -1
        for y in 0..<height {
            for x in 0..<width where covered[y * width + x] {
                (x0, x1, y0, y1) = (min(x0, x), max(x1, x), min(y0, y), max(y1, y))
            }
        }
        return x1 < 0 ? nil : (x0...x1, y0...y1)
    }

    /// This silhouette drawn `width` by `height` so that its box takes the
    /// place of `other`'s: the same height and the same centre, without
    /// stretching. With `fit` false it is only resized to the picture.
    public func placed(over other: Silhouette, fit: Bool) -> Silhouette {
        let w = other.width, h = other.height
        var scale = V2(Float(width) / Float(w), Float(height) / Float(h)), shift = V2.zero
        if fit, let mine = box, let theirs = other.box {
            let s = Float(mine.y.count) / Float(theirs.y.count)
            scale = V2(s, s)
            let centre = V2(Float(mine.x.lowerBound + mine.x.upperBound + 1), Float(mine.y.lowerBound + mine.y.upperBound + 1)) * 0.5
            let target = V2(Float(theirs.x.lowerBound + theirs.x.upperBound + 1), Float(theirs.y.lowerBound + theirs.y.upperBound + 1)) * 0.5
            shift = centre - target * s
        }
        var out = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let sx = Int(((Float(x) + 0.5) * scale.x + shift.x).rounded(.down)), sy = Int(((Float(y) + 0.5) * scale.y + shift.y).rounded(.down))
                if sx >= 0, sy >= 0, sx < width, sy < height { out[y * w + x] = covered[sy * width + sx] }
            }
        }
        return Silhouette(width: w, height: h, covered: out)
    }
}

/// One place where a sculpt's outline and a reference outline part.
public struct SilhouetteGap: Sendable, Equatable {
    /// True where the reference reaches past the sculpt, so the surface has to
    /// come out; false where the sculpt reaches past the reference.
    public let outward: Bool
    /// Pixels of the gap.
    public let area: Int
    /// Where the surface is now and where its outline should be, as places in
    /// the picture, [0, 0] top left to [1, 1] bottom right.
    public let from, to: V2
    /// How far apart they are, as a fraction of the picture's height and in metres at the surface.
    public let fraction, distance: Float
    /// The surface point under `from`, when the view's ray meets one, and the move in object space that closes the gap.
    public let point: V3?
    public let move: V3
}

public struct SilhouetteComparison: Sendable {
    public let sculpt, reference: Silhouette
    /// Pixels both cover over pixels either covers, 0...1.
    public let overlap: Float
    /// Pixels only the reference covers, and only the sculpt.
    public let missing, extra: Int
    /// Largest first.
    public let gaps: [SilhouetteGap]
}

extension Sculpt {
    /// The smallest `size` at which views from each of `angles` about `target`,
    /// `width` by `height` pixels, show the whole surface inside the middle
    /// `fill` (0...1) of the picture. One size for all of them keeps the
    /// pictures of a sheet at one scale.
    public func viewSize(from angles: [(yaw: Float, pitch: Float)], target: V3, width: Int, height: Int, fill: Float = 0.9) -> Float {
        var size: Float = 0
        for (yaw, pitch) in angles {
            let unit = InspectionView(yaw: yaw, pitch: pitch, target: target, size: 1, width: width, height: height)
            let camera = unit.camera, reach = length(V3(camera.position))
            let tall = tanf(camera.fovY * 0.5) * fill, wide = tall * unit.aspect
            for v in 0..<vertexSlotCount where isVertexAlive(v) {
                // A point this far to the side is inside the picture once the eye stands far enough back.
                let offset = position(v) - target, depth = dot(offset, camera.forward)
                let across = abs(dot(offset, camera.right)) / wide, along = abs(dot(offset, camera.up)) / tall
                size = max(size, (max(across, along) - depth) / reach)
            }
        }
        return size
    }

    /// The pixels of a view through which the surface is seen.
    public func silhouette(_ view: InspectionView) -> Silhouette {
        let w = view.width, h = view.height
        let covered = [Bool](unsafeUninitializedCapacity: w * h) { buffer, done in
            nonisolated(unsafe) let out = buffer.baseAddress!
            sculptParallel(h, grain: 4) { y in
                for x in 0..<w {
                    let ray = view.ray(through: V2((Float(x) + 0.5) / Float(w), (Float(y) + 0.5) / Float(h)))
                    (out + y * w + x).initialize(to: raycast(from: ray.origin, direction: ray.direction) != nil)
                }
            }
            done = w * h
        }
        return Silhouette(width: w, height: h, covered: covered)
    }

    /// Compare the sculpt's outline in `view` with a reference outline of the
    /// same picture size, and list the `most` largest places where they part.
    public func compare(to reference: Silhouette, in view: InspectionView, most: Int = 6) throws -> SilhouetteComparison {
        try view.validate()
        guard reference.width == view.width, reference.height == view.height else {
            throw ModelingError("The reference outline is \(reference.width) x \(reference.height) pixels; the view is \(view.width) x \(view.height)")
        }
        let mine = silhouette(view)
        guard mine.count > 0 else { throw ModelingError("The sculpt is not in this view") }
        guard reference.count > 0 else { throw ModelingError("The reference picture shows no object: check its background colour or alpha") }
        let w = view.width, h = view.height
        var both = 0, either = 0, missing = 0, extra = 0
        for i in 0..<(w * h) {
            let a = mine.covered[i], b = reference.covered[i]
            if a && b { both += 1 }
            if a || b { either += 1 }
            if b && !a { missing += 1 }
            if a && !b { extra += 1 }
        }
        // Each gap is measured from the outline it has to reach: missing parts from the sculpt, extra parts from the reference.
        let fromSculpt = SilhouetteDistance(mine), fromReference = SilhouetteDistance(reference)
        var gaps: [SilhouetteGap] = []
        let camera = view.camera, perPixel = 2 * tanf(camera.fovY * 0.5) / Float(h)
        func place(_ pixel: Int) -> V2 { V2((Float(pixel % w) + 0.5) / Float(w), (Float(pixel / w) + 0.5) / Float(h)) }
        for outward in [true, false] {
            let field = outward ? fromSculpt : fromReference
            let inside: (Int) -> Bool = outward ? { reference.covered[$0] && !mine.covered[$0] } : { mine.covered[$0] && !reference.covered[$0] }
            for region in SilhouetteDistance.regions(w, h, inside) {
                var deepest = region[0]
                for pixel in region where field.distance[pixel] > field.distance[deepest] { deepest = pixel }
                let near = Int(field.nearest[deepest])
                guard near >= 0 else { continue }
                // The surface is at the sculpt's side of the gap: its outline for a missing part, its far point for an extra one.
                let start = outward ? near : deepest, end = outward ? deepest : near
                let ray = view.ray(through: place(start))
                let hit = raycast(from: ray.origin, direction: ray.direction)
                let depth = hit.map { dot($0.position - ray.origin, camera.forward) } ?? length(view.target - view.eye)
                let step = V2(Float(end % w - start % w), Float(end / w - start / w)), pixels = (step.x * step.x + step.y * step.y).squareRoot()
                let metres = pixels * perPixel * depth
                let direction = pixels > 0 ? camera.right * (step.x / pixels) - camera.up * (step.y / pixels) : V3.zero
                gaps.append(SilhouetteGap(outward: outward, area: region.count, from: place(start), to: place(end),
                                          fraction: pixels / Float(h), distance: metres, point: hit?.position, move: direction * metres))
            }
        }
        gaps.sort { ($0.fraction, $0.area, $1.from.y, $1.from.x) > ($1.fraction, $1.area, $0.from.y, $0.from.x) }
        return SilhouetteComparison(sculpt: mine, reference: reference, overlap: Float(both) / Float(max(1, either)), missing: missing,
                                    extra: extra, gaps: Array(gaps.prefix(max(0, most))))
    }
}

/// For every pixel, how far the nearest covered pixel is, and which one.
struct SilhouetteDistance {
    let distance: [Float]
    let nearest: [Int32]

    init(_ shape: Silhouette) {
        let w = shape.width, h = shape.height
        var nearest = [Int32](repeating: -1, count: w * h), distance = [Float](repeating: .infinity, count: w * h)
        for i in 0..<(w * h) where shape.covered[i] { (nearest[i], distance[i]) = (Int32(i), 0) }
        func take(_ i: Int, _ x: Int, _ y: Int, from j: Int) {
            let seed = nearest[j]
            guard seed >= 0 else { return }
            let dx = Float(x - Int(seed) % w), dy = Float(y - Int(seed) / w), d = (dx * dx + dy * dy).squareRoot()
            if d < distance[i] { (distance[i], nearest[i]) = (d, seed) }
        }
        // Two sweeps carry the nearest seed to every pixel: down and right, then up and left.
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                if x > 0 { take(i, x, y, from: i - 1) }
                if y > 0 {
                    take(i, x, y, from: i - w)
                    if x > 0 { take(i, x, y, from: i - w - 1) }
                    if x < w - 1 { take(i, x, y, from: i - w + 1) }
                }
            }
            for x in stride(from: w - 2, through: 0, by: -1) { take(y * w + x, x, y, from: y * w + x + 1) }
        }
        for y in stride(from: h - 1, through: 0, by: -1) {
            for x in stride(from: w - 1, through: 0, by: -1) {
                let i = y * w + x
                if x < w - 1 { take(i, x, y, from: i + 1) }
                if y < h - 1 {
                    take(i, x, y, from: i + w)
                    if x > 0 { take(i, x, y, from: i + w - 1) }
                    if x < w - 1 { take(i, x, y, from: i + w + 1) }
                }
            }
            for x in 1..<max(1, w) { take(y * w + x, x, y, from: y * w + x - 1) }
        }
        (self.distance, self.nearest) = (distance, nearest)
    }

    /// Pixels `inside` accepts, in groups joined by their sides, in order of each group's first pixel.
    static func regions(_ w: Int, _ h: Int, _ inside: (Int) -> Bool) -> [[Int]] {
        var seen = [Bool](repeating: false, count: w * h), result: [[Int]] = []
        for seed in 0..<(w * h) where !seen[seed] && inside(seed) {
            var region = [seed], head = 0
            seen[seed] = true
            while head < region.count {
                let i = region[head], x = i % w
                head += 1
                for j in [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1, i - w, i + w] where j >= 0 && j < w * h && !seen[j] && inside(j) {
                    seen[j] = true
                    region.append(j)
                }
            }
            result.append(region)
        }
        return result
    }
}

/// Marks drawn on finished pictures: named points, and two outlines laid over one another.
public enum SculptPictures {
    /// A cross and a name at each `pins` place of each cell, places being
    /// [0, 0] top left to [1, 1] bottom right of the cell. `exposure` is the
    /// one the image will be shown with.
    public static func pinned(_ image: HDRFrame, cells: [PreviewSheet.Cell], pins: [[(name: String, place: V2)]], exposure: Float) -> HDRFrame {
        precondition(pins.count == cells.count)
        var pixels = image.pixels
        let gain = exp2f(exposure)
        for (cell, list) in zip(cells, pins) {
            let size = max(7, Float(min(cell.width, cell.height)) / 42), arm = size * 0.7
            for pin in list {
                let c = V2(Float(cell.x) + pin.place.x * Float(cell.width), Float(cell.y) + pin.place.y * Float(cell.height))
                var strokes = [(c - V2(arm, 0), c + V2(arm, 0)), (c - V2(0, arm), c + V2(0, arm))]
                strokes += StrokeText.strokes(pin.name, at: c + V2(arm + 2, -size * 0.5), size: size)
                let pen = max(0.6, size / 14), reach = pen + 3
                let x0 = Int(c.x - arm - reach), x1 = Int(c.x + arm + 2 + size * Float(pin.name.count) + reach)
                let y0 = Int(c.y - arm - reach), y1 = Int(c.y + arm + reach)
                for y in max(cell.y, y0)...max(cell.y, min(cell.y + cell.height - 1, y1)) {
                    for x in max(cell.x, x0)...max(cell.x, min(cell.x + cell.width - 1, x1)) {
                        let p = V2(Float(x) + 0.5, Float(y) + 0.5)
                        let halo = StrokeText.coverage(at: p, of: strokes, halfWidth: pen + 1.4)
                        guard halo > 0 else { continue }
                        let ink = StrokeText.coverage(at: p, of: strokes, halfWidth: pen), at = y * image.width + x
                        let shown = ModelingTone.display(pixels[at] * gain)
                        pixels[at] = ModelingTone.light(mix(mix(shown, V3(repeating: 0.03), 0.8 * halo), V3(1, 0.9, 0.25), ink)) / gain
                    }
                }
            }
        }
        return HDRFrame(width: image.width, height: image.height, pixels: pixels)
    }

    /// A picture of a comparison: the sculpt grey, what only the reference
    /// covers green, what only the sculpt covers red, the reference outline in
    /// a bright green line, and each gap numbered from 1 where the surface is.
    public static func picture(of comparison: SilhouetteComparison) -> HDRFrame {
        let a = comparison.sculpt, b = comparison.reference, w = a.width, h = a.height
        func edge(_ s: Silhouette, _ x: Int, _ y: Int) -> Bool {
            guard s.covered[y * w + x] else { return false }
            return x == 0 || y == 0 || x == w - 1 || y == h - 1 || !s.covered[y * w + x - 1] || !s.covered[y * w + x + 1]
                || !s.covered[(y - 1) * w + x] || !s.covered[(y + 1) * w + x]
        }
        var shown = [V3](repeating: V3(repeating: 0.02), count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x, mine = a.covered[i], theirs = b.covered[i]
                if mine && theirs { shown[i] = V3(repeating: 0.3) }
                else if theirs { shown[i] = V3(0.05, 0.3, 0.09) }
                else if mine { shown[i] = V3(0.42, 0.07, 0.05) }
                if edge(a, x, y) { shown[i] = V3(0.9, 0.9, 0.9) }
                if edge(b, x, y) { shown[i] = V3(0.2, 0.95, 0.3) }
            }
        }
        let size = max(8, Float(min(w, h)) / 36)
        for (k, gap) in comparison.gaps.enumerated() {
            let c = V2(gap.from.x * Float(w), gap.from.y * Float(h)), end = V2(gap.to.x * Float(w), gap.to.y * Float(h))
            var strokes = [(c, end)]
            strokes += StrokeText.strokes(String(k + 1), at: c + V2(3, -size - 2), size: size)
            let pen = max(0.7, size / 12)
            let low = V2(min(c.x, end.x), min(c.y, end.y)) - V2(repeating: size + 6)
            let high = V2(max(c.x, end.x), max(c.y, end.y)) + V2(repeating: size + 6)
            for y in max(0, Int(low.y))...max(0, min(h - 1, Int(high.y))) {
                for x in max(0, Int(low.x))...max(0, min(w - 1, Int(high.x))) {
                    let p = V2(Float(x) + 0.5, Float(y) + 0.5)
                    let halo = StrokeText.coverage(at: p, of: strokes, halfWidth: pen + 1.4)
                    guard halo > 0 else { continue }
                    let ink = StrokeText.coverage(at: p, of: strokes, halfWidth: pen)
                    shown[y * w + x] = mix(mix(shown[y * w + x], V3(repeating: 0.01), 0.8 * halo), V3(1, 0.85, 0.2), ink)
                }
            }
        }
        return HDRFrame(width: w, height: h, pixels: shown.map(ModelingTone.light))
    }
}
