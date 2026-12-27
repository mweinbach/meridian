import Foundation
import XCTest
@testable import Meridian

final class LandscapeTests: XCTestCase {
    private let center = SIMD2(36.0, 36.0)
    private var pad: TerrainEdit {
        TerrainEdit(center: center, radius: 96, mode: .flatten, value: 5, falloff: 0)
    }
    private var lane: TerrainEdit {
        TerrainEdit(center: SIMD2(0, 36), radius: 6, mode: .road, value: 3,
                    knots: [D3(36, 4, 36), D3(72, 5, 36)])
    }
    private func paint(_ rule: TerrainBiome, amount: Double = 1) -> TerrainEdit {
        TerrainEdit(center: center, radius: 64, mode: .paint, value: amount, falloff: 0, biome: rule)
    }

    func testBrushFeatherAndOrderedBiomeWeights() throws {
        let field = TerrainStream()
        let disk = TerrainEdit(center: center, radius: 12, mode: .raise, value: 6, falloff: 0.5)
        var meadow = paint(TerrainBiome(.meadow))
        meadow.radius = 12
        meadow.falloff = 0.5
        field.replaceEdits([pad, disk, meadow])
        XCTAssertEqual(field.height(x: 42, z: 36), 11)
        XCTAssertEqual(field.height(x: 45, z: 36), 8)
        XCTAssertEqual(field.height(x: 48, z: 36), 5)
        XCTAssertEqual(field.habitat(x: 42, z: 36).meadow, 1)
        XCTAssertEqual(field.habitat(x: 45, z: 36).meadow, 0.5)
        XCTAssertEqual(field.habitat(x: 48, z: 36).meadow, 0)
        let blend = paint(TerrainBiome(.marsh), amount: 0.25)
        XCTAssertFalse(field.replaceEdits([pad, disk, meadow, blend]))
        let site = field.habitat(x: 45, z: 36)
        XCTAssertEqual(site.marsh, 0.25)
        XCTAssertEqual(site.meadow, 0.375)
        XCTAssertEqual(site.natural, 0.375)
        XCTAssertGreaterThan(site.slope, 35)
        XCTAssertEqual(field.habitat(x: 36, z: 36).slope, 0, accuracy: 0.001)
        XCTAssertTrue((0...1).contains(site.moisture))
        field.replaceEdits([pad, disk, meadow, blend, paint(TerrainBiome(.natural))])
        XCTAssertEqual(field.habitat(x: 45, z: 36).natural, 1)
        XCTAssertEqual(field.height(x: 45, z: 36), 8)
    }

    func testCellOwnershipSeedRulesAndExclusionAcrossSectors() throws {
        var field = TerrainField(seed: 17)
        let a = D3(12, 0, 36), b = D3(60, 0, 36)
        var rule = TerrainBiome(.woodland, seed: 41, maxSlope: 1)
        _ = field.replaceEdits([pad, paint(rule)])
        let left = field.plants(around: a, lod: 0), right = field.plants(around: b, lod: 0)
        XCTAssertFalse(left.isEmpty)
        XCTAssertTrue(left.allSatisfy { $0.point.x < 36 && $0.point.y == 5 })
        XCTAssertTrue(right.allSatisfy { $0.point.x >= 36 && $0.point.y == 5 })
        XCTAssertEqual(Set((left + right).map(\.point)).count, left.count + right.count)
        let distant = field.plants(around: b, lod: 3)
        XCTAssertFalse(distant.isEmpty)
        XCTAssertEqual(distant, right.filter { $0.species == .spruce || $0.species == .fir })
        let reserve = TerrainEdit(center: center, radius: 15, mode: .exclude, value: 1, falloff: 0)
        _ = field.replaceEdits([pad, paint(rule), reserve])
        let open = field.plants(around: b, lod: 0) + field.plants(around: a, lod: 0)
        XCTAssertLessThan(open.count, left.count + right.count)
        XCTAssertTrue(open.allSatisfy { hypot($0.point.x - 36, $0.point.z - 36) >= 15 })
        _ = field.replaceEdits([pad, paint(rule)])
        XCTAssertEqual(right, field.plants(around: b, lod: 0))
        XCTAssertEqual(left, field.plants(around: a, lod: 0))
        rule.seed += 1
        _ = field.replaceEdits([pad, paint(rule)])
        XCTAssertNotEqual(left, field.plants(around: a, lod: 0))
        rule.altitude.x = 10
        _ = field.replaceEdits([pad, paint(rule)])
        XCTAssertTrue(field.plants(around: a, lod: 0).isEmpty)
        rule.altitude.x = 0
        rule.moisture = .zero
        _ = field.replaceEdits([pad, paint(rule)])
        XCTAssertTrue(field.plants(around: a, lod: 0).isEmpty)
        rule.moisture = SIMD2(0, 1)
        XCTAssertFalse(rule.accepts(y: 4, up: 0.75, wetness: 0.45))
    }

    func testPathReplacementUpdatesBothSidesOfSectorAndUndoRemovesOldGrade() throws {
        let stream = TerrainStream(seed: 11)
        stream.replaceEdits([pad, lane])
        XCTAssertEqual(stream.height(x: 18, z: 37), 3.5, accuracy: 1e-9)
        XCTAssertEqual(stream.height(x: 36, z: 40.5), 4.5, accuracy: 1e-9)
        XCTAssertEqual(stream.footing(at: D3(36, 4, 36)), .gravel)
        XCTAssertEqual(stream.habitat(x: 36, z: 36).exclusion, 1)
        func probe(_ x: Double) throws -> Double {
            let p = D3(x, 15, 36)
            let hit = try XCTUnwrap(stream.surfacePoint(origin: p, direction: D3(0, -1, 0), maximum: 30))
            XCTAssertEqual(hit.y, stream.height(x: x, z: 36), accuracy: 0.001)
            return hit.y
        }
        XCTAssertEqual(try probe(35.5), 4 - 0.5 / 36, accuracy: 0.001)
        XCTAssertEqual(try probe(36.5), 4 + 0.5 / 36, accuracy: 0.001)
        var bend = lane
        bend.knots?[0] = D3(36, 2, 19)
        stream.replaceEdits([pad, bend])
        XCTAssertEqual(try probe(36), 5, accuracy: 0.001)
        XCTAssertEqual(stream.height(x: 36, z: 19), 2, accuracy: 1e-9)
        XCTAssertEqual(stream.habitat(x: 36, z: 36).exclusion, 0)
        let fork = stream.fork()
        stream.replaceEdits([pad])
        XCTAssertEqual(stream.height(x: 36, z: 19), 5)
        XCTAssertEqual(fork.height(x: 36, z: 19), 2, accuracy: 1e-9)
        stream.replaceEdits([pad, lane])
        XCTAssertEqual(try probe(36), 4, accuracy: 0.001)
    }

    func testRemoteSplineBucketsUseLocalPrecisionAndOneContinuousGrade() throws {
        let x = 1_000_000_000_000.0, z = -x
        let cut = TerrainEdit(center: SIMD2(x - 64, z), radius: 5, mode: .river, value: 2,
                              knots: [D3(x, 1, z), D3(x + 96, -0.5, z)])
        let game = Game(seed: 9)
        try game.sculpt(cut)
        for i in [-32.125, -32, -31.875, -0.125, 0, 0.125, 31.875, 32, 32.125] {
            let level = try XCTUnwrap(game.groundHeight(x: x + i, z: z + 1))
            XCTAssertEqual(level, 1 - i / 64, accuracy: 1e-9)
            XCTAssertEqual(game.terrainHabitat(x: x + i, z: z + 1)?.exclusion, 1)
        }
        XCTAssertEqual(game.terrainHabitat(x: x + 96, z: z + 6)?.exclusion, 0)
        let wet = try XCTUnwrap(game.terrainHabitat(x: x, z: z))
        let copy = Game()
        try copy.load(game.save())
        XCTAssertEqual(copy.terrainHabitat(x: x, z: z), wet)
        XCTAssertEqual(copy.terrainEdits.first?.controls, cut.controls)
    }

    func testChannelZeroGradeBodyAndBakedBedSampleOneField() throws {
        let game = Game()
        var bed = lane
        bed.mode = .river
        bed.value = 0
        bed.knots = [D3(72, 0, 36)]
        try game.replaceTerrainEdits([pad, bed])
        var tank = Entity(id: "Canal", position: D3(36, 0, 36))
        tank.basin = BasinSettings(columns: 11, rows: 15, cellSize: 1, level: 0.5)
        try game.upsert(tank)
        try game.bakeBasinBed(tank.id, from: [], terrain: true)
        let center = try XCTUnwrap(game.basinSample(tank.id, at: SIMD2(36, 36)))
        XCTAssertEqual(center.bed, 0)
        XCTAssertEqual(center.depth, 0.5)
        XCTAssertEqual(game.basinSample(tank.id, at: SIMD2(36, 43))?.bed, 5)
        try game.upsert(Entity(id: "Walker", position: D3(20, 0.5, 36), body: Body(shape: .sphere)))
        game.step()
        bed.value = 1
        bed.knots = [D3(72, 1, 36)]
        try game.replaceTerrainEdits([pad, bed])
        game.step(ticks: 2)
        XCTAssertEqual(try XCTUnwrap(game.entities["Walker"]).position.y, 1.5, accuracy: 0.001)
        XCTAssertEqual(game.groundHeight(x: 20, z: 36), 1)
        XCTAssertEqual(game.basinSample(tank.id, at: SIMD2(36, 36))?.bed, 0, "Baking is explicit")
    }

    func testRegisteredModuleAndStampBudget() throws {
        let game = Game()
        try game.replaceTerrainEdits([pad, lane])
        XCTAssertTrue(game.register(mesh: Mesh.cube(), as: "Kiosk"))
        let roots = try game.placeStreet(TerrainStreet(name: "Supply", route: 1, side: .right, source: "Kiosk"))
        let id = try XCTUnwrap(roots.first)
        let model = try XCTUnwrap(game.worldEntity(id + " Model"))
        XCTAssertEqual(model.mesh, "Kiosk")
        XCTAssertEqual(model.body?.shape, .mesh)
        let root = try XCTUnwrap(game.entities[id])
        XCTAssertEqual(model.position.y - Double(model.scale.y) / 2,
                       root.position.y + Double(root.scale.y) / 2, accuracy: 1e-5)
        let before = game.terrainEdits
        let full = Array(repeating: lane, count: TerrainEdit.maximumCount / 3 + 1)
        XCTAssertThrowsError(try game.replaceTerrainEdits(full))
        XCTAssertEqual(game.terrainEdits, before)
    }

    func testDistrictReserveSeedSaveReloadAndRejectedReplay() throws {
        let game = Game(seed: 71)
        let exclusion = TerrainEdit(center: SIMD2(18, 24), radius: 6, mode: .exclude, value: 1)
        let layer = [pad, lane, paint(TerrainBiome(.meadow, seed: 52)), exclusion]
        try game.replaceTerrainEdits(layer)
        let layout = TerrainStreet(name: "Pier", route: 1, side: .left, seed: 92)
        let twin = try game.fork()
        let ids = try game.placeStreet(layout)
        XCTAssertFalse(ids.isEmpty)
        XCTAssertFalse(ids.contains("Pier 3"))
        XCTAssertTrue(ids.contains("Pier 1"))
        XCTAssertEqual(try twin.placeStreet(layout), ids)
        XCTAssertEqual(twin.entities, game.entities)
        XCTAssertEqual(game.terrainEdits.count, layer.count + ids.count)
        for id in ids {
            let root = try XCTUnwrap(game.entities[id])
            XCTAssertEqual(root.solid, true)
            XCTAssertNotNil(game.entities[id + " Facade"])
            XCTAssertEqual(game.terrainHabitat(x: root.position.x, z: root.position.z)?.exclusion, 1)
        }
        let saved = try game.save()
        let copy = Game(terrain: false)
        try copy.load(saved)
        XCTAssertEqual(copy.terrainEdits, game.terrainEdits)
        XCTAssertEqual(copy.entities, game.entities)
        XCTAssertEqual(try copy.save(), saved)
        XCTAssertThrowsError(try copy.placeStreet(layout))
        var bad = lane
        bad.knots = [D3(0, 19, 36)]
        XCTAssertThrowsError(try copy.replaceTerrainEdits([pad, bad]))
        bad = paint(TerrainBiome(.marsh, moisture: SIMD2(0.9, 0.3)))
        XCTAssertThrowsError(try copy.sculpt(bad))
        XCTAssertEqual(try copy.save(), saved)
        let old = #"{"center":[5,6],"radius":4,"mode":"smooth","value":0.6,"falloff":0.5}"#
        let brush = try JSONDecoder().decode(TerrainEdit.self, from: Data(old.utf8))
        XCTAssertNil(brush.knots)
        XCTAssertNil(brush.biome)
        XCTAssertTrue(brush.isValid)
    }
}
