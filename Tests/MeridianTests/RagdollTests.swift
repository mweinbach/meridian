import XCTest
@testable import Meridian

/// A rigged character as bodies and joints: built from its skin, carried by
/// its animation, handed to the simulation and taken back.
final class RagdollTests: XCTestCase {
    static let models = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Models")

    /// The courier waving on a floor, with a humanoid ragdoll following the clip.
    static func stage(clip: String = "Wave", at position: D3 = .zero, actor: String = "hero", into existing: Game? = nil) throws -> Game {
        let game = existing ?? Game(terrain: false)
        if existing == nil {
            try game.register(SceneAsset(kind: "model", path: "Courier.gltf"), as: "courier", assetRoot: models)
            try game.upsert(Entity(id: "floor", position: D3(0, -0.5, 0), scale: V3(40, 1, 40), solid: true))
        }
        try game.upsert(Entity(id: actor, mesh: "courier", position: position, animation: clip))
        try game.buildRagdoll(actor, try XCTUnwrap(game.model("courier")).humanoidRagdoll())
        return game
    }

    /// World position of a skeleton joint as it is presented.
    private func joint(_ game: Game, _ name: String, of actor: String = "hero") throws -> D3 {
        let info = try XCTUnwrap(game.joints(of: actor).first { $0.name == name })
        return D3(info.world.translation[0], info.world.translation[1], info.world.translation[2])
    }

    private func bodyJoint(_ game: Game, _ bone: Ragdoll.Bone) throws -> D3 {
        let body = try XCTUnwrap(game.entities[bone.body])
        return body.position + body.rotation.rotate(bone.offset.position)
    }

    func testHumanoidPresetFitsOneBodyToEachBoneOfTheSkin() throws {
        let game = try Self.stage()
        let ragdoll = try XCTUnwrap(game.ragdolls["hero"])
        XCTAssertEqual(ragdoll.bones.count, 16)
        XCTAssertEqual(ragdoll.bones[0].joint, "mixamorig:Hips")
        XCTAssertNil(ragdoll.bones[0].link)
        var mass = 0.0
        for bone in ragdoll.bones {
            let body = try XCTUnwrap(game.entities[bone.body])
            XCTAssertEqual(body.hidden, true)
            XCTAssertEqual(body.body?.kind, .kinematic, "weight 0 carries every body on the clip")
            mass += Double(body.body!.mass)
            // Every body is a plausible part of a 1.7 m person.
            XCTAssertGreaterThan(body.scale.min(), 0.1, bone.joint)
            XCTAssertLessThan(body.scale.max(), 0.45, bone.joint)
        }
        XCTAssertEqual(mass, 70, accuracy: 1e-3)
        XCTAssertEqual(game.entities["hero.mixamorig:Head"]?.body?.shape, .sphere)
        XCTAssertGreaterThan(game.entities["hero.mixamorig:Hips"]!.body!.mass, game.entities["hero.mixamorig:LeftHand"]!.body!.mass * 10)
        XCTAssertEqual(game.bodyJoints["hero.mixamorig:LeftLeg"]?.kind, .hinge)
        XCTAssertEqual(game.bodyJoints["hero.mixamorig:LeftArm"]?.kind, .coneTwist)
        XCTAssertEqual(game.bodyJoints["hero.mixamorig:LeftArm"]?.b, "hero.mixamorig:Spine1", "the nearest chosen bone above")
        // A knee folds backwards from straight and no further forwards.
        let knee = try XCTUnwrap(game.bodyJoints["hero.mixamorig:RightLeg"]?.angular[0].limit)
        XCTAssertEqual(knee.lower, -0.05)
        XCTAssertEqual(knee.upper, 2.4)
        // The model stands on its origin, and its feet lie flat on the floor.
        XCTAssertEqual(ragdoll.ground, 0, accuracy: 0.01)
        let foot = try XCTUnwrap(game.entities["hero.mixamorig:LeftFoot"])
        XCTAssertEqual(foot.position.y - RigidBody(foot).extent.y, 0, accuracy: 0.02)
    }

    func testBodiesAreCarriedByTheClipAndPushWhatTheyMeet() throws {
        let game = try Self.stage(clip: "Stride")
        // The stride carries the courier forwards into a crate.
        try game.upsert(Entity(id: "crate", position: D3(0, 0.9, 0.9), scale: V3(repeating: 0.3), body: Body(mass: 2, gravity: 0)))
        let ragdoll = try XCTUnwrap(game.ragdolls["hero"])
        var worst = 0.0
        for _ in 0..<90 {
            game.step()
            for bone in ragdoll.bones { worst = max(worst, (try bodyJoint(game, bone) - joint(game, bone.joint)).norm) }
        }
        XCTAssertLessThan(worst, 1e-4, "each body sits on its joint of the presented pose")
        XCTAssertGreaterThan(game.entities["crate"]!.position.z, 1.2, "kinematic bones sweep what is in their way")
        XCTAssertEqual(game.entities["hero"]!.position, .zero)
    }

    func testHandingThePoseToTheSimulationDoesNotMoveIt() throws {
        let game = try Self.stage()
        game.physics.gravity = 0
        game.step(ticks: 25)
        let names = try game.joints(of: "hero").map(\.name)
        let before = try names.map { try joint(game, $0) }
        try game.updateRagdoll("hero") { $0.weight = 1 }
        let after = try names.map { try joint(game, $0) }
        for (name, (a, b)) in zip(names, zip(before, after)) { XCTAssertLessThan((a - b).norm, 2e-5, name) }
    }

    /// A waving courier is struck in the chest by a medicine ball, goes down
    /// with a little power left in its joints, and after `down` ticks blends
    /// back into the clip over `rise` ticks.
    static func knockdown(down: Int = 150, rise: Int = 45) throws -> Game {
        let game = try stage()
        game.step(ticks: 20)
        try game.upsert(Entity(id: "ball", mesh: "sphere", position: D3(0, 1.25, 1.2), scale: V3(repeating: 0.3),
                               velocity: D3(0, 0, -9), body: Body(mass: 12, restitution: 0, shape: .sphere)))
        // The game sees the ball coming and lets the body react to it.
        try game.updateRagdoll("hero") { $0.weight = 1; $0.power = 0.25 }
        let start = Double(game.tick + down)
        try game.updateRagdoll("hero") {
            $0.keys = ["": Ragdoll.Keys(weight: Curve(keys: [CurveKey(tick: start, value: 1, interpolation: .linear),
                                                              CurveKey(tick: start + Double(rise), value: 0)]))]
        }
        return game
    }

    func testActorStaysPutWhileItsHipsFollowTheClip() throws {
        let game = try Self.stage()
        try game.updateRagdoll("hero") {
            $0.weight = 1
            $0.bones[0].mode = .animated
        }
        game.step(ticks: 120)
        XCTAssertEqual(game.entities["hero"]?.position, .zero)
    }

    func testCharacterIsHitFallsAndGetsBackUpIntoItsClip() throws {
        let game = try Self.knockdown()
        let ragdoll = try XCTUnwrap(game.ragdolls["hero"]), hips = ragdoll.bones[0]
        let standing = try joint(game, "mixamorig:Hips")
        XCTAssertEqual(standing.y, 0.92, accuracy: 0.03)
        var worst = 0.0, lowest = Double.infinity
        for _ in 0..<150 {
            game.step()
            worst = max(worst, game.jointError.linear)
            // The visible skeleton is the simulated one while the weight is 1.
            XCTAssertLessThan((try bodyJoint(game, hips) - joint(game, "mixamorig:Hips")).norm, 1e-4)
            lowest = min(lowest, try joint(game, "mixamorig:Head").y)
        }
        XCTAssertLessThan(worst, 0.002, "joints hold through the blow and the fall")
        let fallen = try joint(game, "mixamorig:Hips")
        XCTAssertLessThan(fallen.y, 0.25, "on the floor")
        XCTAssertLessThan(fallen.z, -0.6, "knocked backwards, the way the ball was going")
        XCTAssertLessThan(lowest, 0.3)
        for bone in ragdoll.bones { XCTAssertEqual(game.entities[bone.body]?.body?.kind, .dynamic) }
        // The actor has followed the body, so the clip resumes where it lies.
        let actor = try XCTUnwrap(game.entities["hero"])
        XCTAssertEqual(actor.position.x, fallen.x, accuracy: 0.02)
        XCTAssertEqual(actor.position.z, fallen.z, accuracy: 0.02)
        XCTAssertEqual(actor.position.y, 0, accuracy: 0.01)
        // Rising: the keyed weight falls to nothing and the skeleton leaves the bodies for the clip.
        var heights = [Double]()
        for _ in 0..<45 {
            game.step()
            heights.append(try joint(game, "mixamorig:Hips").y)
        }
        XCTAssertEqual(heights, heights.sorted(), "rises steadily")
        game.step(ticks: 5)
        XCTAssertEqual(ragdoll.levels(worldTick: game.tick, playback: nil).weight, 0)
        let risen = try joint(game, "mixamorig:Hips")
        XCTAssertEqual(risen.y, standing.y, accuracy: 0.01)
        XCTAssertEqual(risen.x, actor.position.x, accuracy: 0.03)
        XCTAssertEqual(game.entities["hero"]?.position, actor.position, "the actor stays put once the clip has it")
        for bone in ragdoll.bones {
            XCTAssertEqual(game.entities[bone.body]?.body?.kind, .kinematic)
            XCTAssertLessThan((try bodyJoint(game, bone) - joint(game, bone.joint)).norm, 1e-4, "bodies are back on the clip")
        }
    }

    func testTwoRunsOfAKnockdownAreBitIdentical() throws {
        let a = try Self.knockdown(), b = try Self.knockdown()
        for tick in 1...210 {
            a.step()
            b.step()
            if tick % 35 == 0 { XCTAssertEqual(try a.save(), try b.save(), "tick \(tick)") }
        }
    }

    func testForkAndSaveMidFallContinueIdentically() throws {
        // Falling, lying, and half way back into the clip.
        for ticks in [12, 60, 172] {
            let game = try Self.knockdown()
            game.step(ticks: ticks)
            let fork = try game.fork()
            let saved = try game.save()
            let copy = Game(terrain: false)
            try copy.load(saved, assetRoot: Self.models)
            XCTAssertEqual(copy.ragdolls, game.ragdolls)
            XCTAssertEqual(try copy.save(), saved)
            XCTAssertEqual(try copy.joints(of: "hero"), try game.joints(of: "hero"), "the same pose is presented after a load")
            game.step(ticks: 70)
            fork.step(ticks: 70)
            copy.step(ticks: 70)
            XCTAssertEqual(try fork.save(), try game.save(), "forked at \(ticks)")
            XCTAssertEqual(try copy.save(), try game.save(), "saved at \(ticks)")
        }
    }

    func testRagdollsCollideWithTheWorldAndEachOtherButNotThemselves() throws {
        let game = try Self.stage()
        _ = try Self.stage(at: D3(0.1, 1.9, 0.05), actor: "other", into: game)
        try game.updateRagdoll("hero") { $0.weight = 1; $0.mode = .limp }
        try game.updateRagdoll("other") { $0.weight = 1; $0.mode = .limp }
        var between = false, floor = false
        for _ in 0..<180 {
            game.step()
            for contact in game.contacts {
                let pair = [contact.a, contact.b]
                XCTAssertFalse(pair.allSatisfy { $0.hasPrefix("hero.") } || pair.allSatisfy { $0.hasPrefix("other.") },
                               "bones of one ragdoll never touch: \(pair)")
                if pair.contains(where: { $0.hasPrefix("hero.") }) && pair.contains(where: { $0.hasPrefix("other.") }) { between = true }
                if pair.contains("floor") { floor = true }
            }
        }
        XCTAssertTrue(between, "one body lands on the other")
        XCTAssertTrue(floor)
        // Nothing fell through the floor or flew away, and the pile holds together.
        for (actor, ragdoll) in game.ragdolls {
            for bone in ragdoll.bones {
                let body = try XCTUnwrap(game.entities[bone.body])
                XCTAssertGreaterThan(body.position.y, 0, "\(actor) \(bone.joint)")
                XCTAssertLessThan(body.position.y, 1.2, "\(actor) \(bone.joint)")
                XCTAssertLessThan(abs(body.position.x) + abs(body.position.z), 4)
            }
        }
        XCTAssertLessThan(game.jointError.linear, 0.003)
    }

    func testUpperBodyReactsWhileTheLegsStayOnTheClip() throws {
        let game = try Self.stage()
        let legs = ["Hips", "LeftUpLeg", "LeftLeg", "LeftFoot", "RightUpLeg", "RightLeg", "RightFoot"].map { "mixamorig:" + $0 }
        try game.updateRagdoll("hero") { ragdoll in
            ragdoll.weight = 1
            for i in ragdoll.bones.indices where legs.contains(ragdoll.bones[i].joint) { ragdoll.bones[i].mode = .animated }
        }
        game.step(ticks: 30)
        let ragdoll = try XCTUnwrap(game.ragdolls["hero"])
        XCTAssertEqual(game.entities["hero.mixamorig:Hips"]?.body?.kind, .kinematic)
        XCTAssertEqual(game.entities["hero.mixamorig:Head"]?.body?.kind, .dynamic)
        // Powered joints hold the waving pose against gravity to within a centimetre.
        let targets = try XCTUnwrap(game.ragdollTargets("hero", ragdoll, clock: game.ragdollClock(ahead: 0)))
        let head = try XCTUnwrap(ragdoll.bones.firstIndex { $0.joint == "mixamorig:Head" })
        XCTAssertLessThan((game.entities["hero.mixamorig:Head"]!.position - targets[head].position).norm, 0.01)
        // A blow to the head bends the spine and the drives bring it back; the feet never leave the clip.
        try game.upsert(Entity(id: "ball", mesh: "sphere", position: D3(0, 1.6, 1), scale: V3(repeating: 0.2),
                               velocity: D3(0, 0, -8), body: Body(mass: 4, restitution: 0, gravity: 0, shape: .sphere)))
        var most = 0.0
        for _ in 0..<40 {
            game.step()
            let now = try XCTUnwrap(game.ragdollTargets("hero", ragdoll, clock: game.ragdollClock(ahead: 0)))
            most = max(most, (game.entities["hero.mixamorig:Head"]!.position - now[head].position).norm)
            let foot = try XCTUnwrap(ragdoll.bones.first { $0.joint == "mixamorig:LeftFoot" })
            XCTAssertLessThan((try bodyJoint(game, foot) - joint(game, foot.joint)).norm, 1e-4)
        }
        XCTAssertGreaterThan(most, 0.02, "the head is knocked back")
        game.step(ticks: 120)
        let settled = try XCTUnwrap(game.ragdollTargets("hero", ragdoll, clock: game.ragdollClock(ahead: 0)))
        XCTAssertLessThan((game.entities["hero.mixamorig:Head"]!.position - settled[head].position).norm, 0.01, "and recovers")
        XCTAssertGreaterThan(try joint(game, "mixamorig:Hips").y, 0.85)
    }

    func testWeightKeyedOnASequenceDropsTheActorDuringTheShot() throws {
        let game = try Self.stage()
        try game.setCutscene(Cutscene(duration: 120, cameras: [CameraKey(tick: 0, position: D3(0, 1, 4))]), named: "faint")
        try game.updateRagdoll("hero") {
            $0.mode = .limp
            $0.keys = ["faint": Ragdoll.Keys(weight: Curve(keys: [CurveKey(tick: 30, value: 0, interpolation: .constant),
                                                                   CurveKey(tick: 31, value: 1)]))]
        }
        game.step(ticks: 60)
        XCTAssertEqual(try joint(game, "mixamorig:Hips").y, 0.92, accuracy: 0.03, "the world clock has no keys")
        try game.playCutscene("faint")
        game.step(ticks: 29)
        XCTAssertEqual(game.entities["hero.mixamorig:Hips"]?.body?.kind, .kinematic)
        game.step(ticks: 80)
        XCTAssertEqual(game.entities["hero.mixamorig:Hips"]?.body?.kind, .dynamic)
        XCTAssertLessThan(try joint(game, "mixamorig:Hips").y, 0.3, "collapsed on the sequence's tick 30")
        let replay = try Self.stage()
        try replay.setCutscene(Cutscene(duration: 120, cameras: [CameraKey(tick: 0, position: D3(0, 1, 4))]), named: "faint")
        try replay.updateRagdoll("hero") { $0.mode = .limp; $0.keys = game.ragdolls["hero"]!.keys }
        replay.step(ticks: 60)
        try replay.playCutscene("faint")
        replay.step(ticks: 109)
        XCTAssertEqual(try replay.save(), try game.save(), "a sequence replays bit for bit")
        XCTAssertThrowsError(try game.updateRagdoll("hero") { $0.keys?["nowhere"] = Ragdoll.Keys(weight: Curve(constant: 1)) }) {
            XCTAssertEqual("\($0)", "Ragdoll hero: no sequence named nowhere to key against")
        }
    }

    func testDescriptionsBuildFromAnySkeletonAndReportWhatIsWrong() throws {
        let game = try Self.stage()
        // A hand-written description: a torso and one arm, with mass by volume.
        let arm = RagdollDescription(bones: [
            RagdollDescription.Bone("mixamorig:Spine1"),
            RagdollDescription.Bone("mixamorig:LeftArm", shape: .capsule, twist: 0.4, swing: [1, 1]),
            RagdollDescription.Bone("mixamorig:LeftForeArm", kind: .hinge, bend: D3(0, 0, 1), range: [0, 2]),
        ], mass: 30)
        let built = try game.buildRagdoll("hero", arm, weight: 1, mode: .limp)
        XCTAssertEqual(built.bones.map(\.joint), ["mixamorig:Spine1", "mixamorig:LeftArm", "mixamorig:LeftForeArm"])
        XCTAssertNil(game.entities["hero.mixamorig:Head"], "rebuilding replaces the old bodies")
        XCTAssertNil(game.bodyJoints["hero.mixamorig:Head"])
        XCTAssertEqual(game.bodyJoints.count, 2)
        let masses = built.bones.map { Double(game.entities[$0.body]!.body!.mass) }
        XCTAssertEqual(masses.reduce(0, +), 30, accuracy: 1e-3)
        XCTAssertGreaterThan(masses[0], masses[1], "the torso is the largest part")

        func message(_ work: () throws -> Void) -> String {
            do { try work() } catch { return "\(error)" }
            return "no error"
        }
        func build(_ bones: [RagdollDescription.Bone], on actor: String = "hero") -> String {
            message { try game.buildRagdoll(actor, RagdollDescription(bones: bones)) }
        }
        XCTAssertEqual(build([RagdollDescription.Bone("mixamorig:Hips")], on: "floor"), "Ragdoll floor: floor has no skinned model")
        XCTAssertEqual(build([RagdollDescription.Bone("mixamorig:Hips")], on: "ghost"), "Ragdoll ghost: no entity named ghost")
        XCTAssertTrue(build([RagdollDescription.Bone("Pelvis")]).hasPrefix("Ragdoll: the model has no joint named Pelvis. It has mixamorig:Hips"))
        XCTAssertEqual(build([RagdollDescription.Bone("mixamorig:LeftArm"), RagdollDescription.Bone("mixamorig:RightArm")]),
                       "Ragdoll: every bone must descend from the first, mixamorig:RightArm")
        XCTAssertEqual(build([RagdollDescription.Bone("mixamorig:Hips", kind: .slider)]),
                       "Ragdoll description: bone mixamorig:Hips takes a coneTwist, hinge, ball or fixed joint")
        XCTAssertEqual(build([RagdollDescription.Bone("mixamorig:Hips", range: [0.5, 1])]),
                       "Ragdoll description: bone mixamorig:Hips range is [lower, upper] within ±π rad and includes 0, the rest pose")
        XCTAssertEqual(message { try game.updateRagdoll("hero") { $0.weight = 2 } }, "Ragdoll hero: weight and power are 0...1")
        XCTAssertEqual(message { try game.updateRagdoll("floor") { $0.weight = 1 } }, "floor has no ragdoll")
        XCTAssertEqual(message { try game.setBodyJoint(nil, named: "hero.mixamorig:LeftArm") },
                       "Joint hero.mixamorig:LeftArm belongs to ragdoll hero. Remove the ragdoll instead")
        // The failed builds left the working ragdoll alone, and its parts cannot be pulled out from under it.
        XCTAssertEqual(game.ragdolls["hero"], built)
        XCTAssertFalse(game.remove("hero.mixamorig:Spine1"))
        XCTAssertFalse(game.remove("hero"))
        game.removeRagdoll("hero")
        XCTAssertTrue(game.ragdolls.isEmpty)
        XCTAssertTrue(game.bodyJoints.isEmpty)
        XCTAssertNil(game.entities["hero.mixamorig:Spine1"])
        XCTAssertFalse(String(decoding: try game.save(), as: UTF8.self).contains("ragdolls"))
        XCTAssertTrue(game.remove("hero"))
    }

    func testSavedRagdollWritesOnlyWhatDiffersAndLoadChecksIt() throws {
        let game = try Self.stage()
        let scene = try JSONSerialization.jsonObject(with: game.save()) as! [String: Any]
        let record = try XCTUnwrap((scene["ragdolls"] as? [String: Any])?["hero"] as? [String: Any])
        XCTAssertEqual(Set(record.keys), ["bones"], "weight 0, full power, powered, the default drive and no keys are not written")
        func load(_ change: (inout [String: Any]) -> Void) -> String {
            var edited = scene, table = edited["ragdolls"] as! [String: Any], hero = table["hero"] as! [String: Any]
            change(&hero)
            table["hero"] = hero
            edited["ragdolls"] = table
            do { try Game(terrain: false).load(JSONSerialization.data(withJSONObject: edited), assetRoot: Self.models) } catch { return "\(error)" }
            return "loaded"
        }
        func bone(_ record: inout [String: Any], _ index: Int, _ change: (inout [String: Any]) -> Void) {
            var bones = record["bones"] as! [[String: Any]]
            change(&bones[index])
            record["bones"] = bones
        }
        XCTAssertEqual(load { _ in }, "loaded")
        XCTAssertEqual(load { $0["weight"] = 1.5 }, "Ragdoll hero: weight and power are 0...1")
        XCTAssertEqual(load { bone(&$0, 3) { $0["joint"] = "Tail" } }, "Ragdoll hero: the model has no joint named Tail")
        XCTAssertEqual(load { bone(&$0, 3) { $0["body"] = "floor" } }, "Ragdoll hero: floor must be a body at the root of the scene, and not the actor itself")
        XCTAssertEqual(load { bone(&$0, 3) { $0["link"] = "hero.mixamorig:Spine" } }, "Ragdoll hero: joint hero.mixamorig:Spine links two bones")
        XCTAssertEqual(load { bone(&$0, 0) { $0["link"] = "hero.mixamorig:Spine" } }, "Ragdoll hero: the first bone is the root and takes no link")
    }
}
