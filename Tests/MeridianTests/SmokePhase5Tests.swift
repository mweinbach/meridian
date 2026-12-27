import Foundation
import XCTest
#if canImport(MetalKit)
import Metal
#endif
@testable import Meridian

final class SmokePhase5Tests: XCTestCase {
    private let size = [48, 33, 33]   // partial Y/Z bricks

    private func initialGrid() -> SmokeGridState {
        var grid = SmokeGridState(nx: size[0], ny: size[1], nz: size[2])
        grid.hasActiveContent = true
        let donor = (13 * grid.ny + 13) * grid.nx + 7
        grid.density[donor] = 2
        grid.temperature[donor] = 1
        grid.fuel[donor] = 0.5
        grid.u = [Float](repeating: 1, count: grid.u.count)
        return grid
    }

    private func advance(_ state: inout SmokeGridState, sparse: Bool, parallel: Bool) {
        let volume = SmokeVolume(resolution: size, kind: .fireAndSmoke, pressureIterations: 8)
        state.step(settings: volume, domainPosition: .zero,
                   domainBasisX: D3(1, 0, 0), domainBasisY: D3(0, 1, 0), domainBasisZ: D3(0, 0, 1),
                   domainScale: V3(repeating: 1), emitters: [], obstacles: [], forceFields: [],
                   terrain: nil, dt: 1.0 / 60, time: 0, parallel: parallel, sparseScalars: sparse)
    }

    private func assertSameFields(_ a: SmokeGridState, _ b: SmokeGridState) {
        XCTAssertEqual(a.density, b.density)
        XCTAssertEqual(a.temperature, b.temperature)
        XCTAssertEqual(a.fuel, b.fuel)
        XCTAssertEqual(a.u, b.u)
        XCTAssertEqual(a.v, b.v)
        XCTAssertEqual(a.w, b.w)
        XCTAssertEqual(a.stepTick, b.stepTick)
    }

    func testEmptyPruningAndTransportAcrossFacesAndBeyondHalo() throws {
        var empty = SmokeGridState(nx: size[0], ny: size[1], nz: size[2])
        empty.hasActiveContent = true
        advance(&empty, sparse: true, parallel: true)
        XCTAssertEqual(empty.transportReport?.transportCells, 0)
        XCTAssertFalse(empty.hasActiveContent)

        var sparse = initialGrid()
        // x=24 has an isolated, 17-cell backtrace to x=7. The reverse
        // trace reads a region with no active donors.
        let fast = (13 * sparse.ny + 13) * (sparse.nx + 1) + 24
        sparse.u[fast] = 21.25
        sparse.u[fast + 1] = 21.25
        var dense = sparse
        advance(&sparse, sparse: true, parallel: true)
        advance(&dense, sparse: false, parallel: false)
        let work = try XCTUnwrap(sparse.transportReport)
        XCTAssertEqual(work.occupiedBricks, 1)
        XCTAssertLessThan(work.transportCells, sparse.cellCount / 2)
        XCTAssertEqual(work.scalarScratchBytes, work.transportCells * 4)
        XCTAssertGreaterThan(sparse.density[(13 * sparse.ny + 13) * sparse.nx + 8], 0)
        XCTAssertGreaterThan(sparse.density[(13 * sparse.ny + 13) * sparse.nx + 24], 0)
        assertSameFields(dense, sparse)
    }

    func testCheckpointReconstructsTopologyWithoutDiverging() throws {
        let game = Game(seed: 6, terrain: false)
        var domain = Entity(id: "hot", mesh: "cube", position: .zero)
        domain.smokeVolume = SmokeVolume(resolution: size, kind: .fireAndSmoke, pressureIterations: 8)
        try game.upsert(domain)
        var original = initialGrid()
        advance(&original, sparse: true, parallel: true)
        let bytes = try XCTUnwrap(ExactSmokeCheckpoint.encode(["hot": original]))
        var restored = try XCTUnwrap(ExactSmokeCheckpoint.decode(bytes, matching: game)?["hot"])
        XCTAssertNil(restored.scalarBricks)
        advance(&original, sparse: true, parallel: false)
        advance(&restored, sparse: true, parallel: true)
        assertSameFields(original, restored)
        XCTAssertEqual(original.transportReport, restored.transportReport)
    }

    func testDragKeepsCrossBrickDonorsAndAmbientFog() throws {
        let game = Game(seed: 8, terrain: false)
        var domain = Entity(id: "gas", mesh: "cube", position: .zero, scale: V3(repeating: 1))
        domain.smokeVolume = SmokeVolume(resolution: size, dragStrength: 2)
        try game.upsert(domain)
        var grid = initialGrid()
        advance(&grid, sparse: true, parallel: false)
        game.smokeStates["gas"] = grid
        let drag = try XCTUnwrap(game.activeSmokeDragVolumes().first)
        let edge = D3(8.0 / 48 - 0.5, 13.5 / 33 - 0.5, 13.5 / 33 - 0.5)
        let sampled = try game.smokeSample(at: edge, entity: "gas")
        XCTAssertGreaterThan(sampled.density, 0)
        XCTAssertEqual(try XCTUnwrap(drag.sample(at: edge)).density, Double(sampled.density), accuracy: 1e-5)
        let far = D3(0.36, 0.36, 0.36)
        XCTAssertNil(drag.sample(at: far))
        domain.smokeVolume?.ambientDensity = 0.3
        try game.upsert(domain)
        let fog = try XCTUnwrap(game.activeSmokeDragVolumes().first)
        XCTAssertEqual(try XCTUnwrap(fog.sample(at: far)).density, 0.3, accuracy: 1e-5)
    }

    func testBrickAtlasStoresNeighborTexelsAndSkipsEmptySpace() throws {
        var grid = initialGrid()
        let storage = grid.packedStorage()
        let atlas = try XCTUnwrap(SmokeBrickAtlas(storage))
        XCTAssertLessThan(atlas.data.count, storage.data.count)
        let map = try XCTUnwrap(storage.bricks)
        let page = map.index(8, 13, 13)
        let slot = Int(VolumeHalf.lut[Int(atlas.data[2 * page])]) - 1
        XCTAssertGreaterThanOrEqual(slot, 0)
        XCTAssertEqual(atlas.data[map.index(40, 13, 13) * 2], 0)
        let x = slot % (atlas.width / 10) * 10
        let y = slot / (atlas.width / 10) * 10 + 6
        let offset = ((7 * atlas.height + y) * atlas.width + x) * 2
        XCTAssertEqual(VolumeHalf.lut[Int(atlas.data[offset])], 2)
        XCTAssertEqual(VolumeHalf.lut[Int(atlas.data[offset + 1])], 1)
    }

    #if canImport(MetalKit)
    func testRepeatedMetalPreparationUsesAtlasAndInvalidatesOnSeek() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device unavailable") }
        let game = Game(seed: 1, terrain: false)
        var box = Entity(id: "box", mesh: "cube", position: .zero)
        box.smokeVolume = SmokeVolume(resolution: size, pressureIterations: 8)
        try game.upsert(box)
        game.smokeStates["box"] = initialGrid()
        let scene = game.scene(indirect: false)
        let atlas = try XCTUnwrap(SmokeBrickAtlas(try XCTUnwrap(scene.volumes.first).storage))
        let cache = MetalVolumeCache()
        let first = try cache.prepare(scene.volumes, device: device)
        XCTAssertEqual(first.textures[0].width, atlas.width)
        XCTAssertEqual(first.textures[0].depth, atlas.depth)
        let repeatFrame = try cache.prepare(scene.volumes, device: device)
        XCTAssertTrue(first.textures[0] === repeatFrame.textures[0])
        var replacement = initialGrid()
        replacement.temperature = [Float](repeating: 0.5, count: replacement.cellCount)
        game.smokeStates["box"] = replacement  // same ID and revision, different data
        let next = try cache.prepare(game.scene(indirect: false).volumes, device: device)
        XCTAssertFalse(next.textures[0] === first.textures[0])
        XCTAssertEqual(next.textures[0].width, replacement.nx)
    }
    #endif

    func testHotGridIlluminatesFloorOutsideItsSilhouette() throws {
        let game = Game(seed: 3, terrain: false)
        game.environment.sunColor = .zero
        game.environment.lights = []
        game.environment.fogDensity = 0
        game.camera = Camera(position: D3(0, 4, 0), yaw: 0, pitch: -1.56)
        try game.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.25, 0),
                               scale: V3(12, 0.5, 12), color: V3(repeating: 0.8)))
        var domain = Entity(id: "flame", mesh: "cube", position: D3(0, 0.8, 0))
        domain.smokeVolume = SmokeVolume(resolution: [8, 8, 8], kind: .fire, emissionStrength: 100)
        try game.upsert(domain)
        var grid = SmokeGridState(nx: 8, ny: 8, nz: 8)
        grid.temperature = [Float](repeating: 1, count: 512)
        grid.hasActiveContent = true
        game.smokeStates["flame"] = grid
        let dark = game.scene(indirect: false)
        XCTAssertTrue(dark.lights.isEmpty)
        domain.smokeVolume?.fireLighting = .live
        try game.upsert(domain)
        let live = game.scene(indirect: false)
        let light = try XCTUnwrap(live.lights.first)
        XCTAssertEqual(live.lights.count, 1)
        XCTAssertEqual(light.position.y, 0.8, accuracy: 0.0001)
        XCTAssertGreaterThan(light.color.x, light.color.z)
        let renderer = SoftwareRenderer()
        let settings = try RenderSettings(width: 96, height: 72)
        let a = renderer.render(dark, settings: settings)
        let b = renderer.render(live, settings: settings)
        // An off-axis floor sample cannot see the emissive grid directly.
        let sample = 36 * 96 + 73
        XCTAssertGreaterThan(b.pixels[sample].x, a.pixels[sample].x + 0.001)
        domain.smokeVolume?.fireLighting = .offline
        try game.upsert(domain)
        let offline = game.scene(indirect: false)
        XCTAssertEqual(offline.lights.count, 4)
        XCTAssertEqual(offline.lights.reduce(Float.zero) { $0 + $1.intensity }, light.intensity, accuracy: 0.001)
        domain.smokeVolume?.emissionStrength = 0
        try game.upsert(domain)
        XCTAssertTrue(game.scene(indirect: false).lights.isEmpty)
    }

    func testOverlappingVolumesMixIndependentOfEntryTie() throws {
        let game = Game(seed: 4, terrain: false)
        game.environment.sunColor = .zero
        game.camera = Camera(position: D3(0, 0, 2), yaw: 0, pitch: 0)
        for name in ["a", "b"] {
            var fog = Entity(id: name, mesh: "cube", position: .zero)
            fog.smokeVolume = SmokeVolume(color: name == "a" ? V3(1, 0, 0) : V3(0, 0, 1),
                                         densityScale: 1.5, ambientDensity: 1)
            try game.upsert(fog)
        }
        var scene = game.scene(indirect: false)
        let light = SoftwareLighting(scene, extent: V2(96, 72), shadows: nil, reflection: nil)
        func ray(_ scene: RenderScene) -> (V3, Float) {
            SoftwareVolumes(scene, lighting: light).integrate(origin: .zero, direction: V3(0, 0, -1),
                                                              tMin: 0, tMax: 10, jitter: 0.5)
        }
        let first = ray(scene)
        scene.volumes.reverse()
        let reversed = ray(scene)
        XCTAssertGreaterThan(first.0.x, 0)
        XCTAssertGreaterThan(first.0.z, 0)
        XCTAssertEqual(first.0, reversed.0)
        XCTAssertEqual(first.1, expf(-3), accuracy: 0.0001)
        let shadow = SoftwareVolumes.transmittance(scene.volumes, origin: .zero, direction: V3(0, 0, -1),
                                                    tMin: 0, tMax: 10)
        XCTAssertEqual(shadow, first.1, accuracy: 0.0001)
    }

    func testOpenVDBBakeAndSequenceFramesAreStableAndIsolated() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let game = Game(seed: 5, terrain: false)
        var domain = Entity(id: "plume", mesh: "cube", position: D3(1, 2, 3), scale: V3(2, 3, 4))
        domain.smokeVolume = SmokeVolume(resolution: [9, 12, 10], kind: .fireAndSmoke, pressureIterations: 8)
        try game.upsert(domain)
        var emitter = Entity(id: "jet", mesh: "sphere", position: domain.position, hidden: true)
        emitter.smokeEmitter = SmokeEmitter(density: 2, temperature: 2, fuel: 1, noise: 0)
        try game.upsert(emitter)
        try game.setCutscene(Cutscene(duration: 4, cameras: [
            CameraKey(tick: 0, position: D3(0, 3, 9), yaw: 0, pitch: 0),
            CameraKey(tick: 3, position: D3(2, 3, 8), yaw: 0.3, pitch: 0)
        ]), named: "take")
        let cache = root.appendingPathComponent("take.mcache")
        let live = root.appendingPathComponent("live")
        let baked = root.appendingPathComponent("baked")
        try SimulationCache.bake(game, source: SimulationCacheSource(sequence: "take"), frames: 5, to: cache)
        let a = try game.exportSmokeVDBSequence(entity: "plume", to: live, firstTick: 0, lastTick: 4, every: 2, sequence: "take")
        let b = try game.exportSmokeVDBSequence(entity: "plume", to: baked, firstTick: 0, lastTick: 4, every: 2, cache: cache)
        XCTAssertEqual(a.frames.map(\.tick), [0, 2, 4])
        XCTAssertEqual(a.frames.map(\.file), b.frames.map(\.file))
        XCTAssertEqual(b.grids, ["density", "temperature", "fuel"])
        XCTAssertEqual(b.frames.first?.activeVoxels, 0)
        XCTAssertGreaterThan(try XCTUnwrap(b.frames.last).activeVoxels, 0)
        let manifest = try Data(contentsOf: baked.appendingPathComponent("manifest.json"))
        XCTAssertEqual(try JSONDecoder().decode(SmokeVDBManifest.self, from: manifest), b)
        let player = try SimulationCachePlayer(url: cache, scene: game)
        for frame in b.frames {
            XCTAssertEqual(frame.voxelToWorld.count, 16)
            XCTAssertEqual(frame.voxelToWorld[12], 1.0 / 9, accuracy: 1e-8)
            XCTAssertEqual(frame.voxelToWorld, a.frames[0].voxelToWorld)
            let data = try Data(contentsOf: baked.appendingPathComponent(frame.file))
            let shown = try player.seek(frame.tick)
            let (expected, _) = try shown.encodeSmokeVDB(entity: "plume", localSpace: false, includeFuel: true)
            XCTAssertEqual(data, expected.data)
            XCTAssertEqual(data.prefix(8), Data(OpenVDBExport.magic))
        }
        XCTAssertEqual(game.tick, 0)
        XCTAssertTrue(game.smokeStates.isEmpty)
        let refused = root.appendingPathComponent("short")
        XCTAssertThrowsError(try game.exportSmokeVDBSequence(entity: "plume", to: refused, firstTick: 1, lastTick: 5, cache: cache))
        XCTAssertFalse(FileManager.default.fileExists(atPath: refused.path))
        XCTAssertThrowsError(try game.exportSmokeVDBSequence(entity: "plume", to: baked, firstTick: 1, lastTick: 1, cache: cache))
    }
}
