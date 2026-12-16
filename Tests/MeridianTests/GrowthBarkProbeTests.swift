import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class GrowthBarkProbeTests: XCTestCase {
    static func mirrored(_ mesh: Mesh) -> (first: Int, second: Int, forked: Int, mixedTotal: Int) {
        var first = 0, second = 0, forked = 0
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let v = (0..<3).map { mesh.vertices[Int(mesh.indices[t + $0])] }
            guard v.contains(where: { $0.liquid != .zero }) else { continue }
            forked += 1
            let s = v.map { $0.fork.sets($0.uv) }
            func area(_ a: V2, _ b: V2, _ c: V2) -> Float { let x = b - a, y = c - a; return x.x * y.y - x.y * y.x }
            let one = area(s[0].first, s[1].first, s[2].first), two = area(s[0].second, s[1].second, s[2].second)
            if one < 0 { first += 1 }
            if two < 0 { second += 1 }
        }
        return (first, second, forked, 0)
    }

    func probe(_ name: String, _ json: String, tile: V2) throws {
        for mode in [0] {

            let recipe = try JSONDecoder().decode(GrowthRecipe.self, from: Data(json.utf8))
            let start = Date()
            let mesh = try recipe.build(threads: 8).parts[0].mesh
            let time = Date().timeIntervalSince(start)
            let m = Self.mirrored(mesh)
            let slip = GrowthBarkJoinTests.slips(mesh, mixed: true)
            let strain = GrowthBarkJoinTests.strain(mesh, tile: tile)
            print("PROBE \(name) mode \(mode): mirrored first \(m.first) second \(m.second) of \(m.forked) forked; slip \(slip.length) m worst \(slip.worst); single flipped \(strain.flipped) strained \(strain.strained); \(time) s")
        }
    }

    func testProbe() throws {

        try probe("test", "{\(GrowthBarkJoinTests.tree),\"bark\":{\"tile\":[0.4,0.8]}}", tile: V2(0.4, 0.8))
        try probe("oak250", #"{"seed":3,"triangleBudget":250000,"trunk":{"length":4,"radius":0.26,"taper":0.3,"randomness":0.2,"flare":0.7},"levels":[{"count":8,"start":0.35,"length":0.75,"falloff":0.5,"angle":1.05,"randomness":0.35,"phototropism":0.5,"gravity":0.25},{"count":7,"start":0.15,"length":0.5,"angle":0.8,"randomness":0.45,"phototropism":0.3},{"count":6,"start":0.15,"length":0.45,"angle":0.75,"randomness":0.5}],"envelope":{"kind":"ellipsoid","size":[8,7,8],"center":[0,3.8,0]},"bark":{"tile":[0.5,1]}}"#, tile: V2(0.5, 1))
        try probe("conifer", #"{"seed":11,"triangleBudget":200000,"trunk":{"length":7,"radius":0.18,"taper":0.05,"segments":14,"randomness":0.04,"flare":0.4},"levels":[{"count":60,"start":0.1,"end":0.98,"length":0.36,"falloff":0.92,"radius":0.25,"taper":0.2,"angle":1.45,"arrangement":"whorl","whorl":4,"randomness":0.15,"gravity":0.35,"phototropism":0.1},{"count":16,"start":0.1,"length":0.3,"falloff":0.5,"radius":0.5,"angle":0.8,"arrangement":"alternate","randomness":0.3,"gravity":0.2},{"count":8,"start":0.1,"length":0.4,"falloff":0.3,"angle":0.7,"arrangement":"alternate","randomness":0.4}],"envelope":{"kind":"cone","size":[5,7.4,5],"center":[0,3.7,0]},"bark":{}}"#, tile: V2(0.3, 0.6))
        try probe("coral", #"{"seed":7,"triangleBudget":250000,"junction":0.9,"trunk":{"length":0.25,"radius":0.05,"taper":0.8,"segments":4,"count":6,"spread":0.9,"randomness":0.3,"flare":0.8},"levels":[{"count":3,"start":0.6,"end":1,"length":1.6,"falloff":0,"radius":0.8,"taper":0.7,"angle":0.55,"arrangement":"opposite","segments":8,"randomness":0.6,"phototropism":1.6},{"count":3,"start":0.4,"end":1,"length":0.6,"falloff":0.2,"radius":0.8,"taper":0.6,"angle":0.5,"segments":6,"randomness":0.6,"phototropism":1.4},{"count":2,"start":0.5,"end":1,"length":0.5,"radius":0.85,"taper":0.5,"angle":0.45,"segments":5,"randomness":0.5,"phototropism":1.2}],"envelope":{"kind":"ellipsoid","center":[0,0,0],"size":[1.8,2.2,1.8]},"bark":{"tile":[0.1,0.1]}}"#, tile: V2(0.1, 0.1))
    }
}
