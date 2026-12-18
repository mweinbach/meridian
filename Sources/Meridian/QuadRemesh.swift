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
    /// "x", "y" or "z": keep the positive side of that plane through the object's origin and mirror it.
    public var symmetry: String?
    public var guides: [QuadRemeshGuide] = []
    /// Per vertex of the source, 0.1...10: how many times finer than elsewhere the quads are there. Empty for even.
    public var density: [Float] = []

    public init(quads: Int? = nil, edgeLength: Float? = nil, adaptive: Float = 0, sharp: Bool = true,
                sharpAngle: Float = 40 * .pi / 180, symmetry: String? = nil, guides: [QuadRemeshGuide] = [], density: [Float] = []) {
        (self.quads, self.edgeLength, self.adaptive, self.sharp) = (quads, edgeLength, adaptive, sharp)
        (self.sharpAngle, self.symmetry, self.guides, self.density) = (sharpAngle, symmetry, guides, density)
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case quads, edgeLength, adaptive, sharp, sharpAngle, symmetry, guides, density }

    public init(from decoder: Decoder) throws {
        try StrictKeys.check(decoder, CodingKeys.allCases.map(\.rawValue), in: "quad remesh options")
        let c = try decoder.container(keyedBy: CodingKeys.self)
        quads = try c.decodeIfPresent(Int.self, forKey: .quads)
        edgeLength = try c.decodeIfPresent(Float.self, forKey: .edgeLength)
        adaptive = try c.decodeIfPresent(Float.self, forKey: .adaptive) ?? 0
        sharp = try c.decodeIfPresent(Bool.self, forKey: .sharp) ?? true
        sharpAngle = try c.decodeIfPresent(Float.self, forKey: .sharpAngle) ?? 40 * .pi / 180
        symmetry = try c.decodeIfPresent(String.self, forKey: .symmetry)
        guides = try c.decodeIfPresent([QuadRemeshGuide].self, forKey: .guides) ?? []
        density = try c.decodeIfPresent([Float].self, forKey: .density) ?? []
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
        if !guides.isEmpty { try c.encode(guides, forKey: .guides) }
        if !density.isEmpty { try c.encode(density, forKey: .density) }
    }

    public static let quadRange = 6...QuadRemesher.maximumQuads
    public static let guideLimit = 256, guidePointLimit = 4096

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
    /// UVs are not carried; unwrap the result when it needs them.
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
        var input = try QuadRemeshInput(self, options: options, axis: axis)
        var report = QuadRemeshReport()
        let built = try input.run(options: options, threads: max(1, threads), report: &report)
        let mesh = try assemble(built, input: input, axis: axis)
        measure(mesh, built: built, input: input, axis: axis, threads: max(1, threads), report: &report)
        return (mesh, report)
    }

    /// Faces of every shell as one mesh in object space, mirrored when symmetric.
    private func assemble(_ built: QuadRemeshInput.Built, input: QuadRemeshInput, axis: Int?) throws -> PolyMesh {
        var points = built.position.map { V3($0 * input.scale + input.center) }
        var mirror = Array(points.indices)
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
        if Set(parts).count > 1 {
            let tree = SurfaceTree(self)
            for (f, face) in built.faces.enumerated() {
                let center = face.reduce(V3.zero) { $0 + points[$1] } / Float(face.count)
                if let hit = tree.closest(to: center) { part[f] = parts[Int(tree.faces[hit.triangle])] }
            }
        }
        var builder = PolyBuilder(positions: points)
        for (f, face) in built.faces.enumerated() {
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
                         report: inout QuadRemeshReport) {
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
        let source = SurfaceTree(self)
        let probes: [(point: V3, normal: V3)] = built.position.indices.map { (mesh.positions[$0], .zero) } + built.faces.indices.map {
            let own = axis == nil ? $0 : 2 * $0
            return (mesh.faceCenter(own), mesh.faceNormal(own))
        }
        let block = 256
        let near = formParallelMap((probes.count + block - 1) / block, threads: threads) { job -> (Float, Int) in
            var far: Float = 0, flipped = 0
            for i in job * block..<min(probes.count, (job + 1) * block) {
                guard let hit = source.closest(to: probes[i].point) else { continue }
                far = max(far, hit.distance)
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

/// The source of a quad retopology as plain triangles in the remesher's own
/// coordinates: centered, scaled to a unit size, cut at the mirror plane.
struct QuadRemeshInput {
    /// The quads of every shell, numbered together, still in the remesher's coordinates.
    struct Built {
        var position: [D3] = []
        var faces: [[Int]] = []
        /// Edges to mark sharp, as vertex pairs.
        var sharp: [(Int, Int)] = []
        /// Vertices of the open border that lies on the mirror plane.
        var onPlane: [Bool] = []
    }

    var position: [D3]
    var corner: [Int32]
    /// Per half-edge: a marked sharp edge or a part border of the source.
    var marked: [Bool]
    /// Per vertex, how many times coarser than elsewhere the quads are.
    var size: [Double]
    let center: D3
    let scale: Double
    let axis: Int?
    /// Points of the kept source, for measuring how far the result strays.
    var keptSamples: [D3] = []

    init(_ mesh: PolyMesh, options: QuadRemeshOptions, axis: Int?) throws {
        let (low, high) = mesh.bounds
        var middle = (D3(low) + D3(high)) / 2
        if let axis { middle[axis] = 0 }
        var reach = 0.0
        for p in mesh.positions { reach = max(reach, QuadMath.length(D3(p) - middle)) }
        guard reach > 0 else { throw ModelingError("The surface to retopologize has no size") }
        (center, scale, self.axis) = (middle, reach, axis)
        position = mesh.positions.map { (D3($0) - middle) / reach }
        size = options.density.isEmpty ? [Double](repeating: 1, count: mesh.vertexCount) : options.density.map { 1 / Double($0) }
        let triangles = mesh.triangleCorners()
        corner = triangles.map { Int32(mesh.corners[$0]) }
        marked = [Bool](repeating: false, count: triangles.count)
        for i in triangles.indices {
            let h = triangles[i]
            guard mesh.next(h) == triangles[i % 3 == 2 ? i - 2 : i + 1] else { continue }
            let other = mesh.twins[h]
            marked[i] = mesh.sharp[mesh.edges[h]] || (other >= 0 && mesh.parts[mesh.cornerFaces[h]] != mesh.parts[mesh.cornerFaces[other]])
        }
        // Imports that mark every edge sharp say nothing about where the creases are.
        if 4 * marked.filter({ $0 }).count > marked.count { marked = [Bool](repeating: false, count: marked.count) }
        joinShortEdges()
        if let axis { clip(axis) }
    }

    /// Join the two ends of every edge shorter than a millionth of the surface's size and drop the triangles that
    /// close up. Booleans and imports leave such pairs of points, with slivers between them that have no direction.
    private mutating func joinShortEdges() {
        var stands = Array(0..<position.count), joined = false
        func root(_ v: Int) -> Int {
            var v = v
            while stands[v] != v { v = stands[v] }
            return v
        }
        for h in corner.indices {
            let a = root(Int(corner[h])), b = root(Int(corner[QuadSurface.next(h)]))
            guard a != b, QuadMath.length(position[a] - position[b]) < 1e-6 else { continue }
            stands[max(a, b)] = min(a, b)
            joined = true
        }
        guard joined else { return }
        var corners: [Int32] = [], marks: [Bool] = []
        for t in 0..<corner.count / 3 {
            let kept = (0..<3).map { Int32(root(Int(corner[3 * t + $0]))) }
            guard kept[0] != kept[1], kept[1] != kept[2], kept[2] != kept[0] else { continue }
            corners += kept
            marks += marked[3 * t..<3 * t + 3]
        }
        (corner, marked) = (corners, marks)
    }

    /// Keep what lies on the positive side of the plane, cutting the triangles that cross it.
    private mutating func clip(_ axis: Int) {
        for v in position.indices where abs(position[v][axis]) < 1e-9 { position[v][axis] = 0 }
        var cuts: [EdgeKey: Int32] = [:], corners: [Int32] = [], marks: [Bool] = []
        for t in 0..<corner.count / 3 {
            var ring: [(vertex: Int32, mark: Bool)] = []
            for i in 0..<3 {
                let h = 3 * t + i, a = Int(corner[h]), b = Int(corner[QuadSurface.next(h)])
                let da = position[a][axis], db = position[b][axis]
                if da >= 0 { ring.append((Int32(a), marked[h])) }
                guard da * db < 0 else { continue }
                var cut = cuts[EdgeKey(a, b)]
                if cut == nil {
                    // From the lower index to the higher, so both sides of the edge get the same point.
                    let (first, second) = a < b ? (a, b) : (b, a)
                    let s = position[first][axis] / (position[first][axis] - position[second][axis])
                    var p = position[first] + (position[second] - position[first]) * s
                    p[axis] = 0
                    cut = Int32(position.count)
                    position.append(p)
                    size.append(size[first] + (size[second] - size[first]) * s)
                    cuts[EdgeKey(a, b)] = cut
                }
                ring.append((cut!, da < 0 && marked[h]))
            }
            guard ring.count >= 3, ring.contains(where: { position[Int($0.vertex)][axis] > 0 }) else { continue }
            for j in 1..<(ring.count - 1) {
                corners += [ring[0].vertex, ring[j].vertex, ring[j + 1].vertex]
                marks += [j == 1 && ring[0].mark, ring[j].mark, j + 1 == ring.count - 1 && ring[j + 1].mark]
            }
        }
        (corner, marked) = (corners, marks)
    }

    /// Close border loops shorter than `limit` around with a fan about their middle.
    /// Loops on the mirror plane stay open: the other half closes them.
    private mutating func fillHoles(shorterThan limit: Double, area: Double) -> Int {
        let twin = QuadSurface.twins(corner, vertices: position.count)
        var leaving = [Int32](repeating: -1, count: position.count), tangled = [Bool](repeating: false, count: position.count)
        for h in corner.indices where twin[h] < 0 {
            let v = Int(corner[h])
            if leaving[v] >= 0 { tangled[v] = true }
            leaving[v] = Int32(h)
        }
        var seen = [Bool](repeating: false, count: corner.count), filled = 0
        for start in corner.indices where twin[start] < 0 && !seen[start] {
            var loop: [Int] = [], h = start, simple = true
            while !seen[h] {
                seen[h] = true
                loop.append(h)
                let v = Int(corner[QuadSurface.next(h)])
                if tangled[v] || leaving[v] < 0 { simple = false }
                guard leaving[v] >= 0 else { break }
                h = Int(leaving[v])
            }
            guard simple, h == start, loop.count >= 3 else { continue }
            var around = 0.0, middle = D3.zero, coarse = 0.0
            for h in loop {
                let a = position[Int(corner[h])]
                around += QuadMath.length(position[Int(corner[QuadSurface.next(h)])] - a)
                middle += a
                coarse += size[Int(corner[h])]
            }
            guard around < limit, around * around / (4 * .pi) < 0.02 * area else { continue }
            if let axis, loop.allSatisfy({ position[Int(corner[$0])][axis] == 0 }) { continue }
            let hub = Int32(position.count)
            position.append(middle / Double(loop.count))
            size.append(coarse / Double(loop.count))
            for h in loop {
                corner += [corner[QuadSurface.next(h)], corner[h], hub]
                marked += [false, false, false]
            }
            filled += 1
        }
        return filled
    }

    /// Give every fan of triangles around a vertex its own vertex, so that none is a pinch point.
    private mutating func separateFans() {
        let twin = QuadSurface.twins(corner, vertices: position.count)
        var done = [Bool](repeating: false, count: corner.count), taken = [Bool](repeating: false, count: position.count)
        for seed in corner.indices where !done[seed] {
            let v = Int(corner[seed])
            var fan = [seed], h = seed
            // Counterclockwise to the border or back to the start, then the other way if a border stopped it.
            while true {
                let g = Int(twin[QuadSurface.prev(h)])
                if g < 0 || g == seed { h = g; break }
                fan.append(g)
                h = g
            }
            if h < 0 {
                h = seed
                while twin[h] >= 0 {
                    h = QuadSurface.next(Int(twin[h]))
                    fan.append(h)
                }
            }
            for h in fan { done[h] = true }
            if taken[v] {
                for h in fan { corner[h] = Int32(position.count) }
                position.append(position[v])
                size.append(size[v])
            }
            taken[v] = true
        }
    }

    /// Remesh shell by shell and number the results together.
    mutating func run(options: QuadRemeshOptions, threads: Int, report: inout QuadRemeshReport) throws -> Built {
        var area = 0.0
        for t in 0..<corner.count / 3 {
            let a = position[Int(corner[3 * t])], b = position[Int(corner[3 * t + 1])], c = position[Int(corner[3 * t + 2])]
            area += QuadMath.length(QuadMath.cross(b - a, c - a)) / 2
        }
        guard area > 0 else {
            throw ModelingError(axis == nil ? "The surface to retopologize has no area" : "Nothing lies on the positive side of the symmetry plane")
        }
        // With a mirror plane each half carries half the quads.
        let edge = options.quads.map { (area / (Double($0) / (axis == nil ? 1 : 2))).squareRoot() } ?? Double(options.edgeLength!) / scale
        guard area / (edge * edge) <= Double(QuadRemesher.maximumQuads) * (axis == nil ? 1 : 0.5) else {
            throw ModelingError("edgeLength \(options.edgeLength ?? 0) asks for about \(Int(area / (edge * edge)) * (axis == nil ? 1 : 2)) quads; "
                + "at most \(QuadRemesher.maximumQuads) are built")
        }
        report.filledHoles = fillHoles(shorterThan: 4 * edge, area: area)
        separateFans()

        // Closed shells that are inside out are turned for the work and turned back at the end.
        var whole = QuadSurface(position: position, corner: corner, size: size)
        var turned: [Bool] = []
        for shell in whole.shells() {
            var volume = 0.0, closed = true
            for t in shell {
                let h = 3 * Int(t)
                if whole.twin[h] < 0 || whole.twin[h + 1] < 0 || whole.twin[h + 2] < 0 { closed = false }
                volume += QuadMath.dot(position[Int(corner[h])], QuadMath.cross(position[Int(corner[h + 1])], position[Int(corner[h + 2])]))
            }
            turned.append(closed && volume < 0)
            guard closed && volume < 0 else { continue }
            for t in shell {
                let h = 3 * Int(t)
                corner.swapAt(h + 1, h + 2)
                marked.swapAt(h, h + 2)
            }
        }
        if turned.contains(true) { whole = QuadSurface(position: position, corner: corner, size: size) }
        if options.sharp { whole.markCreases(angle: Double(options.sharpAngle), marked: marked, shortest: 1.5 * edge) }

        let guides = options.guides.filter { $0.strength > 0 }.map { guide in
            QuadGuide(points: guide.points.map { point in
                var p = (D3(point) - center) / scale
                if let axis { p[axis] = abs(p[axis]) }
                return p
            }, strength: Double(guide.strength))
        }
        var built = Built()
        for (index, list) in whole.shells().enumerated() {
            let shell = whole.extracting(list)
            let own = (0..<shell.triangleCount).reduce(0) { $0 + shell.area($1) }, wanted = own / (edge * edge)
            guard wanted >= 2 else {
                report.droppedShells += 1
                continue
            }
            report.shells += 1
            for v in 0..<shell.vertexCount { keptSamples.append(shell.position[v]) }
            for t in 0..<shell.triangleCount {
                keptSamples.append((0..<3).reduce(D3.zero) { $0 + shell.position[Int(shell.corner[3 * t + $1])] } / 3)
            }
            // A piece too small for the edge length still gets the fewest quads that close it.
            let least = axis == nil ? 6 : 3
            let plan = QuadPlan(quads: options.quads == nil && wanted >= Double(least) ? nil : max(least, Int(wanted.rounded())), edge: edge,
                                adaptive: Double(options.adaptive), guides: guides, threads: threads)
            let outcome = try Self.attempt(shell, plan, number: index)
            report.repairedFaces += outcome.repaired
            let base = built.position.count
            built.position += outcome.position
            built.onPlane += [Bool](repeating: false, count: outcome.position.count)
            for (f, quad) in outcome.faces.enumerated() {
                let face = (0..<(quad[3] < 0 ? 3 : 4)).map { base + Int(quad[$0]) }
                for k in face.indices {
                    let a = face[k], b = face[(k + 1) % face.count], line = outcome.lines[f] >> UInt8(k)
                    if line & 17 == 1 { built.sharp.append((a, b)) }
                    if let axis, line & 16 != 0, abs(built.position[a][axis]) < 1e-6, abs(built.position[b][axis]) < 1e-6 {
                        (built.onPlane[a], built.onPlane[b]) = (true, true)
                    }
                }
                built.faces.append(turned[index] ? face.reversed() : face)
            }
        }
        guard !built.faces.isEmpty else { throw ModelingError("Every piece of the surface is smaller than two quads of that size") }
        return built
    }

    /// One shell, with second tries: a grid that would not close, or closed badly,
    /// is laid out again without its creases, then with a few more quads.
    private static func attempt(_ shell: QuadSurface, _ plan: QuadPlan, number: Int) throws -> QuadOutcome {
        var plain = shell
        plain.feature = plain.twin.map { $0 < 0 }
        plain.refreshOutgoing()
        let creased = shell.feature != plain.feature
        var best: QuadOutcome?, failure = ""
        for step in 0..<3 where step == 0 || best == nil || best!.repaired > max(8, best!.faces.count / 100) {
            if step == 1 && !creased { continue }
            var trial = plan
            if step == 2 {
                trial.quads = plan.quads.map { $0 + max(2, $0 / 8) }
                trial.edge = plan.edge / 1.06
            }
            do {
                let outcome = try QuadRemesher.run(step == 0 ? shell : plain, plan: trial)
                guard clean(outcome) else {
                    failure = "its quads did not close"
                    continue
                }
                if best == nil || outcome.repaired < best!.repaired { best = outcome }
            } catch let error as ModelingError { failure = error.description }
        }
        guard let best else { throw ModelingError("Piece \(number) of the surface could not be laid out in quads: \(failure). Try another quad count") }
        return best
    }

    /// Whether no side is used twice the same way and no face touches a vertex twice.
    private static func clean(_ outcome: QuadOutcome) -> Bool {
        guard !outcome.faces.isEmpty else { return false }
        var used = Set<SIMD2<Int32>>()
        for quad in outcome.faces {
            let count = quad[3] < 0 ? 3 : 4
            for k in 0..<count {
                let a = quad[k], b = quad[(k + 1) % count]
                if a == b || !used.insert(SIMD2(a, b)).inserted { return false }
            }
            if count == 4, quad[0] == quad[2] || quad[1] == quad[3] { return false }
        }
        return true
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
        let whole = try mesh(), owner = triangleFaces()
        var result: [(part: Int, mesh: Mesh)] = []
        for part in Set(parts).sorted() {
            var map = [UInt32](repeating: .max, count: whole.vertices.count), vertices: [Vertex] = [], indices: [UInt32] = []
            for t in 0..<owner.count where parts[owner[t]] == part {
                for k in 0..<3 {
                    let v = Int(whole.indices[3 * t + k])
                    if map[v] == .max {
                        map[v] = UInt32(vertices.count)
                        vertices.append(whole.vertices[v])
                    }
                    indices.append(map[v])
                }
            }
            result.append((part, Mesh(vertices: vertices, indices: indices)))
        }
        return result
    }
}
