import Foundation

public struct AlembicExport: Sendable {
    public let data: Data
    public let objects: [String]
    public let samples: Int
    public let seconds: Double
    public let warnings: [String]
}

/// A geometry cache is a presentation bake. It intentionally carries no
/// physics, control rig or project dependencies.
public extension Game {
    func exportAlembic(root: String? = nil, ticks: Int? = nil, stride: Int = 1, sequence: String? = nil) throws -> AlembicExport {
        if let root, entities[root] == nil { throw ModelingError("Unknown Alembic export root \(root)") }
        guard (0...216_000).contains(ticks ?? 0), (1...600).contains(stride) else {
            throw ModelingError("Use 0…216000 Alembic ticks and a stride of 1…600")
        }
        let game = try fork()
        var end = ticks ?? 0
        if let sequence {
            guard let shot = game.cutscenes[sequence] else { throw ModelingError("Unknown sequence \(sequence)") }
            end = min(ticks ?? (shot.duration - 1), shot.duration - 1)
            try game.playCutscene(sequence)
        }
        guard (0...216_000).contains(end) else { throw ModelingError("The Alembic range exceeds 216000 ticks") }
        var writer = ABCWriter()
        var tick = 0
        while true {
            try Task.checkCancellation()
            try writer.capture(game, root: root, time: Double(tick) / 60)
            if tick == end { break }
            let delta = min(stride, end - tick)
            game.step(ticks: delta)
            tick += delta
        }
        return writer.finish()
    }
}

struct ABCWriter {
    // High bit distinguishes a data block from a group. The offset zero
    // with that bit set denotes an empty block (implicit array dimensions).
    static let empty: UInt64 = 1 << 63
    var file = Data([79, 103, 97, 119, 97, 255, 0, 1] + [UInt8](repeating: 0, count: 8))
    var times: [Double] = []
    var paths: [String] = []
    var objects: [UInt64] = []
    var headers = Data()
    var remaining = 8_388_608

    struct Surface {
        let name: String
        var fixedPoints = true, fixedCorners = true
        var layout: Mesh.Topology?
        var reversePoints = false
        var indices: [UInt32] = []
        var uv: [Float] = []
        var faces: [UInt64] = []
        var counts: [UInt64] = []
        var coordinates: [UInt64] = []
        var positions: [UInt64] = []
        var normals: [UInt64] = []
        var bounds: [UInt64] = []
    }
    var surfaces: [Surface] = []

    mutating func block(_ bytes: Data) -> UInt64 {
        if bytes.isEmpty { return Self.empty }
        let pointer = UInt64(file.count) | Self.empty
        file.abcWord(UInt64(bytes.count))
        file.append(bytes)
        return pointer
    }

    mutating func group(_ refs: [UInt64]) -> UInt64 {
        if refs.isEmpty { return 0 }
        let offset = UInt64(file.count)
        file.abcWord(UInt64(refs.count))
        file.append(refs.withUnsafeBytes { Data($0) })
        return offset
    }

    mutating func sample<T: BitwiseCopyable>(_ values: [T]) -> UInt64 {
        let bytes = values.withUnsafeBytes { Data($0) }
        return block(bytes.abcDigest + bytes)
    }

    mutating func capture(_ game: Game, root: String?, time: Double) throws {
        var part = 0
        let order = game.exportOrder(root: root)
        // Rigid debris becomes independent entities. Keep the wall and its
        // released blocks in one PolyMesh so its path survives the fracture.
        let walls = Set(order.filter { game.entities[$0]?.fracture != nil })
        var debris: [String: [String]] = [:]
        if !walls.isEmpty {
            for (id, entity) in game.entities where entity.fragment != nil {
                if let cut = id.range(of: "/rubble:", options: .backwards) {
                    let owner = String(id[..<cut.lowerBound])
                    if walls.contains(owner) { debris[owner, default: []].append(id) }
                }
            }
        }
        let grouped = Set(debris.values.joined())
        for id in order where !grouped.contains(id) {
            guard let world = game.presentedEntity(id), world.hidden != true, world.camera == nil else { continue }
            let draws = game.draws(for: world, eye: world.position)
            if walls.contains(id) {
                var pieces = draws.map { (V3(world.position), $0) }
                for fragment in (debris[id] ?? []).sorted() {
                    guard let body = game.presentedEntity(fragment), body.hidden != true else { continue }
                    pieces += game.draws(for: body, eye: body.position).map { (V3(body.position), $0) }
                }
                try append(pieces, name: id + "_0", part: part, time: time)
                part += 1
            } else {
                let imported = game.model(world.mesh)?.alembic != nil
                for (number, draw) in draws.enumerated() where draw.mesh.indexCount > 0 {
                    try append([(V3(world.position), draw)], name: "\(id)_\(number)", part: part, time: time,
                               layout: imported ? draw.mesh.topology : nil)
                    part += 1
                }
            }
        }
        guard part > 0, part == surfaces.count else { throw ModelingError("Alembic needs the same visible polygon meshes at every sample") }
        times.append(time)
    }

    mutating func append(_ pieces: [(V3, Draw)], name: String, part: Int, time: Double, layout: Mesh.Topology? = nil) throws {
        if times.isEmpty { surfaces.append(Surface(name: name)) }
        guard part < surfaces.count, surfaces[part].name == name else {
            throw ModelingError("Alembic \(name) changes the visible object set at \(time)s")
        }
        // Imported face-varying data expands to one point per corner. Two
        // different source layouts can then have identical triangle buffers.
        // Assign a new point order at the cut, keeping each point's UV and
        // normal with it, so another reader can see the change of identity.
        if let layout {
            if let prior = surfaces[part].layout, prior !== layout {
                surfaces[part].reversePoints.toggle()
            }
            surfaces[part].layout = layout
        }
        let reverse = surfaces[part].reversePoints
        var points: [Float] = [], normals: [Float] = [], uv: [Float] = [], faces: [UInt32] = []
        var low = V3(repeating: Float.infinity), high = -low
        for (origin, draw) in pieces where draw.mesh.indexCount > 0 {
            let vertices = draw.mesh.vertices
            let cost = max(draw.mesh.indexCount, vertices.count)
            guard cost <= remaining else {
                throw ModelingError("Alembic exceeds 8M sampled corners. Reduce ticks, select a subtree or increase stride.")
            }
            remaining -= cost
            let base = UInt32(points.count / 3)
            for i in Swift.stride(from: 0, to: draw.mesh.indexCount, by: 3) {
                // Reverse triangle winding for Alembic.
                for j in [2, 1, 0] {
                    let point = draw.mesh.indices[i + j]
                    faces.append(base + (reverse ? UInt32(vertices.count - 1) - point : point))
                }
            }
            for index in vertices.indices {
                let vertex = vertices[reverse ? vertices.count - 1 - index : index]
                let p = origin + draw.transform(vertex.position)
                let n = draw.transformNormal(vertex.normal)
                guard dot(p, p).isFinite, dot(n, n).isFinite, vertex.uv.x.isFinite, vertex.uv.y.isFinite else {
                    throw ModelingError("Invalid Alembic geometry on \(name)")
                }
                points += [p.x, p.y, p.z]
                normals += [n.x, n.y, n.z]
                uv += [vertex.uv.x, 1 - vertex.uv.y]
                for j in 0..<3 { low[j] = min(low[j], p[j]); high[j] = max(high[j], p[j]) }
            }
        }
        guard !faces.isEmpty else { throw ModelingError("Alembic \(name) has no faces at \(time)s") }
        var sizes = surfaces[part].counts.last, ids = surfaces[part].faces.last, coords = surfaces[part].coordinates.last
        if !times.isEmpty {
            if surfaces[part].indices.count != faces.count { surfaces[part].fixedCorners = false }
            if surfaces[part].uv.count != uv.count { surfaces[part].fixedPoints = false }
        }
        if surfaces[part].indices != faces {
            if surfaces[part].indices.count != faces.count {
                sizes = sample([Int32](repeating: 3, count: faces.count / 3))
            }
            ids = sample(faces)
            surfaces[part].indices = faces
        }
        if surfaces[part].uv != uv {
            coords = sample(uv)
            surfaces[part].uv = uv
        }
        guard let sizes, let ids, let coords else { throw ModelingError("Incomplete Alembic surface \(name)") }
        surfaces[part].counts.append(sizes)
        surfaces[part].faces.append(ids)
        surfaces[part].coordinates.append(coords)
        let p = sample(points), n = sample(normals)
        let box = sample([low.x, low.y, low.z, high.x, high.y, high.z].map(Double.init))
        surfaces[part].positions.append(p)
        surfaces[part].normals.append(n)
        surfaces[part].bounds.append(box)
    }

    // Property headers always use four-byte size fields and inline metadata.
    // A constant array owns one sample. Animated channels use clock one.
    func header(_ name: String, flags: UInt32, count: Int, metadata: String) -> Data {
        var bytes = Data()
        var code = flags | 8
        if !metadata.isEmpty { code |= 255 << 20 }
        // Bit 8 selects the clock. Bit 7 is part of the POD tag (e.g. Int32 face indices).
        if count > 0 { code |= count > 1 ? 0x100 : 0x800 }
        bytes.abcWord(code)
        if count > 0 { bytes.abcWord(UInt32(count)) }
        if count > 1 { bytes.abcWord(UInt32(1)) }
        bytes.abcString(name)
        if !metadata.isEmpty { bytes.abcString(metadata) }
        return bytes
    }

    mutating func mesh(_ surface: Surface, name: String) -> UInt64 {
        var properties: [UInt64] = [], descriptions = Data()
        func add(_ key: String, pod: UInt32, extent: UInt32, refs: [UInt64], metadata: String = "", scalar: Bool = false) {
            let topology = key == ".faceIndices" || key == ".faceCounts"
            let uniform = scalar || (topology ? surface.fixedCorners : surface.fixedPoints)
            let flags: UInt32 = (pod << 4) | (extent << 12) | (uniform ? 0x400 : 0) | (scalar ? 1 : 2)
            descriptions.append(header(key, flags: flags, count: refs.count, metadata: metadata))
            let entries = scalar ? refs : refs.flatMap { [$0, Self.empty] }
            properties.append(group(entries))
        }
        func samples(_ refs: [UInt64]) -> [UInt64] {
            refs.allSatisfy { $0 == refs[0] } ? [refs[0]] : refs
        }
        add(".selfBnds", pod: 11, extent: 6, refs: surface.bounds, metadata: "interpretation=box", scalar: true)
        add("P", pod: 10, extent: 3, refs: surface.positions, metadata: "geoScope=vtx;interpretation=point")
        add(".faceIndices", pod: 6, extent: 1, refs: samples(surface.faces))
        add(".faceCounts", pod: 6, extent: 1, refs: samples(surface.counts))
        let param = "arrayExtent=1;geoScope=vtx;isGeomParam=true;podExtent="
        add("N", pod: 10, extent: 3, refs: surface.normals, metadata: param + "3;podName=float32_t;interpretation=normal")
        add("uv", pod: 10, extent: 2, refs: samples(surface.coordinates), metadata: param + "2;podName=float32_t;interpretation=vector;isUV=1")
        let propertyHeaders = block(descriptions)
        let geometry = group(properties + [propertyHeaders])
        let schema = "schema=AbcGeom_PolyMesh_v1;schemaBaseType=AbcGeom_GeomBase_v1"
        let compound = block(header(".geom", flags: 0, count: 0, metadata: schema))
        let fields = group([geometry, compound])
        headers.abcString(name)
        headers.append(255)
        headers.abcString(schema + ";schemaObjTitle=AbcGeom_PolyMesh_v1:.geom")
        let hashes = block(Data(repeating: 0, count: 32))
        return group([fields, hashes])
    }

    mutating func finish() -> AlembicExport {
        for (i, surface) in surfaces.enumerated() {
            let stem = surface.name.map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "_" }
            let name = "mesh_\(i)_\(String(stem.prefix(100)))"
            let object = mesh(surface, name: name)
            paths.append(name)
            objects.append(object)
        }
        headers.append(Data(repeating: 0, count: 32))
        let children = block(headers)
        let scene = group([0] + objects + [children])
        var clocks = Data()
        func clock(_ period: Double, _ starts: [Double]) {
            clocks.abcWord(UInt32(starts.count))
            clocks.abcWord(period.bitPattern)
            clocks.abcWord(UInt32(starts.count))
            for second in starts { clocks.abcWord(second.bitPattern) }
        }
        clock(1, [0])
        if times.count > 1 { clock(Double.greatestFiniteMagnitude / 32, times) }
        let version = block(Data(repeating: 0, count: 4))
        var library = Data()
        library.abcWord(UInt32(10808))
        let release = block(library)
        let info = block(Data("_ai_Application=Meridian".utf8))
        let sampling = block(clocks)
        let root = group([version, release, scene, info, sampling, Self.empty])
        withUnsafeBytes(of: root.littleEndian) { file.replaceSubrange(8..<16, with: $0) }
        return AlembicExport(data: file, objects: paths, samples: times.count, seconds: times.last ?? 0,
                             warnings: ["World-space polygon bake. Materials, rigs, cameras, lights and simulation controls are omitted."])
    }
}

private extension Data {
    mutating func abcWord<T: FixedWidthInteger>(_ word: T) {
        Swift.withUnsafeBytes(of: word.littleEndian) { append(contentsOf: $0) }
    }

    mutating func abcString(_ text: String) {
        abcWord(UInt32(text.utf8.count))
        append(contentsOf: text.utf8)
    }

    // Ogawa numeric samples begin with a zero-seed MurmurHash3 x64-128
    // digest. Readers use this key to share samples across properties.
    var abcDigest: Data {
        let c1: UInt64 = 0x87c37b91114253d5, c2: UInt64 = 0x4cf5ad432745937f
        func rotate(_ x: UInt64, _ bits: Int) -> UInt64 { (x << bits) | (x >> (64 - bits)) }
        func finish(_ x: UInt64) -> UInt64 {
            let a = (x ^ (x >> 33)) &* 0xff51afd7ed558ccd
            let b = (a ^ (a >> 33)) &* 0xc4ceb9fe1a85ec53
            return b ^ (b >> 33)
        }
        var a: UInt64 = 0, b: UInt64 = 0
        withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in Swift.stride(from: 0, to: count, by: 16) {
                let n = Swift.min(count - i, 16)
                func word(_ offset: Int) -> UInt64 {
                    if n >= offset + 8 { return raw.loadUnaligned(fromByteOffset: i + offset, as: UInt64.self) }
                    var x: UInt64 = 0
                    if offset < n { for j in offset..<n { x |= UInt64(raw[i + j]) << ((j - offset) * 8) } }
                    return x
                }
                a ^= rotate(word(0) &* c1, 31) &* c2
                if n == 16 { a = (rotate(a, 27) &+ b) &* 5 &+ 0x52dce729 }
                b ^= rotate(word(8) &* c2, 33) &* c1
                if n == 16 { b = (rotate(b, 31) &+ a) &* 5 &+ 0x38495ab5 }
            }
        }
        a ^= UInt64(count)
        b ^= UInt64(count)
        a &+= b
        b &+= a
        a = finish(a)
        b = finish(b)
        a &+= b
        b &+= a
        var key = Data()
        key.abcWord(a)
        key.abcWord(b)
        return key
    }
}
