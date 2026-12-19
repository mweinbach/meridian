import Foundation

/// What value width a texture node produces.
public enum TextureResultKind: String, Sendable, Equatable {
    case scalar, colour, input, widest
}

/// The accepted value form, default and bounds of one texture node input.
public enum TexturePortKind: Sendable, Equatable {
    /// A number, a colour or a node name. `nil` default means required.
    case field(defaultValue: TextureValue?)
    /// A number or a scalar node name. `nil` default means required.
    case scalarField(defaultValue: Float?)
    /// A colour or a colour/scalar node name (required).
    case colourField
    /// A constant floating-point number within bounds.
    case number(defaultValue: Float, min: Float, max: Float)
    /// A constant integer within bounds.
    case whole(defaultValue: Int, min: Int, max: Int)
    /// A scalar or two-component constant within bounds.
    case pair(defaultX: Float, defaultY: Float, min: Float, max: Float, whole: Bool)
    /// One word from a fixed list; the first entry is the default.
    case choice([String])
    /// Colour ramp stops `[[position, colour], ...]`.
    case stops

    /// True when the port can accept a wire from another node.
    public var isWireable: Bool {
        switch self {
        case .field, .scalarField, .colourField: true
        default: false
        }
    }
}

/// Metadata describing one input on a texture node kind.
public struct TexturePortSpec: Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let kind: TexturePortKind
    public let note: String
}

/// Metadata describing one texture node kind, derived directly from `TextureKind.specs`.
public struct TextureNodeSpec: Sendable, Equatable, Identifiable {
    public var id: String { kind }
    public let kind: String
    public let summary: String
    public let result: TextureResultKind
    public let isFilter: Bool
    public let isDomain: Bool
    public let inputs: [TexturePortSpec]
}

/// One rendered preview image as top-to-bottom RGBA8 bytes.
public struct TexturePreviewImage: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let rgba: [UInt8]
    public let isColour: Bool
}

/// The result of validating a texture graph without rendering pixels.
public struct TextureGraphValidation: Sendable, Equatable {
    public let error: String?
    public let seams: [String]
    public let unused: [String]
    /// `true` when the node outputs a colour, `false` when scalar.
    public let nodeIsColour: [String: Bool]
}

/// Rendered output-channel previews and optional per-node thumbnails.
public struct TextureGraphPreview: Sendable, Equatable {
    public let outputs: [String: TexturePreviewImage]
    public let thumbnails: [String: TexturePreviewImage]
    public let validation: TextureGraphValidation
}

extension TextureValue {
    /// Linear RGB values parsed from `[r, g, b]` or an sRGB `"#rrggbb"` string.
    public var linearRGB: SIMD3<Float>? { colour }
}

extension TextureGraph {
    /// Registered `SceneAsset.kind` for each baked map name, matching `generateTexture`.
    public static let assetKinds: [String: String] = [
        "color": "texture", "normal": "normal", "orm": "orm", "height": "height",
        "emission": "texture", "flow": "height", "deposition": "height", "slope": "height",
    ]

    /// Complete node catalog derived directly from the engine's internal `TextureKind` table.
    public static let nodeSpecs: [TextureNodeSpec] = TextureKind.allCases.map { kind in
        let spec = kind.spec
        let result: TextureResultKind = switch kind.result {
        case .scalar: .scalar
        case .colour: .colour
        case .input: .input
        case .widest: .widest
        }
        let inputs = spec.inputs.map { input -> TexturePortSpec in
            let portKind: TexturePortKind = switch input.input {
            case .field(let fallback): .field(defaultValue: fallback)
            case .scalarField(let fallback): .scalarField(defaultValue: fallback)
            case .colourField: .colourField
            case .number(let fallback, let range): .number(defaultValue: fallback, min: range.lowerBound, max: range.upperBound)
            case .whole(let fallback, let range): .whole(defaultValue: fallback, min: range.lowerBound, max: range.upperBound)
            case .pair(let fallback, let range, let whole):
                .pair(defaultX: fallback.x, defaultY: fallback.y, min: range.lowerBound, max: range.upperBound, whole: whole)
            case .choice(let options): .choice(options)
            case .stops: .stops
            }
            return TexturePortSpec(name: input.name, kind: portKind, note: input.note)
        }
        return TextureNodeSpec(kind: kind.rawValue, summary: spec.summary, result: result,
                               isFilter: kind.isFilter, isDomain: kind.isDomain, inputs: inputs)
    }

    /// Validate the graph and return its error (if any), seam warnings, unused nodes and inferred output types.
    public func validate() -> TextureGraphValidation {
        do {
            let program = try compile()
            var types = [String: Bool]()
            for node in program.nodes { types[node.name] = node.colour }
            for name in program.unused where types[name] == nil {
                if let sub = reachableSubgraph(for: name, size: Self.sizeRange.lowerBound),
                   let subProgram = try? sub.compile(),
                   let last = subProgram.nodes.first(where: { $0.name == name }) {
                    types[name] = last.colour
                }
            }
            return TextureGraphValidation(error: nil, seams: program.seams, unused: program.unused, nodeIsColour: types)
        } catch let error as TextureGraphError {
            var types = [String: Bool]()
            for name in nodes.keys.sorted() {
                if let sub = reachableSubgraph(for: name, size: Self.sizeRange.lowerBound),
                   let subProgram = try? sub.compile(),
                   let entry = subProgram.nodes.first(where: { $0.name == name }) {
                    types[name] = entry.colour
                }
            }
            return TextureGraphValidation(error: error.message, seams: [], unused: [], nodeIsColour: types)
        } catch {
            return TextureGraphValidation(error: error.localizedDescription, seams: [], unused: [], nodeIsColour: [:])
        }
    }

    /// Render fast RGBA8 preview images for every connected output channel (plus derived normal
    /// when height is set) and optional per-node thumbnails (including unused nodes and valid
    /// subgraphs when another node has an error).
    public func renderPreview(size: Int = 256, thumbnailSize: Int = 64, threads: Int? = nil) -> TextureGraphPreview {
        let previewSize = min(max(size, Self.sizeRange.lowerBound), 1024)
        let thumbSize = thumbnailSize > 0 ? min(max(thumbnailSize, Self.sizeRange.lowerBound), 256) : 0
        let workers = max(1, threads ?? TextureWork.defaultThreads)
        let validation = validate()
        var outputImages = [String: TexturePreviewImage]()
        var thumbImages = [String: TexturePreviewImage]()

        var sized = self
        sized.width = previewSize
        sized.height = previewSize
        sized.exr = nil
        if let program = try? sized.compile() {
            let (planes, heights) = Self.evaluateFilterPlanes(program: program, threads: workers, includeHeight: true)
            let strength = normalStrength ?? 1
            let channels = Self.previewChannels(for: program.outputs)
            let w = program.width, h = program.height
            var rows = [[String: [UInt8]]](repeating: [:], count: h)
            let frozenPlanes = planes, frozenHeights = heights
            rows.withUnsafeMutableBufferPointer { buffer in
                nonisolated(unsafe) let target = buffer
                TextureWork.rows(h, threads: workers) { y in
                    target[y] = Self.previewRow(y, program: program, planes: frozenPlanes, heights: frozenHeights,
                                                normalStrength: strength, channels: channels)
                }
            }
            for channel in channels {
                var out = [UInt8](repeating: 255, count: w * h * 4)
                for y in 0..<h {
                    let line = rows[y][channel]!
                    out.replaceSubrange((y * w * 4)..<((y + 1) * w * 4), with: line)
                }
                let isColour = channel == "color" || channel == "emission" || channel == "normal"
                outputImages[channel] = TexturePreviewImage(width: w, height: h, rgba: out, isColour: isColour)
            }
        }

        if thumbSize > 0 {
            var thumbGraph = self
            thumbGraph.width = thumbSize
            thumbGraph.height = thumbSize
            thumbGraph.exr = nil
            if let program = try? thumbGraph.compile() {
                let (planes, _) = Self.evaluateFilterPlanes(program: program, threads: workers, includeHeight: false)
                let rendered = Self.renderAllNodes(program: program, planes: planes, threads: workers)
                for (name, image) in rendered { thumbImages[name] = image }
            }
            for name in nodes.keys.sorted() where thumbImages[name] == nil {
                guard let sub = reachableSubgraph(for: name, size: thumbSize),
                      let program = try? sub.compile(),
                      let index = program.nodes.firstIndex(where: { $0.name == name }) else { continue }
                let (planes, _) = Self.evaluateFilterPlanes(program: program, threads: workers, includeHeight: false)
                let image = Self.renderSingleNode(index, program: program, planes: planes, threads: 1)
                thumbImages[name] = image
            }
        }

        return TextureGraphPreview(outputs: outputImages, thumbnails: thumbImages, validation: validation)
    }

    private func reachableSubgraph(for target: String, size: Int) -> TextureGraph? {
        guard nodes[target] != nil else { return nil }
        var kept = [String: TextureNode]()
        var visiting = Set<String>()
        func visit(_ name: String) -> Bool {
            if kept[name] != nil { return true }
            if visiting.contains(name) { return false }
            guard let node = nodes[name], let kind = TextureKind(rawValue: node.kind) else { return false }
            visiting.insert(name)
            for input in kind.spec.inputs {
                switch input.input {
                case .field, .scalarField, .colourField:
                    if case .text(let ref)? = node.inputs[input.name], !ref.hasPrefix("#") {
                        guard visit(ref) else { return false }
                    }
                default: break
                }
            }
            visiting.remove(name)
            kept[name] = node
            return true
        }
        guard visit(target) else { return nil }
        return TextureGraph(nodes: kept, outputs: ["color": .text(target)], width: size, height: size, seed: seed)
    }

    private static func previewChannels(for outputs: [String: TextureProgram.Arg]) -> [String] {
        var result = [String]()
        for name in Self.outputNames {
            if outputs[name] != nil { result.append(name) }
            else if name == "normal", outputs["height"] != nil { result.append("normal") }
        }
        return result
    }

    private static func evaluateFilterPlanes(program: TextureProgram, threads: Int,
                                             includeHeight: Bool) -> ([Int: TexturePlane], TexturePlane?) {
        var planes = [Int: TexturePlane]()
        var heights: TexturePlane?
        for (index, node) in program.nodes.enumerated() where node.kind.isFilter {
            let input = program.arg(node, "input")
            let source: TexturePlane
            if case .node(let j) = input, let ready = planes[j] { source = ready }
            else if includeHeight, case .node(let j) = input, case .node(j)? = program.outputs["height"], let heights {
                source = heights
            } else {
                let colour = node.kind == .blur && {
                    if case .node(let j) = input { return program.nodes[j].colour }
                    if case .colour = input { return true }
                    return false
                }()
                source = TexturePlane.evaluate(input, colour: colour, program: program, planes: planes, threads: threads)
                if includeHeight, case .node(let j) = input, case .node(j)? = program.outputs["height"] {
                    heights = source
                }
            }
            planes[index] = TextureFilters.run(node, program: program, input: source, threads: threads)
        }
        if includeHeight, heights == nil, let arg = program.outputs["height"] {
            if case .node(let j) = arg, let ready = planes[j], !ready.colour { heights = ready }
            else { heights = TexturePlane.evaluate(arg, colour: false, program: program, planes: planes, threads: threads) }
        }
        return (planes, heights)
    }

    private static func previewRow(_ y: Int, program: TextureProgram, planes: [Int: TexturePlane],
                                   heights: TexturePlane?, normalStrength: Float, channels: [String]) -> [String: [UInt8]] {
        let w = program.width, outputs = program.outputs
        let evaluator = TextureSpanEvaluator(program: program, planes: planes)
        let spot = evaluator.row(y)
        func lane(_ name: String, _ fallback: Float) -> TextureLane {
            outputs[name].map { evaluator.value($0, spot) } ?? TextureLane(r: [Float](repeating: fallback, count: w))
        }
        var result = [String: [UInt8]]()
        for channel in channels {
            var out = [UInt8](repeating: 255, count: w * 4)
            switch channel {
            case "color":
                let c = lane("color", 0)
                let alpha = outputs["opacity"] != nil ? lane("opacity", 1).r : nil
                let (r, g, b) = (c.channel(0), c.channel(1), c.channel(2))
                for x in 0..<w {
                    out[x * 4] = pngByte(r[x], sRGB: true)
                    out[x * 4 + 1] = pngByte(g[x], sRGB: true)
                    out[x * 4 + 2] = pngByte(b[x], sRGB: true)
                    out[x * 4 + 3] = alpha.map { pngByte($0[x]) } ?? 255
                }
            case "emission":
                let c = lane("emission", 0)
                let (r, g, b) = (c.channel(0), c.channel(1), c.channel(2))
                for x in 0..<w {
                    out[x * 4] = pngByte(r[x], sRGB: true)
                    out[x * 4 + 1] = pngByte(g[x], sRGB: true)
                    out[x * 4 + 2] = pngByte(b[x], sRGB: true)
                }
            case "normal":
                if outputs["normal"] != nil {
                    let n = lane("normal", 0.5)
                    let (r, g, b) = (n.channel(0), n.channel(1), n.channel(2))
                    for x in 0..<w {
                        out[x * 4] = pngByte(r[x])
                        out[x * 4 + 1] = pngByte(g[x])
                        out[x * 4 + 2] = pngByte(b[x])
                    }
                } else if let heights {
                    for x in 0..<w {
                        let n = TextureFilters.normal(heights, x, y, strength: normalStrength)
                        out[x * 4] = pngByte(n.x)
                        out[x * 4 + 1] = pngByte(n.y)
                        out[x * 4 + 2] = pngByte(n.z)
                    }
                } else {
                    for x in 0..<w { out[x * 4] = 128; out[x * 4 + 1] = 128; out[x * 4 + 2] = 255 }
                }
            case "roughness":
                let v = lane("roughness", 0.5).r
                for x in 0..<w {
                    let b = pngByte(max(0.045, v[x]))
                    out[x * 4] = b; out[x * 4 + 1] = b; out[x * 4 + 2] = b
                }
            case "height":
                if let heights {
                    let base = y * w
                    for x in 0..<w {
                        let b = pngByte(heights.channels[0][base + x])
                        out[x * 4] = b; out[x * 4 + 1] = b; out[x * 4 + 2] = b
                    }
                }
            default:
                let fallback: Float = channel == "occlusion" || channel == "opacity" ? 1 : 0
                let v = lane(channel, fallback).r
                for x in 0..<w {
                    let b = pngByte(v[x])
                    out[x * 4] = b; out[x * 4 + 1] = b; out[x * 4 + 2] = b
                }
            }
            result[channel] = out
        }
        return result
    }

    private static func renderAllNodes(program: TextureProgram, planes: [Int: TexturePlane],
                                       threads: Int) -> [String: TexturePreviewImage] {
        let w = program.width, h = program.height, count = program.nodes.count
        guard count > 0 else { return [:] }
        var rowData = [[[UInt8]]](repeating: [], count: h)
        rowData.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let target = buffer
            TextureWork.rows(h, threads: threads) { y in
                let evaluator = TextureSpanEvaluator(program: program, planes: planes)
                let spot = evaluator.row(y)
                var perNode = [[UInt8]]()
                perNode.reserveCapacity(count)
                for i in 0..<count {
                    let node = program.nodes[i]
                    let lane = evaluator.evaluate(i, spot)
                    perNode.append(packNodeRow(lane, width: w, colour: node.colour, sRGB: node.colour && node.kind != .normal))
                }
                target[y] = perNode
            }
        }
        var images = [String: TexturePreviewImage]()
        for i in 0..<count {
            var rgba = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0..<h {
                rgba.replaceSubrange((y * w * 4)..<((y + 1) * w * 4), with: rowData[y][i])
            }
            images[program.nodes[i].name] = TexturePreviewImage(width: w, height: h, rgba: rgba, isColour: program.nodes[i].colour)
        }
        return images
    }

    private static func renderSingleNode(_ index: Int, program: TextureProgram, planes: [Int: TexturePlane],
                                         threads: Int) -> TexturePreviewImage {
        let w = program.width, h = program.height
        let node = program.nodes[index]
        let sRGB = node.colour && node.kind != .normal
        var rowData = [[UInt8]](repeating: [], count: h)
        rowData.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let target = buffer
            TextureWork.rows(h, threads: threads) { y in
                let evaluator = TextureSpanEvaluator(program: program, planes: planes)
                let lane = evaluator.evaluate(index, evaluator.row(y))
                target[y] = packNodeRow(lane, width: w, colour: node.colour, sRGB: sRGB)
            }
        }
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            rgba.replaceSubrange((y * w * 4)..<((y + 1) * w * 4), with: rowData[y])
        }
        return TexturePreviewImage(width: w, height: h, rgba: rgba, isColour: node.colour)
    }

    private static func packNodeRow(_ lane: TextureLane, width: Int, colour: Bool, sRGB: Bool) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: width * 4)
        if colour {
            let (r, g, b) = (lane.channel(0), lane.channel(1), lane.channel(2))
            for x in 0..<width {
                out[x * 4] = pngByte(r[x], sRGB: sRGB)
                out[x * 4 + 1] = pngByte(g[x], sRGB: sRGB)
                out[x * 4 + 2] = pngByte(b[x], sRGB: sRGB)
            }
        } else {
            let r = lane.channel(0)
            for x in 0..<width {
                let b = pngByte(r[x], sRGB: false)
                out[x * 4] = b; out[x * 4 + 1] = b; out[x * 4 + 2] = b
            }
        }
        return out
    }
}
