import Foundation

/// A shape's retopology target: another asset whose surface the shape's
/// polygons are drawn on. While it is set, every polygon edit that creates or
/// moves vertices lands them on that surface, and the stack's starting
/// polygons are laid on it too, so the cage follows the target when it
/// changes. Saved in the recipe as `retopology`, only when set.
public struct RetopologyTarget: Codable, Sendable, Equatable {
    /// A shape, mesh or model asset, in the shape's own object space.
    public var target: String
    /// One part of a model target, by index or material name. Default every part.
    public var part: ModelPartReference?
    /// Metres the cage keeps above the surface, along its normal. Default 0.
    public var offset: Float?
    /// `x`, `y` or `z`: keep the cage mirrored across that plane through the origin, with the centre loop welded.
    public var symmetry: String?
    /// Vertices this close to the mirror plane, or closer, are put on it. Default a five-hundredth of the target's size.
    public var weld: Float?

    public init(target: String, part: ModelPartReference? = nil, offset: Float? = nil, symmetry: String? = nil, weld: Float? = nil) {
        self.target = target
        self.part = part
        self.offset = offset
        self.symmetry = symmetry
        self.weld = weld
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case target, part, offset, symmetry, weld }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "retopology")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(target: try c.decode(String.self, forKey: .target),
                  part: try c.decodeIfPresent(ModelPartReference.self, forKey: .part),
                  offset: try c.decodeIfPresent(Float.self, forKey: .offset),
                  symmetry: try c.decodeIfPresent(String.self, forKey: .symmetry),
                  weld: try c.decodeIfPresent(Float.self, forKey: .weld))
    }

    public func validate() throws {
        guard !target.trimmingCharacters(in: .whitespaces).isEmpty else { throw ModelingError("retopology needs a target asset") }
        if let offset, !(offset.isFinite && abs(offset) <= 1e6) { throw ModelingError("retopology offset must be within ±1000000 meters") }
        if let symmetry, !["x", "y", "z"].contains(symmetry) { throw ModelingError("retopology symmetry must be x, y or z") }
        if let weld, !(weld.isFinite && weld >= 0 && weld <= 1e6) { throw ModelingError("retopology weld must be within 0...1000000 meters") }
        if case .index(let i)? = part, i < 0 { throw ModelingError("retopology part must not be negative") }
    }

    /// The mirror axis as an index, or nil without symmetry.
    var axis: Int? { symmetry.flatMap { ["x", "y", "z"].firstIndex(of: $0) } }
}

/// The retopology target a stack runs against: the settings and the target's
/// polygons, with the surface queries built the first time an edit needs them.
public final class RetopologyContext: @unchecked Sendable {
    public let settings: RetopologyTarget
    public let target: PolyMesh
    private let lock = NSLock()
    private var built: RetopologySurface?

    public init(_ settings: RetopologyTarget, target: PolyMesh) {
        self.settings = settings
        self.target = target
    }

    /// The prepared surface. Contexts over the same target content share one.
    public func surface() throws -> RetopologySurface {
        lock.lock()
        defer { lock.unlock() }
        if let built { return built }
        let made = try RetopologySurface.shared(target, settings)
        built = made
        return made
    }
}

/// A target surface prepared for retopology: nearest points, rays and the
/// smooth normal across its triangles, with the cage's offset and mirror plane.
public struct RetopologySurface: Sendable {
    public let tree: SurfaceTree
    /// Unit normal at each target vertex, angle weighted.
    let normals: [V3]
    public let offset: Float
    /// Mirror axis index, or nil.
    public let axis: Int?
    /// Distance from the plane within which vertices go onto it.
    public let weld: Float
    /// Largest side of the target's bounds.
    public let size: Float

    public init(_ target: PolyMesh, _ settings: RetopologyTarget = RetopologyTarget(target: "target")) throws {
        guard target.faceCount > 0 else { throw ModelingError("Retopology target \(settings.target) has no faces") }
        tree = SurfaceTree(target)
        normals = (0..<target.vertexCount).map(target.vertexNormal)
        let bounds = target.bounds
        size = max(1e-6, (bounds.high - bounds.low).max())
        offset = settings.offset ?? 0
        axis = settings.axis
        weld = settings.weld ?? size / 500
    }

    /// A surface for this target content and these settings, reusing one of the last few built.
    static func shared(_ target: PolyMesh, _ settings: RetopologyTarget) throws -> RetopologySurface {
        var key = StackDigest(target)
        key.mix(settings.offset ?? 0)
        key.mix(settings.axis ?? -1)
        key.mix(settings.weld ?? -1)
        if let hit = RetopologySurfaceCache.shared.lookup(key) { return hit }
        let made = try RetopologySurface(target, settings)
        RetopologySurfaceCache.shared.store(made, for: key)
        return made
    }

    /// The target's normal at a hit, interpolated from its corners so an offset follows a curved surface smoothly.
    public func normal(at hit: SurfaceTree.Hit) -> V3 {
        let t = tree.triangles[hit.triangle]
        let a = normals[Int(t.x)] * hit.weights.x, b = normals[Int(t.y)] * hit.weights.y, c = normals[Int(t.z)] * hit.weights.z
        let n = a + b + c
        return length(n) > 1e-12 ? normalized(n) : hit.normal
    }

    /// The surface point nearest `p`, raised by the offset, and the normal there.
    public func nearest(_ p: V3) -> (position: V3, normal: V3) {
        guard let hit = tree.closest(to: p) else { return (p, V3(0, 1, 0)) }
        let n = normal(at: hit)
        return (hit.position + n * offset, n)
    }

    /// The surface along a line through `p`, either way, the nearer hit; the nearest point when the line misses.
    public func projected(_ p: V3, along direction: V3) -> (position: V3, normal: V3) {
        let ahead = tree.raycast(from: p, direction: direction), behind = tree.raycast(from: p, direction: -direction)
        var hit = ahead
        if let back = behind, hit.map({ back.distance < $0.distance }) != false { hit = back }
        guard let hit else { return nearest(p) }
        let n = normal(at: hit)
        return (hit.position + n * offset, n)
    }

    /// The first point of the surface a ray from an eye meets, raised by the offset; nil when it misses.
    public func seen(from origin: V3, direction: V3) -> (position: V3, normal: V3)? {
        guard let hit = tree.raycast(from: origin, direction: direction) else { return nil }
        let n = normal(at: hit)
        return (hit.position + n * offset, n)
    }

    /// A point put on the mirror plane and then back on the surface, staying on the plane.
    func centred(_ p: V3) -> V3 {
        guard let axis else { return p }
        var q = p
        for _ in 0..<4 {
            q[axis] = 0
            q = nearest(q).position
        }
        q[axis] = 0
        return q
    }

    /// A point on the surface: along `direction` when given, else the nearest. A point within
    /// `snap` of the mirror plane, before or after landing, goes onto it.
    func place(_ p: V3, direction: V3?, snap: Float = 0) -> V3 {
        var q = direction.map { projected(p, along: $0).position } ?? nearest(p).position
        if let axis, min(abs(p[axis]), abs(q[axis])) <= max(snap, weld) { q = centred(q) }
        return q
    }
}

/// The last few prepared target surfaces, so rebuilding a cage does not rebuild its target's tree.
final class RetopologySurfaceCache: @unchecked Sendable {
    static let shared = RetopologySurfaceCache()
    private let lock = NSLock()
    private var entries: [(key: StackDigest, surface: RetopologySurface)] = []

    func lookup(_ key: StackDigest) -> RetopologySurface? {
        lock.lock()
        defer { lock.unlock() }
        return entries.first { $0.key == key }?.surface
    }

    func store(_ surface: RetopologySurface, for key: StackDigest) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll { $0.key == key }
        entries.insert((key, surface), at: 0)
        if entries.count > 4 { entries.removeLast() }
    }
}

extension PolyModifierInputs {
    /// The retopology surface, or nil when the stack has no target.
    func retopologySurface() throws -> RetopologySurface? { try retopology?.surface() }
}

/// Exact position bits, so a vertex that did not move is recognised without tolerance.
struct PositionKey: Hashable {
    let x, y, z: UInt32
    init(_ p: V3) { (x, y, z) = (p.x.bitPattern, p.y.bitPattern, p.z.bitPattern) }
}

extension PolyEdit {
    /// Kinds whose new and moved vertices are not laid on a retopology target: modifiers, which
    /// have their own targets or rebuild the whole mesh, UV edits, which change only texture
    /// coordinates and seams, and generators whose copies are meant to stand off it.
    static func settlesOnTarget(_ kind: String) -> Bool {
        (retopologyKinds.contains(kind) || (!modifierKinds.contains(kind) && !uvKinds.contains(kind)))
            && !["solidify", "array", "mirror"].contains(kind)
    }
}

extension PolyMesh {
    /// The start of a stack under a target: every vertex laid on the surface, then mirrored.
    func settledStart(_ inputs: PolyModifierInputs) throws -> PolyMesh {
        guard let surface = try inputs.retopologySurface() else { return self }
        let moved = try moving(positions.map { surface.place($0, direction: nil) })
        return try moved.symmetrized(on: surface, keepPositive: true)
    }

    /// After an edit under a target: vertices it created or moved go onto the surface (the drawing
    /// kinds place their own), then the cage is mirrored from the side the edit worked on.
    func settled(after edit: PolyEdit, from before: PolyMesh, _ inputs: PolyModifierInputs) throws -> PolyMesh {
        guard PolyEdit.settlesOnTarget(edit.kind), let surface = try inputs.retopologySurface() else { return self }
        let old = Set(before.positions.map(PositionKey.init))
        let changed = positions.indices.filter { !old.contains(PositionKey(positions[$0])) }
        var mesh = self
        if !PolyEdit.retopologyKinds.contains(edit.kind), !changed.isEmpty {
            var out = positions
            for v in changed { out[v] = surface.place(positions[v], direction: nil) }
            mesh = try moving(out)
        }
        guard let axis = surface.axis else { return mesh }
        let lean = changed.reduce(0.0) { $0 + Double(positions[$1][axis]) }
        let mirrored = try mesh.symmetrized(on: surface, keepPositive: lean >= 0)
        if PolyEdit.retopologyKinds.contains(edit.kind) {
            if mirrored.addedFlippedFace(over: before, on: surface) {
                throw ModelingError("\(edit.kind) would fold across the symmetry plane; adjust its position or use a shorter amount")
            }
        }
        return mirrored
    }

    /// True when `self` has strictly more faces turning against `surface` than `before`, skipping faces
    /// whose exact vertex bit-patterns and cyclic winding are unchanged between the two meshes.
    func addedFlippedFace(over before: PolyMesh, on surface: RetopologySurface) -> Bool {
        func signature(_ mesh: PolyMesh, _ f: Int) -> StackDigest {
            let range = mesh.face(f), start = range.lowerBound, n = range.count
            var best = 0
            func keyAt(_ offset: Int) -> (UInt32, UInt32, UInt32) {
                let p = mesh.positions[mesh.corners[start + offset]]
                return (p.x.bitPattern, p.y.bitPattern, p.z.bitPattern)
            }
            var bestKey = keyAt(0)
            for i in 1..<n {
                let k = keyAt(i)
                if k < bestKey { best = i; bestKey = k }
            }
            var digest = StackDigest()
            digest.mix(n)
            for i in 0..<n {
                let k = keyAt((best + i) % n)
                digest.mix(UInt64(k.0) | (UInt64(k.1) << 32))
                digest.mix(UInt64(k.2))
            }
            return digest
        }
        var oldCounts: [StackDigest: Int] = [:]
        oldCounts.reserveCapacity(before.faceCount)
        for f in 0..<before.faceCount { oldCounts[signature(before, f), default: 0] += 1 }
        var newFlips = 0
        for f in 0..<faceCount {
            let sig = signature(self, f)
            if let c = oldCounts[sig], c > 0 {
                if c == 1 { oldCounts.removeValue(forKey: sig) } else { oldCounts[sig] = c - 1 }
                continue
            }
            if dot(faceNormal(f), surface.nearest(faceCenter(f)).normal) <= 0 { newFlips += 1 }
        }
        if newFlips == 0 { return false }
        var oldFlips = 0
        if !oldCounts.isEmpty {
            for f in 0..<before.faceCount {
                let sig = signature(before, f)
                if let c = oldCounts[sig], c > 0 {
                    if c == 1 { oldCounts.removeValue(forKey: sig) } else { oldCounts[sig] = c - 1 }
                    if dot(before.faceNormal(f), surface.nearest(before.faceCenter(f)).normal) <= 0 {
                        oldFlips += 1
                        if oldFlips >= newFlips { return false }
                    }
                }
            }
        }
        return newFlips > oldFlips
    }

    /// Faces whose normal is zero or turns against `surface` at their centre.
    func flippedFaceCount(on surface: RetopologySurface) -> Int {
        var count = 0
        for f in 0..<faceCount where dot(faceNormal(f), surface.nearest(faceCenter(f)).normal) <= 0 { count += 1 }
        return count
    }

    /// The half on one side of the mirror plane, by face centre, reflected onto the other. Vertices within
    /// the weld distance of the plane, or past it, go onto it and back on the surface, and the two halves
    /// share them, so the centre loop is welded and the far half is the exact mirror image of the near one.
    func symmetrized(on surface: RetopologySurface, keepPositive: Bool) throws -> PolyMesh {
        guard let axis = surface.axis, faceCount > 0 else { return self }
        let sign: Float = keepPositive ? 1 : -1
        let kept = (0..<faceCount).filter { faceCenter($0)[axis] * sign >= -surface.weld * 1e-3 }
        var map = [Int](repeating: -1, count: vertexCount), half: [V3] = []
        for f in kept { for h in face(f) where map[corners[h]] < 0 { map[corners[h]] = 0 } }
        for v in 0..<vertexCount where map[v] == 0 {
            var p = positions[v]
            if p[axis] * sign <= surface.weld { p = surface.centred(p) }
            map[v] = half.count
            half.append(p)
        }
        var twin = [Int](repeating: -1, count: half.count), builder = PolyBuilder(positions: half)
        for (i, p) in half.enumerated() {
            guard p[axis] != 0 else { twin[i] = i; continue }
            var q = p
            q[axis] = -p[axis]
            twin[i] = builder.vertex(q)
        }
        for e in 0..<edgeCount {
            let value = edgeFlags(e)
            guard !value.isPlain else { continue }
            let (a, b) = edgeVertices(e)
            guard map[a] >= 0, map[b] >= 0 else { continue }
            builder.setFlag(map[a], map[b], value)
            builder.setFlag(twin[map[a]], twin[map[b]], value)
        }
        for f in kept { builder.face(face(f).map { map[corners[$0]] }, Array(uvs[face(f)]), part: parts[f]) }
        for f in kept {
            let range = face(f)
            // A face lying in the plane is its own mirror image.
            if range.allSatisfy({ twin[map[corners[$0]]] == map[corners[$0]] }) { continue }
            builder.face(range.reversed().map { twin[map[corners[$0]]] }, range.reversed().map { uvs[$0] }, part: parts[f])
        }
        // A vertex on the plane where the two halves only touch gets one copy per side.
        do { return try builder.build(splittingFans: true) }
        catch { throw ModelingError("The cage cannot be mirrored across \(["x", "y", "z"][axis]) = 0: \(error)") }
    }
}
