import XCTest
@testable import Meridian

final class USDPointAnimationTests: XCTestCase {
    private var folder: URL!
    private var fixture: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Examples/LayeredUSD/animated.usda")
    }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func stage(_ text: String) throws -> URL {
        let url = folder.appendingPathComponent("stage.usda")
        try Data(("#usda 1.0\n" + text).utf8).write(to: url)
        return url
    }

    private func load(_ url: URL, name: String, sequence: String? = "Move") throws -> (Game, USDImportReport) {
        let game = Game(seed: 5, terrain: false)
        var options = USDImportOptions(name: name, camera: false, lights: false)
        options.sequence = sequence
        options.convertBinary = false
        return (game, try game.importUSD(from: url, assetRoot: folder, options: options))
    }

    private func checkDelivery(_ game: Game) throws {
        XCTAssertEqual(game.cutscenes["Move"]?.duration, 61)
        try game.playCutscene("Move")
        for tick in [0, 15, 30, 45, 60] {
            try game.seekCutscene(to: tick)
            for (i, name) in ["Lamp", "Lamp_2"].enumerated() {
                let e = try XCTUnwrap(game.presentedEntity(name), name)
                let u = Double(tick) / 60
                XCTAssertEqual(e.position.x, 2 * u + 0.5 * Double(i), accuracy: 1e-5, "\(name) at \(tick)")
                XCTAssertEqual(e.position.y, 2.1 + u, accuracy: 1e-5)
                XCTAssertEqual(e.position.z, -0.2 - u, accuracy: 1e-5)
                XCTAssertEqual(e.hidden == true, i == 0 ? (30..<60).contains(tick) : tick < 30)
            }
        }
        game.stopCutscene()
    }

    func testLayeredNestedPropsAndSequenceRoundTrip() throws {
        let source = try USDSource(url: fixture, convertBinary: false, animatePoints: true)
        let tray = try XCTUnwrap(source.layer.index["/Set/Delivery/Tray"])
        XCTAssertEqual(tray.attributes["invisibleIds"]?.sampleTimes, [10, 40, 70])
        let stamp = try XCTUnwrap(source.layer.index["/Set/Delivery/Tray/Lamp/Paint/Stamp"])
        XCTAssertEqual(stamp.attributes["inputs:file"]?.value?.text, "stamp.ppm")
        let preview = try XCTUnwrap(source.layer.index["/Set/Delivery/Tray/Lamp/Paint/Preview"])
        XCTAssertEqual(preview.attributes["inputs:diffuseColor"]?.value?.numbers, [0.8, 0.03, 0.01])
        let (game, report) = try load(fixture, name: "Stage")
        XCTAssertEqual(report.warnings, [])
        XCTAssertEqual(report.entities, ["Lamp", "Lamp_2"])
        XCTAssertEqual(report.assets.filter { $0.hasPrefix("Stage/") }.count, 2)
        XCTAssertEqual(game.entities["Lamp"]?.mesh, game.entities["Lamp_2"]?.mesh)
        let material = try XCTUnwrap(game.entities["Lamp"]?.visualMaterial)
        XCTAssertEqual(game.entities["Lamp_2"]?.visualMaterial, material)
        XCTAssertEqual(game.visualMaterials[material]?.texture, "Stage/stamp")
        try checkDelivery(game)

        let package = try game.exportUSD(USDExportOptions(sequence: "Move", camera: false, lights: false))
        XCTAssertTrue(package.layer.contains("prepend references = </World/Lamp/Geom0>"))
        XCTAssertEqual(package.layer.components(separatedBy: "point3f[] points =").count - 1, 1)
        XCTAssertEqual(package.layer, try game.exportUSD(USDExportOptions(sequence: "Move", camera: false, lights: false)).layer)
        for ext in ["usda", "usdz"] {
            let url = folder.appendingPathComponent("out." + ext)
            try package.write(to: url)
            let (back, roundTrip) = try load(url, name: "Back_" + ext)
            XCTAssertEqual(roundTrip.entities, report.entities)
            XCTAssertEqual(back.entities["Lamp"]?.mesh, back.entities["Lamp_2"]?.mesh)
            let look = try XCTUnwrap(back.entities["Lamp_2"]?.visualMaterial)
            XCTAssertNotNil(back.visualMaterials[look]?.texture)
            try checkDelivery(back)
        }
    }

    func testStaticAndPackagedOpeningMasks() throws {
        let root = fixture.deletingLastPathComponent()
        let files = try ["animated.usda", "parts/carrier.usda", "asset.usda", "stamp.ppm", "parts/library.ppm"].map {
            (name: "prop/" + $0, data: try Data(contentsOf: root.appendingPathComponent($0)))
        }
        let zip = folder.appendingPathComponent("props.usdz")
        try USDZip.archive(files).write(to: zip)
        let (still, report) = try load(zip, name: "Still", sequence: nil)
        XCTAssertEqual(report.entities, ["Lamp"])
        XCTAssertEqual(still.entities["Lamp"]?.position.y ?? 0, 2.1, accuracy: 1e-8)
        XCTAssertTrue(report.warnings.contains { $0.contains("/Set/Delivery/Tray") && $0.contains("sequence") })
        let (moving, _) = try load(zip, name: "Packaged")
        try checkDelivery(moving)
    }

    private func model(_ name: String) -> String {
        """
        def Xform "\(name)" {
            double3 xformOp:translate = (1,0,0)
            uniform token[] xformOpOrder = ["xformOp:translate"]
            def Mesh "Face" {
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0,1,2]
                point3f[] points = [(0,0,0),(1,0,0),(0,1,0)]
            }
        }
        """
    }

    func testReorderedInt64IDsHeldSwitchAndQuaternionMotion() throws {
        let url = try stage("""
        (
            metersPerUnit = 1
            timeCodesPerSecond = 60
            startTimeCode = 0
            endTimeCode = 60
        )
        def PointInstancer "Carry" {
            rel prototypes = [</Carry/A>, </Carry/B>]
            int64[] ids.timeSamples = {
                0: [9007199254740992,9007199254740993],
                60: [9007199254740993,9007199254740992]
            }
            int[] protoIndices.timeSamples = { 0: [0,0], 30: [1,0], 60: [0,1] }
            point3f[] positions.timeSamples = { 0: [(0,0,0),(10,0,0)], 60: [(20,0,0),(4,0,0)] }
            float3[] scales.timeSamples = { 0: [(1,1,1),(1,1,1)], 60: [(1,1,1),(2,2,2)] }
            quath[] orientations.timeSamples = { 0: [(1,0,0,0),(1,0,0,0)], 60: [(1,0,0,0),(0,0,0,1)] }
            int64[] invisibleIds.timeSamples = { 0: [9007199254740993], 15: [] }
            \(model("A"))
            \(model("B"))
        }
        """)
        let (game, report) = try load(url, name: "Reorder")
        XCTAssertEqual(report.entities, ["A", "A_2", "B"])
        XCTAssertEqual(report.assets.count, 1)
        try game.playCutscene("Move", at: 15)
        XCTAssertNotEqual(game.presentedEntity("A_2")?.hidden, true)
        XCTAssertEqual(game.presentedEntity("A_2")?.position.x ?? 0, 13.5, accuracy: 1e-5)
        try game.seekCutscene(to: 30)
        XCTAssertEqual(game.presentedEntity("A")?.hidden, true)
        let b = try XCTUnwrap(game.presentedEntity("B"))
        XCTAssertNotEqual(b.hidden, true)
        XCTAssertEqual(b.position.x, 2, accuracy: 1e-5)
        XCTAssertEqual(b.position.y, 1.5, accuracy: 1e-5)
        XCTAssertEqual(b.scale.x, 1.5, accuracy: 1e-5)
        try game.seekCutscene(to: 60)
        XCTAssertEqual(game.presentedEntity("B")?.position.x ?? 0, 2, accuracy: 1e-5)
        XCTAssertEqual(game.presentedEntity("A_2")?.position.x ?? 0, 21, accuracy: 1e-5)
    }

    func testCycleMissingTargetsBadArraysAndExpansionLimit() throws {
        let url = try stage("""
        (metersPerUnit = 1)
        def PointInstancer "Scatter" {
            rel prototypes = [</Scatter>, </Missing>, </Scatter/Ok>, </Scatter/Recursive>]
            int[] protoIndices = [0,1,2,3]
            point3f[] positions = [(0,0,0),(1,0,0),(2,0,0),(3,0,0)]
            \(model("Ok"))
            def PointInstancer "Recursive" {
                rel prototypes = [</Scatter>]
                int[] protoIndices = [0]
                point3f[] positions = [(0,0,0)]
            }
        }
        def PointInstancer "Bad" {
            rel prototypes = [</Scatter/Ok>]
            int[] protoIndices = [0,0]
            point3f[] positions = [(0,0,0)]
        }
        """)
        let (game, report) = try load(url, name: "Keep", sequence: nil)
        XCTAssertEqual(report.entities, ["Ok"])
        XCTAssertEqual(game.entities["Ok"]?.position.x, 3)
        for issue in ["/Scatter: prototype cycle", "missing prototype /Missing", "/Bad: PointInstancer"] {
            XCTAssertTrue(report.warnings.contains { $0.contains(issue) }, "\(report.warnings)")
        }
        var layer = try USDParser.parse(Data(contentsOf: url))
        XCTAssertThrowsError(try layer.expandInstancers(animated: true, maxSamples: 8, maxPrims: 2)) {
            XCTAssertTrue("\($0)".contains("/Scatter") && "\($0)".contains("expansion"), "\($0)")
        }
    }

    func testInheritedVisibilityLocalMeshMotionAndReset() throws {
        let url = try stage("""
        (
            metersPerUnit = 1
            startTimeCode = 0
            timeCodesPerSecond = 60
        )
        def Xform "Group" {
            double3 xformOp:translate.timeSamples = { 0: (1,0,0), 60: (5,0,0) }
            uniform token[] xformOpOrder = ["xformOp:translate"]
            token visibility.timeSamples = { 0: "inherited", 12: "invisible", 48: "inherited" }
            def PointInstancer "Mover" {
                rel prototypes = [<Prop>]
                int[] protoIndices = [0]
                point3f[] positions.timeSamples = { 0: [(0,0,0)], 60: [(4,0,0)] }
                def Xform "Prop" {
                    def Mesh "Tip" {
                        int[] faceVertexCounts = [3]
                        int[] faceVertexIndices = [0,1,2]
                        point3f[] points = [(0,0,0),(1,0,0),(0,1,0)]
                        double3 xformOp:translate.timeSamples = { 0: (1,0,0), 60: (3,0,0) }
                        uniform token[] xformOpOrder = ["xformOp:translate"]
                    }
                }
                def Xform "Free" {
                    uniform token[] xformOpOrder = ["!resetXformStack!"]
                    \(model("Slot"))
                }
            }
        }
        """)
        let (game, report) = try load(url, name: "Tip")
        XCTAssertEqual(report.warnings, [])
        XCTAssertTrue(report.entities.contains("Tip"))
        try game.playCutscene("Move", at: 30)
        let moving = try XCTUnwrap(game.presentedEntity("Tip"))
        XCTAssertEqual(moving.position.x, 7, accuracy: 1e-6)
        XCTAssertEqual(moving.hidden, true)
        XCTAssertEqual(game.presentedEntity("Slot")?.position.x, 1)
        XCTAssertEqual(game.presentedEntity("Slot")?.hidden, true)
        try game.seekCutscene(to: 60)
        XCTAssertEqual(game.presentedEntity("Tip")?.position.x, 12)
        XCTAssertNotEqual(game.presentedEntity("Tip")?.hidden, true)
    }

    func testHeldIndicesAndInactivePointMask() throws {
        let url = try stage("""
        (
            metersPerUnit = 1
            timeCodesPerSecond = 60
            startTimeCode = 0
            endTimeCode = 60
        )
        def PointInstancer "Pick" (
            prepend inactiveIds = [99]
        ) {
            rel prototypes = [</Pick/First>, </Pick/Second>]
            int64[] ids.timeSamples = { 0: [5,99], 30: [99], 60: [5,99] }
            int[] protoIndices.timeSamples = { 0: [0,0], 20: [1,0], 30: [0], 60: [0,0] }
            point3f[] positions.timeSamples = {
                0: [(2,0,0),(100,0,0)], 30: [(100,0,0)], 60: [(5,0,0),(100,0,0)]
            }
            double3 xformOp:translate.timeSamples = { 0: (0,0,0), 10: (0,1,0), 60: (0,6,0) }
            uniform token[] xformOpOrder = ["xformOp:translate"]
            \(model("First"))
            \(model("Second"))
        }
        """)
        let (game, report) = try load(url, name: "Switch")
        XCTAssertEqual(report.entities, ["First", "Second"])
        try game.playCutscene("Move")
        for t in [0, 10, 19, 20, 29, 30, 45, 60] {
            try game.seekCutscene(to: t)
            if t < 20 { XCTAssertEqual(game.presentedEntity("First")?.position.x, 3) }
            if (20..<30).contains(t) { XCTAssertEqual(game.presentedEntity("Second")?.position.x, 3) }
            if t == 60 { XCTAssertEqual(game.presentedEntity("First")?.position.x, 6) }
            XCTAssertEqual(game.presentedEntity("First")?.hidden == true, (20..<60).contains(t))
            XCTAssertEqual(game.presentedEntity("Second")?.hidden == true, !(20..<30).contains(t))
        }
    }

    func testPointTimeLimitPrecedesSceneAndFileChanges() throws {
        let game = Game(seed: 5, terrain: false)
        var options = USDImportOptions(name: "TooMany")
        options.sequence = "Move"
        options.maxSamples = 2
        XCTAssertThrowsError(try game.importUSD(from: fixture, assetRoot: folder, options: options)) {
            XCTAssertTrue("\($0)".contains("/Set/Delivery/Tray") && "\($0)".contains("maxSamples"), "\($0)")
        }
        XCTAssertTrue(game.entities.isEmpty)
        XCTAssertNil(game.cutscenes["Move"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testReferenceToDescendantBehindDefaultPrimShell() throws {
        let library = """
        #usda 1.0
        (
            defaultPrim = "Library"
            timeCodesPerSecond = 30
        )
        def Xform "Library" {
            double3 xformOp:translate = (100,0,0)
            uniform token[] xformOpOrder = ["xformOp:translate"]
            def Xform "Hook" {
                double3 xformOp:translate.timeSamples = { 0: (1,0,0), 30: (3,0,0) }
                uniform token[] xformOpOrder = ["xformOp:translate"]
                \(model("Link"))
            }
        }
        """
        let base = folder.appendingPathComponent("library.usda")
        try Data(library.utf8).write(to: base)
        let shell = """
        #usda 1.0
        (timeCodesPerSecond = 60)
        def "Shell" (references = @./library.usda@) {
            over "Hook" { token visibility.timeSamples = { 0: "inherited", 30: "invisible" } }
        }
        """
        try Data(shell.utf8).write(to: folder.appendingPathComponent("shell.usda"))
        let url = try stage("""
        (
            metersPerUnit = 1
            startTimeCode = 7
            timeCodesPerSecond = 60
        )
        def "Mounted" (references = @./shell.usda@</Shell/Hook> (offset = 7)) {}
        """)
        let source = try USDSource(url: url)
        let hook = try XCTUnwrap(source.layer.index["/Mounted"])
        XCTAssertEqual(hook.attributes["xformOp:translate"]?.sampleTimes, [7,67])
        XCTAssertEqual(hook.attributes["visibility"]?.sampleTimes, [7,37])
        let (game, report) = try load(url, name: "Shell")
        XCTAssertEqual(report.entities, ["Link"])
        XCTAssertEqual(game.entities["Link"]?.position.x, 2)
        try game.playCutscene("Move", at: 30)
        XCTAssertEqual(game.presentedEntity("Link")?.position.x, 3)
        XCTAssertEqual(game.presentedEntity("Link")?.hidden, true)
    }

    func testOptionalOpenUSDFlattenedSamples() throws {
        #if os(macOS)
        guard let tool = USDImportBinary.findUSDCat() else { throw XCTSkip("usdcat is unavailable") }
        let url = folder.appendingPathComponent("flat.usda")
        let process = Process()
        process.executableURL = tool
        process.arguments = ["--flatten", "-o", url.path, fixture.path]
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let flat = try USDParser.parse(Data(contentsOf: url))
        let actual = try USDSource(url: fixture).layer
        for path in ["/Set/Delivery", "/Set/Delivery/Tray"] {
            let oracle = try XCTUnwrap(flat.index[path])
            let composed = try XCTUnwrap(actual.index[path])
            XCTAssertEqual(composed.relationships["prototypes"], oracle.relationships["prototypes"])
            for key in ["xformOp:translate", "positions", "invisibleIds"] {
                XCTAssertEqual(composed.attributes[key]?.sampleTimes, oracle.attributes[key]?.sampleTimes, "\(path).\(key)")
                XCTAssertEqual(composed.attributes[key]?.samples.map(\.value), oracle.attributes[key]?.samples.map(\.value))
            }
        }
        #else
        throw XCTSkip("The optional usdcat comparison uses the macOS USD toolchain")
        #endif
    }

    func testSharedGeometryKeepsLocalBindingsAndLastHeldPose() throws {
        let game = Game(seed: 5, terrain: false)
        try game.upsert(Entity(id: "Left", mesh: "cube", position: .zero, color: V3(1, 0, 0)))
        try game.upsert(Entity(id: "Right", mesh: "cube", position: D3(4, 0, 0), color: V3(0, 1, 0)))
        var cut = Cutscene(duration: 31, cameras: [CameraKey(tick: 0, position: D3(0, 1, 8))])
        cut.tracks = [
            PropertyTrack(target: .entity("Left"), path: "position",
                          keys: [(0, [0,0,0]), (30, [2,0,0])], interpolation: .constant)
        ]
        try game.setCutscene(cut, named: "Drop")
        let package = try game.exportUSD(USDExportOptions(sequence: "Drop", camera: false, lights: false))
        let url = folder.appendingPathComponent("shared.usda")
        try package.write(to: url)
        let raw = try USDParser.parse(Data(contentsOf: url))
        XCTAssertEqual(raw.index["/World/Left"]?.attributes["xformOp:transform"]?.sampleTimes, [29,30])
        let left = try XCTUnwrap(raw.index["/World/Left/Geom0"])
        let right = try XCTUnwrap(raw.index["/World/Right/Geom0"])
        XCTAssertNil(right.attributes["points"])
        XCTAssertNotEqual(left.relationships["material:binding"], right.relationships["material:binding"])
        let (back, _) = try load(url, name: "Shared")
        XCTAssertEqual(back.entities["Left"]?.mesh, back.entities["Right"]?.mesh)
        XCTAssertNotEqual(back.entities["Left"]?.visualMaterial, back.entities["Right"]?.visualMaterial)
        try back.playCutscene("Move", at: 29)
        XCTAssertEqual(back.presentedEntity("Left")?.position.x, 0)
        try back.seekCutscene(to: 30)
        XCTAssertEqual(back.presentedEntity("Left")?.position.x, 2)
    }
}
