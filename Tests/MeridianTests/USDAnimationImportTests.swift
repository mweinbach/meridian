import XCTest
@testable import Meridian

final class USDAnimationImportTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-usd-anim-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func write(_ text: String, _ name: String = "stage.usda") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func load(_ url: URL, into game: Game = Game(seed: 5, terrain: false), _ edit: (inout USDImportOptions) -> Void) throws -> (Game, USDImportReport) {
        var options = USDImportOptions(name: "In")
        edit(&options)
        let project = folder.appendingPathComponent("project-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        return (game, try game.importUSD(from: url, assetRoot: project, options: options))
    }

    func testCameraEntityLensAndPlacementRoundTrip() throws {
        let game = Game(seed: 3, terrain: false)
        try game.upsert(Entity(id: "Post", position: D3(0, 1, 0)))
        var cam = Entity(id: "Lens", position: D3(1, 2, 6), yaw: 0.3, pitch: -0.2)
        cam.camera = CameraRig(focalLength: 35, sensorHeightMM: 20, fStop: 2.8, focusDistance: 4, near: 0.05, far: 500)
        try game.upsert(cam)
        var options = USDExportOptions()
        options.cameras = true
        let url = folder.appendingPathComponent("lens.usda")
        try game.exportUSD(options).write(to: url)
        let (imported, report) = try load(url) { $0.cameras = true }
        XCTAssertTrue(report.entities.contains("Lens"))
        let rig = try XCTUnwrap(imported.entities["Lens"]?.camera)
        XCTAssertEqual(rig.focalLength ?? 0, 35, accuracy: 1e-3)
        XCTAssertEqual(rig.gate, 20, accuracy: 1e-3)
        XCTAssertEqual(rig.fStop ?? 0, 2.8, accuracy: 1e-5)
        XCTAssertEqual(rig.focusDistance ?? 0, 4, accuracy: 1e-5)
        XCTAssertEqual(rig.near ?? 0, 0.05, accuracy: 1e-6)
        let a = try XCTUnwrap(game.cameraView("Lens")), b = try XCTUnwrap(imported.cameraView("Lens"))
        XCTAssertLessThan(length(V3(a.position - b.position)), 1e-5)
        XCTAssertLessThan(length(a.forward - b.forward), 1e-5)
        XCTAssertEqual(a.fovY, b.fovY, accuracy: 1e-5)

        // The default export writes millimetres; the gate gives them away.
        let legacy = folder.appendingPathComponent("legacy.usda")
        try game.exportUSD().write(to: legacy)
        let (old, _) = try load(legacy) { $0.cameras = true }
        let view = try XCTUnwrap(old.entities["Camera"]?.camera)
        XCTAssertEqual(view.gate, 24, accuracy: 1e-4)
        XCTAssertEqual(view.verticalFieldOfView, game.camera.fovY, accuracy: 1e-5)
    }

    func testDomeLightBecomesTheSkyLight() throws {
        let game = Game(seed: 3, terrain: false)
        let pixels = (0..<128).map { i in V3(Float(i % 16) / 4, 1, Float(i / 16) / 2) }
        try HDRFrame(width: 16, height: 8, pixels: pixels).radiance().write(to: folder.appendingPathComponent("sky.hdr"))
        try game.register(SceneAsset(kind: "environment", path: "sky.hdr"), as: "Dawn", assetRoot: folder)
        game.environment.skyLight = SkyLight(map: "Dawn", rotation: 0.7, intensity: 1.5, tint: V3(1, 0.5, 0.25))
        try game.upsert(Entity(id: "Post", position: D3(0, 1, 0)))
        let url = folder.appendingPathComponent("dome.usda")
        try game.exportUSD().write(to: url)
        let (plain, skipped) = try load(url) { _ in }
        XCTAssertNil(plain.environment.skyLight)
        XCTAssertNil(skipped.sky)
        let (imported, report) = try load(url) { $0.dome = true }
        XCTAssertEqual(report.sky, true)
        let sky = try XCTUnwrap(imported.environment.skyLight)
        XCTAssertEqual(sky.rotation, 0.7, accuracy: 1e-5)
        XCTAssertEqual(sky.intensity * sky.tint.x, 1.5, accuracy: 1e-4)
        XCTAssertEqual(sky.tint.z / sky.tint.x, 0.25, accuracy: 1e-4)
        let a = try XCTUnwrap(game.environmentProbe("Dawn")).panorama.levels[0].pixels
        let b = try XCTUnwrap(imported.environmentProbe(sky.map)).panorama.levels[0].pixels
        XCTAssertEqual(a.count, b.count)
        for (x, y) in zip(a, b) {
            let gap = [x.x - y.x, x.y - y.y, x.z - y.z].map { Swift.abs($0) }.max() ?? 0
            XCTAssertLessThan(gap, 0.02 * Swift.max(1, x.x, x.y, x.z))
        }
    }

    private let door = """
    #usda 1.0
    (
        metersPerUnit = 1
        upAxis = "Y"
        startTimeCode = 10
        timeCodesPerSecond = 24
    )
    def Xform "Door"
    {
        double3 xformOp:translate.timeSamples = { 34: (0, 2, 0), 10: (0, 0, 0), 10: (5, 5, 5) }
        float xformOp:rotateY.timeSamples = { 10: 0, 34: 90 }
        uniform token[] xformOpOrder = ["xformOp:translate", "xformOp:rotateY"]
        token visibility.timeSamples = { 10: "inherited", 22: "invisible" }
        def Mesh "Panel"
        {
            int[] faceVertexCounts = [4]
            int[] faceVertexIndices = [0, 1, 2, 3]
            point3f[] points = [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)]
        }
        def Camera "Eye"
        {
            float focalLength.timeSamples = { 10: 50, 34: 85 }
            float verticalAperture = 24
            float horizontalAperture = 36
            double3 xformOp:translate = (0, 1, 3)
            uniform token[] xformOpOrder = ["xformOp:translate"]
        }
    }
    """

    func testTimeSamplesBecomeASequenceWithAShot() throws {
        let url = try write(door)
        let (game, report) = try load(url) { $0.cameras = true; $0.sequence = "Open" }
        XCTAssertEqual(report.sequence, "Open")
        let cut = try XCTUnwrap(game.cutscenes["Open"])
        // 24 time codes at 24 per second are one second, 60 ticks.
        XCTAssertEqual(cut.duration, 60)
        XCTAssertEqual(cut.shots?.first?.camera, "Eye")
        let tracks = try XCTUnwrap(cut.tracks)
        XCTAssertEqual(report.tracks, tracks.count)
        let paths = Set(tracks.map(\.label))
        XCTAssertEqual(paths, ["entity:Door.position", "entity:Door.rotation", "entity:Door.hidden", "entity:Eye.camera.focalLength"])
        let position = try XCTUnwrap(tracks.first { $0.label == "entity:Door.position" })
        // A repeated time keeps its last value, samples sort by time, and the
        // visibility sample at code 22 adds a key on every channel of the prim.
        XCTAssertEqual(position.channels[1].keys.map(\.tick), [0, 30, 60])
        XCTAssertEqual(position.channels[1].keys.map(\.value), [5, 3.5, 2])
        XCTAssertEqual(position.sample(at: 30)?[1] ?? 0, 3.5, accuracy: 1e-9)
        let hidden = try XCTUnwrap(tracks.first { $0.label == "entity:Door.hidden" })
        XCTAssertEqual(hidden.sample(at: 29), [0])
        XCTAssertEqual(hidden.sample(at: 31), [1])
        let focal = try XCTUnwrap(tracks.first { $0.label == "entity:Eye.camera.focalLength" })
        XCTAssertEqual(focal.sample(at: 60)?[0] ?? 0, 85, accuracy: 1e-6)
        let yaw = try XCTUnwrap(tracks.first { $0.label == "entity:Door.rotation" })
        XCTAssertEqual(abs(yaw.sample(at: 60)?[0] ?? 0), Double.pi / 2, accuracy: 1e-6)
        // The rest pose is the stage's start time.
        XCTAssertEqual(game.entities["Door"]?.position.y ?? 9, 5, accuracy: 1e-9)

        let (plain, quiet) = try load(url) { _ in }
        XCTAssertTrue(plain.cutscenes.isEmpty)
        XCTAssertNil(quiet.sequence)
    }

    /// Visibility comes from every prim an entity stands for: its transform, its mesh and the groups above.
    func testVisibilityFollowsEveryPrimAnEntityStandsFor() throws {
        let mesh = """
                point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0, 1, 2]
        """
        let late = #"token visibility.timeSamples = { 0: "invisible", 12: "inherited" }"#, off = #"token visibility = "invisible""#
        func stage(_ prims: String) -> String { "#usda 1.0\n(\n    startTimeCode = 0\n    endTimeCode = 23\n    timeCodesPerSecond = 24\n)\n" + prims }
        func xform(_ name: String, _ own: String = "", mesh state: String = "", _ rest: String = "") -> String {
            "def Xform \"\(name)\" {\n\(own)\ndef Mesh \"\(name)_mesh\" {\n\(state)\n\(mesh)\n}\n\(rest)\n}\n"
        }
        let url = try write(stage(xform("Late", late) + xform("LateMesh", mesh: late)
            + "def Scope \"Group\" {\n\(late)\n" + xform("Grouped") + "}\n"
            + xform("Box", late, xform("Lid", off)) + xform("Always")
            + xform("Shown", off + "\n" + #"token visibility.timeSamples = { 0: "inherited", 12: "inherited" }"#)
            + xform("Stand", mesh: off, xform("Lamp")) + xform("Alone", mesh: off)))
        let (game, _) = try load(url) { $0.sequence = "Show" }
        func hidden(_ id: String) throws -> Bool { try XCTUnwrap(game.entities[id], id).hidden == true }
        for id in ["Late", "LateMesh", "Grouped", "Box", "Lid", "Alone"] { XCTAssertTrue(try hidden(id), "\(id) starts hidden") }
        // The stand's own mesh is hidden; the lamp standing on it is not.
        XCTAssertNil(game.entities["Stand"])
        XCTAssertTrue(try hidden("Stand_mesh"))
        for id in ["Lamp", "Always"] { XCTAssertFalse(try hidden(id), id) }
        XCTAssertNil(game.entities["Lamp"]?.parent)

        let tracks = try XCTUnwrap(game.cutscenes["Show"]?.tracks)
        func track(_ id: String) -> PropertyTrack? { tracks.first { $0.label == "entity:\(id).hidden" } }
        for id in ["Late", "LateMesh", "Grouped", "Box"] {
            XCTAssertEqual(track(id)?.sample(at: 29), [1], id)
            XCTAssertEqual(track(id)?.sample(at: 31), [0], "\(id) appears at code 12")
        }
        XCTAssertNil(track("Lid"), "still hidden once its box shows")
        XCTAssertEqual(track("Shown")?.sample(at: 5), [0], "samples win over the default")
        for id in ["Always", "Lamp", "Stand_mesh", "Alone"] { XCTAssertNil(track(id), id) }
    }

    private func stage(_ prims: String, start: Int = 0) -> String {
        "#usda 1.0\n(\n    metersPerUnit = 1\n    startTimeCode = \(start)\n    timeCodesPerSecond = 60\n)\n" + prims
    }

    private func box(_ name: String, _ ops: String, _ order: String) -> String {
        """
        def Xform "\(name)" {
            \(ops)
            uniform token[] xformOpOrder = [\(order)]
            def Mesh "\(name)_mesh" {
                point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0, 1, 2]
            }
        }

        """
    }

    /// Samples win over a default even when they never change.
    func testConstantSamplesThatDifferFromTheDefaultPlay() throws {
        let order = #""xformOp:translate", "xformOp:rotateY", "xformOp:scale""#
        func ops(_ move: String, _ turn: String, _ size: String) -> String {
            """
            double3 xformOp:translate = (0, 0, 0)
            double3 xformOp:translate.timeSamples = { \(move) }
            float xformOp:rotateY = 0
            float xformOp:rotateY.timeSamples = { \(turn) }
            float3 xformOp:scale = (1, 1, 1)
            float3 xformOp:scale.timeSamples = { \(size) }
            """
        }
        let url = try write(stage(
            box("Held", ops("0: (1, 0, 0), 60: (1, 0, 0)", "0: 30, 60: 30", "0: (2, 2, 2), 60: (2, 2, 2)"), order)
            + box("Once", ops("0: (1, 0, 0)", "0: 30", "0: (2, 2, 2)"), order)
            + box("Same", ops("0: (0, 0, 0), 60: (0, 0, 0)", "0: 0, 60: 0", "0: (1, 1, 1), 60: (1, 1, 1)"), order)
            + """
            def Camera "Eye" {
                float focalLength = 50
                float focalLength.timeSamples = { 0: 85, 60: 85 }
                float verticalAperture = 24
                float fStop = 0
                float fStop.timeSamples = { 0: 2.8, 60: 2.8 }
            }

            """))
        let (game, _) = try load(url) { $0.cameras = true; $0.sequence = "Show" }
        XCTAssertEqual(game.entities["Held"]?.position.x, 0, "the rest pose is the default")
        let tracks = try XCTUnwrap(game.cutscenes["Show"]?.tracks)
        func sample(_ label: String, _ channel: Int = 0) -> Double? {
            tracks.first { $0.label == "entity:" + label }?.sample(at: 40).map { $0[channel] }
        }
        for id in ["Held", "Once"] {
            XCTAssertEqual(sample("\(id).position") ?? 0, 1, accuracy: 1e-9, id)
            XCTAssertEqual(abs(sample("\(id).rotation") ?? 0), .pi / 6, accuracy: 1e-6, id)
            XCTAssertEqual(sample("\(id).scale", 2) ?? 0, 2, accuracy: 1e-6, id)
        }
        XCTAssertFalse(tracks.contains { $0.label.hasPrefix("entity:Same.") })
        XCTAssertEqual(sample("Eye.camera.focalLength") ?? 0, 85, accuracy: 1e-5)
        XCTAssertEqual(sample("Eye.camera.fStop") ?? 0, 2.8, accuracy: 1e-5)
        XCTAssertNil(sample("Eye.camera.sensorHeightMM"))
    }

    /// Two samples a whole turn apart still turn, all the way and the right way round.
    func testSparseRotationSamplesKeepTheirTurns() throws {
        func spin(_ degrees: String) -> String { "float xformOp:rotateY.timeSamples = { 0: 0, 60: \(degrees) }" }
        let pivot = """
        double3 xformOp:translate:pivot = (2, 0, 0)
        double3 xformOp:rotateXYZ.timeSamples = { 0: (0, 0, 0), 60: (0, 0, 360) }
        """
        let url = try write(stage(
            box("Once", spin("360"), #""xformOp:rotateY""#) + box("Most", spin("-270"), #""xformOp:rotateY""#)
            + box("Half", spin("180"), #""xformOp:rotateY""#) + box("Quarter", spin("90"), #""xformOp:rotateY""#)
            + box("Orbit", pivot, #""xformOp:translate:pivot", "xformOp:rotateXYZ", "!invert!xformOp:translate:pivot""#)
            + box("Mad", spin("1e300"), #""xformOp:rotateY""#)))
        let (game, report) = try load(url) { $0.sequence = "Spin" }
        let tracks = try XCTUnwrap(game.cutscenes["Spin"]?.tracks)
        func track(_ label: String) throws -> PropertyTrack { try XCTUnwrap(tracks.first { $0.label == "entity:" + label }, label) }
        // Meridian's yaw about +Y, compared as a direction so that it may wrap.
        func gap(_ id: String, _ tick: Double, _ degrees: Double, _ channel: Int = 0) throws -> Double {
            let angle = try XCTUnwrap(try track("\(id).rotation").sample(at: tick))[channel]
            return abs(remainder(abs(degrees) * .pi / 180 - angle * sign, 2 * .pi))
        }
        let early = try XCTUnwrap(try track("Quarter.rotation").sample(at: 30))[0]
        let sign = early < 0 ? -1.0 : 1.0
        for tick in stride(from: 0.0, through: 60, by: 5) {
            XCTAssertEqual(try gap("Once", tick, 6 * tick), 0, accuracy: 1e-5, "\(tick)")
            XCTAssertEqual(try gap("Half", tick, 3 * tick), 0, accuracy: 1e-5, "\(tick)")
            XCTAssertEqual(try gap("Most", tick, 360 - 4.5 * tick), 0, accuracy: 1e-5, "\(tick)")
        }
        XCTAssertEqual(try track("Quarter.rotation").channels[0].keys.map(\.tick), [0, 60], "a short turn keeps its samples")
        XCTAssertEqual(try track("Once.rotation").channels[0].keys.map(\.tick), [0, 15, 30, 45, 60])
        // A turn about a pivot carries the entity round a circle, not across it.
        let path = try track("Orbit.position")
        for tick in stride(from: 0.0, through: 60, by: 1) {
            let p = try XCTUnwrap(path.sample(at: tick)), a = tick / 30 * .pi
            XCTAssertEqual(p[0], 2 - 2 * cos(a), accuracy: 0.02, "\(tick)")
            XCTAssertEqual(p[1], -2 * sin(a), accuracy: 0.02, "\(tick)")
        }
        XCTAssertTrue(report.warnings.contains { $0.contains("Mad turns too far") }, "\(report.warnings)")
    }

    /// Opposite quaternions are the same rotation, so the way between two samples is the shorter arc.
    func testOrientSamplesBlendAsRotations() throws {
        // The translation samples at 30 read the orientation halfway between its own.
        func ops(_ samples: String) -> String {
            """
            quatf xformOp:orient.timeSamples = { \(samples) }
            double3 xformOp:translate.timeSamples = { 0: (0, 0, 0), 30: (1, 0, 0), 60: (3, 0, 0) }
            """
        }
        let order = #""xformOp:translate", "xformOp:orient""#, half = 0.5.squareRoot()
        let orbit = """
        double3 xformOp:translate:pivot = (2, 0, 0)
        quatd xformOp:orient.timeSamples = { 0: (1, 0, 0, 0), 60: (-0.5, 0, 0, \(-0.75.squareRoot())) }
        """
        let url = try write(stage(box("Still", ops("0: (1, 0, 0, 0), 60: (-1, 0, 0, 0)"), order)
            + box("Turn", ops("0: (1, 0, 0, 0), 60: (\(-half), 0, 0, \(-half))"), order)
            + box("Orbit", orbit, #""xformOp:translate:pivot", "xformOp:orient", "!invert!xformOp:translate:pivot""#)))
        let (game, _) = try load(url) { $0.sequence = "Show" }
        let tracks = try XCTUnwrap(game.cutscenes["Show"]?.tracks)
        func track(_ label: String) -> PropertyTrack? { tracks.first { $0.label == "entity:" + label } }
        XCTAssertNil(track("Still.rotation"))
        XCTAssertEqual(track("Still.position")?.sample(at: 30)?[0] ?? 0, 1, accuracy: 1e-9)
        // A quarter turn about Z, by way of an eighth.
        let turn = try XCTUnwrap(track("Turn.rotation"))
        XCTAssertEqual(abs(turn.sample(at: 30)?[2] ?? 0), .pi / 4, accuracy: 1e-6)
        XCTAssertEqual(abs(turn.sample(at: 60)?[2] ?? 0), .pi / 2, accuracy: 1e-6)
        // A third of a turn about a pivot follows the circle.
        let path = try XCTUnwrap(track("Orbit.position"))
        for tick in stride(from: 0.0, through: 60, by: 3) {
            let p = try XCTUnwrap(path.sample(at: tick)), a = tick / 60 * 2 * .pi / 3
            XCTAssertEqual(p[0], 2 - 2 * cos(a), accuracy: 0.02, "\(tick)")
            XCTAssertEqual(p[1], -2 * sin(a), accuracy: 0.02, "\(tick)")
        }
    }

    /// A prim that resets its transform stack ignores the transforms above it, at rest and in motion.
    func testAResetTransformStackIgnoresWhatIsAbove() throws {
        let mesh = """
                point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0, 1, 2]
        """
        let slide = "double3 xformOp:translate.timeSamples = { 0: (10, 0, 0), 60: (20, 0, 0) }"
        let url = try write(stage("""
            def Xform "Cart" {
                \(slide)
                uniform token[] xformOpOrder = ["xformOp:translate"]
                def Mesh "Free" {
                    uniform token[] xformOpOrder = ["!resetXformStack!"]
            \(mesh)
                }
            }
            def Xform "Wagon" {
                \(slide)
                token visibility = "invisible"
                uniform token[] xformOpOrder = ["xformOp:translate"]
                def Mesh "Bed" {
            \(mesh)
                }
                def Xform "Flag" {
                    double3 xformOp:translate = (1, 2, 3)
                    uniform token[] xformOpOrder = ["!resetXformStack!", "xformOp:translate"]
                    def Mesh "Cloth" {
            \(mesh)
                    }
                }
            }

            """))
        let game = Game(seed: 3, terrain: false)
        try game.upsert(Entity(id: "Root", position: D3(5, 0, 0)))
        for parent in [nil, "Root"] {
            let into = try game.fork()
            let (imported, _) = try load(url, into: into) { $0.sequence = "Roll"; $0.parent = parent }
            let free = try XCTUnwrap(imported.entities["Free"]), flag = try XCTUnwrap(imported.entities["Flag"])
            let offset = parent == nil ? 0.0 : 5
            XCTAssertNil(imported.entities["Cart"], "its only mesh stands alone")
            XCTAssertEqual(free.position, D3(-offset, 0, 0))
            XCTAssertEqual(flag.position, D3(1 - offset, 2, 3))
            XCTAssertEqual([free.parent, flag.parent], [parent, parent])
            XCTAssertEqual(flag.hidden, true, "visibility still comes from above")
            let labels = Set(try XCTUnwrap(imported.cutscenes["Roll"]?.tracks).map(\.label))
            XCTAssertEqual(labels, ["entity:Wagon.position"])
        }
    }

    /// A sequence played through the stage's tilted view stays tilted.
    func testARolledViewKeepsItsRollInTheSequence() throws {
        let slide = "double3 xformOp:translate.timeSamples = { 0: (0, 0, 0), 60: (6, 0, 0) }"
        let url = try write(stage(box("Slide", slide, #""xformOp:translate""#) + """
            def Camera "Eye" {
                double3 xformOp:translate = (0, 1, 8)
                float xformOp:rotateZ = 30
                uniform token[] xformOpOrder = ["xformOp:translate", "xformOp:rotateZ"]
            }

            """))
        let (game, _) = try load(url) { $0.sequence = "Show" }
        XCTAssertEqual(abs(game.camera.roll ?? 0), .pi / 6, accuracy: 1e-5)
        let cut = try XCTUnwrap(game.cutscenes["Show"])
        XCTAssertNil(cut.shots)
        for tick in [0, 30, 59] {
            let eye = game.sequenceCamera(cut, at: tick)
            XCTAssertEqual(eye.roll ?? 0, game.camera.roll ?? 0, accuracy: 1e-5)
            XCTAssertLessThan(abs(eye.up.y - cosf(.pi / 6)), 1e-5)
        }
    }

    /// A start between two samples opens on the pose between them.
    func testSamplesBeforeTheStartSetTheOpeningPose() throws {
        let slide = "double3 xformOp:translate.timeSamples = { 0: (0, 0, 0), 20: (20, 0, 0) }"
        let url = try write(stage(box("Slide", slide, #""xformOp:translate""#), start: 10))
        let (game, report) = try load(url) { $0.sequence = "Show" }
        let track = try XCTUnwrap(game.cutscenes["Show"]?.tracks?.first { $0.label == "entity:Slide.position" })
        XCTAssertEqual(track.channels[0].keys.map(\.tick), [0, 10])
        XCTAssertEqual(track.channels[0].keys.map(\.value), [10, 20])
        XCTAssertTrue(report.warnings.contains { $0.contains("before startTimeCode") }, "\(report.warnings)")
    }

    func testTheStageEndTimeSetsTheLength() throws {
        // The end time code lasts one code: codes 10 through 57 are 48 codes, two seconds at 24.
        let ended = door.replacingOccurrences(of: "startTimeCode = 10", with: "startTimeCode = 10\n    endTimeCode = 57")
        let (game, _) = try load(try write(ended, "ended.usda")) { $0.sequence = "Open" }
        XCTAssertEqual(game.cutscenes["Open"]?.duration, 120)
        // An end time before the last sample never cuts the animation short.
        let early = door.replacingOccurrences(of: "startTimeCode = 10", with: "startTimeCode = 10\n    endTimeCode = 20")
        let (short, _) = try load(try write(early, "early.usda")) { $0.sequence = "Open" }
        XCTAssertEqual(short.cutscenes["Open"]?.duration, 60)
    }

    func testAnimationImportIsBoundedAndValidated() throws {
        let url = try write(door)
        XCTAssertThrowsError(try load(url) { $0.sequence = "Open"; $0.maxSamples = 2 })
        XCTAssertThrowsError(try load(url) { $0.sequence = "Open"; $0.maxSamples = 0 })
        XCTAssertThrowsError(try load(url) { $0.sequence = " " })
        let game = Game(seed: 5, terrain: false)
        try game.setCutscene(Cutscene(duration: 10, cameras: [CameraKey(tick: 0, position: .zero)]), named: "Open")
        XCTAssertThrowsError(try load(url, into: game) { $0.sequence = "Open" })
        XCTAssertNil(game.entities["Door"])
        let long = door.replacingOccurrences(of: "34: 90", with: "1000000: 90")
        XCTAssertThrowsError(try load(try write(long, "long.usda")) { $0.sequence = "Long" })
        let infinite = door.replacingOccurrences(of: "34: 90", with: "1e999: 90")
        XCTAssertThrowsError(try load(try write(infinite, "inf.usda")) { _ in })
        let still = door.replacingOccurrences(of: ".timeSamples = { 10: 0, 34: 90 }", with: " = 0")
        let (quiet, report) = try load(try write(still.replacingOccurrences(of: "visibility.timeSamples", with: "visibility")
            .replacingOccurrences(of: "{ 10: \"inherited\", 22: \"invisible\" }", with: "\"inherited\"")
            .replacingOccurrences(of: "double3 xformOp:translate.timeSamples = { 34: (0, 2, 0), 10: (0, 0, 0), 10: (5, 5, 5) }", with: "double3 xformOp:translate = (0, 0, 0)"), "still.usda")) { $0.sequence = "Still" }
        XCTAssertNil(quiet.cutscenes["Still"])
        XCTAssertTrue(report.warnings.contains { $0.contains("not created") }, "\(report.warnings)")
    }

    func testForeignSubdivisionMeshBecomesAModelledShape() throws {
        let url = try write("""
        #usda 1.0
        (
            metersPerUnit = 1
            upAxis = "Y"
        )
        def Mesh "Cage"
        {
            int[] faceVertexCounts = [4, 4, 4, 4, 4, 4]
            int[] faceVertexIndices = [0, 1, 3, 2, 2, 3, 5, 4, 4, 5, 7, 6, 6, 7, 1, 0, 1, 7, 5, 3, 6, 0, 2, 4]
            point3f[] points = [(-0.5, -0.5, 0.5), (0.5, -0.5, 0.5), (-0.5, 0.5, 0.5), (0.5, 0.5, 0.5), (-0.5, 0.5, -0.5), (0.5, 0.5, -0.5), (-0.5, -0.5, -0.5), (0.5, -0.5, -0.5)]
            int[] creaseIndices = [0, 1, 3]
            int[] creaseLengths = [3]
            float[] creaseSharpnesses = [5]
            int[] cornerIndices = [0]
            float[] cornerSharpnesses = [10]
            uniform token subdivisionScheme = "catmullClark"
        }
        def Mesh "Plain"
        {
            int[] faceVertexCounts = [5]
            int[] faceVertexIndices = [0, 1, 2, 3, 4]
            point3f[] points = [(0, 0, 2), (1, 0, 2), (1.3, 1, 2), (0.5, 1.6, 2), (-0.3, 1, 2)]
            uniform token subdivisionScheme = "none"
        }
        """)
        let (game, report) = try load(url) { $0.polygons = true }
        XCTAssertEqual(report.shapes?.count, 1)
        let key = try XCTUnwrap(report.shapes?.first)
        XCTAssertEqual(game.entities["Cage"]?.mesh, key)
        XCTAssertEqual(game.entities["Plain"]?.mesh, "In/Plain")
        let edits = try XCTUnwrap(game.shapes[key]?.edits)
        XCTAssertEqual(edits.map(\.kind), ["crease", "subdivide"])
        XCTAssertEqual(edits[0].amount ?? 0, 0.5, accuracy: 1e-6)
        XCTAssertEqual(edits[0].select?.indices?.count, 2)
        XCTAssertEqual(edits[1].count, 2)
        XCTAssertTrue(report.warnings.contains { $0.contains("2 subdivision levels") })
        XCTAssertTrue(report.warnings.contains { $0.contains("corners") })
        // 6 quads at two levels: 96 quads, 192 triangles.
        XCTAssertEqual(game.mesh(key)?.indices.count, 192 * 3)
        let (flat, none) = try load(url) { _ in }
        XCTAssertNil(none.shapes)
        XCTAssertEqual(flat.entities["Cage"]?.mesh, "In/Cage")
    }
}
