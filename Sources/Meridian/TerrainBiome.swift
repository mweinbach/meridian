import Foundation

/// A reusable plant palette and its site constraints. Ranges are inclusive.
public struct TerrainBiome: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case woodland, meadow, marsh, natural
    }
    public var kind: Kind
    public var seed: Int
    public var altitude, moisture: SIMD2<Double>
    public var maxSlope, density: Double

    public init(_ kind: Kind, seed: Int = 1, altitude: SIMD2<Double> = SIMD2(0.15, 180),
                moisture: SIMD2<Double> = SIMD2(0, 1), maxSlope: Double = 32, density: Double = 1) {
        self.kind = kind
        self.seed = seed
        self.altitude = altitude
        self.moisture = moisture
        self.maxSlope = maxSlope
        self.density = density
    }

    var isValid: Bool {
        (0...Int(Int32.max)).contains(seed) && -1024 <= altitude.x && altitude.x <= altitude.y && altitude.y <= 1024 &&
        0 <= moisture.x && moisture.x <= moisture.y && moisture.y <= 1 &&
        (0...90).contains(maxSlope) && (0...1).contains(density)
    }

    func accepts(y: Double, up: Float, wetness: Double) -> Bool {
        altitude.x <= y && y <= altitude.y && moisture.x <= wetness && wetness <= moisture.y &&
        (maxSlope == 90 || Double(up) >= cos(maxSlope * (.pi / 180)))
    }
}

public struct TerrainHabitat: Encodable, Equatable, Sendable {
    public let height, slope, moisture, exclusion: Double
    public let natural, woodland, meadow, marsh: Double

    public subscript(_ kind: TerrainBiome.Kind) -> Double {
        switch kind {
        case .natural: natural
        case .woodland: woodland
        case .meadow: meadow
        case .marsh: marsh
        }
    }
}

extension Game {
    /// Inspect the paint mix and the same site conditions the scatterer reads.
    public func terrainHabitat(x: Double, z: Double) -> TerrainHabitat? {
        terrain?.habitat(x: x, z: z)
    }
}

extension TerrainField.Sculpt {
    /// Composite in reverse authoring order. Each stroke claims a fraction
    /// of the remaining weight. A stable quantile selects *one* matching
    /// preset, including its seed and filters, even when palettes overlap.
    func paint(_ x: Double, _ z: Double, quantile: Double? = nil) -> (TerrainBiome?, SIMD3<Double>) {
        var residual = 1.0, weights = SIMD3<Double>.zero
        guard paintings > 0 else { return (nil, weights) }
        for i in nearby(x, z).reversed() {
            let stamp = stamps[i], e = stamp.edit
            guard let biome = e.biome else { continue }
            let coverage = e.value * stamp.weight(dx: x - e.center.x, dz: z - e.center.y)
            let share = coverage * residual
            residual -= share
            if let quantile, quantile >= residual { return (biome, weights) }
            switch biome.kind {
            case .woodland: weights.x += share
            case .meadow: weights.y += share
            case .marsh: weights.z += share
            case .natural: break
            }
            if residual == 0 { break }
        }
        return (nil, weights)
    }
}

extension TerrainField {
    func moisture(_ x: Double, _ z: Double, height: Double) -> Double {
        let rainfall = 0.5 + 0.5 * noise(x + 0.38 * z, z, 68)
        let shore = max(0, min(1, 1 - height / 5))
        return rainfall + (1 - rainfall) * shore
    }

    func habitat(_ x: Double, _ z: Double) -> TerrainHabitat {
        let y = height(x, z), up = Double(normal(x, z).y)
        let mix = sculpt.paint(x, z).1
        return TerrainHabitat(height: y, slope: acos(min(1, max(0, up))) * 180 / .pi,
                              moisture: moisture(x, z, height: y), exclusion: sculpt.thinning(x, z),
                              natural: max(0, 1 - mix.sum()), woodland: mix.x, meadow: mix.y, marsh: mix.z)
    }

    // Both the existing vegetation and its replacement use the same mask.
    func paintedBiome(_ x: Double, _ z: Double) -> TerrainBiome? {
        guard sculpt.paintings > 0 else { return nil }
        let chosen = sculpt.paint(x, z, quantile: random(x, z, channel: 101)).0
        return chosen?.kind == .natural ? nil : chosen
    }

    struct Plant: Equatable {
        let point: D3
        let species: SceneryFoliage
        let size, angle: Float
        let seed: UInt32
    }

    /// One owner per world lattice cell. A 48 m tile divides both spacings
    /// exactly. Detail drops the small lattice, never resamples the canopy.
    func plants(around center: D3, lod: Int) -> [Plant] {
        guard sculpt.paintings > 0 else { return [] }
        guard sculpt.hasPaint(around: center) else { return [] }
        var result = [Plant]()
        for spacing in [8, 2] {
            let tree = spacing == 8
            if !tree && lod >= 2 { continue }
            let n = 48 / spacing
            for cell in 0..<(n * n) {
                let u = center.x + Double((cell % n) * spacing - 24)
                let v = center.z + Double((cell / n) * spacing - 24)
                // Choose the rule at a stable site before jittering by its
                // seed. At a palette boundary, keep the original site if the
                // jitter would put this root in a neighbour's paint.
                let px = u + Double(spacing) * (0.17 + 0.66 * random(u, v, channel: 102))
                let pz = v + Double(spacing) * (0.17 + 0.66 * random(u, v, channel: 103))
                guard let rule = paintedBiome(px, pz) else { continue }
                let channel = UInt64(rule.seed) &* 0x9e3779b97f4a7c15
                guard random(u, v, channel: channel &+ 104) < rule.density else { continue }
                var x = u + Double(spacing) * (0.17 + 0.66 * random(u, v, channel: channel &+ 106))
                var z = v + Double(spacing) * (0.17 + 0.66 * random(u, v, channel: channel &+ 107))
                if paintedBiome(x, z) != rule { x = px; z = pz }
                guard !cleared(x, z, natural: false) else { continue }
                if tree && (rule.kind != .woodland || clearing(x, z)) { continue }
                if !tree && islandPath(x - 45, z + 170, margin: 1.5) { continue }
                let y = height(x, z)
                guard rule.accepts(y: y, up: normal(x, z).y, wetness: moisture(x, z, height: y)) else { continue }
                let seed = UInt32(random(u, v, channel: channel &+ 105) * 0x1p32)
                var rng = SceneryRandom(seed)
                let species: SceneryFoliage
                switch rule.kind {
                case .natural: continue
                case .woodland:
                    if tree { species = rng.unit() < 0.57 ? .fir : .spruce }
                    else { species = rng.unit() < 0.86 ? .fern : .shrub }
                case .meadow: species = rng.unit() < 0.24 ? .lupines : .grass
                case .marsh: species = rng.unit() < 0.84 ? .sedge : .fern
                }
                let size = tree ? 9 + 10 * rng.unit() : 0.42 + 0.6 * rng.unit()
                result.append(Plant(point: D3(x, y, z), species: species, size: size,
                                    angle: rng.unit() * 2 * .pi, seed: seed))
            }
        }
        return result
    }

}
