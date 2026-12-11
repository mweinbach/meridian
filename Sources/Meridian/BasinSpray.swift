import Foundation

/// Water in flight is a second, Lagrangian phase of the basin. Each parcel
/// stores the volume actually debited from its cell after Float rounding.
struct BasinSpray: Codable, Equatable, Sendable {
    static let capacity = 3072
    struct Drop: Codable, Equatable, Sendable {
        var position, velocity: V3
        let volume: Double
        var radius: Float { Float(cbrt(volume * (0.75 / .pi))) }

        func valid(_ half: V2) -> Bool {
            abs(position.x) <= half.x && abs(position.z) <= half.y && position.y.isFinite &&
            length(velocity) <= 4096 && volume > 0 && volume < 0.00001
        }

        func energy(_ world: WorldPhysics) -> Double {
            let speed2 = Double(dot(velocity, velocity))
            return volume * world.waterDensity * (0.5 * speed2 + Double(position.y) * world.gravity) +
                4 * .pi * pow(Double(radius), 2) * world.interfaceTension
        }
    }
    /// The vertical part of an impact is lost on entry to the depth-averaged
    /// grid. Keep its work and contact point for the one tick it occurred.
    struct Landing: Codable, Equatable, Sendable {
        let cell: Int
        let point: V3
        let energy, volume: Double
        let head: Float

        var diameter: Double { cbrt(6 * volume / .pi) }
        func airFraction(_ world: WorldPhysics) -> Double {
            guard head > 0 else { return 0 } // A dry bed has no pool to aerate.
            let speed2 = 2 * energy / (world.waterDensity * volume)
            let capillary = 4 * world.interfaceTension / (world.waterDensity * diameter)
            let shear = 2 * world.kinematicViscosity * sqrt(speed2) / diameter
            return speed2 / (speed2 + 2 * world.gravity * Double(head) + capillary + shear)
        }

        func valid(_ grid: BasinSettings) -> Bool {
            guard (0..<(grid.columns * grid.rows)).contains(cell), energy.isFinite, energy > 0,
                  volume > 0, volume < 0.00001, head >= 0, head <= Float(0.5 * diameter), point.y.isFinite else { return false }
            let p = grid.center(column: cell % grid.columns, row: cell / grid.columns)
            return max(abs(p.x - point.x), abs(p.y - point.z)) <= 0.501 * grid.cellSize
        }
    }
    var drops = [Drop]()
    var step: UInt32 = 0

    private static func hash(_ x: UInt32) -> UInt32 {
        var a = (x ^ (x >> 16)) &* 0x7feb352d
        a = (a ^ (a >> 15)) &* 0x846ca68b
        return a ^ (a >> 16)
    }

    /// Each spatial bucket admits at most one high-work cell. This gives
    /// a fixed launch cost even when thousands of faces break together.
    mutating func launch(_ cells: inout [V3], bed: [Float], grid: BasinSettings, world: WorldPhysics,
                         energy: Double) -> Double {
        let budget = energy * Double(grid.spray)
        guard budget > 0, drops.count < Self.capacity else { return 0 }
        step &+= 1
        let seed = Self.hash(step), rho = Float(world.waterDensity), dx = grid.cellSize
        let model = BasinExcitation(settings: grid, physics: world)
        var winners = [(index: Int, score: Float)](repeating: (-1,0), count: 128)
        for i in cells.indices where cells[i].x > BasinState.dryDepth {
            let q = model.sample(i, cells: cells, bed: bed)
            let work = q.power * q.airFraction
            guard work > 0, q.speedSquared * rho * dx > 2 * Float(world.interfaceTension) else { continue }
            let hash = Self.hash(UInt32(i) ^ seed)
            let bucket = Int(hash & 127)
            let score = work * Float(hash >> 8)
            if score > winners[bucket].score { winners[bucket] = (i, score) }
        }
        let area = Double(dx) * Double(dx)
        var spent = 0.0
        for winner in winners where winner.index >= 0 {
            if drops.count == Self.capacity || spent >= budget { break }
            let i = winner.index, q = cells[i]
            let flow = V2(q.y,q.z) / q.x, speed = hypotf(flow.x, flow.y)
            let key = Self.hash(UInt32(i) &+ seed)
            let lift = speed * (0.25 + 0.62 * Float(key & 255) / 255)
            let angle = Float((key >> 8) & 255) * (.pi / 128)
            let kick = V2(cosf(angle), sinf(angle)) * (0.32 * speed)
            let radius = 0.0007 + 0.0037 * Float(key >> 16) / 65535
            // Pay for the new interface as well as the ballistic velocity.
            let surface = 2 * Float(world.interfaceTension) + Float(world.dynamicViscosity ?? 0) * speed
            guard rho * speed * speed * radius > surface else { continue }
            let amount = 4 * Double.pi / 3 * pow(Double(radius), 3)
            let next = q.x - Float(amount / area)
            guard next > max(BasinState.dryDepth, 0.97 * q.x), next < q.x else { continue }
            let dh = q.x - next, volume = Double(dh) * area
            let xz = grid.center(column: i % grid.columns, row: i / grid.columns)
            let r = Float(cbrt(volume * 0.75 / .pi))
            let velocity = V3(flow.x + kick.x, lift, flow.y + kick.y)
            let drop = Drop(position: V3(xz.x, q.x + bed[i] + r, xz.y), velocity: velocity, volume: volume)
            // Recoil leaves total horizontal momentum unchanged. The excess
            // kinetic work of the two phases is measured in the moving frame.
            let v2 = Double(lift * lift + (kick * kick).sum() * q.x / next)
            let cost = volume * world.waterDensity * (0.5 * v2 + world.gravity * Double(r + 0.5 * dh))
                + 4 * .pi * world.interfaceTension * Double(r * r)
            guard cost <= budget - spent else { continue }
            let flux = V2(q.y,q.z) - V2(velocity.x, velocity.z) * dh
            guard max(abs(flux.x),abs(flux.y)) <= next * BasinState.maximumSpeed else { continue }
            cells[i] = V3(next,flux.x,flux.y)
            drops.append(drop)
            spent += cost
        }
        return spent
    }

    /// Gravity and quadratic drag relative to the wind. Sweep the segment
    /// against the evolving bed and surface so a narrow pier cannot be skipped.
    mutating func advance(_ cells: inout [V3], bed: [Float], grid: BasinSettings,
                          world: WorldPhysics, wind: V3) -> [Landing] {
        let dt = Float(Game.timeStep), half = grid.size * 0.5, dx = grid.cellSize
        let gravity = V3(0, -Float(world.gravity), 0)
        let drag = Float(3 * 0.47 * world.airDensity / (8 * world.waterDensity))
        func index(_ p: V3) -> Int {
            let x = Int((p.x + half.x) / dx), z = Int((p.z + half.y) / dx)
            return min(grid.rows - 1, max(0,z)) * grid.columns + min(grid.columns - 1, max(0,x))
        }
        var kept = 0, impacts = [Landing]()
        for i in drops.indices {
            var d = drops[i]
            let r = d.radius
            let slip = d.velocity + gravity * (0.5 * dt) - wind
            let velocity = wind + slip / (1 + drag * length(slip) * dt / r) + gravity * (0.5 * dt)
            let travel = (d.velocity + velocity) * (0.5 * dt)
            let n = max(1, Int(ceilf(max(abs(travel.x), abs(travel.z)) * (2 / dx))))
            var landing: (Int,V3)?
            var last = index(d.position)
            for j in 1...n {
                let p = d.position + travel * (Float(j) / Float(n))
                let k = index(p)
                if abs(p.x) >= half.x || abs(p.z) >= half.y || (bed[k] > p.y && k != last) {
                    landing = (last,p)
                    break
                }
                if p.y <= bed[k] + cells[k].x { landing = (k,p); break }
                last = k
            }
            d.position += travel
            d.velocity = velocity
            if let (k,p) = landing {
                let h = Float(d.volume / (Double(dx) * Double(dx)))
                let q = cells[k], depth = q.x + h
                let delta = V2(velocity.x,velocity.z) - V2(q.y,q.z) / max(BasinState.dryDepth,q.x)
                let v2 = velocity.y * velocity.y + (delta * delta).sum() * (q.x / depth)
                if v2 > 0 {
                    let center = grid.center(column: k % grid.columns, row: k / grid.columns)
                    // A swept bank hit deposits into the last open cell.
                    let xz = pointwiseMin(center + 0.5 * dx, pointwiseMax(center - 0.5 * dx, V2(p.x,p.z)))
                    let point = V3(xz.x, bed[k] + q.x, xz.y)
                    let head = q.x > BasinState.dryDepth ? min(r, 0.5 * q.x) : 0
                    impacts.append(Landing(cell: k, point: point, energy: 0.5 * world.waterDensity * d.volume * Double(v2),
                                           volume: d.volume, head: head))
                }
                var merged = q + V3(1, velocity.x, velocity.z) * h
                let limit = depth > BasinState.dryDepth ? BasinState.maximumSpeed * depth : 0
                merged.y = max(-limit, min(limit, merged.y))
                merged.z = max(-limit, min(limit, merged.z))
                cells[k] = merged
            } else {
                drops[kept] = d
                kept += 1
            }
        }
        drops.removeLast(drops.count - kept)
        return impacts
    }
}

extension Game {
    func basinSprayDraw(_ id: String, camera: Camera) -> Draw? {
        guard let cloud = basinStates[id]?.flight, !cloud.drops.isEmpty,
              let tank = entities[id], tank.hidden != true else { return nil }
        let frame = Basis(tank), offset = tank.position - camera.position
        var mesh = MeshBuilder(vertices: cloud.drops.count * 12, triangles: cloud.drops.count * 20)
        for drop in cloud.drops {
            let p = V3(offset + frame.rotate(D3(drop.position)))
            let radius = drop.radius
            let coverage = min(1, 1400 * radius / max(0.1,length(p)))
            guard coverage > 0.1 else { continue }
            let velocity = V3(frame.rotate(D3(drop.velocity)))
            // A water parcel is mostly transmissive. Do not shade it like
            // the opaque, gas-rich cap torn off an ocean breaker.
            BreakerSpray.bead(p, velocity, radius, 0.53 * coverage, &mesh,
                              above: -.infinity, airborne: true, air: 0.24)
        }
        guard !mesh.indices.isEmpty else { return nil }
        return Draw(mesh: mesh.build(), material: Material(color: V3(0.57,0.74,0.79), roughness: 0.07,
                                                            kind: .whitewater), offset: .zero)
    }
}
