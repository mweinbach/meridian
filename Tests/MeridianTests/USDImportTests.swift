import XCTest
@testable import Meridian

final class USDImportTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-usd-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func scene() throws -> Game {
        let game = Game(seed: 3, terrain: false)
        game.register(texture: try Texture2D(width: 2, height: 2, pixels: [V4(1, 0, 0, 1), V4(0, 1, 0, 1), V4(0, 0, 1, 1), V4(1, 1, 1, 1)]), as: "checker")
        try game.setVisualMaterial(VisualMaterial(color: V3(0.8, 0.7, 0.6), roughness: 0.4, texture: "checker"), named: "Painted")
        var crate = Entity(id: "Crate", position: D3(1, 2, 3), scale: V3(2, 1, 1), yaw: 0.4)
        crate.visualMaterial = "Painted"
        try game.upsert(crate)
        var lid = Entity(id: "Crate Lid", mesh: "sphere", position: D3(0, 1, 0), parent: "Crate", pitch: 0.3)
        lid.visualMaterial = "steel"
        lid.light = PointLight(position: D3(0, 1, 0), color: V3(1, 0.5, 0.25), intensity: 12, radius: 6, cone: SpotCone(direction: V3(0, -1, 0)))
        try game.upsert(lid)
        var lamp = Entity(id: "Lamp", position: D3(-3, 0.5, 2), scale: V3(repeating: 0.5), roll: 0.2)
        lamp.emission = V3(4, 2, 1)
        lamp.metallic = 0.3
        try game.upsert(lamp)
        game.environment.lights = [PointLight(position: D3(0, 4, 0), intensity: 30, radius: 12)]
        game.camera = Camera(position: D3(0, 3, 9), yaw: 0.2, pitch: -0.1, fovY: 0.9, near: 0.05, far: 900)
        return game
    }

    private func gap<T: SIMD>(_ a: T, _ b: T) -> T.Scalar where T.Scalar: FloatingPoint {
        let d = a - b
        return Swift.max(d.max(), (-d).max())
    }

    private func assertClose(_ a: USDAffine, _ b: USDAffine, _ id: String, file: StaticString = #filePath, line: UInt = #line) {
        for (u, v) in [(a.x, b.x), (a.y, b.y), (a.z, b.z), (a.t, b.t)] {
            XCTAssertLessThan(gap(u, v), 1e-5, "\(id): \(a) vs \(b)", file: file, line: line)
        }
    }

    private func roundTrip(_ ext: String) throws -> (Game, Game, USDImportReport) {
        let original = try scene()
        let url = folder.appendingPathComponent("export/shot.\(ext)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try original.exportUSD().write(to: url)
        let project = folder.appendingPathComponent("project-\(ext)")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let fresh = Game(seed: 9, terrain: false)
        let report = try fresh.importUSD(from: url, assetRoot: project, options: USDImportOptions(name: "Shot"))
        return (original, fresh, report)
    }

    func testRoundTripKeepsHierarchyLooksLightsAndCamera() throws {
        for ext in ["usda", "usdz"] {
            let (original, imported, report) = try roundTrip(ext)
            XCTAssertEqual(Set(report.entities), ["Crate", "Crate Lid", "Lamp"], ext)
            XCTAssertEqual(imported.entities["Crate Lid"]?.parent, "Crate")
            for id in report.entities {
                assertClose(USDAffine(try XCTUnwrap(imported.presentedEntity(id))), USDAffine(try XCTUnwrap(original.presentedEntity(id))), id)
                let a = imported.appearance(of: imported.entities[id]!), b = original.appearance(of: original.entities[id]!)
                XCTAssertEqual(a.color, b.color, id)
                XCTAssertEqual(a.emission, b.emission, id)
                XCTAssertEqual(a.metallic, b.metallic, id)
                XCTAssertEqual(a.roughness, b.roughness, id)
                XCTAssertEqual(a.texture.flatMap(imported.texture)?.levels[0].pixels, b.texture.flatMap(original.texture)?.levels[0].pixels, id)
                let ma = imported.assets.meshes[imported.entities[id]!.mesh]!, mb = original.assets.meshes[original.entities[id]!.mesh]!
                XCTAssertEqual(ma.indices.count, mb.indices.count, id)
            }
            XCTAssertEqual(imported.entities["Crate Lid"]?.visualMaterial, "steel")
            XCTAssertEqual(imported.visualMaterial(named: "Painted")?.texture, "Shot/checker")
            let light = try XCTUnwrap(imported.entities["Crate Lid"]?.light), source = original.entities["Crate Lid"]!.light!
            XCTAssertLessThan(gap(light.position, source.position), 1e-6)
            XCTAssertLessThan(gap(light.color * light.intensity, source.color * source.intensity), 1e-5)
            XCTAssertEqual(light.radius, source.radius)
            XCTAssertLessThan(gap(light.cone!.direction, source.cone!.direction), 1e-6)
            XCTAssertEqual(light.cone!.outer, source.cone!.outer, accuracy: 1e-6)
            XCTAssertEqual(light.cone!.inner, source.cone!.inner, accuracy: 1e-6)
            XCTAssertEqual(imported.environment.lights.count, 1)
            XCTAssertEqual(imported.environment.sunDirection.x, original.environment.sunDirection.x, accuracy: 1e-6)
            XCTAssertLessThan(gap(imported.environment.sunColor, original.environment.sunColor), 1e-5)
            XCTAssertEqual(imported.camera.position, original.camera.position)
            XCTAssertEqual(imported.camera.yaw, original.camera.yaw, accuracy: 1e-5)
            XCTAssertEqual(imported.camera.pitch, original.camera.pitch, accuracy: 1e-5)
            XCTAssertEqual(imported.camera.fovY, original.camera.fovY, accuracy: 1e-5)
            XCTAssertTrue(report.warnings.isEmpty, "\(report.warnings)")
        }
    }

    func testImportedAssetsPersistWithTheProject() throws {
        let (_, imported, report) = try roundTrip("usdz")
        let project = folder.appendingPathComponent("project-usdz")
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.appendingPathComponent("models/Shot/Crate.obj").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.appendingPathComponent("textures/Shot/checker.png").path))
        let reloaded = Game(seed: 1, terrain: false)
        try reloaded.load(try imported.save(), assetRoot: project)
        XCTAssertEqual(Set(reloaded.entities.keys), Set(imported.entities.keys))
        XCTAssertEqual(reloaded.visualMaterials, imported.visualMaterials)
        XCTAssertEqual(Set(report.assets).subtracting(reloaded.assets.files.keys), [])
        // A second import under the same name would overwrite files, so it is refused without changes.
        let before = try imported.save()
        XCTAssertThrowsError(try imported.importUSD(from: folder.appendingPathComponent("export/shot.usdz"), assetRoot: project, options: USDImportOptions(name: "Shot")))
        XCTAssertEqual(try imported.save(), before)
    }

    /// A shared map stands in for an ORM only where the surface connects its channels.
    func testUnconnectedChannelsOfASharedMapChangeNothing() throws {
        for (name, unused) in [("dark", Float(0)), ("white", 1)] {
            let map = try Texture2D(width: 2, height: 2, pixels: Array(repeating: V4(unused, 0.5, unused, 1), count: 4))
            try map.png(sRGB: false).write(to: folder.appendingPathComponent(name + ".png"))
            let url = folder.appendingPathComponent(name + ".usda")
            try Data("""
            #usda 1.0
            def Mesh "Ball" {
                point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0, 1, 2]
                rel material:binding = </Steel>
            }
            def Material "Steel" {
                token outputs:surface.connect = </Steel/PBR.outputs:surface>
                def Shader "PBR" {
                    uniform token info:id = "UsdPreviewSurface"
                    float inputs:metallic = 1
                    float inputs:roughness.connect = </Steel/Map.outputs:g>
                    token outputs:surface
                }
                def Shader "Map" {
                    uniform token info:id = "UsdUVTexture"
                    asset inputs:file = @./\(name).png@
                    float outputs:g
                }
            }
            """.utf8).write(to: url)
            let game = Game(seed: 5, terrain: false)
            _ = try game.importUSD(from: url, assetRoot: folder, options: USDImportOptions(name: name))
            let look = try XCTUnwrap(game.entities["Ball"]?.visualMaterial.flatMap(game.visualMaterial(named:)), name)
            let key = try XCTUnwrap(look.orm, name)
            let orm = try XCTUnwrap(game.texture(key), name).levels[0][0]
            XCTAssertEqual(orm.x, 1, accuracy: 0.003, "\(name): nothing occludes")
            XCTAssertEqual(orm.y * look.roughness, 0.5, accuracy: 0.005, name)
            XCTAssertEqual(orm.z * look.metallic, 1, accuracy: 0.003, "\(name): still metal")
            XCTAssertEqual(key.hasSuffix("Steel_orm"), unused == 0, "a map that already fits is kept: \(key)")
        }
    }

    /// Maps too large to pack at full size are packed smaller, not dropped.
    func testOversizedMapsArePackedSmaller() throws {
        let map = try Texture2D(width: 8, height: 8, pixels: (0..<64).map { V4(0, $0 % 8 < 4 ? 0.25 : 0.75, 0.5, 1) })
        try map.png(sRGB: false).write(to: folder.appendingPathComponent("big.png"))
        let url = folder.appendingPathComponent("big.usda")
        try Data("""
        #usda 1.0
        def Material "Steel" {
            token outputs:surface.connect = </Steel/PBR.outputs:surface>
            def Shader "PBR" {
                uniform token info:id = "UsdPreviewSurface"
                float inputs:roughness.connect = </Steel/Map.outputs:g>
                float inputs:metallic.connect = </Steel/Map.outputs:b>
                token outputs:surface
            }
            def Shader "Map" {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @./big.png@
                float outputs:g
                float outputs:b
            }
        }
        """.utf8).write(to: url)
        let source = try USDSource(url: url)
        for (limit, size) in [(64, 8), (63, 4), (16, 4), (4, 2), (1, 1)] {
            var textures = USDTextureTable(prefix: "In"), warnings: [String] = []
            textures.packingLimit = limit
            let look = USDImportMaterial.material(try XCTUnwrap(source.layer.index["/Steel"]), source: source, textures: &textures, warnings: &warnings)
            XCTAssertEqual(warnings, [])
            XCTAssertNotNil(look.orm)
            let packed = try Texture2D(data: XCTUnwrap(textures.files.first).data, sRGB: false).levels[0]
            XCTAssertEqual([packed.width, packed.height], [size, size])
            let first = packed[0], last = packed[packed.count - 1]
            XCTAssertEqual(first.x, 1)
            XCTAssertEqual(first.z, 0.5, accuracy: 0.005)
            XCTAssertEqual(first.y, size == 1 ? 0.5 : 0.25, accuracy: 0.01)
            XCTAssertEqual(last.y, size == 1 ? 0.5 : 0.75, accuracy: 0.01)
        }
    }

    func testForeignZUpCentimetreStageWithNGonsAndSeparateMaps() throws {
        try Texture2D(width: 2, height: 1, pixels: [V4(0.25, 0.25, 0.25, 1), V4(0.75, 0.75, 0.75, 1)]).png(sRGB: false)
            .write(to: folder.appendingPathComponent("rough.png"))
        try Texture2D(width: 1, height: 1, pixels: [V4(1, 1, 1, 1)]).png(sRGB: false).write(to: folder.appendingPathComponent("metal.png"))
        let usda = """
        #usda 1.0
        (
            upAxis = "Z"
            metersPerUnit = 0.01
            defaultPrim = "Root"
        )
        def Xform "Root"
        {
            def Xform "Tower" (
                kind = "component"
            )
            {
                double3 xformOp:translate = (0, 0, 100)
                float3 xformOp:rotateXYZ = (0, 0, 90)
                float3 xformOp:scale = (2, 2, 2)
                uniform token[] xformOpOrder = ["xformOp:translate", "xformOp:rotateXYZ", "xformOp:scale"]
                def Mesh "Shape" (
                    prepend apiSchemas = ["MaterialBindingAPI"]
                )
                {
                    int[] faceVertexCounts = [4, 5]
                    int[] faceVertexIndices = [0, 1, 2, 3, 4, 5, 6, 7, 8]
                    point3f[] points = [(0, 0, 0), (10, 0, 0), (10, 10, 0), (0, 10, 0), (0, 0, 5), (10, 0, 5), (12, 5, 5), (10, 10, 5), (0, 10, 5)]
                    texCoord2f[] primvars:st = [(0, 0), (1, 1)] (
                        interpolation = "faceVarying"
                    )
                    int[] primvars:st:indices = [0, 1, 1, 0, 0, 1, 1, 0, 0]
                    rel material:binding = </Root/Looks/Brushed>
                }
            }
            def Scope "Looks"
            {
                def Material "Brushed"
                {
                    token outputs:surface.connect = </Root/Looks/Brushed/PBR.outputs:surface>
                    def Shader "PBR"
                    {
                        uniform token info:id = "UsdPreviewSurface"
                        color3f inputs:diffuseColor = (0.2, 0.4, 0.6)
                        float inputs:roughness.connect = </Root/Looks/Brushed/Rough.outputs:r>
                        float inputs:metallic.connect = </Root/Looks/Brushed/Metal.outputs:r>
                        token outputs:surface
                    }
                    def Shader "Rough"
                    {
                        uniform token info:id = "UsdUVTexture"
                        asset inputs:file = @./rough.png@
                        float outputs:r
                    }
                    def Shader "Metal"
                    {
                        uniform token info:id = "UsdUVTexture"
                        asset inputs:file = @metal.png@
                        float outputs:r
                    }
                }
            }
            def SphereLight "Bulb"
            {
                float inputs:intensity = 5
                float inputs:exposure = 1
                double3 xformOp:translate = (0, 300, 200)
                uniform token[] xformOpOrder = ["xformOp:translate"]
            }
            def DomeLight "Env"
            {
            }
            def Camera "Cam"
            {
                float focalLength = 35
                float verticalAperture = 20
                float2 clippingRange = (1, 100000)
                double3 xformOp:translate = (0, -500, 100)
                float3 xformOp:rotateXYZ = (90, 0, 0)
                uniform token[] xformOpOrder = ["xformOp:translate", "xformOp:rotateXYZ"]
            }
        }
        """
        let url = folder.appendingPathComponent("tower.usda")
        try Data(usda.utf8).write(to: url)
        let game = Game(seed: 2, terrain: false)
        let report = try game.importUSD(from: url, assetRoot: folder.appendingPathComponent("project"), options: USDImportOptions(name: "Tower"))
        XCTAssertEqual(report.entities, ["Tower"])
        XCTAssertTrue(report.warnings.contains { $0.contains("DomeLight") || $0.contains("dome") })
        let tower = try XCTUnwrap(game.entities["Tower"])
        // Z-up centimetres: 100 cm up the Z axis is one metre up Meridian's Y.
        XCTAssertLessThan(gap(tower.position, D3(0, 1, 0)), 1e-9)
        XCTAssertEqual(tower.scale, V3(repeating: 2))
        let mesh = try XCTUnwrap(game.assets.meshes["Tower/Tower"])
        XCTAssertEqual(mesh.indices.count, (2 + 3) * 3)
        let world = USDAffine(try XCTUnwrap(game.presentedEntity("Tower")))
        // The pentagon's (12, 5, 5) cm corner: rotated 90° about up, scaled 2, lifted 1 m.
        let corner = world.apply(D3(mesh.vertices.map { D3($0.position) }.max { $0.x < $1.x }!))
        XCTAssertLessThan(gap(corner, D3(-0.1, 1.1, -0.24)), 1e-5, "\(corner)")
        let look = try XCTUnwrap(game.visualMaterial(named: "Brushed"))
        XCTAssertEqual(look.color, V3(0.2, 0.4, 0.6))
        XCTAssertEqual(look.roughness, 1)
        XCTAssertEqual(look.metallic, 1)
        let orm = try XCTUnwrap(look.orm.flatMap(game.texture))
        XCTAssertEqual(orm.levels[0].width, 2)
        XCTAssertEqual(orm.levels[0][0].y, 0.25, accuracy: 0.01)
        XCTAssertEqual(orm.levels[0][1].z, 1, accuracy: 0.01)
        XCTAssertEqual(game.environment.lights.last?.position ?? .zero, D3(0, 2, -3))
        XCTAssertEqual(game.environment.lights.last?.intensity, 10)
        XCTAssertLessThan(gap(game.camera.position, D3(0, 1, 5)), 1e-9)
        XCTAssertEqual(game.camera.yaw, 0, accuracy: 1e-6)
        XCTAssertEqual(game.camera.pitch, 0, accuracy: 1e-6)
        XCTAssertEqual(game.camera.near, 0.01, accuracy: 1e-6)
        XCTAssertEqual(game.camera.fovY, 2 * atanf(10.0 / 35.0), accuracy: 1e-6)
    }

    func testBinaryUSDIsRefusedClearly() throws {
        let crate = folder.appendingPathComponent("crate.usdc")
        try Data("PXR-USDC".utf8 + [0, 0, 0, 0]).write(to: crate)
        let game = Game(seed: 2, terrain: false)
        XCTAssertThrowsError(try game.importUSD(from: crate, assetRoot: folder, options: USDImportOptions(name: "C"))) {
            let msg = "\($0)"
            XCTAssertTrue(msg.contains("Binary USD (.usdc)"), msg)
            XCTAssertTrue(msg.contains("not supported") || msg.contains("usdcat"), msg)
        }
        var noConvert = USDImportOptions(name: "C")
        noConvert.convertBinary = false
        XCTAssertThrowsError(try game.importUSD(from: crate, assetRoot: folder, options: noConvert)) {
            XCTAssertTrue("\($0)".contains("Binary USD (.usdc) is not supported"), "\($0)")
        }
        let zipped = folder.appendingPathComponent("crate.usdz")
        try USDZip.archive([(name: "crate.usdc", data: Data("PXR-USDC".utf8))]).write(to: zipped)
        XCTAssertThrowsError(try game.importUSD(from: zipped, assetRoot: folder, options: USDImportOptions(name: "C"))) {
            XCTAssertTrue("\($0)".contains(".usdc"), "\($0)")
        }
        XCTAssertTrue(game.entities.isEmpty)
    }

    func testParserRetainsMetadataSamplesArcsAndVariants() throws {
        let layer = try USDParser.parse(Data("""
        #usda 1.0
        (
            doc = \"\"\"multi
        line\"\"\"
            subLayers = [@base.usda@]
        )
        over "Extra" { }
        class "Proto" { float a = 1 }
        def Xform "A" (
            references = @other.usda@</B>
            customData = { dictionary nested = { int n = 3 } string label = "x" }
        )
        {
            float3 v.timeSamples = { 0: (1, 2, 3), 10.5: (4, 5, 6), }
            custom string[] tags = ["a", "b"] (doc = "note")
            variantSet "look" = { "red" { float c = 1 } }
            prepend rel targets = [</A>, </B>]
        }
        """.utf8))
        XCTAssertEqual(layer.metadata["doc"]?.text, "multi\nline")
        let a = try XCTUnwrap(layer.index["/A"])
        XCTAssertEqual(a.attributes["v"]?.samples.map(\.time), [0, 10.5])
        XCTAssertEqual(a.attributes["v"]?.value(at: 11)?.v3, D3(4, 5, 6))
        XCTAssertEqual(a.attributes["tags"]?.value, .list([.string("a"), .string("b")]))
        XCTAssertEqual(a.relationships["targets"], ["/A", "/B"])
        XCTAssertNil(layer.index["/Proto"])
        XCTAssertEqual(a.arcs["references"]?.first?.arcs, [USDArc(file: "other.usda", target: "/B")])
        XCTAssertEqual(a.variants["look"]?["red"]?.attributes["c"]?.value, .number(1))
        XCTAssertEqual(layer.warnings, [])
        XCTAssertThrowsError(try USDParser.parse(Data("#usda 1.0\ndef Xform \"A\" {".utf8)))
        for truncated in ["def Xform \"A\" { variantSet \"v\" = ", "def Xform \"A\" ( doc = ", "def Mesh \"M\" { int[] a = [1, 2",
                          "def Xform \"A\" { float3 v.timeSamples = { 0: (1, 2", "(\n customData = { int n = "] {
            XCTAssertThrowsError(try USDParser.parse(Data(("#usda 1.0\n" + truncated).utf8)), truncated)
        }
        let deep = "#usda 1.0\ndef Xform \"A\" { float a = " + String(repeating: "(", count: 100_000) + " }"
        XCTAssertThrowsError(try USDParser.parse(Data(deep.utf8)))
    }
}
