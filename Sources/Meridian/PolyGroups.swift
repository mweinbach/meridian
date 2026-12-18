import Foundation

/// A selection saved under a name by a `selection` stack entry and recalled by
/// the `named` selector. Vertices are followed by number, so every edit that
/// keeps vertex numbers (moves, cuts, extrusions, bevels, merges, mirrors and
/// the like) carries the group; a face selection also keeps its faces where
/// an edit copies them, and Catmull-Clark passes each face on to its children. Edits that rebuild the mesh from triangles (boolean,
/// decimate, repair) drop saved selections.
public struct PolyGroup: Sendable, Equatable {
    public let name: String
    public let element: PolyElement
    /// The saved vertices; for an edge or face selection, the vertices it uses.
    public internal(set) var vertices: [Bool]
    /// The saved faces of a face selection, while faces can be followed.
    public internal(set) var faces: [Bool]?
}

/// How shading normals weigh the faces around a vertex. `area` weighs each
/// face by its area raised to `weight / 50`, `areaAngle` multiplies that by
/// the corner angle, and `angle` is the corner angle alone, as without it.
public struct PolyNormalWeighting: Codable, Sendable, Equatable {
    public var mode: String
    public var weight: Float
}

extension PolyMesh {
    /// Save a selection under `name`, replacing one of the same name.
    func storing(_ picked: PolySelection, as name: String) throws -> PolyMesh {
        var copy = self
        copy.groups.removeAll { $0.name == name }
        copy.groups.append(PolyGroup(name: name, element: picked.element, vertices: converting(picked, to: .vertex).mask,
                                     faces: picked.element == .face ? picked.mask : nil))
        copy.groups.sort { $0.name < $1.name }
        return copy
    }

    /// The saved selection, as the element it was saved as.
    func recalled(_ name: String) throws -> PolySelection {
        guard let group = groups.first(where: { $0.name == name }) else {
            let known = groups.map(\.name)
            throw ModelingError("No selection named \(name) at this step"
                + (known.isEmpty ? "; save one with a selection entry first, after any boolean, decimate or repair"
                                 : "; saved here: \(known.joined(separator: ", "))"))
        }
        if group.element == .face, let faces = group.faces { return PolySelection(.face, faces) }
        return converting(PolySelection(.vertex, group.vertices), to: group.element)
    }

    /// Weight of corner `h`'s face in its vertex normal.
    func normalWeight(_ h: Int) -> Float {
        guard let weighting = normalWeighting, weighting.mode != "angle" else { return cornerAngle(h) }
        let area = powf(max(faceArea(cornerFaces[h]), 1e-30), weighting.weight / 50)
        return weighting.mode == "areaAngle" ? area * cornerAngle(h) : area
    }
}

extension PolyBuilder {
    /// Saved selections of the mesh being built, following vertex numbers and copied faces.
    func carried(to mesh: PolyMesh, vertexMap: [Int]?) -> [PolyGroup] {
        groups.map { group in
            var vertices = [Bool](repeating: false, count: mesh.vertexCount)
            for (v, on) in group.vertices.enumerated() where on && v < positions.count {
                let w = vertexMap.map { $0[v] } ?? v
                if w >= 0 && w < vertices.count { vertices[w] = true }
            }
            var faces: [Bool]?
            if let saved = group.faces, sources.count == mesh.faceCount {
                faces = sources.map { $0 >= 0 && $0 < saved.count && saved[$0] }
            }
            return PolyGroup(name: group.name, element: group.element, vertices: vertices, faces: faces)
        }
    }
}

/// The saved form of named selections: element indices packed like the rest of the polygons.
struct PolyGroupRecord: Codable {
    let name: String
    let element: PolyElement
    let vertices: String
    let faces: String?

    init(_ group: PolyGroup) {
        name = group.name
        element = group.element
        vertices = PolyMesh.pack(group.vertices.indices.filter { group.vertices[$0] }.map(UInt32.init))
        faces = group.faces.map { mask in PolyMesh.pack(mask.indices.filter { mask[$0] }.map(UInt32.init)) }
    }

    func group(vertexCount: Int, faceCount: Int) throws -> PolyGroup {
        func mask(_ text: String, _ count: Int) throws -> [Bool] {
            guard let values: [UInt32] = PolyMesh.unpack(text), values.allSatisfy({ Int($0) < count }) else {
                throw ModelingError("Base polygons: selection \(name) names elements the mesh does not have")
            }
            var mask = [Bool](repeating: false, count: count)
            for v in values { mask[Int(v)] = true }
            return mask
        }
        guard !name.isEmpty, name.count <= 160 else { throw ModelingError("Base polygons: a selection needs a name of 1...160 characters") }
        return PolyGroup(name: name, element: element, vertices: try mask(vertices, vertexCount),
                         faces: try faces.map { try mask($0, faceCount) })
    }
}

extension PolyMesh {
    /// Saved selections after welding by `map`: a kept vertex is in a group when any vertex merged into it was.
    func mergedGroups(_ map: [Int]) -> [PolyGroup] {
        groups.map { group in
            var vertices = [Bool](repeating: false, count: vertexCount)
            for v in group.vertices.indices where group.vertices[v] { vertices[map[v]] = true }
            return PolyGroup(name: group.name, element: group.element, vertices: vertices, faces: nil)
        }
    }
}
