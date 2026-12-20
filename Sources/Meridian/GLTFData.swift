import Foundation

struct GLTFError: LocalizedError, Sendable {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { "glTF: \(reason)" }
}

extension Array {
    func gltf(_ index: Int, _ kind: String) throws -> Element {
        guard indices.contains(index) else { throw GLTFError("Invalid \(kind) index \(index)") }
        return self[index]
    }
}

struct GLTFDocument: Decodable {
    struct Asset: Decodable { let version, minVersion: String? }
    struct Buffer: Decodable { let byteLength: Int; let uri: String? }
    struct View: Decodable {
        let buffer, byteLength: Int
        let byteOffset, byteStride: Int?
    }
    struct Accessor: Decodable {
        struct Sparse: Decodable {
            struct Block: Decodable { let bufferView: Int; let byteOffset, componentType: Int? }
            let count: Int
            let indices, values: Block
        }
        let type: String
        let componentType, count: Int
        let byteOffset, bufferView: Int?
        let normalized: Bool?
        let sparse: Sparse?
    }
    struct Image: Decodable { let uri, mimeType: String?; let bufferView: Int? }
    struct Texture: Decodable { let source: Int }
    struct TextureInfo: Decodable {
        struct Transform: Decodable {
            let offset, scale: V2?
            let rotation: Float?
            let texCoord: Int?
        }
        struct Extensions: Decodable { let KHR_texture_transform: Transform? }
        let index: Int
        let texCoord: Int?
        let scale, strength: Float?
        let extensions: Extensions?
    }
    struct Surface: Decodable {
        // Read only Meridian hints. Other exporters can store arbitrary extras.
        struct Extras: Decodable {
            let shading: ShadingModel?
            let irisRadius: Float?
            enum Key: CodingKey { case meridianShading, meridianIrisRadius }
            init(from decoder: Decoder) {
                let fields = try? decoder.container(keyedBy: Key.self)
                let name = try? fields?.decode(String.self, forKey: .meridianShading)
                shading = name.flatMap(ShadingModel.init(rawValue:))
                irisRadius = try? fields?.decode(Float.self, forKey: .meridianIrisRadius)
            }
        }
        struct PBR: Decodable {
            let baseColorFactor: V4?
            let metallicFactor, roughnessFactor: Float?
            let baseColorTexture, metallicRoughnessTexture: TextureInfo?
        }
        struct Strength: Decodable { let emissiveStrength: Float? }
        struct IOR: Decodable { let ior: Float? }
        struct Specular: Decodable { let specularFactor: Float?; let specularColorFactor: V3? }
        struct Clearcoat: Decodable {
            let clearcoatFactor: Float?
            let clearcoatTexture: TextureInfo?
            let clearcoatRoughnessFactor: Float?
        }
        struct Sheen: Decodable {
            let sheenColorFactor: V3?
            let sheenColorTexture: TextureInfo?
            let sheenRoughnessFactor: Float?
        }
        struct Transmission: Decodable {
            let transmissionFactor: Float?
            let transmissionTexture: TextureInfo?
        }
        struct Anisotropy: Decodable {
            let anisotropyStrength: Float?
            let anisotropyRotation: Float?
        }
        struct Volume: Decodable { let thicknessFactor: Float?; let attenuationColor: V3?; let attenuationDistance: Float? }
        struct Extensions: Decodable {
            let KHR_materials_emissive_strength: Strength?
            let KHR_materials_ior: IOR?
            let KHR_materials_specular: Specular?
            let KHR_materials_clearcoat: Clearcoat?
            let KHR_materials_sheen: Sheen?
            let KHR_materials_transmission: Transmission?
            let KHR_materials_anisotropy: Anisotropy?
            let KHR_materials_volume: Volume?
        }
        let name: String?
        let pbrMetallicRoughness: PBR?
        let normalTexture, occlusionTexture, emissiveTexture: TextureInfo?
        let emissiveFactor: V3?
        let alphaMode: String?
        let alphaCutoff: Float?
        let extras: Extras?
        let extensions: Extensions?
    }
    struct Primitive: Decodable {
        struct Extras: Decodable {
            let controlVertices: Int?
            /// Which sides of each triangle are sides of the polygon it came from, a byte a triangle in base64.
            let polygonEdges: [UInt8]?
            enum Key: CodingKey { case meridianControlVertices, meridianPolygonEdges }
            init(from decoder: Decoder) {
                let fields = try? decoder.container(keyedBy: Key.self)
                controlVertices = try? fields?.decode(Int.self, forKey: .meridianControlVertices)
                let text = try? fields?.decode(String.self, forKey: .meridianPolygonEdges)
                polygonEdges = text.flatMap { Data(base64Encoded: $0) }.map { [UInt8]($0) }
            }
        }
        let attributes: [String: Int]
        let material, indices, mode: Int?
        let targets: [[String: Int]]?
        let extras: Extras?
    }
    struct Geometry: Decodable {
        /// `extras.targetNames`, the convention exporters use to name morph targets.
        struct Extras: Decodable {
            let targetNames: [String]?
            enum Key: CodingKey { case targetNames }
            init(from decoder: Decoder) {
                let fields = try? decoder.container(keyedBy: Key.self)
                targetNames = try? fields?.decode([String].self, forKey: .targetNames)
            }
        }
        let primitives: [Primitive]
        let weights: [Float]?
        let extras: Extras?
    }
    struct Node: Decodable {
        /// A joint's own rotation limits, written for authored skeletons.
        struct Extras: Decodable {
            struct Limit: Decodable { let min, max: [Double] }
            let limit: Limit?
            enum Key: CodingKey { case meridianLimit }
            init(from decoder: Decoder) {
                let fields = try? decoder.container(keyedBy: Key.self)
                limit = try? fields?.decode(Limit.self, forKey: .meridianLimit)
            }
        }
        let name: String?
        let mesh, skin: Int?
        let children: [Int]?
        let translation, scale: V3?
        let rotation: V4?
        let matrix, weights: [Float]?
        let extras: Extras?
    }
    struct Scene: Decodable { let nodes: [Int]? }
    struct Skin: Decodable {
        struct Extras: Decodable {
            let dualQuaternion: Bool
            enum Key: CodingKey { case meridianSkinning }
            init(from decoder: Decoder) {
                let fields = try? decoder.container(keyedBy: Key.self)
                let mode = try? fields?.decode(String.self, forKey: .meridianSkinning)
                dualQuaternion = mode == "dualQuaternion"
            }
        }
        let joints: [Int]
        let inverseBindMatrices: Int?
        let extras: Extras?
    }
    struct Animation: Decodable {
        struct Sampler: Decodable { let input, output: Int; let interpolation: String? }
        struct Channel: Decodable {
            struct Target: Decodable { let node: Int?; let path: String }
            let sampler: Int
            let target: Target
        }
        let name: String?
        let samplers: [Sampler]
        let channels: [Channel]
    }
    let asset: Asset
    let extensionsRequired: [String]?
    let scene: Int?
    let scenes: [Scene]?
    let nodes: [Node]?
    let meshes: [Geometry]?
    let materials: [Surface]?
    let textures: [Texture]?
    let images: [Image]?
    let buffers: [Buffer]?
    let bufferViews: [View]?
    let accessors: [Accessor]?
    let skins: [Skin]?
    let animations: [Animation]?
}

/// The backing data is only retained during import. Slicing a GLB or bufferView
/// keeps the original bytes; all accessor offsets are relative to the slice.
final class GLTFSource {
    let document: GLTFDocument
    let root: URL
    private let buffers: [Data]
    // Also bound expansion of sparse, zero-initialized or repeatedly referenced data.
    private var remainingBytes = 512 * 1024 * 1024

    init(_ data: Data, root: URL) throws {
        self.root = root
        let (json, binary) = try Self.chunks(data)
        document = try JSONDecoder().decode(GLTFDocument.self, from: json)
        guard document.asset.version == "2.0", document.asset.minVersion ?? "2.0" == "2.0"
        else { throw GLTFError("Expected glTF 2.0") }
        for name in document.extensionsRequired ?? [] {
            switch name {
            case "KHR_mesh_quantization", "KHR_texture_transform", "KHR_materials_emissive_strength",
                 "KHR_materials_ior", "KHR_materials_specular", "KHR_materials_clearcoat",
                 "KHR_materials_sheen", "KHR_materials_transmission", "KHR_materials_volume",
                 "KHR_materials_anisotropy": break
            default: throw GLTFError("Unsupported required extension \(name)")
            }
        }
        buffers = try (document.buffers ?? []).enumerated().map { index, buffer in
            let bytes: Data
            if let uri = buffer.uri {
                bytes = try Self.resolve(uri, root: root)
            } else {
                guard index == 0, let binary, buffer.byteLength >= binary.count - 3
                else { throw GLTFError("Missing or mismatched BIN chunk") }
                bytes = binary
            }
            guard buffer.byteLength > 0, buffer.byteLength <= bytes.count
            else { throw GLTFError("Invalid buffer length") }
            return bytes.prefix(buffer.byteLength)
        }
    }

    static func chunks(_ data: Data) throws -> (Data, Data?) {
        guard data.starts(with: [0x67, 0x6c, 0x54, 0x46]) else { return (data, nil) }
        return try data.withUnsafeBytes { raw in
            func word(_ at: Int) -> Int {
                Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
            }
            guard data.count >= 20, word(4) == 2, word(8) == data.count
            else { throw GLTFError("Invalid GLB header") }
            var json: Data?, binary: Data?
            var offset = 12, index = 0
            while offset < data.count {
                guard data.count - offset >= 8 else { throw GLTFError("Truncated GLB chunk") }
                let length = word(offset), kind = word(offset + 4)
                offset += 8
                guard length.isMultiple(of: 4), length <= data.count - offset,
                      index != 0 || kind == 0x4e4f534a else { throw GLTFError("Invalid GLB chunk") }
                let start = data.startIndex + offset
                switch kind {
                case 0x4e4f534a:
                    guard index == 0 else { throw GLTFError("Duplicate JSON chunk") }
                    json = data[start..<(start + length)]
                case 0x004e4942:
                    guard index == 1 else { throw GLTFError("Unexpected BIN chunk") }
                    binary = data[start..<(start + length)]
                default: break // Additional, unknown GLB chunks are explicitly allowed.
                }
                index += 1
                offset += length
            }
            guard let json else { throw GLTFError("Missing JSON chunk") }
            return (json, binary)
        }
    }

    static func resolve(_ uri: String, root: URL) throws -> Data {
        if uri.hasPrefix("data:") {
            guard let comma = uri.firstIndex(of: ","), uri[..<comma].hasSuffix(";base64"),
                  let bytes = Data(base64Encoded: String(uri[uri.index(after: comma)...]))
            else { throw GLTFError("Invalid base64 data URI") }
            return bytes
        }
        guard let path = uri.removingPercentEncoding else { throw GLTFError("Invalid URI encoding") }
        let url = try SceneAsset.resolve(path, root: root)
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    func view(_ index: Int) throws -> Data {
        let view = try (document.bufferViews ?? []).gltf(index, "bufferView")
        let bytes = try buffers.gltf(view.buffer, "buffer")
        let offset = view.byteOffset ?? 0
        guard offset >= 0, view.byteLength > 0, offset <= bytes.count - view.byteLength
        else { throw GLTFError("bufferView outside its buffer") }
        let start = bytes.startIndex + offset
        return bytes[start..<(start + view.byteLength)]
    }

    func accessor(_ index: Int) throws -> GLTFDocument.Accessor {
        try (document.accessors ?? []).gltf(index, "accessor")
    }

    private func block(_ view: Int, offset: Int, count: Int, format: Format, interleaved: Bool,
                       read: (Int, Element) throws -> Void) throws {
        let bytes = try self.view(view)
        let info = try (document.bufferViews ?? []).gltf(view, "bufferView")
        let stride = info.byteStride ?? format.size
        guard offset >= 0, offset.isMultiple(of: format.width),
              (info.byteOffset ?? 0).isMultiple(of: format.width),
              info.byteStride == nil || (interleaved && stride.isMultiple(of: 4) && stride <= 252),
              stride >= format.size, offset <= bytes.count - format.size,
              count - 1 <= (bytes.count - offset - format.size) / stride
        else { throw GLTFError("Accessor exceeds its bufferView or uses an invalid stride") }
        try bytes.withUnsafeBytes { raw in
            for i in 0..<count {
                try read(i, Element(bytes: raw, offset: offset + i * stride, format: format))
            }
        }
    }

    /// Decode exactly once to the caller's final type. Sparse entries replace
    /// complete elements, with strictly increasing unsigned indices.
    func values<T>(_ index: Int, _ type: String, count: Int? = nil, zero: T,
                   decode: (Element) throws -> T) throws -> [T] {
        var result = [T]()
        try readValues(index, type, count: count, as: T.self) { size, dense in
            if dense { result.reserveCapacity(size) }
            else { result = Array(repeating: zero, count: size) }
        } write: { i, e in
            let value = try decode(e)
            if i == result.count { result.append(value) }
            else { result[i] = value }
        }
        return result
    }

    /// Allow several accessors to populate a single packed vertex array.
    /// Charge each decoded attribute once, including sparse or empty bases.
    func readValues<T>(_ index: Int, _ type: String, count: Int? = nil, as: T.Type,
                       prepare: (Int, Bool) -> Void = { _, _ in },
                       write: (Int, Element) throws -> Void) throws {
        let a = try accessor(index)
        guard a.type == type, a.count > 0, count == nil || count == a.count,
              a.count <= remainingBytes / MemoryLayout<T>.stride
        else { throw GLTFError("Invalid \(type) accessor \(index) or excessive decoded size") }
        remainingBytes -= a.count * MemoryLayout<T>.stride
        let format = try Format(a.componentType, type, a.normalized ?? false)
        guard a.bufferView != nil || a.byteOffset == nil else { throw GLTFError("Accessor offset without a bufferView") }
        prepare(a.count, a.bufferView != nil)
        if let view = a.bufferView {
            try block(view, offset: a.byteOffset ?? 0, count: a.count, format: format, interleaved: true, read: write)
        }
        if let sparse = a.sparse {
            let indices = sparse.indices, values = sparse.values
            guard (1...a.count).contains(sparse.count), let component = indices.componentType,
                  [5121, 5123, 5125].contains(component)
            else { throw GLTFError("Invalid sparse accessor") }
            var destinations: [Int] = []
            let scalar = try Format(component, "SCALAR", false)
            try block(indices.bufferView, offset: indices.byteOffset ?? 0, count: sparse.count,
                      format: scalar, interleaved: false) { _, e in
                let i = Int(e.unsigned())
                guard i > (destinations.last ?? -1), i < a.count else { throw GLTFError("Invalid sparse index") }
                destinations.append(i)
            }
            try block(values.bufferView, offset: values.byteOffset ?? 0, count: sparse.count,
                      format: format, interleaved: false) { i, e in
                try write(destinations[i], e)
            }
        }
    }

    struct Format {
        let component, width, size: Int
        let normalized: Bool
        init(_ component: Int, _ type: String, _ normalized: Bool) throws {
            self.component = component
            self.normalized = normalized
            switch component {
            case 5120, 5121: width = 1
            case 5122, 5123: width = 2
            case 5125, 5126:
                guard !normalized else { throw GLTFError("Invalid normalized accessor") }
                width = 4
            default: throw GLTFError("Unsupported accessor component type")
            }
            switch type {
            case "SCALAR": size = width
            case "VEC2": size = width * 2
            case "VEC3": size = width * 3
            case "VEC4": size = width * 4
            case "MAT4": size = width * 16
            default: throw GLTFError("Unsupported accessor shape")
            }
        }
    }

    struct Element {
        let bytes: UnsafeRawBufferPointer
        let offset: Int
        let format: Format

        func unsigned(_ n: Int = 0) -> UInt32 {
            let i = offset + n * format.width
            switch format.width {
            case 1: return UInt32(bytes[i])
            case 2: return UInt32(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt16.self)))
            default: return UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self))
            }
        }

        func scalar(_ n: Int = 0) throws -> Float {
            let value = unsigned(n)
            switch format.component {
            case 5120:
                let x = Float(Int8(truncatingIfNeeded: value))
                return format.normalized ? max(-1, x / 127) : x
            case 5121: return format.normalized ? Float(value) / 255 : Float(value)
            case 5122:
                let x = Float(Int16(truncatingIfNeeded: value))
                return format.normalized ? max(-1, x / 32767) : x
            case 5123: return format.normalized ? Float(value) / 65535 : Float(value)
            case 5126:
                let x = Float(bitPattern: value)
                guard x.isFinite else { throw GLTFError("Non-finite floating point component") }
                return x
            default: throw GLTFError("Unsigned 32-bit component outside index accessor")
            }
        }

        func vector(_ n: Int = 0) throws -> V3 { try V3(scalar(n), scalar(n + 1), scalar(n + 2)) }
        func vector4() throws -> V4 { try V4(vector(), scalar(3)) }
    }
}
