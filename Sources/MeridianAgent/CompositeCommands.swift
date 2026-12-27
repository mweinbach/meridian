import Foundation
import Meridian

extension Catalog {
    static let compositeCommands: [String: Operation] = [
        "setGrade": Operation("Set or replace the scene's compositing and color grading stack, or a named shot's override when sequence and shot are given. Validates every field and referenced .cube LUT before mutating the scene. See Docs/Compositing.md.", required: ["grade"], [
            "grade": "compositeStack {enabled?, transform?, exposure?, passPolicy?, passSamples?, layers?, graph?: {nodes, output}}. See Docs/Compositing.md.",
            "edit": "named edit master, or its clip when clip is supplied. Omit sequence and shot.",
            "clip": "zero-based clip index inside edit",
            "sequence": "optional cutscene name when setting a shot's override (requires shot)",
            "shot": "optional shot name inside sequence whose grade override to replace (requires sequence)"
        ]),
        "clearGrade": Operation("Remove the grade at exactly one scope. The default is the scene.", [
            "edit": "named edit master, or its clip when clip is supplied. Omit sequence and shot.",
            "clip": "zero-based clip index inside edit",
            "sequence": "optional cutscene name when clearing a shot's override (requires shot)",
            "shot": "optional shot name inside sequence whose grade override to clear (requires sequence)"
        ]),
        "gradeReport": Operation("Inspect the stored grade and node graph at scene, shot, clip or master scope, required passes, precedence and display transforms.", [
            "edit": "named edit master, or its clip when clip is supplied. Omit sequence and shot.",
            "clip": "zero-based clip index inside edit",
            "sequence": "optional cutscene name (requires shot)",
            "shot": "optional shot name inside sequence (requires sequence)"
        ]),
        "compositeFrame": Operation("Composite either the live scene or an existing multi-layer .exr file through an inline grade (or the active scene/shot grade) with a display transform and exposure. Writes png, beforePng and/or exr and returns scene-linear luminance statistics (min, mean, p99, max, clippedFraction).", [
            "input": "optional workspace/project-relative .exr file path; omit to render the live scene",
            "inputColor": "encoding of EXR beauty RGB only, default linearRec709. Live CG and auxiliary data are never decoded.",
            "grade": "optional inline compositeStack object; omit to use the scene or active shot grade",
            "transform": "filmic | filmicRec709 | agx | agxPunchy | pq | hlg | linear; default active grade's transform, shot transform or agx",
            "exposure": "display exposure offset in EV, -24...24, default 0",
            "frameIndex": "integer plate, tracking, roto and lens grain frame, default live tick (or 0 for input EXR)",
            "png": "optional *.png graded display-mapped output (requires an SDR transform)",
            "beforePng": "optional *.png ungraded display-mapped output with the same transform and exposure",
            "exr": "optional *.exr graded scene-linear output (preserves auxiliary pass layers untouched)",
            "width": "live render width in pixels, 1...16384, default 640",
            "height": "live render height in pixels, 1...16384, default 360",
            "scale": "live render scale, 0.1...4, default 1",
            "backend": "live render backend: software (default) or metal",
            "samples": "live path-tracing samples per pixel, \(RayRenderer.sampleRange)",
            "bounces": "live path-tracing bounces, \(RayRenderer.bounceRange), default 2 (requires samples)",
            "denoise": "denoise Metal path tracing, default false",
            "clamp": "path-tracer indirect firefly clamp, > 0 and <= 65504 (requires samples)",
            "sequence": "optional cutscene to start on an isolated copy (live render only)",
            "ticks": "advance the live preview copy by 0...216000 ticks (live render only)",
            "viewpoint": "private camera override {position, lookAt, orthographicHeight?, fovY?, lens?} (live render only)",
            "matteSamples": "Cryptomatte coverage samples per pixel axis, 1...8, default 3 (live render only)"
        ]),
        "inspectLUT": Operation("Parse and validate an Adobe/Iridas 3D .cube LUT file inside the workspace, returning title, size, domain bounds and SHA-256 digest.", required: ["path"], [
            "path": "workspace/project-relative .cube file path"
        ])
    ]

    static func compositeParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard compositeCommands[operation] != nil else { return nil }
        func choices(_ values: [String]) -> [String: JSON] {
            ["type": .string("string"), "enum": .array(values.map(JSON.string))]
        }
        func number(_ low: Double, _ high: Double, integer: Bool = false) -> [String: JSON] {
            ["type": .string(integer ? "integer" : "number"), "minimum": .real(low), "maximum": .real(high)]
        }
        var shape: [String: JSON]
        switch name {
        case "grade":
            shape = ["type": .string("object"), "additionalProperties": .bool(false), "properties": .object([
                "enabled": .object(["type": .string("boolean")]),
                "transform": .object(choices(DisplayTransform.allCases.map(\.rawValue))),
                "workingSpace": .object(choices(SceneColorSpace.allCases.map(\.rawValue))),
                "exposure": .object(number(-24, 24)),
                "graph": .object([
                    "type": .string("object"), "additionalProperties": .bool(false),
                    "required": .array([.string("nodes"), .string("output")]),
                    "properties": .object([
                        "output": .object(["type": .string("string")]),
                        "nodes": .object([
                            "type": .string("array"), "minItems": .integer(1), "maxItems": .integer(CompositeGraph.maximumNodes),
                            "items": .object([
                                "type": .string("object"), "required": .array([.string("id"), .string("kind")]),
                                "properties": .object([
                                    "id": .object(["type": .string("string")]),
                                    "kind": .object(choices(CompositeNode.Kind.allCases.map(\.rawValue))),
                                    "input": .object(["type": .string("string")]),
                                    "foreground": .object(["type": .string("string")]),
                                    "factor": .object(["type": .string("string")]),
                                    "path": .object(["type": .string("string")]),
                                    "plate": .object(["type": .string("object")]),
                                    "track": .object(["type": .string("object")]),
                                    "roto": .object(["type": .string("object")]),
                                    "key": .object(["type": .string("object")]),
                                    "inputColor": .object(choices(InputColorSpace.allCases.map(\.rawValue))),
                                    "ocio": .object(["type": .string("object"), "description": .string(OCIOBake.capabilities)]),
                                    "pass": .object(choices(RenderPass.allCases.filter { $0 != .object }.map(\.rawValue))),
                                    "layer": .object(["type": .string("object")]),
                                    "mask": .object(["type": .string("object")]),
                                    "blend": .object(choices(CompositeBlend.allCases.map(\.rawValue))),
                                    "opacity": .object(number(0, 1)), "radius": .object(number(0, 128)),
                                    "x": .object(number(-32768, 32768)), "y": .object(number(-32768, 32768)),
                                    "scale": .object(number(0.01, 100)), "angle": .object(number(-360, 360))
                                ])
                            ])
                        ])
                    ])
                ]),
                "passPolicy": .object(choices(PassPolicy.allCases.map(\.rawValue))),
                "passSamples": .object(number(1, 256, integer: true)),
                "layers": .object([
                    "type": .string("array"), "maxItems": .integer(CompositeStack.maximumLayers),
                    "items": .object([
                        "type": .string("object"), "required": .array([.string("kind")]),
                        "properties": .object([
                            "id": .object(["type": .string("string"), "minLength": .integer(1), "maxLength": .integer(160)]),
                            "name": .object(["type": .string("string"), "maxLength": .integer(160)]),
                            "enabled": .object(["type": .string("boolean")]),
                            "opacity": .object(number(0, 1)),
                            "blend": .object(choices(CompositeBlend.allCases.map(\.rawValue))),
                            "mask": .object(["type": .string("object")]),
                            "kind": .object(choices(CompositeLayerKind.Tag.allCases.map(\.rawValue)))
                        ])
                    ])
                ])
            ])]
        case "transform": shape = choices(DisplayTransform.allCases.map(\.rawValue))
        case "inputColor": shape = choices(InputColorSpace.allCases.map(\.rawValue))
        case "exposure": shape = number(-24, 24)
        case "frameIndex", "clip": shape = ["type": .string("integer")]
        case "edit": shape = ["type": .string("string")]
        case "width", "height": shape = number(1, 16384, integer: true)
        case "scale": shape = number(0.1, 4)
        case "backend": shape = choices(["software", "metal"])
        case "samples": shape = number(Double(RayRenderer.sampleRange.lowerBound), Double(RayRenderer.sampleRange.upperBound), integer: true)
        case "bounces": shape = number(Double(RayRenderer.bounceRange.lowerBound), Double(RayRenderer.bounceRange.upperBound), integer: true)
        case "denoise": shape = ["type": .string("boolean")]
        case "clamp": shape = ["type": .string("number"), "exclusiveMinimum": .integer(0), "maximum": .integer(65504)]
        case "ticks": shape = number(0, 216_000, integer: true)
        case "matteSamples": shape = number(1, 8, integer: true)
        case "viewpoint": shape = ["type": .string("object")]
        case "input", "png", "beforePng", "exr", "path", "sequence", "shot": shape = ["type": .string("string")]
        default: return nil
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

private struct GradeLayerSummary: Encodable {
    let index: Int
    let id: String?
    let name: String?
    let kind: String
    let enabled: Bool
    let opacity: Float
    let blend: String
    let masked: Bool
    let requiredPasses: [String]

    init(_ layer: CompositeLayer, index: Int) {
        self.index = index
        id = layer.id
        name = layer.name
        kind = layer.kind.tag.rawValue
        enabled = layer.isEnabled
        opacity = layer.effectiveOpacity
        blend = layer.effectiveBlend.rawValue
        masked = layer.mask.map { !$0.isEmpty } ?? false
        requiredPasses = layer.requiredPasses.sorted().map(\.rawValue)
    }
}

private struct SetGradeResult: Encodable {
    let scope: String
    let edit: String?
    let clip: Int?
    let graph: CompositeGraph?
    let sequence: String?
    let shot: String?
    let enabled: Bool
    let transform: String?
    let exposure: Float?
    let layerCount: Int
    let layers: [GradeLayerSummary]
    let requiredPasses: [String]
}

private struct ClearGradeResult: Encodable {
    let scope: String
    let edit: String?
    let clip: Int?
    let sequence: String?
    let shot: String?
    let cleared: Bool
}

private struct GradeReportResult: Encodable {
    let scope: String
    let edit: String?
    let clip: Int?
    let sequence: String?
    let shot: String?
    let grade: CompositeStack?
    let effectiveSource: String
    let effectiveGrade: CompositeStack?
    let effectiveTransform: String
    let workingSpace: String
    let outputPrimaries: String
    let outputTransfer: String
    let ocioSupport: String
    let requiredPasses: [String]
    let availableTransforms: [String]
    let sdrTransforms: [String]
    let hdrTransforms: [String]
    let blendModes: [String]
    let layerKinds: [String]
}

private struct CompositeFrameResult: Encodable {
    let source: String
    let width: Int
    let height: Int
    let transform: String
    let exposure: Float
    let frameIndex: Int
    let layerCount: Int
    let appliedLayers: Int
    let requiredPasses: [String]
    let png: String?
    let beforePng: String?
    let exr: String?
    let min: Double
    let mean: Double
    let p99: Double
    let max: Double
    let clippedFraction: Double
}

private struct InspectLUTResult: Encodable {
    let path: String
    let title: String?
    let size: Int
    let entryCount: Int
    let domainMin: [Float]
    let domainMax: [Float]
    let sha256: String
}

extension AgentSession {
    func compositeOperation(_ op: String, _ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        switch op {
        case "setGrade": return try setGrade(a)
        case "clearGrade": return try clearGrade(a)
        case "gradeReport": return try gradeReport(a)
        case "compositeFrame": return try compositeFrame(a, renderer: renderer)
        case "inspectLUT": return try inspectLUT(a)
        default: throw Fault("Unknown composite operation: \(op)")
        }
    }

    private struct GradeTarget {
        let sequence, shot, edit: String?
        let clip: Int?
        var name: String {
            if edit != nil { return clip == nil ? "master" : "clip" }
            return shot == nil ? "scene" : "shot"
        }
    }

    private func gradeScope(_ a: Arguments) throws -> GradeTarget {
        let sequence = try a.optionalString("sequence")
        let shot = try a.optionalString("shot")
        let edit = try a.optionalString("edit")
        let clip = try a.fields["clip"].map { _ in try a.integer("clip", default: -1) }
        guard (sequence == nil) == (shot == nil), sequence == nil || edit == nil, edit != nil || clip == nil else {
            throw Fault("Specify sequence and shot, edit with optional clip, or omit all targets for scene")
        }
        if let edit {
            guard let cut = game.edits[edit] else { throw Fault("Unknown edit \(edit)", code: "notFound") }
            if let clip, !cut.clips.indices.contains(clip) { throw Fault("Invalid clip index \(clip) in \(edit)") }
        }
        return GradeTarget(sequence: sequence, shot: shot, edit: edit, clip: clip)
    }

    private func writeGrade(_ stack: CompositeStack?, to target: GradeTarget) throws {
        if let name = target.edit {
            guard var edit = game.edits[name] else { throw Fault("Unknown edit \(name)", code: "notFound") }
            if let i = target.clip { edit.clips[i].grade = stack } else { edit.grade = stack }
            try game.setEdit(edit, named: name)
        } else if let sequence = target.sequence, let name = target.shot {
            guard var shot = game.cutscenes[sequence]?.shot(named: name) else {
                throw Fault("Sequence \(sequence) has no shot named \(name)", code: "notFound")
            }
            shot.grade = stack
            try game.setShot(shot, named: name, in: sequence)
        } else {
            var environment = game.environment
            environment.grade = stack
            guard environment.isValid else { throw Fault("Invalid environment grade") }
            game.environment = environment
        }
        frame = nil
    }

    func decodeGrade(_ value: JSON) throws -> CompositeStack {
        guard case .object = value else { throw Fault("grade must be an object") }
        let data = try JSONEncoder().encode(value)
        var stack: CompositeStack
        do {
            stack = try JSONDecoder().decode(CompositeStack.self, from: data)
        } catch let error as CompositeError {
            throw Fault(error.message)
        } catch let error as DecodingError {
            throw Fault(error.localizedDescription)
        }
        try expandGradeAssets(&stack)
        do {
            try stack.validate()
        } catch let error as CompositeError {
            throw Fault(error.message)
        }
        return stack
    }

    func expandGradeAssets(_ stack: inout CompositeStack) throws {
        func expand(_ layer: inout CompositeLayer) throws {
            if case .lut3d(var lut) = layer.kind, lut.path.hasPrefix("@") {
                lut.path = try expanded(lut.path)
                layer.kind = .lut3d(lut)
            }
        }
        for i in stack.layers.indices { try expand(&stack.layers[i]) }
        guard var graph = stack.graph else { return }
        for i in graph.nodes.indices {
            if let path = graph.nodes[i].path, path.hasPrefix("@") { graph.nodes[i].path = try expanded(path) }
            if var plate = graph.nodes[i].plate {
                plate.paths = try plate.paths.map { $0.hasPrefix("@") ? try expanded($0) : $0 }
                graph.nodes[i].plate = plate
            }
            if var layer = graph.nodes[i].layer {
                try expand(&layer)
                graph.nodes[i].layer = layer
            }
        }
        stack.graph = graph
    }

    private func validateLUTs(in stack: CompositeStack, includeDisabled: Bool) throws {
        let processors = stack.graph?.nodes.compactMap(\.ocio) ?? []
        for path in stack.lutPaths(includeDisabled: includeDisabled) {
            do {
                let lut = try Compositor.loadLUT(path, root: root)
                for bake in processors where bake.path == path {
                    _ = try bake.processor { _ in lut }
                }
            } catch let error as CompositeError {
                throw Fault(error.message)
            }
        }
    }

    private func setGrade(_ a: Arguments) throws -> SetGradeResult {
        let scope = try gradeScope(a)
        guard let raw = a.fields["grade"] else { throw Fault("Missing field: grade") }
        let stack = try decodeGrade(raw)
        try validateLUTs(in: stack, includeDisabled: true)
        for path in Set(stack.graph?.nodes.flatMap(\.imagePaths) ?? []).sorted() {
            do { _ = try Compositor.loadImage(path, root: root) }
            catch let error as CompositeError { throw Fault(error.message) }
        }
        try writeGrade(stack, to: scope)
        return SetGradeResult(
            scope: scope.name, edit: scope.edit, clip: scope.clip, graph: stack.graph,
            sequence: scope.sequence,
            shot: scope.shot,
            enabled: stack.isEnabled,
            transform: stack.transform?.rawValue,
            exposure: stack.exposure,
            layerCount: stack.layers.count,
            layers: stack.layers.enumerated().map { GradeLayerSummary($0.element, index: $0.offset) },
            requiredPasses: stack.requiredPasses.sorted().map(\.rawValue)
        )
    }

    private func clearGrade(_ a: Arguments) throws -> ClearGradeResult {
        let scope = try gradeScope(a)
        try writeGrade(nil, to: scope)
        return ClearGradeResult(scope: scope.name, edit: scope.edit, clip: scope.clip,
                                sequence: scope.sequence, shot: scope.shot, cleared: true)
    }

    private func gradeReport(_ a: Arguments) throws -> GradeReportResult {
        let scope = try gradeScope(a)
        let targetGrade: CompositeStack?
        let sceneGrade = game.environment.grade
        let effective: CompositeStack?
        let source: String
        let effectiveTransform: DisplayTransform
        if let name = scope.edit, let cut = game.edits[name], scope.clip == nil {
            targetGrade = cut.grade
            effective = Compositor.activeEditGrade(item: nil, edit: cut.grade)
            source = effective == nil ? "none" : "master"
            effectiveTransform = .selectedForEdit(master: cut.grade, scene: sceneGrade)
        } else {
            let clip = scope.clip.flatMap { index in scope.edit.flatMap { game.edits[$0]?.clips[index] } }
            let sequence = clip?.sequence ?? scope.sequence
            let shotName = clip?.shot ?? scope.shot
            let shot = shotName.flatMap { name in sequence.flatMap { game.cutscenes[$0]?.shot(named: name) } }
            if let shotName, shot == nil { throw Fault("No shot named \(shotName)", code: "notFound") }
            if let clip { targetGrade = clip.grade } else if let shot { targetGrade = shot.grade } else { targetGrade = sceneGrade }
            effective = Compositor.activeClipGrade(item: nil, clip: clip?.grade, shot: shot?.grade, environment: sceneGrade)
            source = effective == nil ? "none" : (clip?.grade != nil ? "clip" : (shot?.grade != nil ? "shot" : "scene"))
            effectiveTransform = .selected(shot: shot?.transform, grade: effective)
        }
        return GradeReportResult(
            scope: scope.name, edit: scope.edit, clip: scope.clip,
            sequence: scope.sequence,
            shot: scope.shot,
            grade: targetGrade,
            effectiveSource: source,
            effectiveGrade: effective,
            effectiveTransform: effectiveTransform.rawValue,
            workingSpace: (effective?.workingSpace ?? .rec709).rawValue,
            outputPrimaries: effectiveTransform.signal.primaries.rawValue,
            outputTransfer: effectiveTransform.signal.transfer.rawValue,
            ocioSupport: OCIOBake.capabilities,
            requiredPasses: (effective?.requiredPasses ?? []).sorted().map(\.rawValue),
            availableTransforms: DisplayTransform.allCases.map(\.rawValue),
            sdrTransforms: DisplayTransform.allCases.filter(\.isSDR).map(\.rawValue),
            hdrTransforms: DisplayTransform.allCases.filter(\.isHDR).map(\.rawValue),
            blendModes: CompositeBlend.allCases.map(\.rawValue),
            layerKinds: CompositeLayerKind.Tag.allCases.map(\.rawValue)
        )
    }

    private func inspectLUT(_ a: Arguments) throws -> InspectLUTResult {
        let rawPath = try a.string("path")
        let expandedPath = try expanded(rawPath)
        guard expandedPath.lowercased().hasSuffix(".cube") else {
            throw Fault("path: expected a .cube file, found \"\(rawPath)\"")
        }
        let lut: CubeLUT
        do {
            lut = try Compositor.loadLUT(expandedPath, root: root)
        } catch let error as CompositeError {
            throw Fault(error.message)
        }
        return InspectLUTResult(
            path: rawPath,
            title: lut.title,
            size: lut.size,
            entryCount: lut.entries.count,
            domainMin: [lut.domainMin.x, lut.domainMin.y, lut.domainMin.z],
            domainMax: [lut.domainMax.x, lut.domainMax.y, lut.domainMax.z],
            sha256: lut.digest
        )
    }

    private func compositeFrame(_ a: Arguments, renderer: AgentRenderer) throws -> CompositeFrameResult {
        let inputPath = try a.optionalString("input")
        let exposure = try a.float("exposure", default: 0)
        guard (-24...24).contains(exposure) else { throw Fault("exposure: found \(exposure); allowed -24...24") }

        let inlineGrade: CompositeStack?
        if let rawGrade = a.fields["grade"], rawGrade != .null {
            inlineGrade = try decodeGrade(rawGrade)
        } else {
            inlineGrade = nil
        }

        let inputColor: InputColorSpace
        if let raw = try a.optionalString("inputColor") {
            guard inputPath != nil else { throw Fault("inputColor needs an input EXR. Live beauty is already linear Rec.709.") }
            guard let parsed = InputColorSpace(rawValue: raw) else { throw Fault("Unknown inputColor '\(raw)'") }
            inputColor = parsed
        } else { inputColor = .linearRec709 }
        let explicitTransform: DisplayTransform?
        if let rawTransform = try a.optionalString("transform") {
            guard let parsed = DisplayTransform(rawValue: rawTransform) else {
                let names = DisplayTransform.allCases.map(\.rawValue).joined(separator: ", ")
                throw Fault("transform: found \"\(rawTransform)\"; allowed \(names)")
            }
            explicitTransform = parsed
        } else {
            explicitTransform = nil
        }

        let pngPath = try a.optionalString("png")
        let beforePngPath = try a.optionalString("beforePng")
        let exrPath = try a.optionalString("exr")
        let pngURL = try pngPath.map { try file($0, suffix: ".png") }
        let beforePngURL = try beforePngPath.map { try file($0, suffix: ".png") }
        let exrURL = try exrPath.map { try file($0, suffix: ".exr") }

        let liveOnlyKeys = ["width", "height", "scale", "backend", "samples", "bounces", "denoise", "clamp", "sequence", "ticks", "viewpoint", "matteSamples"]
        if inputPath != nil {
            if let bad = liveOnlyKeys.first(where: { a.fields[$0] != nil }) {
                throw Fault("\(bad) applies only when rendering the live scene; omit input or remove \(bad)")
            }
        }

        let sourceFrame: HDRFrame
        let sourcePasses: PassFrame?
        let sourceLayers: ImageLayers?
        let chosenGrade: CompositeStack?
        let shotTransform: DisplayTransform?
        let frameIndex: Int
        let sourceLabel: String

        if let inputPath {
            let inputURL = try file(inputPath, suffix: ".exr")
            let data: Data
            do { data = try Data(contentsOf: inputURL) }
            catch { throw Fault("input: could not read \(inputPath) (\(error.localizedDescription))", code: "notFound") }
            let layers = try ImageLayers(exr: data)
            let extracted: (frame: HDRFrame, passes: PassFrame)
            do { extracted = try layers.extractCompositeInputs() }
            catch let error as CompositeError { throw Fault(error.message) }
            sourceFrame = extracted.frame.decoded(from: inputColor)
            sourcePasses = extracted.passes
            sourceLayers = layers
            chosenGrade = inlineGrade ?? Compositor.activeGrade(item: nil, shot: game.currentShot?.grade, environment: game.currentEnvironment.grade)
            shotTransform = nil
            frameIndex = a.fields["frameIndex"] == nil ? 0 : try a.integer("frameIndex", default: 0)
            sourceLabel = inputPath
        } else {
            let offset = try a.integer("ticks", default: 0)
            guard (0...216_000).contains(offset) else { throw Fault("ticks: found \(offset); allowed 0...216000") }
            let sequence = try a.optionalString("sequence")
            let view = try (offset > 0 || sequence != nil) ? game.fork() : game
            if let sequence { try view.playCutscene(sequence) }
            if offset > 0 { view.pauseCutscene(false); view.step(ticks: offset) }
            let settings = try RenderSettings(width: a.integer("width", default: 640), height: a.integer("height", default: 360),
                                              scale: a.float("scale", default: 1), exposure: 0)
            let trace = a.fields["samples"] != nil
            let samples = try a.integer("samples", default: 1), bounces = try a.integer("bounces", default: 2)
            guard trace || a.fields["bounces"] == nil else { throw Fault("bounces requires samples") }
            guard RayRenderer.sampleRange.contains(samples), RayRenderer.bounceRange.contains(bounces) else {
                throw Fault("samples must be \(RayRenderer.sampleRange) and bounces \(RayRenderer.bounceRange)")
            }
            let matteSamples = try a.integer("matteSamples", default: 3)
            guard (1...8).contains(matteSamples) else { throw Fault("matteSamples: found \(matteSamples); allowed 1...8") }
            chosenGrade = inlineGrade ?? Compositor.activeGrade(item: nil, shot: view.currentShot?.grade, environment: view.currentEnvironment.grade)
            shotTransform = view.currentShot?.transform
            let camera = try a.viewpoint(default: view.viewCamera)
            let scene = view.scene(indirect: !trace, from: camera, aspect: settings.renderAspect, forRender: true)
            let (rendered, _) = try renderer.render(scene, settings: settings, backend: a.string("backend", default: "software"),
                                                    samples: trace ? samples : nil, bounces: bounces, denoise: a.bool("denoise", default: false),
                                                    clamp: a.fields["clamp"] == nil ? nil : a.float("clamp", default: 0))
            sourceFrame = rendered.resampled(to: settings)
            let needed = chosenGrade?.isEnabled == true ? chosenGrade!.requiredPasses : []
            if needed.isEmpty {
                sourcePasses = nil
            } else {
                sourcePasses = PassTracer().render(scene, previous: nil, width: settings.width, height: settings.height,
                                                   passes: needed, matteSamples: matteSamples, names: view.entities.keys.sorted(),
                                                   policy: chosenGrade?.passPolicy ?? .surface, samples: chosenGrade?.passSamples)
            }
            sourceLayers = nil
            frameIndex = a.fields["frameIndex"] == nil ? view.tick : try a.integer("frameIndex", default: 0)
            sourceLabel = "live"
        }

        let transform = DisplayTransform.selected(override: explicitTransform, shot: shotTransform, grade: chosenGrade,
                                                  jobGrade: inlineGrade != nil, fallback: .agx)
        if (pngURL != nil || beforePngURL != nil) && !transform.isSDR {
            throw Fault("png and beforePng require an SDR transform (filmic, filmicRec709, agx or agxPunchy), found \(transform.rawValue)")
        }

        let graded: HDRFrame
        if let chosenGrade {
            do {
                graded = try Compositor.apply(chosenGrade, to: sourceFrame, passes: sourcePasses,
                                              frameIndex: frameIndex, assetRoot: root)
            } catch let error as CompositeError {
                throw Fault(error.message)
            }
        } else {
            graded = sourceFrame
        }

        let outSettings = try RenderSettings(width: graded.width, height: graded.height, exposure: exposure)
        var writtenPNG: Data?
        if let beforePngURL {
            try transform.png(sourceFrame, settings: outSettings, compress: true).write(to: beforePngURL, options: .atomic)
        }
        if let pngURL {
            let data = transform.png(graded, settings: outSettings, compress: true)
            try data.write(to: pngURL, options: .atomic)
            writtenPNG = data
        }
        if let exrURL {
            var layers = sourceLayers ?? ImageLayers(width: graded.width, height: graded.height)
            layers.set(rgb: nil, graded.pixels)
            layers.markLinearBeauty(grade: chosenGrade, input: a.fields["inputColor"] == nil ? nil : inputColor)
            if sourceLayers == nil, let sourcePasses { sourcePasses.write(into: &layers) }
            try layers.writeEXR(to: exrURL, compression: .preferred)
        }
        if let onPicture, transform.isSDR {
            if let writtenPNG {
                onPicture(writtenPNG)
            } else {
                let factor = min(1.0, 640.0 / Double(max(graded.width, graded.height)))
                let preview = try RenderSettings(width: max(1, Int((Double(graded.width) * factor).rounded())),
                                                 height: max(1, Int((Double(graded.height) * factor).rounded())),
                                                 exposure: exposure)
                onPicture(transform.png(graded, settings: preview, compress: true))
            }
        }

        let stats = Compositor.LuminanceStats(frame: graded, transform: transform, exposure: exposure)
        let activeLayers = chosenGrade?.isEnabled == true ? chosenGrade!.layers.filter { $0.isEnabled && $0.effectiveOpacity > 0 }.count : 0
        return CompositeFrameResult(
            source: sourceLabel,
            width: graded.width,
            height: graded.height,
            transform: transform.rawValue,
            exposure: exposure,
            frameIndex: frameIndex,
            layerCount: chosenGrade?.layers.count ?? 0,
            appliedLayers: activeLayers,
            requiredPasses: (chosenGrade?.requiredPasses ?? []).sorted().map(\.rawValue),
            png: pngPath,
            beforePng: beforePngPath,
            exr: exrPath,
            min: stats.min,
            mean: stats.mean,
            p99: stats.p99,
            max: stats.max,
            clippedFraction: stats.clippedFraction
        )
    }

    /// Apply the active scene/shot grade to a rendered PNG frame for the `render` operation.
    func gradedPNG(image: HDRFrame, settings: RenderSettings, scene: RenderScene, game: Game,
                   grade: CompositeStack, hud: Bool) throws -> Data {
        let needed = grade.requiredPasses
        let passes = needed.isEmpty ? nil : PassTracer().render(
            scene, previous: nil, width: settings.width, height: settings.height,
            passes: needed, matteSamples: 3, names: game.entities.keys.sorted(),
            policy: grade.passPolicy ?? .surface, samples: grade.passSamples
        )
        let graded: HDRFrame
        do {
            graded = try Compositor.apply(grade, to: image.resampled(to: settings), passes: passes,
                                          frameIndex: game.tick, assetRoot: root)
        } catch let error as CompositeError {
            throw Fault(error.message)
        }
        let transform: DisplayTransform = (grade.transform?.isSDR == true ? grade.transform : nil) ?? .filmic
        let display = try RenderSettings(width: settings.width, height: settings.height, exposure: settings.exposure)
        guard hud else { return transform.png(graded, settings: display) }
        let rgb = transform.rgb8(graded, settings: display)
        let count = settings.width * settings.height
        var rgba = [UInt8](repeating: 255, count: count * 4)
        for i in 0..<count {
            rgba[i * 4] = rgb[i * 3]
            rgba[i * 4 + 1] = rgb[i * 3 + 1]
            rgba[i * 4 + 2] = rgb[i * 3 + 2]
        }
        PortableHUD.draw(game, width: settings.width, height: settings.height, pixels: &rgba, skip: false)
        var out = [UInt8](repeating: 0, count: count * 3)
        for i in 0..<count {
            out[i * 3] = rgba[i * 4]
            out[i * 3 + 1] = rgba[i * 4 + 1]
            out[i * 3 + 2] = rgba[i * 4 + 2]
        }
        return HDRFrame.png(width: settings.width, height: settings.height, rgb: out)
    }
}
