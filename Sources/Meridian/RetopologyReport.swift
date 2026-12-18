import Foundation

/// What an animator checks on a hand-drawn cage: whether it is all quads, where
/// its poles are, how far it strays from the target and which faces turn against it.
public struct RetopologyReport: Codable, Sendable, Equatable {
    /// An inner vertex where other than four edges meet.
    public struct Pole: Codable, Sendable, Equatable {
        public let vertex: Int
        public let valence: Int
        public let position: V3
    }

    public struct Valence: Codable, Sendable, Equatable {
        public let valence: Int
        public let count: Int
    }

    public var vertices = 0, faces = 0, quads = 0, triangles = 0, ngons = 0
    public var allQuads = true
    /// Faces that are not quads, at most 256, ascending.
    public var notQuads: [Int] = []
    /// Inner vertices with other than four edges, at most 256, ascending.
    public var poles: [Pole] = []
    /// How many inner vertices have each valence other than 4.
    public var poleCounts: [Valence] = []
    /// Open edges, and border vertices with more than three edges.
    public var openEdges = 0, borderPoles = 0
    /// The target and the cage's offset above it, when the shape has a target.
    public var target: String?
    public var offset: Float?
    /// Largest and mean distance from the target's surface, over vertices and face centres. A flat
    /// face sags below a curved target, so its centre counts how closely the cage follows the form.
    public var distance: Float?
    public var meanDistance: Float?
    /// Largest distance of a vertex from the surface, less the offset: 0 when every vertex lies on it.
    public var vertexDistance: Float?
    /// Faces whose normal points against the target's, at most 256, ascending, and how many there are.
    public var flipped: [Int]?
    public var flippedCount: Int?
    /// With symmetry: whether every vertex has its exact mirror image.
    public var symmetric: Bool?

    static let listed = 256
}

extension PolyMesh {
    /// The checks for this cage, measured against a target surface when one is given.
    public func retopologyReport(on surface: RetopologySurface? = nil) -> RetopologyReport {
        var report = RetopologyReport()
        report.vertices = vertexCorners.filter { $0 >= 0 }.count
        report.faces = faceCount
        for f in 0..<faceCount {
            switch face(f).count {
            case 4: report.quads += 1
            case 3: report.triangles += 1
            default: report.ngons += 1
            }
            if face(f).count != 4, report.notQuads.count < RetopologyReport.listed { report.notQuads.append(f) }
        }
        report.allQuads = report.quads == faceCount
        var counts: [Int: Int] = [:]
        for v in 0..<vertexCount where vertexCorners[v] >= 0 {
            let valence = vertexEdges(v).count
            if isBoundary(vertex: v) {
                if valence > 3 { report.borderPoles += 1 }
            } else if valence != 4 {
                counts[valence, default: 0] += 1
                if report.poles.count < RetopologyReport.listed {
                    report.poles.append(RetopologyReport.Pole(vertex: v, valence: valence, position: positions[v]))
                }
            }
        }
        report.poleCounts = counts.keys.sorted().map { RetopologyReport.Valence(valence: $0, count: counts[$0]!) }
        report.openEdges = (0..<edgeCount).filter(isBoundary(edge:)).count
        guard let surface else { return report }
        report.offset = surface.offset
        var largest: Float = 0, sum = 0.0, samples = 0
        func measure(_ p: V3) {
            guard let hit = surface.tree.closest(to: p) else { return }
            largest = max(largest, hit.distance)
            sum += Double(hit.distance)
            samples += 1
        }
        var off: Float = 0
        for v in 0..<vertexCount where vertexCorners[v] >= 0 {
            measure(positions[v])
            if let hit = surface.tree.closest(to: positions[v]) { off = max(off, abs(hit.distance - abs(surface.offset))) }
        }
        var flipped: [Int] = [], flips = 0
        for f in 0..<faceCount {
            let centre = faceCenter(f)
            measure(centre)
            if dot(faceNormal(f), surface.nearest(centre).normal) < 0 {
                flips += 1
                if flipped.count < RetopologyReport.listed { flipped.append(f) }
            }
        }
        report.distance = largest
        report.vertexDistance = off
        report.meanDistance = samples > 0 ? Float(sum / Double(samples)) : 0
        report.flipped = flipped
        report.flippedCount = flips
        if let axis = surface.axis {
            let all = Set(positions.map(PositionKey.init))
            report.symmetric = positions.allSatisfy { p in
                var q = p
                q[axis] = -p[axis]
                return all.contains(PositionKey(q)) || p[axis] == 0
            }
        }
        return report
    }
}

extension Game {
    /// Set a shape's retopology target, or clear it with nil. A shape that does not exist yet is made
    /// as an empty cage of kind `polygons` to draw on. Every vertex of the cage moves onto the target.
    public func setRetopologyTarget(_ target: RetopologyTarget?, of key: String) throws {
        try target?.validate()
        var recipe: ShapeRecipe
        if let found = assets.shapes[key] { recipe = found }
        else {
            guard target != nil else { throw ModelingError("No shape named \(key)") }
            guard !key.isEmpty, key != "cube", key != "sphere", assets.meshes[key] == nil, assets.models[key] == nil,
                  assets.textures[key] == nil, assets.grooms[key] == nil else {
                throw ModelingError("An asset named \(key) already exists and is not a shape")
            }
            recipe = ShapeRecipe(kind: "polygons")
            recipe.base = try PolyMesh(positions: [], faces: [])
        }
        guard recipe.kind != "hair" else { throw ModelingError("Hair cannot carry a retopology target") }
        recipe.retopology = target
        try modelShape(recipe, as: key)
    }

    /// The prepared surface of a shape's retopology target, or nil when it has none.
    public func retopologySurface(of key: String) throws -> RetopologySurface? {
        guard let recipe = assets.shapes[key] else { throw ModelingError("No shape named \(key)") }
        guard recipe.retopology != nil else { return nil }
        return try assets.shapeInputs(recipe).retopologySurface()
    }

    /// The checks for a shape's cage, against its retopology target when it has one.
    public func retopologyReport(_ key: String) throws -> RetopologyReport {
        let mesh = try shapePolygons(key)
        var report = mesh.retopologyReport(on: try retopologySurface(of: key))
        report.target = assets.shapes[key]?.retopology?.target
        return report
    }
}
