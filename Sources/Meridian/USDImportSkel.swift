import Foundation

extension USDImportPlan {
    /// Resolve a relative or absolute USD prim path against `prim.path`.
    /// Resolves `.` and `..` path components before stripping any `.property` suffix.
    func resolvePrimPath(_ raw: String, relativeTo prim: USDPrim) -> String {
        var parts: [String] = raw.hasPrefix("/") ? [] : prim.path.split(separator: "/").map(String.init)
        for segment in raw.split(separator: "/") {
            switch segment {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default:
                let primName = segment.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first ?? segment
                if !primName.isEmpty { parts.append(String(primName)) }
                if segment.contains(".") {
                    return "/" + parts.joined(separator: "/")
                }
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// Parse a USD `matrix4d` value (tuple of 4 row tuples of 4 numbers) into `USDAffine`.
    static func matrix4d(_ value: USDValue) -> USDAffine? {
        let rows = value.items.map(\.numbers)
        guard rows.count == 4, rows.allSatisfy({ $0.count == 4 && $0.allSatisfy(\.isFinite) }) else { return nil }
        let x = D3(rows[0][0], rows[0][1], rows[0][2])
        let y = D3(rows[1][0], rows[1][1], rows[1][2])
        let z = D3(rows[2][0], rows[2][1], rows[2][2])
        let t = D3(rows[3][0], rows[3][1], rows[3][2])
        return USDAffine(x: x, y: y, z: z, t: t)
    }

    private struct ImportedSkeleton {
        let prim: USDPrim
        let skeleton: Skeleton
        let paths: [String]
        let pathToIndex: [String: Int]
        let parents: [Int]
        let restT: [V3]
        let restR: [TrackRotation]
        let restS: [V3]
        let bindEntity: [USDAffine]
        let skelToEntity: USDAffine
        let entityToSkel: USDAffine
    }

    private struct SkinnedMeshPart {
        let prim: USDPrim
        let nodeName: String
        let positions: [V3]
        let normals: [V3]
        let uvs: [V2]
        let indices: [UInt32]
        let joints0: [SIMD4<UInt16>]
        let weights0: [V4]
        let joints1: [SIMD4<UInt16>]?
        let weights1: [V4]?
        let targets: [(name: String, positions: [V3], normals: [V3])]
    }

    /// Import a `SkelRoot` containing a `Skeleton` and one or more skinned `Mesh` prims
    /// into a Meridian `Skeleton`, a binary `.glb` skinned `Model`, an `Entity`, and
    /// (when `skel:animationSource` names a `SkelAnimation`) a `PoseClip`.
    /// Returns `false` if the `SkelRoot` has no skinned meshes or skeleton, so the
    /// caller can fall back to standard `Xform` traversal.
    mutating func importSkelRoot(_ root: USDPrim, world: USDAffine, parent: String?, game: Game) throws -> Bool {
        let skippedTypes: Set<String> = ["Skeleton", "SkelAnimation", "BlendShape", "Material", "Shader", "NodeGraph", "GeomSubset"]
        var skinnedMeshes: [USDPrim] = []
        var skinnedPaths: Set<String> = []
        var ancestorOfSkinned: Set<String> = []
        var skeletonCandidates: [USDPrim] = []

        func collectSkinned(_ prim: USDPrim) -> Bool {
            var found = false
            for child in prim.children {
                guard child.specifier == "def", child.metadata["active"]?.number != 0 else { continue }
                switch child.type {
                case "Skeleton":
                    skeletonCandidates.append(child)
                case "SkelAnimation", "BlendShape", "Material", "Shader", "NodeGraph", "GeomSubset":
                    continue
                case "Mesh":
                    if child.attributes["primvars:skel:jointIndices"] != nil
                        && child.attributes["primvars:skel:jointWeights"] != nil {
                        skinnedMeshes.append(child)
                        skinnedPaths.insert(child.path)
                        found = true
                    }
                case "Xform", "Scope", "":
                    if collectSkinned(child) {
                        ancestorOfSkinned.insert(child.path)
                        found = true
                    }
                default:
                    break
                }
            }
            return found
        }
        _ = collectSkinned(root)
        guard !skinnedMeshes.isEmpty else { return false }

        var extraChildren: [(prim: USDPrim, parentWorld: USDAffine, resetParent: Bool)] = []
        func collectExtras(_ prim: USDPrim, curWorld: USDAffine, resetParent: Bool) throws {
            for child in prim.children {
                guard child.specifier == "def", child.metadata["active"]?.number != 0 else { continue }
                if skippedTypes.contains(child.type) || skinnedPaths.contains(child.path) { continue }
                if ancestorOfSkinned.contains(child.path) {
                    let local = try source.local(child)
                    let reset = source.resets(child)
                    let nextWorld = local.then(reset ? source.stage : curWorld)
                    worlds[child.path] = nextWorld
                    try collectExtras(child, curWorld: nextWorld, resetParent: resetParent || reset)
                } else {
                    extraChildren.append((child, curWorld, resetParent))
                }
            }
        }
        try collectExtras(root, curWorld: world, resetParent: false)

        func findRel(_ name: String, startingAt prim: USDPrim?) -> USDPrim? {
            var node = prim
            while let p = node {
                if let target = p.relationships[name]?.first {
                    let resolved = resolvePrimPath(target, relativeTo: p)
                    if let found = source.layer.index[resolved] { return found }
                }
                if p === root { break }
                node = p.parent
            }
            return nil
        }

        let skelPrim = findRel("skel:skeleton", startingAt: skinnedMeshes[0])
            ?? findRel("skel:skeleton", startingAt: root)
            ?? skeletonCandidates.first
        guard let skelPrim, skelPrim.type == "Skeleton" else {
            report.warnings.append("\(root.path): skinned mesh has no Skeleton prim; importing as static mesh")
            return false
        }

        guard let (position, basis, rawScale) = world.decomposed() else {
            report.warnings.append("\(root.path): degenerate transform skipped")
            return true
        }
        let scale = rawScale / source.metersPerUnit
        let entityFrame = USDAffine(x: basis.x * scale.x, y: basis.y * scale.y, z: basis.z * scale.z, t: position)
        guard position.inWorld, scale.max() <= 1e9, scale.min() >= 1e-6, let entityInv = entityFrame.inverse else {
            report.warnings.append("\(root.path): transform outside the world limits skipped")
            return true
        }

        let skelWorld = try worldTransform(of: skelPrim)
        let skelToEntity = skelWorld.then(entityInv)
        guard let entityToSkel = skelToEntity.inverse else {
            throw USDError("\(skelPrim.path): singular skeleton transform")
        }

        let importedSkel = try parseSkeleton(skelPrim, skelToEntity: skelToEntity, entityToSkel: entityToSkel)

        var partNames = USDNames()
        var parts: [SkinnedMeshPart] = []
        for meshPrim in skinnedMeshes {
            if let bound = meshPrim.relationships["skel:skeleton"]?.first {
                let resolved = resolvePrimPath(bound, relativeTo: meshPrim)
                if resolved != skelPrim.path {
                    report.warnings.append("\(meshPrim.path): references a second skeleton \(resolved); binding to \(skelPrim.path)")
                }
            }
            let part = try buildSkinnedPart(meshPrim, skeleton: importedSkel, name: partNames.unique(meshPrim.name))
            parts.append(part)
        }

        let stem = meshNames.unique(root.name)
        let modelKey = options.name + "/" + stem
        let glbData = try packSkinnedGLB(parts: parts, skeleton: importedSkel)
        modelFiles.append((key: modelKey, path: "\(options.modelFolder)/\(options.name)/\(stem).glb", data: glbData))

        let skelPreferred = (skelPrim.name == "Skeleton" && root.name != "Skeleton")
            ? "\(options.name)/\(root.name)"
            : "\(options.name)/\(skelPrim.name)"
        let skelKey = uniqueSkeletonKey(skelPreferred)
        skeletons.append((key: skelKey, skeleton: importedSkel.skeleton))

        var animationClipName: String?
        let animPrim = findRel("skel:animationSource", startingAt: skinnedMeshes[0])
            ?? findRel("skel:animationSource", startingAt: skelPrim)
            ?? findRel("skel:animationSource", startingAt: root)
        if let animPrim, animPrim.type == "SkelAnimation" {
            if let clip = try buildPoseClip(animPrim, skeleton: importedSkel, parts: parts, modelKey: modelKey) {
                let preferred = "\(options.name)/\(root.name)_\(animPrim.name)"
                let clipName = uniqueClipName(preferred)
                poseClips.append((name: clipName, clip: clip))
                animationClipName = clipName
            }
        }

        let id = uniqueID(root)
        var e = Entity(id: id, mesh: modelKey, position: position, scale: V3(scale))
        e.parent = parent
        frames[id] = root.path
        if hides(e) { e.hidden = true }
        place(&e, position: position, basis: basis, scale: scale)
        if let path = materialBinding(skinnedMeshes[0]) {
            e.visualMaterial = materialLook(path, game: game)
        } else if let tint = source.value(skinnedMeshes[0], "primvars:displayColor").flatMap({ $0.items.first?.v3 ?? $0.v3 }) {
            let clamped = pointwiseMax(tint, .zero)
            e.color = V3(Float(clamped.x), Float(clamped.y), Float(clamped.z))
        }
        if let animationClipName { e.animation = animationClipName }
        entities.append(e)

        let resetEntity = options.parent.flatMap { placed[$0] == nil ? nil : $0 }
        for extra in extraChildren {
            try visitChild(extra.prim, parentWorld: extra.parentWorld,
                           entity: extra.resetParent ? resetEntity : id, game: game)
        }
        return true
    }

    private func worldTransform(of prim: USDPrim) throws -> USDAffine {
        if let cached = worlds[prim.path] { return cached }
        var chain: [USDPrim] = []
        var node: USDPrim? = prim
        while let p = node { chain.append(p); node = p.parent }
        var acc = source.stage
        for p in chain.reversed() {
            let local = try source.local(p)
            acc = local.then(source.resets(p) ? source.stage : acc)
        }
        return acc
    }

    private mutating func uniqueSkeletonKey(_ preferred: String) -> String {
        var key = String(preferred.prefix(160))
        if key.isEmpty { key = "\(options.name)/Skeleton" }
        let base = key
        var n = 2
        while skelKeys.contains(key) {
            key = "\(base)_\(n)"
            n += 1
        }
        skelKeys.insert(key)
        return key
    }

    private mutating func uniqueClipName(_ preferred: String) -> String {
        var key = String(preferred.prefix(160))
        if key.isEmpty { key = "\(options.name)/Motion" }
        let base = key
        var n = 2
        while clipNames.contains(key) {
            key = "\(base)_\(n)"
            n += 1
        }
        clipNames.insert(key)
        return key
    }

    private static func gltfAffine(_ a: USDAffine) -> GLTFAffine {
        GLTFAffine(x: V3(a.x), y: V3(a.y), z: V3(a.z), t: V3(a.t))
    }

    private mutating func parseSkeleton(_ prim: USDPrim, skelToEntity: USDAffine,
                                        entityToSkel: USDAffine) throws -> ImportedSkeleton {
        let rawPaths = source.value(prim, "joints")?.items.compactMap(\.text) ?? []
        guard (1...Skeleton.maximumJoints).contains(rawPaths.count) else {
            throw USDError("\(prim.path): Skeleton needs 1...\(Skeleton.maximumJoints) joints")
        }
        var rawIndexOf: [String: Int] = [:]
        for (i, path) in rawPaths.enumerated() {
            guard !path.isEmpty else { throw USDError("\(prim.path): joint \(i) path is empty") }
            guard rawIndexOf.updateValue(i, forKey: path) == nil else {
                throw USDError("\(prim.path): duplicate joint path '\(path)'")
            }
        }

        let rawParents: [Int] = rawPaths.map { path in
            guard let slash = path.lastIndex(of: "/") else { return -1 }
            let parentPath = String(path[..<slash])
            return rawIndexOf[parentPath] ?? -1
        }

        // Order parents before children deterministically while preserving authored order among siblings.
        var order: [Int] = []
        var placed = [Bool](repeating: false, count: rawPaths.count)
        while order.count < rawPaths.count {
            let before = order.count
            for i in rawPaths.indices where !placed[i] {
                let p = rawParents[i]
                if p < 0 || placed[p] {
                    placed[i] = true
                    order.append(i)
                }
            }
            guard order.count > before else {
                throw USDError("\(prim.path): cyclic joint hierarchy")
            }
        }
        var oldToNew = [Int](repeating: 0, count: rawPaths.count)
        for (newIdx, oldIdx) in order.enumerated() { oldToNew[oldIdx] = newIdx }

        let bindItems = source.value(prim, "bindTransforms")?.items ?? []
        var rawBinds: [USDAffine]?
        if !bindItems.isEmpty {
            guard bindItems.count == rawPaths.count else {
                throw USDError("\(prim.path): bindTransforms count (\(bindItems.count)) must match joints count (\(rawPaths.count))")
            }
            var list: [USDAffine] = []
            list.reserveCapacity(rawPaths.count)
            for (i, item) in bindItems.enumerated() {
                guard let m = Self.matrix4d(item), m.inverse != nil else {
                    throw USDError("\(prim.path): bindTransforms[\(i)] must be an invertible matrix4d")
                }
                list.append(m)
            }
            rawBinds = list
        }

        let restItems = source.value(prim, "restTransforms")?.items ?? []
        var rawRests: [USDAffine]?
        if !restItems.isEmpty {
            guard restItems.count == rawPaths.count else {
                throw USDError("\(prim.path): restTransforms count (\(restItems.count)) must match joints count (\(rawPaths.count))")
            }
            var list: [USDAffine] = []
            list.reserveCapacity(rawPaths.count)
            for (i, item) in restItems.enumerated() {
                guard let m = Self.matrix4d(item) else {
                    throw USDError("\(prim.path): restTransforms[\(i)] must be a finite matrix4d")
                }
                list.append(m)
            }
            rawRests = list
        }

        func conjugate(_ m: USDAffine) -> USDAffine {
            entityToSkel.then(m).then(skelToEntity)
        }

        var paths: [String] = []
        var pathToIndex: [String: Int] = [:]
        var parents: [Int] = []
        var bindEntity: [USDAffine] = []
        var restEntity: [USDAffine] = []
        var names: [String] = []
        var usedNames = Set<String>()

        for (newIdx, oldIdx) in order.enumerated() {
            let path = rawPaths[oldIdx]
            paths.append(path)
            pathToIndex[path] = newIdx
            let rawP = rawParents[oldIdx]
            let newP = rawP < 0 ? -1 : oldToNew[rawP]
            parents.append(newP)

            let leaf = path.split(separator: "/").last.map(String.init) ?? path
            var name = leaf
            var suffix = 2
            while !usedNames.insert(name).inserted {
                name = "\(leaf) #\(suffix)"
                suffix += 1
            }
            names.append(name)

            if let rawRests {
                restEntity.append(conjugate(rawRests[oldIdx]))
            } else {
                restEntity.append(.identity)
            }
            if let rawBinds {
                bindEntity.append(conjugate(rawBinds[oldIdx]))
            } else {
                bindEntity.append(.identity)
            }
        }

        if rawRests == nil && rawBinds != nil {
            for i in order.indices {
                let p = parents[i]
                if p < 0 {
                    restEntity[i] = bindEntity[i]
                } else if let pInv = bindEntity[p].inverse {
                    restEntity[i] = bindEntity[i].then(pInv)
                }
            }
        } else if rawBinds == nil && rawRests != nil {
            for i in order.indices {
                let p = parents[i]
                bindEntity[i] = p < 0 ? restEntity[i] : restEntity[i].then(bindEntity[p])
            }
        }

        var joints: [SkeletonJoint] = []
        var restT: [V3] = []
        var restR: [TrackRotation] = []
        var restS: [V3] = []
        for i in order.indices {
            var joint = SkeletonJoint(name: names[i], parent: parents[i] < 0 ? nil : names[parents[i]])
            let localG = Self.gltfAffine(restEntity[i])
            joint.setLocal(localG)
            // Ensure scale stays within Skeleton.validated() bounds (>= 1e-6).
            if let s = joint.scale, min(abs(s.x), abs(s.y), abs(s.z)) < 1e-6 {
                let clamp: (Float) -> Float = { abs($0) < 1e-6 ? ($0 < 0 ? -1e-6 : 1e-6) : $0 }
                joint.scale = V3(clamp(s.x), clamp(s.y), clamp(s.z))
            }
            joints.append(joint)
            let q = joint.rotation ?? .identity
            let s = joint.scale ?? V3(repeating: 1)
            restT.append(joint.position)
            restR.append(TrackRotation(w: q.w, x: q.x, y: q.y, z: q.z).normalized)
            restS.append(s)
        }

        let validated: Skeleton
        do { validated = try Skeleton(joints: joints).validated() }
        catch { throw USDError("\(prim.path): invalid skeleton: \(error)") }
        return ImportedSkeleton(prim: prim, skeleton: validated, paths: paths, pathToIndex: pathToIndex,
                                parents: parents, restT: restT, restR: restR, restS: restS, bindEntity: bindEntity,
                                skelToEntity: skelToEntity, entityToSkel: entityToSkel)
    }

    private mutating func buildSkinnedPart(_ prim: USDPrim, skeleton: ImportedSkeleton,
                                           name: String) throws -> SkinnedMeshPart {
        let points = source.value(prim, "points")?.items.compactMap(\.v3) ?? []
        let counts = source.value(prim, "faceVertexCounts")?.integers ?? []
        let indices = source.value(prim, "faceVertexIndices")?.integers ?? []
        guard !points.isEmpty, !counts.isEmpty, counts.allSatisfy({ $0 >= 0 }), counts.reduce(0, +) == indices.count,
              indices.allSatisfy({ (0..<points.count).contains($0) }), points.count <= 4_000_000 else {
            throw USDError("\(prim.path): invalid mesh topology")
        }

        let geomBindValue = source.value(prim, "primvars:skel:geomBindTransform")
            ?? source.value(prim, "skel:geomBindTransform")
        let geomBind: USDAffine
        if let geomBindValue {
            guard let m = Self.matrix4d(geomBindValue) else {
                throw USDError("\(prim.path): invalid geomBindTransform")
            }
            geomBind = m
        } else {
            geomBind = .identity
        }
        let pointBake = geomBind.then(skeleton.skelToEntity)
        let flip = (source.value(prim, "orientation")?.text == "leftHanded") != (pointBake.determinant < 0)

        let palettePaths = source.value(prim, "skel:joints")?.items.compactMap(\.text) ?? skeleton.paths
        var paletteMap: [Int] = []
        paletteMap.reserveCapacity(palettePaths.count)
        for p in palettePaths {
            guard let mapped = skeleton.pathToIndex[p] else {
                throw USDError("\(prim.path): skel:joints references unknown joint '\(p)'")
            }
            paletteMap.append(mapped)
        }
        guard !paletteMap.isEmpty else {
            throw USDError("\(prim.path): empty skel:joints palette")
        }

        guard let jiAttr = prim.attributes["primvars:skel:jointIndices"],
              let jwAttr = prim.attributes["primvars:skel:jointWeights"],
              let rawJI = source.value(prim, "primvars:skel:jointIndices")?.integers,
              let rawJW = source.value(prim, "primvars:skel:jointWeights")?.numbers else {
            throw USDError("\(prim.path): missing skel:jointIndices or skel:jointWeights")
        }
        let elemSize = Int((jiAttr.metadata["elementSize"]?.number ?? jwAttr.metadata["elementSize"]?.number ?? 1).rounded())
        guard (1...64).contains(elemSize) else {
            throw USDError("\(prim.path): invalid skel:jointIndices elementSize \(elemSize)")
        }
        let interp = jiAttr.metadata["interpolation"]?.text ?? "vertex"
        let isConstant = interp == "constant"
        let expected = isConstant ? elemSize : points.count * elemSize
        guard rawJI.count == expected, rawJW.count == expected else {
            throw USDError("\(prim.path): jointIndices/jointWeights count (\(rawJI.count)/\(rawJW.count)) does not match \(expected)")
        }

        var perPointInfluences: [[(joint: Int, weight: Float)]] = []
        perPointInfluences.reserveCapacity(points.count)
        var useTwoSets = false
        for v in 0..<points.count {
            let base = isConstant ? 0 : v * elemSize
            var merged: [Int: Double] = [:]
            for k in 0..<elemSize {
                let w = rawJW[base + k]
                guard w.isFinite, w >= 0 else {
                    throw USDError("\(prim.path): invalid joint weight \(w) at vertex \(v)")
                }
                guard w > 0 else { continue }
                let localJ = rawJI[base + k]
                guard paletteMap.indices.contains(localJ) else {
                    throw USDError("\(prim.path): joint index \(localJ) out of range 0..<\(paletteMap.count) at vertex \(v)")
                }
                merged[paletteMap[localJ], default: 0] += w
            }
            var sorted = merged.map { (joint: $0.key, weight: $0.value) }
                .sorted { ($0.weight, -$0.joint) > ($1.weight, -$1.joint) }
            if sorted.count > 8 { sorted = Array(sorted.prefix(8)) }
            let sum = sorted.reduce(0.0) { $0 + $1.weight }
            if sum > 0 {
                if sorted.count > 4 { useTwoSets = true }
                perPointInfluences.append(sorted.map { (joint: $0.joint, weight: Float($0.weight / sum)) })
            } else {
                perPointInfluences.append([(joint: 0, weight: 1)])
            }
        }

        // Optional BlendShape targets.
        let shapeNames = source.value(prim, "skel:blendShapes")?.items.compactMap(\.text) ?? []
        let shapeTargets = prim.relationships["skel:blendShapeTargets"] ?? []
        var pointTargets: [(name: String, offsets: [V3], normalOffsets: [V3]?)] = []
        for (i, targetRef) in shapeTargets.enumerated() {
            let resolved = resolvePrimPath(targetRef, relativeTo: prim)
            guard let targetPrim = source.layer.index[resolved], targetPrim.type == "BlendShape" else { continue }
            let rawOffsets = source.value(targetPrim, "offsets")?.items.compactMap(\.v3) ?? []
            guard rawOffsets.count == points.count else { continue }
            let bakedOffsets = rawOffsets.map { V3(pointBake.direction($0)) }
            let rawNorm = source.value(targetPrim, "normalOffsets")?.items.compactMap(\.v3)
            let bakedNorm: [V3]? = (rawNorm?.count == points.count)
                ? rawNorm?.map { V3(pointBake.normal($0) ?? .zero) }
                : nil
            let label = i < shapeNames.count ? shapeNames[i] : targetPrim.name
            pointTargets.append((name: label, offsets: bakedOffsets, normalOffsets: bakedNorm))
        }

        let st = USDImportMesh.primvar(prim, source: source,
                                       names: ["primvars:st", "primvars:st0", "primvars:UVMap", "primvars:uv"],
                                       type: "texCoord2f[]")
        var normals = USDImportMesh.primvar(prim, source: source, names: ["primvars:normals"], type: nil)
        if normals == nil, let values = source.value(prim, "normals") {
            normals = (values.items, prim.attributes["normals"]?.metadata["interpolation"]?.text ?? "vertex", nil)
        }
        let uvLookup = st.map { USDImportMesh.lookup($0, counts: counts, indices: indices, points: points.count) }
        let nLookup = normals.map { USDImportMesh.lookup($0, counts: counts, indices: indices, points: points.count) }

        let bakedPoints = points.map { V3(pointBake.apply($0)) }
        let uvScale = source.uvScale(prim)
        let bakedUVs: [V2] = (st?.values ?? []).map { v in
            let n = v.numbers
            return n.count == 2 ? V2(Float(n[0] * uvScale.x), Float(1.0 - n[1] * uvScale.y)) : .zero
        }
        let bakedNormals: [V3] = (normals?.values ?? []).map { v in
            V3(v.v3.flatMap(pointBake.normal) ?? D3(0, 1, 0))
        }

        struct VertexKey: Hashable { let p, uv, n: Int }
        var vertexMap: [VertexKey: UInt32] = [:]
        var outPos: [V3] = []
        var outNorm: [V3] = []
        var outUV: [V2] = []
        var outPointIndex: [Int] = []
        var outIndices: [UInt32] = []
        let hasAuthoredNormals = normals != nil

        func emitVertex(pIdx: Int, uvIdx: Int, nIdx: Int, fallbackNormal: V3) -> UInt32 {
            if hasAuthoredNormals {
                let key = VertexKey(p: pIdx, uv: uvIdx, n: nIdx)
                if let existing = vertexMap[key] { return existing }
                let id = UInt32(outPos.count)
                vertexMap[key] = id
                outPos.append(bakedPoints[pIdx])
                outNorm.append(nIdx >= 0 && nIdx < bakedNormals.count ? bakedNormals[nIdx] : fallbackNormal)
                outUV.append(uvIdx >= 0 && uvIdx < bakedUVs.count ? bakedUVs[uvIdx] : .zero)
                outPointIndex.append(pIdx)
                return id
            } else {
                let id = UInt32(outPos.count)
                outPos.append(bakedPoints[pIdx])
                outNorm.append(fallbackNormal)
                outUV.append(uvIdx >= 0 && uvIdx < bakedUVs.count ? bakedUVs[uvIdx] : .zero)
                outPointIndex.append(pIdx)
                return id
            }
        }

        var corner = 0
        var skipped = 0
        for (face, count) in counts.enumerated() {
            defer { corner += count }
            guard count >= 3 else { skipped += 1; continue }
            var ring = Array(corner..<(corner + count))
            if flip { ring.reverse() }
            let ringPts = ring.map { D3(bakedPoints[indices[$0]]) }
            let areaVec = USDImportMesh.area(ringPts)
            guard areaVec > 1e-24 else { skipped += 1; continue }
            let e1 = bakedPoints[indices[ring[1]]] - bakedPoints[indices[ring[0]]]
            let e2 = bakedPoints[indices[ring[2]]] - bakedPoints[indices[ring[0]]]
            let fn = cross(e1, e2)
            let fnLen = length(fn)
            let faceNormal = fnLen > 1e-12 ? fn / fnLen : V3(0, 1, 0)
            let c0 = ring[0]
            let v0 = emitVertex(pIdx: indices[c0], uvIdx: uvLookup?(face, c0) ?? -1,
                                nIdx: nLookup?(face, c0) ?? -1, fallbackNormal: faceNormal)
            for k in 1..<(ring.count - 1) {
                let ca = ring[k], cb = ring[k + 1]
                let va = emitVertex(pIdx: indices[ca], uvIdx: uvLookup?(face, ca) ?? -1,
                                    nIdx: nLookup?(face, ca) ?? -1, fallbackNormal: faceNormal)
                let vb = emitVertex(pIdx: indices[cb], uvIdx: uvLookup?(face, cb) ?? -1,
                                    nIdx: nLookup?(face, cb) ?? -1, fallbackNormal: faceNormal)
                outIndices.append(v0)
                outIndices.append(va)
                outIndices.append(vb)
            }
        }
        if skipped > 0 { report.warnings.append("\(prim.path): skipped \(skipped) degenerate faces") }
        guard !outIndices.isEmpty else { throw USDError("\(prim.path): no faces with area") }

        var j0 = [SIMD4<UInt16>](), w0 = [V4]()
        j0.reserveCapacity(outPos.count)
        w0.reserveCapacity(outPos.count)
        var j1: [SIMD4<UInt16>]? = useTwoSets ? [] : nil
        var w1: [V4]? = useTwoSets ? [] : nil
        j1?.reserveCapacity(outPos.count)
        w1?.reserveCapacity(outPos.count)

        for pIdx in outPointIndex {
            let list = perPointInfluences[pIdx]
            var jp0 = SIMD4<UInt16>.zero, wp0 = V4.zero
            var jp1 = SIMD4<UInt16>.zero, wp1 = V4.zero
            for (k, inf) in list.enumerated() {
                if k < 4 {
                    jp0[k] = UInt16(clamping: inf.joint)
                    wp0[k] = inf.weight
                } else if k < 8 {
                    jp1[k - 4] = UInt16(clamping: inf.joint)
                    wp1[k - 4] = inf.weight
                }
            }
            j0.append(jp0); w0.append(wp0)
            if useTwoSets { j1?.append(jp1); w1?.append(wp1) }
        }

        let outTargets: [(name: String, positions: [V3], normals: [V3])] = pointTargets.map { target in
            let tPos = outPointIndex.map { target.offsets[$0] }
            let tNorm = outPointIndex.map { target.normalOffsets?[$0] ?? .zero }
            return (name: target.name, positions: tPos, normals: tNorm)
        }
        return SkinnedMeshPart(prim: prim, nodeName: name, positions: outPos, normals: outNorm, uvs: outUV,
                               indices: outIndices, joints0: j0, weights0: w0, joints1: j1, weights1: w1,
                               targets: outTargets)
    }

    private func packSkinnedGLB(parts: [SkinnedMeshPart], skeleton: ImportedSkeleton) throws -> Data {
        typealias Object = [String: Any]
        var bin = Data(), views: [Object] = [], accessors: [Object] = []
        func accessor<T>(_ values: [T], type: String, component: Int, count: Int,
                         bounds: (low: V3, high: V3)? = nil, target: Int? = nil) -> Int {
            while bin.count % 4 != 0 { bin.append(0) }
            var view: Object = ["buffer": 0, "byteOffset": bin.count, "byteLength": values.count * MemoryLayout<T>.stride]
            if let target { view["target"] = target }
            values.withUnsafeBufferPointer { bin.append(Data(buffer: $0)) }
            views.append(view)
            var entry: Object = ["bufferView": views.count - 1, "componentType": component, "count": count, "type": type]
            if let (low, high) = bounds {
                entry["min"] = [Double(low.x), Double(low.y), Double(low.z)]
                entry["max"] = [Double(high.x), Double(high.y), Double(high.z)]
            }
            accessors.append(entry)
            return accessors.count - 1
        }
        func vectors(_ values: [V3], bounds: Bool = false) -> Int {
            let low = values.reduce(V3(repeating: .infinity)) { pointwiseMin($0, $1) }
            let high = values.reduce(V3(repeating: -.infinity)) { pointwiseMax($0, $1) }
            let flat = values.flatMap { [$0.x, $0.y, $0.z] }
            return accessor(flat, type: "VEC3", component: 5126, count: values.count,
                            bounds: bounds ? (low, high) : nil, target: 34962)
        }
        func floats(_ v: V3) -> [Double] { [Double(v.x), Double(v.y), Double(v.z)] }

        var meshes: [Object] = []
        var nodes: [Object] = []
        for (mIdx, part) in parts.enumerated() {
            let count = part.positions.count
            var attributes: [String: Int] = [
                "POSITION": vectors(part.positions, bounds: true),
                "NORMAL": vectors(part.normals),
                "TEXCOORD_0": accessor(part.uvs.flatMap { [$0.x, $0.y] }, type: "VEC2", component: 5126, count: count, target: 34962),
                "JOINTS_0": accessor(part.joints0.flatMap { [$0.x, $0.y, $0.z, $0.w] }, type: "VEC4", component: 5123, count: count, target: 34962),
                "WEIGHTS_0": accessor(part.weights0.flatMap { [$0.x, $0.y, $0.z, $0.w] }, type: "VEC4", component: 5126, count: count, target: 34962),
            ]
            if let j1 = part.joints1, let w1 = part.weights1 {
                attributes["JOINTS_1"] = accessor(j1.flatMap { [$0.x, $0.y, $0.z, $0.w] }, type: "VEC4", component: 5123, count: count, target: 34962)
                attributes["WEIGHTS_1"] = accessor(w1.flatMap { [$0.x, $0.y, $0.z, $0.w] }, type: "VEC4", component: 5126, count: count, target: 34962)
            }
            var primitive: Object = [
                "attributes": attributes, "mode": 4,
                "indices": accessor(part.indices, type: "SCALAR", component: 5125, count: part.indices.count, target: 34963)
            ]
            var mesh: Object = [:]
            if !part.targets.isEmpty {
                primitive["targets"] = part.targets.map {
                    ["POSITION": vectors($0.positions, bounds: true), "NORMAL": vectors($0.normals)]
                }
                mesh["weights"] = [Double](repeating: 0, count: part.targets.count)
                mesh["extras"] = ["targetNames": part.targets.map(\.name)]
            }
            mesh["primitives"] = [primitive]
            meshes.append(mesh)
            nodes.append(["name": part.nodeName, "mesh": mIdx, "skin": 0])
        }

        let jointOffset = parts.count
        let jointCount = skeleton.skeleton.joints.count
        for (i, joint) in skeleton.skeleton.joints.enumerated() {
            let q = joint.rotation ?? .identity
            let s = joint.scale ?? V3(repeating: 1)
            var node: Object = [
                "name": joint.name,
                "translation": floats(joint.position),
                "rotation": [q.x, q.y, q.z, q.w],
                "scale": floats(s)
            ]
            let children = skeleton.parents.indices.filter { skeleton.parents[$0] == i }.map { $0 + jointOffset }
            if !children.isEmpty { node["children"] = children }
            nodes.append(node)
        }

        var inverse: [Float] = []
        inverse.reserveCapacity(jointCount * 16)
        for (i, bind) in skeleton.bindEntity.enumerated() {
            guard let inv = bind.inverse else {
                throw USDError("\(skeleton.prim.path): singular bindTransform on joint \(i)")
            }
            let x = inv.x, y = inv.y, z = inv.z, t = inv.t
            inverse += [
                Float(x.x), Float(x.y), Float(x.z), 0,
                Float(y.x), Float(y.y), Float(y.z), 0,
                Float(z.x), Float(z.y), Float(z.z), 0,
                Float(t.x), Float(t.y), Float(t.z), 1
            ]
        }
        let skin: Object = [
            "joints": Array(jointOffset..<(jointOffset + jointCount)),
            "inverseBindMatrices": accessor(inverse, type: "MAT4", component: 5126, count: jointCount)
        ]
        while bin.count % 4 != 0 { bin.append(0) }
        let rootJoints = skeleton.parents.indices.filter { skeleton.parents[$0] < 0 }.map { $0 + jointOffset }
        let rootNodes = Array(0..<parts.count) + rootJoints
        let json: Object = [
            "asset": ["version": "2.0", "generator": "Meridian"],
            "scene": 0,
            "scenes": [["nodes": rootNodes]],
            "nodes": nodes,
            "meshes": meshes,
            "skins": [skin],
            "accessors": accessors,
            "bufferViews": views,
            "buffers": [["byteLength": bin.count]]
        ]
        let header = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        return AnimatedGLB.container(header, bin)
    }

    /// Sample a `quatf[]` (or `quatd[]`/`quath[]`) USD attribute at `time` with per-element slerp.
    private static func sampleQuatArray(_ attr: USDAttribute, at time: Double) -> [TrackRotation]? {
        func decode(_ value: USDValue?) -> [TrackRotation]? {
            guard let items = value?.items else { return nil }
            var out: [TrackRotation] = []
            out.reserveCapacity(items.count)
            for item in items {
                let n = item.numbers
                guard n.count == 4, n.allSatisfy(\.isFinite) else { return nil }
                out.append(TrackRotation(w: n[0], x: n[1], y: n[2], z: n[3]).normalized)
            }
            return out
        }
        guard !attr.samples.isEmpty else { return decode(attr.value) }
        var next = 0, high = attr.samples.count
        while next < high {
            let mid = (next + high) / 2
            if attr.samples[mid].time > time { high = mid } else { next = mid + 1 }
        }
        if next >= attr.samples.count { return decode(attr.samples.last?.value) }
        if next == 0 { return decode(attr.samples[0].value) }
        let a = attr.samples[next - 1], b = attr.samples[next]
        let u = (time - a.time) / (b.time - a.time)
        guard u.isFinite, let qa = decode(a.value), let qb = decode(b.value), qa.count == qb.count else {
            return decode(a.value)
        }
        return zip(qa, qb).map { $0.slerp($1, u) }
    }

    private mutating func buildPoseClip(_ animPrim: USDPrim, skeleton: ImportedSkeleton,
                                        parts: [SkinnedMeshPart], modelKey: String) throws -> PoseClip? {
        let animJoints = source.value(animPrim, "joints")?.items.compactMap(\.text) ?? []
        let tAttr = animPrim.attributes["translations"]
        let rAttr = animPrim.attributes["rotations"]
        let sAttr = animPrim.attributes["scales"]
        let wAttr = animPrim.attributes["blendShapeWeights"]
        let animShapes = source.value(animPrim, "blendShapes")?.items.compactMap(\.text) ?? []

        var timeSet = Set<Double>()
        for attr in [tAttr, rAttr, sAttr, wAttr].compactMap({ $0 }) {
            timeSet.formUnion(attr.sampleTimes)
        }
        let hasDefaults = [tAttr, rAttr, sAttr, wAttr].contains { $0?.value != nil }
        if timeSet.isEmpty {
            guard hasDefaults else { return nil }
            timeSet.insert(source.time)
        }
        guard timeSet.count <= options.maxSamples else {
            throw USDError("\(animPrim.path) has \(timeSet.count) time samples; maxSamples is \(options.maxSamples)")
        }
        guard timeSet.count <= Curve.maximumKeys else {
            throw USDError("\(animPrim.path) has \(timeSet.count) time samples; PoseClip supports at most \(Curve.maximumKeys)")
        }
        let rate = source.layer.metadata["timeCodesPerSecond"]?.number ?? source.layer.metadata["framesPerSecond"]?.number ?? 24
        guard rate.isFinite, (1...1000).contains(rate) else {
            throw USDError("timeCodesPerSecond must be 1...1000")
        }
        let opening = source.layer.metadata["startTimeCode"]?.number
        var times = timeSet.sorted()
        if let opening, times[0] < opening {
            times = [opening] + times.filter { $0 > opening }
        }
        let start = opening ?? times[0]
        func toTick(_ t: Double) -> Double { max(0, (t - start) * 60.0 / rate) }
        let lastTick = toTick(times.last ?? start)
        let endMeta = source.layer.metadata["endTimeCode"]?.number.map { toTick($0 + 1) } ?? lastTick
        let duration = max(1.0, max(lastTick, endMeta))
        guard duration <= PoseClip.maximumTicks else {
            throw USDError("\(animPrim.path) runs past \(Int(PoseClip.maximumTicks)) ticks")
        }
        // Keep strictly increasing ticks after converting to 60 Hz and clamping to 0...duration.
        var samples: [(time: Double, tick: Double)] = []
        samples.reserveCapacity(times.count)
        for t in times {
            let tick = min(duration, toTick(t))
            if let prev = samples.last?.tick, tick <= prev { continue }
            samples.append((t, tick))
        }
        guard !samples.isEmpty else { return nil }

        // Pre-sample every time code once.
        let sampledT: [[V3]?] = samples.map { s in
            tAttr?.interpolated(at: s.time)?.items.map { item -> V3 in
                let d = item.v3 ?? .zero
                return V3(Float(d.x), Float(d.y), Float(d.z))
            }
        }
        let sampledR: [[TrackRotation]?] = samples.map { s in
            rAttr.flatMap { Self.sampleQuatArray($0, at: s.time) }
        }
        let sampledS: [[V3]?] = samples.map { s in
            sAttr?.interpolated(at: s.time)?.items.map { item -> V3 in
                let d = item.v3 ?? D3(1, 1, 1)
                return V3(Float(d.x), Float(d.y), Float(d.z))
            }
        }

        var jointCurves: [JointCurves] = []
        var seenJoints = Set<Int>()
        for (aIdx, path) in animJoints.enumerated() {
            guard let sIdx = skeleton.pathToIndex[path] else { continue }
            guard seenJoints.insert(sIdx).inserted else { continue }
            let rt = skeleton.restT[sIdx], rr = skeleton.restR[sIdx], rs = skeleton.restS[sIdx]
            let restG = GLTFAffine.trs(rt, rr.gltf, rs)
            let restUSD = skeleton.skelToEntity.then(USDSkelTrack.affine(restG)).then(skeleton.entityToSkel)
            let restParts = Self.gltfAffine(restUSD).decomposed
            let restRUSD = TrackRotation(restParts.rotation)

            var rotKeys: ([CurveKey], [CurveKey], [CurveKey]) = ([], [], [])
            var transKeys: ([CurveKey], [CurveKey], [CurveKey]) = ([], [], [])
            var scaleKeys: ([CurveKey], [CurveKey], [CurveKey]) = ([], [], [])
            var hasRot = false, hasTrans = false, hasScale = false

            for (ti, sample) in samples.enumerated() {
                let tick = sample.tick
                let tv: V3 = (sampledT[ti].flatMap { aIdx < $0.count ? $0[aIdx] : nil }) ?? restParts.translation
                let rv: TrackRotation = (sampledR[ti].flatMap { aIdx < $0.count ? $0[aIdx] : nil }) ?? restRUSD
                let sv: V3 = (sampledS[ti].flatMap { aIdx < $0.count ? $0[aIdx] : nil }) ?? restParts.scale

                let posedUSD = USDSkelTrack.affine(GLTFAffine.trs(tv, rv.gltf, sv))
                let posedEnt = skeleton.entityToSkel.then(posedUSD).then(skeleton.skelToEntity)
                let posedParts = Self.gltfAffine(posedEnt).decomposed
                let deltaR = (rr.conjugate * TrackRotation(posedParts.rotation)).normalized.angles

                let rx = min(PoseClip.rotationLimit, max(-PoseClip.rotationLimit, deltaR[0]))
                let ry = min(PoseClip.rotationLimit, max(-PoseClip.rotationLimit, deltaR[1]))
                let rz = min(PoseClip.rotationLimit, max(-PoseClip.rotationLimit, deltaR[2]))
                if abs(rx) > 1e-6 || abs(ry) > 1e-6 || abs(rz) > 1e-6 { hasRot = true }
                rotKeys.0.append(CurveKey(tick: tick, value: rx, interpolation: .linear))
                rotKeys.1.append(CurveKey(tick: tick, value: ry, interpolation: .linear))
                rotKeys.2.append(CurveKey(tick: tick, value: rz, interpolation: .linear))

                let dtx = Double(posedParts.translation.x - rt.x)
                let dty = Double(posedParts.translation.y - rt.y)
                let dtz = Double(posedParts.translation.z - rt.z)
                let tx = min(PoseClip.translationLimit, max(-PoseClip.translationLimit, dtx))
                let ty = min(PoseClip.translationLimit, max(-PoseClip.translationLimit, dty))
                let tz = min(PoseClip.translationLimit, max(-PoseClip.translationLimit, dtz))
                if abs(tx) > 1e-6 || abs(ty) > 1e-6 || abs(tz) > 1e-6 { hasTrans = true }
                transKeys.0.append(CurveKey(tick: tick, value: tx, interpolation: .linear))
                transKeys.1.append(CurveKey(tick: tick, value: ty, interpolation: .linear))
                transKeys.2.append(CurveKey(tick: tick, value: tz, interpolation: .linear))

                let lo = PoseClip.scaleRange.lowerBound, hi = PoseClip.scaleRange.upperBound
                let dsx = rs.x == 0 ? 1.0 : Double(posedParts.scale.x / rs.x)
                let dsy = rs.y == 0 ? 1.0 : Double(posedParts.scale.y / rs.y)
                let dsz = rs.z == 0 ? 1.0 : Double(posedParts.scale.z / rs.z)
                let sx = min(hi, max(lo, dsx))
                let sy = min(hi, max(lo, dsy))
                let sz = min(hi, max(lo, dsz))
                if abs(sx - 1) > 1e-6 || abs(sy - 1) > 1e-6 || abs(sz - 1) > 1e-6 { hasScale = true }
                scaleKeys.0.append(CurveKey(tick: tick, value: sx, interpolation: .linear))
                scaleKeys.1.append(CurveKey(tick: tick, value: sy, interpolation: .linear))
                scaleKeys.2.append(CurveKey(tick: tick, value: sz, interpolation: .linear))
            }
            if hasRot || hasTrans || hasScale {
                let name = skeleton.skeleton.joints[sIdx].name
                jointCurves.append(JointCurves(
                    joint: name,
                    rotation: hasRot ? [Curve(keys: rotKeys.0), Curve(keys: rotKeys.1), Curve(keys: rotKeys.2)] : nil,
                    translation: hasTrans ? [Curve(keys: transKeys.0), Curve(keys: transKeys.1), Curve(keys: transKeys.2)] : nil,
                    scale: hasScale ? [Curve(keys: scaleKeys.0), Curve(keys: scaleKeys.1), Curve(keys: scaleKeys.2)] : nil
                ))
            }
        }

        var morphCurves: [MorphCurve] = []
        if let wAttr, !animShapes.isEmpty {
            var targetLookup: [String: (node: String, index: Int)] = [:]
            for part in parts {
                for (tIdx, target) in part.targets.enumerated() where targetLookup[target.name] == nil {
                    targetLookup[target.name] = (part.nodeName, tIdx)
                }
            }
            let sampledW: [[Double]?] = samples.map { wAttr.interpolated(at: $0.time)?.numbers }
            var seenMorph = Set<String>()
            for (sIdx, shapeName) in animShapes.enumerated() {
                guard let match = targetLookup[shapeName] else { continue }
                let id = "\(match.node)#\(match.index)"
                guard seenMorph.insert(id).inserted else { continue }
                var keys: [CurveKey] = []
                var any = false
                for (ti, sample) in samples.enumerated() {
                    let raw = (sampledW[ti].flatMap { sIdx < $0.count ? $0[sIdx] : nil }) ?? 0
                    let v = raw.isFinite ? min(PoseClip.weightLimit, max(-PoseClip.weightLimit, raw)) : 0
                    if abs(v) > 1e-6 { any = true }
                    keys.append(CurveKey(tick: sample.tick, value: v, interpolation: .linear))
                }
                if any {
                    morphCurves.append(MorphCurve(node: match.node, target: match.index, curve: Curve(keys: keys)))
                }
            }
        }

        guard !jointCurves.isEmpty || !morphCurves.isEmpty else { return nil }
        return PoseClip(model: modelKey, duration: duration, loop: true,
                        joints: jointCurves, morphs: morphCurves.isEmpty ? nil : morphCurves)
    }
}
