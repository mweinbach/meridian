import XCTest
@testable import Meridian

final class LimbIKTests: XCTestCase {
    private let left = "mixamorig:LeftFoot", right = "mixamorig:RightFoot"

    private func model(_ name: String = "Courier") throws -> Model {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Models")
        return try Model(data: Data(contentsOf: folder.appendingPathComponent(name + ".gltf")), baseURL: folder)
    }

    func testPoleAndReachLimitsKeepBothBoneLengths() throws {
        let root = V3(1, 2, -3)
        for (a, b) in [(Float(0.3), Float(0.7)), (0.7, 0.3), (0.5, 0.5)] {
            let joint = root + V3(a, 0, 0), end = root + V3(a + b, 0, 0)
            for d: Float in [0, 0.02, 0.75, 1, 4] {
                for sign: Float in [-1, 1] {
                    let goal = root + V3(0, d, 0)
                    let result = try XCTUnwrap(TwoBoneIK.solve(root: root, joint: joint, end: end, target: goal,
                                                             pole: root + V3(0, 0, sign)))
                    XCTAssertEqual(length(result.joint - root), a, accuracy: 0.00001)
                    XCTAssertEqual(length(result.end - result.joint), b, accuracy: 0.00001)
                    XCTAssertEqual(length(result.end - root), min(a + b, max(abs(a - b), d)), accuracy: 0.00001)
                    if d == 0.75 {
                        XCTAssertTrue(result.reached)
                        XCTAssertGreaterThan(sign * (result.joint.z - root.z), 0)
                        XCTAssertLessThan(length(result.end - goal), 0.00001)
                    } else if d == 4 { XCTAssertFalse(result.reached) }
                }
            }
        }
    }

    func testCoincidentTargetAndCollinearPoleHaveStableFallbacks() throws {
        let joint = V3(0, 1, 0), end = V3(0, 2, 0)
        let fold = try XCTUnwrap(TwoBoneIK.solve(root: .zero, joint: joint, end: end, target: .zero))
        XCTAssertEqual(fold.joint, joint)
        XCTAssertEqual(fold.end, .zero)
        let aligned = try XCTUnwrap(TwoBoneIK.solve(root: .zero, joint: joint, end: end, target: joint, pole: end))
        XCTAssertEqual(length(aligned.joint), 1, accuracy: 0.00001)
        XCTAssertEqual(length(aligned.end - aligned.joint), 1, accuracy: 0.00001)
        XCTAssertNil(TwoBoneIK.solve(root: .zero, joint: .zero, end: end, target: joint))
        XCTAssertNil(TwoBoneIK.solve(root: .zero, joint: joint, end: end, target: V3(0, .nan, 0)))
    }

    func testNamedHandReachPreservesAnimatedWristAndUnrelatedSkin() throws {
        for name in ["Courier", "Atlas"] {
            let actor = try model(name)
            let names = name == "Courier" ? ["mixamorig:RightArm", "mixamorig:RightForeArm", "mixamorig:RightHand"]
                                            : ["upper_arm.R", "forearm.R", "hand.R"]
            let clip = actor.animations.first
            let sample = PoseSample(current: ClipSample(clip: clip, time: 0.4, loop: true))
            let rig = try XCTUnwrap(actor.scene?.rig)
            let pose = try LimbPose(rig, local: actor.pose(sample, binding: nil, source: nil))
            let shoulder = pose.frames[try XCTUnwrap(rig.byName[names[0]])].t
            let wrist = pose.frames[try XCTUnwrap(rig.byName[names[2]])].t
            let target = shoulder + V3(-0.12, -0.25, 0.27)
            var goal = LimbTarget(root: names[0], joint: names[1], end: names[2], target: target,
                                  pole: shoulder + V3(-1, 0, -1))
            let before = actor.parts(sample: sample, binding: nil, source: nil)
            let after = try actor.parts(animation: clip, time: 0.4, reaching: goal)
            // The first four glove triangles in both flat-shaded glTFs are
            // weighted wholly to the right hand.
            for i in 132..<144 {
                let movement = after[1].mesh.vertices[i].position - before[1].mesh.vertices[i].position
                XCTAssertLessThan(length(movement - (target - wrist)), 0.00001)
            }
            XCTAssertEqual(after[4].mesh.vertices.map(\.position), before[4].mesh.vertices.map(\.position))
            goal.joint = names[2]
            XCTAssertThrowsError(try actor.parts(reaching: goal))
        }
    }

    func testEditorAndRuntimeShareAnkleDetectionAndChainValidation() throws {
        for name in ["Courier", "Atlas"] {
            let actor = try model(name)
            let feet = try XCTUnwrap(actor.footJoints)
            XCTAssertEqual(feet.left, name == "Courier" ? left : "foot.L")
            XCTAssertEqual(feet.right, name == "Courier" ? right : "foot.R")
            XCTAssertGreaterThan(try XCTUnwrap(actor.restJointPosition(feet.left)).x, 0)
            XCTAssertNil(actor.restJointPosition("missing"))
            XCTAssertTrue(actor.canGroundFeet(left: feet.left, right: feet.right))
            XCTAssertFalse(actor.canGroundFeet(left: feet.right, right: feet.left))
            XCTAssertFalse(actor.canGroundFeet(left: feet.left, right: feet.left))
        }
        XCTAssertNil(Model(parts: []).footJoints)
    }

    private func player(step: Double = 0, at origin: D3 = .zero, scale: V3 = V3(repeating: 1)) throws -> Game {
        let game = Game(terrain: false)
        let courier = try model()
        game.register(model: courier, as: "courier")
        try game.upsert(Entity(id: "hero", mesh: "courier", position: origin, scale: scale, yaw: .pi))
        let sole = try XCTUnwrap(courier.parts[2].mesh.vertices.first { $0.position.y < 0.0001 && $0.position.x < 0 })
        var marker = Entity(id: "marker", position: D3(sole.position), parent: "hero")
        marker.joint = right
        try game.upsert(marker)
        try game.setAvatar(PlayerAvatar(entity: "hero", idle: "Wave", walk: "Stride", air: "Stride",
                                        leftFoot: left, rightFoot: right, groundFeet: true))
        // A parented collider exercises the worldEntity path during ground casts.
        try game.upsert(Entity(id: "base", position: origin))
        try game.upsert(Entity(id: "port", position: D3(-2, -0.5, 0), scale: V3(4, 1, 100),
                               parent: "base", solid: true, surface: .wood))
        try game.upsert(Entity(id: "starboard", position: D3(2, step - 0.5, 0), scale: V3(4, 1, 100),
                               parent: "base", solid: true, surface: .metal))
        game.setView(.thirdPerson, at: origin + D3(0, step, 0))
        return game
    }

    func testFlatGroundPreservesClipAndJumpBypassesPlacement() throws {
        let game = try player()
        game.step(Input(move: V3(0, 0, 1.46)), ticks: 19)
        let actor = try XCTUnwrap(game.presentedEntity("hero"))
        let model = try XCTUnwrap(game.model("courier"))
        let sample = try XCTUnwrap(game.poseClock.sample(actor))
        let posed = try XCTUnwrap(sample.grounded)
        XCTAssertTrue(posed === game.gameplayClock.sample(actor)?.grounded)
        let raw = try XCTUnwrap(game.poseClock.motion(actor))
        let authored = try model.pose(raw, binding: nil, source: nil)
        XCTAssertEqual(posed.local.map(\.transform), authored.map(\.transform))
        let a = game.draws(for: actor), b = game.draws(for: actor)
        XCTAssertTrue(a[2].mesh === b[2].mesh)
        game.step(Input(move: V3(0, 1, 0)))
        XCTAssertEqual(game.player?.grounded, false)
        XCTAssertNil(game.poseClock.sample(actor)?.grounded)
    }

    func testSteppedDeckMatchesSkinQueriesAttachmentsAndLengths() throws {
        let origin = D3(40_000_000, 2, -80_000_000)
        let game = try player(step: 0.18, at: origin)
        XCTAssertEqual(game.player?.grounded, true)
        let actor = try XCTUnwrap(game.presentedEntity("hero"))
        let draws = game.draws(for: actor, eye: origin)
        func point(_ name: String) throws -> D3 { try XCTUnwrap(game.jointPosition(name, on: "hero")) - origin }
        let rest = try XCTUnwrap(game.model("courier")).parts[2].mesh.vertices
        for (side, foot, height) in [("Left", left, 0.0), ("Right", right, 0.18)] {
            let hip = try point("mixamorig:" + side + "UpLeg")
            let knee = try point("mixamorig:" + side + "Leg")
            let ankle = try point(foot)
            XCTAssertEqual((knee - hip).norm, 0.395, accuracy: 0.00001)
            XCTAssertEqual((ankle - knee).norm, 0.41, accuracy: 0.00001)
            XCTAssertEqual(ankle.y, height + 0.1, accuracy: 0.00001)
            let index = try XCTUnwrap(rest.firstIndex { $0.position.y < 0.0001 && ($0.position.x < 0) == (foot == right) })
            let sole = D3(draws[2].transform(draws[2].mesh.vertices[index].position))
            XCTAssertEqual(sole.y, height, accuracy: 0.00001)
            if foot == right {
                XCTAssertLessThan(try (XCTUnwrap(game.worldEntity("marker")).position - origin - sole).norm, 0.00001)
                XCTAssertGreaterThan(0.5 * (hip.z + ankle.z) - knee.z, 0.1)
            }
        }
        let flat = try player(at: origin)
        let head = try XCTUnwrap(flat.jointPosition("mixamorig:Head", on: "hero"))
        XCTAssertLessThan(try (point("mixamorig:Head") - (head - origin)).norm, 0.00001)
    }

    func testSameTickFloorEditRefitsOnlyTheAffectedLeg() throws {
        let game = try player()
        let actor = try XCTUnwrap(game.presentedEntity("hero"))
        let raw = try XCTUnwrap(game.poseClock.sample(actor)?.grounded)
        let head = game.jointPosition("mixamorig:Head", on: "hero")
        let unchanged = game.jointPosition(left, on: "hero")
        var deck = try XCTUnwrap(game.entities["starboard"])
        deck.position.y += 0.16
        try game.upsert(deck)
        let modified = try XCTUnwrap(game.poseClock.sample(actor)?.grounded)
        XCTAssertFalse(raw === modified)
        XCTAssertEqual(game.jointPosition("mixamorig:Head", on: "hero"), head)
        XCTAssertEqual(game.jointPosition(left, on: "hero"), unchanged)
        XCTAssertEqual(try XCTUnwrap(game.jointPosition(right, on: "hero")).y, 0.26, accuracy: 0.00001)
        var avatar = try XCTUnwrap(game.avatar)
        avatar.groundFeet = nil
        try game.setAvatar(avatar)
        XCTAssertNil(game.poseClock.sample(actor)?.grounded)
        XCTAssertEqual(try XCTUnwrap(game.jointPosition(right, on: "hero")).y, 0.1, accuracy: 0.00001)
        let data = try JSONEncoder().encode(avatar)
        XCTAssertNil(try JSONDecoder().decode(PlayerAvatar.self, from: data).groundFeet)
        avatar.groundFeet = true
        for invalid: String? in [nil, left, "mixamorig:Hips"] {
            avatar.rightFoot = invalid
            XCTAssertThrowsError(try game.setAvatar(avatar))
        }
    }

    func testInclinedDeckRotatesTheSoleUnderNonuniformActorScale() throws {
        let game = try player(scale: V3(1.1, 1.2, 0.9))
        let angle: Float = 0.29
        for id in ["port", "starboard"] {
            var deck = try XCTUnwrap(game.entities[id])
            deck.position.y = -0.5 / cos(Double(angle))
            deck.pitch = angle
            try game.upsert(deck)
        }
        let actor = try XCTUnwrap(game.presentedEntity("hero"))
        let draw = game.draws(for: actor, eye: .zero)[2]
        let rest = try XCTUnwrap(game.model("courier")).parts[2].mesh.vertices
        let soles = rest.indices.filter { abs(rest[$0].position.y) < 0.00001 }
        XCTAssertGreaterThan(soles.count, 20)
        for i in soles {
            let world = draw.transform(draw.mesh.vertices[i].position)
            XCTAssertEqual(world.y, -world.z * tanf(angle), accuracy: 0.00001)
        }
        let marker = try XCTUnwrap(game.presentedEntity("marker"))
        XCTAssertEqual(marker.position.y, -marker.position.z * tan(Double(angle)), accuracy: 0.00001)
    }

    func testTerrainWithoutCollidersPreservesAnkleClearanceAlongTheNormal() throws {
        let game = Game(), courier = try model()
        let terrain = try XCTUnwrap(game.terrain)
        let feet = D3(0, terrain.height(x: 0, z: 0), 0)
        game.register(model: courier, as: "courier")
        try game.upsert(Entity(id: "hero", mesh: "courier", position: feet, yaw: .pi))
        try game.setAvatar(PlayerAvatar(entity: "hero", idle: "Wave", walk: "Stride",
                                        leftFoot: left, rightFoot: right, groundFeet: true))
        game.setView(.thirdPerson, at: feet)
        let player = try XCTUnwrap(game.player)
        for foot in [left, right] {
            let ankle = try XCTUnwrap(game.jointPosition(foot, on: "hero"))
            let normal = terrain.normal(x: ankle.x, z: ankle.z)
            let sole = game.sole(for: player, side: foot == left ? -1 : 1)
            XCTAssertEqual(sole.point.y, terrain.height(x: ankle.x, z: ankle.z), accuracy: 0.00001)
            XCTAssertEqual(sole.surface, terrain.footing(at: sole.point))
            XCTAssertEqual(dot(V3(ankle - sole.point), normal), 0.1, accuracy: 0.00001)
        }
    }

    func testFootfallUsesThePublishedAnimatedAnkleAtAMaterialSeam() throws {
        let game = try player(step: 0.12)
        var contacts = Set<FootstepSurface>()
        for _ in 0..<115 {
            game.step(Input(move: V3(0, 0, 1.46)))
            guard let footfall = game.lastFootfall, footfall.tick == game.tick else { continue }
            let foot = try XCTUnwrap(game.jointPosition(footfall.left ? left : right, on: "hero"))
            XCTAssertEqual(footfall.point.x, foot.x, accuracy: 0.00001)
            XCTAssertEqual(footfall.point.z, foot.z, accuracy: 0.00001)
            XCTAssertEqual(footfall.surface, footfall.left ? .wood : .metal)
            XCTAssertEqual(footfall.point.y, footfall.left ? 0 : 0.12, accuracy: 0.00001)
            contacts.insert(footfall.surface)
        }
        XCTAssertEqual(contacts, [.wood, .metal])
    }

    func testGaitTransfersWeightWithoutSnappingTheTorso() throws {
        let game = try player(step: 0.18)
        var avatar = try XCTUnwrap(game.avatar)
        avatar.run = avatar.walk
        try game.setAvatar(avatar)
        var previous = try XCTUnwrap(game.jointPosition("mixamorig:Head", on: "hero"))
        var largestRise = 0.0
        for i in 0..<180 {
            game.step(Input(move: V3(0, 0, i < 90 ? 1.46 : 4.65)))
            let head = try XCTUnwrap(game.jointPosition("mixamorig:Head", on: "hero"))
            largestRise = max(largestRise, abs(head.y - previous.y))
            previous = head
        }
        XCTAssertLessThan(largestRise, 0.04)
    }

    func testSprintWindupPreservesTravelStrideAndJumpTiming() throws {
        let game = try player()
        var avatar = try XCTUnwrap(game.avatar)
        avatar.run = "Stride"
        avatar.air = "Wave"
        try game.setAvatar(avatar)
        let hero = try XCTUnwrap(game.entities["hero"])
        let sprint = Input(move: V3(0, 0, game.movementSpeed(sprinting: true)))
        game.step(sprint)
        let first = try XCTUnwrap(game.player)
        XCTAssertEqual(first.feet.z, -4.65 / 60, accuracy: 0.00001)
        XCTAssertLessThan(try XCTUnwrap(game.poseClock.motion(hero)).weight, 0.35)
        XCTAssertEqual(game.lastFootfall?.tick, 1)
        var traveler = CharacterController(mode: .thirdPerson, feet: .zero)
        var camera = Camera()
        traveler.update(input: sprint, camera: &camera, dt: Game.timeStep, ground: { _, _ in 0 }, obstacles: [])
        XCTAssertGreaterThan(traveler.gait.stride, 0.21)
        XCTAssertEqual(traveler.feet, first.feet)
        game.step(sprint, ticks: 14)
        let running = try XCTUnwrap(game.player)
        XCTAssertGreaterThan(running.gait.stride, 0.83)
        game.step(sprint, ticks: 35)
        let end = try XCTUnwrap(game.player)
        let turns = (end.gait.cycle - running.gait.cycle) / (2 * .pi)
        XCTAssertEqual(turns.remainder(dividingBy: 1), 4.65 * 35 / 60 / 2.68 - 1, accuracy: 0.00001)
        game.step(Input(move: V3(0, 1, 4.65)))
        XCTAssertEqual(game.poseClock.motion(hero)?.current.clip, avatar.air)
        XCTAssertNil(game.poseClock.sample(hero)?.grounded)
        var frames = 1
        while let player = game.player, !player.grounded, frames < 60 {
            XCTAssertEqual(player.gait.cycle, end.gait.cycle)
            game.step(sprint)
            frames += 1
        }
        XCTAssertEqual(frames, 39)
        XCTAssertEqual(game.lastFootfall?.landing, true)
        let arrival = game.player?.gait.cycle
        game.step(ticks: 25)
        XCTAssertEqual(game.player?.gait.cycle, arrival)
        XCTAssertEqual(game.poseClock.motion(hero)?.current.clip, avatar.idle)

        let walking = try player()
        walking.step(Input(move: V3(0, 0, 1.46)), ticks: 56)
        XCTAssertEqual(try XCTUnwrap(walking.player).feet.z, -1.46 * 56 / 60, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(walking.player).gait.cycle / (2 * .pi), 1.46 * 56 / 60 / 1.36 - 1, accuracy: 0.00001)
    }

    func testStagedFootstepsUseTheActorsDeckAndLeaveGameplayAlone() throws {
        let game = try player(step: 0.18)
        let gameplay = try XCTUnwrap(game.worldEntity("marker"))
        let shot = Cutscene(duration: 120, cameras: [CameraKey(tick: 0, position: D3(0, 2, 4))],
                            actors: ["hero": [ActorKey(tick: 0, position: D3(-2, 0, 0), yaw: .pi)]],
                            clips: ["hero": [AnimationKey(tick: 0, clip: "Stride")]])
        try game.setCutscene(shot, named: "cross")
        try game.playCutscene("cross")
        game.stagedFootstep()
        let event = try XCTUnwrap(game.recentFootfalls.last)
        let ankle = try XCTUnwrap(game.jointPosition(right, on: "hero"))
        XCTAssertEqual(event.actor, "hero")
        XCTAssertFalse(event.left)
        XCTAssertEqual(event.surface, .wood)
        XCTAssertEqual(event.point.x, ankle.x, accuracy: 0.00001)
        XCTAssertEqual(event.point.z, ankle.z, accuracy: 0.00001)
        XCTAssertEqual(event.point.y, 0, accuracy: 0.00001)
        XCTAssertLessThan(try XCTUnwrap(game.presentedEntity("marker")).position.x, -1)
        XCTAssertEqual(game.worldEntity("marker"), gameplay)
        game.stopCutscene()
        XCTAssertEqual(game.presentedEntity("marker"), gameplay)
    }

    func testSavingMidStrideRecreatesGroundedPoseWithoutWarmup() throws {
        let game = try player(step: 0.14)
        let move = Input(move: V3(0, 0, 1.46))
        game.step(move, ticks: 12)
        let marker = try XCTUnwrap(game.presentedEntity("marker"))
        let saved = try game.save()
        game.step(move, ticks: 23)
        let later = game.presentedEntity("marker")
        let event = game.lastFootfall
        try game.load(saved)
        XCTAssertEqual(game.avatar?.groundFeet, true)
        XCTAssertEqual(game.presentedEntity("marker"), marker)
        game.step(move, ticks: 23)
        XCTAssertEqual(game.presentedEntity("marker"), later)
        XCTAssertEqual(game.lastFootfall, event)
    }

    func testDescendingAdjacentTreadsDoesNotRetriggerALanding() throws {
        func descend(drop: Double, gap: Double = 0, jump: Bool = false) throws -> (air: Bool, landings: Int) {
            let game = Game(terrain: false)
            game.camera.yaw = 0.43
            let facing = Basis(pitch: 0, yaw: game.camera.yaw, roll: 0)
            let top = Entity(id: "upper", position: facing.rotate(D3(0, -0.5, 2)), scale: V3(4, 1, 4),
                             yaw: game.camera.yaw, solid: true)
            let bottom = Entity(id: "lower", position: facing.rotate(D3(0, -0.5 - drop, -2 - gap)),
                                scale: V3(4, 1, 4), yaw: game.camera.yaw, solid: true)
            try game.upsert(top)
            try game.upsert(bottom)
            game.setView(.thirdPerson, at: facing.rotate(D3(0, 0, 0.6)))
            var air = false, landings = 0
            for tick in 0..<80 {
                game.step(Input(move: V3(0, jump && tick == 27 ? 1 : 0, 2)))
                if game.player?.grounded == false { air = true }
                if let event = game.lastFootfall, event.tick == game.tick && event.landing { landings += 1 }
            }
            XCTAssertEqual(game.player?.supportID, "lower")
            XCTAssertEqual(try XCTUnwrap(game.player).feet.y, -drop, accuracy: 0.00001)
            return (air, landings)
        }
        let stairs = try descend(drop: 0.18)
        XCTAssertFalse(stairs.air)
        XCTAssertEqual(stairs.landings, 0)
        for result in [try descend(drop: 0.35), try descend(drop: 0.18, gap: 0.08), try descend(drop: 0.18, jump: true)] {
            XCTAssertTrue(result.air)
            XCTAssertEqual(result.landings, 1)
        }
    }

    func testSwingClearsARiserInBothDirectionsWithoutMovingAPlantOrClimbingAWall() throws {
        let game = try player(step: 0.18)
        func clearance(_ x: Double, lift: Float = 0.11, yaw: Float = .pi / 2) throws -> Float {
            let floor = try XCTUnwrap(game.footSupport(at: D3(x, 0, 0)))
            return game.stepClearance(at: floor, lift: lift, yaw: yaw, stride: 1.36).boot
        }
        XCTAssertEqual(try clearance(-0.04, lift: 0), 0)
        XCTAssertEqual(try clearance(-0.8), 0)
        XCTAssertEqual(try clearance(-0.34), 0.09, accuracy: 0.001)
        XCTAssertGreaterThan(try clearance(-0.04), 0.17)
        XCTAssertEqual(try clearance(-0.04), try clearance(-0.04, yaw: -.pi / 2), accuracy: 0.00001)
        let top = try XCTUnwrap(game.footSupport(at: D3(0.04, 0.18, 0)))
        let descent = game.stepClearance(at: top, lift: 0, yaw: -.pi / 2, stride: 1.36)
        XCTAssertEqual(descent.boot, 0)
        XCTAssertLessThan(descent.body, -0.16)
        let landed = game.stepClearance(at: top, lift: 0, yaw: .pi / 2, stride: 1.36)
        XCTAssertEqual(landed.body, descent.body, accuracy: 0.00001)
        XCTAssertEqual(game.stepClearance(at: top, lift: 0.11, yaw: .pi / 2, stride: 1.36).body, 0)
        var wall = try XCTUnwrap(game.entities["starboard"])
        wall.position.y = 0.1
        try game.upsert(wall)
        XCTAssertEqual(try clearance(-0.04), 0)
    }
}
