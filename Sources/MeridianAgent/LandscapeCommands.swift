import Foundation
import Meridian

extension Catalog {
    static let biome = Operation("Reusable vegetation rule", required: ["kind"], [
        "kind": "woodland, meadow, marsh or natural",
        "seed": "integer 0...2147483647, default 1",
        "altitude": "[min,max] metres, default [0.15,180]",
        "moisture": "[min,max] in 0...1, default [0,1]",
        "maxSlope": "degrees, default 32", "density": "fraction of eligible cells, default 1"
    ])
}

extension AgentSession {
    func readBiome(_ a: Arguments) throws -> TerrainBiome {
        guard let kind = try TerrainBiome.Kind(rawValue: a.string("kind")) else { throw Fault("Unknown terrain biome") }
        return try TerrainBiome(kind, seed: a.integer("seed", default: 1),
                                altitude: a.vector("altitude", default: SIMD2(0.15, 180)),
                                moisture: a.vector("moisture", default: SIMD2(0, 1)),
                                maxSlope: a.double("maxSlope", default: 32, in: 0...90),
                                density: a.double("density", default: 1, in: 0...1))
    }

    func landscapeOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        if op == "terrainHabitat" {
            let p = try a.vector("xz", default: SIMD2<Double>.zero)
            guard abs(p.x) <= 1e13, abs(p.y) <= 1e13 else { throw Fault("Coordinates outside world") }
            guard let report = game.terrainHabitat(x: p.x, z: p.y) else { return JSON.null }
            return report
        }
        guard let side = try TerrainStreet.Side(rawValue: a.string("side", default: "both")) else {
            throw Fault("side must be left, right or both")
        }
        let request = try TerrainStreet(name: a.string("name"), route: a.integer("route", default: -1), side: side,
                                        spacing: a.double("spacing", default: 12, in: 6...128),
                                        setback: a.double("setback", default: 2, in: 0...64),
                                        seed: a.integer("seed", default: 1), source: a.mapName("source", keeping: nil))
        return changed(try game.placeStreet(request))
    }
}
