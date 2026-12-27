import Foundation

/// One undistorted perspective plate. Coordinates are square pixels measured
/// from the upper left of the plate. Arrays correspond by index.
public struct CameraPlate: Codable, Equatable, Sendable {
    public let width, height: Int
    public let world: [D3]
    public let pixels: [SIMD2<Double>]

    public init(width: Int, height: Int, world: [D3], pixels: [SIMD2<Double>]) {
        self.width = width
        self.height = height
        self.world = world
        self.pixels = pixels
    }

    /// Estimate extrinsics and a centred, square-pixel focal length. The gate
    /// supplies units, not a prior. Report error through the actual Float
    /// projection used by the renderer, including its near and far planes.
    public func solve(from reference: Camera = Camera()) throws -> CameraCalibration {
        guard reference.isValid, !reference.isOrthographic else {
            throw TrackError("A plate needs a perspective camera. Parallel views cannot determine distance along the view axis.")
        }
        guard (1...65_536).contains(width), (1...65_536).contains(height) else {
            throw TrackError("Plate dimensions must be 1...65536 pixels")
        }
        guard (6...4096).contains(world.count), world.count == pixels.count else {
            throw TrackError("Give 6...4096 matched world points and pixel pairs")
        }
        guard Set(world).count == world.count else {
            throw TrackError("A world point occurs more than once. Give one plate measurement per landmark.")
        }
        let w = Double(width), h = Double(height)
        guard world.allSatisfy(\.inWorld), pixels.allSatisfy({ (0...w).contains($0.x) && (0...h).contains($0.y) }) else {
            throw TrackError("Use finite world coordinates and top-left pixel coordinates inside the plate")
        }

        // Centring fixes the denominator's constant at one (the centroid
        // must be in front). Scale the scene to keep large world origins out
        // of the normal equations. Both image axes use units of frame height.
        let centre = world.reduce(D3.zero, +) / Double(world.count)
        let radius = world.reduce(0.0) { max($0, ($1 - centre).norm) }
        guard radius > 1e-9 else { throw TrackError("Landmarks have no spatial extent") }
        let points = world.map { ($0 - centre) / radius }
        let image = pixels.map { SIMD2<Double>(($0.x - w / 2) / h, 0.5 - $0.y / h) }
        var linear = PlateEquations(11)
        for (q, uv) in zip(points, image) {
            linear.add([q.x,q.y,q.z,1, 0,0,0,0, -uv.x*q.x,-uv.x*q.y,-uv.x*q.z], uv.x)
            linear.add([0,0,0,0, q.x,q.y,q.z,1, -uv.y*q.x,-uv.y*q.y,-uv.y*q.z], uv.y)
        }
        let m = try linear.solve()
        let x = D3(m[0], m[1], m[2]), y = D3(m[4], m[5], m[6]), z = D3(m[8], m[9], m[10])
        guard z.norm > 1e-9, x.crossed(with: y).projected(on: z) < 0 else {
            throw TrackError("Landmarks do not determine a forward-facing perspective frame")
        }
        let forward = z / z.norm, horizontal = x - forward * x.projected(on: forward)
        let right = horizontal / horizontal.norm, up = right.crossed(with: forward)
        let f = (horizontal.norm + y.projected(on: up)) / (2 * z.norm)
        let shift = right * (m[3] / f) + up * (m[7] / f) + forward
        var pose = PlatePose(right: right, up: up, forward: forward, position: -shift / z.norm, focal: f)
        try pose.refine(points, image)

        var eye = reference
        eye.position = centre + pose.position * radius
        eye.yaw = Float(atan2(pose.forward.x, -pose.forward.z))
        eye.pitch = Float(asin(max(-1, min(1, pose.forward.y))))
        eye.roll = Camera.roll(of: Basis(x: pose.right, y: pose.up, z: -pose.forward), level: eye)
        eye.fovY = Float(2 * atan(0.5 / pose.focal))
        guard eye.isValid else { throw TrackError("The recovered camera is outside the supported range") }
        let aspect = w / h
        var residuals = [SIMD2<Double>](), squared = 0.0, worst = 0.0
        for i in world.indices {
            guard let sample = eye.project(world[i], aspect: Float(aspect)) else {
                throw TrackError("Landmark \(i) falls behind the camera or outside its clipping range")
            }
            let projected = SIMD2<Double>(Double(sample.uv.x) * w, Double(sample.uv.y) * h)
            let error = projected - pixels[i]
            let distance = hypot(error.x, error.y)
            guard distance.isFinite else { throw TrackError("Landmark \(i) has an invalid projection") }
            residuals.append(error)
            squared += distance * distance
            worst = max(worst, distance)
        }
        return CameraCalibration(camera: eye, optics: eye.metadata(aspect: aspect), residuals: residuals,
                                 rmsPixels: sqrt(squared / Double(world.count)), maxPixels: worst)
    }
}

public struct CameraCalibration: Codable, Equatable, Sendable {
    public let camera: Camera
    public let optics: CameraMetadata
    /// Projected minus observed, in pixels, in input order.
    public let residuals: [SIMD2<Double>]
    public let rmsPixels, maxPixels: Double
}

/// The linear estimate allows arbitrary projective rows. Refine against
/// reprojection distance with a rigid camera and a single positive focal.
private struct PlatePose {
    var right, up, forward, position: D3
    var focal: Double

    func equations(_ points: [D3], _ image: [SIMD2<Double>]) -> PlateEquations? {
        var fit = PlateEquations(7)
        for (q, uv) in zip(points, image) {
            let p = q - position, depth = p.projected(on: forward)
            guard depth > 1e-9, focal > 0, focal.isFinite else { return nil }
            let x = p.projected(on: right) / depth, y = p.projected(on: up) / depth
            let k = focal / depth
            // Camera-space translation, infinitesimal rotation, log focal.
            let du = [k, 0, -k*x, -focal*x*y, focal*(1+x*x), -focal*y, focal*x]
            let dv = [0, k, -k*y, -focal*(1+y*y), focal*x*y, focal*x, focal*y]
            fit.add(du, uv.x - focal*x)
            fit.add(dv, uv.y - focal*y)
        }
        return fit
    }

    mutating func refine(_ points: [D3], _ image: [SIMD2<Double>]) throws {
        guard var fit = equations(points, image) else { throw TrackError("The plate has points behind the camera") }
        var damping = 1e-5
        for _ in 0..<32 {
            if fit.error < 1e-20 { break }
            let d = try fit.solve(damping: damping)
            var trial = self
            trial.position -= right * d[0] + up * d[1] + forward * d[2]
            // right/up/forward is left-handed. A positive camera-coordinate
            // rotation therefore turns its world-space rows in this direction.
            let turn = Quaternion(rotationVector: right * d[3] + up * d[4] + forward * d[5])
            trial.right = turn.rotate(right)
            trial.up = turn.rotate(up)
            trial.forward = turn.rotate(forward)
            trial.focal *= exp(d[6])
            if let next = trial.equations(points, image), next.error < fit.error {
                let improvement = fit.error - next.error
                self = trial
                fit = next
                if improvement < 1e-18 { break }
                damping *= 0.25
            } else {
                damping *= 10
                if damping > 1e6 { break }
            }
        }
    }
}

/// Tiny dense symmetric least squares. Normalize the columns before Cholesky
/// so a weak pivot measures dependence rather than the units of a channel.
private struct PlateEquations {
    let n: Int
    var normal, rhs: [Double]
    var error = 0.0

    init(_ size: Int) {
        n = size
        normal = Array(repeating: 0, count: size * size)
        rhs = Array(repeating: 0, count: size)
    }

    mutating func add(_ row: [Double], _ value: Double) {
        for i in 0..<n {
            rhs[i] += row[i] * value
            for j in 0...i { normal[i*n+j] += row[i] * row[j] }
        }
        error += value * value
    }

    func solve(damping: Double = 0) throws -> [Double] {
        let scale = (0..<n).map { sqrt(normal[$0*n+$0]) }
        var l = normal, x = rhs
        for i in 0..<n {
            for j in 0...i {
                var v = normal[i*n+j] / (scale[i] * scale[j])
                for k in 0..<j { v -= l[i*n+k] * l[j*n+k] }
                if i == j {
                    guard v > 1e-10, v.isFinite else {
                        throw TrackError("Degenerate landmarks. Spread distinct matches across the plate at several depths, off a single plane.")
                    }
                    l[i*n+j] = sqrt(v + damping)
                } else { l[i*n+j] = v / l[j*n+j] }
            }
            x[i] /= scale[i]
            for j in 0..<i { x[i] -= l[i*n+j] * x[j] }
            x[i] /= l[i*n+i]
        }
        for i in (0..<n).reversed() {
            for j in (i+1)..<n { x[i] -= l[j*n+i] * x[j] }
            x[i] /= l[i*n+i]
        }
        return zip(x, scale).map { $0 / $1 }
    }
}
