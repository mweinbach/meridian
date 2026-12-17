import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

extension TextureGraph {
    /// What a graph writes: encoded files by map name, and notes for the caller.
    public struct Maps: Sendable {
        /// PNG files by map: color, normal, orm, height, emission, and the
        /// grey masks flow, deposition and slope. EXR files
        /// by map name plus ".exr".
        public var files: [String: Data]
        /// Nodes whose result does not repeat at the tile edges, and why.
        public var seams: [String]
        /// Nodes no output reaches.
        public var unused: [String]
    }

    /// The maps this graph writes, in a fixed order. A color output brings
    /// a normal and an ORM map with it so `put.material` can use the set.
    public func maps() throws -> [String] {
        let program = try compile()
        return Self.maps(program.outputs)
    }

    static func maps(_ outputs: [String: TextureProgram.Arg]) -> [String] {
        let has = { outputs[$0] != nil }
        var maps = [String]()
        if has("color") { maps.append("color") }
        if has("color") || has("normal") || has("height") { maps.append("normal") }
        if has("color") || has("occlusion") || has("roughness") || has("metallic") { maps.append("orm") }
        if has("height") { maps.append("height") }
        if has("emission") { maps.append("emission") }
        maps += maskNames.filter(has)
        return maps
    }

    /// Logical CPU pixel bytes of each map once decoded with its mips, as
    /// `generateMaterial` reports them.
    public func storageEstimate() throws -> (mipLevels: Int, bytesByMap: [String: Int], seams: [String], unused: [String]) {
        let program = try compile()
        var w = width, h = height, count = 0, levels = 0
        while true {
            count += w * h
            levels += 1
            if w == 1 && h == 1 { break }
            w = max(1, w / 2); h = max(1, h / 2)
        }
        let packed = width * height >= Texture2D.Level.packingThreshold ? 4 : MemoryLayout<V4>.stride
        var bytes = [String: Int]()
        // A map kept as OpenEXR is registered from that file and stays in floats.
        let floats = Set(exr ?? [])
        for map in Self.maps(program.outputs) {
            let narrow = map == "height" || Self.maskNames.contains(map)
            bytes[map] = count * (floats.contains(map) ? MemoryLayout<V4>.stride : (narrow ? 2 : packed))
        }
        return (levels, bytes, program.seams, program.unused)
    }

    /// Evaluate the graph and encode its maps. The bytes are the same for
    /// every thread count.
    public func render(threads: Int? = nil) throws -> Maps {
        let program = try compile()
        let threads = max(1, threads ?? TextureWork.defaultThreads)
        let outputs = program.outputs, w = width, h = height
        // Filters in dependency order, each from a whole image of its input.
        var planes = [Int: TexturePlane]()
        var heights: TexturePlane?
        for (index, node) in program.nodes.enumerated() where node.kind.isFilter {
            let input = program.arg(node, "input")
            let source: TexturePlane
            if case .node(let j) = input, let ready = planes[j] { source = ready }
            else if case .node(let j) = input, case .node(j)? = outputs["height"], let heights { source = heights }
            else {
                let colour = node.kind == .blur && { if case .node(let j) = input { program.nodes[j].colour } else if case .colour = input { true } else { false } }()
                source = TexturePlane.evaluate(input, colour: colour, program: program, planes: planes, threads: threads)
                // Keep the image of the height output instead of evaluating it twice.
                if case .node(let j) = input, case .node(j)? = outputs["height"] { heights = source }
            }
            planes[index] = TextureFilters.run(node, program: program, input: source, threads: threads)
        }
        if heights == nil, let arg = outputs["height"] {
            if case .node(let j) = arg, let ready = planes[j], !ready.colour { heights = ready }
            else { heights = TexturePlane.evaluate(arg, colour: false, program: program, planes: planes, threads: threads) }
        }
        let normalStrength = normalStrength ?? 1
        let exr = Set(exr ?? [])
        let emissionPlane = exr.contains("emission") ? outputs["emission"].map {
            TexturePlane.evaluate($0, colour: true, program: program, planes: planes, threads: threads)
        } : nil
        let maps = Self.maps(outputs)
        let compress = w * h > Texture2D.Level.packingThreshold
        let opaque = outputs["opacity"] == nil
        var writers = [String: PNGScanlines]()
        for map in maps {
            let format: PNGScanlines.Format = map == "height" || Self.maskNames.contains(map) ? .gray16 : (map == "color" && !opaque ? .rgba : .rgb)
            writers[map] = PNGScanlines(width: w, height: h, format: format, compress: compress)
        }
        // A fixed batch, whatever the thread count, so each PNG stream receives
        // its rows in the same chunks on every machine.
        let frozen = planes, frozenHeights = heights, batch = max(1, min(h, 2_097_152 / w))
        nonisolated(unsafe) let order = maps.map { ($0, writers[$0]!) }
        for first in stride(from: 0, to: h, by: batch) {
            let rows = min(batch, h - first)
            var bytes = [[String: [UInt8]]](repeating: [:], count: rows)
            bytes.withUnsafeMutableBufferPointer { buffer in
                nonisolated(unsafe) let target = buffer
                TextureWork.rows(rows, threads: threads) { k in
                    target[k] = Self.row(first + k, program: program, planes: frozen, heights: frozenHeights,
                                         normalStrength: normalStrength, maps: maps, opaque: opaque)
                }
            }
            let frozenBytes = bytes
            TextureWork.rows(order.count, threads: min(threads, order.count)) { m in
                let (map, writer) = order[m]
                for row in frozenBytes { writer.append(row[map]!) }
            }
        }
        var files = [String: Data]()
        for (map, writer) in order { files[map] = writer.finish() }
        if exr.contains("height"), let heights { files["height.exr"] = try Self.exr(heights, names: ["Y"]) }
        if let emissionPlane { files["emission.exr"] = try Self.exr(emissionPlane, names: ["R", "G", "B"]) }
        return Maps(files: files, seams: program.seams, unused: program.unused)
    }

    private static func row(_ y: Int, program: TextureProgram, planes: [Int: TexturePlane], heights: TexturePlane?,
                            normalStrength: Float, maps: [String], opaque: Bool) -> [String: [UInt8]] {
        let w = program.width, outputs = program.outputs
        let evaluator = TextureSpanEvaluator(program: program, planes: planes)
        let spot = evaluator.row(y)
        func lane(_ name: String, _ fallback: Float) -> TextureLane {
            outputs[name].map { evaluator.value($0, spot) } ?? TextureLane(r: [Float](repeating: fallback, count: w))
        }
        var result = [String: [UInt8]]()
        for map in maps {
            switch map {
            case "color", "emission":
                let c = lane(map, 0), alpha = map == "color" && !opaque ? lane("opacity", 1).r : nil
                let stride = alpha == nil ? 3 : 4
                var out = [UInt8](repeating: 0, count: w * stride)
                let (r, g, b) = (c.channel(0), c.channel(1), c.channel(2))
                for x in 0..<w {
                    out[x * stride] = pngByte(r[x], sRGB: true)
                    out[x * stride + 1] = pngByte(g[x], sRGB: true)
                    out[x * stride + 2] = pngByte(b[x], sRGB: true)
                    if let alpha { out[x * stride + 3] = pngByte(alpha[x]) }
                }
                result[map] = out
            case "orm":
                let o = lane("occlusion", 1).r, r = lane("roughness", 0.5).r, m = lane("metallic", 0).r
                var out = [UInt8](repeating: 0, count: w * 3)
                for x in 0..<w {
                    out[x * 3] = pngByte(o[x])
                    out[x * 3 + 1] = pngByte(max(0.045, r[x]))
                    out[x * 3 + 2] = pngByte(m[x])
                }
                result[map] = out
            case "normal":
                var out = [UInt8](repeating: 128, count: w * 3)
                if outputs["normal"] != nil {
                    let n = lane("normal", 0.5)
                    for x in 0..<w { for c in 0..<3 { out[x * 3 + c] = pngByte(n.channel(c)[x]) } }
                } else if let heights {
                    for x in 0..<w {
                        let n = TextureFilters.normal(heights, x, y, strength: normalStrength)
                        out[x * 3] = pngByte(n.x)
                        out[x * 3 + 1] = pngByte(n.y)
                        out[x * 3 + 2] = pngByte(n.z)
                    }
                } else {
                    for x in 0..<w { out[x * 3 + 2] = 255 }
                }
                result[map] = out
            case "height":
                var out = [UInt8](repeating: 0, count: w * 2)
                if let heights { gray16(heights.channels[0][(y * w)..<(y * w + w)], into: &out) }
                result[map] = out
            default: // a mask
                var out = [UInt8](repeating: 0, count: w * 2)
                gray16(lane(map, 0).r[...], into: &out)
                result[map] = out
            }
        }
        return result
    }

    /// Big-endian 16-bit grey bytes of values clamped to 0...1.
    private static func gray16<C: Collection>(_ values: C, into out: inout [UInt8]) where C.Element == Float {
        for (x, value) in values.enumerated() {
            let code = UInt16((saturate(value) * 65535).rounded())
            out[x * 2] = UInt8(code >> 8)
            out[x * 2 + 1] = UInt8(truncatingIfNeeded: code)
        }
    }

    /// Linear 32-bit OpenEXR bytes of a plane, ZIP compressed where available.
    private static func exr(_ plane: TexturePlane, names: [String]) throws -> Data {
        var image = ImageLayers(width: plane.width, height: plane.height)
        for (c, name) in names.enumerated() { image.set(name, Array(plane.channels[c])) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-texture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("map.exr")
        try image.writeEXR(to: url, compression: EXRCompression.zip.isAvailable ? .zip : .none)
        return try Data(contentsOf: url)
    }
}
