import Foundation

/// Painted values of one paint layer or mask, kept only for the tiles a
/// stroke has reached. Each texel holds, per slot, its value and its
/// coverage: three values and coverage for a colour, one and coverage for
/// the rest. A mask has one slot.
final class PaintPlane: @unchecked Sendable {
    /// Channels in slot order; empty for a mask.
    let channels: [PaintChannel]
    /// First float of each slot and how many values it holds before its coverage.
    let slots: [(offset: Int, width: Int)]
    let stride: Int
    private(set) var tiles: [UnsafeMutableBufferPointer<Float>?]
    /// The owner of each tile's floats. A revision of the canvas holds
    /// these too, and a tile it shares is copied before it is written.
    private(set) var owners: [PaintTile?]

    init(channels: [PaintChannel], tileCount: Int) {
        self.channels = channels
        var slots: [(Int, Int)] = [], offset = 0
        for channel in channels.isEmpty ? [nil] : channels.map(Optional.some) {
            let width = channel?.width ?? 1
            slots.append((offset, width))
            offset += width + 1
        }
        self.slots = slots
        stride = offset
        tiles = [UnsafeMutableBufferPointer<Float>?](repeating: nil, count: tileCount)
        owners = [PaintTile?](repeating: nil, count: tileCount)
    }

    /// The tile's floats to write, made empty the first time it is asked
    /// for and copied first when a revision shares them. Call from one
    /// thread only, before writing a tile.
    func ensure(_ tile: Int) -> UnsafeMutableBufferPointer<Float> {
        if owners[tile] != nil {
            if !isKnownUniquelyReferenced(&owners[tile]) {
                let copy = PaintTile(copying: owners[tile]!)
                owners[tile] = copy
                tiles[tile] = copy.floats
            }
            return tiles[tile]!
        }
        let made = PaintTile(count: stride * PaintAtlas.tileTexels)
        owners[tile] = made
        tiles[tile] = made.floats
        return made.floats
    }

    /// Put back the tiles a revision holds.
    func restore(_ kept: [PaintTile?]) {
        owners = kept
        tiles = kept.map { $0?.floats }
    }

    /// A slot's value and coverage at a texel, zero where nothing is painted.
    @inline(__always) func read(_ i: Int, slot: Int) -> SIMD4<Float> {
        guard let tile = tiles[i >> 12] else { return .zero }
        let s = slots[slot], base = (i & 4095) * stride + s.offset
        if s.width == 3 { return SIMD4(tile[base], tile[base + 1], tile[base + 2], tile[base + 3]) }
        return SIMD4(tile[base], 0, 0, tile[base + 1])
    }

    @inline(__always) func write(_ i: Int, slot: Int, _ v: SIMD4<Float>) {
        let tile = tiles[i >> 12]!, s = slots[slot], base = (i & 4095) * stride + s.offset
        if s.width == 3 {
            tile[base] = v.x
            tile[base + 1] = v.y
            tile[base + 2] = v.z
            tile[base + 3] = v.w
        } else {
            tile[base] = v.x
            tile[base + 1] = v.w
        }
    }

    /// The same values laid out for other channels. Channels it lacks start empty.
    func relaid(_ channels: [PaintChannel]) -> PaintPlane {
        let other = PaintPlane(channels: channels, tileCount: tiles.count)
        for (t, tile) in tiles.enumerated() {
            guard tile != nil else { continue }
            _ = other.ensure(t)
            for (k, channel) in self.channels.enumerated() {
                guard let j = channels.firstIndex(of: channel) else { continue }
                for local in 0..<PaintAtlas.tileTexels { other.write(t << 12 | local, slot: j, read(t << 12 | local, slot: k)) }
            }
        }
        return other
    }

    var touchedTiles: Int { tiles.reduce(0) { $0 + ($1 == nil ? 0 : 1) } }
}

/// The floats of one painted tile.
final class PaintTile: @unchecked Sendable {
    let floats: UnsafeMutableBufferPointer<Float>

    init(count: Int) {
        floats = .allocate(capacity: count)
        floats.initialize(repeating: 0)
    }

    init(copying other: PaintTile) {
        floats = .allocate(capacity: other.floats.count)
        _ = floats.initialize(from: other.floats)
    }

    deinit { floats.deallocate() }
}

/// The finished maps, stored as they are written: sRGB colour and
/// emission, linear occlusion-roughness-metal, tangent normals, 16-bit height.
final class PaintComposite: @unchecked Sendable {
    let color, orm, normal: UnsafeMutableBufferPointer<SIMD4<UInt8>>
    let emission: UnsafeMutableBufferPointer<SIMD4<UInt8>>
    let height: UnsafeMutableBufferPointer<UInt16>

    init(count: Int) {
        color = .allocate(capacity: count)
        color.initialize(repeating: SIMD4(128, 128, 128, 255))
        orm = .allocate(capacity: count)
        orm.initialize(repeating: SIMD4(255, 128, 0, 255))
        normal = .allocate(capacity: count)
        normal.initialize(repeating: SIMD4(128, 128, 255, 255))
        emission = .allocate(capacity: count)
        emission.initialize(repeating: SIMD4(0, 0, 0, 255))
        height = .allocate(capacity: count)
        height.initialize(repeating: 32768)
    }

    deinit {
        color.deallocate()
        orm.deallocate()
        normal.deallocate()
        emission.deallocate()
        height.deallocate()
    }

    /// Linear sRGB-encoded bytes for every 16-bit step of 0...1.
    static let encode: [UInt8] = (0...65535).map { pngByte(Float($0) / 65535, sRGB: true) }

    @inline(__always) static func srgb(_ x: Float) -> UInt8 { encode[Int(saturate(x) * 65535 + 0.5)] }
    @inline(__always) static func byte(_ x: Float) -> UInt8 { UInt8(saturate(x) * 255 + 0.5) }
}

/// Lanes of one texel's channel values: colour 0...2, roughness 3,
/// metallic 4, height 5, emission 6...8, occlusion 9.
typealias PaintLanes = SIMD16<Float>

extension PaintChannel {
    var lanes: Range<Int> {
        switch self {
        case .color: return 0..<3
        case .roughness: return 3..<4
        case .metallic: return 4..<5
        case .height: return 5..<6
        case .emission: return 6..<9
        case .occlusion: return 9..<10
        }
    }

    /// 1 on this channel's lanes.
    var laneMask: PaintLanes {
        var m = PaintLanes.zero
        for i in lanes { m[i] = 1 }
        return m
    }
}

/// Everything a layer needs while compositing.
final class PaintLayerState: @unchecked Sendable {
    var definition: PaintLayer
    var channels: [PaintChannel]
    /// 1 on the lanes the layer writes.
    var lanes = PaintLanes.zero
    /// Blend modes in use and the lanes each covers.
    var blends: [(PaintBlend, PaintLanes)] = []
    var content: PaintPlane?
    /// Strokes of `definition` already laid into `content`.
    var applied = 0
    var fill: PaintFillSampler?
    var generated: PaintField?
    var maskPaint: PaintPlane?
    var maskApplied = 0

    init(_ definition: PaintLayer, channels: [PaintChannel]) {
        self.definition = definition
        self.channels = channels
        setChannels(channels)
    }

    func setChannels(_ channels: [PaintChannel]) {
        self.channels = channels
        lanes = channels.reduce(PaintLanes.zero) { $0 + $1.laneMask }
        var groups: [PaintBlend: PaintLanes] = [:]
        for channel in channels { groups[definition.blend(for: channel), default: .zero] += channel.laneMask }
        blends = PaintBlend.allCases.compactMap { mode in groups[mode].map { (mode, $0) } }
    }

    var opacity: Float { definition.opacity ?? 1 }
    var masked: Bool { generated != nil || maskPaint != nil || definition.mask != nil }

    /// The layer's mask at a covered texel.
    @inline(__always) func mask(_ i: Int) -> Float {
        var m = generated?.values[i] ?? definition.mask?.base ?? 1
        if let paint = maskPaint {
            let v = paint.read(i, slot: 0)
            m += (v.x - m) * v.w
        }
        return m
    }
}

/// A painting at work: the document, the surface it lies on, the painted
/// tiles of every layer and the finished maps, kept up to date tile by
/// tile. Studio and agent operations both paint through one of these, so a
/// stroke drawn live and the same stroke replayed give the same bytes.
public final class SurfacePaintCanvas: @unchecked Sendable {
    public internal(set) var document: SurfacePaint
    public let fingerprint: UInt64
    let atlas: PaintAtlas
    let tree: SurfaceTree
    let threads: Int
    private let lookup: (String) -> Texture2D?
    private var textureCache: [String: Texture2D] = [:]
    private var edgeCache: PaintEdges?
    private var adjacencyCache: PaintAdjacency?
    var states: [String: PaintLayerState] = [:]
    var program: [(step: Int, state: PaintLayerState)] = []
    private var baseLanes = PaintLanes.zero
    private var baseNormal: Texture2D?
    let composite: PaintComposite
    private var pending = Set<Int>()

    /// Values under every layer when the document gives none.
    public static let defaultBase = PaintValues(color: V3(repeating: 0.214), roughness: 0.5, metallic: 0, height: 0,
                                                emission: .zero, occlusion: 1)

    /// Build a canvas: lay out the surface, read flattened layers and any
    /// replay cache through `files`, replay the strokes they do not cover,
    /// generate masks and composite every tile. `textures` resolves texture
    /// keys for fills, masks, stamps and the normal map. A canvas passed as
    /// `reusing` lends its surface layout and any layer whose source has not changed.
    public init(document: SurfacePaint, surface: PaintSurface, textures: @escaping (String) -> Texture2D?,
                files: (String) -> Data? = { _ in nil }, reusing old: SurfacePaintCanvas? = nil, threads: Int? = nil) throws {
        try document.validate()
        self.document = document
        self.threads = max(1, threads ?? TextureWork.defaultThreads)
        lookup = textures
        let print = surface.fingerprint
        fingerprint = print
        if let old, old.fingerprint == print, old.atlas.width == document.width, old.atlas.height == document.height {
            atlas = old.atlas
            tree = old.tree
            edgeCache = old.edgeCache
            adjacencyCache = old.adjacencyCache
        } else {
            atlas = PaintAtlas(surface: surface, width: document.width, height: document.height, threads: self.threads)
            tree = surface.tree()
        }
        guard atlas.coveredTexels > 0 else { throw ModelingError("No UV chart of the surface covers the texture") }
        composite = PaintComposite(count: atlas.tileCount * PaintAtlas.tileTexels)
        let cache = files(Self.cacheFile).flatMap { try? PaintTileFile.readCache($0) } ?? [:]
        try rebuild(old: old?.fingerprint == print ? old : nil, files: files, cache: cache)
        _ = refresh(Set(0..<atlas.tileCount))
        fillFar()
        pending = Set(0..<atlas.tileCount)
    }

    /// Name of the replay cache file beside the document.
    public static let cacheFile = "paint.cache"

    var edges: PaintEdges {
        if let edgeCache { return edgeCache }
        let made = PaintEdges(atlas.surface)
        edgeCache = made
        return made
    }

    var adjacency: PaintAdjacency {
        if let adjacencyCache { return adjacencyCache }
        let made = PaintAdjacency(atlas.surface)
        adjacencyCache = made
        return made
    }

    func texture(_ key: String) -> Texture2D? {
        if let known = textureCache[key] { return known }
        let found = lookup(key)
        if let found { textureCache[key] = found }
        return found
    }

    /// The surface strokes are laid on, for resolving a `BrushPath`.
    public var surfaceTree: SurfaceTree { tree }
    public var width: Int { atlas.width }
    public var height: Int { atlas.height }
    public var tileSize: Int { PaintAtlas.tile }
    public var tileCount: Int { atlas.tileCount }
    /// Texels that lie on the surface, gutters included.
    public var coveredTexels: Int { atlas.coveredTexels }

    /// A tile's pixel rectangle: x, y, width, height.
    public func rectangle(ofTile tile: Int) -> (x: Int, y: Int, width: Int, height: Int) { atlas.rectangle(tile) }

    /// Tiles whose maps changed since the last call, ascending. A viewer uploads just these.
    public func takeChangedTiles() -> [Int] {
        defer { pending.removeAll() }
        return pending.sorted()
    }

    /// The channels a fill gives from its source.
    func available(_ fill: PaintFill) -> [PaintChannel] {
        var set = Set(fill.values?.channels ?? [])
        if let material = fill.material {
            if texture(material + "/color") != nil { set.insert(.color) }
            if texture(material + "/orm") != nil { set.formUnion([.occlusion, .roughness, .metallic]) }
            if texture(material + "/height") != nil { set.insert(.height) }
            if texture(material + "/emission") != nil { set.insert(.emission) }
        }
        if let graph = fill.graph {
            let outputs = graph.outputs.keys
            if outputs.contains("color") { set.insert(.color) }
            if outputs.contains("color") || outputs.contains("roughness") || outputs.contains("metallic") || outputs.contains("occlusion") {
                set.formUnion([.occlusion, .roughness, .metallic])
            }
            if outputs.contains("height") { set.insert(.height) }
            if outputs.contains("emission") { set.insert(.emission) }
        }
        return set.sorted()
    }

    /// Make the layer states agree with the document, keeping what `old` already worked out.
    private func rebuild(old: SurfacePaintCanvas?, files: (String) -> Data?, cache: [String: PaintTileFile.Entry]) throws {
        var states: [String: PaintLayerState] = [:]
        for layer in document.allLayers {
            let place = "layer \(layer.name)"
            let channels = layer.written(available)
            if layer.kind == .fill, channels.isEmpty { throw ModelingError("\(place): the fill gives no channels") }
            let state = PaintLayerState(layer, channels: channels)
            let previous = old?.states[layer.name]
            switch layer.kind {
            case .paint:
                state.content = try plane(layer.strokes ?? [], pixels: layer.pixels, channels: channels, place: place, mask: false,
                                          previous: previous.flatMap { p in p.content.map { ($0, p.definition.pixels, p.definition.strokes ?? [], p.applied) } },
                                          files: files, cached: cache[layer.name], state: state)
            case .fill:
                let fill = layer.fill!
                if let previous, previous.definition.fill == fill, let sampler = previous.fill, sampler.channels == channels {
                    state.fill = sampler
                } else {
                    state.fill = try PaintFillSampler(fill, channels: channels, canvas: self, place: place)
                }
            case .group: break
            }
            if let mask = layer.mask {
                if !(mask.generators ?? []).isEmpty {
                    if let previous, let known = previous.generated, previous.definition.mask?.generators == mask.generators,
                       previous.definition.mask?.base == mask.base {
                        state.generated = known
                    } else {
                        state.generated = try generatedMask(mask, layer: layer.name)
                    }
                }
                if mask.painted {
                    state.maskPaint = try plane(mask.strokes ?? [], pixels: mask.pixels, channels: [], place: place + " mask", mask: true,
                                                previous: previous.flatMap { p in p.maskPaint.map { ($0, p.definition.mask?.pixels, p.definition.mask?.strokes ?? [], p.maskApplied) } },
                                                files: files, cached: cache[layer.name + "/mask"], state: state)
                }
            }
            states[layer.name] = state
        }
        self.states = states
        compile()
    }

    /// A paint layer's or mask's tiles: reused, read from a cache or from
    /// flattened pixels, then brought up to date by replaying the strokes they lack.
    private func plane(_ strokes: [PaintStroke], pixels: String?, channels: [PaintChannel], place: String, mask: Bool,
                       previous: (PaintPlane, String?, [PaintStroke], Int)?, files: (String) -> Data?,
                       cached: PaintTileFile.Entry?, state: PaintLayerState) throws -> PaintPlane {
        var result: PaintPlane?, done = 0
        if let (plane, oldPixels, oldStrokes, applied) = previous, oldPixels == pixels, applied <= strokes.count,
           Array(oldStrokes.prefix(applied)) == Array(strokes.prefix(applied)) {
            result = plane.channels == channels ? plane : plane.relaid(channels)
            done = applied
        }
        if result == nil, let cached, cached.key == planeKey(strokes.prefix(cached.strokes), pixels: pixels, channels: channels),
           cached.strokes <= strokes.count, let plane = try? cached.plane(channels: channels, tileCount: atlas.tileCount) {
            result = plane
            done = cached.strokes
        }
        if result == nil {
            if let pixels {
                guard let data = files(pixels) else { throw ModelingError("\(place): the flattened pixels \(pixels) are missing") }
                result = try PaintTileFile.read(data, channels: channels, tileCount: atlas.tileCount, place: place)
            } else {
                result = PaintPlane(channels: channels, tileCount: atlas.tileCount)
            }
        }
        let target = result!
        if mask { state.maskPaint = target } else { state.content = target }
        for stroke in strokes.dropFirst(done) {
            try lay(stroke, state: state, mask: mask, place: place)
        }
        if mask { state.maskApplied = strokes.count } else { state.applied = strokes.count }
        return target
    }

    /// The key under which a plane's replayed tiles may be cached.
    func planeKey(_ strokes: ArraySlice<PaintStroke>, pixels: String?, channels: [PaintChannel]) -> UInt64 {
        var hash = PaintHash()
        hash.add(Int(truncatingIfNeeded: fingerprint))
        hash.add(atlas.width)
        hash.add(atlas.height)
        for channel in channels { hash.add(Data(channel.rawValue.utf8)) }
        hash.add(Data((pixels ?? "").utf8))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for stroke in strokes { hash.add((try? encoder.encode(stroke)) ?? Data()) }
        return hash.value
    }

    /// Order the visible layers into steps: 0 lays a layer, 1 opens a group, 2 closes it.
    func compile() {
        var steps: [(Int, PaintLayerState)] = []
        func walk(_ layers: [PaintLayer]) {
            for layer in layers where layer.visible != false {
                let state = states[layer.name]!
                if layer.kind == .group {
                    steps.append((1, state))
                    walk(layer.layers ?? [])
                    steps.append((2, state))
                } else { steps.append((0, state)) }
            }
        }
        walk(document.layers)
        program = steps
        let base = document.base ?? Self.defaultBase, fallback = Self.defaultBase
        var lanes = PaintLanes.zero
        for channel in PaintChannel.allCases {
            let value = base[channel] ?? fallback[channel]!
            for (k, lane) in channel.lanes.enumerated() { lanes[lane] = value[k] }
        }
        baseLanes = lanes
        baseNormal = document.normalMap.flatMap { texture($0) }
    }

    /// Whether any visible layer or the base gives a channel.
    func uses(_ channel: PaintChannel) -> Bool {
        if channel == .height, (document.base?.height ?? 0) != 0 { return true }
        if channel == .emission, (document.base?.emission ?? .zero) != .zero { return true }
        return program.contains { $0.step == 0 && $0.state.channels.contains(channel) }
    }

    static let lower: PaintLanes = [0, 0, 0, 0, 0, -1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    static let upper: PaintLanes = [1, 1, 1, 1, 1, 1, 64, 64, 64, 1, 0, 0, 0, 0, 0, 0]

    @inline(__always) static func blend(_ mode: PaintBlend, _ base: PaintLanes, _ top: PaintLanes) -> PaintLanes {
        switch mode {
        case .normal: return top
        case .multiply: return base * top
        case .add: return base + top
        case .subtract: return base - top
        case .screen: return 1 - (1 - base) * (1 - top)
        case .overlay:
            let low = 2 * base * top, high = 1 - 2 * (1 - base) * (1 - top)
            return high.replacing(with: low, where: base .< 0.5)
        case .max: return pointwiseMax(base, top)
        case .min: return pointwiseMin(base, top)
        }
    }

    /// The layer stack as plain data for the per-texel loop: steps, the
    /// slots and blends they read, and the planes and fills they use.
    struct Stack: @unchecked Sendable {
        struct Step {
            /// 0 lays a layer, 1 opens a group, 2 closes it.
            var kind: UInt8
            var opacity: Float
            var lanes: PaintLanes
            var masked: Bool
            var maskBase: Float
            var generated: UnsafeMutableBufferPointer<Float>?
            /// Index into `planes`, or -1.
            var content: Int, mask: Int
            var stride: Int
            /// Index into `fills`, or -1.
            var fill: Int
            var slots: Range<Int>, blends: Range<Int>
        }
        var steps: [Step] = []
        /// Per slot: first lane, width and float offset in the texel.
        var slots: [SIMD3<Int32>] = []
        var blends: [(PaintBlend, PaintLanes)] = []
        var planes: [PaintPlane] = []
        var fills: [PaintFillSampler] = []

        /// Each plane's floats for one tile, nil where nothing is painted.
        func tiles(_ tile: Int) -> [UnsafeMutableBufferPointer<Float>?] { planes.map { $0.tiles[tile] } }
    }

    func stack() -> Stack {
        var stack = Stack()
        func plane(_ p: PaintPlane?) -> Int {
            guard let p else { return -1 }
            stack.planes.append(p)
            return stack.planes.count - 1
        }
        for (kind, state) in program {
            let slotStart = stack.slots.count, blendStart = stack.blends.count
            if let content = state.content {
                for (k, channel) in content.channels.enumerated() {
                    stack.slots.append(SIMD3(Int32(channel.lanes.lowerBound), Int32(channel.width), Int32(content.slots[k].offset)))
                }
            }
            stack.blends += state.blends
            var fill = -1
            if let sampler = state.fill {
                stack.fills.append(sampler)
                fill = stack.fills.count - 1
            }
            stack.steps.append(Stack.Step(kind: UInt8(kind), opacity: state.opacity, lanes: state.lanes, masked: state.masked,
                                          maskBase: state.definition.mask?.base ?? 1, generated: state.generated?.values,
                                          content: plane(state.content), mask: plane(state.maskPaint), stride: state.content?.stride ?? 0,
                                          fill: fill, slots: slotStart..<stack.slots.count, blends: blendStart..<stack.blends.count))
        }
        return stack
    }

    /// Every layer's result at one covered texel.
    func evaluate(_ i: Int) -> PaintLanes {
        let stack = self.stack(), tiles = stack.tiles(i >> 12)
        var saved: [PaintLanes] = []
        return stack.steps.withUnsafeBufferPointer { steps in
            stack.slots.withUnsafeBufferPointer { slots in
                evaluate(i, stack, steps, slots, tiles, &saved)
            }
        }
    }

    @inline(__always)
    private func evaluate(_ i: Int, _ stack: Stack, _ steps: UnsafeBufferPointer<Stack.Step>, _ slots: UnsafeBufferPointer<SIMD3<Int32>>,
                          _ tiles: [UnsafeMutableBufferPointer<Float>?], _ saved: inout [PaintLanes]) -> PaintLanes {
        let local = i & 4095
        var value = baseLanes
        saved.removeAll(keepingCapacity: true)
        var texel: (position: V3, normal: V3, uv: V2, triangle: Int)?
        @inline(__always) func mask(_ step: Stack.Step) -> Float {
            var m = step.generated?[i] ?? step.maskBase
            if step.mask >= 0, let t = tiles[step.mask] {
                let x = t[local * 2], w = t[local * 2 + 1]
                m += (x - m) * w
            }
            return m
        }
        for step in steps {
            switch step.kind {
            case 1:
                saved.append(value)
            case 2:
                let before = saved.removeLast(), alpha = step.opacity * mask(step)
                value = before + (value - before) * step.lanes * alpha
            default:
                var top = PaintLanes.zero, alpha = PaintLanes.zero
                if step.content >= 0 {
                    guard let tile = tiles[step.content] else { continue }
                    let base = local * step.stride
                    for s in step.slots {
                        let slot = slots[s], lane = Int(slot.x), o = base + Int(slot.z)
                        if slot.y == 3 {
                            let w = tile[o + 3]
                            top[lane] = tile[o]
                            top[lane + 1] = tile[o + 1]
                            top[lane + 2] = tile[o + 2]
                            alpha[lane] = w
                            alpha[lane + 1] = w
                            alpha[lane + 2] = w
                        } else {
                            top[lane] = tile[o]
                            alpha[lane] = tile[o + 1]
                        }
                    }
                } else if step.fill >= 0 {
                    if texel == nil { texel = atlas.texel(i) }
                    top = stack.fills[step.fill].sample(texel!, meters: atlas.texelMeters[texel!.triangle], docSize: Float(max(atlas.width, atlas.height)))
                    alpha = step.lanes
                } else { continue }
                let coverage = step.opacity * (step.masked ? mask(step) : 1)
                guard coverage > 0 else { continue }
                var blended = PaintLanes.zero
                for b in step.blends {
                    let (mode, lanes) = stack.blends[b]
                    blended += Self.blend(mode, value, top) * lanes
                }
                value = (value + (blended - value) * alpha * coverage).clamped(lowerBound: Self.lower, upperBound: Self.upper)
            }
        }
        return value
    }

    /// Composite the covered texels of `tiles`, spread them over the near
    /// uncovered texels that copy them, and redo the normals they reach;
    /// `heights` false skips the normals when no height can have changed.
    /// Far texels are filled by `fillFar`. Returns every tile whose maps
    /// changed, ascending.
    func refresh(_ tiles: Set<Int>, heights: Bool = true) -> [Int] {
        let atlas = self.atlas, composite = self.composite
        let changed = tiles.filter { !atlas.tileBoxes[$0].isEmpty }.sorted()
        let stack = self.stack()
        TextureWork.rows(changed.count, threads: threads) { k in
            let base = changed[k] << 12, planes = stack.tiles(changed[k])
            var saved: [PaintLanes] = []
            saved.reserveCapacity(8)
            stack.steps.withUnsafeBufferPointer { steps in
                stack.slots.withUnsafeBufferPointer { slots in
            for i in base..<(base + PaintAtlas.tileTexels) where atlas.triangle[i] >= 0 {
                let v = self.evaluate(i, stack, steps, slots, planes, &saved)
                composite.color[i] = SIMD4(PaintComposite.srgb(v[0]), PaintComposite.srgb(v[1]), PaintComposite.srgb(v[2]), 255)
                composite.orm[i] = SIMD4(PaintComposite.byte(v[9]), PaintComposite.byte(v[3]), PaintComposite.byte(v[4]), 255)
                composite.height[i] = UInt16(min(1, max(-1, v[5])) * 32767.5 + 32767.5 + 0.5)
                composite.emission[i] = SIMD4(PaintComposite.srgb(v[6]), PaintComposite.srgb(v[7]), PaintComposite.srgb(v[8]), 255)
            }
                }
            }
        }
        var spread = Set(changed)
        for t in changed { spread.formUnion(atlas.dependents[t].map { Int($0) }) }
        let copies = spread.sorted()
        TextureWork.rows(copies.count, threads: threads) { k in
            let base = copies[k] << 12
            for i in base..<(base + PaintAtlas.tileTexels) where atlas.triangle[i] < 0 && !atlas.isFar(i) {
                let s = Int(atlas.source[i])
                guard s >= 0 else { continue }
                composite.color[i] = composite.color[s]
                composite.orm[i] = composite.orm[s]
                composite.height[i] = composite.height[s]
                composite.emission[i] = composite.emission[s]
            }
        }
        // A normal reads its four neighbours' heights, and an uncovered
        // neighbour copies a covered texel next to it, so only tiles around
        // the changed ones can see a new height.
        var ring = Set<Int>()
        if heights { for t in changed { ring.formUnion(atlas.ring(t)) } }
        let normals = ring.filter { !atlas.tileBoxes[$0].isEmpty }.sorted()
        let scale = document.resolvedHeightScale, baseNormal = self.baseNormal
        let lod = baseNormal.map { max(0, log2f(Float(max($0.levels[0].width, $0.levels[0].height)) / Float(max(atlas.width, atlas.height)))) } ?? 0
        TextureWork.rows(normals.count, threads: threads) { k in
            let base = normals[k] << 12
            for i in base..<(base + PaintAtlas.tileTexels) where atlas.triangle[i] >= 0 {
                let (x, y) = atlas.coordinates(i), t = Int(atlas.triangle[i])
                func h(_ x: Int, _ y: Int) -> Float {
                    Float(composite.height[atlas.index(min(atlas.width - 1, max(0, x)), min(atlas.height - 1, max(0, y)))]) / 32767.5 - 1
                }
                let fallback = max(atlas.texelMeters[t], 1e-9)
                let mu = length(atlas.alongU[t]) / Float(atlas.width), mv = length(atlas.alongV[t]) / Float(atlas.height)
                let du = (h(x - 1, y) - h(x + 1, y)) * scale / (2 * (mu > 0 ? mu : fallback))
                let dv = (h(x, y - 1) - h(x, y + 1)) * scale / (2 * (mv > 0 ? mv : fallback))
                var n = normalized(V3(du, dv, 1))
                if let baseNormal {
                    let b = baseNormal.sample(atlas.texel(i).uv, lod: lod)
                    n = Self.reoriented(normalized(V3(b.x, b.y, b.z) * 2 - 1), n)
                }
                composite.normal[i] = SIMD4(PaintComposite.byte(n.x * 0.5 + 0.5), PaintComposite.byte(n.y * 0.5 + 0.5),
                                            PaintComposite.byte(n.z * 0.5 + 0.5), 255)
            }
        }
        var after = Set(normals)
        for t in normals { after.formUnion(atlas.dependents[t].map { Int($0) }) }
        let normalCopies = after.sorted()
        TextureWork.rows(normalCopies.count, threads: threads) { k in
            let base = normalCopies[k] << 12
            for i in base..<(base + PaintAtlas.tileTexels) where atlas.triangle[i] < 0 && !atlas.isFar(i) {
                let s = Int(atlas.source[i])
                if s >= 0 { composite.normal[i] = composite.normal[s] }
            }
        }
        let result = after.union(spread)
        pending.formUnion(result)
        return result.sorted()
    }

    /// Fill the texels far from every chart from their nearest chart texel.
    /// Run after a full refresh and before the maps are written, so the maps
    /// do not depend on which edits happened live.
    func fillFar() {
        let atlas = self.atlas, composite = self.composite, tiles = atlas.farTiles
        TextureWork.rows(tiles.count, threads: threads) { k in
            let base = Int(tiles[k]) << 12
            for i in base..<(base + PaintAtlas.tileTexels) where atlas.isFar(i) {
                let s = Int(atlas.source[i])
                guard s >= 0 else { continue }
                composite.color[i] = composite.color[s]
                composite.orm[i] = composite.orm[s]
                composite.height[i] = composite.height[s]
                composite.emission[i] = composite.emission[s]
                composite.normal[i] = composite.normal[s]
            }
        }
    }

    /// Detail laid over a base normal so that it follows the base's tilt
    /// (reoriented normal mapping).
    static func reoriented(_ base: V3, _ detail: V3) -> V3 {
        let t = base + V3(0, 0, 1), u = detail * V3(-1, -1, 1)
        return normalized(t * dot(t, u) / t.z - u)
    }

    /// The finished maps as PNG files: color, normal and orm always, height
    /// and emission when a layer or the base gives them. Uncovered texels
    /// carry their nearest chart's values, so filtering never reads past a chart.
    public func maps() -> [String: Data] {
        fillFar()
        let w = atlas.width, h = atlas.height, compress = w * h > Texture2D.Level.packingThreshold
        var result: [String: Data] = [:]
        func write(_ name: String, format: PNGScanlines.Format, _ pixel: (Int, inout [UInt8], Int) -> Void) {
            let png = PNGScanlines(width: w, height: h, format: format, compress: compress)
            var row = [UInt8](repeating: 0, count: w * format.rawValue)
            for y in 0..<h {
                for x in 0..<w { pixel(atlas.index(x, y), &row, x * format.rawValue) }
                png.append(row)
            }
            result[name] = png.finish()
        }
        func rgb(_ buffer: UnsafeMutableBufferPointer<SIMD4<UInt8>>) -> (Int, inout [UInt8], Int) -> Void {
            { i, row, o in
                let p = buffer[i]
                row[o] = p.x
                row[o + 1] = p.y
                row[o + 2] = p.z
            }
        }
        write("color", format: .rgb, rgb(composite.color))
        write("normal", format: .rgb, rgb(composite.normal))
        write("orm", format: .rgb, rgb(composite.orm))
        if uses(.height) {
            let height = composite.height
            write("height", format: .gray16) { i, row, o in
                row[o] = UInt8(height[i] >> 8)
                row[o + 1] = UInt8(height[i] & 255)
            }
        }
        if uses(.emission) { write("emission", format: .rgb, rgb(composite.emission)) }
        return result
    }

    /// One map's pixels of one tile, row by row, four bytes each (height: two, big-endian).
    public func pixels(of map: String, tile: Int) -> [UInt8] {
        let r = atlas.rectangle(tile)
        var out: [UInt8] = []
        out.reserveCapacity(r.width * r.height * 4)
        for y in r.y..<(r.y + r.height) {
            for x in r.x..<(r.x + r.width) {
                let i = atlas.index(x, y)
                switch map {
                case "height":
                    out.append(UInt8(composite.height[i] >> 8))
                    out.append(UInt8(composite.height[i] & 255))
                default:
                    let buffer = map == "normal" ? composite.normal : map == "orm" ? composite.orm : map == "emission" ? composite.emission : composite.color
                    let p = buffer[i]
                    out += [p.x, p.y, p.z, p.w]
                }
            }
        }
        return out
    }

    /// The composited linear values a covered texel shows, decoded from the maps.
    func shown(_ i: Int) -> PaintLanes {
        let c = composite.color[i], o = composite.orm[i], e = composite.emission[i], table = TextureTransfer.byte
        var v = PaintLanes.zero
        v[0] = table[Int(c.x)]; v[1] = table[Int(c.y)]; v[2] = table[Int(c.z)]
        v[3] = Float(o.y) / 255; v[4] = Float(o.z) / 255; v[9] = Float(o.x) / 255
        v[5] = Float(composite.height[i]) / 32767.5 - 1
        v[6] = table[Int(e.x)]; v[7] = table[Int(e.y)]; v[8] = table[Int(e.z)]
        return v
    }

    /// Replace the document's layer stack, keeping the painted tiles and
    /// masks of every layer whose source did not change, and recomposite.
    /// A failed update can leave layers half replayed: build a new canvas then.
    public func update(_ changed: SurfacePaint, files: (String) -> Data? = { _ in nil }) throws -> [Int] {
        try changed.validate()
        guard changed.width == document.width, changed.height == document.height, changed.source == document.source,
              changed.part == document.part else {
            throw ModelingError("Size, source and part of a paint document are fixed; make a new document to change them")
        }
        let saved = document
        document = changed
        do {
            try rebuild(old: self, files: files, cache: [:])
        } catch {
            document = saved
            throw error
        }
        let changed = refresh(Set(atlas.coveredTiles.map { Int($0) }))
        fillFar()
        return changed
    }

    /// Record finished strokes in the document without laying them again.
    func record(_ stroke: PaintStroke, layer: String, mask: Bool) {
        try? document.update(layer) { l in
            if mask {
                var m = l.mask ?? PaintMask()
                m.strokes = (m.strokes ?? []) + [stroke]
                l.mask = m
            } else { l.strokes = (l.strokes ?? []) + [stroke] }
        }
        guard let state = states[layer] else { return }
        if let updated = document.layer(layer) { state.definition = updated }
        if mask { state.maskApplied += 1 } else { state.applied += 1 }
    }
}
