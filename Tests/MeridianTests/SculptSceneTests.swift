import XCTest
@testable import Meridian

/// The sculpt file, subdivision, and sculpts as assets of a scene.
final class SculptSceneTests: XCTestCase {
    /// A box with five sided faces, its own UVs on every face and three parts, then a stroke so the base differs.
    private func peaked() throws -> Sculpt {
        let positions = [V3(-1, 0, -1), V3(1, 0, -1), V3(1, 0, 1), V3(-1, 0, 1), V3(-1, 2, -1), V3(1, 2, -1), V3(1, 2, 1), V3(-1, 2, 1), V3(0, 2.5, 1.5)]
        let faces = [[0, 1, 2, 3], [4, 5, 1, 0], [5, 6, 2, 1], [6, 8, 7, 3, 2], [7, 4, 0, 3], [7, 8, 6, 5, 4]]
        let square = [V2(0, 0), V2(1, 0), V2(1, 1), V2(0, 1)]
        let uvs = faces.map { $0.count == 4 ? square : [V2(0, 0), V2(1, 0), V2(1, 1), V2(0.5, 1.5), V2(0, 1)] }
        var sculpt = try Sculpt(PolyMesh(positions: positions, faces: faces, uvs: uvs, parts: [0, 1, 1, 1, 1, 2]).subdivided(levels: 2))
        try sculpt.apply(SculptMask(.gradient, from: V3(0, 0, 0), to: V3(0, 2, 0)))
        try sculpt.apply(SculptGroups(.parts))
        try sculpt.apply(draw(at: V3(1, 1, 0), V3(1, 0, 0)))
        return sculpt
    }

    private func draw(at point: V3, _ normal: V3, radius: Float = 0.5) -> SculptStroke {
        SculptStroke(.draw, BrushStroke(samples: [BrushSample(point, normal: normal)], radius: radius, strength: 1))
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-sculpt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: The file

    func testAFileGivesBackTheSameSculpt() throws {
        let sculpt = try peaked()
        let data = sculpt.fileData()
        XCTAssertEqual(data, sculpt.fileData())
        XCTAssertEqual(Sculpt.fileKey(data), sculpt.key)
        let back = try Sculpt(file: data)
        XCTAssertEqual(back, sculpt)
        XCTAssertEqual(back.fileData(), data)
        XCTAssertEqual(back.positions, sculpt.positions)
        XCTAssertEqual(back.masks, sculpt.masks)
        XCTAssertEqual(back.faceGroups, sculpt.faceGroups)
        XCTAssertEqual((0..<back.faceCount).map(back.part), (0..<sculpt.faceCount).map(sculpt.part))
        XCTAssertEqual((0..<back.vertexCount).map(back.normal), (0..<sculpt.vertexCount).map(sculpt.normal))
        XCTAssertTrue(back.hasUVs)
        XCTAssertEqual(try back.polyMesh().uvs, try sculpt.polyMesh().uvs)
        SculptFixtures.assertSound(back)
        // The saved base came along: restoring takes the stroke back in both.
        var a = sculpt, b = back
        let restore = SculptStroke(.restore, BrushStroke(samples: [BrushSample(V3(1, 1, 0), normal: V3(1, 0, 0))], radius: 0.8, strength: 1))
        try a.apply(restore)
        try b.apply(restore)
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, sculpt)

        // A plain surface stores neither parts, coordinates nor a base.
        let plain = try Sculpt(SculptFixtures.ball(4))
        XCTAssertEqual(plain.fileData().count, 48 + 16 * plain.vertexCount + 20 * plain.faceCount)
        XCTAssertEqual(try Sculpt(file: plain.fileData()), plain)
        // The same bytes on one thread.
        try SculptThreads.$limit.withValue(1) {
            XCTAssertEqual(sculpt.fileData(), data)
            XCTAssertEqual(try Sculpt(file: data), sculpt)
        }
    }

    func testADamagedFileIsRefused() throws {
        let sculpt = try peaked(), good = sculpt.fileData()
        let n = sculpt.vertexCount
        func refuse(_ message: String, _ change: (inout Data) -> Void, line: UInt = #line) {
            var data = good
            change(&data)
            XCTAssertThrowsError(try Sculpt(file: data), line: line) { XCTAssertTrue("\($0)".contains(message), "\($0)", line: line) }
        }
        func put<T>(_ value: T, at offset: Int) -> (inout Data) -> Void {
            { data in withUnsafeBytes(of: value) { data.replaceSubrange(offset..<offset + $0.count, with: $0) } }
        }
        refuse("not a sculpt file") { $0 = Data() }
        refuse("not a sculpt file") { $0[0] = 0x58 }
        refuse("not a sculpt file") { $0 = Data("{\"kind\":\"mesh\"}".utf8) }
        refuse("version 2", put(UInt32(2), at: 8))
        refuse("flags", put(UInt32(64), at: 12))
        refuse("vertices", put(UInt64(1) << 40, at: 16))
        refuse("vertices", put(UInt64(0), at: 16))
        refuse("bytes long") { $0.removeLast(7) }
        refuse("bytes long") { $0.append(0) }
        refuse("bytes long", put(UInt64(n - 1), at: 16))
        // One changed coordinate, still in range: only the key can tell.
        refuse("does not match the key", put(Float(0.125), at: 48 + 16 * 5))
        refuse("does not match the key", put(Int32(7), at: 48 + 16 * n + 16 * sculpt.faceCount))
        refuse("beyond", put(Float.nan, at: 48 + 16 * 3))
        refuse("beyond", put(Float(2e6), at: 48 + 16 * 3 + 8))
        refuse("mask outside", put(Float(1.5), at: 48 + 16 * 3 + 12))
        refuse("does not exist", put(Int32(n), at: 48 + 16 * n))
        refuse("does not exist", put(Int32(-5), at: 48 + 16 * n + 12))
        refuse("same vertex twice") { data in
            let first = data.subdata(in: (48 + 16 * n)..<(48 + 16 * n + 4))
            data.replaceSubrange((48 + 16 * n + 4)..<(48 + 16 * n + 8), with: first)
        }
        refuse("out of order") { data in
            let at = 48 + 16 * n, last = at + 16 * (sculpt.faceCount - 1)
            let a = data.subdata(in: at..<at + 16), b = data.subdata(in: last..<last + 16)
            data.replaceSubrange(at..<at + 16, with: b)
            data.replaceSubrange(last..<last + 16, with: a)
        }
        // Two faces turned to face each other: every number is in range and the skin is torn.
        refuse("clean skin") { data in
            let at = 48 + 16 * n
            let x = data.subdata(in: at..<at + 4), z = data.subdata(in: at + 8..<at + 12)
            data.replaceSubrange(at..<at + 4, with: z)
            data.replaceSubrange(at + 8..<at + 12, with: x)
        }
        XCTAssertNil(Sculpt.fileKey(Data(repeating: 0, count: 64)))
        XCTAssertNil(Sculpt.fileKey(good.prefix(20)))
    }

    // MARK: Subdivision

    func testSubdividingMatchesThePolygonRulesOnAClosedSurface() throws {
        let cube = try SculptFixtures.ball(2, round: false)
        let sculpt = try Sculpt(cube)
        let fine = try sculpt.subdivided(levels: 2), reference = try cube.subdivided(levels: 2)
        XCTAssertEqual(fine.vertexCount, reference.vertexCount)
        XCTAssertEqual(fine.faceCount, reference.faceCount)
        XCTAssertEqual(fine.triangleCount, 2 * fine.faceCount)
        func sorted(_ list: [V3]) -> [V3] { list.sorted { ($0.x, $0.y, $0.z) < ($1.x, $1.y, $1.z) } }
        // Round to a grid first, so that two orders of the same sums sort alike.
        func grid(_ list: [V3]) -> [V3] { sorted(list.map { ($0 * 4096).rounded(.toNearestOrEven) / 4096 }) }
        XCTAssertEqual(grid(fine.positions), grid(reference.positions))
        XCTAssertEqual(fine.volume, Double(reference.volume), accuracy: 1e-4)
        SculptFixtures.assertSound(fine)
        // A mirrored surface stays mirrored to the bit.
        let pairs = SculptFixtures.mirrorPairs(fine)
        for v in 0..<fine.vertexCount {
            let p = fine.position(v), q = fine.position(pairs[v])
            XCTAssertEqual(V3(-p.x, p.y, p.z), q)
        }
        XCTAssertEqual(try sculpt.subdivided(levels: 0), sculpt)
        XCTAssertEqual(try sculpt.subdivided(levels: 2), fine)
        try SculptThreads.$limit.withValue(1) { XCTAssertEqual(try sculpt.subdivided(levels: 2), fine) }
        XCTAssertThrowsError(try sculpt.subdivided(levels: 7)) { XCTAssertTrue("\($0)".contains("0...6"), "\($0)") }
    }

    func testSubdividingKeepsBordersTrianglesMasksGroupsAndCoordinates() throws {
        // An open sheet: the outline stays the square and its corners do not move.
        var sheet = try Sculpt(SculptFixtures.sheet(4))
        try sheet.apply(SculptMask(.gradient, from: V3(-1, 0, 0), to: V3(1, 0, 0)))
        try sheet.setGroups((0..<sheet.faceCount).map { Int32($0) })
        let fine = try sheet.subdivided()
        XCTAssertEqual(fine.faceCount, 4 * sheet.faceCount)
        XCTAssertEqual(fine.vertexCount, 81)
        for v in 0..<fine.vertexCount {
            let p = fine.position(v)
            XCTAssertEqual(p.y, 0, accuracy: 1e-6)
            if fine.isBorder(v) { XCTAssertEqual(max(abs(p.x), abs(p.z)), 1, accuracy: 1e-6) }
            // The mask was a ramp across the sheet and still is.
            XCTAssertEqual(fine.mask(v), saturate((p.x + 1) / 2), accuracy: 0.04)
        }
        XCTAssertEqual(fine.positions.filter { abs($0.x) == 1 && abs($0.z) == 1 }.count, 4)
        XCTAssertEqual(Set(fine.faceGroups).count, sheet.faceCount)
        for group in Set(fine.faceGroups) { XCTAssertEqual(fine.faceGroups.filter { $0 == group }.count, 4) }
        SculptFixtures.assertSound(fine)

        // Triangles become three quads each; parts and coordinates pass on, and so does a base that differs.
        let peak = try peaked(), finer = try peak.subdivided()
        XCTAssertEqual(finer.triangleCount, 2 * finer.faceCount)
        let quads = peak.triangleCount - peak.faceCount, triangles = peak.faceCount - quads
        XCTAssertEqual(finer.faceCount, 4 * quads + 3 * triangles)
        XCTAssertEqual(Set((0..<finer.faceCount).map(finer.part)), [0, 1, 2])
        XCTAssertTrue(finer.hasUVs)
        let before = Set(try peak.polyMesh().uvs.map { [$0.x, $0.y] }), after = Set(try finer.polyMesh().uvs.map { [$0.x, $0.y] })
        XCTAssertTrue(before.isSubset(of: after))
        XCTAssertTrue(after.allSatisfy { $0[0] >= 0 && $0[0] <= 1 && $0[1] >= 0 && $0[1] <= 1.5 })
        var restored = finer
        try restored.apply(SculptStroke(.restore, BrushStroke(samples: [BrushSample(V3(1, 1, 0), normal: V3(1, 0, 0))], radius: 0.9, strength: 1)))
        XCTAssertGreaterThan(SculptFixtures.largestMove(restored, finer), 0.003)
        XCTAssertEqual(try Sculpt(file: finer.fileData()), finer)
    }

    // MARK: The scene

    private func scene() throws -> Game {
        let game = Game(terrain: false)
        try game.modelShape(ShapeRecipe(kind: "box", edits: [PolyEdit(kind: "subdivide", count: 2)]), as: "block")
        return game
    }

    func testASculptIsAnAssetWithAMeshAndCanFeedAShape() throws {
        let game = try scene()
        let made = try game.createSculpt("head", from: .shape("block"), subdivide: 2, path: "Models/head.sculpt")
        XCTAssertEqual(made.faceCount, 6 * 256)
        XCTAssertEqual(game.sculpt("head"), made)
        XCTAssertEqual(game.sculpts.keys.sorted(), ["head"])
        XCTAssertEqual(game.meridianAssets["head"], SceneAsset(kind: "sculpt", path: "Models/head.sculpt"))
        XCTAssertEqual(game.mesh("head")?.indices.count, 3 * made.triangleCount)
        // Drawable by name, and the start of a shape whose edits go on from its quads.
        try game.upsert(Entity(id: "bust", mesh: "head", position: D3(0, 1, 0)))
        try game.modelShape(ShapeRecipe(kind: "mesh", edits: [PolyEdit(kind: "subdivide")], source: "head"), as: "shell")
        XCTAssertEqual(try game.shapePolygons("shell").faceCount, 4 * made.faceCount)
        XCTAssertEqual(game.shapeDependants(of: "head"), ["shell"])
        let low = game.mesh("shell")!.bounds.high.x

        // A stroke through the scene: the mesh and the shape that reads it follow.
        let change = try game.editSculpt("head") { try $0.apply(self.draw(at: V3(0.5, 0, 0), V3(1, 0, 0), radius: 0.3)) }
        XCTAssertTrue(change.update.moved)
        XCTAssertNotEqual(game.sculpt("head"), made)
        XCTAssertGreaterThan(game.mesh("head")!.bounds.high.x, made.bounds.high.x + 0.01)
        XCTAssertGreaterThan(game.mesh("shell")!.bounds.high.x, low + 0.01)
        XCTAssertEqual(game.mesh("head")!.vertices.map(\.position).max { $0.x < $1.x }, game.sculpt("head")!.positions.max { $0.x < $1.x })

        // A failed edit leaves everything as it was.
        let kept = game.sculpt("head")!, saved = try game.save()
        XCTAssertThrowsError(try game.editSculpt("head") { sculpt in
            try sculpt.apply(SculptFilter(.inflate, distance: 0.2))
            try sculpt.apply(SculptFilter(.smooth, strength: 3))
        })
        XCTAssertEqual(game.sculpt("head"), kept)
        XCTAssertEqual(try game.save(), saved)
        // So does an edit whose result a reader cannot build from: this shape extrudes a face by its number.
        let last = PolySelector(kind: "index", element: .face, indices: [made.faceCount - 1])
        try game.modelShape(ShapeRecipe(kind: "mesh", edits: [PolyEdit(kind: "extrude", select: last, amount: 0.01)], source: "head"), as: "spike")
        XCTAssertThrowsError(try game.setSculpt(Sculpt(SculptFixtures.ball(2)), named: "head")) {
            XCTAssertTrue("\($0)".contains("spike"), "\($0)")
        }
        XCTAssertEqual(game.sculpt("head"), kept)

        // In use, it cannot be removed; free, it can.
        XCTAssertThrowsError(try game.removeSculpt("head")) {
            XCTAssertTrue("\($0)".contains("shapes shell, spike") && "\($0)".contains("entities bust"), "\($0)")
        }
        try game.removeShape("spike")
        try game.removeShape("shell")
        _ = game.remove("bust")
        try game.removeSculpt("head")
        XCTAssertNil(game.mesh("head"))
        XCTAssertNil(game.meridianAssets["head"])
        XCTAssertFalse(String(decoding: try game.save(), as: UTF8.self).contains("sculpt"))
    }

    func testSculptsComeFromShapesMeshesModelsAndSculpts() throws {
        let game = try scene()
        // The cube primitive has a vertex per face corner; welded it is eight.
        let cube = try game.createSculpt("a", from: .mesh("cube"), path: "a.sculpt")
        XCTAssertEqual(cube.vertexCount, 8)
        XCTAssertEqual(cube.faceCount, 12)
        let finer = try game.createSculpt("b", from: .sculpt("a"), subdivide: 3, path: "b.sculpt")
        XCTAssertEqual(finer.faceCount, 36 * 16)
        XCTAssertEqual(game.sculpt("a"), cube)
        // A model keeps its parts apart by number, or gives one of them.
        let parts = [Model.Part(mesh: Mesh.cube(), material: Material(), materialName: "body"),
                     Model.Part(mesh: try Mesh.sphere().transformed(translation: V3(3, 0, 0)), material: Material(), materialName: "eye")]
        XCTAssertTrue(game.register(model: Model(parts: parts), as: "doll"))
        let doll = try game.createSculpt("c", from: .model("doll"), path: "c.sculpt")
        XCTAssertEqual(doll.topology.shells.max(), 1)
        XCTAssertEqual(Set((0..<doll.faceCount).map(doll.part)), [0, 1])
        let eye = try game.createSculpt("d", from: .model("doll", part: .name("eye")), subdivide: 1, path: "d.sculpt")
        XCTAssertEqual(eye.topology.shells.max(), 0)
        XCTAssertGreaterThan(eye.bounds.low.x, 2)
        let free = try game.createSculpt("e", from: .polygons(SculptFixtures.ball(3)), subdivide: 1, path: "deep/er/e.sculpt")
        XCTAssertEqual(free.faceCount, 6 * 9 * 4)
        XCTAssertEqual(game.sculpts.count, 5)

        let before = try game.save()
        func refuse(_ message: String, _ name: String, _ source: SculptSource, levels: Int = 0, path: String = "x.sculpt", line: UInt = #line) {
            XCTAssertThrowsError(try game.createSculpt(name, from: source, subdivide: levels, path: path), line: line) {
                XCTAssertTrue("\($0)".contains(message), "\($0)", line: line)
            }
        }
        refuse("already exists", "a", .mesh("cube"))
        refuse("already exists", "cube", .mesh("cube"))
        refuse("already exists", "block", .mesh("cube"))
        refuse("1...160", " ", .mesh("cube"))
        refuse("No shape named", "x", .shape("nothing"))
        refuse("No mesh named", "x", .mesh("nothing"))
        refuse("No model named", "x", .model("nothing"))
        refuse("No sculpt named", "x", .sculpt("nothing"))
        refuse("no part \"hat\"", "x", .model("doll", part: .name("hat")))
        refuse("0...6", "x", .mesh("cube"), levels: 7)
        refuse(".sculpt file", "x", .mesh("cube"), path: "x.glb")
        refuse(".sculpt file", "x", .mesh("cube"), path: ".sculpt")
        refuse("relative to the project", "x", .mesh("cube"), path: "../x.sculpt")
        refuse("relative to the project", "x", .mesh("cube"), path: "/tmp/x.sculpt")
        refuse("already belongs to asset a", "x", .mesh("cube"), path: "A.sculpt")
        XCTAssertEqual(try game.save(), before)
        XCTAssertThrowsError(try game.editSculpt("x") { _ in }) { XCTAssertTrue("\($0)".contains("No sculpt named x"), "\($0)") }
        XCTAssertThrowsError(try game.removeSculpt("x"))
    }

    func testSavingWritesAFileOnlyWhenTheSculptChanged() throws {
        let root = try folder(), game = try scene()
        try game.createSculpt("head", from: .shape("block"), subdivide: 1, path: "Models/head.sculpt")
        try game.createSculpt("hand", from: .mesh("sphere"), path: "Models/hand.sculpt")
        try game.upsert(Entity(id: "bust", mesh: "head", position: D3(0, 1, 0)))
        XCTAssertEqual(try game.writeSculpts(assetRoot: root), ["Models/hand.sculpt", "Models/head.sculpt"])
        let file = root.appendingPathComponent("Models/head.sculpt")
        let first = try Data(contentsOf: file)
        XCTAssertEqual(first, game.sculpt("head")!.fileData())
        XCTAssertEqual(try game.writeSculpts(assetRoot: root), [])
        try game.editSculpt("head") { try $0.apply(self.draw(at: V3(0.5, 0, 0), V3(1, 0, 0), radius: 0.3)) }
        XCTAssertEqual(try game.writeSculpts(assetRoot: root), ["Models/head.sculpt"])
        XCTAssertNotEqual(try Data(contentsOf: file), first)
        XCTAssertEqual(try game.writeSculpts(assetRoot: root), [])

        // The scene names each sculpt's content; a fresh game reads the files and has the same surfaces.
        let saved = try game.save()
        let text = String(decoding: saved, as: UTF8.self)
        XCTAssertTrue(text.contains("\"sculpts\":{\"hand\":\"\(game.sculpt("hand")!.key)\",\"head\":\"\(game.sculpt("head")!.key)\"}"), text)
        let other = Game(terrain: false)
        try other.load(saved, assetRoot: root)
        XCTAssertEqual(other.sculpt("head"), game.sculpt("head"))
        XCTAssertEqual(other.sculpt("hand"), game.sculpt("hand"))
        XCTAssertEqual(other.mesh("head")?.vertices.map(\.position), game.mesh("head")?.vertices.map(\.position))
        XCTAssertEqual(try other.save(), saved)
        XCTAssertEqual(try other.writeSculpts(assetRoot: root), [])

        // A package carries the files as they are now, written or not.
        try game.editSculpt("hand") { try $0.apply(SculptFilter(.inflate, distance: 0.05)) }
        let package = root.appendingPathComponent("package")
        try game.bundle(assetRoot: root, to: package)
        XCTAssertEqual(try Sculpt(file: Data(contentsOf: package.appendingPathComponent("Models/hand.sculpt"))), game.sculpt("hand"))
        let shipped = Game(terrain: false)
        try shipped.load(Data(contentsOf: package.appendingPathComponent("main.scene.json")), assetRoot: package)
        XCTAssertEqual(shipped.sculpt("hand"), game.sculpt("hand"))

        // A damaged file is refused by name, and the game that tried to load it is unchanged.
        var bytes = try Data(contentsOf: file)
        bytes[bytes.count - 5] ^= 0x40
        try bytes.write(to: file)
        let third = Game(terrain: false)
        XCTAssertThrowsError(try third.load(saved, assetRoot: root)) {
            XCTAssertTrue("\($0)".contains("Sculpt head (Models/head.sculpt)") && "\($0)".contains("damaged"), "\($0)")
        }
        XCTAssertTrue(third.sculpts.isEmpty)
        try FileManager.default.removeItem(at: file)
        XCTAssertThrowsError(try third.load(saved, assetRoot: root))
    }

    func testALoadFromMemoryReturnsToTheStateTheSceneNames() throws {
        let game = try scene()
        try game.createSculpt("head", from: .shape("block"), subdivide: 1, path: "Models/head.sculpt")
        try game.modelShape(ShapeRecipe(kind: "mesh", source: "head"), as: "copy")
        var scenes = [try game.save()], states = [game.sculpts]
        for i in 0..<6 {
            try game.editSculpt("head") { try $0.apply(self.draw(at: V3(0, 0.5, 0), V3(0, 1, 0), radius: 0.2 + 0.05 * Float(i))) }
            scenes.append(try game.save())
            states.append(game.sculpts)
        }
        XCTAssertEqual(Set(scenes).count, 7)
        // Undo and redo are loads of earlier and later scenes; the shape that reads the sculpt follows.
        for i in [3, 0, 6, 1] {
            try game.load(scenes[i])
            XCTAssertEqual(game.sculpt("head"), states[i]["head"])
            XCTAssertEqual(game.mesh("copy")?.bounds.high.y, game.mesh("head")?.bounds.high.y)
            XCTAssertEqual(try game.save(), scenes[i])
        }
        // A copy made for a preview or a play session shares the surfaces.
        let fork = try game.fork()
        XCTAssertEqual(fork.sculpt("head"), game.sculpt("head"))
        try fork.editSculpt("head") { try $0.apply(SculptFilter(.smooth, count: 2)) }
        XCTAssertEqual(game.sculpt("head"), states[1]["head"])

        // The engine's own memory of old states is bounded. A host that keeps the sculpts beside a scene gets back to it anyway.
        let budget = SculptShelf.shared.budget
        defer { SculptShelf.shared.budget = budget }
        SculptShelf.shared.budget = 0
        for i in 0..<8 { try game.editSculpt("head") { try $0.apply(SculptFilter(.inflate, distance: 0.001 * Float(i + 1))) } }
        let late = try game.save()
        XCTAssertThrowsError(try game.load(scenes[2])) { XCTAssertTrue("\($0)".contains("no longer in memory"), "\($0)") }
        XCTAssertEqual(try game.save(), late)
        Game.keep(sculpts: states[2])
        try game.load(scenes[2])
        XCTAssertEqual(game.sculpt("head"), states[2]["head"])

        // A scene that names a sculpt it does not have, or a key that is not one, is refused.
        let text = String(decoding: scenes[2], as: UTF8.self)
        XCTAssertThrowsError(try game.load(Data(text.replacingOccurrences(of: "\"sculpts\":{\"head\"", with: "\"sculpts\":{\"tail\"").utf8))) {
            XCTAssertTrue("\($0)".contains("tail"), "\($0)")
        }
        XCTAssertThrowsError(try game.load(Data(text.replacingOccurrences(of: states[2]["head"]!.key, with: "abc").utf8))) {
            XCTAssertTrue("\($0)".contains("32 hexadecimal"), "\($0)")
        }
        XCTAssertEqual(game.sculpt("head"), states[2]["head"])
    }
}
