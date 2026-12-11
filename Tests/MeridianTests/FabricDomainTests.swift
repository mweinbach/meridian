import XCTest
@testable import Meridian

final class FabricDomainTests: XCTestCase {
    @discardableResult
    private func panel(_ game: Game, _ name: String, position: D3 = .zero, pitch: Float = 0,
                       material: String? = nil, fabric: FabricSettings = .init()) throws -> Entity {
        if game.shapes["panel"] == nil {
            try game.modelShape(ShapeRecipe(kind: "plane", radius: 0.2, height: 0.4, segments: 12), as: "panel")
        }
        var panel = Entity(id: name, mesh: "panel", position: position, pitch: pitch)
        panel.cloth = ClothSettings(collisions: false, fabric: fabric)
        panel.physicalMaterial = material
        try game.upsert(panel)
        return panel
    }

    func testBasinClipsAtBedBankAndBoundaryAndRotatesLiveFlow() throws {
        let game = Game(terrain: false)
        game.physics.waterDensity = 1120
        let origin = D3(1e12, 2, -1e12)
        var channel = Entity(id: "channel", position: origin, yaw: .pi / 2)
        let bank = BasinPatch(center: V2(0.25, -0.25), size: V2(0.5, 0.5), height: 0.8)
        channel.basin = BasinSettings(columns: 4, rows: 4, cellSize: 0.25, level: 0.5,
                                      initialVelocity: V2(1, -2), patches: [bank])
        try game.upsert(channel)
        let cloth = try panel(game, "cloth", position: origin)
        let source = try XCTUnwrap(game.fabricWater(for: cloth, radius: 1, cache: FabricWaterCache()))
        func read(_ local: D3) -> FabricWater.Sample {
            source.sample(V3(Basis(channel).rotate(local)), thickness: 0.01)
        }
        let point = D3(-0.125, 0.3, -0.125)
        let wet = read(point)
        let actual = try XCTUnwrap(game.fluidContact(at: origin + Basis(channel).rotate(point)))
        XCTAssertEqual(wet.fraction, 1)
        XCTAssertEqual(wet.density, Float(actual.density))
        XCTAssertEqual(wet.current, actual.velocity)
        XCTAssertEqual(read(D3(0.125, 0.3, -0.125)).fraction, 0)
        XCTAssertEqual(read(D3(0.625, 0.3, -0.125)).fraction, 0)
        XCTAssertEqual(read(D3(-0.125, -0.1, -0.125)).fraction, 0)
        XCTAssertEqual(read(D3(-0.125, 0.5, -0.125)).fraction, 0.5, accuracy: 1e-6)
        XCTAssertEqual(read(D3(-0.125, 0.6, -0.125)).fraction, 0)
    }

    func testCoatingControlsAbsorptionAndDrainedSheetRetainsMassAcrossSave() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 0
        var pool = Entity(id: "pool", position: .zero)
        pool.basin = BasinSettings(columns: 10, rows: 10, cellSize: 0.1, level: 0.5)
        try game.upsert(pool)
        var coating = PhysicalMaterial.preset(.rubber)
        coating.porosity = 0.5
        try game.setPhysicalMaterial(coating, named: "coating")
        let finishes: [(String, String?)] = [("open", nil), ("sealed", "metal"), ("half", "coating")]
        for (id, material) in finishes {
            try panel(game, id, position: D3(0, 0.25, 0), material: material)
        }
        game.step(ticks: 24)
        let full = try XCTUnwrap(game.clothSaturation("open"))
        XCTAssertGreaterThan(full, 0.6)
        XCTAssertEqual(game.clothReport("sealed")?.submergedFraction, 1)
        XCTAssertEqual(game.clothSaturation("sealed"), 0)
        XCTAssertEqual(try XCTUnwrap(game.clothSaturation("half")), full / 2, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(game.basinReport("pool")).volume, 0.5, accuracy: 1e-6)
        try game.adjustBasin("pool", at: .zero, radius: 2, volume: -1)
        game.step()
        let after = try XCTUnwrap(game.clothReport("half"))
        XCTAssertEqual(after.submergedFraction, 0)
        XCTAssertGreaterThan(try XCTUnwrap(after.wetMass), try XCTUnwrap(after.dryMass))
        let copy = Game()
        try copy.load(game.save())
        for world in [game, copy] { world.step(ticks: 3) }
        XCTAssertEqual(try game.save(), try copy.save())
    }

    func testIndexedTankMatchesDirectProbeForThinAndThickTextiles() throws {
        for spacing: Float in [0.002, 0.08] {
            let settings = LiquidSettings(size: V3(11, 16, 9) * spacing, spacing: spacing,
                                          fillMax: V3(0.8, 0.65, 1), gravity: V3(4, -6, 1.2))
            var tank = Entity(id: "tank", position: .zero, yaw: 0.73)
            tank.liquid = settings
            var state = LiquidState(settings: settings)
            state.addVelocity(V3(1, 2, 3), at: .zero, radius: spacing * 4)
            state.step(settings: settings)
            let index = FabricTank(entity: tank, settings: settings, state: state)
            let frame = Basis(tank)
            for i in 0..<120 {
                let x = Float(i % 9) - 4.1, y = Float(i % 13) - 5.9, z = Float(i % 7) - 3
                let point = frame.rotate(D3(V3(x, y, z) * spacing))
                let direct = state.contact(at: V3(frame.inverse(point)), settings: settings)
                for thickness: Float in [0.0001, 0.05] {
                    let got = index.sample(point, thickness: thickness)
                    XCTAssertEqual(got != nil, direct != nil)
                    if let got, let direct {
                        XCTAssertEqual(got.fraction, saturate(0.5 + direct.depth / thickness), accuracy: 1e-5)
                        XCTAssertLessThan(length(got.current - V3(frame.rotate(D3(direct.velocity)))), 1e-5)
                    }
                }
            }
        }
    }

    func testLocalTankGravitySuppliesPressureWithoutChangingWorldDown() throws {
        func tip(density: Float, direction: Float) throws -> V3 {
            let game = Game(terrain: false)
            game.physics.gravity = 0
            var tank = Entity(id: "tank", position: .zero, yaw: .pi / 2)
            tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1, fillMax: V3(repeating: 1),
                                         gravity: V3(direction, 0, 0), density: density)
            try game.upsert(tank)
            try panel(game, "cloth", pitch: .pi / 2, fabric: FabricSettings(fiberDensity: 1000, drag: 0, absorbency: 0))
            try game.preRoll(ticks: 2, liquids: false)
            XCTAssertEqual(game.clothReport("cloth")?.submergedFraction, 1)
            XCTAssertTrue(game.liquidStates.isEmpty)
            return try XCTUnwrap(game.clothMotion["cloth"]?.particles.last).point
        }
        let low = try tip(density: 500, direction: 5)
        let heavy = try tip(density: 1500, direction: 5)
        let reverse = try tip(density: 500, direction: -5)
        XCTAssertLessThan(low.z, -0.0001)
        XCTAssertLessThan(heavy.z, 2 * low.z)
        XCTAssertEqual(low.z, -reverse.z, accuracy: 1e-5)
    }

    func testTankSelectionIsPerVertexAndBeatsBasinAndSeaOnlyWhereWet() throws {
        let game = Game(terrain: false)
        game.environment.ocean = Ocean(level: 1, height: 0)
        var pond = Entity(id: "pond", position: D3(0, -0.2, 0))
        pond.basin = BasinSettings(columns: 12, rows: 12, cellSize: 0.1, initialVelocity: V2(-2, 0))
        try game.upsert(pond)
        var tank = Entity(id: "tank", position: .zero)
        tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1, fillMax: V3(0.5, 1, 1),
                                     initialVelocity: V3(1, 0, 0), density: 800)
        try game.upsert(tank)
        let cloth = try panel(game, "cloth")
        let source = try XCTUnwrap(game.fabricWater(for: cloth, radius: 2, cache: FabricWaterCache()))
        for x: Float in [-0.25, 0.25, 0.75] {
            let point = V3(x, 0, 0)
            let wet = source.sample(point, thickness: 0.001)
            let contact = try XCTUnwrap(game.fluidContact(at: D3(point)))
            XCTAssertEqual(wet.fraction, 1)
            XCTAssertEqual(wet.density, Float(contact.density))
            XCTAssertLessThan(length(wet.current - contact.velocity), 1e-6)
        }
    }

    func testPendingTankAndWorkerClothSeeSameCurrentAsSerialSimulation() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 0
        var tank = Entity(id: "tank", position: .zero)
        tank.liquid = LiquidSettings(size: V3(repeating: 1), spacing: 0.1, fillMax: V3(1, 0.8, 1))
        try game.upsert(tank)
        for id in ["one", "two"] { try panel(game, id, pitch: .pi / 2) }
        game.step()
        try game.stirLiquid("tank", at: .zero, velocity: V3(0, 0, 3), radius: 0.22)
        let serial = try game.fork()
        let pending = try XCTUnwrap(game.advanceLiquids(overlapCloth: true))
        game.updateCloth(overlap: true, water: FabricWaterCache(pending: pending))
        game.liquidStates[pending.id] = pending.task.finish()
        XCTAssertNil(serial.advanceLiquids(overlapCloth: false))
        serial.updateCloth()
        XCTAssertGreaterThan(try XCTUnwrap(game.clothReport("one")).peakSpeed, 0.001)
        XCTAssertEqual(try game.save(), try serial.save())
    }

    func testRotatedGarmentReceivesTankPressureInWorldSpace() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 0
        var tank = Entity(id: "tank", position: D3(1e12, 0, -1e12), yaw: .pi / 2)
        tank.liquid = LiquidSettings(size: V3(repeating: 1.6), spacing: 0.12, fillMax: V3(repeating: 1),
                                     gravity: V3(4, 0, 0))
        try game.upsert(tank)
        let profile = (0...5).map { V2(0.2, Float($0) / 5) }
        let mesh = try ShapeRecipe(kind: "lathe", segments: 20, profile: profile).build()
        let part = Model.Part(mesh: mesh, material: Material(kind: .fabric))
        game.register(model: Model(parts: [part]), as: "shell")
        var coat = Entity(id: "coat", mesh: "shell", position: tank.position - D3(0, 0.5, 0), yaw: -0.73)
        coat.garment = GarmentSettings(parts: [0], pinY: 1, hemY: 0)
        try game.upsert(coat)
        let before = try XCTUnwrap(game.liquidState("tank"))
        try game.preRoll(ticks: 4, liquids: false)
        let motion = try XCTUnwrap(game.garments.motion["coat"])
        XCTAssertEqual(motion.soak?.immersed, 1)
        XCTAssertGreaterThan(motion.saturation, 0.1)
        let hem = motion.particles.suffix(GarmentRig.columns)
        let sum = hem.reduce(D3.zero) { $0 + Basis(coat).rotate(D3($1.offset)) }
        XCTAssertLessThan(sum.z / Double(hem.count), -0.0001)
        XCTAssertEqual(before, game.liquidState("tank"))
    }
}
