import Foundation
import XCTest
@testable import Meridian

final class ClusteredExportTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory

    private func mesh(_ positions: [V3], _ indices: [UInt32]) -> Mesh {
        let vertices = positions.map { Vertex(position: $0, normal: V3(0, 0, 1), uv: V2($0.x, $0.y)) }
        return Mesh(vertices: vertices, indices: indices)
    }

    func testClusteringAveragesCornersAndDropsCollapsedAndRepeatedTriangles() throws {
        let original = mesh([V3(0.1, 0.1, 0), V3(0.3, 0.1, 0), V3(1.8, 0.1, 0), V3(0.1, 1.8, 0)],
                            [0, 1, 3, 1, 2, 3, 2, 3, 1])
        let reduced = try original.clustered(cellSize: 1)
        XCTAssertEqual(reduced.indices, [0, 1, 2])
        XCTAssertEqual(reduced.vertices.count, 3)
        XCTAssertEqual(reduced.vertices[0].position.x, 0.2, accuracy: 1e-6)
        XCTAssertEqual(reduced.vertices[0].uv.x, 0.2, accuracy: 1e-6)
        XCTAssertEqual(original.vertices[0].position.x, 0.1)
        XCTAssertEqual(original.indices.count, 9)

        let game = Game(terrain: false)
        game.register(mesh: original, as: "panel")
        for (scale, triangles) in [(Float(1), 1), (4, 2)] {
            try game.upsert(Entity(id: "wall", mesh: "panel", position: .zero, scale: V3(scale, 1, 1)))
            let glb = try game.exportGLB(entity: "wall", cellSize: 1)
            let copy = try Model(data: glb, baseURL: root)
            XCTAssertEqual(copy.parts.first?.mesh.indices.count, 3 * triangles)
        }
    }

    func testSmallCellsKeepWrappedSphereSeamAndPoleCharts() throws {
        let source = Mesh.sphere(segments: 8)
        let reduced = try source.clustered(cellSize: 0.01)
        let seam = reduced.vertices.filter { $0.position.z < -0.99 }
        XCTAssertEqual(seam.map(\.uv.x).sorted(), [0, 1])
        let pole = reduced.vertices.filter { $0.position.y == 1 }
        XCTAssertEqual(Set(pole.map(\.uv.x)).count, 8)
        XCTAssertEqual(reduced.indices.count, source.indices.count)
    }

    func testCollapsedFacesLeaveNoOrphansOrPhantomBounds() throws {
        // The first two triangles flatten when their middle vertices merge.
        let source = mesh([V3(0, 0.5, 0), V3(1, 0.25, 0), V3(2, 0.5, 0), V3(1, 0.75, 0),
                           V3(0, 0, 1), V3(1, 0, 1), V3(0, 1, 1)], [0, 1, 2, 0, 2, 3, 4, 5, 6])
        let reduced = try source.clustered(cellSize: 1)
        XCTAssertEqual(reduced.vertices.count, 3)
        XCTAssertEqual(reduced.indices, [0, 1, 2])
        XCTAssertEqual(reduced.radius, sqrtf(2), accuracy: 1e-6)
    }

    func testUnusedSourceVerticesCannotMoveAnIndexedSurface() throws {
        let source = mesh([.zero, V3(1, 0, 0), V3(0, 1, 0), V3(0.75, 0.75, 0.75)], [0, 1, 2])
        let reduced = try source.clustered(cellSize: 1)
        XCTAssertEqual(reduced.vertices.first?.position, .zero)
    }

    func testClusteredExportKeepsPivotTransformsVisibleChildrenAndMaterialSemantics() throws {
        let game = Game(terrain: false)
        let map = try Texture2D(width: 1, height: 1, pixels: [V4(0.125, 0.25, 0.6, 0.75)])
        game.register(texture: map, as: "shared")
        var parent = Entity(id: "root", position: D3(1e11, 1, -1e11), scale: V3(2, 3, 4),
                            yaw: 0.3, emission: V3(4, 2, 1), texture: "shared", normalMap: "shared",
                            orm: "shared", pitch: 0.2, roll: -0.1, shading: .fabric, alphaCutoff: 0.42)
        parent.uv = UVMapping(scale: V2(2, 3), offset: V2(-0.5, 1))
        try game.upsert(parent)
        try game.upsert(Entity(id: "child", position: D3(0.25, 1, 0), texture: "shared", parent: parent.id))
        try game.upsert(Entity(id: "hidden", position: D3(4, 8, 1), parent: parent.id, hidden: true))
        let data = try game.exportGLB(entity: parent.id, cellSize: 0.01)
        let source = try GLTFSource(data, root: root)
        XCTAssertEqual(source.document.images?.count, 2)
        XCTAssertEqual(source.document.nodes?.compactMap(\.name), ["root", "child"])
        let model = try Model(data: data, baseURL: root)
        XCTAssertEqual(model.parts.count, 2)
        let material = try XCTUnwrap(model.parts.first?.material)
        XCTAssertEqual(material.kind, .fabric)
        XCTAssertEqual(material.emission, V3(4, 2, 1))
        XCTAssertEqual(material.alphaCutoff, 0.42)
        XCTAssertEqual(try XCTUnwrap(material.albedo?.levels.first?.pixels.first?.x), 0.125, accuracy: 0.003)
        XCTAssertEqual(try XCTUnwrap(material.normalMap?.levels.first?.pixels.first?.x), 0.125, accuracy: 0.003)
        XCTAssertTrue(material.normalMap === material.orm)
        let full = try Model(data: game.exportGLB(entity: parent.id), baseURL: root)
        for (part, original) in zip(model.parts, full.parts) {
            let a = part.mesh, b = original.mesh
            XCTAssertEqual(a.indices.count, b.indices.count)
            for (i, j) in zip(a.indices, b.indices) {
                let v = a.vertices[Int(i)], w = b.vertices[Int(j)]
                XCTAssertLessThan(length(v.position - w.position), 1e-5)
                XCTAssertLessThan(length(v.normal - w.normal), 1e-5)
                XCTAssertEqual(v.uv, w.uv)
            }
        }
        let isolated = try Model(data: game.exportGLB(entity: parent.id, descendants: false, cellSize: 0.01), baseURL: root)
        XCTAssertEqual(isolated.parts.count, 1)
        XCTAssertLessThan(try XCTUnwrap(isolated.parts.first?.mesh.radius), 3)
    }

    func testReductionAndExportRejectInvalidCellsAndNonFiniteAttributes() throws {
        let source = mesh([.zero, V3(1, 0, 0), V3(0, 1, 0)], [0, 1, 2])
        for cell: Float in [0, -1, .nan, .infinity, 2] {
            XCTAssertThrowsError(try source.clustered(cellSize: cell))
        }
        let large = try source.transformed(translation: V3(1e6, 0, 0))
        XCTAssertThrowsError(try large.clustered(cellSize: 1e-5))
        var invalid = source.vertices
        invalid[0].uv.x = .nan
        let bad = Mesh(vertices: invalid, indices: source.indices)
        XCTAssertThrowsError(try bad.clustered(cellSize: 0.25))
        let game = Game(terrain: false)
        game.register(mesh: bad, as: "bad")
        try game.upsert(Entity(id: "invalid", mesh: "bad", position: .zero))
        XCTAssertThrowsError(try game.exportGLB(entity: "invalid"))
        XCTAssertThrowsError(try game.exportGLB(entity: "invalid", cellSize: 0.25))
    }
}
