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
        try FileManager.default.removeItem(at: url)
        let restored = Game(terrain: false)
        try restored.load(game.save(), assetRoot: root)
        let saved = try XCTUnwrap(restored.model(report.model))
        XCTAssertEqual(saved.jointNames, model.jointNames)
        XCTAssertEqual(saved.animations, model.animations)
        XCTAssertEqual(restored.entities["Actor"]?.clips?.first?.clip, "wiggle")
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
