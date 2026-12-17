import Foundation
import XCTest
@testable import Meridian

final class RetargetTests: XCTestCase {
    private typealias Object = [String: Any]

    // Three probe vertices in the tip joint's coordinates. The source's twist
    // is on a non-joint helper, not the joint to which the vertices are bound.
    // The target is unanimated, twice the span, with a quarter-turn parent
    // basis and the opposite turn baked into the tip's rest matrix.
    private func rig(target: Bool, names: [String]) throws -> Model {
        var bytes = Data(), views: [Object] = [], accessors: [Object] = []
        func store(_ data: Data, _ type: String, component: Int = 5126) -> Int {
            views.append(["buffer": 0, "byteOffset": bytes.count, "byteLength": data.count])
            bytes += data
            accessors.append(["bufferView": views.count - 1, "type": type, "count": 3, "componentType": component])
            return accessors.count - 1
        }
        func floats(_ values: [Float], _ type: String) -> Int {
            store(values.withUnsafeBytes { Data($0) }, type)
        }
        let attributes = ["POSITION": floats([0,0,0, 0,1,0, 1,0,0], "VEC3"),
                          "JOINTS_0": store(Data([0,0,0,0, 0,0,0,0, 0,0,0,0]), "VEC4", component: 5121),
                          "WEIGHTS_0": floats([1,0,0,0, 1,0,0,0, 1,0,0,0], "VEC4")]
        var root: Object = ["name": names[0], "children": [2]], tip: Object = ["name": names[1]]
        if target {
            root["matrix"] = [0,2,0,0, -2,0,0,0, 0,0,2,0, 0,3,0,1]
            tip["matrix"] = [0,-1,0,0, 1,0,0,0, 0,0,1,0, 1,0,0,1]
        } else {
            root["translation"] = [0,1,0]
            tip["translation"] = [0,1,0]
        }
        let nodes: [Object] = [["mesh": 0, "skin": 0], root, ["children": [3]], tip, ["mesh": 1]]
        let meshes: [Object] = [["primitives": [["attributes": attributes]]],
                                ["primitives": [["attributes": ["POSITION": attributes["POSITION"]!]]]]]
        var json: Object = ["asset": ["version": "2.0"], "nodes": nodes, "meshes": meshes,
                            "skins": [["joints": [3,1]]]]
        if !target {
            let time = floats([0,1,2], "SCALAR"), s = Float(0.5).squareRoot()
            let x = floats([0,0,0,1, s,0,0,s, 0,0,0,1], "VEC4")
            let z = floats([0,0,0,1, 0,0,s,s, 0,0,0,1], "VEC4")
            let translation = floats([0,1,0, 1,1,0, 2,1,0], "VEC3")
            let bob = floats([0,1,0, 0,1.5,0, 0,1,0], "VEC3")
            func clip(_ name: String, tracks: [(Int, String, Int)]) -> Object {
                let samplers = tracks.map { ["input": time, "output": $0.2] }
                let channels: [Object] = tracks.enumerated().map { i, track in
                    ["sampler": i, "target": ["node": track.0, "path": track.1] as Object]
                }
                return ["name": name, "samplers": samplers, "channels": channels]
            }
            json["animations"] = [clip("Bend", tracks: [(2,"rotation",x), (1,"translation",translation)]),
                                  clip("Both", tracks: [(2,"rotation",x), (1,"rotation",z)]),
                                  clip("Prop", tracks: [(4,"rotation",x)]),
                                  clip("Bob", tracks: [(1,"translation",bob)])]
        }
        json["buffers"] = [["byteLength": bytes.count, "uri": "data:application/octet-stream;base64," + bytes.base64EncodedString()] as Object]
        json["bufferViews"] = views
        json["accessors"] = accessors
        return try Model(data: JSONSerialization.data(withJSONObject: json), baseURL: FileManager.default.temporaryDirectory)
    }

    func testDifferentBasisHelperMotionAndRootScaling() throws {
        let source = try rig(target: false, names: ["mixamorig:Hips", "mixamorig:LeftArm"])
        let target = try rig(target: true, names: ["Pelvis", "upper_arm.L"])
        let data = Data(#"{"source":"actor","clip":"Bend"}"#.utf8)
        var binding = try JSONDecoder().decode(Retarget.self, from: data)
        try target.validateRetarget(binding, from: source)
        let fixed = target.parts(retarget: binding, from: source, time: 1)
        XCTAssertTrue(fixed[1].mesh === target.parts[1].mesh)
        XCTAssertLessThan(length(fixed[0].mesh.vertices[0].position - V3(0,5,0)), 1e-5)
        XCTAssertLessThan(length(fixed[0].mesh.vertices[1].position - V3(0,5,2)), 1e-5)
        binding.rootMotion = true
        let moving = target.parts(retarget: binding, from: source, time: -1)[0].mesh.vertices
        XCTAssertLessThan(length(moving[0].position - V3(2,5,0)), 1e-5)
        XCTAssertLessThan(length(moving[1].position - V3(2,5,2)), 1e-5)
        binding.weight = 0.5
        let half = target.parts(retarget: binding, from: source, time: 3)[0].mesh.vertices
        let d = Float(2).squareRoot()
        XCTAssertLessThan(length(half[1].position - V3(1,5+d,d)), 1e-5)
        XCTAssertEqual(length(half[1].position - half[0].position), 2, accuracy: 1e-5)
        binding.weight = 0
        XCTAssertTrue(target.parts(retarget: binding, from: source, time: 1)[0].mesh === target.parts[0].mesh)
    }

    func testWithoutRootMotionTheHipsKeepTheirBob() throws {
        let source = try rig(target: false, names: ["mixamorig:Hips", "mixamorig:LeftArm"])
        let target = try rig(target: true, names: ["Pelvis", "upper_arm.L"])
        var binding = Retarget(source: "actor", clip: "Bob")
        let still = target.parts(retarget: binding, from: source, time: 1)[0].mesh.vertices
        binding.rootMotion = true
        let moving = target.parts(retarget: binding, from: source, time: 1)[0].mesh.vertices
        // Only travel is dropped: a cycle that bobs keeps its planted feet on the ground.
        XCTAssertLessThan(length(still[0].position - moving[0].position), 1e-5)
        XCTAssertGreaterThan(abs(still[0].position.y - 5), 0.5)
    }

    func testParentMotionComposesExactlyOnceAcrossExplicitMapping() throws {
        let source = try rig(target: false, names: ["Base", "Tip"])
        let target = try rig(target: true, names: ["Pivot", "Marker"])
        var binding = Retarget(source: "actor", clip: "Both")
        XCTAssertThrowsError(try target.validateRetarget(binding, from: source))
        binding.bones = ["Base": "Pivot", "Tip": "Marker"]
        try target.validateRetarget(binding, from: source)
        let pose = target.parts(retarget: binding, from: source, time: 1)[0].mesh.vertices
        XCTAssertLessThan(length(pose[0].position - V3(-2,3,0)), 1e-5)
        XCTAssertLessThan(length(pose[1].position - V3(-2,3,2)), 1e-5)
        XCTAssertLessThan(length(pose[2].position - V3(-2,5,0)), 1e-5)
        binding.clip = "Prop"
        XCTAssertThrowsError(try target.validateRetarget(binding, from: source))
        binding.clip = "Both"
        for invalid in [["Base": "Marker", "Tip": "Pivot"], ["Base": "Pivot", "Tip": "Pivot"],
                        ["Base": "Missing"], ["Missing": "Marker"]] {
            binding.bones = invalid
            XCTAssertThrowsError(try target.validateRetarget(binding, from: source))
            XCTAssertTrue(target.parts(retarget: binding, from: source, time: 1)[0].mesh === target.parts[0].mesh)
        }
    }

    func testCourierWaveAndStrideOnAtlasSkin() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/Models")
        func load(_ name: String) throws -> Model {
            try Model(data: Data(contentsOf: root.appendingPathComponent(name)), baseURL: root)
        }
        let courier = try load("Courier.gltf"), atlas = try load("Atlas.gltf")
        var binding = Retarget(source: "courier", clip: "Wave")
        try atlas.validateRetarget(binding, from: courier)
        let wave = atlas.parts(retarget: binding, from: courier, time: 0.8)
        func reach(_ parts: [Model.Part]) throws -> Float {
            try XCTUnwrap(parts.flatMap { $0.mesh.vertices.map(\.position.x) }.min())
        }
        XCTAssertLessThan(try reach(wave), try reach(atlas.parts) - 0.12)
        binding.clip = "Stride"
        let standing = atlas.parts(retarget: binding, from: courier, time: 0.6)
        binding.rootMotion = true
        let walking = atlas.parts(retarget: binding, from: courier, time: 0.6)
        let motion = walking[0].mesh.vertices[0].position - standing[0].mesh.vertices[0].position
        XCTAssertGreaterThan(motion.z, 0.6)
        for (a, b) in zip(walking, standing) {
            let error = zip(a.mesh.vertices, b.mesh.vertices).map { length($0.position - $1.position - motion) }.max()
            XCTAssertLessThan(try XCTUnwrap(error), 1e-5)
        }
    }

    func testWearableTracksModelSpaceSkinOnBothRigs() throws {
        let source = try rig(target: false, names: ["Base", "Tip"])
        let target = try rig(target: true, names: ["Base", "Tip"])
        let binding = Retarget(source: "actor", clip: "Bend", weight: 0.65, rootMotion: true)
        let native = try XCTUnwrap(source.jointDelta("Tip", animation: "Both", retarget: nil, source: nil, time: 1))
        let transferred = try XCTUnwrap(target.jointDelta("Tip", animation: nil, retarget: binding, source: source, time: 1))
        let a = source.parts(animation: "Both", time: 1)[0].mesh
        let b = target.parts(retarget: binding, from: source, time: 1)[0].mesh
        for i in a.vertices.indices {
            let nativePoint = native.point(source.parts[0].mesh.vertices[i].position)
            let targetPoint = transferred.point(target.parts[0].mesh.vertices[i].position)
            XCTAssertLessThan(length(nativePoint - a.vertices[i].position), 1e-5)
            XCTAssertLessThan(length(targetPoint - b.vertices[i].position), 1e-5)
        }
        XCTAssertEqual(target.jointDelta("Tip", animation: nil, retarget: nil, source: nil, time: 0), .identity)
        XCTAssertNil(target.jointDelta("Missing", animation: nil, retarget: binding, source: source, time: 1))
        XCTAssertNil(target.jointDelta("Tip", animation: nil, retarget: binding, source: nil, time: 1))
        XCTAssertNil(source.jointDelta("Tip", animation: "Missing", retarget: nil, source: nil, time: 1))
    }

    func testCrossfadeKeepsSkinnedVertexAndJointAttachmentTogetherOnBothRigs() throws {
        for transferred in [false, true] {
            let source = try rig(target: false, names: ["Base", "Tip"])
            let model = transferred ? try rig(target: true, names: ["Base", "Tip"]) : source
            let game = Game(terrain: false)
            game.register(model: source, as: "source")
            game.register(model: model, as: "actor")
            var actor = Entity(id: "A", mesh: "actor", position: D3(0, 0, -10))
            if transferred { actor.retarget = Retarget(source: "source", clip: "Bend", rootMotion: true) }
            else { actor.animation = "Bend" }
            try game.upsert(actor)
            let rest = model.parts[0].mesh.vertices[1].position
            var marker = Entity(id: "prop", position: D3(rest), parent: actor.id)
            marker.joint = "Tip"
            try game.upsert(marker)
            game.step(ticks: 45)
            let start = try XCTUnwrap(game.worldEntity("prop"))
            try game.playAnimation("Both", on: "A", fadeTicks: 30, speed: 0, offset: 1)
            XCTAssertEqual(game.worldEntity("prop")?.position, start.position)
            game.step(ticks: 15)
            XCTAssertEqual(game.poseClock.sample(game.entities["A"]!)?.weight, 0.5)
            let draw = try XCTUnwrap(game.scene().allDraws.first)
            let point = draw.transform(draw.mesh.vertices[1].position)
            let prop = try XCTUnwrap(game.worldEntity("prop"))
            XCTAssertLessThan(length(point - V3(prop.position)), 0.00001)
            let state = try game.save()
            game.step(ticks: 15)
            let end = try XCTUnwrap(game.worldEntity("prop"))
            XCTAssertNotEqual(end.position, prop.position)
            try game.load(state)
            game.step(ticks: 15)
            XCTAssertEqual(game.worldEntity("prop"), end)
            XCTAssertThrowsError(try game.playAnimation("bad", on: "A", fadeTicks: 5))
            XCTAssertEqual(game.worldEntity("prop"), end)
        }
    }

    func testShotClipOverridesWorldClockAndNonloopingMotionHoldsLastFrame() throws {
        let source = try rig(target: false, names: ["Base", "Tip"])
        let game = Game(terrain: false)
        game.register(model: source, as: "source")
        try game.upsert(Entity(id: "A", mesh: "source", position: D3(0, 0, -5), animation: "Both"))
        var marker = Entity(id: "marker", position: D3(0, 2, 0), parent: "A")
        marker.joint = "Tip"
        try game.upsert(marker)
        game.step(ticks: 19)
        let gameplay = game.worldEntity("marker")
        let keys = [AnimationKey(tick: 0, clip: "Bend", loop: false)]
        let shot = Cutscene(duration: 240, cameras: [CameraKey(tick: 0, position: .zero)], clips: ["A": keys])
        try game.setCutscene(shot, named: "take")
        try game.playCutscene("take", at: 120)
        let end = try XCTUnwrap(game.presentedEntity("marker"))
        XCTAssertEqual(end.position.x, 2, accuracy: 0.0001)
        try game.seekCutscene(to: 229)
        XCTAssertEqual(game.presentedEntity("marker"), end)
        XCTAssertEqual(game.worldEntity("marker"), gameplay)
        XCTAssertThrowsError(try game.upsert(Entity(id: "A", position: .zero)))
        try game.seekCutscene(to: 0)
        XCTAssertEqual(game.presentedEntity("marker")?.position.x, 0)
        game.stopCutscene()
        XCTAssertEqual(game.presentedEntity("marker"), gameplay)
    }

    func testRigidAnimatedAttachmentRetainsFabricInertia() throws {
        let game = Game(terrain: false)
        game.register(model: try rig(target: false, names: ["Root", "Tip"]), as: "actor")
        try game.upsert(Entity(id: "A", mesh: "actor", position: .zero, animation: "Both"))
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 0.075, height: 0.42, segments: 6), as: "sheet")
        var cloth = Entity(id: "tail", mesh: "sheet", position: D3(0, 2, 0), yaw: 2.135, parent: "A",
                           pitch: 0.127, roll: 0.843)
        cloth.joint = "Tip"
        cloth.cloth = ClothSettings(fabric: FabricSettings(preset: .wool))
        try game.upsert(cloth)
        for _ in 0..<32 {
            game.step()
            XCTAssertEqual(game.presentedEntity("tail")?.scale, V3(repeating: 1))
        }
        let particles = try XCTUnwrap(game.clothMotion["tail"]?.particles)
        let independent = try XCTUnwrap(game.presentedEntity("tail"))
        let last = try XCTUnwrap(game.mesh("sheet")?.vertices.last)
        let anchored = V3(Basis(independent).rotate(D3(last.position)))
        XCTAssertGreaterThan(length(particles.last!.point - anchored), 0.05)
    }
}
