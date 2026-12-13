import Foundation

/// What a property track drives, written as `entity:<id>`, `light:<index>`
/// for a scene light, `environment`, `camera` or `material:<name>` for a
/// shared library material.
public enum AnimationTarget: Hashable, Sendable, Codable, CustomStringConvertible {
    case entity(String), light(Int), environment, camera, material(String)

    public init?(_ text: String) {
        if text == "environment" { self = .environment }
        else if text == "camera" { self = .camera }
        else if text.hasPrefix("entity:"), text.count > 7 { self = .entity(String(text.dropFirst(7))) }
        else if text.hasPrefix("material:"), text.count > 9 { self = .material(String(text.dropFirst(9))) }
        else if text.hasPrefix("light:"), let i = Int(text.dropFirst(6)), i >= 0, String(i) == text.dropFirst(6) {
            self = .light(i)
        } else { return nil }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let text = try c.decode(String.self)
        guard let target = Self(text) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription:
                "Unknown animation target '\(text)'. Use entity:<id>, light:<index>, environment, camera or material:<name>.")
        }
        self = target
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }

    public var description: String {
        switch self {
        case .entity(let id): "entity:\(id)"
        case .light(let i): "light:\(i)"
        case .environment: "environment"
        case .camera: "camera"
        case .material(let name): "material:\(name)"
        }
    }

    public var entityID: String? {
        if case .entity(let id) = self { return id }
        return nil
    }

    public var materialName: String? {
        if case .material(let name) = self { return name }
        return nil
    }
}

/// Channel layout and interpolation semantics of an animated value.
/// Angles interpolate numerically, so 0 to 4π is two turns. Rotations are
/// yaw, pitch and roll keys interpolated on the sphere along the short arc.
/// Toggles hold each key's value: zero is false and one is true.
public enum PropertyKind: String, Codable, Sendable, CaseIterable {
    case scalar, vector, color, angle, rotation, toggle

    public var channels: Int {
        switch self {
        case .vector, .color, .rotation: 3
        case .scalar, .angle, .toggle: 1
        }
    }
}

public struct AnimatableProperty: Codable, Equatable, Sendable {
    public let path: String
    public let kind: PropertyKind
    /// Inclusive bounds for every channel. Keys must lie inside them and
    /// overshooting curves are clamped when applied.
    public let minimum, maximum: Double
    public let summary: String

    init(_ path: String, _ kind: PropertyKind, _ range: ClosedRange<Double>, _ summary: String) {
        self.path = path
        self.kind = kind
        minimum = range.lowerBound
        maximum = range.upperBound
        self.summary = summary
    }

    func prefixed(_ prefix: String, _ note: String) -> Self {
        Self(prefix + path, kind, minimum...maximum, summary + note)
    }

    func clamped(_ values: [Double]) -> [Double] { values.map { min(maximum, max(minimum, $0)) } }
}

/// A property value with its current setting, nil when the component is absent.
public struct AnimatableValue: Encodable, Equatable, Sendable {
    public let property: AnimatableProperty
    public let value: [Double]?
}

struct PropertyAccess<Subject>: Sendable {
    let property: AnimatableProperty
    let read: @Sendable (Subject) -> [Double]?
    let write: @Sendable (inout Subject, [Double]) -> Void

    init(_ property: AnimatableProperty, read: @escaping @Sendable (Subject) -> [Double]?,
         write: @escaping @Sendable (inout Subject, [Double]) -> Void) {
        self.property = property
        self.read = read
        self.write = write
    }

    /// Reach a nested optional component. Absent components are left alone.
    func lifted<Owner>(_ prefix: String, note: String, get: @escaping @Sendable (Owner) -> Subject?,
                       set: @escaping @Sendable (inout Owner, Subject) -> Void) -> PropertyAccess<Owner> {
        let read = self.read, write = self.write
        return PropertyAccess<Owner>(property.prefixed(prefix, note), read: { get($0).flatMap(read) }, write: { owner, v in
            guard var part = get(owner) else { return }
            write(&part, v)
            set(&owner, part)
        })
    }

    func apply(_ values: [Double], to subject: inout Subject) {
        guard values.count == property.kind.channels, values.allSatisfy(\.isFinite) else { return }
        write(&subject, property.clamped(values))
    }
}

extension SIMD3 where Scalar == Double {
    init(channels v: [Double]) { self.init(v[0], v[1], v[2]) }
    var channels: [Double] { [x, y, z] }
}

extension SIMD3 where Scalar == Float {
    init(channels v: [Double]) { self.init(Float(v[0]), Float(v[1]), Float(v[2])) }
    var channels: [Double] { [Double(x), Double(y), Double(z)] }
}
