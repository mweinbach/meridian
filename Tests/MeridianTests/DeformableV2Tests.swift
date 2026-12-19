import Foundation
import XCTest
@testable import Meridian

final class DeformableV2Tests: XCTestCase {
    private func addPad(_ game: Game, _ id: String, at position: D3, settings: Deformable) throws {
        if game.shapes["v2pad"] == nil {
            try game.modelShape(ShapeRecipe(kind: "roundedBox", radius: 0.7, height: 0.8, thickness: 0.15, segments: 8),
                                as: "v2pad")
        }
        var entity = Entity(id: id, mesh: "v2pad", position: position)
        entity.deformable = settings
        try game.upsert(entity)
    }

    func testBackwardCompatibilityOmitsAllNewFieldsWhenNil() throws {
        let game = try deformableStage()
        try addCloth(game, "sheet", cells: 6, at: D3(0, 1.5, 0))
        var rope = Entity(id: "rope", position: D3(3, 2, 0))
        rope.deformable = Deformable(kind: .rope, pins: [DeformablePin(vertices: [0])],
                                     rope: DeformableRope(points: [.zero, D3(1, 0, 0)], segments: 6))
        try game.upsert(rope)
        var soft = Entity(id: "soft", position: D3(-3, 1.5, 0))
        soft.deformable = Deformable(kind: .soft)
        try game.upsert(soft)
        game.step(ticks: 30)
        let saved = String(decoding: try game.save(), as: UTF8.self)
        for key in ["shapeCompliance", "wobbleDamping", "rollResistance", "slideGrip", "collideOthers",
                    "plasticYield", "plasticRate", "plasticLimit", "tearStrain",
                    "stretchRest", "bendRest", "restShape", "tornLinks", "splits"] {
            XCTAssertFalse(saved.contains("\"\(key)\""), "unexpected saved key \(key)")
        }
        for id in ["sheet", "rope", "soft"] {
            let report = try XCTUnwrap(game.deformableReport(id))
            XCTAssertEqual(report.tornCount, 0)
            XCTAssertEqual(report.maxPlasticStrain, 0)
            XCTAssertEqual(report.meanPlasticStrain, 0)
        }
    }

    func testMassIndependentShapeComplianceAcrossMassAndSubsteps() throws {
        func measureDent(density: Double, substeps: Int, shapeCompliance: Double?, stiffness: Double?) throws -> Double {
            let game = try deformableStage()
            let settings = Deformable(
                kind: .soft, density: density, stretchCompliance: 2e-3, bendCompliance: 2e-3,
                volumeCompliance: 5e-3, stiffness: stiffness, gravity: 0, substeps: substeps,
                shapeCompliance: shapeCompliance, wobbleDamping: 12
            )
            try addPad(game, "pad", at: D3(0, 0.41, 0), settings: settings)
            let before = try XCTUnwrap(game.deformableReport("pad")).high.y
            try game.upsert(Entity(id: "slab", position: D3(0, before + 0.12, 0), scale: V3(1.8, 0.2, 1.8),
                                   body: Body(mass: 40)))
            game.step(ticks: 360)
            let after = try XCTUnwrap(game.deformableReport("pad")).high.y
            return before - after
        }
        let lightLegacy = try measureDent(density: 40, substeps: 8, shapeCompliance: nil, stiffness: 0.1)
        let heavyLegacy = try measureDent(density: 400, substeps: 8, shapeCompliance: nil, stiffness: 0.1)
        let lightXPBD = try measureDent(density: 40, substeps: 8, shapeCompliance: 1e-3, stiffness: nil)
        let heavyXPBD = try measureDent(density: 400, substeps: 8, shapeCompliance: 1e-3, stiffness: nil)
        let fineXPBD = try measureDent(density: 40, substeps: 16, shapeCompliance: 1e-3, stiffness: nil)
        print(String(format: "MASS_INDEP legacy60=%.4f legacy590=%.4f xpbd60=%.4f xpbd590=%.4f xpbd60_s16=%.4f",
                     lightLegacy, heavyLegacy, lightXPBD, heavyXPBD, fineXPBD))
        XCTAssertGreaterThan(heavyXPBD, heavyLegacy * 2.0, "compliant 590 kg cushion dents much more than legacy ratio stiffness")
        XCTAssertGreaterThan(lightXPBD, 0.05)
        XCTAssertGreaterThan(heavyXPBD, 0.05)
        let massRatio = heavyXPBD / lightXPBD
        XCTAssertGreaterThan(massRatio, 0.7, "590 kg cushion should match 60 kg cushion within 30% (got \(massRatio))")
        XCTAssertLessThan(massRatio, 1.35, "590 kg cushion should match 60 kg cushion within 35% (got \(massRatio))")
        let substepRatio = fineXPBD / lightXPBD
        XCTAssertGreaterThan(substepRatio, 0.85, "substep count independence (got \(substepRatio))")
        XCTAssertLessThan(substepRatio, 1.15, "substep count independence (got \(substepRatio))")
    }

    func testConfigurableWobbleDampingAndRollResistance() throws {
        func energyAfterDrop(wobble: Double) throws -> Double {
            let game = try deformableStage()
            var ball = Entity(id: "ball", mesh: "sphere", position: D3(0, 2.0, 0), scale: V3(0.8, 0.8, 0.8))
            ball.deformable = Deformable(kind: .soft, stiffness: 0.2, damping: 0, wobbleDamping: wobble)
            try game.upsert(ball)
            var sum = 0.0
            for tick in 0..<140 {
                game.step()
                if tick >= 50 { sum += try XCTUnwrap(game.deformableReport("ball")).kineticEnergy }
            }
            return sum / 90.0
        }
        let bouncy = try energyAfterDrop(wobble: 0.1)
        let damped = try energyAfterDrop(wobble: 40.0)
        print(String(format: "WOBBLE low=%.3f high=%.3f", bouncy, damped))
        XCTAssertGreaterThan(bouncy, damped * 2.0, "lower wobbleDamping keeps ringing longer")

        func rollDistance(roll: Double, grip: Double) throws -> Double {
            let game = try deformableStage(floor: false)
            // Long gentle ramp tilted down toward +X (10 degrees).
            try game.upsert(Entity(id: "ramp", position: D3(0, 0, 0), scale: V3(30, 0.4, 6),
                                   solid: true, roll: -0.175))
            var ball = Entity(id: "ball", mesh: "sphere", position: D3(-8, 2.2, 0), scale: V3(0.6, 0.6, 0.6))
            ball.deformable = Deformable(kind: .soft, stiffness: 0.6, damping: 0, friction: 0.8,
                                         rollResistance: roll, slideGrip: grip)
            try game.upsert(ball)
            game.step(ticks: 180)
            return try XCTUnwrap(game.deformableReport("ball")).center.x + 8.0
        }
        let freeRoll = try rollDistance(roll: 0.0, grip: 0.0)
        let stickyRoll = try rollDistance(roll: 1.5, grip: 1.5)
        print(String(format: "ROLL free=%.3f sticky=%.3f", freeRoll, stickyRoll))
        XCTAssertGreaterThan(freeRoll, stickyRoll + 1.0, "lower rollResistance rolls much farther")
    }

    func testClothDrapesOverSoftBodyAndIsDeterministic() throws {
        func run(collideOthers: Bool) throws -> (Game, Double) {
            let game = try deformableStage()
            // Built-in `sphere` mesh has radius 1 m, so scale 0.6 gives a 1.2 m ball resting on y = 0.
            var pillow = Entity(id: "pillow", mesh: "sphere", position: D3(0, 0.62, 0), scale: V3(0.6, 0.6, 0.6))
            pillow.deformable = Deformable(kind: .soft, density: 400, stiffness: 0.5, collideOthers: collideOthers)
            try game.upsert(pillow)
            try addCloth(game, "sheet", cells: 16, at: D3(0, 1.55, 0), size: 2.0,
                         Deformable(kind: .cloth, density: 0.3, collideOthers: collideOthers))
            var minClearance = Double.infinity
            for _ in 0..<220 {
                game.step()
                let pillowPts = try XCTUnwrap(game.deformableParticles("pillow"))
                let pillowCenter = try XCTUnwrap(game.deformableReport("pillow")).center
                let pillowRadius = pillowPts.map { ($0 - pillowCenter).norm }.reduce(0, +) / Double(pillowPts.count)
                let sheetPts = try XCTUnwrap(game.deformableParticles("sheet"))
                for p in sheetPts {
                    minClearance = min(minClearance, (p - pillowCenter).norm - pillowRadius)
                }
            }
            return (game, minClearance)
        }
        let (offGame, _) = try run(collideOthers: false)
        let offSheet = try XCTUnwrap(offGame.deformableReport("sheet"))
        XCTAssertLessThan(offSheet.high.y, 0.15, "without collideOthers, cloth falls straight through")

        let (onGame, clearance) = try run(collideOthers: true)
        let onSheet = try XCTUnwrap(onGame.deformableReport("sheet"))
        let onPillow = try XCTUnwrap(onGame.deformableReport("pillow"))
        print(String(format: "CLOTH_ON_SOFT highY=%.4f pillowTop=%.4f minClearance=%.4f",
                     onSheet.high.y, onPillow.high.y, clearance))
        XCTAssertLessThan(onPillow.high.y, 1.35, "pillow stays calmly on the floor")
        XCTAssertLessThan(onSheet.high.y, 1.4, "cloth stays draped on the pillow, not launched")
        XCTAssertGreaterThan(onSheet.high.y, onPillow.high.y - 0.02, "cloth rests on top of soft sphere")
        XCTAssertGreaterThan(clearance, -0.05, "no cloth particle passes deep into the soft sphere")
        XCTAssertTrue(try XCTUnwrap(onGame.deformableParticles("sheet")).allSatisfy(\.inWorld))

        let (again, _) = try run(collideOthers: true)
        XCTAssertEqual(try onGame.save(), try again.save(), "inter-deformable collision is deterministic")
    }

    func testStackedSoftBodiesTwoClothsAndWakingSleepingNeighbor() throws {
        // Two stacked soft-body cubes.
        let game = try deformableStage()
        var bottom = Entity(id: "bottom", position: D3(0, 0.55, 0), scale: V3(1, 1, 1))
        bottom.deformable = Deformable(kind: .soft, density: 200, stiffness: 0.6, collideOthers: true)
        try game.upsert(bottom)
        // Wait for bottom cube to sleep.
        game.step(ticks: 240)
        XCTAssertTrue(try XCTUnwrap(game.deformableReport("bottom")).atRest, "bottom cube should be asleep")

        var top = Entity(id: "top", position: D3(0, 1.85, 0), scale: V3(0.9, 0.9, 0.9))
        top.deformable = Deformable(kind: .soft, density: 150, stiffness: 0.6, collideOthers: true)
        try game.upsert(top)
        var woke = false
        for _ in 0..<180 {
            game.step()
            if try !XCTUnwrap(game.deformableReport("bottom")).atRest { woke = true }
        }
        XCTAssertTrue(woke, "dropping top cube wakes sleeping bottom cube")
        let botReport = try XCTUnwrap(game.deformableReport("bottom"))
        let topReport = try XCTUnwrap(game.deformableReport("top"))
        print(String(format: "STACK_SOFT botCenter=%.3f botTop=%.3f topBot=%.3f topCenter=%.3f",
                     botReport.center.y, botReport.high.y, topReport.low.y, topReport.center.y))
        XCTAssertGreaterThan(topReport.center.y, botReport.center.y + 0.65, "upper cube stays stacked on lower cube")
        XCTAssertGreaterThan(topReport.low.y, botReport.high.y - 0.1)

        // Two stacked cloth sheets.
        let sheets = try deformableStage()
        try addCloth(sheets, "lower", cells: 8, at: D3(0, 0.25, 0), size: 1.5,
                     Deformable(kind: .cloth, thickness: 0.015, collideOthers: true))
        try addCloth(sheets, "upper", cells: 8, at: D3(0, 0.55, 0), size: 1.2,
                     Deformable(kind: .cloth, thickness: 0.015, collideOthers: true))
        sheets.step(ticks: 180)
        let lowR = try XCTUnwrap(sheets.deformableReport("lower"))
        let upR = try XCTUnwrap(sheets.deformableReport("upper"))
        XCTAssertGreaterThan(upR.center.y, lowR.center.y + 0.015, "upper sheet rests above lower sheet")
    }

    func testPlasticityLeavesPermanentDentAndSurvivesSaveLoad() throws {
        let game = try deformableStage()
        let elasticSettings = Deformable(kind: .soft, density: 200, stretchCompliance: 1e-3,
                                         volumeCompliance: 2e-3, stiffness: 0.45)
        let plasticSettings = Deformable(kind: .soft, density: 200, stretchCompliance: 1e-3,
                                         volumeCompliance: 2e-3, stiffness: 0.45,
                                         plasticYield: 0.04, plasticRate: 0.35, plasticLimit: 0.45)
        try addPad(game, "elastic", at: D3(-2, 0.41, 0), settings: elasticSettings)
        try addPad(game, "plastic", at: D3(2, 0.41, 0), settings: plasticSettings)
        game.step(ticks: 30)
        let restHeight = try XCTUnwrap(game.deformableReport("plastic")).high.y

        // Heavy kinematic presses descend onto both cubes, then lift away.
        try game.upsert(Entity(id: "pressE", position: D3(-2, 1.3, 0), scale: V3(1.6, 0.3, 1.6),
                               body: Body(kind: .kinematic)))
        try game.upsert(Entity(id: "pressP", position: D3(2, 1.3, 0), scale: V3(1.6, 0.3, 1.6),
                               body: Body(kind: .kinematic)))
        for step in 1...40 {
            let y = 1.3 - 0.65 * (Double(step) / 40.0)
            var e = try XCTUnwrap(game.entities["pressE"]); e.position.y = y; try game.upsert(e)
            var p = try XCTUnwrap(game.entities["pressP"]); p.position.y = y; try game.upsert(p)
            game.step()
        }
        game.step(ticks: 15)
        // Lift both presses clear.
        var e = try XCTUnwrap(game.entities["pressE"]); e.position.y = 3.0; try game.upsert(e)
        var p = try XCTUnwrap(game.entities["pressP"]); p.position.y = 3.0; try game.upsert(p)
        game.step(ticks: 180)

        let elReport = try XCTUnwrap(game.deformableReport("elastic"))
        let plReport = try XCTUnwrap(game.deformableReport("plastic"))
        print(String(format: "PLASTIC rest=%.3f elastic=%.3f plastic=%.3f maxPS=%.3f",
                     restHeight, elReport.high.y, plReport.high.y, plReport.maxPlasticStrain))
        XCTAssertEqual(elReport.maxPlasticStrain, 0)
        XCTAssertGreaterThan(elReport.high.y, restHeight - 0.08, "elastic cushion rebounds")
        XCTAssertLessThan(plReport.high.y, elReport.high.y - 0.12, "plastic clay stays permanently dented")
        XCTAssertGreaterThan(plReport.maxPlasticStrain, 0.05)
        XCTAssertLessThanOrEqual(plReport.maxPlasticStrain, 0.65)

        // Save/load preserves dent and continues bit-identically.
        let saved = try game.save()
        let text = String(decoding: saved, as: UTF8.self)
        XCTAssertTrue(text.contains("\"restShape\""))
        XCTAssertTrue(text.contains("\"stretchRest\""))
        let loaded = Game(terrain: false)
        loaded.usesRecordedAudio = false
        try loaded.load(saved)
        XCTAssertEqual(try loaded.save(), saved)
        game.step(ticks: 20)
        loaded.step(ticks: 20)
        XCTAssertEqual(try loaded.save(), try game.save())

        // Reset restores original intact height and zero plastic strain.
        game.resetDeformable("plastic")
        let reset = try XCTUnwrap(game.deformableReport("plastic"))
        XCTAssertEqual(reset.maxPlasticStrain, 0)
        XCTAssertGreaterThan(reset.high.y, plReport.high.y + 0.12)
    }

    func testRopeTearsCleanlyAndSurvivesSaveLoad() throws {
        let game = try deformableStage()
        try game.upsert(Entity(id: "weight", position: D3(0, 2.5, 0), scale: V3(0.4, 0.4, 0.4), body: Body(mass: 30)))
        var rope = Entity(id: "line", position: D3(0, 4.5, 0))
        rope.deformable = Deformable(
            kind: .rope, stretchCompliance: 2e-3,
            pins: [DeformablePin(vertices: [0]), DeformablePin(vertices: [20], to: "weight", attach: true)],
            rope: DeformableRope(points: [.zero, D3(0, -2.0, 0)], segments: 20),
            tearStrain: 0.25
        )
        try game.upsert(rope)
        game.step(ticks: 90)
        let report = try XCTUnwrap(game.deformableReport("line"))
        let points = try XCTUnwrap(game.deformableParticles("line"))
        let weight = try XCTUnwrap(game.entities["weight"])
        print("ROPE_TEAR torn=\(report.tornCount) weightY=\(weight.position.y) lowY=\(report.low.y) highY=\(report.high.y)")
        XCTAssertGreaterThanOrEqual(report.tornCount, 1)
        XCTAssertTrue(points.allSatisfy(\.inWorld))
        XCTAssertEqual(points[0].y, 4.5, accuracy: 0.01, "upper end stays pinned")
        XCTAssertLessThan(weight.position.y, 1.5, "weight fell after the rope snapped")

        // Rendered mesh splits cleanly into separate spans with no long bridging triangle.
        let entity = try XCTUnwrap(game.presentedEntity("line"))
        if let draw = game.draws(for: entity).first {
            let verts = draw.mesh.vertices, idx = draw.mesh.indices
            var maxEdge: Double = 0
            for k in stride(from: 0, to: idx.count, by: 3) {
                let a = D3(verts[Int(idx[k])].position), b = D3(verts[Int(idx[k + 1])].position), c = D3(verts[Int(idx[k + 2])].position)
                maxEdge = max(maxEdge, (b - a).norm, (c - b).norm, (a - c).norm)
            }
            XCTAssertLessThan(maxEdge, 0.4, "no stretched tube bridge across the torn gap (maxEdge=\(maxEdge))")
        }

        // Save/load preserves tornLinks bit-identically.
        let saved = try game.save()
        let loaded = Game(terrain: false)
        loaded.usesRecordedAudio = false
        try loaded.load(saved)
        XCTAssertEqual(try loaded.save(), saved)
        game.step(ticks: 15)
        loaded.step(ticks: 15)
        XCTAssertEqual(try loaded.save(), try game.save())

        // Reset restores intact rope.
        game.resetDeformable("line")
        XCTAssertEqual(try XCTUnwrap(game.deformableReport("line")).tornCount, 0)
    }

    func testClothTearsCleanlyRespectsCapAndSurvivesSaveLoad() throws {
        let game = try deformableStage()
        let cells = 16
        game.register(mesh: gridMesh(cells: cells), as: "curtain")
        var cloth = Entity(id: "curtain", mesh: "curtain", position: D3(0, 2.0, 0), scale: V3(2.4, 1, 2.4), pitch: .pi / 2)
        // Pin all four sides so the projectile pulls tension across the center rather than slipping past a loose edge.
        let rowWidth = cells + 1
        var border = Set<Int>()
        for i in 0...cells {
            border.insert(i)
            border.insert(cells * rowWidth + i)
            border.insert(i * rowWidth)
            border.insert(i * rowWidth + cells)
        }
        cloth.deformable = Deformable(kind: .cloth, density: 0.3, stretchCompliance: 1e-4, substeps: 8,
                                      pins: [DeformablePin(vertices: border.sorted())],
                                      tearStrain: 0.18)
        try game.upsert(cloth)
        let initial = try XCTUnwrap(game.deformableReport("curtain"))
        var ball = Entity(id: "shot", mesh: "sphere", position: D3(0, 2.0, 1.5), scale: V3(0.85, 0.85, 0.85),
                          body: Body(mass: 15, gravity: 0, shape: .sphere))
        ball.velocity = D3(0, 0, -14)
        try game.upsert(ball)
        var peakStrain = 0.0
        for _ in 1...40 {
            game.step()
            let r = try XCTUnwrap(game.deformableReport("curtain"))
            peakStrain = max(peakStrain, r.maxStrain)
        }
        let after = try XCTUnwrap(game.deformableReport("curtain"))
        let pts = try XCTUnwrap(game.deformableParticles("curtain"))
        print("CLOTH_TEAR base=\(initial.particles) now=\(after.particles) torn=\(after.tornCount) peakStrain=\(String(format: "%.3f", peakStrain)) mass=\(after.mass)")
        XCTAssertGreaterThanOrEqual(after.tornCount, 1)
        XCTAssertEqual(after.particles, initial.particles + after.tornCount)
        XCTAssertLessThanOrEqual(after.particles, Deformable.maximumParticles)
        XCTAssertEqual(after.mass, initial.mass, accuracy: 1e-5, "mass conserved across vertex splits")
        XCTAssertTrue(pts.allSatisfy(\.inWorld))

        // Rendered mesh has valid normals and no wildly stretched bridging triangle.
        let entity = try XCTUnwrap(game.presentedEntity("curtain"))
        let draw = try XCTUnwrap(game.draws(for: entity).first)
        XCTAssertEqual(draw.mesh.indexCount, cells * cells * 2 * 3)
        XCTAssertGreaterThan(draw.mesh.vertexCount, initial.particles)
        let verts = draw.mesh.vertices, idx = draw.mesh.indices
        var maxEdge: Double = 0
        for k in stride(from: 0, to: idx.count, by: 3) {
            let a = D3(verts[Int(idx[k])].position), b = D3(verts[Int(idx[k + 1])].position), c = D3(verts[Int(idx[k + 2])].position)
            maxEdge = max(maxEdge, (b - a).norm, (c - b).norm, (a - c).norm)
        }
        print("CLOTH_TEAR maxRenderedEdge=\(maxEdge)")
        XCTAssertLessThan(maxEdge, 0.65, "no degenerate bridging triangle across the tear")

        // Save/load continues bit-identically.
        let saved = try game.save()
        let loaded = Game(terrain: false)
        loaded.usesRecordedAudio = false
        loaded.register(mesh: gridMesh(cells: cells), as: "curtain")
        try loaded.load(saved)
        XCTAssertEqual(try loaded.save(), saved)
        game.step(ticks: 15)
        loaded.step(ticks: 15)
        XCTAssertEqual(try loaded.save(), try game.save())

        // Corrupt splits are rejected on load.
        var json = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
        var states = json["deformableStates"] as! [String: Any]
        var cState = states["curtain"] as! [String: Any]
        cState["splits"] = [["vertex": 99999, "triangles": [0]]]
        states["curtain"] = cState
        json["deformableStates"] = states
        let bad = Game(terrain: false)
        bad.register(mesh: gridMesh(cells: cells), as: "curtain")
        XCTAssertThrowsError(try bad.load(try JSONSerialization.data(withJSONObject: json)))

        // Reset restores intact cloth.
        game.resetDeformable("curtain")
        let reset = try XCTUnwrap(game.deformableReport("curtain"))
        XCTAssertEqual(reset.particles, initial.particles)
        XCTAssertEqual(reset.tornCount, 0)
    }

    func testValidationRefusesOutOfRangeAndWrongKind() throws {
        let ropePath = DeformableRope(points: [.zero, D3(1, 0, 0)], segments: 4)
        XCTAssertTrue(Deformable(kind: .soft, shapeCompliance: 0).isValid)
        XCTAssertTrue(Deformable(kind: .soft, shapeCompliance: 1e6).isValid)
        XCTAssertFalse(Deformable(kind: .soft, shapeCompliance: -0.01).isValid)
        XCTAssertFalse(Deformable(kind: .soft, shapeCompliance: 1e7).isValid)
        XCTAssertFalse(Deformable(kind: .soft, shapeCompliance: .nan).isValid)
        XCTAssertFalse(Deformable(kind: .cloth, shapeCompliance: 1e-4).isValid)
        XCTAssertFalse(Deformable(kind: .soft, wobbleDamping: -1).isValid)
        XCTAssertFalse(Deformable(kind: .soft, wobbleDamping: 101).isValid)
        XCTAssertFalse(Deformable(kind: .cloth, wobbleDamping: 2).isValid)
        XCTAssertFalse(Deformable(kind: .soft, rollResistance: -0.1).isValid)
        XCTAssertFalse(Deformable(kind: .soft, rollResistance: 2.1).isValid)
        XCTAssertFalse(Deformable(kind: .soft, slideGrip: 2.5).isValid)
        XCTAssertFalse(Deformable(kind: .cloth, plasticYield: -0.1).isValid)
        XCTAssertFalse(Deformable(kind: .cloth, plasticYield: 2.1).isValid)
        XCTAssertFalse(Deformable(kind: .cloth, plasticRate: 1.1).isValid)
        XCTAssertFalse(Deformable(kind: .cloth, plasticLimit: 5.1).isValid)
        XCTAssertFalse(Deformable(kind: .rope, rope: ropePath, plasticYield: 0.1).isValid)
        XCTAssertFalse(Deformable(kind: .cloth, tearStrain: 0.005).isValid)
        XCTAssertFalse(Deformable(kind: .cloth, tearStrain: 10.5).isValid)
        XCTAssertFalse(Deformable(kind: .soft, tearStrain: 0.5).isValid)
        XCTAssertTrue(Deformable(kind: .rope, rope: ropePath, collideOthers: true, tearStrain: 0.2).isValid)
        XCTAssertTrue(Deformable(kind: .cloth, collideOthers: true, plasticYield: 0.05, plasticRate: 0.3,
                                 plasticLimit: 0.6, tearStrain: 0.4).isValid)
    }

    func testReleaseTimingBenchmark() throws {
        // Cloth on soft-body sphere (radius 0.6 m resting on y = 0).
        let pair = try deformableStage()
        var ball = Entity(id: "ball", mesh: "sphere", position: D3(0, 0.62, 0), scale: V3(0.6, 0.6, 0.6))
        ball.deformable = Deformable(kind: .soft, collideOthers: true)
        try pair.upsert(ball)
        try addCloth(pair, "sheet", cells: 20, at: D3(0, 1.55, 0),
                     Deformable(kind: .cloth, collideOthers: true))
        pair.step(ticks: 10)
        let t0 = Date().timeIntervalSinceReferenceDate
        pair.step(ticks: 60)
        let pairMs = (Date().timeIntervalSinceReferenceDate - t0) * 1000.0 / 60.0

        // Tearing cloth curtain.
        let tear = try deformableStage()
        let cells = 16
        tear.register(mesh: gridMesh(cells: cells), as: "curtain")
        var curtain = Entity(id: "curtain", mesh: "curtain", position: D3(0, 2, 0), scale: V3(2, 1, 2), pitch: .pi / 2)
        curtain.deformable = Deformable(kind: .cloth, pins: [DeformablePin(vertices: Array(0...cells))], tearStrain: 0.25)
        try tear.upsert(curtain)
        var shot = Entity(id: "shot", mesh: "sphere", position: D3(0, 2, 1.2), scale: V3(0.85, 0.85, 0.85),
                          body: Body(mass: 15, gravity: 0, shape: .sphere))
        shot.velocity = D3(0, 0, -14)
        try tear.upsert(shot)
        let t1 = Date().timeIntervalSinceReferenceDate
        tear.step(ticks: 60)
        let tearMs = (Date().timeIntervalSinceReferenceDate - t1) * 1000.0 / 60.0
        print(String(format: "TIMING pair_cloth20_soft=%.2f ms/tick tear_cloth16=%.2f ms/tick", pairMs, tearMs))
    }
}
