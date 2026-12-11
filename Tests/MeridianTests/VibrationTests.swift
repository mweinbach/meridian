import XCTest
@testable import Meridian

final class VibrationTests: XCTestCase {
    func testRepeatedModesShareOnePlaybackBandWithoutLosingTheirProjection() throws {
        let g = Game(terrain:false)
        var part = Entity(id:"symmetric",position:.zero)
        part.physicalMaterial = "metal"
        part.vibration = Vibration(order:4,modes:24)
        try g.upsert(part)
        let p = D3(0.41,-0.22,0.5), direction = V3(0,0,-1)
        let raw = try XCTUnwrap(g.vibrationReport(part.id,at:p,direction:direction))
        let strike = try XCTUnwrap(g.radiator(part.id,at:p,direction:direction).meshStrike)
        let weights = try XCTUnwrap(raw.participation)
        XCTAssertEqual(raw.frequenciesHz.count,24)
        XCTAssertEqual(strike.frequenciesHz.count,8)
        XCTAssertGreaterThan(strike.frequenciesHz.last!,raw.frequenciesHz[7])
        var index = 0
        for (frequency,projection) in zip(strike.frequenciesHz,strike.coupling) {
            var energy = 0.0
            while index < weights.count && abs(raw.frequenciesHz[index]-frequency) < frequency * 1e-6 {
                energy += Double(weights[index])*Double(weights[index])
                index += 1
            }
            XCTAssertEqual(Double(projection)*Double(projection),energy,accuracy:max(1e-12,energy*1e-6))
        }
        part.vibration?.modes = 4
        try g.upsert(part)
        XCTAssertEqual(g.vibrationReport(part.id)?.frequenciesHz.count,4)
    }

    func testShapeFollowsMaterialScaleAndProxyChangesWithoutStaleModes() throws {
        let g = Game(terrain: false)
        var steel = PhysicalMaterial.preset(.metal)
        try g.setPhysicalMaterial(steel, named: "A")
        var root = Entity(id: "holder", position: D3(1e11,2,0))
        try g.upsert(root)
        var strip = Entity(id: "strip", position: .zero, scale: V3(1,0.01,0.07), parent: root.id)
        strip.physicalMaterial = "A"
        strip.vibration = Vibration()
        try g.upsert(strip)
        let point = root.position + D3(0.43,0,0)
        let first = try XCTUnwrap(g.vibrationReport("strip", at: point))
        XCTAssertEqual(first.area, 0.1614, accuracy: 1e-5)
        XCTAssertEqual(first.mass, 5.495, accuracy: 1e-4)
        XCTAssertEqual(first.frequenciesHz.count, 8)
        XCTAssertEqual(try XCTUnwrap(first.participation).count, 8)
        let fork = try g.fork()
        let reference = g.assets.vibrations["strip"]?.solution
        steel.youngModulus *= 0.25
        try g.setPhysicalMaterial(steel, named: "A")
        let half = try XCTUnwrap(g.vibrationReport("strip"))
        XCTAssertEqual(half.frequenciesHz[0], first.frequenciesHz[0] * 0.5, accuracy: 1e-6)
        XCTAssertEqual(reference, g.assets.vibrations["strip"]?.solution)
        root.scale = V3(repeating: 2)
        try g.upsert(root)
        let large = try XCTUnwrap(g.vibrationReport("strip"))
        XCTAssertEqual(large.frequenciesHz[0], half.frequenciesHz[0] * 0.5, accuracy: 1e-6)
        XCTAssertEqual(large.mass, 8 * half.mass, accuracy: 1e-5)
        XCTAssertEqual(fork.vibrationReport("strip")?.frequenciesHz, first.frequenciesHz)
        let copy = Game(terrain: false)
        try copy.load(g.save())
        XCTAssertEqual(copy.vibrationReport("strip")?.frequenciesHz, large.frequenciesHz)
        let prior = try g.save()
        strip.vibration = Vibration(mesh: "Missing")
        XCTAssertThrowsError(try g.upsert(strip))
        XCTAssertEqual(try g.save(), prior)
        XCTAssertEqual(g.vibrationReport("strip")?.mass, large.mass)
        strip.vibration = nil
        try g.upsert(strip)
        XCTAssertNil(g.vibrationReport("strip"))
        XCTAssertTrue(g.assets.vibrations.isEmpty)
    }

    func testMultipleMaterialsCanShareGeometryAndRetuneByDensity() throws {
        let g = Game(terrain: false)
        var wood = PhysicalMaterial.preset(.wood)
        try g.setPhysicalMaterial(wood, named: "Board")
        var e = Entity(id:"Soundboard",position:.zero,scale:V3(0.5,0.02,0.26))
        e.vibration = Vibration(order: 3)
        e.physicalMaterial = "Board"
        try g.upsert(e)
        let p = D3(0.24,0,0.1)
        let original = try XCTUnwrap(g.vibrationReport(e.id,at:p))
        let basis = g.assets.vibrations[e.id]?.solution
        wood.density *= 4
        try g.setPhysicalMaterial(wood,named:"Board")
        let loaded = try XCTUnwrap(g.vibrationReport(e.id,at:p))
        XCTAssertEqual(g.assets.vibrations[e.id]?.solution,basis)
        XCTAssertEqual(original.mass * 4,loaded.mass,accuracy:1e-6)
        for (a,b) in zip(original.frequenciesHz,loaded.frequenciesHz) { XCTAssertEqual(a, 2*b, accuracy: 1e-5) }
        for (a,b) in zip(try XCTUnwrap(original.participation),try XCTUnwrap(loaded.participation)) {
            XCTAssertEqual(a, 2*b, accuracy: 1e-5)
        }
    }

    func testAtomicShapeReplacementAndDirectionalExcitationUseTheSameSolver() throws {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "box", radius: 0.5, height: 0.012), as: "body")
        var plate = Entity(id: "plate", mesh: "body", position: .zero, scale: V3(0.8,1,0.6))
        plate.surface = .metal
        plate.vibration = Vibration()
        try game.upsert(plate)
        let before = try game.save()
        let original = try XCTUnwrap(game.vibrationReport(plate.id))
        XCTAssertThrowsError(try game.modelShape(ShapeRecipe(kind: "plane", segments: 4), as: "body"))
        XCTAssertEqual(try game.save(), before)
        XCTAssertEqual(game.vibrationReport(plate.id)?.frequenciesHz, original.frequenciesHz)
        try game.modelShape(ShapeRecipe(kind: "box", radius: 0.5, height: 0.02), as: "body")
        let p = D3(0.3,0.01,0.25)
        let loaded = try XCTUnwrap(game.vibrationReport(plate.id, at: p))
        XCTAssertGreaterThan(loaded.frequenciesHz[0], original.frequenciesHz[0])
        let normal = game.radiator("plate", at: p, direction: V3(0,1,0))
        let tangent = game.radiator("plate", at: p, direction: V3(1,0,0))
        XCTAssertEqual(normal.meshStrike?.coupling, loaded.participation)
        XCTAssertNotEqual(normal.meshStrike?.coupling, tangent.meshStrike?.coupling)
        let hit = ContactExcitation(normal, tangent, effectiveMass: 1, closingSpeed: 1)
        XCTAssertEqual(hit.modes(of: normal).first?.frequencyHz, loaded.frequenciesHz.first)
        XCTAssertNotEqual(hit.modes(of: normal).first?.participation, hit.modes(of: tangent).first?.participation)
    }

    func testWeldedFaceStrikesParentGeometryInContactCoordinates() throws {
        let game = Game(terrain: false)
        game.physics.gravity = 0
        var panel = Entity(id: "Member", position: .zero, scale: V3(1.2,0.016,0.6))
        panel.vibration = Vibration()
        panel.physicalMaterial = "metal"
        try game.upsert(panel)
        var fixture = Entity(id: "Pad", position: .zero, parent: panel.id, hidden: true, solid: true)
        fixture.physicalMaterial = "rubber"
        try game.upsert(fixture)
        try game.upsert(Entity(id: "Ball", position: D3(0.4,0.11,0.21), scale: V3(repeating: 0.2),
                               velocity: D3(0,-2,0), body: Body(mass: 1, shape: .sphere), surface: .metal))
        game.step()
        let event = try XCTUnwrap(game.contactSoundEvents.first)
        let member = event.a == fixture.id ? event.excitation.a : event.excitation.b
        XCTAssertEqual(member.material, .preset(.rubber))
        XCTAssertEqual(member.resonantMaterial, .preset(.metal))
        XCTAssertEqual(member.shellID, panel.id)
        let probe = try XCTUnwrap(game.vibrationReport("Pad", at: event.point, direction: V3(0,-1,0)))
        XCTAssertEqual(member.meshStrike?.frequenciesHz, probe.frequenciesHz)
        XCTAssertGreaterThan(event.excitation.modes(of: member).count, 0)
        let input = try JSONEncoder().encode(event.excitation)
        XCTAssertEqual(try JSONDecoder().decode(ContactExcitation.self, from: input), event.excitation)
    }
}
