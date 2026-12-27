import Foundation

/// Summary returned when exporting a `SmokeVolume` domain to OpenVDB `.vdb`.
public struct OpenVDBExportReport: Codable, Equatable, Sendable {
    public let path: String
    public let entity: String
    public let resolution: [Int]
    public let grids: [String]
    public let activeVoxels: Int
    public let leafNodes: Int
    public let bytes: Int

    public init(path: String, entity: String, resolution: [Int], grids: [String],
                activeVoxels: Int, leafNodes: Int, bytes: Int) {
        self.path = path
        self.entity = entity
        self.resolution = resolution
        self.grids = grids
        self.activeVoxels = activeVoxels
        self.leafNodes = leafNodes
        self.bytes = bytes
    }
}

/// Pure-Foundation OpenVDB file format version 224 writer (little-endian, `COMPRESS_NONE`,
/// `Tree_float_5_4_3`). Writes sparse trees omitting completely empty 8x8x8 leaf nodes.
enum OpenVDBExport {
    static let magic: [UInt8] = [0x20, 0x42, 0x44, 0x56, 0x00, 0x00, 0x00, 0x00] // " BDV\0\0\0\0"
    static let fileVersion: UInt32 = 224
    static let libraryMajor: UInt32 = 10
    static let libraryMinor: UInt32 = 0
    static let compressionNone: UInt32 = 0
    static let gridTypeFloat543 = "Tree_float_5_4_3"

    struct GridInput {
        let name: String
        let values: [Float] // Z-slowest, Y-middle, X-fastest: k * nx * ny + j * nx + i
    }

    struct Encoded {
        let data: Data
        let affineMatrix: [Double]
        let grids: [String]
        let activeVoxels: Int
        let leafNodes: Int
    }

    /// OpenVDB `AffineMap` 4x4 row-vector matrix (`p_world = [i, j, k, 1] * M`) placing
    /// cell-centered voxel `(i, j, k)` at its exact world-space center inside `[-0.5, 0.5]^3 * scale`.
    static func worldAffineMatrix(position: D3, basis: Basis, scale: V3, nx: Int, ny: Int, nz: Int) -> [Double] {
        let sx = max(1e-4, abs(Double(scale.x)))
        let sy = max(1e-4, abs(Double(scale.y)))
        let sz = max(1e-4, abs(Double(scale.z)))
        let dx = sx / Double(max(1, nx))
        let dy = sy / Double(max(1, ny))
        let dz = sz / Double(max(1, nz))
        let rx = basis.x * dx
        let ry = basis.y * dy
        let rz = basis.z * dz
        let origin = position
            + basis.x * (-0.5 * sx + 0.5 * dx)
            + basis.y * (-0.5 * sy + 0.5 * dy)
            + basis.z * (-0.5 * sz + 0.5 * dz)
        return [
            rx.x, rx.y, rx.z, 0,
            ry.x, ry.y, ry.z, 0,
            rz.x, rz.y, rz.z, 0,
            origin.x, origin.y, origin.z, 1
        ]
    }

    /// OpenVDB `AffineMap` 4x4 row-vector matrix mapping cell-centered voxel `(i, j, k)` into
    /// entity-local `[-0.5, 0.5]^3` (used inside `UsdVol` so `xformOp:transform` is not doubled).
    static func localAffineMatrix(nx: Int, ny: Int, nz: Int) -> [Double] {
        worldAffineMatrix(position: .zero, basis: Basis(x: D3(1, 0, 0), y: D3(0, 1, 0), z: D3(0, 0, 1)),
                          scale: V3(1, 1, 1), nx: nx, ny: ny, nz: nz)
    }

    private struct LeafNode {
        let bit4: Int
        var valueMask: [UInt64] // 8 words = 512 bits
        let origin: Int         // First cell in the original X-fastest grid
    }

    private struct InternalNode4 {
        let bit5: Int
        var childMask: [UInt64] // 64 words = 4096 bits
        var leaves: [LeafNode]  // sorted by bit4 ascending
    }

    private struct InternalNode5 {
        let ox, oy, oz: Int32   // multiple of 4096
        var childMask: [UInt64] // 512 words = 32768 bits
        var children: [InternalNode4] // sorted by bit5 ascending
    }

    private struct RootKey: Hashable, Comparable {
        let rx, ry, rz: Int
        static func < (lhs: RootKey, rhs: RootKey) -> Bool {
            if lhs.rx != rhs.rx { return lhs.rx < rhs.rx }
            if lhs.ry != rhs.ry { return lhs.ry < rhs.ry }
            return lhs.rz < rhs.rz
        }
    }

    private struct SparseTree {
        let nodes5: [InternalNode5]
        let activeVoxels: Int
        let leafCount: Int
        let minX, minY, minZ: Int32
        let maxX, maxY, maxZ: Int32
    }

    private static func buildTree(values: [Float], nx: Int, ny: Int, nz: Int) -> SparseTree {
        guard nx > 0 && ny > 0 && nz > 0 && values.count == nx * ny * nz else {
            return SparseTree(nodes5: [], activeVoxels: 0, leafCount: 0, minX: 0, minY: 0, minZ: 0, maxX: -1, maxY: -1, maxZ: -1)
        }
        let strideZ = nx * ny
        let lxCount = (nx + 7) >> 3
        let lyCount = (ny + 7) >> 3
        let lzCount = (nz + 7) >> 3

        var grouped: [RootKey: [Int: [LeafNode]]] = [:]
        var activeVoxels = 0
        var leafCount = 0
        var minX = Int32.max, minY = Int32.max, minZ = Int32.max
        var maxX = Int32.min, maxY = Int32.min, maxZ = Int32.min

        values.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            for lx in 0..<lxCount {
                let x0 = lx << 3
                let x1 = min(nx, x0 + 8)
                for ly in 0..<lyCount {
                    let y0 = ly << 3
                    let y1 = min(ny, y0 + 8)
                    for lz in 0..<lzCount {
                        let z0 = lz << 3
                        let z1 = min(nz, z0 + 8)
                        var mask = [UInt64](repeating: 0, count: 8)
                        var leafActive = 0
                        for x in x0..<x1 {
                            let dx = (x & 7) << 6
                            for y in y0..<y1 {
                                let dxy = dx | ((y & 7) << 3)
                                let rowBase = y * nx + x
                                for z in z0..<z1 {
                                    let raw = ptr[z * strideZ + rowBase]
                                    guard raw.isFinite && raw != 0 else { continue }
                                    let off = dxy | (z & 7)
                                    mask[off >> 6] |= UInt64(1) << (off & 63)
                                    leafActive += 1
                                    let ix = Int32(x), iy = Int32(y), iz = Int32(z)
                                    if ix < minX { minX = ix }; if ix > maxX { maxX = ix }
                                    if iy < minY { minY = iy }; if iy > maxY { maxY = iy }
                                    if iz < minZ { minZ = iz }; if iz > maxZ { maxZ = iz }
                                }
                            }
                        }
                        guard leafActive > 0 else { continue }
                        activeVoxels += leafActive
                        leafCount += 1
                        let rKey = RootKey(rx: x0 >> 12, ry: y0 >> 12, rz: z0 >> 12)
                        let bit5 = (((x0 >> 7) & 31) << 10) | (((y0 >> 7) & 31) << 5) | ((z0 >> 7) & 31)
                        let bit4 = ((lx & 15) << 8) | ((ly & 15) << 4) | (lz & 15)
                        grouped[rKey, default: [:]][bit5, default: []].append(
                            LeafNode(bit4: bit4, valueMask: mask, origin: z0 * strideZ + y0 * nx + x0)
                        )
                    }
                }
            }
        }

        if activeVoxels == 0 {
            return SparseTree(nodes5: [], activeVoxels: 0, leafCount: 0, minX: 0, minY: 0, minZ: 0, maxX: -1, maxY: -1, maxZ: -1)
        }

        var nodes5: [InternalNode5] = []
        nodes5.reserveCapacity(grouped.count)
        for rKey in grouped.keys.sorted() {
            let byBit5 = grouped[rKey]!
            var mask5 = [UInt64](repeating: 0, count: 512)
            var children4: [InternalNode4] = []
            children4.reserveCapacity(byBit5.count)
            for bit5 in byBit5.keys.sorted() {
                mask5[bit5 >> 6] |= UInt64(1) << (bit5 & 63)
                let sortedLeaves = byBit5[bit5]!.sorted { $0.bit4 < $1.bit4 }
                var mask4 = [UInt64](repeating: 0, count: 64)
                for leaf in sortedLeaves {
                    mask4[leaf.bit4 >> 6] |= UInt64(1) << (leaf.bit4 & 63)
                }
                children4.append(InternalNode4(bit5: bit5, childMask: mask4, leaves: sortedLeaves))
            }
            nodes5.append(InternalNode5(
                ox: Int32(rKey.rx << 12),
                oy: Int32(rKey.ry << 12),
                oz: Int32(rKey.rz << 12),
                childMask: mask5,
                children: children4
            ))
        }
        return SparseTree(nodes5: nodes5, activeVoxels: activeVoxels, leafCount: leafCount,
                          minX: minX, minY: minY, minZ: minZ, maxX: maxX, maxY: maxY, maxZ: maxZ)
    }

    private static func deterministicUUID(grids: [GridInput], nx: Int, ny: Int, nz: Int, matrix: [Double]) -> [UInt8] {
        var sha = SHA256Digest()
        sha.update("meridian-openvdb-224")
        sha.update(values: [Int64(nx).littleEndian, Int64(ny).littleEndian, Int64(nz).littleEndian])
        sha.update(values: matrix.map { $0.bitPattern.littleEndian })
        for g in grids {
            sha.update(g.name)
            g.values.withUnsafeBufferPointer { buf in
                if let ptr = buf.baseAddress {
                    for i in 0..<buf.count {
                        let v = ptr[i]
                        if v.isFinite && v != 0 {
                            sha.update(values: [UInt32(i).littleEndian, v.bitPattern.littleEndian])
                        }
                    }
                }
            }
        }
        let hex = Array(sha.finish().prefix(32).utf8)
        // Format 32 lowercase hex bytes as 8-4-4-4-12 (36 ASCII bytes).
        var out: [UInt8] = []
        out.reserveCapacity(36)
        for i in 0..<32 {
            if i == 8 || i == 12 || i == 16 || i == 20 { out.append(0x2D) } // '-'
            out.append(hex[i])
        }
        return out
    }

    private static func appendString(_ s: String, to out: inout [UInt8]) {
        let utf8 = Array(s.utf8)
        out.appendLE(UInt32(utf8.count))
        out.append(contentsOf: utf8)
    }

    private static func appendMetaString(_ key: String, _ value: String, to out: inout [UInt8]) {
        appendString(key, to: &out)
        appendString("string", to: &out)
        appendString(value, to: &out)
    }

    private static func appendMetaInt64(_ key: String, _ value: Int64, to out: inout [UInt8]) {
        appendString(key, to: &out)
        appendString("int64", to: &out)
        out.appendLE(UInt32(8))
        out.appendLE(value)
    }

    private static func appendMetaVec3i(_ key: String, _ x: Int32, _ y: Int32, _ z: Int32, to out: inout [UInt8]) {
        appendString(key, to: &out)
        appendString("vec3i", to: &out)
        out.appendLE(UInt32(12))
        out.appendLE(x)
        out.appendLE(y)
        out.appendLE(z)
    }

    private static func patchInt64(_ value: Int64, at offset: Int, in out: inout [UInt8]) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { raw in
            for i in 0..<8 { out[offset + i] = raw[i] }
        }
    }

    private static func appendZeros(_ count: Int, to out: inout [UInt8]) {
        out.append(contentsOf: repeatElement(UInt8(0), count: count))
    }

    static func encode(grids: [GridInput], nx: Int, ny: Int, nz: Int, affineMatrix: [Double]) -> Encoded {
        precondition(affineMatrix.count == 16)
        let trees = grids.map { buildTree(values: $0.values, nx: nx, ny: ny, nz: nz) }
        var totalActive = 0
        var totalLeaves = 0
        for t in trees {
            totalActive += t.activeVoxels
            totalLeaves += t.leafCount
        }
        var out: [UInt8] = []
        // Reserve topology too. Crossing axis 128 can add seven more internal
        // nodes per grid, and even a single leaf requires a complete root child.
        let roots = trees.reduce(0) { $0 + $1.nodes5.count }
        let children = trees.reduce(0) { sum, tree in
            sum + tree.nodes5.reduce(0) { $0 + $1.children.count }
        }
        out.reserveCapacity(128 + grids.count * 4096 + roots * 139_276 + children * 17_408 + totalLeaves * 2176)

        // File header (57 bytes): magic(8), fileVersion(4), libMajor(4), libMinor(4), hasGridOffsets(1), uuid(36).
        out.append(contentsOf: magic)
        out.appendLE(fileVersion)
        out.appendLE(libraryMajor)
        out.appendLE(libraryMinor)
        out.append(UInt8(1))
        out.append(contentsOf: deterministicUUID(grids: grids, nx: nx, ny: ny, nz: nz, matrix: affineMatrix))

        // File-level MetaMap (empty) and grid count.
        out.appendLE(UInt32(0))
        out.appendLE(UInt32(grids.count))

        for (grid, tree) in zip(grids, trees) {
            // GridDescriptor header + placeholder stream offsets.
            appendString(grid.name, to: &out)
            appendString(gridTypeFloat543, to: &out)
            appendString("", to: &out) // instance parent
            let posOffset = out.count
            appendZeros(24, to: &out) // gridPos, blockPos, endPos (3 x Int64)

            let gridPos = Int64(out.count)
            // Per-grid compression flag (fileVersion >= 222).
            out.appendLE(compressionNone)

            // Grid MetaMap (sorted keys).
            out.appendLE(UInt32(7))
            appendMetaString("class", "fog volume", to: &out)
            appendMetaString("creator", "Meridian", to: &out)
            appendMetaVec3i("file_bbox_max", tree.maxX, tree.maxY, tree.maxZ, to: &out)
            appendMetaVec3i("file_bbox_min", tree.minX, tree.minY, tree.minZ, to: &out)
            appendMetaInt64("file_voxel_count", Int64(tree.activeVoxels), to: &out)
            appendMetaString("name", grid.name, to: &out)
            appendMetaString("value_type", "float", to: &out)

            // Transform: AffineMap (16 doubles, row-vector layout).
            appendString("AffineMap", to: &out)
            for m in affineMatrix {
                out.appendLE(m.bitPattern)
            }

            // Tree::writeTopology: bufferCount(u32), background(f32), numTiles(u32), numChildren(u32).
            out.appendLE(UInt32(1))
            out.appendLE(UInt32(0)) // background 0.0f
            out.appendLE(UInt32(0)) // numTiles
            out.appendLE(UInt32(tree.nodes5.count))

            for n5 in tree.nodes5 {
                out.appendLE(n5.ox)
                out.appendLE(n5.oy)
                out.appendLE(n5.oz)
                for w in n5.childMask { out.appendLE(w) }
                appendZeros(512 * 8, to: &out) // valueMask (all inactive tiles)
                appendZeros(32_768 * 4, to: &out) // tile union float values (background 0.0f)
                for n4 in n5.children {
                    for w in n4.childMask { out.appendLE(w) }
                    appendZeros(64 * 8, to: &out) // valueMask (all inactive tiles)
                    appendZeros(4_096 * 4, to: &out) // tile union float values (background 0.0f)
                    for leaf in n4.leaves {
                        for w in leaf.valueMask { out.appendLE(w) }
                    }
                }
            }

            let blockPos = Int64(out.count)
            // Tree::writeBuffers: leaf valueMask + 512 float values in identical depth-first ascending order.
            for n5 in tree.nodes5 {
                for n4 in n5.children {
                    for leaf in n4.leaves {
                        for w in leaf.valueMask { out.appendLE(w) }
                        // Gather from the original array in OpenVDB Z-fastest order.
                        // Only active offsets are in bounds on partial edge leaves.
                        for (x, mask) in leaf.valueMask.enumerated() {
                            for yz in 0..<64 {
                                if mask & (UInt64(1) << yz) == 0 {
                                    out.appendLE(UInt32(0))
                                } else {
                                    let index = leaf.origin + x + (yz >> 3) * nx + (yz & 7) * nx * ny
                                    out.appendLE(grid.values[index].bitPattern)
                                }
                            }
                        }
                    }
                }
            }

            let endPos = Int64(out.count)
            patchInt64(gridPos, at: posOffset, in: &out)
            patchInt64(blockPos, at: posOffset + 8, in: &out)
            patchInt64(endPos, at: posOffset + 16, in: &out)
        }

        return Encoded(data: Data(out), affineMatrix: affineMatrix, grids: grids.map(\.name), activeVoxels: totalActive, leafNodes: totalLeaves)
    }
}

extension Game {
    func encodeSmokeVDB(entity id: String, localSpace: Bool, includeFuel: Bool = false) throws -> (encoded: OpenVDBExport.Encoded, resolution: [Int]) {
        guard let raw = entities[id] else {
            throw SceneError.invalidEntity(id, reason: "does not exist")
        }
        guard let world = presentedEntity(id) ?? worldEntity(id),
              let settings = world.smokeVolume ?? raw.smokeVolume else {
            throw SceneError.invalidEntity(id, reason: "does not have a smokeVolume")
        }
        // Static fog needs only the density field. An absent plane is an empty
        // sparse tree, so exporting a domain never instantiates a solver.
        let state: SmokeGridState?
        if let live = smokeStates[id], live.nx == settings.nx, live.ny == settings.ny, live.nz == settings.nz {
            state = live
        } else {
            state = nil
        }
        let nx = settings.nx, ny = settings.ny, nz = settings.nz
        var density = state?.density ?? []
        let ambient = settings.resolvedAmbientDensity
        if ambient > 0 {
            if density.isEmpty { density = [Float](repeating: 0, count: settings.cellCount) }
            let amt = settings.resolvedNoiseAmount
            let ns = settings.resolvedNoiseScale
            let strideZ = nx * ny
            for k in 0..<nz {
                let w = (Float(k) + 0.5) / Float(nz)
                for j in 0..<ny {
                    let v = (Float(j) + 0.5) / Float(ny)
                    let row = k * strideZ + j * nx
                    for i in 0..<nx {
                        let u = (Float(i) + 0.5) / Float(nx)
                        if amt > 0 {
                            let rawN = SmokeNoise.fbm3D(u * ns, v * ns, w * ns)
                            let nt = saturate((rawN - 0.28) / 0.44)
                            let n = nt * nt * (3.0 - 2.0 * nt)
                            density[row + i] += ambient * ((1.0 - amt) + amt * n)
                        } else {
                            density[row + i] += ambient
                        }
                    }
                }
            }
        }
        var inputs: [OpenVDBExport.GridInput] = [
            .init(name: "density", values: density),
            .init(name: "temperature", values: state?.temperature ?? [])
        ]
        let fuel = state?.fuel ?? []
        if includeFuel || settings.kind != .smoke || fuel.contains(where: { $0.isFinite && $0 != 0 }) {
            inputs.append(.init(name: "fuel", values: fuel))
        }
        let matrix = localSpace
            ? OpenVDBExport.localAffineMatrix(nx: nx, ny: ny, nz: nz)
            : OpenVDBExport.worldAffineMatrix(position: world.position, basis: Basis(world), scale: world.scale,
                                              nx: nx, ny: ny, nz: nz)
        let encoded = OpenVDBExport.encode(grids: inputs, nx: nx, ny: ny, nz: nz, affineMatrix: matrix)
        return (encoded, settings.resolution)
    }

    /// Export a `SmokeVolume` entity's voxel grids to an uncompressed OpenVDB v224 `.vdb` file
    /// using an atomic write. The grid's `AffineMap` matches the domain's world-space voxel bounds.
    @discardableResult
    public func exportSmokeVDB(entity id: String, to url: URL) throws -> OpenVDBExportReport {
        let (encoded, resolution) = try encodeSmokeVDB(entity: id, localSpace: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded.data.write(to: url, options: .atomic)
        return OpenVDBExportReport(
            path: url.path,
            entity: id,
            resolution: resolution,
            grids: encoded.grids,
            activeVoxels: encoded.activeVoxels,
            leafNodes: encoded.leafNodes,
            bytes: encoded.data.count
        )
    }
}
