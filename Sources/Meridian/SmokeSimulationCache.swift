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
        var bytes = [UInt8](repeating: 0, count: count * 2)
        bytes.withUnsafeMutableBufferPointer { dst in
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
        return Data(bytes)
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
        guard SmokeVolume.axisRange.contains(cached.nx),
              SmokeVolume.axisRange.contains(cached.ny),
              SmokeVolume.axisRange.contains(cached.nz) else { return nil }
        let total = Int64(cached.nx) * Int64(cached.ny) * Int64(cached.nz)
        guard total <= Int64(SmokeVolume.maximumCells) else { return nil }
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

extension Game {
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
