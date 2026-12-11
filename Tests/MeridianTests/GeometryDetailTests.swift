import XCTest
@_spi(MeridianShaders) @testable import Meridian

final class GeometryDetailTests: XCTestCase {
    // Two charts meet at x=0. They share positions but not vertex indices,
    // UVs or normals. The square contains exactly 131,072 triangles.
    private static let panel: Mesh = {
        var builder = MeshBuilder(vertices: 2 * 129 * 257, triangles: 131_072)
        for side in 0...1 {
            let normal = normalized(V3(Float(side) * 0.1, 0, 1))
            for y in 0...256 {
                for x in 0...128 {
                    let u = Float(x) / 128, v = Float(y) / 256
                    let p = V3(u + Float(side) - 1, 2 * v - 1, 0)
                    let i = UInt32(builder.vertices.count)
                    builder.vertices.append(Vertex(position: p, normal: normal, uv: V2(u, v)))
                    if x > 0 && y > 0 { builder.quad(i - 130, i - 129, i, i - 1) }
                }
            }
        }
        return builder.build()
    }()
    private static let prepared = panel.preparingDetail()

    func testStaticLevelsKeepSplitChartsBoundariesAndStorageBudget() throws {
        let source = Self.panel, mesh = Self.prepared
        XCTAssertTrue(mesh.topology === source.topology)
        XCTAssertTrue(mesh.preparingDetail() === mesh)
        XCTAssertTrue(source.detailLevels.isEmpty)
        XCTAssertFalse(mesh.detailLevels.isEmpty)
        func payload(_ m: Mesh) -> Int {
            m.vertices.count * MemoryLayout<Vertex>.stride + m.indices.count * 4
        }
        var cost = 0, error: Float = 0, previous = mesh
        for level in mesh.detailLevels {
            let reduced = level.mesh
            XCTAssertGreaterThan(level.error, error)
            XCTAssertLessThanOrEqual(reduced.indices.count, previous.indices.count / 2)
            let seam = reduced.vertices.filter { $0.position.x == 0 }
            XCTAssertEqual(seam.filter { $0.uv.x == 0 && $0.normal.x > 0 }.count, 257)
            XCTAssertEqual(seam.filter { $0.uv.x == 1 && $0.normal.x == 0 }.count, 257)
            XCTAssertEqual(reduced.vertices.filter { abs($0.position.x) == 1 }.count, 514)
            XCTAssertTrue(reduced.vertices.allSatisfy { abs(length($0.normal) - 1) < 0.00001 })
            XCTAssertTrue(reduced.vertices.allSatisfy { abs($0.position.y - (2 * $0.uv.y - 1)) < 0.00001 })
            XCTAssertTrue(stride(from: 0, to: reduced.indices.count, by: 3).allSatisfy { i in
                let a = reduced.vertices[Int(reduced.indices[i])].position
                let b = reduced.vertices[Int(reduced.indices[i + 1])].position
                let c = reduced.vertices[Int(reduced.indices[i + 2])].position
                return cross(b - a, c - a).z > 0
            })
            cost += payload(reduced)
            error = level.error
            previous = reduced
        }
        cost += RasterPartition.storageBytes(indices: source.indices.count)
        XCTAssertLessThanOrEqual(cost, payload(source) / 2)
        XCTAssertTrue(Mesh(deforming: mesh, vertices: source.vertices).detailLevels.isEmpty)
        let small = Mesh.cube()
        XCTAssertTrue(small.preparingDetail() === small)
    }

    func testCollapsedDisplacementPeakCountsTowardErrorButDetachedShellSurvives() throws {
        var vertices = Self.panel.vertices
        vertices[10 * 129 + 10].position.z = 0.03
        // Mixed winding selects the fully 3D pass used for arbitrary scans.
        var indices = Self.panel.indices
        indices.swapAt(0,1)
        let displaced = Mesh(vertices: vertices, indices: indices).preparingDetail()
        let first = try XCTUnwrap(displaced.detailLevels.first)
        XCTAssertGreaterThanOrEqual(first.error, 0.03)
        XCTAssertEqual(Set(first.mesh.indices).count, first.mesh.vertices.count)

        // A separate closed tetrahedron cannot be dropped even when all
        // four of its vertices occupy the same quantized cell.
        let next = UInt32(vertices.count)
        for offset in [V3.zero, V3(0.001,0,0), V3(0,0.001,0), V3(0,0,0.001)] {
            vertices.append(Vertex(position: V3(-0.925,-0.925,0.02) + offset,
                                   normal: V3(0,0,1), uv: .zero))
        }
        let shell: [UInt32] = [0,2,1, 0,1,3, 0,3,2, 1,2,3]
        let full = Mesh(vertices: vertices, indices: Self.panel.indices + shell.map { $0 + next }).preparingDetail()
        XCTAssertTrue(full.detailLevels.isEmpty)
        XCTAssertNotNil(full.rasterPartition)
    }

    func testNoisyHeightFieldKeepsProjectedWindingAtEveryLevel() throws {
        var vertices = Self.panel.vertices
        var state: UInt32 = 8319
        for i in vertices.indices {
            state = state &* 1664525 &+ 1013904223
            vertices[i].position.z = Float(state) / Float(UInt32.max) * 0.08
        }
        let result = Mesh(vertices: vertices, indices: Self.panel.indices).preparingDetail()
        XCTAssertGreaterThan(try XCTUnwrap(result.detailLevels.first).error, 0.035)
        for level in result.detailLevels {
            let v = level.mesh.vertices, t = level.mesh.indices
            XCTAssertTrue(stride(from: 0, to: t.count, by: 3).allSatisfy { i in
                let p = v[Int(t[i])].position
                return cross(v[Int(t[i + 1])].position - p, v[Int(t[i + 2])].position - p).z > 0
            })
        }
    }

    func testRasterProjectionFOVAndNonuniformScaleKeepSourceQueriesExact() throws {
        let mesh = Self.prepared, first = try XCTUnwrap(mesh.detailLevels.first)
        let depth = 900 * first.error
        func scene(_ fov: Float = .pi / 2, _ scale: V3 = V3(repeating: 1)) -> RenderScene {
            let draw = Draw(mesh: mesh, material: Material(), offset: V3(0, 0, -depth), scale: scale)
            return RenderScene(camera: Camera(fovY: fov), draws: [draw])
        }
        var shot = scene()
        let low = try XCTUnwrap(shot.visibleDraws(aspect: 1, height: 1200).first)
        XCTAssertTrue(low.mesh === first.mesh)
        XCTAssertTrue(shot.visibleDraws(aspect: 1, height: 1200).first?.mesh === low.mesh)
        XCTAssertTrue(shot.allDraws.first?.mesh === mesh)
        XCTAssertTrue(shot.visibleDraws(aspect: 1).first?.mesh === mesh)
        XCTAssertTrue(shot.visibleDraws(aspect: 1, height: 2400).first?.mesh === mesh)
        XCTAssertTrue(scene(0.5).visibleDraws(aspect: 1, height: 1200).first?.mesh === mesh)
        XCTAssertTrue(scene(.pi / 2, V3(2, 1, 1)).visibleDraws(aspect: 1, height: 1200).first?.mesh === mesh)
        shot.geometryError = 0
        XCTAssertTrue(shot.visibleDraws(aspect: 1, height: 32).first?.mesh === mesh)
        XCTAssertTrue(shot.shadowCaster(shot.draws[0], texel: 10).mesh === mesh)
    }

    func testSurfaceMapsShadowsAndMirrorUseIndependentDetail() throws {
        let mesh = Self.prepared
        let map = try Texture2D(width: 1, height: 1, pixels: [V4(0.1,0.2,0.3,1)])
        let paint = Material(roughness: 0.45, albedo: map, normalMap: map, orm: map)
        let panel = Draw(mesh: mesh, material: paint, offset: V3(0, 0, -10))
        let water = Draw(mesh: .cube(), material: Material(kind: .water), offset: V3(0, -1, -10))
        var shot = RenderScene(camera: Camera(), draws: [panel, water], waterLevel: -1)
        shot.geometryError = 0.6
        let mirror = try XCTUnwrap(shot.reflection())
        XCTAssertEqual(mirror.geometryError, 0.6)
        XCTAssertTrue(shot.visibleDraws(aspect: 1, height: 4096).first?.mesh === mesh)
        let reduced = try XCTUnwrap(mirror.visibleDraws(aspect: 1, height: 96).first)
        XCTAssertLessThan(reduced.mesh.indices.count, mesh.indices.count)
        XCTAssertTrue(reduced.material.albedo === map && reduced.material.normalMap === map && reduced.material.orm === map)
        XCTAssertEqual(reduced.material.roughness, paint.roughness)
        XCTAssertTrue(shot.shadowCaster(panel, texel: 0.0001).mesh === mesh)
        XCTAssertLessThan(shot.shadowCaster(panel, texel: 1).mesh.indices.count, mesh.indices.count)
        for material in [Material(alphaCutoff: 0.4), Material(kind: .skin), Material(kind: .hair)] {
            let special = Draw(mesh: mesh, material: material, offset: panel.offset)
            XCTAssertTrue(shot.shadowCaster(special, texel: 10).mesh === mesh)
            let image = RenderScene(camera: shot.camera, draws: [special])
            XCTAssertTrue(image.visibleDraws(aspect: 1, height: 16).first?.mesh === mesh)
        }
    }

    func testOffCenterPartsUseTheirGeometryForCullingWithoutLosingCasters() throws {
        let shifted = Self.prepared.applyingTransform(scale: V3(repeating: 1), pitch: 0, roll: 0,
                                                     translation: V3(1000, 0, 0))
        let scale = V3(2, 0.5, 1)
        func panel(_ offset: V3) -> Draw { Draw(mesh: shifted, material: Material(), offset: offset, scale: scale) }
        let offscreen = panel(V3(0, 0, -10))
        let visible = panel(V3(-2000, 0, -10))
        let behind = panel(V3(-2000, 0, 1))
        let distant = panel(V3(-2000, 0, -100))
        let atEdge = panel(V3(-1988.5, 0, -10))
        var shot = RenderScene(camera: Camera(fovY: .pi / 2, far: 30), draws: [offscreen, visible, behind, distant, atEdge])
        XCTAssertEqual(shot.allDraws.count, 5)
        for tolerance: Float in [0, 1] {
            shot.geometryError = tolerance
            let selected = shot.visibleDraws(aspect: 1, height: 160)
            XCTAssertEqual(selected.map { $0.offset }, [visible.offset, atEdge.offset])
        }
        let grazing = Draw(mesh: Self.prepared, material: Material(), offset: V3(0,0,-0.2), yaw: 1.5)
        let close = RenderScene(camera: Camera(), draws: [grazing])
        XCTAssertTrue(close.visibleDraws(aspect: 1, height: 4).first?.mesh === grazing.mesh)
    }

    func testRasterSpansPreservePixelsAcrossSeamsAndClipping() throws {
        let mesh = Self.prepared, partition = try XCTUnwrap(mesh.rasterPartition)
        let tex = try Texture2D(width: 2, height: 2, pixels: [
            V4(0.2,0.8,0,1), V4(1,0,0.2,1), V4(0,0.4,1,1), V4(0.8,0.8,0.8,1)
        ])
        let paint = Material(albedo: tex)
        let cpu = SoftwareRenderer()
        let settings = try RenderSettings(width: 96, height: 64)
        let camera = Camera(yaw: 0.05, pitch: -0.12, fovY: 0.62, near: 0.08)
        let extent = tanf(camera.fovY * 0.5)
        for offset in [V3(0, 0, -0.46), V3(0.37, -0.42, -0.20), V3(-0.7, 0.65, -0.83)] {
            func panel(_ mesh: Mesh) -> Draw {
                Draw(mesh: mesh, material: paint, offset: offset, scale: V3(1.04,1.3,1), yaw: 0.52)
            }
            let view = RasterFrustum(panel(mesh), right: camera.right, up: camera.up, forward: camera.forward,
                                     slopes: V2(extent * settings.renderAspect, extent), near: camera.near, far: camera.far)
            var spans = [RasterSpan]()
            partition.select(mesh, view: view, into: &spans)
            XCTAssertFalse(spans.isEmpty)
            XCTAssertLessThan(spans.reduce(0) { $0 + $1.indices.count }, mesh.indices.count)
            XCTAssertTrue(spans.allSatisfy { span in
                mesh.indices[span.indices].allSatisfy { span.vertices.contains(Int($0)) }
            })
            func render(_ input: Mesh) -> [V3] {
                var shot = RenderScene(camera: camera, draws: [panel(input)], sunColor: .zero)
                shot.geometryError = 0
                return cpu.render(shot, settings: settings).pixels
            }
            XCTAssertTrue(render(mesh) == render(Self.panel))
        }
    }

    func testDisorderedSpansFallBackToOneVertexTransformPerSource() {
        let points: [V3] = [V3(-1,0,-2), V3(1,0,-2), V3(90,0,-2),
                            V3(91,0,-2), V3(91,1,-2), V3(0,1,-2)]
        var indices: [UInt32] = []
        for start in [0, 2, 0] {
            for _ in 0..<256 { indices += start == 0 ? [0,1,5] : [2,3,4] }
        }
        let mesh = Mesh(vertices: points.map { Vertex(position: $0, normal: V3(0,0,1), uv: .zero) }, indices: indices)
        let draw = Draw(mesh: mesh, material: Material(), offset: .zero)
        let eye = Camera()
        let view = RasterFrustum(draw, right: eye.right, up: eye.up, forward: eye.forward,
                                 slopes: V2(repeating: 1), near: 0.1, far: 50)
        var spans = [RasterSpan]()
        RasterPartition(mesh).select(mesh, view: view, into: &spans)
        XCTAssertEqual(spans.map { $0.indices }, [indices.indices])
        XCTAssertEqual(spans.map { $0.vertices }, [points.indices])
    }

    func testOffscreenSkinCanMoveIntoViewWithoutStaleStaticRanges() throws {
        typealias Object = [String: Any]
        let panel = Self.panel, count = panel.vertices.count
        var data = panel.vertices.withUnsafeBytes { Data($0) }
        let positions = data.count
        var weights = Data(count: 4 * count)
        for i in 0..<count { weights[i * 4] = 255 }
        data.append(weights)
        let faces = data.count
        panel.indices.withUnsafeBytes { data.append(contentsOf: $0) }
        let views: [Object] = [
            ["buffer": 0, "byteLength": positions, "byteStride": MemoryLayout<Vertex>.stride],
            ["buffer": 0, "byteOffset": positions, "byteLength": weights.count],
            ["buffer": 0, "byteOffset": faces, "byteLength": panel.indices.count * 4]
        ]
        let accessors: [Object] = [
            ["bufferView": 0, "type": "VEC3", "componentType": 5126, "count": count],
            ["bufferView": 0, "type": "VEC3", "componentType": 5126, "count": count,
             "byteOffset": try XCTUnwrap(MemoryLayout<Vertex>.offset(of: \.normal))],
            ["type": "VEC4", "componentType": 5121, "count": count],
            ["bufferView": 1, "type": "VEC4", "componentType": 5121, "count": count, "normalized": true],
            ["bufferView": 2, "type": "SCALAR", "componentType": 5125, "count": panel.indices.count]
        ]
        let uri = "data:application/octet-stream;base64," + data.base64EncodedString()
        let nodes: [Object] = [["translation": [0,0,8]], ["mesh": 0, "skin": 0]]
        let attrs = ["POSITION": 0, "NORMAL": 1, "JOINTS_0": 2, "WEIGHTS_0": 3]
        let primitive: Object = ["attributes": attrs, "indices": 4]
        let doc: Object = ["asset": ["version": "2.0"], "nodes": nodes, "skins": [["joints": [0]]],
                           "meshes": [["primitives": [primitive]]], "accessors": accessors, "bufferViews": views,
                           "buffers": [["byteLength": data.count, "uri": uri] as Object]]
        let model = try Model(data: JSONSerialization.data(withJSONObject: doc),
                              baseURL: FileManager.default.temporaryDirectory)
        let scene = try XCTUnwrap(model.scene)
        var pose = scene.poses
        pose[0].translation = V3(0,0,-4)
        let rest = model.parts[0].mesh, current = try scene.bake(local: pose, rest: model.parts)[0].mesh
        XCTAssertTrue(current.topology === rest.topology)
        XCTAssertTrue(current.detailLevels.isEmpty && rest.detailLevels.isEmpty)
        XCTAssertNil(rest.rasterPartition)
        XCTAssertNil(current.rasterPartition)
        let size = try RenderSettings(width: 32, height: 32)
        let paint = Material(color: .zero, emission: V3(4,0,0))
        func center(_ input: Mesh) -> V3 {
            let draw = Draw(mesh: input, material: paint, offset: .zero)
            let image = RenderScene(camera: Camera(), draws: [draw], sunColor: .zero, fogDensity: 0)
            return SoftwareRenderer().render(image, settings: size).pixels[16 * 32 + 16]
        }
        XCTAssertLessThan(center(rest).x, 1)
        XCTAssertGreaterThan(center(current).x, 3)
    }

    func testPackedStaticImportAppliesSparseBasesAndOverlays() throws {
        typealias Object = [String: Any]
        let attributes = ["POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2]
        var bytes = Data([0,1,2,2])
        let values: [Float] = [0,0,0, 1,0,0, 0,1,0, 0,0,2, 0,0, 1,0, 0,1, 0.25,0.75]
        values.withUnsafeBytes { bytes.append(contentsOf: $0) }
        let views: [Object] = [(0,3),(3,1),(4,36),(40,12),(52,24),(76,8)].map {
            ["buffer":0, "byteOffset":$0.0, "byteLength":$0.1]
        }
        func sparse(_ type: String, _ count: Int, _ key: Int, _ value: Int) -> Object {
            let data: Object = ["count":count, "indices":["bufferView":key,"componentType":5121],
                                "values":["bufferView":value]]
            return ["type":type,"count":3,"componentType":5126,"sparse":data]
        }
        var uv = sparse("VEC2", 1, 1, 5)
        uv["bufferView"] = 4
        let accessors = [sparse("VEC3", 3, 0, 2), sparse("VEC3", 1, 1, 3), uv]
        func decode() throws -> [Vertex] {
            let uri = "data:application/octet-stream;base64," + bytes.base64EncodedString()
            let object: Object = ["asset":["version":"2.0"], "nodes":[["mesh":0]], "accessors":accessors,
                                  "meshes":[["primitives":[["attributes":attributes]]]], "bufferViews":views,
                                  "buffers":[["uri":uri,"byteLength":bytes.count] as Object]]
            return try Model(data: JSONSerialization.data(withJSONObject: object),
                             baseURL: FileManager.default.temporaryDirectory).parts[0].mesh.vertices
        }
        let v = try decode()
        XCTAssertEqual(v.map(\.position), [.zero,V3(1,0,0),V3(0,1,0)])
        XCTAssertEqual(v.map(\.normal), [.zero,.zero,V3(0,0,1)])
        XCTAssertEqual(v.map(\.uv), [.zero,V2(1,0),V2(0.25,0.75)])
        bytes[3] = 3
        XCTAssertThrowsError(try decode())
    }

    func testRigidTiltAndUVEditsKeepAllLevelsButDoNotAddThemToGLB() throws {
        let mesh = Self.prepared
        let uv = UVMapping(scale: V2(2, 2), offset: V2(0.4, 0.7))
        let scale = V3(2, 1, 1)
        let transformed = mesh.mapped(uv, scale: scale).applyingTransform(scale: scale, pitch: 0.5, roll: 0.15)
        XCTAssertEqual(transformed.detailLevels.count, mesh.detailLevels.count)
        for (old, new) in zip(mesh.detailLevels, transformed.detailLevels) {
            XCTAssertEqual(new.error, old.error * 2)
            let a = old.mesh.vertices[0], b = new.mesh.vertices[0]
            XCTAssertLessThan(abs(b.uv.x - (2 * a.uv.x - 0.1)), 0.00001)
            XCTAssertNotEqual(a.position, b.position)
        }
        // A waterline through the tilted part must keep every crossing in
        // the source stream, including those exactly on a block boundary.
        let partition = try XCTUnwrap(transformed.rasterPartition)
        var spans = [RasterSpan(transformed)]
        partition.select(transformed, into: &spans) { $0.low.y <= 0 && $0.high.y >= 0 }
        XCTAssertFalse(spans.isEmpty)
        XCTAssertLessThan(spans.reduce(0) { $0 + $1.indices.count }, transformed.indices.count)
        let points = transformed.vertices, faces = transformed.indices
        XCTAssertTrue(stride(from: 0, to: faces.count, by: 3).allSatisfy { i in
            let a = points[Int(faces[i])].position.y, b = points[Int(faces[i + 1])].position.y
            let c = points[Int(faces[i + 2])].position.y
            return min(a,b,c) > 0 || max(a,b,c) < 0 || spans.contains { $0.indices.contains(i) }
        })
        partition.select(transformed, into: &spans) { $0.low.y > 10 }
        XCTAssertTrue(spans.isEmpty)
        let game = Game(terrain: false)
        game.register(mesh: mesh, as: "panel")
        try game.upsert(Entity(id: "billboard", mesh: "panel", position: D3(0, 0, -90)))
        let image = game.scene()
        XCTAssertLessThan(try XCTUnwrap(image.visibleDraws(aspect: 1, height: 128).first).mesh.indices.count, mesh.indices.count)
        let data = try game.exportGLB(entity: "billboard")
        let model = try Model(data: data, baseURL: FileManager.default.temporaryDirectory)
        XCTAssertEqual(model.parts.count, 1)
        let original = try XCTUnwrap(model.parts.first).mesh
        XCTAssertEqual(original.indices, mesh.indices)
        XCTAssertEqual(original.vertices.count, mesh.vertices.count)
        XCTAssertEqual(original.detailLevels.map { $0.mesh.indices.count }, mesh.detailLevels.map { $0.mesh.indices.count })
    }
}
