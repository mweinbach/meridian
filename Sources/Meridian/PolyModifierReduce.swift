import Foundation

extension PolyEdit {
    var repairOptions: MeshRepairOptions {
        MeshRepairOptions(weldDistance: amount ?? 0, orient: modifier.orient ?? true, maximumHoleEdges: count ?? 4096)
    }
}

extension PolyMesh {
    /// Quadric decimation of the triangulated surface. Parts ride along in
    /// a spare vertex channel, so part borders are features that never
    /// collapse across; UV seams, sharp edges, creases and marked seams are
    /// tracked along collapses and restored on surviving edges. Flat
    /// same-part regions merge back into polygons afterwards. With `quads`,
    /// triangle pairs on curved regions join as `trisToQuads` would join them
    /// by default. Off by default, so stacks saved without it rebuild as before.
    /// Triangulation uses the scale-invariant rules booleans use, so the same
    /// shape decimates alike at any size.
    func decimating(_ edit: PolyEdit) throws -> PolyMesh {
        let render = try renderMesh(scaleInvariant: true), owner = triangleFaces()
        var vertices = render.vertices
        for t in owner.indices {
            for i in 0..<3 { vertices[Int(render.indices[3 * t + i])].liquid.x = Int16(truncatingIfNeeded: parts[owner[t]]) }
        }
        let target: Int? = edit.modifier.ratio.map { Int((Double(triangleCount) * Double($0)).rounded(.down)) } ?? edit.count
        let options = MeshDecimateOptions(targetTriangles: target, maximumError: edit.amount,
                                          sharpAngle: edit.angle.map { $0 * 180 / .pi }, lockBoundaries: edit.modifier.lock ?? false)
        let source = Mesh(vertices: vertices, indices: render.indices)
        var inputMarks: [(UInt32, UInt32, EdgeFlags)] = []
        if sharp.contains(true) || creases.contains(where: { $0 > 0 }) || seams.contains(true) {
            let tc = triangleCorners(scaleInvariant: true)
            var renderVertex = [UInt32](repeating: .max, count: vertexCount)
            for k in tc.indices {
                let v = corners[tc[k]]
                if renderVertex[v] == .max { renderVertex[v] = render.indices[k] }
            }
            for e in 0..<edgeCount {
                let flags = edgeFlags(e)
                guard !flags.isPlain else { continue }
                let (a, b) = edgeVertices(e)
                if renderVertex[a] != .max && renderVertex[b] != .max {
                    inputMarks.append((renderVertex[a], renderVertex[b], flags))
                }
            }
        }
        let (reduced, keptMarks) = inputMarks.isEmpty
            ? (try source.decimated(options).mesh, [(Int, Int, EdgeFlags)]())
            : try source.decimatedWithMarks(options, marks: inputMarks)
        let part = (0..<reduced.indices.count / 3).map { Int(UInt16(bitPattern: reduced.vertices[Int(reduced.indices[3 * $0])].liquid.x)) }
        let welded = try Self.welding(reduced, parts: part, marks: keptMarks, sharpFromNormals: false).mesh
        let merged = try welded.dissolvingLimited([Bool](repeating: true, count: welded.faceCount), angle: 1e-3)
        guard edit.modifier.quads == true else { return merged }
        let all = [Bool](repeating: true, count: merged.faceCount)
        return try merged.joining(merged.quadPairs(in: all, maximumAngle: PolyEdit.quadAngle, requireDiagonal: false))
    }

    /// The polygon form of `repairMesh` for a later stack step: weld
    /// vertices within `amount`, dropping collapsed and cancelling faces,
    /// close boundary loops of at most `count` edges and wind shells outward.
    /// As the first step it runs on the source triangles instead.
    func repairing(_ edit: PolyEdit) throws -> PolyMesh {
        var mesh = self
        if let distance = edit.amount, distance > 0 {
            mesh = try remapped(weldMap([Bool](repeating: true, count: vertexCount), threshold: distance), positions: positions)
        }
        let limit = edit.count ?? 4096
        if limit > 0 { mesh = try mesh.filling(loops: mesh.boundaryLoops().filter { $0.count <= limit }) }
        if edit.modifier.orient != false { mesh = try mesh.orientingShells([Bool](repeating: true, count: mesh.faceCount), inward: false) }
        return mesh
    }

    /// Lay out new UVs with the mesh unwrapper. Seams come from the edge
    /// selection, from `seams` vertex pairs, from edges marked as seams (which
    /// make `seams` the default method) and from the method. A polygon
    /// split between charts becomes triangles; every other face keeps its
    /// corners and only takes new texture coordinates.
    func unwrapping(_ edit: PolyEdit, seams chosen: [Bool]?) throws -> PolyMesh {
        let marked = self.seams.contains(true)
        guard let method = MeshUnwrapOptions.Method(rawValue: edit.mode ?? (marked ? "seams" : "charts")) else {
            throw ModelingError("Unknown unwrap mode")
        }
        let tc = triangleCorners()
        let mesh = Mesh(vertices: positions.map { Vertex(position: $0, normal: V3(0, 1, 0), uv: .zero) },
                        indices: tc.map { UInt32(corners[$0]) })
        var seams: [SIMD2<UInt32>] = []
        for e in 0..<edgeCount where chosen?[e] == true || self.seams[e] {
            let (a, b) = edgeVertices(e)
            seams.append(SIMD2(UInt32(a), UInt32(b)))
        }
        for pair in edit.modifier.seams ?? [] {
            guard pair.allSatisfy({ $0 < vertexCount }) else {
                throw ModelingError("Seam \(pair) names a vertex outside 0..<\(vertexCount)")
            }
            seams.append(SIMD2(UInt32(pair[0]), UInt32(pair[1])))
        }
        let options = MeshUnwrapOptions(method: method, seams: seams, angle: (edit.angle ?? .pi / 3) * 180 / .pi,
                                        maximumStretch: edit.modifier.stretch ?? 1.15, relaxIterations: edit.count ?? 0,
                                        resolution: edit.modifier.resolution ?? 1024, margin: edit.modifier.margin ?? 4)
        let laid = try mesh.uvUnwrapped(options).mesh
        var fresh = [V2?](repeating: nil, count: cornerCount), split = [Bool](repeating: false, count: faceCount)
        for k in tc.indices {
            let uv = laid.vertices[Int(laid.indices[k])].uv
            if let known = fresh[tc[k]], known != uv { split[cornerFaces[tc[k]]] = true }
            fresh[tc[k]] = fresh[tc[k]] ?? uv
        }
        var builder = PolyBuilder(self)
        var k = 0
        for f in 0..<faceCount {
            let n = face(f).count - 2
            if split[f] {
                for t in 0..<n {
                    let tri = (0..<3).map { k + 3 * t + $0 }
                    builder.face(tri.map { corners[tc[$0]] }, tri.map { laid.vertices[Int(laid.indices[$0])].uv }, part: parts[f])
                }
            } else {
                builder.face(faceVertices(f), face(f).map { fresh[$0]! }, part: parts[f])
            }
            k += 3 * n
        }
        return try builder.build(keepingUnused: true)
    }
}
