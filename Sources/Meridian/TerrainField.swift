import Foundation

// Sample the lattice in Double. Only the finished, tile-local mesh uses Float.
struct TerrainField {
    static let stairGrade = 0.395
    let seed: UInt64
    var sculpt = Sculpt()

    private func scramble(_ value: UInt64) -> UInt64 {
        let a = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
        let b = (a ^ (a >> 27)) &* 0x94d049bb133111eb
        return b ^ (b >> 31)
    }

    func random(_ x: Double, _ z: Double, channel: UInt64) -> Double {
        // Canonicalize signed zero before hashing integer-valued lattice coordinates.
        let column = scramble((x + 0.0).bitPattern &+ seed &+ channel)
        let bits = scramble(column &+ (z + 0.0).bitPattern &+ 0x9e3779b97f4a7c15)
        return Double(bits >> 32) * 0x1p-32
    }

    private func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }

    private func ramp(_ low: Double, _ high: Double, _ value: Double) -> Double {
        smooth(min(1, max(0, (value - low) / (high - low))))
    }

    func noise(_ x: Double, _ z: Double, _ period: Double) -> Double {
        let u = x / period, v = z / period
        let i = u.rounded(.down), j = v.rounded(.down)
        let s = smooth(u - i), t = smooth(v - j)
        let channel = period.bitPattern
        let a = random(i, j, channel: channel)
        let b = random(i + 1, j, channel: channel)
        let c = random(i, j + 1, channel: channel)
        let d = random(i + 1, j + 1, channel: channel)
        return 2 * ((a + (b - a) * s) * (1 - t) + (c + (d - c) * s) * t) - 1
    }

    // A shared physical stencil avoids lighting seams at LOD transitions.
    // Narrow it continuously near brush rims to capture sub-metre slopes.
    func normal(_ x: Double, _ z: Double) -> V3 {
        let h = min(1.5, 0.5 * sculpt.limit(x, z))
        let dx = height(x - h, z) - height(x + h, z)
        let dz = height(x, z - h) - height(x, z + h)
        return normalized(V3(Float(dx), Float(2 * h), Float(dz)))
    }

    func height(_ x: Double, _ z: Double) -> Double {
        sculpt.height(x, z, base: baseHeight(x, z))
    }

    func baseHeight(_ x: Double, _ z: Double) -> Double {
        let peaks = noise(x, z, 256)
        let folds = noise(0.8 * x - 0.6 * z, 0.6 * x + 0.8 * z, 96)
        let crags = noise(x + 12 * folds, z - 8 * peaks, 34)
        let grit = noise(x - 0.4 * z, z + 0.4 * x, 11)
        let scree = noise(x, z, 4.5)
        // The sheltered part of the basin never needs the alpine octaves.
        let basin = max(ramp(93, 220, abs(x)), ramp(256, 399, -z))
        let radius2 = x * x + z * z
        if basin == 0 && radius2 <= 1_300 * 1_300 {
            return max(-16, shore(x, z, folds, crags, grit, scree))
        }
        let wilderness = ramp(1_300 * 1_300, 1_900 * 1_900, radius2)

        // Glacial striations: successive ridges follow the same fault, but
        // the smaller cuts travel much farther down the face than across it.
        let u = x + 53 * folds + 14 * crags
        let v = z + 63 * peaks + 16 * folds
        let fault = u + 0.31 * v
        let rib = 1 - abs(noise(fault, v - 0.31 * u, 158))
        let gully = abs(noise(fault + 17 * crags, v * 0.43, 58))
        let talus = 13 * crags + 3.7 * grit + 0.74 * scree
        let ridges = 84 * (rib * rib - 0.48) + 39 * (0.4 - gully)
        let relief = 37 * folds + ridges + talus
        var continental = 0.0
        if wilderness > 0 {
            let base = 58 + 168 * noise(x, z, 2048) + 98 * noise(x, z, 768)
            continental = base + 90 * peaks + relief
            if wilderness == 1 { return continental }
        }

        // Tilted aretes give the peaks long shoulders and steep headwalls.
        // Overlapping nearer spurs leave intermittent windows onto the snowfields.
        func crest(_ cx: Double, _ cz: Double, _ summit: Double, _ tilt: Double, _ slope: Double) -> Double {
            let dx = u - cx, dz = v - cz
            let along = dx + tilt * dz, across = dz - tilt * dx
            return summit - slope * (0.62 * along * along + across * across).squareRoot()
        }
        let west = max(crest(-405, -985, 342, 0.51, 0.72), crest(-765, -1130, 296, -0.36, 0.61))
        let east = max(crest(112, -1240, 251, -0.42, 0.51), crest(725, -1270, 374, 0.66, 0.68))
        let middle = max(crest(-331, -716, 190, -0.47, 0.67), crest(388, -860, 211, 0.55, 0.63))
        let ridge = max(west, east, middle) + relief + 24 * peaks
        let banks = max(crest(-300, -312, 119, 0.49, 0.68), crest(356, -385, 126, -0.49, 0.62))
        let saddle = 39 - abs(v + 545) * 0.35 + 30 * peaks
        let foothills = max(banks, saddle) + 0.44 * relief
        let flutes = abs(noise(fault + 7 * crags, 0.38 * v, 23))
        let mountains = max(foothills, ridge) + (0.37 - flutes) * (9 + 17 * rib * rib)
        let bed = shore(x, z, folds, crags, grit, scree)
        let local = max(bed, -16 + basin * (mountains + 16))
        return local + wilderness * (continental - local)
    }

    private func shore(_ x: Double, _ z: Double, _ folds: Double, _ crags: Double,
                       _ grit: Double, _ scree: Double) -> Double {
        let ledge = 28 * (1 - ramp(0, 60, abs(x + 56)))
        let inlet = z + ledge + 11 * crags + 4.5 * grit + 1.3 * scree
        // A shallow gravel shelf above a deeper cut. Above the strand the
        // walkable overlook rolls gently rather than ending in a vertical lip.
        let shelf = -14 + 15 * ramp(-99, -61, inlet)
        let climb = ramp(-58, -26, inlet) * (16 + 0.053 * z + 4 * folds)
        var beach = shelf + climb + 2.1 * crags + 0.96 * grit + 0.26 * scree
        if inlet > -98 && inlet < -34 {
            // Fracture the strand into tongues of granite separated by gravel coves.
            let strand = ramp(-98, -73, inlet) * (1 - ramp(-62, -34, inlet))
            let blocks = ramp(-0.24, 0.56, grit + 0.62 * scree + 0.35 * crags)
            beach += strand * (blocks * (3.6 + 1.9 * scree) - 0.84)
        }
        if abs(x) < 12 && z > -102 && z < 0 {
            // Keep the pier abutment within a step of its 1.6 m deck. The trail
            // runs down to it from the overlook, clear of the broken shoreline.
            let path = (1 - ramp(3, 12, abs(x))) * ramp(-102, -88, z) * (1 - ramp(-18, 0, z))
            let grade = -12 + 13.44 * ramp(-90, -58, z) + (15 + 3 * folds) * ramp(-54, -17, z)
            beach += path * (grade - beach)
        }

        let dx = x - 45, dz = z + 170
        let radius = (dx * dx + 1.18 * 1.18 * dz * dz).squareRoot()
        if radius >= 100 { return beach }

        // Match the gallery floor and the stair pitch. Narrow the landing below
        // the steps, keeping the diagonal swim from the pier climbable too.
        let gallery = max(abs(dx) - 22, abs(dz) - 6)
        let stairs = abs(dx) - 6 + 3.4 * ramp(20, 28, dz)
        let trail = min(stairs, abs(dx + 0.54 * dz) - 2.6)
        let distance = min(gallery, max(6 - dz, trail))
        let landing = 10 - Self.stairGrade * max(0, dz - 6)
        if distance <= 0 { return max(beach, landing) }

        // Two offset rock tongues break through the old wave-cut shelves. Fade
        // the joints out under the gallery, not at the waterline.
        let west = 19 + hypot(dx + 21, dz + 8)
        let east = 18 + hypot(dx - 20, dz - 14)
        let coast = min(radius, west, east) + 4.1 * crags + 3 * grit + 1.8 * scree
        let joint = abs(noise(x + 0.54 * z + 1.7 * grit, 0.72 * z, 6.4))
        let stone = 2.7 * grit + 1.6 * scree + 3.2 * (0.34 - joint)
        let drop = 4.8 * ramp(19, 25, coast) + 7.3 * ramp(27, 33, coast) + max(0, coast - 32)
        let terrace = 10 + 0.25 * grit + 0.14 * scree
        let apron = terrace - 0.0015 * radius * radius + ramp(17, 25, radius) * (stone - drop)
        let island = apron + (1 - ramp(0, 5.4, distance)) * (landing - apron)
        return max(beach, island)
    }
}
