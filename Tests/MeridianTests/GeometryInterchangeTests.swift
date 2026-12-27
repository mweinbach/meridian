import Foundation
import XCTest
@testable import Meridian

final class GeometryInterchangeTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    // Fixtures are outside the SwiftPM test target. Decode the original binary
    // bytes without relying on a checkout filter, DCC install or network call.
    private func fixture(_ name: String) throws -> URL {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = folder.appendingPathComponent("Fixtures/Interchange/" + name + ".base64")
        let file = root.appendingPathComponent(name)
        let encoded = try Data(contentsOf: source)
        let bytes = try XCTUnwrap(Data(base64Encoded: encoded, options: .ignoreUnknownCharacters))
        try bytes.write(to: file)
        return file
    }

    func testMayaBinarySkinTakeAndMeterSampling() throws {
        let url = try fixture("maya_game_sausage_7500_binary_wiggle.fbx")
        let game = Game(terrain: false)
        let report = try game.importFBX(from: url, assetRoot: root, name: "Actor", clip: "wiggle")
        XCTAssertEqual(report.clips, ["wiggle"])
        XCTAssertTrue(report.joints.contains("joint2"))
        XCTAssertEqual(report.triangles, 44)
        let model = try XCTUnwrap(game.model(report.model))
        XCTAssertFalse(model.skinnedPartIndices.isEmpty)
        XCTAssertEqual(model.animationDurations["wiggle"] ?? 0, 19.0 / 24, accuracy: 0.002)
        // Frame 10 in the independent Maya/ufbx OBJ reference. The take
        // starts at frame 1, and the source geometry is in centimetres.
        let posed = model.parts(animation: "wiggle", time: 9.0 / 24).flatMap(\.mesh.vertices)
        let expected = V3(-0.466914, -0.179786, 0.5) * 0.01
        XCTAssertLessThan(try XCTUnwrap(posed.map { length($0.position - expected) }.min()), 0.00005)
        let later = model.parts(animation: "wiggle", time: 17.0 / 24).flatMap(\.mesh.vertices)
        XCTAssertGreaterThan(zip(posed, later).map { length($0.position - $1.position) }.max() ?? 0, 0.001)
        let exported = try game.exportAnimatedFBX(root: "Actor")
        XCTAssertEqual(exported.takes, ["wiggle"])
        let rig = root.appendingPathComponent("rig.fbx")
        try exported.data.write(to: rig)
        let second = Game(terrain: false)
        let roundtrip = try second.importFBX(from: rig, assetRoot: root, name: "Copy")
        let copy = try XCTUnwrap(second.model(roundtrip.model))
        XCTAssertEqual(roundtrip.clips, report.clips)
        XCTAssertEqual(roundtrip.triangles, report.triangles)
        XCTAssertEqual(Set(roundtrip.joints), Set(report.joints))
        XCTAssertEqual(copy.skinnedPartIndices, model.skinnedPartIndices)
        func distance(_ parts: [Model.Part], _ source: [Vertex]) throws -> Float {
            let vertices = parts.flatMap(\.mesh.vertices)
            XCTAssertEqual(vertices.count, source.count)
            return try XCTUnwrap(zip(vertices, source).map { length($0.position - $1.position) }.max())
        }
        XCTAssertLessThan(try distance(copy.parts, model.parts.flatMap(\.mesh.vertices)), 0.00005)
        let check = copy.parts(animation: "wiggle", time: 9.0 / 24)
        XCTAssertLessThan(try distance(check, posed), 0.0002)
        XCTAssertGreaterThan(try distance(check, later), 0.001)
        var token = Entity(id: "Token", position: D3(0, 0.01, 0), parent: "Actor")
        token.joint = "joint2"
        try game.upsert(token)
        let attached = try game.exportAnimatedFBX(root: "Actor", clip: "wiggle")
        let decoded = try Model(data: FBXImport.convert(attached.data).0, baseURL: root)
        let scene = try XCTUnwrap(decoded.scene)
        let tokenNode = try XCTUnwrap(scene.nodeNames.firstIndex(of: "Token"))
        let prop = try XCTUnwrap(scene.exportNodes.first { $0.node == tokenNode })
        XCTAssertEqual(scene.nodeNames[prop.parent], "joint2")
        game.remove("Token")
        try FileManager.default.removeItem(at: url)
        let restored = Game(terrain: false)
        try restored.load(game.save(), assetRoot: root)
        let saved = try XCTUnwrap(restored.model(report.model))
        XCTAssertEqual(saved.jointNames, model.jointNames)
        XCTAssertEqual(saved.animations, model.animations)
        XCTAssertEqual(restored.entities["Actor"]?.clips?.first?.clip, "wiggle")
    }

    func testFBXHandwrittenSparseShapeRestAndMotion() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let file = folder.appendingPathComponent("Fixtures/Interchange/smile.fbx")
        let game = Game(terrain: false)
        let report = try game.importFBX(from: file, assetRoot: root, name: "Face")
        XCTAssertEqual(Set(report.clips), ["Speak", "Quiet"])
        XCTAssertEqual(report.durations["Quiet"] ?? 0, 0.5, accuracy: 1e-5)
        func inspect(_ model: Model, x: Float) throws {
            XCTAssertTrue(model.scene?.nodeNames.contains("Handle") == true)
            XCTAssertTrue(model.scene?.morphNames.contains(["Smile"]) == true)
            func corner(_ parts: [Model.Part]) throws -> V3 {
                try XCTUnwrap(parts.first?.mesh.vertices.map(\.position).max { $0.x < $1.x })
            }
            let bind = try corner(model.parts)
            XCTAssertEqual(bind.x, x, accuracy: 1e-4)
            XCTAssertEqual(bind.y, 1.5, accuracy: 1e-4)
            XCTAssertEqual(try corner(model.parts(animation: "Speak", time: 0)).y, 1, accuracy: 1e-4)
            XCTAssertEqual(try corner(model.parts(animation: "Speak", time: 0.5)).y, 2, accuracy: 1e-4)
            XCTAssertEqual(try corner(model.parts(animation: "Speak", time: 0.75)).y, 2.5, accuracy: 1e-4)
        }
        try inspect(XCTUnwrap(game.model(report.model)), x: 4)
        let library = try game.exportAnimatedFBX(root: "Face", stride: 12)
        XCTAssertEqual(library.takes, ["Quiet", "Speak"])
        let actor = try Model(data: FBXImport.convert(library.data).0, baseURL: root)
        try inspect(actor, x: 4)
        let relaxed = actor.parts(animation: "Quiet", time: 0.125)
        let peak = try XCTUnwrap(relaxed.first?.mesh.vertices.map(\.position).max { $0.x < $1.x })
        XCTAssertEqual(peak.y, 2.5, accuracy: 1e-4)
        var face = try XCTUnwrap(game.entities["Face"])
        face.position = D3(7, 0, 0)
        try game.upsert(face)
        let bake = try game.exportAnimatedFBX(root: "Face", stride: 7, clip: "Speak")
        XCTAssertEqual(bake.takes, ["Speak"])
        XCTAssertEqual(bake.samples, 10)
        let copy = try Model(data: FBXImport.convert(bake.data).0, baseURL: root)
        try inspect(copy, x: 11)
        XCTAssertThrowsError(try game.exportAnimatedFBX(root: "Face", clip: "Typo"))
        XCTAssertThrowsError(try game.exportAnimatedFBX(ticks: 60, clip: "Speak"))
    }

    func testFBXStaticSnapshotRoundTripAndNoOverwrite() throws {
        let game = Game(terrain: false)
        let scale = V3(2, 3, 4)
        try game.upsert(Entity(id: "Box", position: D3(1, 2, 3), scale: scale, color: V3(0.4, 0.3, 0.7)))
        let file = root.appendingPathComponent("box.fbx")
        try game.exportFBX(root: "Box").write(to: file)
        let imported = Game(terrain: false)
        let report = try imported.importFBX(from: file, assetRoot: root, name: "Result")
        XCTAssertEqual(report.triangles, 12)
        let model = try XCTUnwrap(imported.model(report.model))
        let part = try XCTUnwrap(model.parts.first)
        XCTAssertEqual(part.mesh.bounds.low.x, 0, accuracy: 0.0001)
        XCTAssertEqual(part.mesh.bounds.high.y, 3.5, accuracy: 0.0001)
        XCTAssertEqual(part.mesh.bounds.high.z, 5, accuracy: 0.0001)
        XCTAssertEqual(part.material.color.x, 0.4, accuracy: 0.001)
        let before = try imported.save()
        XCTAssertThrowsError(try imported.importFBX(from: file, assetRoot: root, name: "Result"))
        XCTAssertThrowsError(try imported.importFBX(from: file, assetRoot: root, name: "Other", clip: "Unknown"))
        XCTAssertEqual(try imported.save(), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("models/Other/Model.glb").path))
    }

    func testAnimatedFBXChildPlacementAndPortableTexture() throws {
        let game = Game(terrain: false)
        let image = try Texture2D(width: 2, height: 2, pixels: [V4(1, 0.2, 0.1, 1), V4(0.3, 0.7, 0.2, 1),
                                                              V4(0.5, 0.6, 0.3, 1), V4(0.2, 0.1, 1, 1)])
        game.register(texture: image, as: "Linen")
        let mount = Entity(id: "Frame", position: D3(2, 5, 0))
        try game.upsert(mount)
        var lamp = Entity(id: "Pendant", position: D3(1.5, 0, 0), parent: "Frame")
        lamp.texture = "Linen"
        try game.upsert(lamp)
        let legacy = try game.exportFBX(root: "Pendant")
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("Video::"))
        let bake = try game.exportAnimatedFBX(root: "Frame", ticks: 10, stride: 4)
        XCTAssertEqual(bake.samples, 4)
        let text = String(decoding: bake.data, as: UTF8.self)
        XCTAssertTrue(text.contains("RelativeFilename:"))
        XCTAssertTrue(text.contains("DiffuseColor"))
        let url = root.appendingPathComponent("linen.fbx")
        try bake.data.write(to: url)
        let edited = Game(terrain: false)
        let report = try edited.importFBX(from: url, assetRoot: root, name: "Fixture")
        XCTAssertEqual(report.clips, ["Scene"])
        XCTAssertFalse(report.warnings.contains { $0.contains("External") })
        try FileManager.default.removeItem(at: url)
        let loaded = try Model(data: Data(contentsOf: root.appendingPathComponent(report.path)), baseURL: root)
        let part = try XCTUnwrap(loaded.parts.first(where: { $0.nodeName == "Pendant_0" }))
        XCTAssertNotNil(part.material.albedo)
        XCTAssertEqual(part.mesh.bounds.low.x, 3, accuracy: 1e-4)
        XCTAssertEqual(part.mesh.bounds.low.y, 4.5, accuracy: 1e-4)
        let scene = try XCTUnwrap(loaded.scene)
        let child = try XCTUnwrap(scene.nodeNames.firstIndex(of: "Pendant"))
        let entry = try XCTUnwrap(scene.exportNodes.first(where: { $0.node == child }))
        XCTAssertEqual(scene.nodeNames[entry.parent], "Frame")
    }

    func testASCIIAxisUnitsAndHierarchy() throws {
        let source = """
        ; FBX 7.4.0 project file
        FBXHeaderExtension:  {
            FBXVersion: 7400
        }
        GlobalSettings:  {
            Version: 1000
            Properties70:  {
                P: "UpAxis", "int", "Integer", "",2
                P: "UpAxisSign", "int", "Integer", "",1
                P: "FrontAxis", "int", "Integer", "",1
                P: "FrontAxisSign", "int", "Integer", "",-1
                P: "CoordAxis", "int", "Integer", "",0
                P: "CoordAxisSign", "int", "Integer", "",1
                P: "UnitScaleFactor", "double", "Number", "",1
            }
        }
        Objects: {
            Geometry: 1, "Geometry::Tile", "Mesh" {
                Vertices: *9 { a: 0,0,0,100,0,0,0,0,100 }
                PolygonVertexIndex: *3 { a: 0,1,-3 }
            }
            Model: 2, "Model::Tile", "Mesh" {
                Properties70: {
                    P: "Lcl Translation", "Lcl Translation", "", "A",100,0,0
                }
            }
            Model: 3, "Model::Root", "Null" {
                Properties70: {
                    P: "Lcl Translation", "Lcl Translation", "", "A",0,0,200
                }
            }
        }
        Connections: {
            C: "OO",1,2
            C: "OO",2,3
            C: "OO",3,0
        }
        """
        let (data, _) = try FBXImport.convert(Data(source.utf8))
        let model = try Model(data: data, baseURL: root)
        let mesh = try XCTUnwrap(model.parts.first?.mesh)
        XCTAssertEqual(mesh.indexCount, 3)
        XCTAssertEqual(mesh.bounds.low.x, 1, accuracy: 1e-5)
        XCTAssertEqual(mesh.bounds.high.x, 2, accuracy: 1e-5)
        XCTAssertEqual(mesh.bounds.low.y, 2, accuracy: 1e-5)
        XCTAssertEqual(mesh.bounds.high.y, 3, accuracy: 1e-5)
        XCTAssertEqual(mesh.bounds.high.z, 0, accuracy: 1e-5)
    }

    func testOfficialOgawaFixture() throws {
        let file = try fixture("cloth.abc")
        let source = try Data(contentsOf: file)
        let model = try Model(data: source, baseURL: root)
        let part = try XCTUnwrap(model.parts.first { $0.nodeName == "/cloth/clothShape" })
        XCTAssertGreaterThan(part.mesh.indexCount, 0)
        XCTAssertTrue(part.mesh.vertices.allSatisfy { dot($0.position, $0.position).isFinite })
        XCTAssertTrue(part.mesh.vertices.contains { $0.uv != .zero })
        XCTAssertFalse(try XCTUnwrap(model.alembic).warnings.isEmpty)
    }

    func testAnimatedAlembicFromSequenceUsesRealClockAndHoldsLastSample() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "Plate", position: D3(2, 0, 1)))
        var cue = Cutscene(duration: 62, cameras: [CameraKey(tick: 0, position: D3(0, 3, 6))])
        cue.tracks = [PropertyTrack(target: .entity("Plate"), path: "position",
                                    keys: [(0, [2, 0, 1]), (60, [2, 3, 1])], interpolation: .linear)]
        try game.setCutscene(cue, named: "Lift")
        let live = try game.save()
        let cache = try game.exportAlembic(root: "Plate", ticks: 60, stride: 40, sequence: "Lift")
        XCTAssertEqual(cache.samples, 3)
        XCTAssertEqual(cache.seconds, 1)
        let shot = try game.exportAnimatedFBX(root: "Plate", ticks: 60, stride: 40, sequence: "Lift")
        XCTAssertEqual(shot.samples, 3)
        XCTAssertEqual(shot.takes, ["Lift"])
        let rigid = try Model(data: FBXImport.convert(shot.data).0, baseURL: root)
        let rest = try XCTUnwrap(rigid.parts.first?.mesh.vertices.first)
        let middle = try XCTUnwrap(rigid.parts(animation: "Lift", time: 0.5).first?.mesh.vertices.first)
        XCTAssertEqual(middle.position.y - rest.position.y, 1.5, accuracy: 1e-4)
        XCTAssertEqual(try game.save(), live)
        XCTAssertTrue(cache.data.starts(with: "Ogawa".utf8))
        let file = root.appendingPathComponent("animated.abc")
        try cache.data.write(to: file)
        let scene = Game(terrain: false)
        let report = try scene.importAlembic(from: file, assetRoot: root, name: "Baked")
        XCTAssertEqual(report.clips, ["Alembic"])
        XCTAssertEqual(report.durations["Alembic"], 1)
        let cacheModel = try XCTUnwrap(scene.model(report.model))
        let part = try XCTUnwrap(cacheModel.parts.first)
        XCTAssertEqual(part.mesh.indexCount, 36)
        let v0 = try XCTUnwrap(part.mesh.vertices.first)
        let halfway = try XCTUnwrap(cacheModel.parts(animation: "Alembic", time: 0.5).first?.mesh.vertices.first)
        XCTAssertEqual(halfway.position.y - v0.position.y, 1.5, accuracy: 1e-4)
        let looped = try XCTUnwrap(cacheModel.parts(animation: "Alembic", time: 1.5).first?.mesh.vertices.first)
        XCTAssertEqual(looped.position.y, halfway.position.y, accuracy: 1e-4)
        let actor = try XCTUnwrap(scene.entities["Baked"])
        let presented = try XCTUnwrap(scene.draws(for: actor, eye: .zero).first)
        scene.step(ticks: 120)
        let last = try XCTUnwrap(scene.draws(for: actor, eye: .zero).first)
        XCTAssertEqual(last.mesh.vertices[0].position.y - presented.mesh.vertices[0].position.y, 3, accuracy: 1e-4)
        let baked = try scene.exportAlembic(root: "Baked")
        XCTAssertEqual(baked.samples, 1)
        let still = try Model(data: baked.data, baseURL: root)
        XCTAssertTrue(still.animations.isEmpty)
        XCTAssertEqual(still.parts[0].mesh.vertices[0].position.y, last.mesh.vertices[0].position.y, accuracy: 1e-4)
        let reloaded = Game(terrain: false)
        try reloaded.load(scene.save(), assetRoot: root)
        XCTAssertEqual(reloaded.model(report.model)?.animations, report.clips)
    }

    func testRejectedInputsDoNotPublishAssets() throws {
        let game = Game(terrain: false)
        try game.upsert(Entity(id: "Box", position: D3.zero))
        let fbx = root.appendingPathComponent("bad.fbx"), abc = root.appendingPathComponent("bad.abc")
        try Data("not an FBX".utf8).write(to: fbx)
        XCTAssertThrowsError(try game.importFBX(from: fbx, assetRoot: root, name: "Broken"))
        try Data([137, 72, 68, 70]).write(to: abc)
        XCTAssertThrowsError(try game.importAlembic(from: abc, assetRoot: root, name: "Broken"))
        let cache = try game.exportAlembic()
        try Data(cache.data.dropLast()).write(to: abc)
        XCTAssertThrowsError(try game.importAlembic(from: abc, assetRoot: root, name: "Broken"))
        XCTAssertThrowsError(try game.exportAlembic(ticks: -1))
        XCTAssertThrowsError(try game.exportAlembic(stride: 0))
        XCTAssertThrowsError(try game.exportAlembic(root: "Missing"))
        XCTAssertThrowsError(try game.exportFBX(root: "Missing"))
        XCTAssertNil(game.entities["Broken"])
        XCTAssertTrue(game.meridianAssets.isEmpty)
    }
}
