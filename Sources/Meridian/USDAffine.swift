import Foundation

/// Row-vector affine transform in USD's matrix4d layout: p' = p.x·x + p.y·y + p.z·z + t.
/// Meridian composes child scale per axis rather than as a matrix, so the
/// exporter and importer convert through explicit world matrices.
struct USDAffine: Equatable {
    var x, y, z, t: D3

    static let identity = USDAffine(x: D3(1, 0, 0), y: D3(0, 1, 0), z: D3(0, 0, 1), t: .zero)

    init(x: D3, y: D3, z: D3, t: D3) {
        self.x = x
        self.y = y
        self.z = z
        self.t = t
    }

    /// World transform of a resolved entity: scale, then rotate, then translate.
    init(_ e: Entity) {
        let b = Basis(e), s = D3(e.scale)
        self.init(x: b.x * s.x, y: b.y * s.y, z: b.z * s.z, t: e.position)
    }

    func direction(_ v: D3) -> D3 { x * v.x + y * v.y + z * v.z }
    func apply(_ p: D3) -> D3 { direction(p) + t }

    /// Apply self, then `next`.
    func then(_ next: USDAffine) -> USDAffine {
        USDAffine(x: next.direction(x), y: next.direction(y), z: next.direction(z), t: next.apply(t))
    }

    var determinant: Double {
        x.x * (y.y * z.z - y.z * z.y) - x.y * (y.x * z.z - y.z * z.x) + x.z * (y.x * z.y - y.y * z.x)
    }

    var inverse: USDAffine? {
        let det = determinant
        guard det.isFinite, abs(det) > 1e-300 else { return nil }
        let r = 1 / det
        let ix = D3(y.y * z.z - y.z * z.y, x.z * z.y - x.y * z.z, x.y * y.z - x.z * y.y) * r
        let iy = D3(y.z * z.x - y.x * z.z, x.x * z.z - x.z * z.x, x.z * y.x - x.x * y.z) * r
        let iz = D3(y.x * z.y - y.y * z.x, x.y * z.x - x.x * z.y, x.x * y.y - x.y * y.x) * r
        let linear = USDAffine(x: ix, y: iy, z: iz, t: .zero)
        return USDAffine(x: ix, y: iy, z: iz, t: -linear.direction(t))
    }

    /// Normals use the inverse transpose of the linear part.
    func normal(_ n: D3) -> D3? {
        guard let inv = inverse else { return nil }
        let v = D3((inv.x * n).sum(), (inv.y * n).sum(), (inv.z * n).sum())
        let size = (v * v).sum().squareRoot()
        return size > 0 && size.isFinite ? v / size : nil
    }

    /// Closest rotation and per-axis scale; any shear is left for the caller to bake into geometry.
    func decomposed() -> (position: D3, basis: Basis, scale: D3)? {
        let sx = (x * x).sum().squareRoot()
        guard sx > 0 else { return nil }
        let ux = x / sx
        var vy = y - ux * (ux * y).sum()
        var sy = (vy * vy).sum().squareRoot()
        guard sy > 0 else { return nil }
        vy /= sy
        var uz = D3(ux.y * vy.z - ux.z * vy.y, ux.z * vy.x - ux.x * vy.z, ux.x * vy.y - ux.y * vy.x)
        var sz = (uz * z).sum()
        if sz < 0 {
            // A mirrored frame keeps a proper rotation and flips one axis' scale sign,
            // which Meridian cannot represent. Mirror Y instead and bake the flip.
            vy = -vy
            sy = -sy
            uz = -uz
            sz = -sz
        }
        guard abs(sy) > 0, sz > 0, sx.isFinite, sy.isFinite, sz.isFinite else { return nil }
        return (t, Basis(x: ux, y: vy, z: uz), D3(sx, abs(sy), sz))
    }

    var text: String {
        func row(_ v: D3, _ w: Int) -> String { "(\(USDNumber.text(v.x)), \(USDNumber.text(v.y)), \(USDNumber.text(v.z)), \(w))" }
        return "( \(row(x, 0)), \(row(y, 0)), \(row(z, 0)), \(row(t, 1)) )"
    }
}

enum USDNumber {
    /// Shortest round-trip decimal; independent of locale.
    static func text(_ value: Double) -> String {
        guard value != 0 else { return "0" }
        let s = "\(value)"
        return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
    }

    static func text(_ value: Float) -> String {
        guard value != 0 else { return "0" }
        let s = "\(value)"
        return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
    }

    static func tuple(_ v: V3) -> String { "(\(text(v.x)), \(text(v.y)), \(text(v.z)))" }
    static func tuple(_ v: V2) -> String { "(\(text(v.x)), \(text(v.y)))" }
    static func tuple(_ v: D3) -> String { "(\(text(v.x)), \(text(v.y)), \(text(v.z)))" }

    static func quoted(_ s: String) -> String {
        var out = "\""
        for c in s.unicodeScalars {
            switch c {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            default: out.unicodeScalars.append(c)
            }
        }
        return out + "\""
    }
}

/// Deterministic, unique USD identifiers within one parent.
struct USDNames {
    private var used = Set<String>()

    static func identifier(_ raw: String) -> String {
        var out = ""
        for c in raw.unicodeScalars {
            let ok = (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || (c >= "0" && c <= "9") || c == "_"
            out.unicodeScalars.append(ok ? c : "_")
        }
        if out.isEmpty { out = "_" }
        if let first = out.unicodeScalars.first, first >= "0" && first <= "9" { out = "_" + out }
        return out
    }

    mutating func reserve(_ name: String) { used.insert(name) }

    mutating func unique(_ raw: String) -> String {
        let base = Self.identifier(raw)
        var name = base, n = 2
        while used.contains(name) {
            name = "\(base)_\(n)"
            n += 1
        }
        used.insert(name)
        return name
    }
}
