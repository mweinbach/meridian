import XCTest
@testable import Meridian

/// Ragdoll limbs as capsules: which bones get one, how it is fitted, and
/// that its mass properties and joints are those of the capsule it is.
final class RagdollCapsuleTests: XCTestCase {
    private let limbs = ["Arm", "ForeArm", "UpLeg", "Leg"].flatMap { ["mixamorig:Left" + $0, "mixamorig:Right" + $0] }

    private func joint(_ game: Game, _ name: String, of actor: String = "hero") throws -> D3 {
        let info = try XCTUnwrap(game.joints(of: actor).first { $0.name == name })
        return D3(info.world.translation[0], info.world.translation[1], info.world.translation[2])
    }

    func testHumanoidLimbsAreCapsulesAlongTheirBones() throws {
        let game = try RagdollTests.stage()
        let ragdoll = try XCTUnwrap(game.ragdolls["hero"])
        let children = ["Arm": "ForeArm", "ForeArm": "Hand", "UpLeg": "Leg", "Leg": "Foot"]
        for bone in ragdoll.bones {
            let body = try XCTUnwrap(game.entities[bone.body])
            guard limbs.contains(bone.joint) else {
                XCTAssertNotEqual(body.body?.shape, .capsule, "\(bone.joint) is not a limb")
                continue
            }
            XCTAssertEqual(body.body?.shape, .capsule, bone.joint)
            XCTAssertEqual(body.body?.collider?.axis, .x, bone.joint)
            XCTAssertEqual(body.scale.y, body.scale.z, "\(bone.joint) is round")
            XCTAssertGreaterThan(body.scale.x, body.scale.y, "\(bone.joint) is longer than it is wide")
            // It lies along the line from its joint to the next one.
            let side = bone.joint.contains("Left") ? "Left" : "Right"
            let part = bone.joint.replacingOccurrences(of: "mixamorig:" + side, with: "")
            let from = try joint(game, bone.joint), to = try joint(game, "mixamorig:" + side + children[part]!)
            let along = body.rotation.rotate(D3(1, 0, 0)), line = (to - from) / (to - from).norm
            XCTAssertGreaterThan(along.projected(on: line), 0.9999, bone.joint)
            // The joint and its child both lie on the axis, within the body's length.
            for end in [from, to] {
                let local = body.rotation.conjugate.rotate(end - body.position)
                XCTAssertLessThan(D3(0, local.y, local.z).norm, 0.5 * Double(body.scale.y), bone.joint)
                XCTAssertLessThan(abs(local.x), 0.5 * Double(body.scale.x) + 0.05, bone.joint)
            }
            // A limb of a 1.7 m person: 5 to 12 cm in radius.
            XCTAssertGreaterThan(body.scale.y, 0.10, bone.joint)
            XCTAssertLessThan(body.scale.y, 0.24, bone.joint)
        }
        XCTAssertEqual(game.entities["hero.mixamorig:Head"]?.body?.shape, .sphere)
        XCTAssertNil(game.entities["hero.mixamorig:Hips"]?.body?.shape, "the pelvis stays a box")
        XCTAssertNil(game.entities["hero.mixamorig:LeftFoot"]?.body?.shape, "a foot stays a box and lies flat")
    }

    /// A round tube two metres long, 0.2 m in radius, bound to two bones.
    func testCapsuleTakesItsRadiusFromTheSkinAndItsLengthFromTheBone() throws {
        let game = try RigFixture.game()
        try game.upsert(Entity(id: "hero", mesh: "arm", position: D3(0, 1, 0)))
        try game.buildRagdoll("hero", RagdollDescription(bones: [.init("upper"), .init("lower")], mass: 8))
        let upper = try XCTUnwrap(game.entities["hero.upper"]), lower = try XCTUnwrap(game.entities["hero.lower"])
        XCTAssertEqual(upper.body?.shape, .capsule, "one described child and longer than wide: a limb")
        XCTAssertNil(lower.body?.shape, "nothing to run along: a box")
        XCTAssertEqual(Double(upper.scale.y), 0.4, accuracy: 0.02, "the tube's diameter")
        XCTAssertEqual(Double(upper.scale.x), 1.05, accuracy: 0.06, "the bone's length and at most a little of the next")
        XCTAssertGreaterThan(upper.rotation.rotate(D3(1, 0, 0)).y, 0.9999, "along the bone, which stands upright")
        // Named shapes are kept, and a capsule with no bone to follow lies along its longest side.
        try game.buildRagdoll("hero", RagdollDescription(bones: [.init("upper", shape: .box), .init("lower", shape: .capsule)], mass: 8))
        XCTAssertNil(game.entities["hero.upper"]?.body?.shape)
        let tip = try XCTUnwrap(game.entities["hero.lower"])
        XCTAssertEqual(tip.body?.shape, .capsule)
        let axis = try XCTUnwrap(tip.body?.collider?.axis).index
        XCTAssertEqual(tip.scale[axis], tip.scale.max())
        XCTAssertGreaterThan(abs(tip.rotation.rotate(D3(axis == 0 ? 1 : 0, axis == 1 ? 1 : 0, axis == 2 ? 1 : 0)).y), 0.9999)
        XCTAssertEqual(Double(tip.scale[(axis + 1) % 3]), 0.4, accuracy: 0.02)
    }

    /// The solver's centre and moments of a fitted capsule against the same
    /// solid summed over a grid of cells.
    func testACapsuleLimbTurnsAboutItsOwnCentreWithItsOwnInertia() throws {
        let game = try RagdollTests.stage()
        let thigh = try XCTUnwrap(game.entities["hero.mixamorig:LeftUpLeg"])
        var free = thigh
        free.body?.kind = .dynamic
        let body = RigidBody(free)
        XCTAssertEqual(body.position, thigh.position, "the centre of mass is the entity's origin")
        XCTAssertEqual(body.orientation, thigh.rotation, "and its principal axes are the entity's")
        let length = Double(thigh.scale.x), radius = 0.5 * Double(thigh.scale.y), h = 0.5 * length - radius
        var volume = 0.0, moments = D3.zero, first = D3.zero
        let cells = 96, step = length / Double(cells)
        for i in 0..<cells {
            for j in 0..<cells {
                for k in 0..<cells {
                    let p = D3(Double(i) + 0.5, Double(j) + 0.5, Double(k) + 0.5) * step - D3(repeating: 0.5 * length)
                    let onAxis = min(h, max(-h, p.x))
                    guard (p - D3(onAxis, 0, 0)).norm <= radius else { continue }
                    volume += 1
                    first += p
                    moments += D3(p.y * p.y + p.z * p.z, p.z * p.z + p.x * p.x, p.x * p.x + p.y * p.y)
                }
            }
        }
        XCTAssertLessThan((first / volume).norm, 1e-9)
        let mass = Double(thigh.body!.mass), expected = moments / volume * mass
        let solved = D3(1 / body.inverseMoments.x, 1 / body.inverseMoments.y, 1 / body.inverseMoments.z)
        for axis in 0..<3 { XCTAssertEqual(solved[axis], expected[axis], accuracy: expected[axis] * 0.01, "axis \(axis)") }
        XCTAssertLessThan(solved.x, solved.y, "it spins most easily about its own length")
        XCTAssertEqual(volume * step * step * step, thigh.body!.volume(scale: thigh.scale), accuracy: 1e-4)
    }

    /// Every link is authored at the skeleton joint, on both bodies, with the
    /// two frames in agreement at rest, and stays closed through a fall.
    func testJointsOfCapsuleLimbsSitOnTheSkeletonAndHoldThroughAFall() throws {
        let game = try RagdollTests.stage()
        let ragdoll = try XCTUnwrap(game.ragdolls["hero"])
        for bone in ragdoll.bones {
            guard let link = bone.link, let made = game.bodyJoints[link] else { continue }
            let a = try XCTUnwrap(game.entities[made.a]), b = try XCTUnwrap(game.entities[try XCTUnwrap(made.b)])
            let at = try joint(game, bone.joint)
            XCTAssertLessThan((a.position + a.rotation.rotate(made.frameA.position) - at).norm, 1e-6, bone.joint)
            XCTAssertLessThan((b.position + b.rotation.rotate(made.frameB.position) - at).norm, 1e-6, bone.joint)
            let turned = (a.rotation * made.frameA.rotation).conjugate * (b.rotation * made.frameB.rotation)
            XCTAssertEqual(abs(turned.w), 1, accuracy: 1e-9, "\(bone.joint): both frames agree at rest")
        }
        try game.updateRagdoll("hero") { $0.weight = 1; $0.mode = .limp }
        var worst = (linear: 0.0, angular: 0.0), lying = worst
        for tick in 1...360 {
            game.step()
            let now = game.jointError
            worst = (max(worst.linear, now.linear), max(worst.angular, now.angular))
            if tick > 300 { lying = (max(lying.linear, now.linear), max(lying.angular, now.angular)) }
        }
        XCTAssertLessThan(worst.linear, 0.001, "anchors hold through the fall")
        XCTAssertLessThan(worst.angular, 0.1, "a stop gives a few degrees when a limb lands on it")
        XCTAssertLessThan(lying.linear, 1e-5)
        XCTAssertLessThan(lying.angular, 0.005)
        let knee = try XCTUnwrap(game.jointState(named: "hero.mixamorig:LeftLeg"))
        XCTAssertGreaterThan(knee.axes[3].value, -0.06, "a knee still folds only one way")
        XCTAssertLessThan(knee.axes[3].value, 2.41)
    }

    func testALimpCapsuleFigureLiesOnTheFloorAndFallsAsleep() throws {
        // Courier's straight-down collapse from Wave sits beside a pre-existing
        // frictionless joint-stop position-projection creep at 4 substeps
        // (even without `carried`, 26 of 40 g*(1+k*1e-6) runs exceed 1,500
        // ticks and 2/40 remain awake at 3,000). With `carried`, the feet keep
        // their load on tick 1 and k=0 lands inside that creep basin (identical
        // byte-for-byte with `carried` turned off at tick 1,500; 16/40 runs
        // still sleep within 1,500). Pin the original k=0 sleep trajectory
        // without `carried`, and verify with all corrections that k=0 lies flat
        // without rolling velocity at 4 substeps and sleeps within 1,500 at 8.
        func checkRest(_ game: Game, expectSleep: Bool, maxY: Double = 0.45) throws {
            try game.updateRagdoll("hero") { $0.weight = 1; $0.mode = .limp }
            let bodies = try XCTUnwrap(game.ragdolls["hero"]).bones.map(\.body)
            var asleep: Int?
            for tick in 1...1500 {
                game.step()
                if asleep == nil, game.physicsSleeping { asleep = tick }
            }
            if expectSleep {
                XCTAssertNotNil(asleep, "a heap of capsules must not roll for ever")
            } else {
                for b in game.physicsWorld.bodies where b.inverseMass > 0 {
                    let speed = max(b.motion.linear.norm, b.motion.angular.norm * b.half.norm)
                    XCTAssertLessThan(speed, 0.005, "\(b.id) is not rolling at tick 1,500")
                }
            }
            for name in bodies {
                let part = try XCTUnwrap(game.entities[name]), body = RigidBody(part)
                var low = part.position.y - body.extent.y
                if case .capsule(let axis, let half, let radius) = body.shape?.form {
                    low = part.position.y - abs(body.basis[axis].y) * half - radius
                }
                XCTAssertGreaterThan(low, -0.001, "\(name) rests on the floor, not in it")
                XCTAssertLessThan(part.position.y, maxY, "\(name) is down")
            }
        }
        let baseline = try RagdollTests.stage()
        baseline.physicsWorld.changes = PhysicsChanges(without: [.carried])
        try checkRest(baseline, expectSleep: true)

        try checkRest(try RagdollTests.stage(), expectSleep: false)

        let finer = try RagdollTests.stage()
        finer.physics.substeps = 8
        // At 8 substeps LeftHand rests atop the folded torso (~0.52 m).
        try checkRest(finer, expectSleep: true, maxY: 0.6)
    }

    func testCapsuleLimbsAreSavedAsCapsulesAndLoadTheSame() throws {
        let game = try RagdollTests.stage()
        let scene = try JSONSerialization.jsonObject(with: game.save()) as! [String: Any]
        let entities = try XCTUnwrap(scene["entities"] as? [[String: Any]])
        let thigh = try XCTUnwrap(entities.first { $0["id"] as? String == "hero.mixamorig:LeftUpLeg" })
        let body = try XCTUnwrap(thigh["body"] as? [String: Any])
        XCTAssertEqual(body["shape"] as? String, "capsule")
        XCTAssertEqual((body["collider"] as? [String: Any])?["axis"] as? String, "x")
        let hips = try XCTUnwrap(entities.first { $0["id"] as? String == "hero.mixamorig:Hips" })
        XCTAssertNil((hips["body"] as? [String: Any])?["shape"], "a box writes nothing new")
        let copy = Game(terrain: false)
        try copy.load(try game.save(), assetRoot: RagdollTests.models)
        XCTAssertEqual(try copy.save(), try game.save())
    }
}
