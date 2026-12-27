import Foundation

/// Compact IEEE-754 binary16 snapshot of one `SmokeGridState` stored inside `SimulationCache`.
/// Each field is packed in two byte planes (all low bytes, then all high bytes) so
/// `SimulationFrameCodec`'s per-byte XOR and zlib/RLE compression collapse sparse grids.
struct CachedSmokeGrid: Codable, Equatable, Sendable {
    static let fieldKeys: Set<String> = [
        "smokeDensity", "smokeTemperature", "smokeFuel", "smokeU", "smokeV", "smokeW"
    ]

    var nx: Int
    var ny: Int
    var nz: Int
    var stepTick: Int
    var hasActiveContent: Bool
    var smokeDensity: Data
    var smokeTemperature: Data
    var smokeFuel: Data?
    var smokeU: Data
    var smokeV: Data
    var smokeW: Data

    static func packHalfPlanes(_ values: [Float]) -> Data {
        let count = values.count
        guard count > 0 else { return Data() }
        var bytes = Data(count: count * 2)
        bytes.withUnsafeMutableBytes { raw in
            let dst = raw.bindMemory(to: UInt8.self)
            values.withUnsafeBufferPointer { src in
                guard let dp = dst.baseAddress, let sp = src.baseAddress else { return }
                let hi = dp + count
                for i in 0..<count {
                    let h = VolumeHalf.pack(sp[i])
                    dp[i] = UInt8(truncatingIfNeeded: h)
                    hi[i] = UInt8(truncatingIfNeeded: h >> 8)
                }
            }
        }
        return bytes
    }

    static func unpackHalfPlanes(_ data: Data, into target: inout [Float]) -> Bool {
        let count = target.count
        guard data.count == count * 2 else { return false }
        guard count > 0 else { return true }
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let hi = base + count
            target.withUnsafeMutableBufferPointer { dst in
                guard let dp = dst.baseAddress else { return }
                VolumeHalf.lut.withUnsafeBufferPointer { lutBuf in
                    let lut = lutBuf.baseAddress!
                    for i in 0..<count {
                        let bits = Int(base[i]) | (Int(hi[i]) << 8)
                        let v = lut[bits]
                        dp[i] = v.isFinite ? v : 0
                    }
                }
            }
        }
        return true
    }

    /// Deterministically linearly interpolate two byte-plane binary16 payloads of equal `count` elements.
    static func blendHalfPlanes(
        _ a: [UInt8], offsetA: Int,
        _ b: [UInt8], offsetB: Int,
        count: Int, t: Float, nearA: Bool,
        into out: inout [UInt8]
    ) {
        let base = out.count
        out.append(contentsOf: repeatElement(0, count: count * 2))
        guard count > 0 else { return }
        out.withUnsafeMutableBufferPointer { dst in
            a.withUnsafeBufferPointer { aBuf in
                b.withUnsafeBufferPointer { bBuf in
                    VolumeHalf.lut.withUnsafeBufferPointer { lutBuf in
                        guard let dp = dst.baseAddress,
                              let ap = aBuf.baseAddress,
                              let bp = bBuf.baseAddress,
                              let lut = lutBuf.baseAddress else { return }
                        let outLo = dp + base
                        let outHi = outLo + count
                        let aLo = ap + offsetA
                        let aHi = aLo + count
                        let bLo = bp + offsetB
                        let bHi = bLo + count
                        for i in 0..<count {
                            let la = aLo[i], ha = aHi[i]
                            let lb = bLo[i], hb = bHi[i]
                            if la == lb && ha == hb {
                                outLo[i] = la
                                outHi[i] = ha
                                continue
                            }
                            let va = lut[Int(la) | (Int(ha) << 8)]
                            let vb = lut[Int(lb) | (Int(hb) << 8)]
                            let vc = (va.isFinite && vb.isFinite) ? (va + (vb - va) * t) : (nearA ? va : vb)
                            let hc = VolumeHalf.pack(vc)
                            outLo[i] = UInt8(truncatingIfNeeded: hc)
                            outHi[i] = UInt8(truncatingIfNeeded: hc >> 8)
                        }
                    }
                }
            }
        }
    }

    /// Deterministic 64-bit FNV-1a revision over grid metadata and rendered scalar planes
    /// so `MetalVolumeCache` and `MetalRayRenderer` refresh cleanly on every distinct frame or sub-tick blend.
    func contentRevision(active: Bool) -> UInt64 {
        guard active else { return 0 }
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        @inline(__always) func mix(_ byte: UInt8) {
            h = (h ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        @inline(__always) func mixInt(_ value: Int) {
            var v = UInt64(bitPattern: Int64(value))
            for _ in 0..<8 {
                mix(UInt8(truncatingIfNeeded: v))
                v >>= 8
            }
        }
        mixInt(nx)
        mixInt(ny)
        mixInt(nz)
        mixInt(stepTick)
        smokeDensity.withUnsafeBytes { raw in
            for b in raw { mix(b) }
        }
        smokeTemperature.withUnsafeBytes { raw in
            for b in raw { mix(b) }
        }
        return h == 0 ? 1 : h
    }
}

extension SmokeGridState {
    func cachedSnapshot(includeFuel: Bool) -> CachedSmokeGrid {
        let storeFuel = includeFuel || fuel.contains(where: { $0 > 0 })
        return CachedSmokeGrid(
            nx: nx,
            ny: ny,
            nz: nz,
            stepTick: stepTick,
            hasActiveContent: hasActiveContent,
            smokeDensity: CachedSmokeGrid.packHalfPlanes(density),
            smokeTemperature: CachedSmokeGrid.packHalfPlanes(temperature),
            smokeFuel: storeFuel ? CachedSmokeGrid.packHalfPlanes(fuel) : nil,
            smokeU: CachedSmokeGrid.packHalfPlanes(u),
            smokeV: CachedSmokeGrid.packHalfPlanes(v),
            smokeW: CachedSmokeGrid.packHalfPlanes(w)
        )
    }

    init?(cached: CachedSmokeGrid) {
        let (x, y, z) = (cached.nx, cached.ny, cached.nz)
        guard SmokeVolume.validGrid(x, y, z) else { return nil }
        // Reject malformed planes before allocating any Float32 buffers.
        let scalarBytes = x * y * z * 2
        guard cached.smokeDensity.count == scalarBytes,
              cached.smokeTemperature.count == scalarBytes,
              cached.smokeFuel == nil || cached.smokeFuel?.count == scalarBytes,
              cached.smokeU.count == (x + 1) * y * z * 2,
              cached.smokeV.count == x * (y + 1) * z * 2,
              cached.smokeW.count == x * y * (z + 1) * 2 else { return nil }
        var state = SmokeGridState(nx: cached.nx, ny: cached.ny, nz: cached.nz)
        guard CachedSmokeGrid.unpackHalfPlanes(cached.smokeDensity, into: &state.density),
              CachedSmokeGrid.unpackHalfPlanes(cached.smokeTemperature, into: &state.temperature),
              CachedSmokeGrid.unpackHalfPlanes(cached.smokeU, into: &state.u),
              CachedSmokeGrid.unpackHalfPlanes(cached.smokeV, into: &state.v),
              CachedSmokeGrid.unpackHalfPlanes(cached.smokeW, into: &state.w) else { return nil }
        if let fuelData = cached.smokeFuel {
            guard CachedSmokeGrid.unpackHalfPlanes(fuelData, into: &state.fuel) else { return nil }
        }
        var anyNonZero = false
        for i in state.density.indices {
            if state.density[i] > 0 || state.temperature[i] > 0 || state.fuel[i] > 0 {
                anyNonZero = true
                break
            }
        }
        state.stepTick = max(0, cached.stepTick)
        state.hasActiveContent = anyNonZero
        state.revision = cached.contentRevision(active: anyNonZero)
        self = state
    }
}

/// Exact IEEE-754 Float32 binary codec for the single trailing `SMCK` resume
/// checkpoint written by `SimulationBake.finish()`. Preserves every carried field
/// (including exact `-0.0` bit patterns) using 4-byte-plane transposition so
/// resumed or extended bakes match an uninterrupted run bit-for-bit while keeping
/// per-frame `FRAM` chunks in compact binary16.
enum ExactSmokeCheckpoint {
    private static let magic = Array("MSMK".utf8)
    private static let version: UInt8 = 1
    static let headerSize = 9 // 4-byte magic + u8 version + u32 entry count
    private static let fixedEntryBytes = 4 * 3 + 8 + 8 + 4 + 4 + 1

    static func encode(_ states: [String: SmokeGridState]) -> [UInt8]? {
        guard !states.isEmpty else { return nil }
        let ids = states.keys.sorted()
        guard let count = UInt32(exactly: ids.count) else { return nil }
        // Reserve the carried planes once. Growing this byte array one plane
        // at a time can temporarily require a second full checkpoint.
        var capacity = headerSize
        for (id, state) in states {
            let faces = state.u.count + state.v.count + state.w.count
            capacity += 4 + id.utf8.count + fixedEntryBytes + 4 * (3 * state.density.count + faces)
        }
        var out = magic
        out.reserveCapacity(capacity)
        out.append(version)
        out.appendLE(count)
        for id in ids {
            let idBytes = Array(id.utf8)
            guard let state = states[id],
                  SmokeVolume.validGrid(state.nx, state.ny, state.nz),
                  state.stepTick >= 0,
                  let idLen = UInt32(exactly: idBytes.count) else { return nil }
            let cells = state.nx * state.ny * state.nz
            guard state.density.count == cells,
                  state.temperature.count == cells,
                  state.fuel.count == cells,
                  state.u.count == (state.nx + 1) * state.ny * state.nz,
                  state.v.count == state.nx * (state.ny + 1) * state.nz,
                  state.w.count == state.nx * state.ny * (state.nz + 1) else { return nil }
            let hasFuel = state.fuel.contains { $0.bitPattern != 0 }
            let flags: UInt8 = (state.hasActiveContent ? 1 : 0) | (hasFuel ? 2 : 0)
            out.appendLE(idLen)
            out.append(contentsOf: idBytes)
            out.appendLE(UInt32(state.nx))
            out.appendLE(UInt32(state.ny))
            out.appendLE(UInt32(state.nz))
            out.appendLE(Int64(state.stepTick))
            out.appendLE(state.revision)
            out.appendLE(state.preProjectionRMSDivergence.bitPattern)
            out.appendLE(state.postProjectionRMSDivergence.bitPattern)
            out.append(flags)
            packFloatPlanes(state.density, into: &out)
            packFloatPlanes(state.temperature, into: &out)
            if hasFuel { packFloatPlanes(state.fuel, into: &out) }
            packFloatPlanes(state.u, into: &out)
            packFloatPlanes(state.v, into: &out)
            packFloatPlanes(state.w, into: &out)
        }
        return out
    }

    static func decode(_ bytes: [UInt8], matching game: Game) -> [String: SmokeGridState]? {
        guard bytes.count >= headerSize,
              Array(bytes[0..<4]) == magic,
              bytes[4] == version else { return nil }
        guard let count = Int(exactly: bytes.readLE(UInt32.self, at: 5)),
              count <= game.smokeVolumeCount else { return nil }
        var cursor = headerSize
        var out = [String: SmokeGridState]()
        out.reserveCapacity(count)
        for _ in 0..<count {
            guard bytes.count - cursor >= 4,
                  let idLen = Int(exactly: bytes.readLE(UInt32.self, at: cursor)) else { return nil }
            cursor += 4
            guard bytes.count - cursor >= idLen,
                  let id = String(bytes: bytes[cursor..<(cursor + idLen)], encoding: .utf8),
                  out[id] == nil else { return nil }
            cursor += idLen
            guard bytes.count - cursor >= fixedEntryBytes else { return nil }
            guard let nx = Int(exactly: bytes.readLE(UInt32.self, at: cursor)),
                  let ny = Int(exactly: bytes.readLE(UInt32.self, at: cursor + 4)),
                  let nz = Int(exactly: bytes.readLE(UInt32.self, at: cursor + 8)) else { return nil }
            let rawTick = bytes.readLE(Int64.self, at: cursor + 12)
            let revision = bytes.readLE(UInt64.self, at: cursor + 20)
            let preRMS = Float(bitPattern: bytes.readLE(UInt32.self, at: cursor + 28))
            let postRMS = Float(bitPattern: bytes.readLE(UInt32.self, at: cursor + 32))
            let flags = bytes[cursor + 36]
            cursor += fixedEntryBytes
            guard flags <= 3,
                  rawTick >= 0, let stepTick = Int(exactly: rawTick),
                  preRMS.isFinite, postRMS.isFinite,
                  SmokeVolume.validGrid(nx, ny, nz),
                  let settings = game.entities[id]?.smokeVolume,
                  settings.nx == nx, settings.ny == ny, settings.nz == nz else { return nil }
            let hasFuel = (flags & 2) != 0
            let fields = (hasFuel ? 6 : 5) * nx * ny * nz + nx * ny + nx * nz + ny * nz
            guard fields * 4 <= bytes.count - cursor else { return nil }
            var state = SmokeGridState(nx: nx, ny: ny, nz: nz)
            guard unpackFloatPlanes(bytes, cursor: &cursor, into: &state.density),
                  unpackFloatPlanes(bytes, cursor: &cursor, into: &state.temperature),
                  (!hasFuel || unpackFloatPlanes(bytes, cursor: &cursor, into: &state.fuel)),
                  unpackFloatPlanes(bytes, cursor: &cursor, into: &state.u),
                  unpackFloatPlanes(bytes, cursor: &cursor, into: &state.v),
                  unpackFloatPlanes(bytes, cursor: &cursor, into: &state.w) else { return nil }
            state.stepTick = stepTick
            state.revision = revision
            state.preProjectionRMSDivergence = preRMS
            state.postProjectionRMSDivergence = postRMS
            state.hasActiveContent = (flags & 1) != 0
            out[id] = state
        }
        guard cursor == bytes.count else { return nil }
        return out
    }

    private static func packFloatPlanes(_ values: [Float], into out: inout [UInt8]) {
        let count = values.count
        guard count > 0 else { return }
        let base = out.count
        out.append(contentsOf: repeatElement(0, count: count * 4))
        out.withUnsafeMutableBufferPointer { dst in
            values.withUnsafeBufferPointer { src in
                guard let dp = dst.baseAddress, let sp = src.baseAddress else { return }
                let p0 = dp + base
                let p1 = p0 + count
                let p2 = p1 + count
                let p3 = p2 + count
                for i in 0..<count {
                    let bits = sp[i].bitPattern
                    p0[i] = UInt8(truncatingIfNeeded: bits)
                    p1[i] = UInt8(truncatingIfNeeded: bits >> 8)
                    p2[i] = UInt8(truncatingIfNeeded: bits >> 16)
                    p3[i] = UInt8(truncatingIfNeeded: bits >> 24)
                }
            }
        }
    }

    private static func unpackFloatPlanes(_ bytes: [UInt8], cursor: inout Int, into target: inout [Float]) -> Bool {
        let count = target.count
        let needed = count * 4
        guard needed <= bytes.count - cursor else { return false }
        guard count > 0 else { return true }
        let start = cursor
        cursor += needed
        var allFinite = true
        bytes.withUnsafeBufferPointer { src in
            target.withUnsafeMutableBufferPointer { dst in
                guard let sp = src.baseAddress, let dp = dst.baseAddress else { return }
                let p0 = sp + start
                let p1 = p0 + count
                let p2 = p1 + count
                let p3 = p2 + count
                for i in 0..<count {
                    let bits = UInt32(p0[i])
                        | (UInt32(p1[i]) << 8)
                        | (UInt32(p2[i]) << 16)
                        | (UInt32(p3[i]) << 24)
                    let value = Float(bitPattern: bits)
                    if !value.isFinite {
                        allFinite = false
                        return
                    }
                    dp[i] = value
                }
            }
        }
        return allFinite
    }
}

extension Game {
    /// Capture live `Float32` smoke grids whose entity and dimensions match the scene.
    func exactSmokeSnapshot() -> [String: SmokeGridState]? {
        guard smokeVolumeCount > 0, !smokeStates.isEmpty else { return nil }
        var out: [String: SmokeGridState] = [:]
        for id in orderedSmokeVolumes {
            guard let settings = entities[id]?.smokeVolume,
                  let state = smokeStates[id],
                  state.nx == settings.nx, state.ny == settings.ny, state.nz == settings.nz else { continue }
            out[id] = state.checkpointState()
        }
        return out.isEmpty ? nil : out
    }

    /// Encode active smoke grids for `SimulationCache`. Returns `nil` when none exist so
    /// non-smoke scenes emit zero extra bytes and stay bit-identical.
    func encodedSmokeStates() -> [String: CachedSmokeGrid]? {
        guard smokeVolumeCount > 0, !smokeStates.isEmpty else { return nil }
        var out: [String: CachedSmokeGrid] = [:]
        for id in orderedSmokeVolumes {
            guard let settings = entities[id]?.smokeVolume,
                  let state = smokeStates[id],
                  state.nx == settings.nx, state.ny == settings.ny, state.nz == settings.nz else { continue }
            out[id] = state.cachedSnapshot(includeFuel: settings.kind != .smoke)
        }
        return out.isEmpty ? nil : out
    }

    /// Restore cached smoke grids matching the scene's current `SmokeVolume` entities.
    /// Missing entities, non-smoke entities, mismatched dimensions, or malformed payloads are skipped safely.
    func restoreCachedSmokeStates(_ cached: [String: CachedSmokeGrid]) {
        guard smokeVolumeCount > 0, !cached.isEmpty else { return }
        for id in orderedSmokeVolumes {
            guard let settings = entities[id]?.smokeVolume,
                  let grid = cached[id],
                  grid.nx == settings.nx, grid.ny == settings.ny, grid.nz == settings.nz,
                  let restored = SmokeGridState(cached: grid) else { continue }
            smokeStates[id] = restored
        }
    }
}
