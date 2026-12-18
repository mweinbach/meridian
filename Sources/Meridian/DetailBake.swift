import Foundation

/// A map that a detail bake can write. Each is read from the dense (high)
/// model where a ray from the light (low) model's cage meets it, and stored
/// in the low model's own texture layout.
public enum DetailBakeMap: String, Codable, Sendable, CaseIterable {
    /// Tangent-space normal in the basis every Meridian renderer rebuilds from the UVs.
    case normal
    /// The high normal in object space, as `0.5 + 0.5 n`.
    case objectNormal
    /// Signed distance from the low surface to the high one along the low normal.
    case height
    /// Share of a cosine-weighted hemisphere that reaches `occlusionDistance` unblocked.
    case occlusion
    /// Mean curvature of the high surface about mid grey: convex lighter, concave darker.
    case curvature
    /// Occlusion over the short `cavityDistance`: dark only in creases and pits.
    case cavity
    /// Mean distance through the solid behind the surface, over `thicknessDistance`. Thick is white.
    case thickness
    /// The mean unblocked direction, in the same tangent basis as `normal`.
    case bentNormal
    /// Object-space position scaled into the high model's bounds.
    case position
    /// One flat colour per high part or material.
    case id
    /// Transfers from the high model's own material.
    case color, roughness, metallic, emission
    /// Occlusion, roughness and metallic packed in red, green and blue, as the renderers read them.
    case orm

    public var channels: Int {
        switch self {
        case .height, .occlusion, .curvature, .cavity, .thickness, .roughness, .metallic: 1
        default: 3
        }
    }

    /// Colour maps are stored with the sRGB curve; every other map is linear data.
    public var isColor: Bool { self == .color || self == .emission || self == .id }

    /// Maps that trace a hemisphere of rays per texel.
    var tracesHemisphere: Bool { self == .occlusion || self == .bentNormal || self == .cavity || self == .thickness }
}

/// One part of a model taking part in a bake: its mesh, its material for
/// transfers and its name, which is the material name for model parts.
public struct DetailBakePart: Sendable {
    public var mesh: Mesh
    public var material: Material
    public var name: String?

    public init(mesh: Mesh, material: Material = Material(), name: String? = nil) {
        self.mesh = mesh
        self.material = material
        self.name = name
    }
}

/// What to bake and how. Distances are metres in the models' own space.
public struct DetailBakeOptions: Encodable, Sendable, Equatable {
    /// Which high parts a low part reads. `all`: every part. `name`: parts of
    /// the same name. `number`: the high part with the same index.
    public enum Match: String, Codable, Sendable, CaseIterable { case all, name, number }
    /// What one colour of the `id` map stands for.
    public enum Identity: String, Codable, Sendable, CaseIterable { case part, material }

    public var maps: [DetailBakeMap]
    /// Output pixels, 64...8192 each.
    public var width, height: Int
    /// Rays per texel for antialiasing: 1, 4 or 16.
    public var samples: Int
    /// Texels filled beyond chart edges, 0...256.
    public var margin: Int
    /// A fixed cage offset. Nil finds an offset per vertex from the distance between the surfaces.
    public var cageDistance: Float?
    /// For the automatic cage: high detail farther than this from the low surface is not reached.
    /// Default a tenth of the low model's diagonal.
    public var cageLimit: Float?
    /// Rays follow each vertex's own normal, so they part at hard edges. Off, the cage
    /// directions are smoothed across them and leave no gaps.
    public var hardEdges: Bool
    public var match: Match
    /// Only the matched high parts block occlusion, cavity and thickness rays.
    public var matchedOcclusion: Bool
    /// Hemisphere rays per texel for occlusion, cavity, thickness and bent normals, 1...1024.
    public var rays: Int
    /// Ray lengths. Defaults: a quarter, a fiftieth and a quarter of the high model's diagonal.
    public var occlusionDistance, cavityDistance, thicknessDistance: Float?
    /// The radius of curvature that reads as white (convex) or black (concave). Default 1% of the diagonal.
    public var curvatureRadius: Float?
    /// Store green toward -v (the top of the image) instead of +v, for tools that expect that convention.
    public var flipGreen: Bool
    public var identity: Identity

    public init(maps: [DetailBakeMap] = [.normal], width: Int = 1024, height: Int = 1024, samples: Int = 4, margin: Int = 8,
                cageDistance: Float? = nil, cageLimit: Float? = nil, hardEdges: Bool = false, match: Match = .all,
                matchedOcclusion: Bool = false, rays: Int = 64, occlusionDistance: Float? = nil, cavityDistance: Float? = nil,
                thicknessDistance: Float? = nil, curvatureRadius: Float? = nil, flipGreen: Bool = false, identity: Identity = .part) {
        self.maps = maps
        self.width = width
        self.height = height
        self.samples = samples
        self.margin = margin
        self.cageDistance = cageDistance
        self.cageLimit = cageLimit
        self.hardEdges = hardEdges
        self.match = match
        self.matchedOcclusion = matchedOcclusion
        self.rays = rays
        self.occlusionDistance = occlusionDistance
        self.cavityDistance = cavityDistance
        self.thicknessDistance = thicknessDistance
        self.curvatureRadius = curvatureRadius
        self.flipGreen = flipGreen
        self.identity = identity
    }

    public func validate() throws {
        guard !maps.isEmpty else { throw ModelingError("Choose at least one map to bake") }
        guard Set(maps).count == maps.count else { throw ModelingError("Name each map once") }
        guard (64...8192).contains(width), (64...8192).contains(height) else {
            throw ModelingError("Bake width and height must each be 64...8192 pixels, not \(width) × \(height)")
        }
        guard [1, 4, 16].contains(samples) else { throw ModelingError("samples must be 1, 4 or 16, not \(samples)") }
        guard (0...256).contains(margin) else { throw ModelingError("margin must be 0...256 texels, not \(margin)") }
        guard (1...1024).contains(rays) else { throw ModelingError("rays must be 1...1024, not \(rays)") }
        for (name, value) in [("cageDistance", cageDistance), ("cageLimit", cageLimit), ("occlusionDistance", occlusionDistance),
                              ("cavityDistance", cavityDistance), ("thicknessDistance", thicknessDistance),
                              ("curvatureRadius", curvatureRadius)] {
            if let value, !(value.isFinite && value > 0 && value <= 1e6) {
                throw ModelingError("\(name) must be above 0 and at most 1000000 metres, not \(value)")
            }
        }
    }

    /// Every map the bake computes: the requested ones and what they are packed from.
    var computed: Set<DetailBakeMap> {
        var set = Set(maps)
        if set.contains(.orm) { set.formUnion([.roughness, .metallic]) }
        return set
    }
}

/// What a bake did and found. Regions are UV boxes, largest count first.
public struct DetailBakeReport: Codable, Sendable, Equatable {
    public struct Region: Codable, Sendable, Equatable {
        public var low, high: V2
        public var texels: Int
    }

    public struct Identity: Codable, Sendable, Equatable {
        public var name: String
        /// The colour as 8-bit sRGB values, as it appears in the file.
        public var color: SIMD3<Int>
    }

    public struct Seconds: Codable, Sendable, Equatable {
        public var prepare = 0.0, cage = 0.0, trace = 0.0, fill = 0.0, total = 0.0

        public init() {}
    }

    public var width, height, samples: Int
    public var highTriangles = 0, lowTriangles = 0
    /// Texels that some low triangle covers, and their share of the image.
    public var coveredTexels = 0
    public var coverage: Float = 0
    /// Covered texels where no ray met the high model, and their share of the covered ones.
    /// They are filled from the nearest texel that was met.
    public var missedTexels = 0
    public var missed: Float = 0
    public var missedRegions: [Region] = []
    /// Covered texels that more than one low triangle covers, and their share of the covered ones.
    /// The lowest-numbered triangle is baked there.
    public var overlapTexels = 0
    public var overlap: Float = 0
    public var overlapRegions: [Region] = []
    /// Lowest and highest height in metres, and the `displace` amount (midlevel 0.5) that
    /// turns the stored values back into metres.
    public var heightRange: [Float]?
    public var heightAmount: Float?
    /// The box the `position` map spans, low corner then high.
    public var positionBounds: [V3]?
    /// Smallest and largest cage offset in metres.
    public var cageOffsets: [Float] = []
    public var identities: [Identity]?
    /// Rays traced, primary and hemisphere.
    public var rays = 0
    public var seconds = Seconds()
}

/// The maps of one bake, as encoded values in 0...1 (colour maps linear),
/// rows top to bottom.
public final class DetailBakeResult: @unchecked Sendable {
    public let width, height: Int
    public let report: DetailBakeReport
    let planes: [DetailBakeMap: TexturePlane]

    init(width: Int, height: Int, report: DetailBakeReport, planes: [DetailBakeMap: TexturePlane]) {
        self.width = width
        self.height = height
        self.report = report
        self.planes = planes
    }

    public var maps: [DetailBakeMap] { DetailBakeMap.allCases.filter { planes[$0] != nil } }

    /// One texel; scalar maps repeat their value in every channel.
    public func texel(_ map: DetailBakeMap, x: Int, y: Int) -> V3 {
        guard let plane = planes[map] else { return .zero }
        let i = y * width + x
        return plane.colour ? V3(plane.channels[0][i], plane.channels[1][i], plane.channels[2][i]) : V3(repeating: plane.channels[0][i])
    }

    /// A map as a texture, for showing it without writing a file.
    public func texture(_ map: DetailBakeMap) throws -> Texture2D {
        guard planes[map] != nil else { throw ModelingError("The bake has no \(map.rawValue) map") }
        return try Texture2D(width: width, height: height, pixels: (0..<width * height).map {
            let v = texel(map, x: $0 % width, y: $0 / width)
            return V4(v.x, v.y, v.z, 1)
        })
    }

    /// A PNG of 8 or 16 bits per channel. Colour maps use the sRGB curve.
    public func png(_ map: DetailBakeMap, bits: Int = 8) throws -> Data {
        guard let plane = planes[map] else { throw ModelingError("The bake has no \(map.rawValue) map") }
        guard bits == 8 || bits == 16 else { throw ModelingError("PNG maps take 8 or 16 bits, not \(bits)") }
        let colour = plane.colour, deep = bits == 16
        let format: PNGScanlines.Format = colour ? (deep ? .rgb16 : .rgb) : (deep ? .gray16 : .gray8)
        let output = PNGScanlines(width: width, height: height, format: format, compress: width * height > Texture2D.Level.packingThreshold)
        let channels = colour ? 3 : 1, sRGB = map.isColor
        var row = [UInt8](repeating: 0, count: width * format.rawValue)
        for y in 0..<height {
            var k = 0
            for x in 0..<width {
                for c in 0..<channels {
                    var value = saturate(plane.channels[c][y * width + x])
                    if sRGB { value = value <= 0.0031308 ? 12.92 * value : 1.055 * powf(value, 1 / 2.4) - 0.055 }
                    if deep {
                        let code = UInt16((value * 65535).rounded())
                        row[k] = UInt8(code >> 8)
                        row[k + 1] = UInt8(truncatingIfNeeded: code)
                        k += 2
                    } else {
                        row[k] = UInt8((value * 255).rounded())
                        k += 1
                    }
                }
            }
            output.append(row)
        }
        return output.finish()
    }

    /// A 32-bit float OpenEXR file: R, G and B, or Y for a scalar map. Colour maps stay linear.
    public func exr(_ map: DetailBakeMap) throws -> Data {
        guard let plane = planes[map] else { throw ModelingError("The bake has no \(map.rawValue) map") }
        var layers = ImageLayers(width: width, height: height)
        if plane.colour {
            for (c, name) in ["R", "G", "B"].enumerated() { layers.set(name, Array(plane.channels[c])) }
        } else {
            layers.set("Y", Array(plane.channels[0]))
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("meridian-bake-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(map.rawValue + ".exr")
        try layers.writeEXR(to: url)
        return try Data(contentsOf: url)
    }
}
