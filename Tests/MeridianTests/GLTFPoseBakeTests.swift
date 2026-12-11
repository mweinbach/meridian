import Foundation
import XCTest
@testable import Meridian

final class GLTFPoseBakeTests: XCTestCase {
    func testWorkerLimitReservesCPUsAndRequiresEnoughWork() {
        XCTAssertEqual(GLTFPoseJob.workerLimit(vertices: 79_999, processors: 32), 1)
        XCTAssertEqual(GLTFPoseJob.workerLimit(vertices: 200_000, processors: 3), 1)
        #if canImport(Dispatch)
        XCTAssertEqual(GLTFPoseJob.workerLimit(vertices: 80_000, processors: 8), 2)
        XCTAssertEqual(GLTFPoseJob.workerLimit(vertices: 230_848, processors: 6), 3)
        XCTAssertEqual(GLTFPoseJob.workerLimit(vertices: 230_848, processors: 36), 4)
        #endif
    }

    /// Eight instances with independent morph weights. Each has one part
    /// attached to each joint so a single moving joint leaves alternating
    /// static parts in the output and still exceeds the parallel threshold.
    private func actor() throws -> Model {
        typealias Object = [String: Any]
        let count = 10_002
        var bytes = Data(), views: [Object] = [], accessors: [Object] = []
        func add(_ data: Data, _ type: String, _ component: Int, normalized: Bool = false) -> Int {
            views.append(["buffer": 0, "byteOffset": bytes.count, "byteLength": data.count])
            bytes += data
            accessors.append(["bufferView": views.count - 1, "count": count, "type": type,
                              "componentType": component, "normalized": normalized])
            return accessors.count - 1
        }
        let points = [Float](repeating: 1, count: count * 3)
        let position = add(points.withUnsafeBytes { Data($0) }, "VEC3", 5126)
        var weights = Data(count: count * 4)
        for i in 0..<count { weights[4 * i] = 255 }
        let weight = add(weights, "VEC4", 5121, normalized: true)
        let primitives: [Object] = [UInt8(0), 1].map { joint in
            let index = add(Data(repeating: joint, count: count * 4), "VEC4", 5121)
            let attributes = ["POSITION": position, "NORMAL": position, "WEIGHTS_0": weight, "JOINTS_0": index]
            return ["attributes": attributes, "targets": [["POSITION": position]]]
        }
        let skin: Object = ["joints": [0,1], "extras": ["meridianSkinning": "dualQuaternion"]]
        var nodes: [Object] = [[:], [:]]
        for i in 0..<8 { nodes.append(["mesh": 0, "skin": 0, "weights": [Float(i) / 8]]) }
        let uri = "data:application/octet-stream;base64," + bytes.base64EncodedString()
        let document: Object = ["asset": ["version": "2.0"], "nodes": nodes, "skins": [skin],
                                "meshes": [["primitives": primitives]], "accessors": accessors,
                                "buffers": [["uri": uri, "byteLength": bytes.count] as Object], "bufferViews": views]
        return try Model(data: JSONSerialization.data(withJSONObject: document), baseURL: FileManager.default.temporaryDirectory)
    }

    func testLargePoseMatchesSerialBakeAndKeepsStaticParts() throws {
        let model = try actor()
        let scene = try XCTUnwrap(model.scene)
        var local = scene.poses
        local[0].translation = V3(1,2,3)
        // A bake without rest parts always uses the serial import path.
        let serial = try scene.bake(local: local, rest: [])
        let posed = try scene.bake(local: local, rest: model.parts)
        XCTAssertEqual(posed.count, 16)
        for i in posed.indices {
            let mesh = posed[i].mesh
            XCTAssertEqual(mesh === model.parts[i].mesh, i % 2 == 1)
            XCTAssertTrue(mesh.topology === model.parts[i].mesh.topology)
            XCTAssertTrue(zip(mesh.vertices, serial[i].mesh.vertices).allSatisfy {
                $0.position == $1.position && $0.normal == $1.normal && $0.uv == $1.uv
            })
        }
    }

    func testWorkerFailureThrowsWithoutPoisoningTheNextPose() throws {
        let model = try actor()
        let scene = try XCTUnwrap(model.scene)
        var local = scene.poses
        local[0].translation = V3(1,0,0)
        local[1].translation = V3(0,2,0)
        local[6].weights = [.greatestFiniteMagnitude]
        XCTAssertThrowsError(try scene.bake(local: local, rest: model.parts)) { error in
            XCTAssertEqual((error as? GLTFError)?.reason, "Non-finite transformed vertex")
        }
        local[6].weights = scene.poses[6].weights
        let recovered = try scene.bake(local: local, rest: model.parts)
        for i in recovered.indices {
            let source = V3(repeating: 1 + Float(i / 2) / 8)
            XCTAssertEqual(model.parts[i].mesh.vertices[0].position, source)
            XCTAssertEqual(recovered[i].mesh.vertices[0].position, source + local[i % 2].translation)
        }
    }

    @MainActor func testConcurrentCopiesKeepIndependentPoseResults() async throws {
        let model = try actor(), copy = model
        let scene = try XCTUnwrap(model.scene)
        let first = Task.detached {
            var pose = scene.poses
            pose[0].translation = V3(5,0,0)
            return try scene.bake(local: pose, rest: model.parts)
        }
        var pose = scene.poses
        pose[1].translation = V3(0,0,-2)
        let b = try scene.bake(local: pose, rest: copy.parts)
        let a = try await first.value
        for i in model.parts.indices {
            let rest = model.parts[i].mesh
            let even = i.isMultiple(of: 2)
            XCTAssertEqual(a[i].mesh === rest, !even)
            XCTAssertEqual(b[i].mesh === rest, even)
            let moved = even ? a[i].mesh : b[i].mesh
            let offset = even ? V3(5,0,0) : V3(0,0,-2)
            XCTAssertEqual(moved.vertices[0].position, rest.vertices[0].position + offset)
        }
    }
}
