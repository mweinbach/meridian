import Foundation
import XCTest
@testable import Meridian

final class GLTFDualQuaternionTests: XCTestCase {
    private typealias Object = [String: Any]

    /// A 50/50 cross-section, a rigid attachment sharing its skin, and a
    /// mirrored flat-shaded triangle. Joint 2 has no nonzero weights.
    private func model(extras: Any? = ["meridianSkinning": "dualQuaternion"],
                       split: Bool = false, twistedAtRest: Bool = false) throws -> Model {
        var bytes = Data(), views: [Object] = [], accessors: [Object] = []
        func add(_ data: Data, _ type: String, _ format: Int) -> Int {
            views.append(["buffer": 0, "byteOffset": bytes.count, "byteLength": data.count])
            bytes += data
            accessors.append(["bufferView": views.count - 1, "count": 3, "type": type, "componentType": format])
            return accessors.count - 1
        }
        func floats(_ values: [Float], _ type: String = "VEC3") -> Int {
            add(values.withUnsafeBytes { Data($0) }, type, 5126)
        }
        func joints(_ j: [UInt8]) -> Int { add(Data(j + j + j), "VEC4", 5121) }
        func weights(_ w: [Float]) -> Int { floats(w + w + w, "VEC4") }
        let position = floats([1,0,0, 0,1,0, 0,0,1])
        let normal = floats([1,0,0, 1,0,0, 1,0,0])
        let delta = floats([0,1,0, 0,1,0, 0,1,0])
        var moving = ["POSITION": position, "NORMAL": normal]
        if split {
            moving["JOINTS_0"] = joints([2,2,0,2])
            moving["WEIGHTS_0"] = weights([0,0,0.5,0])
            moving["JOINTS_1"] = joints([2,1,2,2])
            moving["WEIGHTS_1"] = weights([0,0.5,0,0])
        } else {
            moving["JOINTS_0"] = joints([0,1,2,2])
            moving["WEIGHTS_0"] = weights([0.5,0.5,0,0])
        }
        let fixed = ["POSITION": position, "NORMAL": normal,
                     "JOINTS_0": joints([0,1,2,2]), "WEIGHTS_0": weights([1,0,0,0])]
        let primitives: [Object] = [moving, fixed].map {
            ["attributes": $0, "targets": [["POSITION": delta, "NORMAL": delta]]]
        }
        let meshes: [Object] = [["primitives": primitives], ["primitives": [["attributes": ["POSITION": position]]]]]
        let nodes: [Object] = [["mesh": 0, "skin": 0], [:], twistedAtRest ? ["rotation": [0,0,1,0]] : [:],
                               [:], ["mesh": 1, "scale": [-1,1,1]]]
        var skin: Object = ["joints": [1,2,3]]
        skin["extras"] = extras
        let uri = "data:application/octet-stream;base64," + bytes.base64EncodedString()
        let json: Object = ["asset": ["version": "2.0"], "nodes": nodes, "meshes": meshes, "skins": [skin],
                            "buffers": [["byteLength": bytes.count, "uri": uri] as Object],
                            "bufferViews": views, "accessors": accessors]
        return try Model(data: JSONSerialization.data(withJSONObject: json), baseURL: FileManager.default.temporaryDirectory)
    }

    func testHalfTurnRetainsRadiusAndReusesStaticGeometry() throws {
        let actor = try model()
        XCTAssertEqual(actor.skinnedPartIndices, [0, 1])
        XCTAssertTrue(Model(parts: actor.parts).skinnedPartIndices.isEmpty)
        let scene = try XCTUnwrap(actor.scene)
        var local = scene.poses
        local[2].rotation = V4(0,0,1,0)
        let parts = try scene.bake(local: local, rest: actor.parts)
        let mesh = parts[0].mesh
        XCTAssertLessThan(length(mesh.vertices[0].position - V3(0,1,0)), 1e-5)
        XCTAssertLessThan(length(mesh.vertices[1].position - V3(-1,0,0)), 1e-5)
        XCTAssertTrue(mesh.topology === actor.parts[0].mesh.topology)
        XCTAssertTrue(parts[1].mesh === actor.parts[1].mesh)
        XCTAssertTrue(parts[2].mesh === actor.parts[2].mesh)

        let otherExtras: [Any?] = [nil, "other exporter", ["meridianSkinning": 2], ["meridianSkinning": "unknown"]]
        for extras in otherExtras {
            let linear = try model(extras: extras, twistedAtRest: true)
            XCTAssertEqual(linear.parts[0].mesh.vertices[0].position, .zero)
        }
    }

    func testAntipodalAlignmentAcrossWeightSetsPreservesTranslation() throws {
        let actor = try model(split: true)
        let scene = try XCTUnwrap(actor.scene)
        var local = scene.poses
        let halfAngle = Float.pi * 50 / 180
        local[1].rotation = V4(0,0,sinf(halfAngle),cosf(halfAngle))
        local[2].rotation = V4(0,0,-sinf(halfAngle),cosf(halfAngle))
        local[1].translation = V3(2,3,4)
        local[2].translation = local[1].translation
        let parts = try scene.bake(local: local, rest: actor.parts)
        let vertex = parts[0].mesh.vertices[0]
        XCTAssertLessThan(length(vertex.position - V3(1,3,4)), 1e-5)
        XCTAssertLessThan(length(vertex.normal - V3(-1,0,0)), 1e-5)
    }

    func testMorphDeltasPrecedeSkinningAndPartialSamplesMatchFullBake() throws {
        let actor = try model()
        let scene = try XCTUnwrap(actor.scene)
        var local = scene.poses
        local[0].weights = [0.5]
        local[2].rotation = V4(0,0,1,0)
        let parts = try scene.bake(local: local, rest: actor.parts)
        let vertex = parts[0].mesh.vertices[0]
        XCTAssertLessThan(length(vertex.position - V3(-0.5,1,0)), 1e-5)
        XCTAssertLessThan(length(vertex.normal - normalized(V3(-0.5,1,0))), 1e-5)
        XCTAssertEqual(parts[1].mesh.vertices[0].position, V3(1,0.5,0))
        for part in parts.indices {
            let indices = [2,0,1,2]
            let points = try scene.samplePositions(part: part, indices: indices, local: local)
            XCTAssertEqual(points, indices.map { parts[part].mesh.vertices[$0].position })
        }
        XCTAssertThrowsError(try scene.samplePositions(part: 3, indices: [0], local: local))
        XCTAssertThrowsError(try scene.samplePositions(part: 0, indices: [-1], local: local))
    }

    func testNonRigidPaletteFallsBackAcrossAllPartsOfSkin() throws {
        let actor = try model(twistedAtRest: true)
        let scene = try XCTUnwrap(actor.scene)
        XCTAssertEqual(length(actor.parts[0].mesh.vertices[0].position), 1, accuracy: 1e-5)
        var local = scene.poses
        local[3].scale = V3(2,1,1)
        let parts = try scene.bake(local: local, rest: actor.parts)
        XCTAssertEqual(parts[0].mesh.vertices[0].position, .zero)
        XCTAssertEqual(try scene.samplePositions(part: 0, indices: [0], local: local), [.zero])
        var shear = GLTFAffine.identity, mirror = GLTFAffine.identity
        shear.x.y = 0.2
        mirror.z.z = -1
        XCTAssertNil(GLTFDualQuaternion(shear))
        XCTAssertNil(GLTFDualQuaternion(mirror))
    }

    func testAnimatedScaleKeepsAffinePositionsAndInverseTransposeNormals() throws {
        let actor = try model()
        let scene = try XCTUnwrap(actor.scene)
        var local = scene.poses
        local[0].weights = [0.5]
        local[1].scale = V3(2,1,1)
        local[2].scale = V3(2,1,1)
        let parts = try scene.bake(local: local, rest: actor.parts)
        let vertex = parts[0].mesh.vertices[0]
        XCTAssertEqual(vertex.position, V3(2,0.5,0))
        XCTAssertLessThan(length(vertex.normal - normalized(V3(1,1,0))), 1e-5)
    }

    func testUnitDualQuaternionAndRoundTripNearHalfTurns() throws {
        let unit = V3(repeating: 1)
        for axis in [V3(1,0,0), V3(0,1,0), V3(0,0,1), normalized(V3(1,2,3))] {
            let source = GLTFAffine.trs(V3(2,-3,4), V4(axis * sinf(1.56), cosf(1.56)), unit)
            let motion = try XCTUnwrap(GLTFDualQuaternion(source))
            let point = V3(3,2,-5)
            XCTAssertLessThan(length(motion.point(point) - source.point(point)), 1e-5)
            XCTAssertLessThan(length(motion.direction(point) - source.direction(point)), 1e-5)
            var blend = try XCTUnwrap(GLTFDualQuaternion(.identity))
            let ref = blend.real
            blend.scale(by: 0.3)
            blend.add(motion, weight: 0.7, alignedTo: ref)
            blend.normalize()
            XCTAssertEqual((blend.real * blend.real).sum(), 1, accuracy: 1e-5)
            XCTAssertEqual((blend.real * blend.dual).sum(), 0, accuracy: 1e-5)
        }
    }
}
