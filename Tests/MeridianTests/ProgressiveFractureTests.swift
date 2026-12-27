import XCTest
@testable import Meridian

final class ProgressiveFractureTests: XCTestCase {
    private func deck(_ game: Game, _ id: String, at p: D3, mass: Float = 1) throws {
        var part = Entity(id: id, position: p, scale: V3(1.95, 0.25, 1))
        part.body = Body(mass: mass, restitution: 0)
        try game.upsert(part)
    }

    private func hold(_ game: Game, _ name: String, a: String, b: String? = nil,
                      at anchor: D3, limit: Double = 1000, material: BondMaterial = .init()) throws {
        var joint = try game.joint(.fixed, a: a, b: b, anchor: anchor)
        joint.breakForce = limit
        joint.bond = material
        try game.setBodyJoint(joint, named: name)
    }

    func testElasticRecoveryYieldPermanentSetAndRepeatedSubcriticalFatigue() throws {
        let material = BondMaterial(endurance: 0.4, yieldPoint: 0.75, plasticRate: 6,
                                    fatigueRate: 4, recovery: 3, yieldTravel: 0.02)
        var history = BondDamage()
        history.advance(load: 0.3, material: material)
        XCTAssertGreaterThan(history.stress, 0)
        for _ in 0..<30 { history.advance(load: 0, material: material) }
        XCTAssertEqual(history.stress, 0)
        XCTAssertEqual(history.damage, 0)

        history.advance(load: 0.85, material: material, reaction: D3(0, 5, 0))
        let permanent = history.plastic, slip = history.slip
        XCTAssertGreaterThan(permanent, 0)
        XCTAssertLessThan(slip.y, 0)
        XCTAssertGreaterThan(history.fatigue, 0)
        XCTAssertNil(history.cause)
        for _ in 0..<60 { history.advance(load: 0, material: material) }
        XCTAssertEqual(history.plastic, permanent)
        XCTAssertEqual(history.slip, slip)
        XCTAssertEqual(history.stress, 0)
        for _ in 0..<200 {
            history.advance(load: 0.7, material: material)
            history.advance(load: 0.05, material: material)
        }
        XCTAssertEqual(history.cause, .fatigue)
        XCTAssertEqual(history.plastic, permanent)
        XCTAssertTrue(history.isValid)
    }

    func testLightDutyThenSolverOverloadUsesOnlyTheFailedSupport() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 10
        try deck(game, "sill", at: D3(0, 5, 0))
        try deck(game, "nose", at: D3(2, 5, 0))
        try deck(game, "walk", at: D3(5, 5, 0))
        try hold(game, "pier", a: "sill", at: D3(-1, 5, 0))
        try hold(game, "seam", a: "nose", b: "sill", at: D3(1, 5, 0))
        try hold(game, "other", a: "walk", at: D3(5, 5, 0))
        game.step(ticks: 90)
        XCTAssertEqual(game.unsupportedFragments, [])
        XCTAssertGreaterThan(try XCTUnwrap(game.bodyJoints["pier"]?.bondDamage).load, 0)
        XCTAssertEqual(game.bodyJoints["seam"]?.bondDamage?.damage, 0)
        XCTAssertEqual(try XCTUnwrap(game.entities["nose"]).position.y, 5, accuracy: 0.01)
        try game.cutBond(named: "pier")
        XCTAssertEqual(game.unsupportedFragments, ["nose", "sill"])
        XCTAssertEqual(game.jointState(named: "pier")?.bond?.cause, .cut)
        let before = try XCTUnwrap(game.entities["nose"])
        XCTAssertEqual(before.body?.mass, 1)
        XCTAssertLessThan(before.velocity.norm, 0.0001)
        game.step(ticks: 25)
        XCTAssertLessThan(try XCTUnwrap(game.entities["nose"]).position.y, 4.5)
        XCTAssertEqual(try XCTUnwrap(game.entities["walk"]).position.y, 5, accuracy: 0.01)
        XCTAssertNil(game.bodyJoints["seam"]?.bondDamage?.cause)
        try game.resetBond(named: "pier")
        XCTAssertEqual(game.unsupportedFragments, [])
        XCTAssertNil(game.bodyJoints["pier"]?.bondDamage)
    }

    func testSustainedLoadYieldsEvenAtRestAndReleasesWithoutExtraImpulse() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 10
        try deck(game, "beam", at: D3(0, 8, 0))
        let material = BondMaterial(endurance: 0.2, yieldPoint: 0.55, plasticRate: 1, fatigueRate: 0)
        try hold(game, "shoe", a: "beam", at: D3(0, 8, 0), limit: 12.5, material: material)
        game.step(ticks: 5)
        let early = try XCTUnwrap(game.jointState(named: "shoe")?.bond)
        XCTAssertGreaterThan(early.plastic, 0)
        XCTAssertLessThan(early.slip.y, 0)
        XCTAssertFalse(early.failed)
        for _ in 0..<180 where game.bodyJoints["shoe"]?.bondDamage?.failed != true { game.step() }
        XCTAssertEqual(game.brokenJoints, ["shoe"])
        XCTAssertEqual(game.bodyJoints["shoe"]?.bondDamage?.cause, .plasticYield)
        XCTAssertLessThan(try XCTUnwrap(game.entities["beam"]).velocity.norm, 0.2)
    }

    func testVoronoiSeedMassMomentumAndBoundedReleaseOrder() throws {
        func assembly() throws -> Game {
            let game = Game(terrain: false)
            game.physics.gravity = 0
            var beam = Entity(id: "beam", position: D3(2, 4, 1), scale: V3(3, 1, 2), velocity: D3(3, 2, -1))
            beam.body = Body(mass: 17, angularVelocity: V3(0, 0.25, 0))
            try game.upsert(beam)
            let source = try XCTUnwrap(game.bodyReport(beam.id))
            let result = try game.fractureEntity("beam", options: CellFractureOptions(count: 9, seed: 13, margin: 0.002),
                                                 bondStrength: 1e7, bondMaterial: BondMaterial(impactEnergy: 1))
            XCTAssertEqual(result.shards.count, 9)
            XCTAssertGreaterThan(result.joints.count, Game.bondReleaseLimit)
            var mass = 0.0, momentum = D3.zero, angular = D3.zero
            for id in result.shards {
                let shard = try XCTUnwrap(game.bodyReport(id))
                let offset = (shard.centerOfMass ?? shard.position) - beam.position
                mass += shard.mass
                momentum += shard.momentum
                angular += shard.angularMomentum + offset.crossed(with: shard.momentum)
            }
            XCTAssertEqual(mass, 17, accuracy: 1e-5)
            XCTAssertLessThan((momentum - beam.velocity * 17).norm, 0.0001)
            XCTAssertLessThan((angular - source.angularMomentum).norm, 0.0001)
            try game.damage(at: beam.position, radius: 20, energy: 100)
            return game
        }
        let first = try assembly(), second = try assembly()
        let names = first.bodyJoints.keys.sorted()
        XCTAssertEqual(names, second.bodyJoints.keys.sorted())
        first.step()
        second.step()
        XCTAssertEqual(first.brokenJoints, Array(names.prefix(Game.bondReleaseLimit)))
        XCTAssertEqual(first.brokenJoints, second.brokenJoints)
        let copy = Game(terrain: false)
        try copy.load(first.save())
        var order = first.brokenJoints
        while order.count < names.count && first.tick <= names.count {
            first.step()
            second.step()
            copy.step()
            XCTAssertEqual(first.brokenJoints, second.brokenJoints)
            XCTAssertEqual(first.brokenJoints, copy.brokenJoints)
            XCTAssertLessThanOrEqual(first.brokenJoints.count, Game.bondReleaseLimit)
            order += first.brokenJoints
        }
        XCTAssertEqual(order, names)
        XCTAssertEqual(first.entities.count, 9)
        XCTAssertEqual(first.bodyJoints, copy.bodyJoints)
        XCTAssertEqual(try first.save(), try copy.save())
    }

    func testUnrepresentableFragmentMassAndInvalidImpactGlueLeaveSourceAlone() throws {
        let game = Game(terrain: false)
        var bead = Entity(id: "bead", position: D3(0, 4, 0))
        bead.body = Body(mass: 0.001)
        try game.upsert(bead)
        let before = try game.save()
        XCTAssertThrowsError(try game.fractureEntity(bead.id, options: CellFractureOptions(count: 2),
                                                     bondStrength: 900, bondMaterial: BondMaterial()))
        bead.cellFracture = CellFractureTrigger(bondMaterial: BondMaterial())
        XCTAssertThrowsError(try game.upsert(bead))
        XCTAssertEqual(try game.save(), before)
        XCTAssertEqual(game.entities.count, 1)
        XCTAssertTrue(game.bodyJoints.isEmpty)
    }

    func testLegacyInstantaneousJointsAndInvalidMaterialAreAtomic() throws {
        let game = Game(terrain: false)
        try deck(game, "door", at: D3(0, 2, 0))
        var old = try game.joint(.fixed, a: "door", anchor: D3(0, 2, 0))
        old.breakForce = 0.1
        try game.setBodyJoint(old, named: "latch")
        let saved = try game.save()
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("\"bondDamage\""))
        XCTAssertThrowsError(try game.updateBodyJoint("latch") { $0.bond = BondMaterial(endurance: 0.9, yieldPoint: 0.2) })
        XCTAssertEqual(try game.save(), saved)
        game.step()
        XCTAssertNil(game.bodyJoints["latch"])
        XCTAssertEqual(game.brokenJoints, ["latch"])
    }
}
