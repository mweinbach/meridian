import Foundation

extension TerrainField {
    /// Every placement is a function of the lattice cell, never of camera or LOD.
    /// A lower-detail neighbour can drop small plants, but cannot move a trunk.
    func sceneryTile(center: D3, lod: Int) -> [TerrainPart] {
        let origin = D3(center.x, height(center.x, center.z), center.z)
        var leaves = SceneryMesh()
        var crowns = SceneryMesh()
        var bark = SceneryMesh(repeatMetres: 1.65)
        var granite = SceneryMesh(repeatMetres: 2.7)
        for cell in 0..<16 {
            let x = center.x + Double((cell % 4) * 12 - 18)
            let z = center.z + Double((cell / 4) * 12 - 18)
            let px = x + 10.6 * (random(x, z, channel: 1) - 0.5)
            let pz = z + 10.6 * (random(x, z, channel: 2) - 0.5)
            guard !clearing(px, pz) else { continue }
            let y = height(px, pz)
            guard y > 1.8, y < 150 else { continue }
            // Continuous wet pockets follow the valley across tile boundaries.
            // A few dominant trees stand alone in the drier gaps between them.
            let wet = 0.5 + 0.5 * noise(px + 0.38 * pz, pz, 68)
            let valley = min(1, max(0, (max(abs(px), -pz) - 88) / 72))
            let density = (0.28 + wet * 0.93 + valley * 0.13) * min(1, (150 - y) / 57)
            guard random(x, z, channel: 3) < density else { continue }
            let seed = UInt32(random(x, z, channel: 4) * 0x1p32)
            var rng = SceneryRandom(seed)
            let size = (10 + rng.unit() * 11 + Float(wet) * 3) * Float(min(1, (174 - y) / 75))
            let angle = rng.unit() * 2 * .pi
            let fir = rng.unit() < 0.23 + Float(wet) * 0.56
            if !cleared(px, pz) {
                leaves.conifer(base: V3(D3(px, y, pz) - origin), height: size, angle: angle, fir: fir,
                               lod: lod, seed: seed, bark: &bark, crowns: &crowns)
            }

            // One cohort per grove. Keep the ring sparse on the overlook and
            // let adjacent crowns grow together into stands on the far banks.
            let cohort = Int((0.2 + 1.08 * valley) * wet * 2.7 + Double(rng.unit()))
            for j in 0..<cohort {
                let direction = angle + 2.399963 * Float(j)
                let distance = 3.4 + 3.1 * rng.unit()
                let ax = px + Double(cosf(direction) * distance)
                let az = pz + Double(sinf(direction) * distance)
                guard !clearing(ax, az) else { continue }
                let base = baseHeight(ax, az)
                let ay = sculpt.height(ax, az, base: base)
                let jitter = base > 1.25 && base < 150 ? rng.unit() : Float(random(ax, az, channel: 27))
                guard ay > 1.25 && ay < 150, !cleared(ax, az) else { continue }
                let scale = 0.31 + jitter * (0.31 + Float(valley) * 0.34)
                leaves.conifer(base: V3(D3(ax, ay, az) - origin), height: size * scale,
                               angle: direction + 1.3, fir: fir, lod: lod,
                               seed: seed &+ 241 &* UInt32(j + 1), bark: &bark, crowns: &crowns)
            }
        }
        if abs(center.x - 45) < 64 && abs(center.z + 170) < 58 {
            islandFringe(around: origin, lod: lod, to: &granite, leaves: &leaves, crowns: &crowns, bark: &bark)
        }
        if lod < 3 { talus(around: origin, lod: lod, to: &granite) }
        if lod < 2 { understory(around: origin, lod: lod, to: &leaves) }
        for plant in plants(around: origin, lod: lod) {
            let base = V3(plant.point - origin)
            if plant.species == .fir || plant.species == .spruce {
                leaves.conifer(base: base, height: plant.size, angle: plant.angle, fir: plant.species == .fir,
                               lod: lod, seed: plant.seed, bark: &bark, crowns: &crowns)
            } else {
                leaves.tuft(plant.species, base: base, size: plant.size, angle: plant.angle, blades: lod == 0 ? 3 : 2)
            }
        }
        var parts = [TerrainPart]()
        parts.reserveCapacity(4)
        granite.append(to: &parts, center: origin, material: ScenerySurfaces.granite)
        bark.append(to: &parts, center: origin, material: ScenerySurfaces.bark)
        leaves.append(to: &parts, center: origin, material: SceneryFoliage.material)
        crowns.append(to: &parts, center: origin, material: SceneryFoliage.crown)
        return parts
    }

    func cleared(_ x: Double, _ z: Double, natural: Bool = true) -> Bool {
        if natural && paintedBiome(x, z) != nil { return true }
        let removal = sculpt.thinning(x, z)
        return removal > 0 && (removal == 1 || random(x, z, channel: 30) < removal)
    }

    func clearing(_ x: Double, _ z: Double) -> Bool {
        // The island has its own smaller, wind-shaped trees and fractured shore.
        if abs(x - 45) < 48 && abs(z + 170) < 42 { return true }
        // Keep the headland, pier and glade down from the trailhead open.
        if abs(x) < 6 && z < -34 && z > -105 { return true }
        if abs(x + 58) < 11 && abs(z + 65) < 23 { return true }
        return z > -75 && z < 8 && abs(x + z * 0.26) < 6.5 - z * 0.055
    }

    private func understory(around origin: D3, lod: Int, to leaves: inout SceneryMesh) {
        let seed = UInt32(random(origin.x, origin.z, channel: 28) * 0x1p32)
        var rng = SceneryRandom(seed)
        // Select species once per patch so flowers and seed heads grow in drifts.
        for _ in 0..<(lod == 0 ? 164 : 80) {
            let px = origin.x + Double(rng.signed() * 24), pz = origin.z + Double(rng.signed() * 24)
            let kind = rng.unit()
            let size = 0.41 + 0.55 * rng.unit()
            let count = 3 + Int(rng.unit() * 4)
            for _ in 0..<count {
                let x = px + Double(rng.signed() * 1.62), z = pz + Double(rng.signed() * 1.62)
                let base = baseHeight(x, z)
                let y = sculpt.height(x, z, base: base)
                let established = base > 0.15 && base < 119
                let visible = y > 0.15 && y < 119
                guard established || visible, !islandPath(x - 45, z + 170, margin: 1.5) else { continue }
                // Keep the pre-sculpt random sequence when flooding a patch;
                // newly exposed plants must not move unrelated neighbours.
                var plantRandom = established ? rng : SceneryRandom(UInt32(random(x, z, channel: 29) * 0x1p32))
                let variation = plantRandom.unit(), angle = plantRandom.unit() * .pi
                if established { rng = plantRandom }
                guard visible, !cleared(x, z) else { continue }
                let plant: SceneryFoliage
                if y < 3 || kind < 0.14 { plant = .sedge }
                else if kind < 0.21 { plant = .lupines }
                else if kind < 0.45 { plant = .fern }
                else if kind < 0.51 && !clearing(x, z) { plant = .shrub }
                else { plant = .grass }
                let scale = size * ((plant == .shrub ? 1.8 : 0.64) + 0.52 * variation)
                leaves.tuft(plant, base: V3(D3(x, y, z) - origin), size: scale,
                            angle: angle, blades: lod == 0 ? 3 : 2)
            }
        }
    }

    private func talus(around origin: D3, lod: Int, to batch: inout SceneryMesh) {
        for i in 0..<4 {
            let x = origin.x + (i.isMultiple(of: 2) ? -12 : 12)
            let z = origin.z + (i < 2 ? -12 : 12)
            let px = x + 22 * (random(x, z, channel: 32) - 0.5)
            let pz = z + 22 * (random(x, z, channel: 33) - 0.5)
            let y = height(px, pz)
            guard y > -1.7, y < 180, !clearing(px, pz) else { continue }
            let seed = UInt32(random(x, z, channel: 34) * 0x1p32)
            var rng = SceneryRandom(seed)
            let radius = 0.87 + rng.unit() * (y < 3 ? 3.2 : 2.3)
            let angle = rng.unit() * .pi
            let count = lod == 0 ? 7 : (lod == 1 ? 4 : 1)
            for j in 0..<count {
                let direction = angle + Float(j) * 2.399963
                let distance = j == 0 ? 0 : radius * (0.85 + rng.unit() * 0.91)
                let ax = px + Double(distance * cosf(direction)), az = pz + Double(distance * sinf(direction))
                let ay = j == 0 ? y : height(ax, az)
                let scale = j == 0 ? radius : radius * (0.11 + 0.54 * rng.unit())
                if j > 0 && clearing(ax, az) { continue }
                let mask = sculpt.thinning(ax, az, vegetation: false, margin: Double(scale) * 1.3)
                if mask > 0 && mask > random(ax, az, channel: 106) { continue }
                let base = V3(D3(ax, ay, az) - origin)
                batch.boulder(base, scale, angle + 0.44 * rng.signed(), seed: seed &+ UInt32(j), lod: lod)
            }
        }
    }
}

extension SceneryMesh {
    // Roughly parallel planes of fracture, an asymmetric shoulder and a sheared
    // crown. Project texture per fracture rather than stretching it over a pole.
    mutating func boulder(_ base: V3, _ radius: Float, _ angle: Float, seed: UInt32, lod: Int) {
        var rng = SceneryRandom(seed)
        let x = V3(cosf(angle), 0, sinf(angle)), z = V3(sinf(angle), 0, -cosf(angle))
        let y = V3(0, 1, 0)
        let height = radius * (0.52 + 0.66 * rng.unit())
        let breadth = 0.52 + 0.42 * rng.unit()
        let tilt = rng.signed() * 0.29
        let shift = (x * rng.signed() + z * rng.signed()) * (radius * 0.23)
        let top = base + y * height + shift
        let bottom = base - y * (radius + 0.49)
        let sides = lod == 0 ? 9 : (lod == 1 ? 7 : 5)
        func edge(_ i: Int, _ rng: inout SceneryRandom) -> (V3, V3, V3) {
            let a = (Float(i) + 0.18 * rng.signed()) * (2 * .pi / Float(sides))
            let axis = x * cosf(a) + z * (sinf(a) * breadth)
            let extent = radius * (0.95 + rng.signed() * 0.19)
            let low = base + axis * extent - y * (radius * (0.21 + 0.18 * rng.signed()))
            let belt = base + axis * (extent * (0.89 + rng.signed() * 0.14))
            let shoulder = belt + y * (height * (0.44 + rng.signed() * 0.21))
            let rim = top + axis * (extent * (0.45 + rng.signed() * 0.21))
            return (low, shoulder, rim + y * (height * (tilt * cosf(a) - 0.073)))
        }
        let first = edge(0, &rng)
        var p = first
        for i in 1...sides {
            let q = i == sides ? first : edge(i, &rng)
            if lod >= 2 {
                face(bottom, q.1, p.1)
            } else {
                face(bottom, q.0, p.0)
                face(p.0, q.0, q.1, p.1)
            }
            face(p.1, q.1, q.2, p.2)
            face(p.2, q.2, top)
            p = q
        }
    }
}
