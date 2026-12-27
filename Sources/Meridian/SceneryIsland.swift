import Foundation

extension TerrainField {
    // Local to the gallery. Allow for the entire canopy, not just its trunk,
    // along the arcades, the avenue of columns and the two swimming approaches.
    func islandPath(_ x: Double, _ z: Double, margin: Double) -> Bool {
        if abs(z) < 6.6 + margin && abs(x) < 22.1 + margin { return true }
        if z > 0 && z < 21.4 + margin && abs(x) < 13.3 + margin { return true }
        return landing(x, z, margin: margin)
    }

    private func landing(_ x: Double, _ z: Double, margin: Double) -> Bool {
        guard z > 0 && z < 48 + margin else { return false }
        return abs(x) < 4 + margin || abs(x + 0.54 * z) < 4 + margin * 1.14
    }

    func islandFringe(around origin: D3, lod: Int, to granite: inout SceneryMesh,
                      leaves: inout SceneryMesh, crowns: inout SceneryMesh, bark: inout SceneryMesh) {
        let center = D3(45, 0, -170)
        // Each radial fracture belongs to exactly one 48 m tile, even when
        // the stones, trees and beach it carries straddle a streaming seam.
        for i in 0..<26 {
            let seed = UInt32(random(45, -170, channel: 90 + UInt64(i)) * 0x1p32)
            var rng = SceneryRandom(seed)
            let angle = (Double(i) + 0.27 * Double(rng.signed())) * (2 * .pi / 26)
            let radial = D3(cos(angle), 0, sin(angle) / 1.18)
            let tangent = D3(-sin(angle), 0, cos(angle))
            let owner = center + radial * 30 - origin
            guard owner.x >= -24, owner.x < 24, owner.z >= -24, owner.z < 24 else { continue }

            func ground(_ p: D3) -> Double { height(center.x + p.x, center.z + p.z) }
            func local(_ p: D3) -> V3 { V3(center + D3(p.x, ground(p), p.z) - origin) }
            // Follow the actual contour for this seed rather than building a
            // circular wall. Keep the outer stones half sunk in the shallows.
            var shore = 17.0, lake = 48.0
            for _ in 0..<6 {
                let r = (shore + lake) * 0.5
                if ground(radial * r) > 0 { shore = r } else { lake = r }
            }
            let strike = Float(angle) + 0.41 * rng.signed()
            let mass = rng.unit()
            for j in 0..<2 {
                let setback = 2.8 + Double(mass * 2.7) - Double(j) * 2.2
                let p = radial * (shore - setback) + tangent * (Double(j) * 2.6)
                let width = (2.35 + mass * 2.18) * (j == 0 ? 1 : 0.61)
                let rise = (2.1 + mass * 5.3) * (j == 0 ? 1 : 0.67)
                // Let the footings bed into rock, but never narrow the approach.
                if sculpt.thinning(center.x + p.x, center.z + p.z, vegetation: false, margin: Double(width) * 1.5) == 0,
                   !landing(p.x, p.z, margin: Double(width) * 1.5),
                   !islandPath(p.x, p.z, margin: Double(width) * 0.62) {
                    granite.crag(local(p), width: width, rise: rise, angle: strike, seed: seed &+ UInt32(j) &* 137)
                }
            }
            for j in 0..<4 {
                let radius = j == 0 ? 1.8 + 1.84 * rng.unit() : 0.48 + 1.43 * rng.unit()
                let offset = j == 0 ? 0 : Double(rng.signed() * 5.6)
                let radiusAtFoot = j == 0 ? shore : shore + Double(radius * rng.signed())
                let p = radial * radiusAtFoot + tangent * offset
                if islandPath(p.x, p.z, margin: Double(radius) * 1.3) ||
                    sculpt.thinning(center.x + p.x, center.z + p.z, vegetation: false, margin: Double(radius) * 1.3) > 0 { continue }
                let base = local(p)
                guard base.y + Float(origin.y) > -0.61 * radius else { continue }
                granite.boulder(base, radius, strike + Float(j), seed: seed &+ UInt32(j) &* 719, lod: lod)
            }

            // Shelter the taller trees in pockets behind the windward slabs;
            // lower woody scrub spills down on either side of the rock.
            for j in 0..<6 {
                let tree = j < 2
                let size = tree ? (j == 0 ? 8.4 : 4.6) + 4.5 * rng.unit() : 1.25 + 1.65 * rng.unit()
                let inset = tree ? 7.3 + rng.unit() * 3.5 : 2.7 + rng.unit() * 7.9
                let along = (j.isMultiple(of: 2) ? -1.0 : 1.0) * Double(2.5 + 1.9 * rng.unit())
                let p = radial * (shore - Double(inset)) + tangent * along
                let clearance = Double(size) * (tree ? 0.47 : 1.11)
                guard !islandPath(p.x, p.z, margin: clearance), !cleared(center.x + p.x, center.z + p.z) else { continue }
                let base = local(p)
                guard base.y + Float(origin.y) > 0.6 else { continue }
                if tree {
                    leaves.conifer(base: base, height: size, angle: strike + Float(j), fir: mass > 0.52,
                                   lod: lod, seed: seed &+ UInt32(j) &* 8371, bark: &bark, crowns: &crowns)
                } else {
                    leaves.tuft(.shrub, base: base, size: size, angle: strike + Float(j), blades: lod < 2 ? 3 : 2)
                }
            }
        }
    }
}

private extension SceneryMesh {
    // Closely spaced slabs share a plane of fracture. A projecting toe and
    // a sloping bevel catch the light differently from the deep split face.
    mutating func crag(_ base: V3, width: Float, rise: Float, angle: Float, seed: UInt32) {
        var rng = SceneryRandom(seed)
        let up = V3(0, 1, 0)
        let normal = V3(cosf(angle), 0, sinf(angle))
        let strike = cross(normal, up)
        let lip = base + up * rise - normal * (0.23 * width)
        let heel = base - up * (width + 3)
        let pitch = 0.36 * rng.signed()
        func corner(_ i: Int, _ rng: inout SceneryRandom) -> (V3, V3, V3) {
            let theta = (Float(i) + 0.12 * rng.signed()) * (.pi / 3)
            let offset = strike * cosf(theta) + normal * (0.72 * sinf(theta))
            let edge = offset * (width * (1 + 0.13 * rng.signed()))
            let tilt = width * (pitch * cosf(theta) - 0.22 * sinf(theta))
            let toe = heel + edge + normal * (width * 0.38)
            let shoulder = lip + edge + up * (tilt - width * (0.22 + rng.unit() * 0.36))
            let rim = lip + edge * (0.55 + rng.unit() * 0.21) + up * (tilt - 0.11 * width)
            return (toe, shoulder, rim)
        }
        let first = corner(0, &rng)
        var a = first
        for i in 1...6 {
            let b = i == 6 ? first : corner(i, &rng)
            face(a.0, b.0, b.1, a.1)
            face(a.1, b.1, b.2, a.2)
            face(a.2, b.2, lip)
            a = b
        }
    }
}
