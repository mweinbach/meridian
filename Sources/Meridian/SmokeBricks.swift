import Foundation

/// Work on the most recent transport pass, including the interpolation halo.
public struct SmokeBrickReport: Codable, Equatable, Sendable {
    public let totalBricks, occupiedBricks, transportBricks, transportCells: Int
    public let scalarScratchBytes: Int
}

/// The cache carries exact, row-major fields. This transient index is rebuilt
/// from those fields without a threshold, even for subnormal cache values.
struct SmokeBricks: Sendable {
    let bx, by, bz: Int
    let occupied: [Bool]

    init(_ state: SmokeGridState) {
        let nx = state.nx, ny = state.ny, nz = state.nz
        bx = (nx + 7) / 8
        by = (ny + 7) / 8
        bz = (nz + 7) / 8
        var marks = [Bool](repeating: false, count: bx * by * bz)
        for k in 0..<nz {
            for j in 0..<ny {
                let row = (k * ny + j) * nx
                let base = ((k >> 3) * by + (j >> 3)) * bx
                for i in stride(from: 0, to: nx, by: 8) where !marks[base + (i >> 3)] {
                    for p in (row + i)..<(row + min(nx, i + 8)) {
                        if state.density[p] != 0 || state.temperature[p] != 0 || state.fuel[p] != 0 {
                            marks[base + (i >> 3)] = true
                            break
                        }
                    }
                }
            }
        }
        occupied = marks
    }

    /// Include face, edge and corner neighbors. A trilinear query within a
    /// marked brick can read the adjacent brick even with zero fluid velocity.
    func halo() -> [Bool] {
        var mask = occupied
        for index in occupied.indices where occupied[index] {
            let x = index % bx, y = (index / bx) % by, z = index / (bx * by)
            for k in max(0, z - 1)...min(bz - 1, z + 1) {
                for j in max(0, y - 1)...min(by - 1, y + 1) {
                    for i in max(0, x - 1)...min(bx - 1, x + 1) {
                        mask[(k * by + j) * bx + i] = true
                    }
                }
            }
        }
        return mask
    }

    func index(_ x: Int, _ y: Int, _ z: Int) -> Int {
        ((z >> 3) * by + (y >> 3)) * bx + (x >> 3)
    }
}

/// Contiguous correction scratch per active brick, clipped at partial edges.
/// At most one slot per cell. Dense slabs keep the original row-major swap.
struct SmokeTransport: Sendable {
    struct Brick: Sendable {
        let x, y, z: Range<Int>
        let start: Int

        func row(_ j: Int, _ k: Int) -> Int {
            start + ((k - z.lowerBound) * y.count + j - y.lowerBound) * x.count - x.lowerBound
        }
    }

    let bricks: [Brick]
    let cells: Int
    let dense: Bool
    let report: SmokeBrickReport?

    init(state: SmokeGridState, support: SmokeBricks?, displacement: V3) {
        let nx = state.nx, ny = state.ny, nz = state.nz
        var work: [Brick] = []
        var count = 0
        if let support, support.occupied.contains(true) {
            let mask = support.halo()
            for b in mask.indices {
                let x = (b % support.bx) * 8
                let y = (b / support.bx % support.by) * 8
                let z = (b / (support.bx * support.by)) * 8
                let brick = Brick(x: x..<min(nx, x + 8), y: y..<min(ny, y + 8),
                                  z: z..<min(nz, z + 8), start: count)
                // A fast destination can pull a donor from any distance. Test
                // the same old MAC faces as the integrator, never a CFL guess.
                guard mask[b] || state.canCrossHalo(brick, displacement) else { continue }
                work.append(brick)
                count += brick.x.count * brick.y.count * brick.z.count
            }
        }
        let dense = support == nil || count * 2 >= state.cellCount
        self.dense = dense
        if dense {
            work = (0..<nz).map { k in
                Brick(x: 0..<nx, y: 0..<ny, z: k..<(k + 1), start: k * nx * ny)
            }
            count = state.cellCount
        }
        bricks = work
        cells = count
        report = support.map {
            SmokeBrickReport(totalBricks: $0.occupied.count, occupiedBricks: $0.occupied.count(where: { $0 }),
                             transportBricks: dense ? $0.occupied.count : work.count, transportCells: count,
                             scalarScratchBytes: count * MemoryLayout<Float>.stride)
        }
    }
}

extension SmokeGridState {
    func canCrossHalo(_ brick: SmokeTransport.Brick, _ displacement: V3) -> Bool {
        for k in brick.z {
            for j in brick.y {
                let row = (k * ny + j) * nx
                let uRow = (k * ny + j) * (nx + 1)
                let vRow = (k * (ny + 1) + j) * nx
                for i in brick.x {
                    let dx = 0.5 * (u[uRow + i] + u[uRow + i + 1])
                    let dy = 0.5 * (v[vRow + i] + v[vRow + i + nx])
                    let dz = 0.5 * (w[row + i] + w[row + i + nx * ny])
                    // Reserve the extra trilinear donor at the far edge.
                    if abs(dx * displacement.x) >= 7 || abs(dy * displacement.y) >= 7 || abs(dz * displacement.z) >= 7 {
                        return true
                    }
                }
            }
        }
        return false
    }
}
