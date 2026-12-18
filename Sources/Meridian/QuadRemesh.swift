import Foundation

/// A line the quads should run along: an eyelid, a muscle, the rim of an opening.
public struct QuadRemeshGuide: Codable, Sendable, Equatable {
    /// Two or more points in object space, on or near the surface.
    public var points: [V3]
    /// 0...1: how firmly the quads follow the line against the surface's own bending (default 1).
    public var strength: Float

    public init(points: [V3], strength: Float = 1) {
        self.points = points
        self.strength = strength
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case points, strength }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "guide")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        points = try c.decode([V3].self, forKey: .points)
        strength = try c.decodeIfPresent(Float.self, forKey: .strength) ?? 1
    }
}

/// What a quad retopology should build. Give `quads` or `edgeLength`.
public struct QuadRemeshOptions: Codable, Sendable, Equatable {
    /// Wanted number of quads, 6...120000. The result lands within about a tenth of it.
    public var quads: Int?
    /// Or the wanted quad edge in meters.
    public var edgeLength: Float?
    /// 0...1: how much smaller quads get where the surface bends (default 0, even quads).
    public var adaptive: Float = 0
    /// Keep creases, marked sharp edges and part borders as edge lines (default true). Open borders always are.
    public var sharp = true
    /// Radians, 0.05...π: an edge bent more than this is a crease (default 40°).
    public var sharpAngle: Float = 40 * .pi / 180
    /// "x", "y" or "z": keep one side of that plane through the object's origin and mirror it.
    public var symmetry: String?
    /// With `symmetry`: which side is kept. "positive" (default) or "negative", or "average", which first moves
    /// every point halfway to the mirror image of the other side, so a nearly symmetric sculpt counts on both sides.
    public var symmetrySide: String?
    public var guides: [QuadRemeshGuide] = []
    /// Per vertex of the source, 0.1...10: how many times finer than elsewhere the quads are there. Empty for even.
    public var density: [Float] = []
    /// Carry the source's UVs, parts, sharp edges, creases and seams onto the quads (default false: no UVs or transferred edge marks).
    public var transfer = false

    public init(quads: Int? = nil, edgeLength: Float? = nil, adaptive: Float = 0, sharp: Bool = true,
                sharpAngle: Float = 40 * .pi / 180, symmetry: String? = nil, symmetrySide: String? = nil, guides: [QuadRemeshGuide] = [],
                density: [Float] = [], transfer: Bool = false) {
        (self.quads, self.edgeLength, self.adaptive, self.sharp) = (quads, edgeLength, adaptive, sharp)
        (self.sharpAngle, self.symmetry, self.symmetrySide, self.guides, self.density) = (sharpAngle, symmetry, symmetrySide, guides, density)
        self.transfer = transfer
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case quads, edgeLength, adaptive, sharp, sharpAngle, symmetry, symmetrySide, guides, density, transfer
    }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "quad remesh options")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        quads = try c.decodeIfPresent(Int.self, forKey: .quads)
        edgeLength = try c.decodeIfPresent(Float.self, forKey: .edgeLength)
        adaptive = try c.decodeIfPresent(Float.self, forKey: .adaptive) ?? 0
        sharp = try c.decodeIfPresent(Bool.self, forKey: .sharp) ?? true
        sharpAngle = try c.decodeIfPresent(Float.self, forKey: .sharpAngle) ?? 40 * .pi / 180
        symmetry = try c.decodeIfPresent(String.self, forKey: .symmetry)
        symmetrySide = try c.decodeIfPresent(String.self, forKey: .symmetrySide)
        guides = try c.decodeIfPresent([QuadRemeshGuide].self, forKey: .guides) ?? []
        density = try c.decodeIfPresent([Float].self, forKey: .density) ?? []
        transfer = try c.decodeIfPresent(Bool.self, forKey: .transfer) ?? false
    }

    /// Only what differs from the defaults, so a saved entry stays short.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(quads, forKey: .quads)
        try c.encodeIfPresent(edgeLength, forKey: .edgeLength)
        if adaptive != 0 { try c.encode(adaptive, forKey: .adaptive) }
        if !sharp { try c.encode(sharp, forKey: .sharp) }
        if sharpAngle != 40 * .pi / 180 { try c.encode(sharpAngle, forKey: .sharpAngle) }
        try c.encodeIfPresent(symmetry, forKey: .symmetry)
        try c.encodeIfPresent(symmetrySide, forKey: .symmetrySide)
        if !guides.isEmpty { try c.encode(guides, forKey: .guides) }
        if !density.isEmpty { try c.encode(density, forKey: .density) }
        if transfer { try c.encode(transfer, forKey: .transfer) }
    }

    public static let quadRange = 6...QuadRemesher.maximumQuads
    public static let guideLimit = 256, guidePointLimit = 4096
    public static let sides = ["positive", "negative", "average"]

    /// Refuse anything out of range, saying what is allowed.
    public func validate() throws {
        guard (quads == nil) != (edgeLength == nil) else { throw ModelingError("Quad retopology takes quads or edgeLength, one of them") }
        if let quads, !Self.quadRange.contains(quads) {
            throw ModelingError("quads must be \(Self.quadRange.lowerBound)...\(Self.quadRange.upperBound)")
        }
        if let edgeLength, !(edgeLength.isFinite && edgeLength >= 1e-6 && edgeLength <= 1e6) {
            throw ModelingError("edgeLength must be 0.000001...1000000 meters")
        }
        guard adaptive.isFinite, (0...1).contains(adaptive) else { throw ModelingError("adaptive must be 0...1") }
        guard sharpAngle.isFinite, (0.05...Float.pi).contains(sharpAngle) else { throw ModelingError("sharpAngle must be 0.05...π radians") }
        if let symmetry, !["x", "y", "z"].contains(symmetry) { throw ModelingError("symmetry must be x, y or z") }
        if let symmetrySide {
            guard Self.sides.contains(symmetrySide) else { throw ModelingError("symmetrySide must be positive, negative or average") }
            guard symmetry != nil else { throw ModelingError("symmetrySide goes with symmetry") }
        }
        guard guides.count <= Self.guideLimit else { throw ModelingError("At most \(Self.guideLimit) guides are followed") }
        for (i, guide) in guides.enumerated() {
            guard (2...Self.guidePointLimit).contains(guide.points.count) else {
                throw ModelingError("Guide \(i) needs 2...\(Self.guidePointLimit) points")
            }
            guard guide.points.allSatisfy(PolyBuilder.valid) else { throw ModelingError("Guide \(i) has a point outside ±1000000 meters") }
            guard guide.strength.isFinite, (0...1).contains(guide.strength) else { throw ModelingError("Guide \(i) strength must be 0...1") }
        }
        guard density.allSatisfy({ $0.isFinite && (0.1...10).contains($0) }) else { throw ModelingError("density values must be 0.1...10") }
    }
}

/// What a quad retopology built, measured on the result.
public struct QuadRemeshReport: Codable, Sendable, Equatable {
    public var quads = 0
    /// Faces that are not quads: the triangle an opening with an odd number of sides needs.
    public var triangles = 0
    public var vertices = 0
    /// Vertices off any open border where other than four faces meet.
    public var irregularVertices = 0
    /// Faces added where the grid of quads did not close by itself.
    public var repairedFaces = 0
    /// The middle of each repaired face, in object space, on the side that was built.
    public var repairedPlaces: [SIMD3<Float>] = []
    /// Non-border edges left without an opposite face (including openings on a closed source).
    public var unclosedEdges = 0
    /// Midpoints of unclosed edges, in object space.
    public var unclosedPlaces: [SIMD3<Float>] = []
    /// Whether the assembled mesh has no open boundary edges.
    public var closed = true
    /// Feature lines (creases, part borders) the quads could not follow and so do not run along, each from one
    /// corner or junction to the next; and the middle of each, in object space.
    public var droppedLines = 0
    public var droppedLinePlaces: [SIMD3<Float>] = []
    public var shells = 0
    /// Pieces of the source left out because they were smaller than two quads.
    public var droppedShells = 0
    /// Holes of the source closed because they were smaller than a quad or so.
    public var filledHoles = 0
    /// Faces whose normal points against the source under them.
    public var flippedFaces = 0
    /// How far quad corners are from a right angle, in degrees: mean and 95th percentile.
    public var angleErrorMean: Float = 0
    public var angleError95: Float = 0
    /// Greatest distance in meters from the result to the source and from the source to the result.
    /// With symmetry, measured on the kept side.
    public var distance: Float = 0
    public var edgeLengthMean: Float = 0

    public init() {}
}

extension PolyMesh {
    /// Rebuild the surface out of quads that follow its shape: automatic retopology.
    /// UVs, parts, sharp edges, creases and seams are carried with `transfer`; otherwise unwrap the result when it needs them.
    public func quadRemeshed(_ options: QuadRemeshOptions, threads: Int = ProcessInfo.processInfo.activeProcessorCount) throws -> PolyMesh {
        try quadRemeshedReporting(options, threads: threads).mesh
    }

    /// `quadRemeshed` with its measurements.
    public func quadRemeshedReporting(_ options: QuadRemeshOptions, threads: Int = ProcessInfo.processInfo.activeProcessorCount)
        throws -> (mesh: PolyMesh, report: QuadRemeshReport) {
        try options.validate()
        guard faceCount > 0 else { throw ModelingError("There are no faces to retopologize") }
        guard options.density.isEmpty || options.density.count == vertexCount else {
            throw ModelingError("density needs one value per vertex: \(vertexCount), not \(options.density.count)")
        }
        let axis = options.symmetry.map { ["x", "y", "z"].firstIndex(of: $0)! }
        var input = try QuadRemeshInput(self, options: options, axis: axis, threads: max(1, threads))
        var request = QuadRemeshInput.Request(quads: options.quads, edge: options.edgeLength.map { Double($0) / input.scale },
                                              adaptive: Double(options.adaptive), sharp: options.sharp, sharpAngle: Double(options.sharpAngle),
                                              threads: max(1, threads))
        request.guides = options.guides.filter { $0.strength > 0 }.map { guide in
            QuadGuide(points: guide.points.map { point in
                var p = (D3(point) - input.center) / input.scale
                if let axis { p[axis] = abs(p[axis]) }
                return p
            }, strength: Double(guide.strength))
        }
        var tally = QuadRemeshInput.Tally(), report = QuadRemeshReport()
        let built = try input.run(request, tally: &tally)
        (report.repairedFaces, report.shells) = (tally.repairedFaces, tally.shells)
        (report.droppedShells, report.filledHoles) = (tally.droppedShells, tally.filledHoles)
        func objectSpace(_ p: D3) -> SIMD3<Float> {
            var point = V3(p * input.scale + input.center)
            if let axis, input.reflected { point[axis] = -point[axis] }
            return point
        }
        report.repairedPlaces = tally.repairedPlaces.map(objectSpace)
        (report.droppedLines, report.droppedLinePlaces) = (tally.droppedLines.count, tally.droppedLines.map(objectSpace))
        var unclosed: [SIMD3<Float>] = []
        for place in tally.unclosedPlaces {
            let p = objectSpace(place)
            unclosed.append(p)
            if let axis, abs(place[axis]) >= 1e-6 {
                var mirrored = p
                mirrored[axis] = -mirrored[axis]
                unclosed.append(mirrored)
            }
        }
        let sourceClosed = isClosed
        let objectTree = Set(parts).count > 1 ? SurfaceTree(self) : nil
        var mesh = try assemble(built, input: input, axis: axis, sourceTree: objectTree)
        if options.transfer {
            let options = AttributeTransferOptions(parts: true, uvs: true, edges: true, threads: min(64, max(1, threads)))
            mesh = try mesh.transferringAttributes(from: self, options).mesh
        }
        report.closed = mesh.isClosed
        if sourceClosed, !mesh.isClosed {
            var boundary: [SIMD3<Float>] = []
            for e in 0..<mesh.edgeCount where mesh.isBoundary(edge: e) {
                let (a, b) = mesh.edgeVertices(e)
                boundary.append((mesh.positions[a] + mesh.positions[b]) * 0.5)
            }
            if boundary.count >= unclosed.count { unclosed = boundary }
        }
        report.unclosedEdges = unclosed.count
        report.unclosedPlaces = unclosed
        measure(mesh, built: built, input: input, axis: axis, threads: max(1, threads), sourceTree: objectTree, report: &report)
        return (mesh, report)
    }

    /// Faces of every shell as one mesh in object space, mirrored when symmetric.
    private func assemble(_ built: QuadRemeshInput.Built, input: QuadRemeshInput, axis: Int?, sourceTree: SurfaceTree?) throws -> PolyMesh {
        var points = built.position.map { V3($0 * input.scale + input.center) }
        var mirror = Array(points.indices)
        // The negative side was built reflected; reflect it back, winding and all.
        let reflected = input.reflected
        if let axis, reflected { for v in points.indices { points[v][axis] = -points[v][axis] } }
        if let axis {
            for v in points.indices {
                if built.onPlane[v] { points[v][axis] = 0 } else {
                    mirror[v] = points.count
                    var p = points[v]
                    p[axis] = -p[axis]
                    points.append(p)
                }
            }
        }
        // A face takes the part of the source face under its center, when the source has more than one.
        var part = [Int](repeating: parts.first ?? 0, count: built.faces.count)
        if let tree = sourceTree {
            for (f, face) in built.faces.enumerated() {
                let center = face.reduce(V3.zero) { $0 + points[$1] } / Float(face.count)
                if let hit = tree.closest(to: center) { part[f] = parts[Int(tree.faces[hit.triangle])] }
            }
        }
        var builder = PolyBuilder(positions: points)
        for (f, built) in built.faces.enumerated() {
            let face = reflected ? Array(built.reversed()) : built
            try builder.addChecked(face, [V2](repeating: .zero, count: face.count), part: part[f])
            if axis != nil { try builder.addChecked(face.reversed().map { mirror[$0] }, [V2](repeating: .zero, count: face.count), part: part[f]) }
        }
        for (a, b) in built.sharp {
            builder.setFlag(a, b, EdgeFlags(sharp: true))
            if axis != nil { builder.setFlag(mirror[a], mirror[b], EdgeFlags(sharp: true)) }
        }
        do { return try builder.build() } catch {
            throw ModelingError("The quads did not close into a clean surface (\(error)); try another quad count")
        }
    }

    /// Fill in the report from the finished mesh.
    private func measure(_ mesh: PolyMesh, built: QuadRemeshInput.Built, input: QuadRemeshInput, axis: Int?, threads: Int,
                         sourceTree: SurfaceTree?, report: inout QuadRemeshReport) {
        report.vertices = mesh.vertexCount
        var errors: [Float] = [], edges = 0.0
        for f in 0..<mesh.faceCount {
            let face = mesh.faceVertices(f)
            guard face.count == 4 else {
                report.triangles += 1
                continue
            }
            report.quads += 1
            for k in 0..<4 {
                let p = D3(mesh.positions[face[k]])
                let a = QuadMath.unit(D3(mesh.positions[face[(k + 1) & 3]]) - p), b = QuadMath.unit(D3(mesh.positions[face[(k + 3) & 3]]) - p)
                errors.append(Float(abs(acos(max(-1, min(1, QuadMath.dot(a, b)))) * 180 / .pi - 90)))
            }
        }
        for e in 0..<mesh.edgeCount { edges += Double(mesh.edgeLength(e)) }
        report.edgeLengthMean = mesh.edgeCount > 0 ? Float(edges / Double(mesh.edgeCount)) : 0
        if !errors.isEmpty {
            report.angleErrorMean = Float(errors.reduce(0.0) { $0 + Double($1) } / Double(errors.count))
            errors.sort()
            report.angleError95 = errors[min(errors.count - 1, Int(Double(errors.count) * 0.95))]
        }
        for v in 0..<mesh.vertexCount where mesh.vertexCorners[v] >= 0 && !mesh.isBoundary(vertex: v) && mesh.outgoing(v).count != 4 {
            report.irregularVertices += 1
        }
        // From the result to the source: every vertex and face center of the half that was built.
        let normalized = sourceTree == nil && built.tree != nil
        let source = sourceTree ?? built.tree ?? SurfaceTree(self)
        let center = input.center, scale = input.scale
        let probes: [(point: V3, normal: V3)] = built.position.indices.map { (mesh.positions[$0], .zero) } + built.faces.indices.map {
            let own = axis == nil ? $0 : 2 * $0
            return (mesh.faceCenter(own), mesh.faceNormal(own))
        }
        let block = 256
        let near = formParallelMap((probes.count + block - 1) / block, threads: threads) { job -> (Float, Int) in
            var far: Float = 0, flipped = 0
            for i in job * block..<min(probes.count, (job + 1) * block) {
                let query = normalized ? V3((D3(probes[i].point) - center) / scale) : probes[i].point
                guard let hit = source.closest(to: query) else { continue }
                let dist = normalized ? Float(Double(hit.distance) * scale) : hit.distance
                far = max(far, dist)
                if dot(hit.normal, probes[i].normal) < 0 { flipped += 1 }
            }
            return (far, flipped)
        }
        report.distance = near.reduce(0) { max($0, $1.0) }
        report.flippedFaces = near.reduce(0) { $0 + $1.1 } * (axis == nil ? 1 : 2)
        // And back: a fixed spread of the source's vertices and triangle centers that were kept.
        let result = SurfaceTree(mesh)
        let kept = input.keptSamples
        let samples = stride(from: 0, to: kept.count, by: max(1, kept.count / 20_000)).map { V3(kept[$0] * input.scale + input.center) }
        let back = formParallelMap((samples.count + block - 1) / block, threads: threads) { job -> Float in
            var far: Float = 0
            for i in job * block..<min(samples.count, (job + 1) * block) { far = max(far, result.closest(to: samples[i])?.distance ?? 0) }
            return far
        }
        report.distance = back.reduce(report.distance, max)
    }
}

extension QuadRemeshInput {
    /// The triangles of a polygon mesh, centered on its bounds and scaled so its farthest point is one unit away.
    init(_ mesh: PolyMesh, options: QuadRemeshOptions, axis: Int?, threads: Int) throws {
        let (low, high) = mesh.bounds
        var middle = (D3(low) + D3(high)) / 2
        if let axis { middle[axis] = 0 }
        var reach = 0.0
        for p in mesh.positions { reach = max(reach, QuadMath.length(D3(p) - middle)) }
        guard reach > 0 else { throw ModelingError("The surface to retopologize has no size") }
        var points = mesh.positions.map { (D3($0) - middle) / reach }
        var triangles = Self.stableTriangleCorners(of: mesh, points: points)
        var marked = [Bool](repeating: false, count: triangles.count)
        for i in triangles.indices {
            let h = triangles[i]
            guard mesh.next(h) == triangles[i % 3 == 2 ? i - 2 : i + 1] else { continue }
            let other = mesh.twins[h]
            marked[i] = mesh.sharp[mesh.edges[h]] || (other >= 0 && mesh.parts[mesh.cornerFaces[h]] != mesh.parts[mesh.cornerFaces[other]])
        }
        let side = options.symmetrySide ?? "positive"
        if let axis, side == "average" {
            // Each point moves halfway to the mirror image of the nearest point of the surface across the plane.
            let tree = SurfaceTree(mesh), block = 1024, count = points.count, source = points, middle = middle, reach = reach
            points = formParallelMap((count + block - 1) / block, threads: threads) { job -> [D3] in
                (job * block..<min(count, (job + 1) * block)).map { v in
                    var across = mesh.positions[v]
                    across[axis] = -across[axis]
                    guard let hit = tree.closest(to: across) else { return source[v] }
                    var image = (D3(hit.position) - middle) / reach
                    image[axis] = -image[axis]
                    return (source[v] + image) / 2
                }
            }.flatMap { $0 }
        }
        let reflect = axis != nil && side == "negative"
        if let axis, reflect {
            for v in points.indices { points[v][axis] = -points[v][axis] }
            for t in 0..<triangles.count / 3 {
                triangles.swapAt(3 * t + 1, 3 * t + 2)
                marked.swapAt(3 * t, 3 * t + 2)
            }
        }
        self.init(position: points, corner: triangles.map { Int32(mesh.corners[$0]) }, marked: marked,
                  size: options.density.isEmpty ? [Double](repeating: 1, count: mesh.vertexCount) : options.density.map { 1 / Double($0) },
                  center: middle, scale: reach, axis: axis)
        reflected = reflect
    }

    /// Triangulate `mesh` into half-edge indices. On dense polygon meshes (`>= 4096` faces with at least one
    /// non-triangle), split convex quads using scale- and rotation-invariant double-precision triangle quality
    /// with a 0.5% relative tie-break ordered by sorted diagonal vertex indices so last-place input changes do
    /// not flip hundreds of near-equal quad diagonals. Pure triangle meshes and small polygon meshes reuse
    /// `PolyMesh.triangleCorners()` unchanged.
    private static func stableTriangleCorners(of mesh: PolyMesh, points: [D3]) -> [Int] {
        guard mesh.faceCount >= 4096, mesh.corners.count != 3 * mesh.faceCount else {
            return mesh.triangleCorners()
        }
        @inline(__always) func sq(_ a: D3, _ b: D3) -> Double {
            let d = a - b
            return (d * d).sum()
        }
        var result: [Int] = []
        result.reserveCapacity(3 * mesh.triangleCount)
        let tieBreak = 5e-3
        for f in 0..<mesh.faceCount {
            let range = mesh.face(f)
            let h0 = range.lowerBound
            let count = range.count
            if count == 3 {
                result.append(h0)
                result.append(h0 + 1)
                result.append(h0 + 2)
                continue
            }
            if count != 4 {
                mesh.triangulate(f, normal: mesh.unitFaceNormal(f), scaleInvariant: true) { result.append($0) }
                continue
            }
            let h1 = h0 + 1, h2 = h0 + 2, h3 = h0 + 3
            let v0 = mesh.corners[h0], v1 = mesh.corners[h1], v2 = mesh.corners[h2], v3 = mesh.corners[h3]
            let p0 = points[v0], p1 = points[v1], p2 = points[v2], p3 = points[v3]
            let rawNormal = QuadMath.unit(QuadMath.cross(p2 - p0, p3 - p1))
            let normal = rawNormal == .zero ? D3(0, 1, 0) : rawNormal
            let c0 = QuadMath.dot(QuadMath.cross(p1 - p0, p2 - p0), normal)
            let c1 = QuadMath.dot(QuadMath.cross(p2 - p0, p3 - p0), normal)
            let c2 = QuadMath.dot(QuadMath.cross(p2 - p1, p3 - p1), normal)
            let c3 = QuadMath.dot(QuadMath.cross(p3 - p1, p0 - p1), normal)
            let acOk = c0 > 0 && c1 > 0
            let bdOk = c2 > 0 && c3 > 0
            let d01 = sq(p0, p1), d12 = sq(p1, p2), d23 = sq(p2, p3), d30 = sq(p3, p0)
            let d02 = sq(p0, p2), d13 = sq(p1, p3)
            let ac = min(c0 / max(d01, d12, d02, 1e-300), c1 / max(d23, d30, d02, 1e-300))
            let bd = min(c2 / max(d12, d23, d13, 1e-300), c3 / max(d30, d01, d13, 1e-300))
            let pickAC: Bool
            if !acOk || !bdOk {
                pickAC = acOk || (!bdOk && ac >= bd)
            } else if abs(ac - bd) <= tieBreak * max(ac, bd) {
                pickAC = (min(v0, v2), max(v0, v2)) < (min(v1, v3), max(v1, v3))
            } else {
                pickAC = ac > bd
            }
            if pickAC {
                result.append(h0); result.append(h1); result.append(h2)
                result.append(h2); result.append(h3); result.append(h0)
            } else {
                result.append(h1); result.append(h2); result.append(h3)
                result.append(h3); result.append(h0); result.append(h1)
            }
        }
        return result
    }
}

public extension PolyMesh {
    /// The parts of a model as one polygon surface, each face numbered by the
    /// part it came from, so a tool that works on the whole surface can give
    /// every part its faces back. One part is welded within a millionth of its
    /// size; several are joined where their positions are equal.
    static func joining(parts meshes: [Mesh]) throws -> PolyMesh {
        guard meshes.count > 1 else {
            guard let only = meshes.first else { throw ModelingError("No meshes to join") }
            return try PolyMesh(only, recoverQuads: false)
        }
        var owner: [Int] = []
        for (part, mesh) in meshes.enumerated() { owner += [Int](repeating: part, count: mesh.indices.count / 3) }
        return try welding(try Mesh.merged(meshes), parts: owner).mesh
    }

    /// The render triangles of each part that has faces, in part order, with
    /// normals split at sharp edges and part borders.
    func partMeshes() throws -> [(part: Int, mesh: Mesh)] {
        let whole = try mesh(), owner = triangleFaces(), known = whole.topology.polygonEdges
        var result: [(part: Int, mesh: Mesh)] = []
        for part in Set(parts).sorted() {
            var map = [UInt32](repeating: .max, count: whole.vertices.count), vertices: [Vertex] = [], indices: [UInt32] = []
            var sides: [UInt8] = []
            for t in 0..<owner.count where parts[owner[t]] == part {
                if let known { sides.append(known[t]) }
                for k in 0..<3 {
                    let v = Int(whole.indices[3 * t + k])
                    if map[v] == .max {
                        map[v] = UInt32(vertices.count)
                        vertices.append(whole.vertices[v])
                    }
                    indices.append(map[v])
                }
            }
            // Which triangle sides are polygon sides goes along, so previews draw the quads.
            result.append((part, Mesh(vertices: vertices, indices: indices, strandColumns: 0, polygonEdges: known == nil ? nil : sides)))
        }
        return result
    }
}
