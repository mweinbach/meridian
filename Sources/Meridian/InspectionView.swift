import Foundation

/// The camera of an asset preview, kept as data so a picture can be pointed
/// at. The object is scaled to a unit stage with `target` at the middle of
/// the image. `ray` turns a place in the picture back into a ray in the
/// object's own space, which is how an agent that has looked at a preview
/// aims a brush at what it saw.
public struct InspectionView: Codable, Sendable, Equatable {
    public var yaw, pitch: Float
    /// Object-space point at the center of the image.
    public var target: V3
    /// Object extent in meters that fills the stage at zoom 1.
    public var size: Float
    /// Narrows the lens and never moves the eye, so a close look stays outside the object. 0.25...50.
    public var zoom: Float
    /// Vertical span in object space, before zoom. Omit for a perspective preview.
    public var orthographicHeight: Float?
    /// Output pixels.
    public var width, height: Int

    public init(yaw: Float = 0.26, pitch: Float = -0.065, target: V3, size: Float, zoom: Float = 1,
                width: Int = 640, height: Int = 640, orthographicHeight: Float? = nil) {
        self.orthographicHeight = orthographicHeight
        self.yaw = yaw
        self.pitch = pitch
        self.target = target
        self.size = size
        self.zoom = zoom
        self.width = width
        self.height = height
    }

    /// Frame a box: its center in the middle, sized to at least its longest side
    /// and far enough back that all eight corners stay inside the frame at zoom 1
    /// with a 5% margin on each side.
    public init(framing low: V3, _ high: V3, yaw: Float = 0.26, pitch: Float = -0.065, zoom: Float = 1,
                width: Int = 640, height: Int = 640) {
        let target = (low + high) * 0.5, span = high - low
        var size = span.max()
        if size.isFinite, size > 0, width > 0, height > 0 {
            let aspect = Float(width) / Float(height)
            let distance = Float(2.24 * max(1, Double(height) / Double(width)))
            let camera = Camera(yaw: yaw, pitch: pitch, fovY: 0.56)
            let keep: Float = 0.90
            let tanY = tanf(0.56 * 0.5) * keep, tanX = tanY * aspect
            let half = span * 0.5
            for sx: Float in [-1, 1] {
                for sy: Float in [-1, 1] {
                    for sz: Float in [-1, 1] {
                        let p = half * V3(sx, sy, sz)
                        let px = abs(dot(p, camera.right)), py = abs(dot(p, camera.up)), pz = dot(p, camera.forward)
                        let needed = (max(px / tanX, py / tanY) - pz) / distance
                        if needed.isFinite { size = max(size, needed) }
                    }
                }
            }
        }
        self.init(yaw: yaw, pitch: pitch, target: target, size: size, zoom: zoom, width: width, height: height)
    }

    public func validate() throws {
        guard size.isFinite, size > 0, PolyBuilder.valid(target) else { throw ModelingError("The view has no visible extent") }
        guard (0.25...50).contains(zoom) else { throw ModelingError("View zoom must be 0.25...50") }
        guard (1...8192).contains(width), (1...8192).contains(height) else { throw ModelingError("View pixels must be 1...8192") }
        guard camera.isValid else { throw ModelingError("Invalid inspection camera") }
    }

    public var aspect: Float { Float(width) / Float(height) }

    /// The camera on the unit stage, where the object is scaled by `1 / size` about `target`.
    public var camera: Camera {
        let fov: Float = 0.56, distance = 2.24 * max(1, Double(height) / Double(width))
        var camera = Camera(yaw: yaw, pitch: pitch, fovY: zoom == 1 ? fov : 2 * atanf(tanf(fov * 0.5) / zoom),
                            near: 0.01, far: Float(max(100, distance * 4)))
        camera.orthographicHeight = orthographicHeight.map { $0 / size / zoom }
        camera.position = -D3(camera.forward) * distance
        return camera
    }

    /// The eye in object space.
    public var eye: V3 { target + V3(camera.position) * size }

    /// Normalized place [u, v] in 0...1 of a pixel [x, y] in this picture's width × height.
    public func place(ofPixel pixel: V2) -> V2 {
        V2(pixel.x / Float(width), pixel.y / Float(height))
    }

    /// The object-space ray through a place in the picture: [0, 0] is the top left corner, [1, 1] the bottom right.
    public func ray(through uv: V2) -> (origin: V3, direction: V3) {
        let ray = camera.viewRay(through: uv, aspect: aspect)
        return (eye + ray.origin * size, ray.direction)
    }

    /// Where an object-space point appears, and its depth from the eye in meters. Nil behind the eye.
    public func project(_ point: V3) -> (uv: V2, depth: Float)? {
        let camera = camera, offset = point - eye, depth = dot(offset, camera.forward)
        guard depth > 0 else { return nil }
        let extent = camera.isOrthographic ? camera.verticalExtent * size : camera.verticalExtent * depth
        return (V2(0.5 + dot(offset, camera.right) / (2 * extent * aspect), 0.5 - dot(offset, camera.up) / (2 * extent)), depth)
    }
}

/// Where a stroke goes, written the way its author knows it: as points near
/// the object, or as places in a picture of it. Resolving one against a
/// surface gives samples that lie on that surface.
public struct BrushPath: Codable, Sendable, Equatable {
    public static let acceptedForms = "points (object-space [x, y, z]), uv (normalized [u, v] in 0...1 of the picture), imagePixels (image [x, y] pixels), or pixels (normalized [u, v] with view/preview, whole-image [x, y] with sheet)"

    /// Object-space points. Each is moved to the nearest point of the surface.
    public var points: [V3]?
    /// Existing normalized picture places, [0, 0] top left to [1, 1] bottom right, for `view`.
    public var pixels: [V2]?
    /// Explicit normalized picture places, [0, 0] top left to [1, 1] bottom right, for `view`.
    public var uv: [V2]?
    /// Explicit pixel coordinates `[x, y]` in `view`'s `width × height` image.
    public var imagePixels: [V2]?
    public var view: InspectionView?
    /// One pressure per point or pixel. Default 1 throughout.
    public var pressure: [Float]?
    /// Optional pen tilt (`[x, y]` in `-1...1`) per point or pixel.
    public var tilt: [V2]?
    /// Optional pen barrel rotation in radians (`±1000`) per point or pixel.
    public var rotation: [Float]?
    /// Pass through the points in a smooth curve rather than straight lines.
    public var curved: Bool?

    public init(points: [V3]? = nil, pixels: [V2]? = nil, uv: [V2]? = nil, imagePixels: [V2]? = nil,
                view: InspectionView? = nil, pressure: [Float]? = nil,
                tilt: [V2]? = nil, rotation: [Float]? = nil, curved: Bool? = nil) {
        self.points = points
        self.pixels = pixels
        self.uv = uv
        self.imagePixels = imagePixels
        self.view = view
        self.pressure = pressure
        self.tilt = tilt
        self.rotation = rotation
        self.curved = curved
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case points, pixels, uv, imagePixels, view, pressure, tilt, rotation, curved }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "path")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(points: try c.decodeIfPresent([V3].self, forKey: .points), pixels: try c.decodeIfPresent([V2].self, forKey: .pixels),
                  uv: try c.decodeIfPresent([V2].self, forKey: .uv), imagePixels: try c.decodeIfPresent([V2].self, forKey: .imagePixels),
                  view: try c.decodeIfPresent(InspectionView.self, forKey: .view),
                  pressure: try c.decodeIfPresent([Float].self, forKey: .pressure),
                  tilt: try c.decodeIfPresent([V2].self, forKey: .tilt),
                  rotation: try c.decodeIfPresent([Float].self, forKey: .rotation),
                  curved: try c.decodeIfPresent(Bool.self, forKey: .curved))
    }

    /// Whether the path is given in picture coordinates (`uv`, `imagePixels` or `pixels`).
    public var hasPictureCoordinates: Bool { uv != nil || imagePixels != nil || pixels != nil }

    /// Picture coordinates normalized to `0...1` of `view`, or nil for an object-space path.
    public func resolvedUVs() -> [V2]? {
        if let uv { return uv }
        if let pixels { return pixels }
        if let imagePixels, let view { return imagePixels.map { view.place(ofPixel: $0) } }
        return nil
    }

    public func validate() throws {
        let given = (points != nil ? 1 : 0) + (pixels != nil ? 1 : 0) + (uv != nil ? 1 : 0) + (imagePixels != nil ? 1 : 0)
        guard given == 1 else { throw ModelingError("A path takes exactly one of: \(Self.acceptedForms)") }
        let count = points?.count ?? uv?.count ?? imagePixels?.count ?? pixels?.count ?? 0
        guard (1...4096).contains(count) else { throw ModelingError("A path takes 1...4096 points") }
        guard points?.allSatisfy(PolyBuilder.valid) != false else {
            throw ModelingError("Path points must be finite and in range")
        }
        guard uv?.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 16 && abs($0.y) <= 16 }) != false else {
            throw ModelingError("Path uv coordinates must be finite and within ±16 (0...1 inside the picture)")
        }
        guard pixels?.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 16 && abs($0.y) <= 16 }) != false else {
            throw ModelingError("pixels with view takes normalized [u, v] in 0...1 (within ±16); for image pixels [x, y] pass imagePixels (or pixels with sheet), and for normalized coordinates pass uv")
        }
        guard imagePixels?.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 131_072 && abs($0.y) <= 131_072 }) != false else {
            throw ModelingError("Path imagePixels must be finite pixel coordinates within ±131072")
        }
        guard pressure.map({ values in values.count == count && values.allSatisfy { (0...1).contains($0) } }) != false else {
            throw ModelingError("A path takes one pressure of 0...1 per point")
        }
        guard tilt.map({ values in values.count == count && values.allSatisfy(BrushSample.isValidTilt) }) != false else {
            throw ModelingError("A path takes one tilt [x, y] in -1...1 per point")
        }
        guard rotation.map({ values in values.count == count && values.allSatisfy(BrushSample.isValidRotation) }) != false else {
            throw ModelingError("A path takes one rotation within ±1000 radians per point")
        }
        if hasPictureCoordinates {
            guard let view else { throw ModelingError("A picture path needs the view it was read from") }
            try view.validate()
        }
    }

    /// Resolve each explicit mark of the path directly onto the surface with no
    /// interpolation between marks. Marks that miss the surface are skipped;
    /// throws when all miss.
    public func pointSamples(on surface: some BrushSurface) throws -> [BrushSample] {
        try validate()
        let uvs = resolvedUVs()
        let count = points?.count ?? uvs?.count ?? 0
        var result: [BrushSample] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            let hit: (position: V3, normal: V3)?
            if let points {
                hit = surface.brushPoint(near: points[i])
            } else if let uvs, let view {
                let ray = view.ray(through: uvs[i])
                hit = surface.brushPoint(from: ray.origin, direction: ray.direction)
            } else { hit = nil }
            if let hit {
                result.append(BrushSample(hit.position, normal: hit.normal, pressure: pressure?[i] ?? 1, tilt: tilt?[i], rotation: rotation?[i]))
            }
        }
        guard !result.isEmpty else { throw ModelingError("The path does not meet the surface") }
        return result
    }

    /// The path laid on a surface, with a sample at least every `step`
    /// meters or so. A path of pixels that leaves the object splits there:
    /// each returned run is one unbroken stroke. Throws when all of it misses.
    public func samples(on surface: some BrushSurface, step: Float) throws -> [[BrushSample]] {
        try validate()
        let uvs = resolvedUVs()
        let marks = points ?? uvs!.map { V3($0.x, $0.y, 0) }
        /// Meters one unit of the path's own coordinates spans, for choosing how finely to cut it.
        let unit = uvs == nil ? 1 : view!.size / view!.zoom * max(1, view!.aspect) * 1.5
        func place(_ q: V3, _ pressure: Float, _ tVal: V2?, _ rVal: Float?) -> BrushSample? {
            let hit: (position: V3, normal: V3)?
            if let view, uvs != nil {
                let ray = view.ray(through: V2(q.x, q.y))
                hit = surface.brushPoint(from: ray.origin, direction: ray.direction)
            } else { hit = surface.brushPoint(near: q) }
            return hit.map { BrushSample($0.position, normal: $0.normal, pressure: pressure, tilt: tVal, rotation: rVal) }
        }
        var runs: [[BrushSample]] = [], run: [BrushSample] = []
        func add(_ q: V3, _ pressure: Float, _ tVal: V2?, _ rVal: Float?) {
            if let sample = place(q, pressure, tVal, rVal) { run.append(sample) }
            else if !run.isEmpty {
                runs.append(run)
                run = []
            }
        }
        add(marks[0], pressure?[0] ?? 1, tilt?[0], rotation?[0])
        for i in 1..<max(1, marks.count) {
            let a = marks[i - 1], b = marks[i], before = marks[max(0, i - 2)], after = marks[min(marks.count - 1, i + 1)]
            let from = pressure?[i - 1] ?? 1, to = pressure?[i] ?? 1
            let tFrom = tilt?[i - 1], tTo = tilt?[i], rFrom = rotation?[i - 1], rTo = rotation?[i]
            let pieces = max(1, min(4096, Int((length(b - a) * unit / max(step, 1e-9)).rounded(.up))))
            for k in 1...pieces {
                let t = Float(k) / Float(pieces)
                var q = k == pieces ? b : mix(a, b, t)
                if curved == true, k < pieces {
                    // Catmull-Rom through the neighbors.
                    let m0 = (b - before) * 0.5, m1 = (after - a) * 0.5, t2 = t * t, t3 = t2 * t
                    let p0 = a * (2 * t3 - 3 * t2 + 1), p1 = b * (3 * t2 - 2 * t3)
                    q = p0 + p1 + m0 * (t3 - 2 * t2 + t) + m1 * (t3 - t2)
                }
                add(q, from + (to - from) * t, BrushSample.lerpTilt(tFrom, tTo, t), BrushSample.lerpRotation(rFrom, rTo, t))
            }
        }
        if !run.isEmpty { runs.append(run) }
        guard !runs.isEmpty else { throw ModelingError("The path does not meet the surface") }
        guard runs.reduce(0, { $0 + $1.count }) <= BrushStroke.maximumSamples else {
            throw ModelingError("The path is too long for its brush; use a larger radius or split it")
        }
        return runs
    }
}
