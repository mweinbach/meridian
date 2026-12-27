import XCTest
@testable import Meridian

final class CutsceneReachTests: XCTestCase {
    private let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Models")
    private let arm = "mixamorig:RightArm", elbow = "mixamorig:RightForeArm", hand = "mixamorig:RightHand"
    private let camera = CameraKey(tick: 0, position: D3(0, 1, 3))

    private func scene() throws -> Game {
        let game = Game(terrain: false)
        try game.register(SceneAsset(kind: "model", path: "Courier.gltf"), as: "courier", assetRoot: folder)
        try game.upsert(Entity(id: "hero", mesh: "courier", position: .zero))
        return game
    }

    private func reach(target: D3? = nil, anchor: String? = nil) -> ReachTrack {
        ReachTrack(root: arm, joint: elbow, end: hand, anchor: anchor, target: target,
                   keys: [ReachKey(tick: 0, weight: 1)])
    }

    func testRailUnderAnimatedHandBakesAgainstEachJointPose() throws {
        let game = try scene()
        var eye = Entity(id: "hand camera", position: D3(0.25, 1.2, 3), parent: "hero")
        eye.joint = hand
        eye.camera = CameraRig(focalLength: 32, fStop: 2.8)
        eye.roll = 0.25
        try game.upsert(eye)
        var take = Cutscene(duration: 90, cameras: [camera], clips: ["hero": [AnimationKey(tick: 0, clip: "Wave")]])
        take.shots = [Shot(name: "mounted", start: 0, end: 90, camera: eye.id)]
        try game.setCutscene(take, named: "take")
        let unbaked = try game.fork()
        let first = try game.posed(sequence: "take", at: 0).viewCamera
        let wrist = try XCTUnwrap(try game.posed(sequence: "take", at: 0).jointPosition(hand, on: "hero"))
        let later = try XCTUnwrap(try game.posed(sequence: "take", at: 35).jointPosition(hand, on: "hero"))
        XCTAssertGreaterThan((later - wrist).norm, 1e-4)
        var rail = CameraMove(kind: .rail, from: 0, to: 60)
        rail.easing = .linear
        rail.step = 1
        rail.rail = [1.0, 2.0, 3.0].map { first.position + D3($0, 0, 0) }
        try game.applyCameraMove(rail, in: "take")
        for tick in [0, 17, 35, 60] {
            let source = try game.posed(sequence: "take", at: tick)
            let expected = first.position + D3(Double(tick) / 20, 0, 0)
            XCTAssertLessThan((source.viewCamera.position - expected).norm, 1e-4)
            var desired = Camera(position: expected, yaw: -0.4, pitch: 0.15)
            desired.roll = 0.32
            // Use the original take for the inverse round trip. Position tracks
            // in the baked take would override the stored transform on pose.
            let mount = try unbaked.posed(sequence: "take", at: tick)
            let stored = try mount.placingCamera(eye.id, at: desired)
            XCTAssertEqual(stored.joint, hand)
            let world = try XCTUnwrap(stored.resolved(in: mount.entities, models: mount.assets.models, clock: mount.poseClock))
            XCTAssertLessThan((world.position - expected).norm, 1e-4)
            XCTAssertLessThan((Basis(world).y - D3(desired.up)).norm, 1e-4)
        }
        XCTAssertEqual(game.entities[eye.id], eye)
    }

    func testSmoothWorldReachKeepsSkinAttachmentAndJointTogetherAcrossSeekAndSave() throws {
        let game = try scene(), origin = D3(50_000_000, 2, -60_000_000)
        try game.upsert(Entity(id: "pivot", position: origin, scale: V3(1.3, 0.9, 1.1), yaw: 0.8))
        try game.upsert(Entity(id: "hero", mesh: "courier", position: D3(0.2, 0.1, -0.35), yaw: -0.3, parent: "pivot"))
        let actor = try XCTUnwrap(game.presentedEntity("hero"))
        let model = try XCTUnwrap(game.model("courier"))
        let glove = model.parts[1].mesh.vertices[132].position
        var marker = Entity(id: "marker", position: D3(glove), parent: "hero")
        marker.joint = hand
        try game.upsert(marker)
        let original = game.worldEntity("marker")
        func world(_ p: V3) -> D3 { actor.position + Basis(actor).rotate(D3(p * actor.scale)) }
        let goal = world(V3(-0.47, 1.21, 0.26))
        var track = reach(target: goal)
        track.pole = world(V3(-0.8, 1.05, -0.3))
        track.keys = [ReachKey(tick: 0, weight: 0), ReachKey(tick: 40, weight: 1, interpolation: .cut),
                      ReachKey(tick: 55, weight: 1, interpolation: .linear), ReachKey(tick: 75, weight: 0)]
        let clip = AnimationKey(tick: 0, clip: "Wave", speed: 0, offset: 0.4)
        let shot = Cutscene(duration: 90, cameras: [camera], clips: ["hero": [clip]], reaches: ["hero": [track]])
        try game.setCutscene(shot, named: "take")
        try game.playCutscene("take")
        game.pauseCutscene()
        let start = try XCTUnwrap(game.jointPosition(hand, on: "hero"))
        let startHead = game.jointPosition("mixamorig:Head", on: "hero")
        XCTAssertGreaterThan((goal - start).norm, 0.2)
        func verify(_ tick: Int, _ weight: Double) throws {
            try game.seekCutscene(to: tick)
            let wrist = try XCTUnwrap(game.jointPosition(hand, on: "hero"))
            XCTAssertLessThan((wrist - (start + (goal - start) * weight)).norm, 0.00001)
            let prop = try XCTUnwrap(game.presentedEntity("marker"))
            let draw = game.draws(for: actor, eye: origin)[1]
            let vertex = D3(draw.transform(draw.mesh.vertices[132].position))
            XCTAssertLessThan((prop.position - origin - vertex).norm, 0.00001)
            XCTAssertEqual(game.jointPosition("mixamorig:Head", on: "hero"), startHead)
            XCTAssertEqual(game.worldEntity("marker"), original)
        }
        try verify(10, 0.15625)
        try verify(40, 1)
        let state = try game.save()
        try verify(65, 0.5)
        try verify(75, 0)
        try game.load(state, assetRoot: folder)
        XCTAssertEqual(game.playback?.tick, 40)
        XCTAssertEqual(game.playback?.paused, true)
        XCTAssertEqual(game.cutscenes["take"], shot)
        try verify(40, 1)
        try verify(10, 0.15625)
        game.stopCutscene()
        XCTAssertEqual(game.presentedEntity("marker"), original)
    }

    func testLiveAnchorFrameIgnoresScaleAndOnlyChangesTheBoundActor() throws {
        let game = try scene()
        try game.upsert(Entity(id: "other", mesh: "courier", position: .zero))
        try game.upsert(Entity(id: "handle", position: .zero, scale: V3(6, 5, 4)))
        let goal = D3(0.06, 0.01, 0.04)
        var track = reach(target: goal, anchor: "handle")
        track.pole = D3(-0.3, -0.25, -0.25)
        let keys = [ActorKey(tick: 0, position: D3(-0.42, 1.24, 0.22), yaw: 0),
                    ActorKey(tick: 60, position: D3(-0.51, 1.3, 0.24), yaw: .pi / 2)]
        let original = game.jointPosition(hand, on: "other")
        let shot = Cutscene(duration: 80, cameras: [camera], actors: ["handle": keys], reaches: ["hero": [track]])
        try game.setCutscene(shot, named: "pull")
        try game.playCutscene("pull")
        for tick in [0, 30, 60, 20] {
            try game.seekCutscene(to: tick)
            let handle = try XCTUnwrap(game.presentedEntity("handle"))
            let wrist = try XCTUnwrap(game.jointPosition(hand, on: "hero"))
            XCTAssertLessThan((wrist - handle.position - Basis(handle).rotate(goal)).norm, 0.00001)
            XCTAssertEqual(game.jointPosition(hand, on: "other"), original)
        }
        XCTAssertNil(game.poseClock.sample(try XCTUnwrap(game.entities["other"])))
        game.stopCutscene()
        XCTAssertEqual(game.jointPosition(hand, on: "hero"), original)
    }

    func testReachOnlyShotCanUseAPreReachJointChildWithoutFeedback() throws {
        let game = try scene()
        let wrist = try XCTUnwrap(game.jointPosition(hand, on: "hero"))
        var prop = Entity(id: "prop", position: wrist, parent: "hero")
        prop.joint = hand
        try game.upsert(prop)
        let track = reach(target: D3(0, 0.18, 0.12), anchor: "prop")
        try game.setCutscene(Cutscene(duration: 60, cameras: [camera], reaches: ["hero": [track]]), named: "pull")
        try game.playCutscene("pull")
        let expected = wrist + D3(0, 0.18, 0.12)
        for _ in 0..<3 {
            let marker = try XCTUnwrap(game.presentedEntity("prop"))
            XCTAssertLessThan((marker.position - expected).norm, 0.00001)
            XCTAssertLessThan(try (XCTUnwrap(game.jointPosition(hand, on: "hero")) - expected).norm, 0.00001)
            XCTAssertEqual(game.worldEntity("prop")?.position, wrist)
        }
    }

    func testOpposingPoleRotatesTheElbowWithoutSnappingOrMovingTheWrist() throws {
        let game = try scene()
        let a = try XCTUnwrap(game.jointPosition(arm, on: "hero"))
        let b = try XCTUnwrap(game.jointPosition(elbow, on: "hero"))
        let c = try XCTUnwrap(game.jointPosition(hand, on: "hero"))
        let axis = (c - a) / (c - a).norm
        let center = a + axis * (b - a).projected(on: axis)
        var track = reach(target: c)
        track.pole = center - (b - center)
        track.keys = [ReachKey(tick: 0, weight: 0, interpolation: .linear), ReachKey(tick: 60, weight: 1)]
        try game.setCutscene(Cutscene(duration: 70, cameras: [camera], reaches: ["hero": [track]]), named: "turn")
        try game.playCutscene("turn")
        var previous = b
        for tick in 1...60 {
            try game.seekCutscene(to: tick)
            let middle = try XCTUnwrap(game.jointPosition(elbow, on: "hero"))
            XCTAssertLessThan((middle - previous).norm, (b - center).norm * 0.06)
            XCTAssertLessThan(try (XCTUnwrap(game.jointPosition(hand, on: "hero")) - c).norm, 0.00001)
            previous = middle
        }
        XCTAssertLessThan((previous - (center - (b - center))).norm, 0.00001)
    }

    func testSameClipActorsKeepDistinctGoalsAndPausedAnchorEditsInvalidateTheBake() throws {
        let game = try scene()
        for id in ["hero", "other"] {
            try game.upsert(Entity(id: id, mesh: "courier", position: .zero, animation: "Wave"))
        }
        let a = D3(-0.47, 1.21, 0.21), b = D3(-0.35, 1.25, 0.29)
        try game.upsert(Entity(id: "target", position: a))
        let reaches = ["hero": [reach(anchor: "target")], "other": [reach(target: b)]]
        try game.setCutscene(Cutscene(duration: 60, cameras: [camera], reaches: reaches), named: "take")
        try game.playCutscene("take")
        game.pauseCutscene()
        func glove(_ id: String) throws -> Mesh {
            game.draws(for: try XCTUnwrap(game.presentedEntity(id)), eye: .zero)[1].mesh
        }
        let left = try glove("hero"), right = try glove("other")
        XCTAssertFalse(left === right)
        XCTAssertTrue(try glove("hero") === left)
        XCTAssertLessThan((D3(left.vertices[132].position - right.vertices[132].position) - (a - b)).norm, 0.00001)
        try game.upsert(Entity(id: "target", position: b))
        XCTAssertTrue(try glove("hero") === right)
        try game.seekCutscene(to: 15)
        XCTAssertLessThan(try (XCTUnwrap(game.jointPosition(hand, on: "hero")) - b).norm, 0.00001)
    }

    func testAnimatedRetargetCanReachWhileItsOtherSideKeepsPlaying() throws {
        let game = try scene()
        try game.register(SceneAsset(kind: "model", path: "Atlas.gltf"), as: "atlas", assetRoot: folder)
        var actor = Entity(id: "atlas", mesh: "atlas", position: .zero)
        actor.retarget = Retarget(source: "courier", clip: "Wave")
        try game.upsert(actor)
        let goal = try XCTUnwrap(game.jointPosition("upper_arm.R", on: "atlas")) + D3(-0.1, -0.33, 0.2)
        let track = ReachTrack(root: "upper_arm.R", joint: "forearm.R", end: "hand.R", target: goal,
                               keys: [ReachKey(tick: 0, weight: 1)])
        let clip = AnimationKey(tick: 0, clip: "Wave")
        let shot = Cutscene(duration: 100, cameras: [camera], clips: ["atlas": [clip]], reaches: ["atlas": [track]])
        try game.setCutscene(shot, named: "cue")
        try game.playCutscene("cue")
        let other = game.jointPosition("hand.L", on: "atlas")
        for tick in [0, 15, 45] {
            try game.seekCutscene(to: tick)
            XCTAssertLessThan(try (XCTUnwrap(game.jointPosition("hand.R", on: "atlas")) - goal).norm, 0.00001)
        }
        XCTAssertNotEqual(game.jointPosition("hand.L", on: "atlas"), other)
    }

    func testBothArmsLayerOverGroundingAndCutKeysHoldUntilTheExactTick() throws {
        let game = try scene()
        for side in [-1.0, 1.0] {
            try game.upsert(Entity(id: side < 0 ? "left" : "right",
                                   position: D3(2 * side, side < 0 ? -0.5 : -0.32, 0),
                                   scale: V3(4, 1, 10), solid: true))
        }
        try game.setAvatar(PlayerAvatar(entity: "hero", idle: "Wave", walk: "Stride",
                                        leftFoot: "mixamorig:LeftFoot", rightFoot: "mixamorig:RightFoot", groundFeet: true))
        game.setView(.thirdPerson, at: D3(0, 0.18, 0))
        let contact = try XCTUnwrap(game.jointPosition("mixamorig:LeftFoot", on: "hero"))
        let other = try XCTUnwrap(game.jointPosition("mixamorig:RightFoot", on: "hero"))
        XCTAssertEqual(abs(contact.y - other.y), 0.18, accuracy: 0.00001)
        let original = game.jointPosition(hand, on: "hero")
        let keys = [ReachKey(tick: 0, weight: 0, interpolation: .cut), ReachKey(tick: 20, weight: 1)]
        var right = reach(target: D3(-0.47, 1.21, 0.26))
        right.keys = keys
        let left = ReachTrack(root: "mixamorig:LeftArm", joint: "mixamorig:LeftForeArm",
                              end: "mixamorig:LeftHand", target: D3(0.48, 1.27, 0.25), keys: keys)
        try game.setCutscene(Cutscene(duration: 60, cameras: [camera], reaches: ["hero": [right, left]]), named: "brace")
        try game.playCutscene("brace", at: 19)
        XCTAssertEqual(game.jointPosition(hand, on: "hero"), original)
        try game.seekCutscene(to: 20)
        for track in [left, right] {
            let actual = try XCTUnwrap(game.jointPosition(track.end, on: "hero"))
            XCTAssertLessThan(try (actual - XCTUnwrap(track.target)).norm, 0.00001)
        }
        XCTAssertEqual(game.jointPosition("mixamorig:LeftFoot", on: "hero"), contact)
        XCTAssertEqual(game.jointPosition("mixamorig:RightFoot", on: "hero"), other)
    }

    func testValidationReplacementAndRenamingKeepAllReferencesConsistent() throws {
        let game = try scene()
        try game.upsert(Entity(id: "station", position: .zero))
        try game.upsert(Entity(id: "target", position: D3(-0.5, 1.24, 0.2), parent: "station"))
        let track = reach(anchor: "target")
        let shot = Cutscene(duration: 60, cameras: [camera], reaches: ["hero": [track]])
        try game.setCutscene(shot, named: "hold")
        XCTAssertFalse(game.remove("station"))
        XCTAssertFalse(game.remove("hero"))
        XCTAssertThrowsError(try game.upsert(Entity(id: "hero", position: .zero)))
        XCTAssertThrowsError(try game.register(SceneAsset(kind: "model", path: "Atlas.gltf"), as: "courier", assetRoot: folder))
        func invalid(_ change: (inout ReachTrack) -> Void) {
            var bad = track
            change(&bad)
            let candidate = Cutscene(duration: 60, cameras: [camera], reaches: ["hero": [bad]])
            XCTAssertThrowsError(try game.setCutscene(candidate, named: "hold"))
            XCTAssertEqual(game.cutscenes["hold"], shot)
        }
        invalid { $0.anchor = nil }
        invalid { $0.anchor = "absent" }
        invalid { $0.pole = D3(.infinity, 0, 0) }
        invalid { $0.end = "mixamorig:LeftHand" }
        invalid { $0.keys[0].weight = 1.1 }
        invalid { $0.keys[0].tick = 1 }
        invalid { $0.keys.append(ReachKey(tick: 0, weight: 0)) }
        invalid { $0.keys.append(ReachKey(tick: 61, weight: 0)) }
        try game.upsert(Entity(id: "newHero", mesh: "courier", position: .zero))
        try game.upsert(Entity(id: "handle", position: D3(-0.4, 1.2, 0.15)))
        let renamed = shot.renamingActor("hero", to: "newHero").renamingActor("target", to: "handle")
        try game.setCutscene(renamed, named: "hold")
        XCTAssertTrue(game.remove("station"))
        XCTAssertTrue(game.remove("hero"))
        XCTAssertFalse(game.remove("handle"))
        try game.playCutscene("hold")
        let wrist = try XCTUnwrap(game.jointPosition(hand, on: "newHero"))
        XCTAssertLessThan((wrist - D3(-0.4, 1.2, 0.15)).norm, 0.00001)
    }
}
