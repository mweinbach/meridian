import Foundation

/// Geometry of one draw in its entity's local frame, with USD's bottom-left UV origin.
struct USDMeshSample: Equatable {
    var points: [V3] = []
    var normals: [V3] = []
    var uvs: [V2] = []
    var indices: [UInt32] = []
    var material = ""
}

/// Per-entity animation channels. Each channel stores only changes.
struct USDTrack {
    let id: String
    let parent: String?
    let first: Int
    var name = ""
    var matrices: [(Int, USDAffine)] = []
    var visible: [(Int, Bool)] = []
    var parts: [[(Int, USDMeshSample)]] = []
    var deforms = false
    var light: PointLight?
    var visualMaterial: String?

    static func record<T: Equatable>(_ value: T, at time: Int, in channel: inout [(Int, T)]) {
        if channel.last?.1 != value { channel.append((time, value)) }
    }
}

struct USDStageWriter {
    let options: USDExportOptions
    let textureFolder: String
    var tracks: [String: USDTrack] = [:]
    var order: [String] = []
    var materials = USDMaterialTable()
    var camera: [(Int, Camera)] = []
    var sun: [(Int, V3, V3)] = []
    var worldLights: [PointLight] = []
    var sky: (light: SkyLight, probe: EnvironmentProbe)?
    var captures = 0
    private let names: [ObjectIdentifier: String]

    init(options: USDExportOptions, textureFolder: String, game: Game) {
        self.options = options
        self.textureFolder = textureFolder
        var names: [ObjectIdentifier: String] = [:]
        for (key, map) in game.assets.textures.sorted(by: { $0.key > $1.key }) { names[ObjectIdentifier(map)] = key }
        self.names = names
    }

    mutating func capture(_ game: Game, time: Int) throws {
        captures += 1
        let ids = game.exportOrder(root: options.root)
        let exported = Set(ids)
        var worlds: [String: USDAffine] = [:]
        for id in ids {
            guard let source = game.entities[id], let world = game.presentedEntity(id) else { continue }
            if tracks[id] == nil {
                let parent = source.parent.flatMap { exported.contains($0) ? $0 : nil }
                tracks[id] = USDTrack(id: id, parent: id == options.root ? nil : parent, first: time,
                                      deforms: options.deforming && Self.deforms(source, in: game),
                                      light: source.light, visualMaterial: source.visualMaterial)
                order.append(id)
            }
            let matrix = USDAffine(world)
            worlds[id] = matrix
            var track = tracks[id]!
            var local = matrix
            if let parent = track.parent, let base = worlds[parent]?.inverse { local = matrix.then(base) }
            USDTrack.record(local, at: time, in: &track.matrices)
            USDTrack.record(world.hidden != true, at: time, in: &track.visible)
            if track.parts.isEmpty || track.deforms {
                let draws = game.draws(for: world, eye: world.position)
                let look = game.appearance(of: source)
                let library = source.visualMaterial != nil && VisualMaterial.capture(source).neutral == source
                    && game.model(source.mesh) == nil ? source.visualMaterial : nil
                let height = look.visualMaterial.flatMap(game.visualMaterial(named:))?.height.flatMap(game.texture)
                for (i, draw) in draws.enumerated() {
                    var sample = Self.sample(draw, world: matrix)
                    sample.material = materials.name(for: draw.material, height: height, physical: game.physicalMaterialName(of: source),
                                                     library: library, fallback: "\(USDNames.identifier(id))_\(i)")
                    while track.parts.count <= i { track.parts.append(track.parts.isEmpty || time == track.first ? [] : [(track.first, USDMeshSample())]) }
                    if track.parts[i].last?.1 != sample { track.parts[i].append((time, sample)) }
                }
                for i in draws.count..<track.parts.count where track.parts[i].last?.1 != USDMeshSample() {
                    track.parts[i].append((time, USDMeshSample()))
                }
            }
            tracks[id] = track
        }
        if options.camera {
            let eye = game.viewCamera
            if camera.last?.1 != eye { camera.append((time, eye)) }
        }
        if options.lights {
            let environment = game.currentEnvironment
            if sun.last.map({ $0.1 != environment.sunDirection || $0.2 != environment.sunColor }) != false {
                sun.append((time, environment.sunDirection, environment.sunColor))
            }
            if time == 0 {
                worldLights = environment.lights
                if let light = environment.skyLight, let probe = game.environmentProbe(light.map) { sky = (light, probe) }
            }
        }
    }

    /// Geometry that changes without a transform change.
    static func deforms(_ e: Entity, in game: Game) -> Bool {
        e.isFluid || e.cloth != nil || e.garment != nil || e.fracture != nil || e.hair != nil
            || game.assets.dynamicGuideCount(e.mesh) != nil
            || (game.model(e.mesh).map { !$0.animations.isEmpty || e.retarget != nil } ?? false)
    }

    static func sample(_ draw: Draw, world: USDAffine) -> USDMeshSample {
        guard let inverse = world.inverse else { return USDMeshSample() }
        var s = USDMeshSample()
        let count = draw.mesh.vertices.count
        s.points.reserveCapacity(count)
        s.normals.reserveCapacity(count)
        s.uvs.reserveCapacity(count)
        for v in draw.mesh.vertices {
            s.points.append(V3(inverse.direction(D3(draw.transform(v.position)))))
            let n = D3(draw.transformNormal(v.normal))
            let local = D3((world.x * n).sum(), (world.y * n).sum(), (world.z * n).sum())
            let size = (local * local).sum().squareRoot()
            s.normals.append(size > 0 && size.isFinite ? V3(local / size) : V3(0, 1, 0))
            s.uvs.append(V2(v.uv.x, 1 - v.uv.y))
        }
        s.indices = draw.mesh.indices
        return s
    }

    mutating func finish(endTime: Int) throws -> USDPackage {
        var out = USDText()
        out.line("#usda 1.0")
        out.line("(")
        out.indent += 1
        out.line("defaultPrim = \"World\"")
        out.line("doc = \"Meridian scene export\"")
        out.line("endTimeCode = \(endTime)")
        out.line("framesPerSecond = \(USDNumber.text(60.0 / Double(options.stride)))")
        out.line("metersPerUnit = 1")
        out.line("startTimeCode = 0")
        out.line("timeCodesPerSecond = 60")
        out.line("upAxis = \"Y\"")
        out.indent -= 1
        out.line(")")
        out.line("")
        out.open("def Xform \"World\"")
        let files = try materials.write(&out, folder: textureFolder, keys: names)
        var children: [String: [String]] = [:], roots: [String] = []
        for id in order {
            if let parent = tracks[id]?.parent { children[parent, default: []].append(id) } else { roots.append(id) }
        }
        var topNames = USDNames()
        ["Materials", "Camera", "Lights"].forEach { topNames.reserve($0) }
        for id in roots { writeEntity(id, names: &topNames, children: children, out: &out) }
        if options.camera { writeCamera(&out) }
        var extra = files
        if options.lights { extra += writeLights(&out) }
        out.close()
        return USDPackage(layer: out.text, files: extra, samples: captures)
    }

    private func writeEntity(_ id: String, names: inout USDNames, children: [String: [String]], out: inout USDText) {
        guard let track = tracks[id] else { return }
        let name = names.unique(id)
        out.open("def Xform \(USDNumber.quoted(name)) (\n    customData = {\n        string meridianId = \(USDNumber.quoted(id))\n    }\n)")
        out.samples("matrix4d xformOp:transform", track.matrices.map { ($0.0, $0.1.text) })
        out.line("uniform token[] xformOpOrder = [\"xformOp:transform\"]")
        if track.first > 0 || track.visible.contains(where: { !$0.1 }) {
            var states = track.visible.map { ($0.0, $0.1 ? "\"inherited\"" : "\"invisible\"") }
            if track.first > 0 { states.insert((0, "\"invisible\""), at: 0) }
            out.samples("token visibility", states)
        }
        var local = USDNames()
        let parts = track.parts.indices.map { local.unique("Geom\($0)") }
        let kids = children[id] ?? []
        if let light = track.light { USDLights.point(light, name: local.unique("Light"), out: &out) }
        for (i, part) in track.parts.enumerated() { USDMeshText.write(part, name: parts[i], out: &out) }
        for child in kids { writeEntity(child, names: &local, children: children, out: &out) }
        out.close()
    }

    private func writeCamera(_ out: inout USDText) {
        guard !camera.isEmpty else { return }
        out.open("def Camera \"Camera\"")
        let aperture: Float = 24
        out.samples("float2 clippingRange", camera.map { ($0.0, "(\(USDNumber.text($0.1.near)), \(USDNumber.text($0.1.far)))") })
        out.samples("float focalLength", camera.map { ($0.0, USDNumber.text(aperture * 0.5 / tanf($0.1.fovY * 0.5))) })
        out.line("float horizontalAperture = \(USDNumber.text(aperture * options.aspect))")
        out.line("float verticalAperture = \(USDNumber.text(aperture))")
        if camera.contains(where: { $0.1.lens != nil }) {
            out.samples("float fStop", camera.map { ($0.0, USDNumber.text($0.1.lens?.fStop ?? 0)) })
            out.samples("float focusDistance", camera.map { ($0.0, USDNumber.text($0.1.lens?.focusDistance ?? 0)) })
        }
        out.line("token projection = \"perspective\"")
        out.samples("matrix4d xformOp:transform", camera.map { time, eye in
            let f = D3(eye.forward), r = D3(eye.right), u = D3(eye.up)
            return (time, USDAffine(x: r, y: u, z: -f, t: eye.position).text)
        })
        out.line("uniform token[] xformOpOrder = [\"xformOp:transform\"]")
        out.close()
    }

    private func writeLights(_ out: inout USDText) -> [(path: String, data: Data)] {
        out.open("def Scope \"Lights\"")
        USDLights.sun(sun, out: &out)
        var names = USDNames()
        names.reserve("Sun")
        names.reserve("Sky")
        for light in worldLights { USDLights.point(light, name: names.unique("Light"), out: &out) }
        var files: [(String, Data)] = []
        if let sky {
            let path = "\(textureFolder)/\(USDNames.identifier(sky.light.map)).exr"
            USDLights.dome(sky.light, file: path, out: &out)
            files.append((path, USDLights.exr(sky.probe.panorama)))
        }
        out.close()
        return files
    }
}

/// Indented USDA text.
struct USDText {
    var text = ""
    var indent = 0

    mutating func line(_ s: String) {
        if !s.isEmpty { text += String(repeating: "    ", count: indent) }
        text += s
        text += "\n"
    }

    mutating func open(_ header: String) {
        for (i, part) in header.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if i == 0 { line(String(part)) } else { text += String(repeating: "    ", count: indent) + part + "\n" }
        }
        line("{")
        indent += 1
    }

    mutating func close() {
        indent -= 1
        line("}")
    }

    /// A single default value when constant, otherwise time samples.
    mutating func samples(_ declaration: String, _ values: [(Int, String)], metadata: String? = nil) {
        guard let first = values.first else { return }
        let suffix = metadata.map { " (\($0))" } ?? ""
        if values.count == 1 && first.0 == 0 {
            line("\(declaration) = \(first.1)\(suffix)")
            return
        }
        if !suffix.isEmpty { line(declaration + suffix) }
        line("\(declaration).timeSamples = {")
        indent += 1
        for (time, value) in values { line("\(time): \(value),") }
        indent -= 1
        line("}")
    }
}
