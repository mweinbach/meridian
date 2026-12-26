import XCTest
@testable import Meridian

final class USDCompositionTests: XCTestCase {
    private var folder: URL!
    private let face = """
    def Mesh "Face" {
        int[] faceVertexCounts = [3]
        int[] faceVertexIndices = [0,1,2]
        point3f[] points = [(0,0,0),(1,0,0),(0,1,0)]
    }
    """

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    @discardableResult
    private func write(_ name: String, _ text: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(("#usda 1.0\n" + text).utf8).write(to: url)
        return url
    }

    func testReferenceGraftsOnlyNamedPrimAndRetainsPlacement() throws {
        let asset = try write("asset.usda", """
        (metersPerUnit = 1)
        def Xform "Prop" {
            double3 xformOp:translate = (2,0,0)
            uniform token[] xformOpOrder = ["xformOp:translate"]
            \(face)
        }
        def Xform "Other" {}
        """)
        let standalone = Game(seed: 1, terrain: false)
        let direct = try standalone.importUSD(from: asset, assetRoot: folder, options: USDImportOptions(name: "Direct"))
        XCTAssertEqual(direct.entities, ["Prop"])
        XCTAssertEqual(direct.warnings, [])
        let stage = try write("stage.usda", """
        (metersPerUnit = 1)
        def Xform "Set" {
            double3 xformOp:translate = (0,4,0)
            uniform token[] xformOpOrder = ["xformOp:translate"]
            def Xform "Copy" (references = @./asset.usda@</Prop>) {}
        }
        \(face)
        """)
        let game = Game(seed: 1, terrain: false)
        let result = try game.importUSD(from: stage, assetRoot: folder, options: USDImportOptions(name: "R"))
        XCTAssertEqual(result.warnings, [])
        XCTAssertEqual(game.entities["Copy"]?.position, D3(2, 4, 0))
        XCTAssertEqual(result.entities, ["Copy", "Face"])
        XCTAssertEqual(result.assets.count, 1)
        let only = try write("only.usda", """
        (metersPerUnit = 1)
        def Xform "Only" (references = @./asset.usda@</Prop>) {}
        """)
        let imported = try game.importUSD(from: only, assetRoot: folder, options: USDImportOptions(name: "OnlyRef"))
        XCTAssertEqual(imported.entities, ["Only"])
        XCTAssertEqual(imported.warnings, [])
    }

    func testSubLayerOverSelectsVariantOnPayloadAndOverridesSampledTransform() throws {
        try write("models/prop.usda", """
        (defaultPrim = "Prop")
        def Xform "Prop" (
            variants = { string style = "bad" }
            prepend variantSets = "style"
        ) {
            variantSet "style" = {
                "bad" { def Mesh "Invalid" {} }
                "good" { \(face) }
            }
        }
        """)
        try write("layers/scene.usda", """
        def Xform "Set" {
            def Xform "Item" (prepend payload = @../models/prop.usda@) {
                double3 xformOp:translate.timeSamples = { 0: (0,0,0), 1: (9,0,0) }
                uniform token[] xformOpOrder = ["xformOp:translate"]
            }
        }
        """)
        let stage = try write("stage.usda", """
        (
            metersPerUnit = 1
            subLayers = [@layers/scene.usda@ (offset = 10; scale = 2)]
        )
        over "Set" {
            over "Item" (variants = { string style = "good" }) {
                double3 xformOp:translate = (4,5,6)
            }
        }
        """)
        let game = Game(seed: 1, terrain: false)
        let report = try game.importUSD(from: stage, assetRoot: folder, options: USDImportOptions(name: "V"))
        XCTAssertEqual(report.warnings, [])
        XCTAssertEqual(report.entities, ["Item"])
        XCTAssertEqual(game.entities["Item"]?.position, D3(4, 5, 6))
        let layer = try USDSource(url: stage).layer
        XCTAssertNil(layer.index["/Set/Item/Invalid"])
        XCTAssertNotNil(layer.index["/Set/Item/Face"])
        XCTAssertEqual(layer.index["/Set/Item"]?.attributes["xformOp:translate"]?.samples.count, 0)
    }

    func testMissingAndCyclicArcsPreserveLocalGeometryWithDiagnostics() throws {
        try write("loop.usda", """
        (subLayers = [@stage.usda@])
        def Xform "Back" (references = @stage.usda@</Cycle>) {}
        """)
        let stage = try write("stage.usda", """
        (subLayers = [@loop.usda@, @absent.usda@])
        def Xform "Cycle" (references = @loop.usda@</Back>) {}
        def Xform "Nothing" (payload = @missing.usda@) {}
        def Xform "Bad" (references = @../outside.usda@</Root>) {}
        def Xform "Unresolved" (references = @loop.usda@</Missing>) {}
        \(face)
        """)
        let game = Game(seed: 1, terrain: false)
        let report = try game.importUSD(from: stage, assetRoot: folder, options: USDImportOptions(name: "Local"))
        XCTAssertEqual(report.entities, ["Face"])
        for detail in ["cycle", "absent.usda", "missing.usda", "outside.usda", "/Missing"] {
            XCTAssertTrue(report.warnings.contains { $0.contains(detail) }, "\(report.warnings)")
        }
        let empty = try write("empty.usda", "def Xform \"Lost\" (references = @lost.usda@</Prop>) {}")
        XCTAssertThrowsError(try game.importUSD(from: empty, assetRoot: folder, options: USDImportOptions(name: "Empty"))) {
            XCTAssertTrue(String(describing: $0).contains("lost.usda"))
        }
        XCTAssertEqual(game.entities.count, 1)
    }

    func testCrateConversionIsRequiredOnlyForReachableLayers() throws {
        let stage = Data(("#usda 1.0\n" + face).utf8)
        let crate = Data("PXR-USDC".utf8)
        let zip = folder.appendingPathComponent("unused.usdz")
        try USDZip.archive([(name: "scene.usda", data: stage), (name: "unused.usdc", data: crate)]).write(to: zip)
        let source = try USDSource(url: zip, convertBinary: false)
        XCTAssertNotNil(source.layer.index["/Face"])
        XCTAssertEqual(source.layer.warnings, [])
        try crate.write(to: folder.appendingPathComponent("used.usdc"))
        let linked = try write("linked.usda", "def Xform \"Holder\" (references = @used.usdc@</Mesh>) {}")
        XCTAssertThrowsError(try USDSource(url: linked, convertBinary: false)) {
            XCTAssertTrue("\($0)".contains("used.usdc"), "\($0)")
            XCTAssertTrue("\($0)".contains("usdcat"), "\($0)")
        }
    }

    func testStrongLayersWinAndReferenceListEditsKeepOffsets() throws {
        try write("base.usda", """
        def Xform "Prop" {
            double3 xformOp:translate.timeSamples = { 0: (1,2,3), 2: (2,3,4) }
            uniform token[] xformOpOrder = ["xformOp:translate"]
            \(face)
        }
        """)
        try write("local.usda", """
        def Xform "Library" (references = @unwanted.usda@</Prop>) {}
        def Xform "Item" (references = @base.usda@</Prop> (offset = 1; scale = 2)) {}
        """)
        let stage = try write("remap.usda", """
        (subLayers = [@local.usda@ (offset = 10; scale = 3)])
        over "Library" (delete references = @unwanted.usda@</Prop>) {}
        """)
        let layer = try USDSource(url: stage).layer
        let times = try XCTUnwrap(layer.index["/Item"]?.attributes["xformOp:translate"]?.samples.map(\.time))
        XCTAssertEqual(times, [13, 25])
        XCTAssertEqual(layer.warnings, [])
    }

    func testInternalReferencesOverrideWithoutMutatingPrototypeOrSibling() throws {
        let stage = try write("internal.usda", """
        (metersPerUnit = 1)
        def Xform "Prop" {
            double3 xformOp:translate = (1,2,3)
            uniform token[] xformOpOrder = ["xformOp:translate"]
            \(face)
        }
        def Xform "Second" (prepend references = </Prop>) {
            double3 xformOp:translate = (7,8,9)
        }
        def Xform "Third" (references = </Prop>) {}
        """)
        let game = Game(seed: 1, terrain: false)
        let report = try game.importUSD(from: stage, assetRoot: folder, options: USDImportOptions(name: "Internal"))
        XCTAssertEqual(report.entities, ["Prop", "Second", "Third"])
        XCTAssertEqual(report.warnings, [])
        XCTAssertEqual(game.entities["Second"]?.position, D3(7, 8, 9))
        XCTAssertEqual(game.entities["Third"]?.position, D3(1, 2, 3))
        XCTAssertEqual(report.assets.count, 1)
    }

    func testPointInstancerComposesPrototypeAndPointFramesAndMasksPrototypes() throws {
        let stage = try write("points.usda", """
        (metersPerUnit = 1)
        def PointInstancer "Scatter" {
            double3 xformOp:translate = (0,10,0)
            uniform token[] xformOpOrder = ["xformOp:translate"]
            def Xform "Prototype" {
                double3 xformOp:translate = (1,0,0)
                uniform token[] xformOpOrder = ["xformOp:translate"]
                \(face)
            }
            rel prototypes = [</Scatter/Prototype>]
            int[] protoIndices = [0,0,0,9]
            int64[] ids = [50,51,52,53]
            int64[] invisibleIds = [51]
            point3f[] positions = [(0,0,0),(1,0,0),(2,0,0),(3,0,0)]
            float3[] scales = [(1,1,1),(1,1,1),(2,2,2),(1,1,1)]
            quath[] orientations = [(1,0,0,0),(1,0,0,0),(0,0,0,1),(1,0,0,0)]
        }
        """)
        let game = Game(seed: 1, terrain: false)
        let report = try game.importUSD(from: stage, assetRoot: folder, options: USDImportOptions(name: "Group"))
        XCTAssertEqual(report.entities.count, 2)
        XCTAssertTrue(report.warnings.contains { $0.contains("prototype") && $0.contains("9") })
        let positions = report.entities.compactMap { game.entities[$0]?.position }
        XCTAssertEqual(positions, [D3(1, 10, 0), D3(0, 10, 0)])
        let last = try XCTUnwrap(report.entities.last)
        XCTAssertEqual(game.entities[last]?.scale, V3(repeating: 2))
        XCTAssertEqual(report.assets.count, 1)
    }

    func testSparseUDIMKeepsTileNumbersAndReportsGaps() throws {
        let stage = try write("paint.usda", """
        def Material "Paint" {
            token outputs:surface.connect = </Paint/Preview.outputs:surface>
            def Shader "Preview" {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor.connect = </Paint/Tiles.outputs:rgb>
                normal3f inputs:normal.connect = </Paint/Normal.outputs:rgb>
            }
            def Shader "Tiles" {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @paint.<UDIM>.png@
            }
            def Shader "Normal" {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @normal.png@
            }
        }
        """)
        let white = try Texture2D(width: 1, height: 1, pixels: [V4(repeating: 1)]).png()
        for file in ["paint.1001.png", "paint.1003.png", "paint.0999.png", "normal.png"] {
            try white.write(to: folder.appendingPathComponent(file))
        }
        let source = try USDSource(url: stage)
        let material = try XCTUnwrap(source.layer.index["/Paint"])
        var table = USDTextureTable(prefix: "Sparse"), warnings: [String] = []
        let look = USDImportMaterial.material(material, source: source, textures: &table, warnings: &warnings)
        XCTAssertTrue(warnings.contains { $0.contains("missing UDIM") }, "\(warnings)")
        let color = try XCTUnwrap(table.files.first { $0.key == look.texture })
        let normal = try XCTUnwrap(table.files.first { $0.key == look.normalMap })
        let pixels = try Texture2D(data: color.data, sRGB: false).levels[0]
        XCTAssertEqual(pixels.width, 3)
        XCTAssertEqual(pixels[0], V4(repeating: 1))
        XCTAssertEqual(pixels[1], .zero)
        XCTAssertEqual(pixels[2], V4(repeating: 1))
        let ordinary = try Texture2D(data: normal.data, sRGB: false).levels[0]
        XCTAssertEqual(ordinary.width, 3)
        XCTAssertEqual(ordinary[1], V4(repeating: 1))
    }

    func testPackagedReferenceRemapsBindingsConnectionsAndLayerRelativeUDIMTiles() throws {
        let pattern = "./maps/paint.<UDIM>.png"
        let asset = """
        #usda 1.0
        (defaultPrim = "Prop")
        def Xform "Prop" {
            rel material:binding = </Prop/Paint>
            def Material "Paint" {
                token outputs:surface.connect = </Prop/Paint/Preview.outputs:surface>
                def Shader "Preview" {
                    uniform token info:id = "UsdPreviewSurface"
                    color3f inputs:diffuseColor.connect = </Prop/Paint/Tiles.outputs:rgb>
                }
                def Shader "Tiles" {
                    uniform token info:id = "UsdUVTexture"
                    asset inputs:file = @\(pattern)@
                }
            }
            def Mesh "Face" {
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0,1,2]
                point3f[] points = [(0,0,0),(1,0,0),(0,1,0)]
                texCoord2f[] primvars:st = [(0.5,0.5),(1.5,0.5),(0.5,1.5)]
            }
        }
        """
        let stage = """
        #usda 1.0
        (metersPerUnit = 1)
        def Xform "Copy" (prepend references = @./parts/paint.usda@) {}
        """
        var files = [(name: "set/root.usda", data: Data(stage.utf8)),
                     (name: "set/parts/paint.usda", data: Data(asset.utf8))]
        for (tile, color) in [(1001, V4(1,0,0,1)), (1002, V4(0,1,0,1)), (1011, V4(0,0,1,1)), (1012, V4(1,1,1,1))] {
            let tileData = try Texture2D(width: 1, height: 1, pixels: [color]).png()
            files.append(("set/parts/maps/paint.\(tile).png", tileData))
        }
        let archive = folder.appendingPathComponent("set.usdz")
        try USDZip.archive(files).write(to: archive)
        let source = try USDSource(url: archive, convertBinary: false)
        let mesh = try XCTUnwrap(source.layer.index["/Copy/Face"])
        XCTAssertEqual(source.binding(mesh), "/Copy/Paint")
        XCTAssertEqual(source.layer.index["/Copy/Paint/Preview"]?.attributes["inputs:diffuseColor"]?.connections,
                       ["/Copy/Paint/Tiles.outputs:rgb"])
        XCTAssertEqual(source.layer.index["/Copy/Paint/Tiles"]?.attributes["inputs:file"]?.value?.text,
                       "set/parts/maps/paint.<UDIM>.png")
        let game = Game(seed: 1, terrain: false)
        let report = try game.importUSD(from: archive, assetRoot: folder, options: USDImportOptions(name: "Grid"))
        XCTAssertEqual(report.warnings, [])
        let name = try XCTUnwrap(game.entities["Copy"]?.visualMaterial)
        let key = try XCTUnwrap(game.visualMaterials[name]?.texture)
        let map = try XCTUnwrap(game.texture(key))
        XCTAssertEqual(map.sample(V2(0.25,0.75), lod: 0), V4(1,0,0,1))
        XCTAssertEqual(map.sample(V2(0.75,0.75), lod: 0), V4(0,1,0,1))
        XCTAssertEqual(map.sample(V2(0.25,0.25), lod: 0), V4(0,0,1,1))
        let relative = try XCTUnwrap(game.assets.files["Grid/Copy"]?.path)
        let obj = try String(contentsOf: folder.appendingPathComponent(relative), encoding: .utf8)
        XCTAssertTrue(obj.contains("vt 0.75 0.25"), obj)
        XCTAssertTrue(obj.contains("vt 0.25 0.75"), obj)
    }
}
