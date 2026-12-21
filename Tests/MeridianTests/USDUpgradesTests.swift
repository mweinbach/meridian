import Foundation
import XCTest
@testable import Meridian

final class USDUpgradesTests: XCTestCase {
    private typealias Object = [String: Any]

    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("meridian-usd-upg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// 3-joint hierarchical rigged bar (Root -> Mid -> Tip) with non-identity rest & inverseBind,
    /// blended skin weights, a morph target, and an animation covering translation, rotation and scale.
    private func articulatedRig() throws -> Model {
        var bytes = Data(), views: [Object] = [], accessors: [Object] = []
        func add(_ data: Data, _ type: String, _ component: Int, count: Int, extra: Object = [:]) -> Int {
            while !bytes.count.isMultiple(of: 4) { bytes.append(0) }
            views.append(["buffer": 0, "byteOffset": bytes.count, "byteLength": data.count])
            bytes += data
            accessors.append(["bufferView": views.count - 1, "count": count, "type": type, "componentType": component].merging(extra) { a, _ in a })
            return accessors.count - 1
        }
        func floats(_ v: [Float], _ type: String, _ count: Int, extra: Object = [:]) -> Int {
            add(v.withUnsafeBytes { Data($0) }, type, 5126, count: count, extra: extra)
        }
        // Vertical 3-segment strip: 8 vertices, 6 triangles.
        let pos: [Float] = [
            -0.25, 0.0, 0,   0.25, 0.0, 0,
            -0.25, 1.0, 0,   0.25, 1.0, 0,
            -0.25, 2.0, 0,   0.25, 2.0, 0,
            -0.20, 3.0, 0,   0.20, 3.0, 0,
        ]
        let norm: [Float] = Array(repeating: [0, 0, 1] as [Float], count: 8).flatMap { $0 }
        let uv: [Float] = [0, 0, 1, 0, 0, 0.33, 1, 0.33, 0, 0.66, 1, 0.66, 0, 1, 1, 1]
        let jIdx = Data([
            0, 0, 0, 0,  0, 0, 0, 0,
            0, 1, 0, 0,  0, 1, 0, 0,
            1, 2, 0, 0,  1, 2, 0, 0,
            2, 0, 0, 0,  2, 0, 0, 0,
        ])
        let jWgt: [Float] = [
            1.0, 0.0, 0, 0,  1.0, 0.0, 0, 0,
            0.7, 0.3, 0, 0,  0.5, 0.5, 0, 0,
            0.4, 0.6, 0, 0,  0.2, 0.8, 0, 0,
            1.0, 0.0, 0, 0,  1.0, 0.0, 0, 0,
        ]
        let delta: [Float] = [
            0, 0, 0,  0, 0, 0,
            0, 0, 0.2,  0, 0, 0.2,
            0, 0, 0.4,  0, 0, 0.4,
            0, 0, 0.6,  0, 0, 0.6,
        ]
        let idx = Data([
            0, 1, 3,  0, 3, 2,
            2, 3, 5,  2, 5, 4,
            4, 5, 7,  4, 7, 6,
        ])
        // Bind transforms at y = 0, y = 1.0, y = 2.0 (column-major inverseBindMatrices).
        let ibm: [Float] = [
            1, 0, 0, 0,  0, 1, 0, 0,  0, 0, 1, 0,  0, 0, 0, 1,
            1, 0, 0, 0,  0, 1, 0, 0,  0, 0, 1, 0,  0, -1, 0, 1,
            1, 0, 0, 0,  0, 1, 0, 0,  0, 0, 1, 0,  0, -2, 0, 1,
        ]
        let time = floats([0, 1], "SCALAR", 2, extra: ["min": [0], "max": [1]])
        let rootT = floats([0, 0, 0,  0.5, 0.25, -0.1], "VEC3", 2)
        // Rotate Mid around Z by 0.6 rad (glTF xyzw).
        let half = Float(0.3)
        let midR = floats([0, 0, 0, 1,  0, 0, sinf(half), cosf(half)], "VEC4", 2)
        let tipS = floats([1, 1, 1,  1.2, 0.85, 1.1], "VEC3", 2)
        let blend = floats([0, 0.75], "SCALAR", 2)

        let attrs = [
            "POSITION": floats(pos, "VEC3", 8, extra: ["min": [-0.25, 0, 0], "max": [0.25, 3, 0]]),
            "NORMAL": floats(norm, "VEC3", 8),
            "TEXCOORD_0": floats(uv, "VEC2", 8),
            "JOINTS_0": add(jIdx, "VEC4", 5121, count: 8),
            "WEIGHTS_0": floats(jWgt, "VEC4", 8),
        ]
        let deltaAcc = floats(delta, "VEC3", 8, extra: ["min": [0, 0, 0], "max": [0, 0, 0.6]])
        let doc: Object = [
            "asset": ["version": "2.0"],
            "scene": 0,
            "scenes": [["nodes": [0, 1]]],
            "nodes": [
                ["name": "Banner", "mesh": 0, "skin": 0],
                ["name": "Root", "children": [2], "translation": [0, 0, 0]],
                ["name": "Mid", "children": [3], "translation": [0, 1, 0]],
                ["name": "Tip", "translation": [0, 1, 0]],
            ],
            "meshes": [[
                "primitives": [[
                    "attributes": attrs,
                    "indices": add(idx, "SCALAR", 5121, count: 18),
                    "targets": [["POSITION": deltaAcc]]
                ]],
                "weights": [0]
            ] as Object],
            "skins": [["joints": [1, 2, 3], "inverseBindMatrices": floats(ibm, "MAT4", 3)]],
            "animations": [[
                "name": "Wave",
                "samplers": [
                    ["input": time, "output": rootT],
                    ["input": time, "output": midR],
                    ["input": time, "output": tipS],
                    ["input": time, "output": blend],
                ],
                "channels": [
                    ["sampler": 0, "target": ["node": 1, "path": "translation"]],
                    ["sampler": 1, "target": ["node": 2, "path": "rotation"]],
                    ["sampler": 2, "target": ["node": 3, "path": "scale"]],
                    ["sampler": 3, "target": ["node": 0, "path": "weights"]],
                ]
            ]],
            "buffers": [["byteLength": bytes.count, "uri": "data:application/octet-stream;base64," + bytes.base64EncodedString()]],
            "bufferViews": views,
            "accessors": accessors
        ]
        return try Model(data: JSONSerialization.data(withJSONObject: doc), baseURL: FileManager.default.temporaryDirectory)
    }

    func testUsdSkelExportImportRoundTrip() throws {
        let dir = try tempDir()
        let src = Game(seed: 1, terrain: false)
        src.register(model: try articulatedRig(), as: "banner")
        try src.upsert(Entity(id: "Hero", mesh: "banner", position: D3(1.5, 0, -2.0),
                              color: V3(0.85, 0.25, 0.2), animation: "Wave"))

        var exp = USDExportOptions()
        exp.start = 0; exp.end = 60; exp.frameRate = 30; exp.skeletons = true
        let usdaURL = dir.appendingPathComponent("hero.usda")
        try src.exportUSD(exp).write(to: usdaURL)

        let dst = Game(seed: 2, terrain: false)
        let projectRoot = dir.appendingPathComponent("proj")
        let report = try dst.importUSD(from: usdaURL, assetRoot: projectRoot, options: USDImportOptions(name: "HeroIn"))
        let skelKey = try XCTUnwrap(report.skeletons?.first)
        let clipName = try XCTUnwrap(report.poseClips?.first)
        let skel = try XCTUnwrap(dst.skeletons[skelKey])
        XCTAssertEqual(skel.joints.map(\.name), ["Root", "Mid", "Tip"])
        XCTAssertEqual(skel.joints.map(\.parent), [nil, "Root", "Mid"])
        XCTAssertEqual(skel.joints[1].position.y, 1.0, accuracy: 1e-4)
        XCTAssertEqual(skel.joints[2].position.y, 1.0, accuracy: 1e-4)

        let entity = try XCTUnwrap(dst.entities["Hero"])
        XCTAssertEqual(entity.position.x, 1.5, accuracy: 1e-5)
        XCTAssertEqual(entity.position.z, -2.0, accuracy: 1e-5)
        XCTAssertEqual(entity.animation, clipName)

        let model = try XCTUnwrap(dst.model(entity.mesh))
        let scene = try XCTUnwrap(model.scene)
        let rig = try XCTUnwrap(scene.rig)
        XCTAssertEqual(rig.links.count, 3)

        // Check inverseBindMatrices match original bind transforms.
        let srcSkin = try XCTUnwrap(src.model("banner")?.scene?.exportParts.first?.skin)
        let dstSkin = try XCTUnwrap(scene.exportParts.first?.skin)
        let srcIBM = try XCTUnwrap(srcSkin.inverseBind)
        let dstIBM = try XCTUnwrap(dstSkin.inverseBind)
        XCTAssertEqual(dstIBM.count, 3)
        for j in 0..<3 {
            XCTAssertLessThan(length(dstIBM[j].t - srcIBM[j].t), 1e-4)
            XCTAssertLessThan(length(dstIBM[j].x - srcIBM[j].x), 1e-4)
            XCTAssertLessThan(length(dstIBM[j].y - srcIBM[j].y), 1e-4)
            XCTAssertLessThan(length(dstIBM[j].z - srcIBM[j].z), 1e-4)
        }

        // Check skin weights round-trip (match vertices by position since triangulation order is preserved).
        let srcData = try XCTUnwrap(src.model("banner")?.scene?.exportParts.first?.primitive.bindData)
        let dstData = try XCTUnwrap(scene.exportParts.first?.primitive.bindData)
        XCTAssertEqual(dstData.vertices.count, srcData.vertices.count)
        for sv in srcData.vertices.indices {
            let sp = srcData.vertices[sv].position
            let match = try XCTUnwrap(dstData.vertices.indices.first { length(dstData.vertices[$0].position - sp) < 1e-4 })
            func weightMap(_ j: SIMD4<UInt16>, _ w: V4) -> [Int: Float] {
                var m: [Int: Float] = [:]
                for k in 0..<4 where w[k] > 0 { m[Int(j[k]), default: 0] += w[k] }
                return m
            }
            let wmA = weightMap(srcData.joints[0][sv], srcData.weights[0][sv])
            let wmB = weightMap(dstData.joints[0][match], dstData.weights[0][match])
            XCTAssertEqual(wmA.keys.sorted(), wmB.keys.sorted())
            for k in wmA.keys { XCTAssertEqual(wmA[k]!, wmB[k]!, accuracy: 1e-4) }
        }

        // Compare sampled animation poses at ticks 0, 15, 30, 45, 58.
        let srcRig = try XCTUnwrap(src.model("banner")?.scene?.rig)
        let srcRun = try src.fork()
        let dstRun = try dst.fork()
        var current = 0
        for target in [0, 15, 30, 45, 58] {
            if target > current {
                srcRun.step(ticks: target - current)
                dstRun.step(ticks: target - current)
                current = target
            }
            let pA = try srcRun.evaluatedPose("Hero", clock: srcRun.evaluationClock(sequence: nil, tick: nil)).local
            let pB = try dstRun.evaluatedPose("Hero", clock: dstRun.evaluationClock(sequence: nil, tick: nil)).local
            for name in ["Root", "Mid", "Tip"] {
                let iA = srcRig.links[try XCTUnwrap(srcRig.byName[name])].node
                let iB = rig.links[try XCTUnwrap(rig.byName[name])].node
                let dA = pA[iA].transform.decomposed
                let dB = pB[iB].transform.decomposed
                XCTAssertLessThan(length(dA.translation - dB.translation), 2e-2, "\(name) T at tick \(target)")
                let dotQ = abs(dA.rotation.x * dB.rotation.x + dA.rotation.y * dB.rotation.y
                    + dA.rotation.z * dB.rotation.z + dA.rotation.w * dB.rotation.w)
                XCTAssertGreaterThan(dotQ, 0.999, "\(name) R at tick \(target)")
                XCTAssertLessThan(length(dA.scale - dB.scale), 2e-2, "\(name) S at tick \(target)")
            }
        }

        // Test geomBindTransform + Z-up + centimetres + skel:joints palette remapping.
        let zupUSDA = """
        #usda 1.0
        (
            metersPerUnit = 0.01
            upAxis = "Z"
        )
        def SkelRoot "Arm" ( prepend apiSchemas = ["SkelBindingAPI"] )
        {
            rel skel:skeleton = <Skel>
            def Skeleton "Skel"
            {
                uniform token[] joints = ["Base", "Base/End"]
                uniform matrix4d[] restTransforms = [
                    ( (1,0,0,0), (0,1,0,0), (0,0,1,0), (0,0,0,1) ),
                    ( (1,0,0,0), (0,1,0,0), (0,0,1,0), (0,0,100,1) )
                ]
                uniform matrix4d[] bindTransforms = [
                    ( (1,0,0,0), (0,1,0,0), (0,0,1,0), (0,0,0,1) ),
                    ( (1,0,0,0), (0,1,0,0), (0,0,1,0), (0,0,100,1) )
                ]
            }
            def Mesh "Tri" ( prepend apiSchemas = ["SkelBindingAPI"] )
            {
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0, 1, 2]
                point3f[] points = [(0, 0, 0), (10, 0, 0), (0, 0, 100)]
                matrix4d primvars:skel:geomBindTransform = ( (1,0,0,0), (0,1,0,0), (0,0,1,0), (0,0,50,1) )
                uniform token[] skel:joints = ["Base/End", "Base"]
                int[] primvars:skel:jointIndices = [1, 1, 0] ( elementSize = 1 interpolation = "vertex" )
                float[] primvars:skel:jointWeights = [1, 1, 1] ( elementSize = 1 interpolation = "vertex" )
            }
        }
        """
        let zupURL = dir.appendingPathComponent("zup.usda")
        try Data(zupUSDA.utf8).write(to: zupURL)
        let zGame = Game(seed: 3, terrain: false)
        let zRep = try zGame.importUSD(from: zupURL, assetRoot: dir.appendingPathComponent("zproj"), options: USDImportOptions(name: "Arm"))
        let zSkel = try XCTUnwrap(zGame.skeletons[try XCTUnwrap(zRep.skeletons?.first)])
        let armWorld = USDAffine(try XCTUnwrap(zGame.presentedEntity("Arm")))
        // 100 cm along +Z in Z-up becomes 1.0 m in entity-local Z, and +1.0 m world Y via Arm's Z-up-to-Y-up entity rotation.
        XCTAssertEqual(armWorld.apply(D3(zSkel.joints[1].position)).y, 1.0, accuracy: 1e-4)
        let zMesh = try XCTUnwrap(zGame.model(try XCTUnwrap(zGame.entities["Arm"]?.mesh))?.scene?.exportParts.first?.primitive.bindData)
        // geomBindTransform shifts +50 cm in Z -> +0.5 m world Y (so min y ≈ 0.5, max y ≈ 1.5).
        let ys = zMesh.vertices.map { armWorld.apply(D3($0.position)).y }
        XCTAssertEqual(ys.min() ?? 0, 0.5, accuracy: 1e-4)
        XCTAssertEqual(ys.max() ?? 0, 1.5, accuracy: 1e-4)

        // Invalid out-of-range joint index fails atomically.
        let badUSDA = zupUSDA.replacingOccurrences(of: "int[] primvars:skel:jointIndices = [1, 1, 0]",
                                                   with: "int[] primvars:skel:jointIndices = [9, 1, 0]")
        let badURL = dir.appendingPathComponent("bad.usda")
        try Data(badUSDA.utf8).write(to: badURL)
        let badGame = Game(seed: 4, terrain: false)
        let badProj = dir.appendingPathComponent("badproj")
        XCTAssertThrowsError(try badGame.importUSD(from: badURL, assetRoot: badProj, options: USDImportOptions(name: "Bad")))
        XCTAssertTrue(badGame.entities.isEmpty)
        XCTAssertTrue(badGame.skeletons.isEmpty)
        XCTAssertTrue(badGame.poseClips.isEmpty)

        // skeletons = false falls back to static mesh.
        let staticGame = Game(seed: 5, terrain: false)
        var noSkel = USDImportOptions(name: "Static")
        noSkel.skeletons = false
        let staticRep = try staticGame.importUSD(from: usdaURL, assetRoot: dir.appendingPathComponent("sproj"), options: noSkel)
        XCTAssertNil(staticRep.skeletons)
        XCTAssertNil(staticRep.poseClips)
        XCTAssertNotNil(staticGame.entities["Hero"])
    }

    func testAnimatedUsdLuxAreaLightsRoundTrip() throws {
        let dir = try tempDir()
        let src = Game(seed: 1, terrain: false)

        func addLight(_ id: String, pos: D3, area: AreaLight) throws {
            var e = Entity(id: id, mesh: "cube", position: pos, hidden: true)
            e.areaLight = area
            try src.upsert(e)
        }
        try addLight("KeyRect", pos: D3(-2, 3, 2), area: AreaLight(shape: .rectangle, color: V3(1, 0.8, 0.6), intensity: 2, width: 1.5, height: 0.8, spread: 1.2))
        try addLight("RimDisk", pos: D3(2, 2.5, -2), area: AreaLight(shape: .disk, color: V3(0.4, 0.7, 1), intensity: 4, radius: 0.5))
        try addLight("FillSphere", pos: D3(0, 4, 0), area: AreaLight(shape: .sphere, color: V3(1, 1, 1), intensity: 1, radius: 0.25))
        try addLight("BarTube", pos: D3(0, 1.5, 3), area: AreaLight(shape: .tube, color: V3(0.2, 1, 0.5), intensity: 3, width: 2.0, radius: 0.1))
        try addLight("StaticRect", pos: D3(5, 2, 0), area: AreaLight(shape: .rectangle, color: V3(1, 1, 1), intensity: 5, width: 1, height: 1))

        func lin(_ a: Double, _ b: Double) -> Curve {
            Curve(keys: [CurveKey(tick: 0, value: a, interpolation: .linear), CurveKey(tick: 60, value: b, interpolation: .linear)])
        }
        let tracks: [PropertyTrack] = [
            PropertyTrack(target: .entity("KeyRect"), path: "position", channels: [lin(-2, 2), Curve(constant: 3), Curve(constant: 2)]),
            PropertyTrack(target: .entity("KeyRect"), path: "areaLight.intensity", channels: [lin(2, 10)]),
            PropertyTrack(target: .entity("KeyRect"), path: "areaLight.color", channels: [Curve(constant: 1), lin(0.8, 0.2), lin(0.6, 0.1)]),
            PropertyTrack(target: .entity("KeyRect"), path: "areaLight.width", channels: [lin(1.5, 3.5)]),
            PropertyTrack(target: .entity("KeyRect"), path: "areaLight.height", channels: [lin(0.8, 1.6)]),
            PropertyTrack(target: .entity("RimDisk"), path: "areaLight.radius", channels: [lin(0.5, 1.25)]),
            PropertyTrack(target: .entity("FillSphere"), path: "areaLight.radius", channels: [lin(0.25, 0.9)]),
            PropertyTrack(target: .entity("FillSphere"), path: "areaLight.intensity", channels: [lin(1, 8)]),
            PropertyTrack(target: .entity("BarTube"), path: "areaLight.width", channels: [lin(2.0, 4.0)]),
            PropertyTrack(target: .entity("BarTube"), path: "areaLight.radius", channels: [lin(0.1, 0.3)]),
            PropertyTrack(target: .entity("BarTube"), path: "areaLight.enabled", channels: [Curve(keys: [
                CurveKey(tick: 0, value: 1, interpolation: .constant),
                CurveKey(tick: 30, value: 0, interpolation: .constant)
            ])]),
        ]
        try src.setCutscene(Cutscene(duration: 60, cameras: [CameraKey(tick: 0, position: D3(0, 2, 6))], tracks: tracks), named: "lights")

        var exp = USDExportOptions(sequence: "lights")
        exp.start = 0; exp.end = 60; exp.frameRate = 30
        let pkg = try src.exportUSD(exp)
        XCTAssertTrue(pkg.layer.contains("def RectLight \"KeyRect\""))
        XCTAssertTrue(pkg.layer.contains("def DiskLight \"RimDisk\""))
        XCTAssertTrue(pkg.layer.contains("def SphereLight \"FillSphere\""))
        XCTAssertTrue(pkg.layer.contains("def CylinderLight \"BarTube\""))
        XCTAssertTrue(pkg.layer.contains("inputs:width.timeSamples"))
        XCTAssertTrue(pkg.layer.contains("inputs:height.timeSamples"))
        XCTAssertTrue(pkg.layer.contains("inputs:radius.timeSamples"))
        XCTAssertTrue(pkg.layer.contains("inputs:length.timeSamples"))
        XCTAssertTrue(pkg.layer.contains("inputs:intensity.timeSamples"))
        XCTAssertTrue(pkg.layer.contains("inputs:color.timeSamples"))
        // StaticRect should remain default (no timeSamples inside its block).
        let stage = try USDParser.parse(Data(pkg.layer.utf8))
        let staticPrim = try XCTUnwrap(stage.index["/World/StaticRect"])
        XCTAssertTrue(staticPrim.attributes["inputs:intensity"]?.samples.isEmpty == true)
        XCTAssertTrue(staticPrim.attributes["inputs:width"]?.samples.isEmpty == true)

        let url = dir.appendingPathComponent("lights.usda")
        try pkg.write(to: url)
        let dst = Game(seed: 2, terrain: false)
        var imp = USDImportOptions(name: "LightsIn")
        imp.sequence = "lightsBack"
        let rep = try dst.importUSD(from: url, assetRoot: dir.appendingPathComponent("proj"), options: imp)
        XCTAssertEqual(rep.sequence, "lightsBack")
        XCTAssertGreaterThanOrEqual(rep.tracks ?? 0, 10)

        let srcRun = try src.fork(); try srcRun.playCutscene("lights")
        let dstRun = try dst.fork(); try dstRun.playCutscene("lightsBack")
        var cur = 0
        for target in [0, 16, 32, 48, 58] {
            if target > cur {
                srcRun.step(ticks: target - cur)
                dstRun.step(ticks: target - cur)
                cur = target
            }
            for id in ["KeyRect", "RimDisk", "FillSphere", "BarTube"] {
                let a = try XCTUnwrap(srcRun.presentedEntity(id))
                let b = try XCTUnwrap(dstRun.presentedEntity(id))
                XCTAssertLessThan(length(V3(a.position - b.position)), 2e-2, "\(id) pos at \(target)")
                let la = try XCTUnwrap(a.areaLight), lb = try XCTUnwrap(b.areaLight)
                XCTAssertEqual(la.shape, lb.shape)
                let radA = la.color * la.intensity
                let radB = lb.color * lb.intensity
                XCTAssertLessThan(length(radA - radB), 0.1, "\(id) radiance at \(target)")
                XCTAssertEqual(la.width, lb.width, accuracy: 2e-2, "\(id) width at \(target)")
                XCTAssertEqual(la.height, lb.height, accuracy: 2e-2, "\(id) height at \(target)")
                XCTAssertEqual(la.radius, lb.radius, accuracy: 2e-2, "\(id) radius at \(target)")
                XCTAssertEqual(la.isEnabled, lb.isEnabled, "\(id) enabled at \(target)")
            }
        }
    }

    func testDomeLightEXRImportDiskUSDZAndValidation() throws {
        let dir = try tempDir()
        // Create a 32x16 gradient EXR sky panorama (warm horizon, blue zenith).
        let w = 32, h = 16
        var pixels = [V3](repeating: .zero, count: w * h)
        for y in 0..<h {
            let v = Float(y) / Float(h - 1)
            for x in 0..<w {
                let u = Float(x) / Float(w - 1)
                let sun = expf(-powf((u - 0.35) * 8, 2) - powf((v - 0.3) * 8, 2)) * 8.0
                pixels[y * w + x] = V3(0.15 + 0.65 * v + sun, 0.25 + 0.45 * v + sun * 0.85, 0.85 - 0.45 * v + sun * 0.5)
            }
        }
        var layers = ImageLayers(width: w, height: h)
        layers.set(rgb: nil, pixels)
        let exrURL = dir.appendingPathComponent("textures/env.exr")
        try FileManager.default.createDirectory(at: exrURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try layers.writeEXR(to: exrURL, compression: .preferred)
        let exrData = try Data(contentsOf: exrURL)

        let usda = """
        #usda 1.0
        (
            metersPerUnit = 1
            upAxis = "Y"
        )
        def Xform "World"
        {
            def DomeLight "Sky"
            {
                asset inputs:texture:file = @./textures/env.exr@
                token inputs:texture:format = "latlong"
                float inputs:intensity = 1.5
                float inputs:exposure = 1
                color3f inputs:color = (1, 0.9, 0.8)
                float xformOp:rotateY = 45
                uniform token[] xformOpOrder = ["xformOp:rotateY"]
            }
            def Mesh "Sphere"
            {
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0, 1, 2]
                point3f[] points = [(0,0,0), (1,0,0), (0,1,0)]
            }
        }
        """
        let usdaURL = dir.appendingPathComponent("dome.usda")
        try Data(usda.utf8).write(to: usdaURL)

        // Disk relative EXR import.
        let diskGame = Game(seed: 1, terrain: false)
        var opts = USDImportOptions(name: "DiskDome"); opts.dome = true
        let diskRep = try diskGame.importUSD(from: usdaURL, assetRoot: dir.appendingPathComponent("p1"), options: opts)
        XCTAssertEqual(diskRep.sky, true)
        let sky = try XCTUnwrap(diskGame.environment.skyLight)
        XCTAssertEqual(sky.intensity, 3.0, accuracy: 1e-4) // 1.5 * 2^1
        XCTAssertEqual(sky.rotation, Float(45.0 * .pi / 180.0), accuracy: 1e-4)
        XCTAssertEqual(sky.tint.y, 0.9, accuracy: 1e-4)
        XCTAssertNotNil(diskGame.environmentProbe(sky.map))

        // Inside .usdz with leading "./" entry name.
        let usdzURL = dir.appendingPathComponent("dome.usdz")
        try USDZip.archive([
            (name: "dome.usda", data: Data(usda.utf8)),
            (name: "./textures/env.exr", data: exrData),
        ]).write(to: usdzURL)
        let zipGame = Game(seed: 1, terrain: false)
        var zOpts = USDImportOptions(name: "ZipDome"); zOpts.dome = true
        let zipRep = try zipGame.importUSD(from: usdzURL, assetRoot: dir.appendingPathComponent("p2"), options: zOpts)
        XCTAssertEqual(zipRep.sky, true)
        XCTAssertEqual(zipGame.environment.skyLight?.intensity ?? 0, 3.0, accuracy: 1e-4)

        // Missing EXR, corrupt EXR, and out-of-range intensity warn cleanly and leave sky nil.
        let missingURL = dir.appendingPathComponent("missing.usda")
        try Data(usda.replacingOccurrences(of: "env.exr", with: "nope.exr").utf8).write(to: missingURL)
        let mGame = Game(seed: 1, terrain: false)
        let mRep = try mGame.importUSD(from: missingURL, assetRoot: dir.appendingPathComponent("p3"), options: opts)
        XCTAssertEqual(mRep.sky, false)
        XCTAssertNil(mGame.environment.skyLight)
        XCTAssertTrue(mRep.warnings.contains { $0.contains("nope.exr") })

        try Data("not an exr".utf8).write(to: dir.appendingPathComponent("textures/bad.exr"))
        let corruptURL = dir.appendingPathComponent("corrupt.usda")
        try Data(usda.replacingOccurrences(of: "env.exr", with: "bad.exr").utf8).write(to: corruptURL)
        let cGame = Game(seed: 1, terrain: false)
        let cRep = try cGame.importUSD(from: corruptURL, assetRoot: dir.appendingPathComponent("p4"), options: opts)
        XCTAssertEqual(cRep.sky, false)
        XCTAssertTrue(cRep.warnings.contains { $0.contains("bad.exr") && $0.contains("OpenEXR") })

        let hugeURL = dir.appendingPathComponent("huge.usda")
        try Data(usda.replacingOccurrences(of: "float inputs:exposure = 1", with: "float inputs:exposure = 20").utf8).write(to: hugeURL)
        let hGame = Game(seed: 1, terrain: false)
        let hRep = try hGame.importUSD(from: hugeURL, assetRoot: dir.appendingPathComponent("p5"), options: opts)
        XCTAssertEqual(hRep.sky, false)
        XCTAssertTrue(hRep.warnings.contains { $0.contains("0...10000") })

        // Render imported DomeLight EXR + UsdSkel scene PNG if requested.
        if let dumpDir = ProcessInfo.processInfo.environment["MERIDIAN_DUMP_PNG_DIR"] {
            let rigSrc = Game(seed: 1, terrain: false)
            rigSrc.register(model: try articulatedRig(), as: "banner")
            try rigSrc.upsert(Entity(id: "Hero", mesh: "banner", position: D3(0, 0, 0),
                                     color: V3(0.9, 0.25, 0.15), roughness: 0.3, animation: "Wave"))
            var rExp = USDExportOptions(); rExp.start = 0; rExp.end = 60; rExp.frameRate = 30; rExp.skeletons = true
            let rURL = dir.appendingPathComponent("render_hero.usda")
            try rigSrc.exportUSD(rExp).write(to: rURL)

            let scene = Game(seed: 7, terrain: false)
            scene.environment.sunColor = V3(1.2, 1.1, 0.9)
            try scene.upsert(Entity(id: "floor", mesh: "cube", position: D3(0, -0.25, 0),
                                    scale: V3(10, 0.5, 10), color: V3(0.22, 0.24, 0.28), roughness: 0.6))
            _ = try scene.importUSD(from: usdaURL, assetRoot: dir.appendingPathComponent("rp1"), options: opts)
            _ = try scene.importUSD(from: rURL, assetRoot: dir.appendingPathComponent("rp2"), options: USDImportOptions(name: "HeroR"))
            for id in ["World", "Sphere"] {
                if var placeholder = scene.entities[id] {
                    placeholder.hidden = true
                    try scene.upsert(placeholder)
                }
            }
            scene.environment.skyLight?.intensity = 1.0
            try scene.upsert(Entity(id: "Hero", mesh: scene.entities["Hero"]!.mesh, position: D3(0, 0, 0),
                                    color: V3(0.9, 0.25, 0.15), roughness: 0.25, animation: scene.entities["Hero"]!.animation))
            scene.step(ticks: 45)
            scene.camera = Camera(position: D3(0, 1.8, 5.2), yaw: 0, pitch: -0.08, fovY: 0.9)
            let settings = try RenderSettings(width: 400, height: 300, exposure: -0.8)
            let hdr = SoftwareRenderer().render(scene.scene(indirect: true, aspect: settings.renderAspect), settings: settings)
            let rgb = DisplayTransform.agx.rgb8(hdr, settings: settings)
            try HDRFrame.png(width: 400, height: 300, rgb: rgb, compress: true)
                .write(to: URL(fileURLWithPath: dumpDir).appendingPathComponent("usd-skel-dome-exr.png"))
        }
    }

    func testBinaryUSDCAutoConversionViaUSDCat() throws {
        #if os(macOS)
        guard let usdcat = USDImportBinary.findUSDCat() else {
            throw XCTSkip("usdcat is not installed on this Mac")
        }
        let dir = try tempDir()
        let src = Game(seed: 1, terrain: false)
        try src.upsert(Entity(id: "Crate", mesh: "cube", position: D3(2, 1, -3), color: V3(0.2, 0.6, 0.9)))
        var lamp = Entity(id: "Lamp", mesh: "cube", position: D3(0, 4, 0), hidden: true)
        lamp.areaLight = AreaLight(shape: .rectangle, color: V3(1, 0.9, 0.7), intensity: 6, width: 2, height: 1)
        try src.upsert(lamp)
        let usdaURL = dir.appendingPathComponent("crate.usda")
        try src.exportUSD().write(to: usdaURL)

        let usdcURL = dir.appendingPathComponent("crate.usdc")
        func runUSDCat(_ args: [String]) throws {
            let p = Process()
            p.executableURL = usdcat
            p.arguments = args
            p.standardInput = FileHandle.nullDevice
            let err = Pipe(); p.standardError = err
            try p.run()
            let errData = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0, String(decoding: errData, as: UTF8.self))
        }
        try runUSDCat(["-o", usdcURL.path, usdaURL.path])
        let usdcBytes = try Data(contentsOf: usdcURL)
        XCTAssertTrue(USDImportBinary.isBinary(usdcBytes), "expected PXR-USDC header")

        // Pure Foundation USDParser still refuses binary directly.
        XCTAssertThrowsError(try USDParser.parse(usdcBytes))

        // Direct .usdc import via usdcat auto-conversion.
        let dst = Game(seed: 2, terrain: false)
        let rep = try dst.importUSD(from: usdcURL, assetRoot: dir.appendingPathComponent("p1"), options: USDImportOptions(name: "Bin"))
        XCTAssertTrue(rep.entities.contains("Crate"))
        XCTAssertEqual(dst.entities["Crate"]?.position.x ?? 0, 2, accuracy: 1e-4)
        XCTAssertEqual(dst.entities["Lamp"]?.areaLight?.width ?? 0, 2, accuracy: 1e-4)

        // .usdz with binary .usdc root layer.
        let usdzURL = dir.appendingPathComponent("crate.usdz")
        try USDZip.archive([(name: "crate.usdc", data: usdcBytes)]).write(to: usdzURL)
        let zipDst = Game(seed: 3, terrain: false)
        let zipRep = try zipDst.importUSD(from: usdzURL, assetRoot: dir.appendingPathComponent("p2"), options: USDImportOptions(name: "BinZip"))
        XCTAssertTrue(zipRep.entities.contains("Crate"))

        // .usdz with .usda root referencing a binary .usdc layer.
        let subUSDA = dir.appendingPathComponent("sub.usda")
        try Data("""
        #usda 1.0
        (
            defaultPrim = "Sub"
            metersPerUnit = 1
            upAxis = "Y"
        )
        def Mesh "Sub"
        {
            int[] faceVertexCounts = [3]
            int[] faceVertexIndices = [0, 1, 2]
            point3f[] points = [(0,0,0), (1,0,0), (0,1,0)]
        }
        """.utf8).write(to: subUSDA)
        let subUSDC = dir.appendingPathComponent("sub.usdc")
        try runUSDCat(["-o", subUSDC.path, subUSDA.path])
        let wrapper = """
        #usda 1.0
        (
            metersPerUnit = 1
            upAxis = "Y"
        )
        def "Holder" ( references = @./sub.usdc@ ) {}
        """
        let refUSDZ = dir.appendingPathComponent("ref.usdz")
        try USDZip.archive([
            (name: "root.usda", data: Data(wrapper.utf8)),
            (name: "sub.usdc", data: try Data(contentsOf: subUSDC)),
        ]).write(to: refUSDZ)
        let refDst = Game(seed: 4, terrain: false)
        let refRep = try refDst.importUSD(from: refUSDZ, assetRoot: dir.appendingPathComponent("p3"), options: USDImportOptions(name: "RefZip"))
        XCTAssertTrue(refRep.entities.contains("Holder"))

        // Disabling convertBinary refuses cleanly.
        var noConv = USDImportOptions(name: "NoConv"); noConv.convertBinary = false
        XCTAssertThrowsError(try Game(seed: 5, terrain: false).importUSD(from: usdcURL, assetRoot: dir.appendingPathComponent("p4"), options: noConv))
        #else
        throw XCTSkip("usdcat auto-conversion is macOS-only")
        #endif
    }

    func testSkelRelativePathAndExtraChildAncestorTransform() throws {
        let dir = try tempDir()
        let usda = """
        #usda 1.0
        (
            metersPerUnit = 1
            upAxis = "Y"
        )
        def SkelRoot "Rig"
        {
            double3 xformOp:translate = (1, 0, 0)
            uniform token[] xformOpOrder = ["xformOp:translate"]

            def Skeleton "WrongSkel"
            {
                uniform token[] joints = ["WrongRoot"]
                uniform matrix4d[] bindTransforms = [( (1,0,0,0), (0,1,0,0), (0,0,1,0), (0,0,0,1) )]
                uniform matrix4d[] restTransforms = [( (1,0,0,0), (0,1,0,0), (0,0,1,0), (0,0,0,1) )]
            }

            def Skeleton "TargetSkel"
            {
                uniform token[] joints = ["TargetRoot"]
                uniform matrix4d[] bindTransforms = [( (1,0,0,0), (0,1,0,0), (0,0,1,0), (0,0,0,1) )]
                uniform matrix4d[] restTransforms = [( (1,0,0,0), (0,1,0,0), (0,0,1,0), (0,0,0,1) )]
            }

            def Xform "Group"
            {
                double3 xformOp:translate = (0, 5, 2)
                uniform token[] xformOpOrder = ["xformOp:translate"]

                def Mesh "Body"
                {
                    int[] faceVertexCounts = [3]
                    int[] faceVertexIndices = [0, 1, 2]
                    point3f[] points = [(0,0,0), (1,0,0), (0,1,0)]
                    int[] primvars:skel:jointIndices = [0, 0, 0] (elementSize = 1)
                    float[] primvars:skel:jointWeights = [1, 1, 1] (elementSize = 1)
                    rel skel:skeleton = <../../TargetSkel>
                }

                def Mesh "Prop"
                {
                    double3 xformOp:translate = (0, 1, -1)
                    uniform token[] xformOpOrder = ["xformOp:translate"]
                    int[] faceVertexCounts = [3]
                    int[] faceVertexIndices = [0, 1, 2]
                    point3f[] points = [(0,0,0), (1,0,0), (0,1,0)]
                }
            }
        }
        """
        let url = dir.appendingPathComponent("rel.usda")
        try Data(usda.utf8).write(to: url)
        let dst = Game(seed: 7, terrain: false)
        let rep = try dst.importUSD(from: url, assetRoot: dir.appendingPathComponent("out"), options: USDImportOptions(name: "Rel"))
        let skels = rep.skeletons ?? []
        XCTAssertTrue(skels.contains { $0.contains("TargetSkel") }, "Expected ../../TargetSkel, got \(skels)")
        XCTAssertFalse(skels.contains { $0.contains("WrongSkel") })
        let prop = try XCTUnwrap(dst.entities["Prop"], "Expected extra sibling Prop, got \(dst.entities.keys)")
        XCTAssertEqual(prop.parent, "Rig")
        // Local to Rig (1,0,0): Group (0,5,2) + Prop (0,1,-1) = (0,6,1).
        XCTAssertEqual(prop.position.x, 0.0, accuracy: 1e-6)
        XCTAssertEqual(prop.position.y, 6.0, accuracy: 1e-6)
        XCTAssertEqual(prop.position.z, 1.0, accuracy: 1e-6)
        let propWorld = try XCTUnwrap(dst.worldEntity("Prop")).position
        XCTAssertEqual(propWorld.x, 1.0, accuracy: 1e-6)
        XCTAssertEqual(propWorld.y, 6.0, accuracy: 1e-6)
        XCTAssertEqual(propWorld.z, 1.0, accuracy: 1e-6)
        // Body must not be imported twice as a static sibling.
        XCTAssertNil(dst.entities["Body"])
    }
}
