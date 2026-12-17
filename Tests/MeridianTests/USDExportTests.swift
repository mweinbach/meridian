import XCTest
@testable import Meridian

final class USDExportTests: XCTestCase {
    private func scene() throws -> Game {
        let game = Game(seed: 3, terrain: false)
        game.register(texture: try Texture2D(width: 2, height: 2, pixels: [V4(1, 0, 0, 1), V4(0, 1, 0, 1), V4(0, 0, 1, 1), V4(1, 1, 1, 1)]), as: "checker")
        try game.setVisualMaterial(VisualMaterial(color: V3(0.8, 0.7, 0.6), roughness: 0.4, texture: "checker"), named: "Painted")
        var crate = Entity(id: "Crate", position: D3(1, 2, 3), scale: V3(2, 1, 1), yaw: 0.4)
        crate.visualMaterial = "Painted"
        try game.upsert(crate)
        var lid = Entity(id: "Crate Lid", mesh: "sphere", position: D3(0, 1, 0), parent: "Crate", pitch: 0.3)
        lid.visualMaterial = "steel"
        lid.light = PointLight(position: D3(0, 1, 0), cone: SpotCone())
        try game.upsert(lid)
        try game.upsert(Entity(id: "Ball", mesh: "sphere", position: D3(4, 5, 0), body: Body(kind: .dynamic)))
        return game
    }

    private func translation(_ value: USDValue?) -> D3? {
        guard let row = value?.items.last?.numbers, row.count == 4 else { return nil }
        return D3(row[0], row[1], row[2])
    }

    func testStaticStageHasHierarchyMaterialsAndLights() throws {
        let game = try scene()
        let package = try game.exportUSD()
        XCTAssertEqual(package.samples, 1)
        let layer = try USDParser.parse(Data(package.layer.utf8))
        XCTAssertEqual(layer.metadata["upAxis"]?.text, "Y")
        XCTAssertEqual(layer.metadata["metersPerUnit"]?.number, 1)
        let crate = try XCTUnwrap(layer.index["/World/Crate"])
        XCTAssertEqual(crate.metadata["customData"], .dictionary(["meridianId": .string("Crate")]))
        let lid = try XCTUnwrap(layer.index["/World/Crate/Crate_Lid"])
        XCTAssertEqual(lid.parent?.path, "/World/Crate")
        XCTAssertEqual(layer.index["/World/Crate/Crate_Lid/Light"]?.type, "SphereLight")
        let mesh = try XCTUnwrap(layer.index["/World/Crate/Geom0"])
        XCTAssertEqual(mesh.type, "Mesh")
        XCTAssertEqual(mesh.relationships["material:binding"], ["/World/Materials/Painted"])
        let points = mesh.attributes["points"]?.value?.items.count ?? 0
        XCTAssertGreaterThan(points, 0)
        XCTAssertEqual(mesh.attributes["normals"]?.value?.items.count, points)
        XCTAssertEqual(mesh.attributes["primvars:st"]?.value?.items.count, points)
        let shader = try XCTUnwrap(layer.index["/World/Materials/Painted/Surface"])
        XCTAssertEqual(shader.attributes["info:id"]?.value?.text, "UsdPreviewSurface")
        XCTAssertEqual(shader.attributes["inputs:roughness"]?.value?.number ?? 0, 0.4, accuracy: 1e-6)
        XCTAssertFalse(shader.attributes["inputs:diffuseColor"]?.connections.isEmpty ?? true)
        XCTAssertEqual(layer.index["/World/Lights/Sun"]?.type, "DistantLight")
        XCTAssertEqual(layer.index["/World/Camera"]?.type, "Camera")
        XCTAssertTrue(package.files.contains { $0.path == "textures/checker.png" })
        // The child matrix is local: the lid sits one metre up in the crate's frame, scaled by 1/2 along x only.
        let local = try XCTUnwrap(lid.attributes["xformOp:transform"]?.value)
        XCTAssertEqual(try XCTUnwrap(translation(local)).y, 1, accuracy: 1e-9)
    }

    func testAnimatedExportSamplesAFork() throws {
        let game = try scene()
        let before = game.entities["Ball"]!.position
        let tick = game.tick
        let package = try game.exportUSD(USDExportOptions(ticks: 30, stride: 4))
        XCTAssertEqual(package.samples, 9)
        XCTAssertEqual(game.tick, tick)
        XCTAssertEqual(game.entities["Ball"]!.position, before)
        let layer = try USDParser.parse(Data(package.layer.utf8))
        XCTAssertEqual(layer.metadata["endTimeCode"]?.number, 30)
        XCTAssertEqual(layer.metadata["framesPerSecond"]?.number, 15)
        let ball = try XCTUnwrap(layer.index["/World/Ball"]?.attributes["xformOp:transform"])
        XCTAssertEqual(ball.samples.map(\.time), [0, 4, 8, 12, 16, 20, 24, 28, 30])
        let heights = ball.samples.compactMap { translation($0.value)?.y }
        XCTAssertEqual(heights.first ?? 0, 5, accuracy: 1e-9)
        XCTAssertLessThan(heights.last!, heights.first! - 0.5)
        XCTAssertTrue(zip(heights, heights.dropFirst()).allSatisfy { $1 < $0 })
        // A static crate stays a single default value.
        XCTAssertNotNil(layer.index["/World/Crate"]?.attributes["xformOp:transform"]?.value)
        XCTAssertEqual(try game.exportUSD(USDExportOptions(ticks: 30, stride: 4)).layer, package.layer)
    }

    func testSequenceDrivesTheCamera() throws {
        let game = try scene()
        try game.setCutscene(Cutscene(duration: 21, cameras: [CameraKey(tick: 0, position: D3(0, 2, 8)), CameraKey(tick: 20, position: D3(6, 2, 8))]), named: "Pan")
        let package = try game.exportUSD(USDExportOptions(sequence: "Pan", stride: 5))
        let layer = try USDParser.parse(Data(package.layer.utf8))
        XCTAssertEqual(layer.metadata["endTimeCode"]?.number, 20)
        let camera = try XCTUnwrap(layer.index["/World/Camera"]?.attributes["xformOp:transform"])
        XCTAssertEqual(camera.samples.count, 5)
        XCTAssertEqual(translation(camera.samples.first?.value)?.x ?? -1, 0, accuracy: 1e-6)
        XCTAssertEqual(translation(camera.samples.last?.value)?.x ?? -1, 6, accuracy: 1e-6)
        XCTAssertNil(game.activeCutscene)
        XCTAssertThrowsError(try game.exportUSD(USDExportOptions(sequence: "Missing")))
    }

    func testSubtreeAndOptionValidation() throws {
        let game = try scene()
        let layer = try USDParser.parse(Data(try game.exportUSD(USDExportOptions(root: "Crate", camera: false, lights: false)).layer.utf8))
        XCTAssertNotNil(layer.index["/World/Crate/Crate_Lid"])
        XCTAssertNil(layer.index["/World/Ball"])
        XCTAssertNil(layer.index["/World/Camera"])
        XCTAssertNil(layer.index["/World/Lights"])
        XCTAssertThrowsError(try game.exportUSD(USDExportOptions(root: "Nope")))
        XCTAssertThrowsError(try game.exportUSD(USDExportOptions(stride: 0)))
        XCTAssertThrowsError(try game.exportUSD(USDExportOptions(ticks: USDExportOptions.maximumTicks + 1)))
    }

    func testUSDZIsAnAlignedStoredArchive() throws {
        let game = try scene()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-usd-\(UUID().uuidString).usdz")
        defer { try? FileManager.default.removeItem(at: url) }
        try game.exportUSD().write(to: url)
        let data = try Data(contentsOf: url)
        let entries = try USDZip.entries(data)
        XCTAssertEqual(entries.first?.name, url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "-", with: "_") + ".usda")
        XCTAssertTrue(entries.contains { $0.name == "textures/checker.png" })
        // Each local header is followed by its data at a 64-byte boundary.
        var offset = 0
        while offset + 30 <= data.count, data[offset] == 0x50, data[offset + 1] == 0x4b, data[offset + 2] == 3 {
            let u16 = { Int(data[offset + $0]) | Int(data[offset + $0 + 1]) << 8 }
            let size = u16(18) | u16(20) << 16
            let start = offset + 30 + u16(26) + u16(28)
            XCTAssertEqual(start % 64, 0)
            offset = start + size
        }
        XCTAssertGreaterThan(offset, 0)
    }

    func testDeformingOptionSamplesPoints() throws {
        let game = Game(seed: 1, terrain: false)
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 1, height: 1, segments: 6), as: "sheet")
        var flag = Entity(id: "Flag", mesh: "sheet", position: D3(0, 3, 0))
        flag.cloth = ClothSettings()
        try game.upsert(flag)
        let plain = try USDParser.parse(Data(try game.exportUSD(USDExportOptions(ticks: 6, stride: 3)).layer.utf8))
        let deforming = try USDParser.parse(Data(try game.exportUSD(USDExportOptions(ticks: 6, stride: 3, deforming: true)).layer.utf8))
        XCTAssertTrue(plain.index["/World/Flag/Geom0"]?.attributes["points"]?.samples.isEmpty ?? false)
        XCTAssertGreaterThan(deforming.index["/World/Flag/Geom0"]?.attributes["points"]?.samples.count ?? 0, 1)
    }

    /// Cloth bodies, ropes and soft bodies move their points without moving their entity.
    func testDeformingOptionSamplesDeformables() throws {
        let game = Game(seed: 1, terrain: false)
        try game.modelShape(ShapeRecipe(kind: "plane", radius: 1, height: 1, segments: 6), as: "sheet")
        for (id, kind, x) in [("Sheet", Deformable.Kind.cloth, 0.0), ("Jelly", .soft, 4), ("Cable", .rope, 8)] {
            var e = Entity(id: id, mesh: kind == .cloth ? "sheet" : "cube", position: D3(x, 3, 0))
            e.deformable = Deformable(kind: kind)
            if kind == .rope { e.deformable?.rope = DeformableRope(points: [D3(0, 0, 0), D3(1, 0, 0)], segments: 10) }
            try game.upsert(e)
        }
        let stage = try USDParser.parse(Data(try game.exportUSD(USDExportOptions(ticks: 30, stride: 10, deforming: true)).layer.utf8))
        for id in ["Sheet", "Jelly", "Cable"] {
            let points = try XCTUnwrap(stage.index["/World/\(id)/Geom0"]?.attributes["points"], id)
            XCTAssertEqual(points.samples.count, 4, id)
            let heights = points.samples.map { s in s.value.items.compactMap(\.v3).map(\.y).min() ?? 0 }
            XCTAssertLessThan(heights.last ?? 0, (heights.first ?? 0) - 0.1, "\(id) falls")
        }
    }

    func testARolledViewComesBack() throws {
        let game = Game(seed: 1, terrain: false)
        try game.upsert(Entity(id: "Post", position: D3(0, 1, 0)))
        game.camera = Camera(position: D3(1, 2, 6), yaw: 0.3, pitch: -0.2)
        for roll in [nil, 0.4, -2.5] as [Float?] {
            game.camera.roll = roll
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let url = folder.appendingPathComponent("view.usda")
            try game.exportUSD().write(to: url)
            let back = Game(seed: 2, terrain: false)
            _ = try back.importUSD(from: url, assetRoot: folder, options: USDImportOptions(name: "In"))
            XCTAssertEqual(back.camera.roll ?? 0, roll ?? 0, accuracy: 1e-5)
            XCTAssertEqual(back.camera.yaw, 0.3, accuracy: 1e-5)
            if roll == nil { XCTAssertNil(back.camera.roll) }
        }
    }
}
