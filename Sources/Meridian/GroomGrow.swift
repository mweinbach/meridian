import Foundation

/// Deterministic SplitMix64 generator used by groom planting and growth so the
/// same seed produces the same roots on every platform.
struct GroomRandom: Sendable {
    var state: UInt64

    init(_ seed: UInt64) { state = seed }

    static func mix(_ a: UInt64, _ b: UInt64) -> UInt64 {
        var z = a &+ b &* 0x9e3779b97f4a7c15
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }

    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }

    /// Uniform value in `[0, 1)`.
    mutating func unit() -> Double {
        Double(next() >> 11) * (1.0 / Double(1 << 53))
    }

    mutating func unitFloat() -> Float { Float(unit()) }
}

/// 3D spatial hash grid for fast Poisson-disk root spacing checks.
/// Cell size matches the minimum allowed spacing, so only 3x3x3 neighbor cells
/// need to be inspected.
struct GroomRootGrid: Sendable {
    struct Cell: Hashable {
        let x, y, z: Int64
    }

    let cellSize: Double
    private let invCell: Double
    private var buckets: [Cell: [V3]] = [:]

    init(cellSize: Double) {
        let clamped = max(cellSize, 1e-12)
        self.cellSize = clamped
        self.invCell = 1.0 / clamped
    }

    @inline(__always)
    private func cell(of p: V3) -> Cell {
        Cell(x: Int64((Double(p.x) * invCell).rounded(.down)),
             y: Int64((Double(p.y) * invCell).rounded(.down)),
             z: Int64((Double(p.z) * invCell).rounded(.down)))
    }

    mutating func insert(_ p: V3) {
        buckets[cell(of: p), default: []].append(p)
    }

    func hasNeighbor(within distance: Double, of p: V3) -> Bool {
        let c = cell(of: p)
        let r2 = distance * distance
        let px = Double(p.x), py = Double(p.y), pz = Double(p.z)
        for dx: Int64 in -1...1 {
            for dy: Int64 in -1...1 {
                for dz: Int64 in -1...1 {
                    guard let list = buckets[Cell(x: c.x + dx, y: c.y + dy, z: c.z + dz)] else { continue }
                    for q in list {
                        let ex = px - Double(q.x), ey = py - Double(q.y), ez = pz - Double(q.z)
                        if ex * ex + ey * ey + ez * ez < r2 { return true }
                    }
                }
            }
        }
        return false
    }
}

/// Options for planting an initial `HairGroom` across a surface region.
public struct GroomGrowth: Sendable {
    /// Target guide count, `1...4096`. Used when `density` is nil (defaults to 256).
    public var count: Int?
    /// Target guides per square meter, `1e-6...1e12`. Alternative to `count`.
    public var density: Float?
    /// Guide arc length in meters, `1e-5...1e4`.
    public var length: Float
    /// Fractional downward variation in length, `0...0.9`.
    public var lengthVariation: Float
    /// Control points per guide, `2...96`.
    public var points: Int
    /// Ribbon width in meters, `0.00001...100`.
    public var width: Float
    public var taper: Float?
    public var pinned: Float?
    public var response: Float?
    /// Optional direction field blended with the surface normal from root to tip.
    public var direction: V3?
    /// Blend factor from surface normal (0) to `direction` or `directionMap` (1).
    public var directionBlend: Float
    /// Optional RGB texture encoding direction (`rgb * 2 - 1`) sampled by UV.
    public var directionMap: Texture2D?
    /// Optional downward bend toward tips, `0...4`.
    public var gravity: Float
    /// Restrict growth to these integer face groups (sculpt groups or shape/model parts).
    public var groups: [Int32]?
    /// Restrict growth to this named polygon selection (shapes).
    public var selection: String?
    /// When true on a sculpt surface, weight growth density by the vertex mask.
    public var useMask: Bool
    /// Invert the sculpt vertex mask (`1 - mask`) when `useMask` is true.
    public var invertMask: Bool
    /// Optional texture controlling density via UV coordinates.
    public var densityMap: Texture2D?
    /// Channel read from `densityMap`: `r`, `g`, `b`, `a` or `luma`.
    public var densityChannel: String
    /// Optional spherical region clip in object space.
    public var regionCenter: V3?
    public var regionRadius: Float?
    /// Optional box region clip in object space.
    public var regionLower: V3?
    public var regionUpper: V3?
    /// Optional normal direction filter: keeps triangles with `dot(normal, facing) >= facingMin`.
    public var facing: V3?
    public var facingMin: Float
    /// Symmetry applied when planting roots (for example `mirror: ["x"]`).
    public var symmetry: BrushSymmetry
    /// Radial shading origin stored on the groom. Nil uses the surface bounds center.
    public var origin: V3?
    /// Optional surface asset key stored on the groom for later strokes and previews.
    public var surfaceName: String?
    public var seed: UInt64

    public init(count: Int? = nil, density: Float? = nil, length: Float, lengthVariation: Float = 0,
                points: Int = 8, width: Float = 0.01, taper: Float? = nil, pinned: Float? = nil,
                response: Float? = nil, direction: V3? = nil, directionBlend: Float = 0.5,
                directionMap: Texture2D? = nil, gravity: Float = 0, groups: [Int32]? = nil,
                selection: String? = nil, useMask: Bool = false, invertMask: Bool = false,
                densityMap: Texture2D? = nil, densityChannel: String = "r",
                regionCenter: V3? = nil, regionRadius: Float? = nil,
                regionLower: V3? = nil, regionUpper: V3? = nil,
                facing: V3? = nil, facingMin: Float = 0, symmetry: BrushSymmetry = .none,
                origin: V3? = nil, surfaceName: String? = nil, seed: UInt64 = 1) {
        self.count = count
        self.density = density
        self.length = length
        self.lengthVariation = lengthVariation
        self.points = points
        self.width = width
        self.taper = taper
        self.pinned = pinned
        self.response = response
        self.direction = direction
        self.directionBlend = directionBlend
        self.directionMap = directionMap
        self.gravity = gravity
        self.groups = groups
        self.selection = selection
        self.useMask = useMask
        self.invertMask = invertMask
        self.densityMap = densityMap
        self.densityChannel = densityChannel
        self.regionCenter = regionCenter
        self.regionRadius = regionRadius
        self.regionLower = regionLower
        self.regionUpper = regionUpper
        self.facing = facing
        self.facingMin = facingMin
        self.symmetry = symmetry
        self.origin = origin
        self.surfaceName = surfaceName
        self.seed = seed
    }

    public func validate() throws {
        if count != nil && density != nil {
            throw ModelingError("Give count or density, not both")
        }
        if let count, !(1...4096).contains(count) {
            throw ModelingError("count must be 1...4096 guides")
        }
        if let density, !(density.isFinite && (1e-6...1e12).contains(density)) {
            throw ModelingError("density must be 0.000001...1000000000000 guides per square meter")
        }
        guard length.isFinite, (1e-5...1e4).contains(length) else {
            throw ModelingError("length must be 0.00001...10000 m")
        }
        guard lengthVariation.isFinite, (0...0.9).contains(lengthVariation) else {
            throw ModelingError("lengthVariation must be 0...0.9")
        }
        guard (2...96).contains(points) else {
            throw ModelingError("points must be 2...96 control points per guide")
        }
        if let count, count * points > 131_072 {
            throw ModelingError("count * points (\(count * points)) exceeds the 131072 control point limit; use at most \(131_072 / points) guides at \(points) points")
        }
        guard width.isFinite, (0.00001...100).contains(width) else {
            throw ModelingError("width must be 0.00001...100 m")
        }
        if let taper, !(taper.isFinite && (0...1).contains(taper)) { throw ModelingError("taper must be 0...1") }
        if let pinned, !(pinned.isFinite && (0...1).contains(pinned)) { throw ModelingError("pinned must be 0...1") }
        if let response, !(response.isFinite && (0...1).contains(response)) { throw ModelingError("response must be 0...1") }
        if let direction {
            guard direction.x.isFinite && direction.y.isFinite && direction.z.isFinite, Meridian.length(direction) > 1e-8 else {
                throw ModelingError("direction must be a finite nonzero vector")
            }
        }
        guard directionBlend.isFinite, (0...1).contains(directionBlend) else {
            throw ModelingError("directionBlend must be 0...1")
        }
        guard gravity.isFinite, (0...4).contains(gravity) else {
            throw ModelingError("gravity must be 0...4")
        }
        guard ["r", "g", "b", "a", "luma"].contains(densityChannel) else {
            throw ModelingError("densityChannel must be one of: r, g, b, a, luma")
        }
        if (regionCenter == nil) != (regionRadius == nil) {
            throw ModelingError("region requires both center and radius")
        }
        if let r = regionRadius, !(r.isFinite && r > 0) {
            throw ModelingError("region radius must be positive")
        }
        if let c = regionCenter, !PolyBuilder.valid(c) {
            throw ModelingError("region center is out of range")
        }
        if (regionLower == nil) != (regionUpper == nil) {
            throw ModelingError("region requires both lower and upper")
        }
        if let lo = regionLower, let hi = regionUpper {
            guard PolyBuilder.valid(lo), PolyBuilder.valid(hi), lo.x <= hi.x, lo.y <= hi.y, lo.z <= hi.z else {
                throw ModelingError("region lower must be at or below upper and finite")
            }
        }
        if let facing {
            guard facing.x.isFinite && facing.y.isFinite && facing.z.isFinite, Meridian.length(facing) > 1e-8 else {
                throw ModelingError("facing must be a finite nonzero vector")
            }
        }
        guard facingMin.isFinite, (-1...1).contains(facingMin) else {
            throw ModelingError("facingMin must be -1...1")
        }
        try symmetry.validate()
        if let origin, Meridian.length(origin) > 1e4 || !PolyBuilder.valid(origin) {
            throw ModelingError("origin must be finite with length at most 10000 m")
        }
    }

    static func readChannel(_ texel: V4, channel: String) -> Float {
        switch channel {
        case "r": saturate(texel.x)
        case "g": saturate(texel.y)
        case "b": saturate(texel.z)
        case "a": saturate(texel.w)
        default: saturate(0.2126 * texel.x + 0.7152 * texel.y + 0.0722 * texel.z)
        }
    }
}

public extension HairGroom {
    /// Plant a new groom across `surface` according to `options`.
    /// Sampling is deterministic and places every root directly on a triangle of `surface`.
    static func grow(_ options: GroomGrowth, on surface: GroomSurface) throws -> HairGroom {
        try options.validate()
        guard let bounds = surface.bounds, !surface.isEmpty else {
            throw ModelingError("Cannot grow a groom on an empty surface")
        }
        let groupSet = options.groups.map(Set.init)
        var selectionFlags: [Bool]?
        if let selection = options.selection {
            guard let flags = surface.selections[selection] else {
                let known = surface.selections.keys.sorted()
                let hint = known.isEmpty ? "The surface has no named face selections" : "Available selections: \(known.joined(separator: ", "))"
                throw ModelingError("No face selection named \(selection). \(hint)")
            }
            selectionFlags = flags
        }
        if options.densityMap != nil, surface.uvs.isEmpty {
            throw ModelingError("densityMap requires a surface with UVs")
        }
        if options.directionMap != nil, surface.uvs.isEmpty {
            throw ModelingError("directionMap requires a surface with UVs")
        }
        let facingDir = options.facing.map(normalized)
        let baseDir = options.direction.map(normalized)
        let copies = options.symmetry.copies
        let mirrorAxes = GroomMirror.axes(of: options.symmetry)
        let singleMirrorAxis: Int? = (copies.count == 2 && mirrorAxes.count == 1) ? mirrorAxes[0] : nil
        let pivot = options.symmetry.pivot
        let extent = Double((bounds.high - bounds.low).max())
        guard extent > 0 else {
            throw ModelingError("Cannot grow a groom on an empty surface")
        }

        let positions = surface.tree.positions
        let triangles = surface.tree.triangles
        var eligible: [(triangle: Int, cdf: Double)] = []
        eligible.reserveCapacity(triangles.count)
        var totalArea: Double = 0
        var halfArea: Double = 0

        for t in 0..<triangles.count {
            if let groupSet {
                guard t < surface.groups.count, groupSet.contains(surface.groups[t]) else { continue }
            }
            if let selectionFlags, !selectionFlags[t] { continue }
            let tri = triangles[t]
            let a = positions[Int(tri.x)], b = positions[Int(tri.y)], c = positions[Int(tri.z)]
            let crossVec = cross(b - a, c - a)
            let area = 0.5 * Double(length(crossVec))
            guard area > 0 else { continue }
            if let facingDir {
                let n = crossVec / Float(2 * area)
                if dot(n, facingDir) < options.facingMin { continue }
            }
            if let center = options.regionCenter, let radius = options.regionRadius {
                let d = TriangleGrid.closest(center, a, b, c).distance
                if d > radius { continue }
            }
            if let lo = options.regionLower, let hi = options.regionUpper {
                let triLo = pointwiseMin(a, pointwiseMin(b, c))
                let triHi = pointwiseMax(a, pointwiseMax(b, c))
                if triHi.x < lo.x || triLo.x > hi.x || triHi.y < lo.y || triLo.y > hi.y || triHi.z < lo.z || triLo.z > hi.z {
                    continue
                }
            }
            var weight: Double = 1
            if options.useMask, !surface.masks.isEmpty {
                let m = (surface.masks[3 * t] + surface.masks[3 * t + 1] + surface.masks[3 * t + 2]) / 3
                let eff = options.invertMask ? (1 - m) : m
                if eff <= 0 { continue }
                weight *= Double(eff)
            }
            // When mirroring across a single plane, include every triangle touching the
            // primary side (including those straddling the plane) and track the exact
            // clipped half-area so uniform sampling stays unbiased right up to the plane.
            if let axis = singleMirrorAxis {
                let half = GroomMirror.clippedHalfArea(a, b, c, axis: axis, plane: pivot[axis])
                guard half > 0 else { continue }
                halfArea += half * weight
            }
            totalArea += area * weight
            eligible.append((t, totalArea))
        }

        let sampleArea = singleMirrorAxis != nil ? halfArea : totalArea
        guard totalArea > 0, sampleArea > 0 else {
            throw ModelingError("The growth region covers no surface area")
        }

        let maxGuides = min(4096, 131_072 / options.points)
        let target: Int
        if let count = options.count {
            target = min(count, maxGuides)
        } else if let density = options.density {
            let effectiveArea = singleMirrorAxis != nil ? halfArea * 2 : totalArea
            target = min(maxGuides, max(1, Int((effectiveArea * Double(density)).rounded())))
        } else {
            target = min(256, maxGuides)
        }

        let primaryTarget = copies.count > 1 ? max(1, (target + copies.count - 1) / copies.count) : target
        var minSpacing = 0.78 * (sampleArea / Double(max(1, primaryTarget))).squareRoot()
        minSpacing = max(minSpacing, extent * 1e-6)
        let areaRatio = totalArea / sampleArea
        var grid = GroomRootGrid(cellSize: minSpacing)
        var rng = GroomRandom(GroomRandom.mix(options.seed, 0x67726f77))
        var guides: [Guide] = []
        guides.reserveCapacity(target)

        func pickTriangle(_ u: Double) -> Int {
            let key = u * totalArea
            var lo = 0, hi = eligible.count - 1
            while lo < hi {
                let mid = (lo + hi) >> 1
                if eligible[mid].cdf < key { lo = mid + 1 } else { hi = mid }
            }
            return eligible[lo].triangle
        }

        func makeGuide(root: V3, normal: V3, uv: V2, guideLength: Float, fixedMask: UInt8) -> Guide {
            var targetDir = baseDir
            if let map = options.directionMap {
                let sample = map.sample(uv, lod: 0)
                let decoded = V3(sample.x * 2 - 1, sample.y * 2 - 1, sample.z * 2 - 1)
                if length(decoded) > 1e-5 { targetDir = normalized(decoded) }
            }
            if fixedMask != 0, var td = targetDir {
                GroomMirror.zeroAxes(&td, mask: fixedMask)
                targetDir = length(td) > 1e-5 ? normalized(td) : nil
            }
            let count = options.points
            let segLen = guideLength / Float(count - 1)
            var pts = [V3](repeating: root, count: count)
            for i in 1..<count {
                let t = Float(i) / Float(count - 1)
                var dir = normal
                if let targetDir {
                    let blend = options.directionBlend * (0.25 + 0.75 * t)
                    let mixed = mix(normal, targetDir, blend)
                    dir = length(mixed) > 1e-5 ? normalized(mixed) : targetDir
                }
                if options.gravity > 0 {
                    dir += V3(0, -1, 0) * (options.gravity * t * 0.5)
                }
                if fixedMask != 0 { GroomMirror.zeroAxes(&dir, mask: fixedMask) }
                dir = length(dir) > 1e-6 ? normalized(dir) : (length(normal) > 1e-6 ? normal : V3(0, 1, 0))
                var next = pts[i - 1] + dir * segLen
                if fixedMask != 0 { GroomMirror.pinAxes(&next, pivot: pivot, mask: fixedMask) }
                pts[i] = next
            }
            return Guide(points: pts, width: options.width, pinned: options.pinned, response: options.response, taper: options.taper)
        }

        // Up to two passes: first at full Poisson spacing, then relaxed if density/region clipping left room.
        let passes: [(spacingScale: Double, multiplier: Int)] = [(1.0, 16), (0.45, 24)]
        for pass in passes where guides.count < target {
            let spacing = minSpacing * pass.spacingScale
            let attempts = max(64, Int((Double(primaryTarget * pass.multiplier) * areaRatio).rounded(.up)))
            for _ in 0..<attempts where guides.count < target {
                let t = pickTriangle(rng.unit())
                var r1 = rng.unit().squareRoot()
                let r2 = rng.unit()
                if r1 > 1 { r1 = 1 }
                let w = V3(Float(1 - r1), Float(r1 * (1 - r2)), Float(r1 * r2))
                let tri = triangles[t]
                let a = positions[Int(tri.x)], b = positions[Int(tri.y)], c = positions[Int(tri.z)]
                let p = a * w.x + b * w.y + c * w.z
                if let axis = singleMirrorAxis, p[axis] < pivot[axis] { continue }
                if let center = options.regionCenter, let radius = options.regionRadius, length(p - center) > radius { continue }
                if let lo = options.regionLower, let hi = options.regionUpper {
                    if p.x < lo.x || p.x > hi.x || p.y < lo.y || p.y > hi.y || p.z < lo.z || p.z > hi.z { continue }
                }
                if options.useMask, !surface.masks.isEmpty {
                    let m = surface.mask(triangle: t, weights: w)
                    let eff = options.invertMask ? (1 - m) : m
                    if rng.unitFloat() > eff { continue }
                }
                let uv = surface.uv(triangle: t, weights: w)
                if let map = options.densityMap {
                    let eff = GroomGrowth.readChannel(map.sample(uv, lod: 0), channel: options.densityChannel)
                    if eff <= 0 || rng.unitFloat() > eff { continue }
                }
                let geoN = normalized(cross(b - a, c - a))
                var plantT = t, plantW = w, plantP = p, plantGeoN = geoN, plantUV = uv
                let fixedAxes = GroomMirror.snappedAxes(for: p, mirrorAxes: mirrorAxes, pivot: pivot,
                                                        threshold: spacing * GroomMirror.snapFraction)
                let fixedMask = GroomMirror.mask(for: fixedAxes)
                if fixedMask != 0 {
                    let search = max(Float(spacing) * 0.75, Float(extent) * 1e-4)
                    guard let snapped = GroomMirror.snapToPlanes(p, axes: fixedAxes, pivot: pivot,
                                                                 on: surface.tree, searchRadius: search,
                                                                 referenceNormal: geoN) else { continue }
                    if let groupSet {
                        guard snapped.triangle < surface.groups.count, groupSet.contains(surface.groups[snapped.triangle]) else { continue }
                    }
                    if let selectionFlags, !selectionFlags[snapped.triangle] { continue }
                    if let facingDir, dot(snapped.geoNormal, facingDir) < options.facingMin { continue }
                    if let center = options.regionCenter, let radius = options.regionRadius,
                       length(snapped.position - center) > radius { continue }
                    if let lo = options.regionLower, let hi = options.regionUpper {
                        let sp = snapped.position
                        if sp.x < lo.x || sp.x > hi.x || sp.y < lo.y || sp.y > hi.y || sp.z < lo.z || sp.z > hi.z { continue }
                    }
                    if options.useMask, !surface.masks.isEmpty {
                        let m = surface.mask(triangle: snapped.triangle, weights: snapped.weights)
                        if (options.invertMask ? (1 - m) : m) <= 0 { continue }
                    }
                    plantT = snapped.triangle
                    plantW = snapped.weights
                    plantP = snapped.position
                    plantGeoN = snapped.geoNormal
                    plantUV = surface.uv(triangle: plantT, weights: plantW)
                }
                if spacing > 0, grid.hasNeighbor(within: spacing, of: plantP) { continue }
                var n = surface.normal(triangle: plantT, weights: plantW, fallback: plantGeoN)
                if fixedMask != 0 {
                    guard let symN = GroomMirror.symmetrizedNormal(n, mask: fixedMask) else { continue }
                    n = symN
                }
                let lenFactor = 1 - options.lengthVariation * rng.unitFloat()
                let guideLen = max(options.length * lenFactor, Float(options.points) * 2e-7)
                let primary = makeGuide(root: plantP, normal: n, uv: plantUV, guideLength: guideLen, fixedMask: fixedMask)
                if copies.count > 1 {
                    let reach = Float(extent) * 0.25 + options.length
                    var mirrors: [(guide: Guide, root: V3)] = []
                    var ok = true
                    for copy in copies.dropFirst() {
                        let mp = copy.point(plantP)
                        let selfDist = Double(length(mp - plantP))
                        if selfDist <= spacing * 1e-4 { continue }
                        if selfDist < spacing * 0.5 { ok = false; break }
                        if mirrors.contains(where: { Double(length($0.root - mp)) <= spacing * 1e-4 }) { continue }
                        if spacing > 0, grid.hasNeighbor(within: spacing, of: mp) { ok = false; break }
                        let preserved = fixedAxes.filter { GroomMirror.copyPreservesAxis(copy, axis: $0, pivot: pivot) }
                        let preservedMask = GroomMirror.mask(for: preserved)
                        let hitPos: V3
                        if !preserved.isEmpty {
                            guard let snapped = GroomMirror.snapToPlanes(mp, axes: preserved, pivot: pivot,
                                                                         on: surface.tree, searchRadius: reach) else {
                                ok = false; break
                            }
                            hitPos = snapped.position
                        } else if let hit = surface.tree.closest(to: mp, within: reach) {
                            hitPos = hit.position
                        } else {
                            ok = false; break
                        }
                        if mirrors.contains(where: { Double(length($0.root - hitPos)) < spacing * 0.5 }) { ok = false; break }
                        let shift = hitPos - mp
                        var mirrored = primary.points.map { copy.point($0) + shift }
                        mirrored[0] = hitPos
                        if preservedMask != 0 {
                            for i in 0..<mirrored.count { GroomMirror.pinAxes(&mirrored[i], pivot: pivot, mask: preservedMask) }
                        }
                        var copyGuide = primary
                        copyGuide.points = mirrored
                        mirrors.append((copyGuide, hitPos))
                    }
                    guard ok, guides.count + 1 + mirrors.count <= target else { continue }
                    guides.append(primary)
                    grid.insert(plantP)
                    for m in mirrors {
                        guides.append(m.guide)
                        grid.insert(m.root)
                    }
                } else {
                    guides.append(primary)
                    grid.insert(plantP)
                }
            }
        }

        guard !guides.isEmpty else {
            throw ModelingError("No guides could be planted in the growth region")
        }
        let groomOrigin = options.origin ?? ((bounds.low + bounds.high) * 0.5)
        let groom = HairGroom(origin: groomOrigin, guides: guides, surface: options.surfaceName)
        try groom.validate()
        return groom
    }
}
