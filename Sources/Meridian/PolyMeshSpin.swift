import Foundation

extension PolyMesh {
    /// Revolve selected vertices, open edges, or faces (or the whole mesh when `select` is `nil`)
    /// around a non-zero axis through `pivot`. Supports `duplicate` (radial copy without connecting
    /// walls) and `autoMerge` with `mergeDistance` (defaulting to `true` when `|angle|` is within
    /// `1e-5` of `2*pi`, welding coincident start/end vertices and dropping internal duplicate caps).
    /// When none of the extended options are used and the selection is faces or edges, callers keep
    /// the legacy `sweeping` path for bit-identity.
    func spinning(_ picked: PolySelection, _ edit: PolyEdit) throws -> PolyMesh {
        let axis = try spinAxis(of: edit)
        let pivot = edit.pivot ?? .zero
        let angle = edit.modifier.sweep ?? edit.angle ?? (2 * Float.pi)
        guard angle.isFinite, angle != 0, abs(angle) <= 2 * Float.pi + 1e-5 else {
            throw ModelingError("spin angle must be non-zero and within ±2π radians")
        }
        let steps = edit.modifier.steps ?? edit.count ?? 12
        guard (1...256).contains(steps) else {
            throw ModelingError("spin steps must be within 1...256")
        }
        let mergeDistance = edit.modifier.mergeDistance ?? 1e-5
        guard mergeDistance.isFinite, (0...1e6).contains(mergeDistance) else {
            throw ModelingError("spin mergeDistance must be within 0...1000000")
        }
        let duplicate = edit.modifier.duplicate == true
        let isFullTurn = abs(abs(angle) - 2 * Float.pi) <= 1e-5
        let autoMerge = edit.modifier.autoMerge ?? isFullTurn

        let faceMask: [Bool]
        let edgeMask: [Bool]?
        switch picked.element {
        case .face:
            faceMask = picked.mask
            edgeMask = nil
        case .edge:
            faceMask = [Bool](repeating: false, count: faceCount)
            edgeMask = picked.mask
        case .vertex:
            let facesFromVerts = converting(picked, to: .face).mask
            if facesFromVerts.contains(true) {
                faceMask = facesFromVerts
                edgeMask = nil
            } else {
                let edgesFromVerts = converting(picked, to: .edge).mask
                guard edgesFromVerts.contains(true) else {
                    throw ModelingError("spin needs selected faces, open edges, or connected vertices")
                }
                faceMask = [Bool](repeating: false, count: faceCount)
                edgeMask = edgesFromVerts
            }
        }

        if duplicate {
            guard edgeMask == nil else {
                throw ModelingError("spin with duplicate requires selected faces or a whole mesh")
            }
            return try spinDuplicate(faces: faceMask, axis: axis, pivot: pivot, angle: angle,
                                     steps: steps, isFullTurn: isFullTurn, autoMerge: autoMerge,
                                     mergeDistance: mergeDistance)
        }

        if let edgeMask {
            return try spinEdges(edgeMask, axis: axis, pivot: pivot, angle: angle, steps: steps,
                                 autoMerge: autoMerge, mergeDistance: mergeDistance)
        }

        return try spinFaces(faceMask, axis: axis, pivot: pivot, angle: angle, steps: steps,
                             autoMerge: autoMerge, mergeDistance: mergeDistance)
    }

    private func spinAxis(of edit: PolyEdit) throws -> V3 {
        if let n = edit.normal {
            guard length(n) > 0 else { throw ModelingError("spin axis must not be zero") }
            return normalized(n)
        }
        if let label = edit.axis {
            switch label {
            case "x": return V3(1, 0, 0)
            case "y": return V3(0, 1, 0)
            case "z": return V3(0, 0, 1)
            default: throw ModelingError("spin axis must be x, y, z, or a non-zero normal vector")
            }
        }
        return V3(0, 1, 0)
    }

    private func spinDuplicate(faces chosen: [Bool], axis: V3, pivot: V3, angle: Float, steps: Int,
                               isFullTurn: Bool, autoMerge: Bool, mergeDistance: Float) throws -> PolyMesh {
        guard chosen.contains(true) else { throw ModelingError("spin needs selected faces or open edges") }
        var builder = PolyBuilder(self, faces: true)
        var pickedVerts = [Bool](repeating: false, count: vertexCount)
        for f in 0..<faceCount where chosen[f] {
            for v in faceVertices(f) { pickedVerts[v] = true }
        }
        let sourceVerts = (0..<vertexCount).filter { pickedVerts[$0] }
        let copyCount = isFullTurn ? max(0, steps - 1) : steps
        for k in 1...max(1, copyCount) where k <= copyCount {
            let theta = angle * Float(k) / Float(steps)
            var map = [Int](repeating: -1, count: vertexCount)
            for v in sourceVerts {
                let p = pivot + rotate(positions[v] - pivot, about: axis, angle: theta)
                map[v] = builder.vertex(p)
            }
            for e in 0..<edgeCount {
                let (a, b) = edgeVertices(e)
                if map[a] >= 0 && map[b] >= 0 { builder.inherit(a, b, to: map[a], map[b]) }
            }
            for f in 0..<faceCount where chosen[f] {
                builder.copy(f, of: self) { map[$0] }
            }
        }
        var result = try builder.build(keepingUnused: true)
        if autoMerge && mergeDistance > 0 {
            let all = [Bool](repeating: true, count: result.vertexCount)
            result = try result.remapped(result.weldMap(all, threshold: mergeDistance), positions: result.positions)
        }
        return result
    }

    private func spinFaces(_ chosen: [Bool], axis: V3, pivot: V3, angle: Float, steps: Int,
                           autoMerge: Bool, mergeDistance: Float) throws -> PolyMesh {
        let region = regions(chosen, individual: false)
        guard region.contains(where: { $0 >= 0 }) else {
            throw ModelingError("spin needs selected faces or open edges")
        }
        let isFullTurn = abs(abs(angle) - 2 * Float.pi) <= 1e-5
        let closeLoop = isFullTurn && autoMerge
        if closeLoop, let f = (0..<faceCount).first(where: {
            region[$0] >= 0 && face($0).contains { isRegionBorder($0, region) && twins[$0] >= 0 }
        }) {
            throw ModelingError("A full spin meets the faces around region \(region[f]); sweep a separate profile, or set autoMerge false")
        }
        let n = vertexCount
        let regionCount = (region.max() ?? 0) + 1
        let poleTol = max(mergeDistance, 1e-6)
        func stepPoint(_ p: V3, _ k: Int) -> V3 {
            pivot + rotate(p - pivot, about: axis, angle: angle * Float(k) / Float(steps))
        }
        var sheet = [Bool](repeating: true, count: regionCount)
        var lead = [Float](repeating: 0, count: regionCount)
        for f in 0..<faceCount where region[f] >= 0 {
            let r = region[f], normal = faceArea(vector: f)
            if face(f).contains(where: { twins[$0] >= 0 && region[cornerFaces[twins[$0]]] < 0 }) { sheet[r] = false }
            for v in faceVertices(f) { lead[r] += dot(stepPoint(positions[v], 1) - positions[v], normal) }
        }
        let flip = (0..<regionCount).map { sheet[$0] && lead[$0] < 0 }
        var builder = PolyBuilder(self)
        var ring: [Int: [Int]] = [:]
        var travel: [Int: [Float]] = [:]
        func rings(_ r: Int, _ v: Int) -> [Int] {
            if let known = ring[r * n + v] { return known }
            let basePos = positions[v]
            let radial = basePos - pivot - axis * dot(basePos - pivot, axis)
            let onAxis = length(radial) <= poleTol * max(1, length(basePos - pivot))
            var ids = [v], walked: [Float] = [0], last = basePos
            for k in 1...steps {
                let p = stepPoint(basePos, k)
                walked.append(walked[k - 1] + length(p - last))
                last = p
                if onAxis {
                    ids.append(v)
                } else if closeLoop && k == steps && length(p - basePos) <= poleTol * max(1, length(basePos - pivot)) {
                    ids.append(v)
                } else {
                    ids.append(builder.vertex(p))
                }
            }
            ring[r * n + v] = ids
            travel[r * n + v] = walked
            return ids
        }
        func emit(_ vs: [Int], _ cs: [V2], part: Int, region r: Int) {
            let rawV = flip[r] ? Array(vs.reversed()) : vs
            let rawC = flip[r] ? Array(cs.reversed()) : cs
            var v2: [Int] = [], c2: [V2] = []
            for (v, c) in zip(rawV, rawC) where v2.last != v {
                v2.append(v); c2.append(c)
            }
            if v2.count > 1 && v2.first == v2.last { v2.removeLast(); c2.removeLast() }
            if v2.count >= 3 && Set(v2).count == v2.count { builder.face(v2, c2, part: part) }
        }
        var moved = [Bool](repeating: false, count: n)
        for f in 0..<faceCount where region[f] >= 0 {
            for h in face(f) where sheet[region[f]] || isRegionBorder(h, region) {
                _ = rings(region[f], corners[h])
                _ = rings(region[f], target(h))
            }
        }
        for f in 0..<faceCount {
            let r = region[f]
            guard r >= 0 else { builder.copy(f, of: self); continue }
            for h in face(f) where isRegionBorder(h, region) {
                let a = corners[h], b = target(h), ra = rings(r, a), rb = rings(r, b)
                let ua = uvs[h], ub = uvs[next(h)], d = ub - ua, span = length(positions[b] - positions[a])
                let lift = span > 0 ? V2(d.y, -d.x) / span : .zero
                let ta = travel[r * n + a]!, tb = travel[r * n + b]!
                for k in 1...steps {
                    emit([ra[k - 1], rb[k - 1], rb[k], ra[k]],
                         [ua + lift * ta[k - 1], ub + lift * tb[k - 1], ub + lift * tb[k], ua + lift * ta[k]],
                         part: parts[f], region: r)
                }
                builder.inherit(a, b, to: ra[steps], rb[steps])
            }
            guard !closeLoop else { continue }
            var vs: [Int] = []
            for v in faceVertices(f) {
                if let ids = ring[r * n + v] { vs.append(ids[steps]); continue }
                if !moved[v] { builder.positions[v] = stepPoint(positions[v], steps); moved[v] = true }
                vs.append(v)
            }
            emit(vs, Array(uvs[face(f)]), part: parts[f], region: r)
            if sheet[r] {
                emit(faceVertices(f).map { ring[r * n + $0]![0] }.reversed(),
                     Array(uvs[face(f)].reversed()), part: parts[f], region: r)
            }
        }
        var result = try builder.build()
        if autoMerge && !closeLoop && mergeDistance > 0 {
            let open = (0..<result.vertexCount).map { result.isBoundary(vertex: $0) }
            if open.contains(true) {
                result = try result.remapped(result.weldMap(open, threshold: mergeDistance), positions: result.positions)
            }
        }
        return result
    }

    private func spinEdges(_ chosen: [Bool], axis: V3, pivot: V3, angle: Float, steps: Int,
                           autoMerge: Bool, mergeDistance: Float) throws -> PolyMesh {
        guard (0..<edgeCount).allSatisfy({ !chosen[$0] || isBoundary(edge: $0) }) else {
            throw ModelingError("spin of edges needs open boundary edges; select faces instead")
        }
        guard chosen.contains(true) else { throw ModelingError("spin needs selected faces or open edges") }
        let isFullTurn = abs(abs(angle) - 2 * Float.pi) <= 1e-5
        let closeLoop = isFullTurn && autoMerge
        if closeLoop {
            throw ModelingError("A full spin of open edges meets the faces they bound; spin a separate profile's faces, or set autoMerge false")
        }
        let poleTol = max(mergeDistance, 1e-6)
        var builder = PolyBuilder(self, faces: true), ring: [Int: [Int]] = [:]
        func rings(_ v: Int) -> [Int] {
            if let known = ring[v] { return known }
            let basePos = positions[v]
            let radial = basePos - pivot - axis * dot(basePos - pivot, axis)
            let onAxis = length(radial) <= poleTol * max(1, length(basePos - pivot))
            var ids = [v]
            for k in 1...steps {
                let p = pivot + rotate(basePos - pivot, about: axis, angle: angle * Float(k) / Float(steps))
                ids.append(onAxis ? v : builder.vertex(p))
            }
            ring[v] = ids
            return ids
        }
        for e in 0..<edgeCount where chosen[e] {
            let h = edgeCorners[e], a = corners[h], b = target(h), ra = rings(a), rb = rings(b)
            let ua = uvs[h], ub = uvs[next(h)], d = ub - ua, span = length(positions[b] - positions[a])
            let lift = span > 0 ? V2(-d.y, d.x) / span : .zero
            var walkedA: Float = 0, walkedB: Float = 0
            for k in 1...steps {
                let la = walkedA, lb = walkedB
                walkedA += length(builder.positions[ra[k]] - builder.positions[ra[k - 1]])
                walkedB += length(builder.positions[rb[k]] - builder.positions[rb[k - 1]])
                var vs = [rb[k - 1], ra[k - 1], ra[k], rb[k]]
                var cs = [ub + lift * lb, ua + lift * la, ua + lift * walkedA, ub + lift * walkedB]
                var i = 0
                while i < vs.count && vs.count > 3 {
                    if vs[i] == vs[(i + 1) % vs.count] { vs.remove(at: i); cs.remove(at: i) } else { i += 1 }
                }
                if Set(vs).count == vs.count && vs.count >= 3 { builder.face(vs, cs, part: parts[cornerFaces[h]]) }
            }
            builder.inherit(a, b, to: ra[steps], rb[steps])
        }
        return try builder.build()
    }

    /// Extrude selected faces along the first spline of a named `CurveShape` using
    /// arc-length resampling and Wang et al. rotation-minimizing (parallel-transport) frames.
    func extrudingAlongPath(_ chosen: [Bool], _ edit: PolyEdit, inputs: PolyModifierInputs) throws -> PolyMesh {
        guard let curveName = edit.modifier.curve, !curveName.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ModelingError("extrudeAlongPath needs a curve shape name")
        }
        guard let curveShape = inputs.curves[curveName] else {
            throw ModelingError("Curve \(curveName) is not resolved; build the shape through Game, or pass it in PolyModifierInputs.curves")
        }
        guard let spline = curveShape.splines.first else {
            throw ModelingError("Curve \(curveName) has no splines")
        }
        let steps = edit.modifier.steps ?? edit.count ?? 16
        guard (1...256).contains(steps) else {
            throw ModelingError("extrudeAlongPath steps must be within 1...256")
        }
        let twist = Double(edit.modifier.twist ?? edit.modifier.sweep ?? 0)
        guard twist.isFinite, abs(twist) <= 8 * Double.pi else {
            throw ModelingError("extrudeAlongPath twist must be within ±8π radians")
        }
        let taper = Double(edit.modifier.taper ?? edit.amount ?? 1)
        guard taper.isFinite, (0.01...10.0).contains(taper) else {
            throw ModelingError("extrudeAlongPath taper must be within 0.01...10.0")
        }
        let flipNormals = edit.modifier.flipNormals == true

        let denseRes = SplineResolution(segments: max(steps, curveShape.layout.segments ?? 16, 16))
        let rawSamples = SplineCurve(spline).samples(denseRes)
        guard rawSamples.count >= 2 else {
            throw ModelingError("Curve \(curveName) is too short to extrude along")
        }
        var lengths = [0.0]
        lengths.reserveCapacity(rawSamples.count)
        for k in 1..<rawSamples.count {
            let d = rawSamples[k].position - rawSamples[k - 1].position
            lengths.append(lengths[k - 1] + (d * d).sum().squareRoot())
        }
        let totalLength = lengths[lengths.count - 1]
        guard totalLength > 1e-9 else {
            throw ModelingError("Curve \(curveName) has zero length")
        }

        func unit(_ v: D3) -> D3 {
            let l = (v * v).sum().squareRoot()
            return l > 1e-30 ? v / l : .zero
        }
        func cross3(_ a: D3, _ b: D3) -> D3 {
            D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
        }

        var samples: [SplineSample] = []
        samples.reserveCapacity(steps + 1)
        var cursor = 0
        for k in 0...steps {
            let target = totalLength * Double(k) / Double(steps)
            while cursor + 1 < lengths.count - 1 && lengths[cursor + 1] < target { cursor += 1 }
            let seg = lengths[cursor + 1] - lengths[cursor]
            let f = seg > 1e-30 ? min(1, max(0, (target - lengths[cursor]) / seg)) : 0
            let a = rawSamples[cursor], b = rawSamples[cursor + 1]
            let pos = a.position * (1 - f) + b.position * f
            let tan = unit(a.tangent * (1 - f) + b.tangent * f)
            let safeTan = tan == .zero ? a.tangent : tan
            let rad = a.radius * (1 - f) + b.radius * f
            let tilt = a.tilt * (1 - f) + b.tilt * f
            samples.append(SplineSample(t: a.t * (1 - f) + b.t * f, position: pos, tangent: safeTan,
                                        radius: rad, tilt: tilt, corner: false))
        }
        let closedCurve = spline.isClosed
        let frameSamples = closedCurve ? Array(samples.dropLast()) : samples
        var sides = CurveShape.frames(frameSamples, closed: closedCurve)
        if closedCurve { sides.append(sides[0]) }

        let region = regions(chosen, individual: false)
        guard region.contains(where: { $0 >= 0 }) else {
            throw ModelingError("extrudeAlongPath needs selected faces")
        }
        let n = vertexCount, regionCount = (region.max() ?? 0) + 1
        var centers = [D3](repeating: .zero, count: regionCount)
        var weights = [Double](repeating: 0, count: regionCount)
        for f in 0..<faceCount where region[f] >= 0 {
            for v in faceVertices(f) {
                centers[region[f]] += D3(positions[v])
                weights[region[f]] += 1
            }
        }
        let center = zip(centers, weights).map { V3($0 / max($1, 1)) }

        let p0 = samples[0].position
        let t0 = samples[0].tangent
        let r0 = sides[0]
        let b0 = cross3(t0, r0)
        func stepPoint(_ c: V3, _ p: V3, _ k: Int) -> V3 {
            let s = Double(k) / Double(steps)
            let angle = twist * s + samples[k].tilt - samples[0].tilt
            let scale = 1.0 + (taper - 1.0) * s
            let ca = cos(angle), sa = sin(angle)
            let d = D3(p - c)
            let x = (d * t0).sum(), y = (d * r0).sum(), z = (d * b0).sum()
            let y2 = y * ca - z * sa, z2 = y * sa + z * ca
            let tk = samples[k].tangent, rk = sides[k], bk = cross3(tk, rk)
            let offset = (tk * x + rk * y2 + bk * z2) * scale + (samples[k].position - p0)
            return c + V3(offset)
        }

        var sheet = [Bool](repeating: true, count: regionCount)
        var lead = [Float](repeating: 0, count: regionCount)
        for f in 0..<faceCount where region[f] >= 0 {
            let r = region[f], normal = faceArea(vector: f)
            if face(f).contains(where: { twins[$0] >= 0 && region[cornerFaces[twins[$0]]] < 0 }) { sheet[r] = false }
            for v in faceVertices(f) { lead[r] += dot(stepPoint(center[r], positions[v], 1) - positions[v], normal) }
        }
        let flip = (0..<regionCount).map { (sheet[$0] && lead[$0] < 0) != flipNormals }
        var flippedUnselectedShells: Set<Int> = []
        var faceShells: [Int] = []
        if flipNormals && sheet.contains(false) {
            faceShells = shells()
            for f in 0..<faceCount where region[f] >= 0 && !sheet[region[f]] {
                flippedUnselectedShells.insert(faceShells[f])
            }
        }

        var builder = PolyBuilder(self)
        var ring: [Int: [Int]] = [:]
        var travel: [Int: [Float]] = [:]
        func rings(_ r: Int, _ v: Int) -> [Int] {
            if let known = ring[r * n + v] { return known }
            var ids = [v], walked: [Float] = [0], last = positions[v]
            for k in 1...steps {
                let p = stepPoint(center[r], positions[v], k)
                walked.append(walked[k - 1] + length(p - last))
                last = p
                ids.append(builder.vertex(p))
            }
            ring[r * n + v] = ids
            travel[r * n + v] = walked
            return ids
        }
        func emit(_ vs: [Int], _ cs: [V2], part: Int, region r: Int) {
            let rawV = flip[r] ? Array(vs.reversed()) : vs
            let rawC = flip[r] ? Array(cs.reversed()) : cs
            if rawV.count >= 3 && Set(rawV).count == rawV.count { builder.face(rawV, rawC, part: part) }
        }
        var moved = [Bool](repeating: false, count: n)
        for f in 0..<faceCount where region[f] >= 0 {
            for h in face(f) where sheet[region[f]] || isRegionBorder(h, region) {
                _ = rings(region[f], corners[h])
                _ = rings(region[f], target(h))
            }
        }
        for f in 0..<faceCount {
            let r = region[f]
            guard r >= 0 else {
                let rev = !flippedUnselectedShells.isEmpty && flippedUnselectedShells.contains(faceShells[f])
                builder.copy(f, of: self, reversed: rev)
                continue
            }
            for h in face(f) where isRegionBorder(h, region) {
                let a = corners[h], b = target(h), ra = rings(r, a), rb = rings(r, b)
                let ua = uvs[h], ub = uvs[next(h)], d = ub - ua, span = length(positions[b] - positions[a])
                let lift = span > 0 ? V2(d.y, -d.x) / span : .zero
                let ta = travel[r * n + a]!, tb = travel[r * n + b]!
                for k in 1...steps {
                    emit([ra[k - 1], rb[k - 1], rb[k], ra[k]],
                         [ua + lift * ta[k - 1], ub + lift * tb[k - 1], ub + lift * tb[k], ua + lift * ta[k]],
                         part: parts[f], region: r)
                }
                builder.inherit(a, b, to: ra[steps], rb[steps])
            }
            var vs: [Int] = []
            for v in faceVertices(f) {
                if let ids = ring[r * n + v] { vs.append(ids[steps]); continue }
                if !moved[v] { builder.positions[v] = stepPoint(center[r], positions[v], steps); moved[v] = true }
                vs.append(v)
            }
            emit(vs, Array(uvs[face(f)]), part: parts[f], region: r)
            if sheet[r] {
                emit(faceVertices(f).map { ring[r * n + $0]![0] }.reversed(),
                     Array(uvs[face(f)].reversed()), part: parts[f], region: r)
            }
        }
        return try builder.build()
    }
}
