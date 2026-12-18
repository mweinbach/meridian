import XCTest
@testable import Meridian

final class VoxelRemeshModifierTests: XCTestCase {
    private func remesh(_ configure: (inout PolyEdit) -> Void = { _ in }) -> PolyEdit {
        var edit = PolyEdit(kind: "voxelRemesh")
        configure(&edit)
        return edit
    }

    func testStackEntryRebuildsAsQuadsAndKeepsPartsAndUVs() throws {
        let sphere = try ShapeRecipe(kind: "sphere", radius: 1, segments: 48).polygons()
        let halves = try sphere.applying(PolyEdit(kind: "part", select: PolySelector(kind: "box", element: .face, low: V3(0, -2, -2), high: V3(2, 2, 2)), part: 3))
        let rebuilt = try halves.applying(remesh { $0.modifier.resolution = 32 })
        assertCleanSkin(rebuilt)
        XCTAssertEqual(rebuilt.eulerCharacteristic, 2)
        XCTAssertEqual(Set(rebuilt.parts), [0, 3])
        for f in 0..<rebuilt.faceCount where abs(rebuilt.faceCenter(f).x) > 0.1 {
            XCTAssertEqual(rebuilt.parts[f], rebuilt.faceCenter(f).x > 0 ? 3 : 0)
        }
        XCTAssertTrue(rebuilt.uvs.contains { $0 != .zero })
        XCTAssertEqual(rebuilt.volume, halves.volume, accuracy: halves.volume * 0.02)
        // The same engine call the agent makes, so the stack and the agent agree.
        let direct = try halves.voxelRemeshed(remesh { $0.modifier.resolution = 32 }.voxelRemeshOptions, transfer: AttributeTransferOptions(threads: 4))
        XCTAssertEqual(direct.transfer?.mesh, rebuilt)
        // Without transfer every face is part 0 and UVs are zero.
        let plain = try halves.applying(remesh { $0.modifier.resolution = 32; $0.modifier.transfer = false })
        XCTAssertEqual(Set(plain.parts), [0])
        XCTAssertFalse(plain.uvs.contains { $0 != .zero })
        XCTAssertEqual(plain.positions, rebuilt.positions)
    }

    func testFieldsMapToTheRemeshOptions() throws {
        let edit = remesh {
            $0.count = 3000
            $0.angle = 0.5
            $0.axis = "x"
            $0.modifier.project = 0.5
            $0.modifier.smooth = 2
            $0.modifier.adaptivity = 0.25
            $0.modifier.shell = 0.02
        }
        let options = edit.voxelRemeshOptions
        XCTAssertEqual(options.faces, 3000)
        XCTAssertEqual(options.sharpAngle, 0.5)
        XCTAssertEqual(options.symmetry, "x")
        XCTAssertEqual(options.project, 0.5)
        XCTAssertEqual(options.smooth, 2)
        XCTAssertEqual(options.adaptivity, 0.25)
        XCTAssertEqual(options.shell, 0.02)
        let box = try ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons()
        let mesh = try box.applying(edit)
        assertCleanSkin(mesh)
        for p in mesh.positions where p.x != 0 {
            XCTAssertTrue(mesh.positions.contains(V3(-p.x, p.y, p.z)))
        }
    }

    func testSavedEntryHoldsOnlyWhatIsSetAndReadsBack() throws {
        let edit = remesh { $0.modifier.resolution = 24; $0.modifier.smooth = 3 }
        let data = try JSONEncoder().encode(edit)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["kind", "resolution", "smooth"])
        XCTAssertEqual(try JSONDecoder().decode(PolyEdit.self, from: data), edit)
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(PolyEdit(kind: "voxelRemesh")), as: UTF8.self), #"{"kind":"voxelRemesh"}"#)
    }

    func testOutOfRangeEntriesAreRefusedAndTheMeshIsKept() throws {
        let box = try ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons()
        let bad: [PolyEdit] = [
            remesh { $0.modifier.resolution = 3 }, remesh { $0.modifier.resolution = 4096 }, remesh { $0.modifier.size = 0 },
            remesh { $0.count = 4 }, remesh { $0.modifier.size = 0.1; $0.modifier.resolution = 16 },
            remesh { $0.modifier.project = 2 }, remesh { $0.modifier.smooth = 101 }, remesh { $0.modifier.adaptivity = -1 },
            remesh { $0.modifier.shell = -0.1 }, remesh { $0.axis = "w" }, remesh { $0.angle = 4 }, remesh { $0.mode = "fast" },
            remesh { $0.select = .faces(facing: V3(0, 1, 0)) }, remesh { $0.modifier.ratio = 0.5 },
        ]
        for edit in bad {
            XCTAssertThrowsError(try edit.validate(), "\(edit)")
            XCTAssertThrowsError(try box.applying(edit), "\(edit)")
        }
        // Unwrap's texture size still has its own range.
        var unwrap = PolyEdit(kind: "unwrap")
        unwrap.modifier.resolution = 8
        XCTAssertThrowsError(try unwrap.validate())
        XCTAssertNoThrow(try remesh { $0.modifier.resolution = 8 }.validate())
    }

    func testGatheringKeepsEachMeshWhole() throws {
        let box = try ShapeRecipe(kind: "box", radius: 0.5, height: 1).polygons()
        let ball = try ShapeRecipe(kind: "sphere", radius: 0.5, segments: 16).polygons()
        let both = PolyMesh.gathering([box.relabelled(part: 1), ball.relabelled(part: 2)])
        XCTAssertEqual(both.faceCount, box.faceCount + ball.faceCount)
        XCTAssertEqual(both.edgeCount, box.edgeCount + ball.edgeCount)
        XCTAssertTrue(both.isClosed)
        XCTAssertEqual(both.eulerCharacteristic, 4)
        XCTAssertEqual(both.volume, box.volume + ball.volume, accuracy: 1e-5)
        XCTAssertEqual(try both.faces(inPart: 2).faceCount, ball.faceCount)
        XCTAssertEqual(try both.faces(inPart: 1).volume, box.volume, accuracy: 1e-6)
        XCTAssertEqual(both.memoryBytes, box.memoryBytes + ball.memoryBytes)
        // Two corners of a part meeting at one vertex come apart there.
        var builder = PolyBuilder(positions: [V3(0, 0, 0), V3(1, 0, 0), V3(1, 1, 0), V3(0, 1, 0), V3(-1, 0, 0), V3(-1, 1, 0),
                                              V3(-1, -1, 0), V3(0, -1, 0), V3(1, -1, 0)])
        let uv = [V2](repeating: .zero, count: 4)
        builder.face([0, 1, 2, 3], uv, part: 1)
        builder.face([4, 0, 3, 5], uv, part: 2)
        builder.face([6, 7, 0, 4], uv, part: 1)
        builder.face([7, 8, 1, 0], uv, part: 2)
        let pinwheel = try builder.build()
        let corners = try pinwheel.faces(inPart: 1)
        XCTAssertEqual(corners.faceCount, 2)
        XCTAssertEqual(corners.vertexCount, 8)
    }
}
