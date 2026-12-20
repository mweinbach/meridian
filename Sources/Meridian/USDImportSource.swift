import Foundation

/// A parsed root layer and the files its asset paths can reach: siblings on
/// disk for `.usda`, archive members for `.usdz`.
struct USDSource {
    let layer: USDLayer
    private let folder: URL?
    private let members: [String: Data]
    private let base: String
    /// Converts authored stage space into Meridian's Y-up metres.
    let stage: USDAffine
    let metersPerUnit: Double
    let time: Double

    init(url: URL, convertBinary: Bool = true) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if data.starts(with: [0x50, 0x4b, 3, 4]) {
            let entries = try USDZip.entries(data)
            guard let root = entries.first else { throw USDError("The .usdz archive is empty") }
            var members: [String: Data] = [:]
            for entry in entries {
                members[entry.name] = entry.data
                let normalized = entry.name.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
                if members[normalized] == nil { members[normalized] = entry.data }
            }
            self.members = members
            let normalizedRoot = root.name.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
            base = normalizedRoot.split(separator: "/").dropLast().joined(separator: "/")
            folder = nil
            let otherBinaryLayers = entries.dropFirst().contains { entry in
                let ext = (entry.name as NSString).pathExtension.lowercased()
                return ["usd", "usdc", "usda"].contains(ext) && USDImportBinary.isBinary(entry.data)
            }
            let rootIsBinary = USDImportBinary.isBinary(root.data) || root.name.lowercased().hasSuffix(".usdc")
            let rootData: Data
            if rootIsBinary || otherBinaryLayers {
                let usdLayers: [(path: String, data: Data)] = entries.compactMap { entry in
                    let ext = (entry.name as NSString).pathExtension.lowercased()
                    guard ["usd", "usdc", "usda"].contains(ext) else { return nil }
                    return (entry.name, entry.data)
                }
                let rootExt = (root.name as NSString).pathExtension.lowercased()
                rootData = try USDImportBinary.convertToUSDA(
                    root.data, label: "\(url.lastPathComponent)/\(root.name)",
                    fileExtension: rootExt.isEmpty ? "usdc" : rootExt,
                    allowConversion: convertBinary,
                    stagedLayers: otherBinaryLayers ? usdLayers : [],
                    rootRelativePath: otherBinaryLayers ? root.name : nil,
                    flatten: otherBinaryLayers
                )
            } else {
                rootData = root.data
            }
            layer = try USDParser.parse(rootData)
        } else {
            members = [:]
            base = ""
            folder = url.deletingLastPathComponent()
            let layerData: Data
            if USDImportBinary.isBinary(data) {
                let ext = url.pathExtension.lowercased()
                layerData = try USDImportBinary.convertToUSDA(
                    data, label: url.lastPathComponent,
                    fileExtension: ext.isEmpty ? "usdc" : ext,
                    allowConversion: convertBinary
                )
            } else {
                layerData = data
            }
            layer = try USDParser.parse(layerData)
        }
        let meters = layer.metadata["metersPerUnit"]?.number ?? 0.01
        guard meters.isFinite, meters > 0 else { throw USDError("metersPerUnit must be positive") }
        metersPerUnit = meters
        let s = D3(repeating: meters)
        switch layer.metadata["upAxis"]?.text ?? "Y" {
        case "Y": stage = USDAffine(x: D3(1, 0, 0) * s, y: D3(0, 1, 0) * s, z: D3(0, 0, 1) * s, t: .zero)
        case "Z": stage = USDAffine(x: D3(1, 0, 0) * s, y: D3(0, 0, -1) * s, z: D3(0, 1, 0) * s, t: .zero)
        default: throw USDError("upAxis must be Y or Z")
        }
        time = layer.metadata["startTimeCode"]?.number ?? 0
    }

    /// Bytes for an authored asset path, relative to the root layer.
    func asset(_ path: String) -> Data? {
        guard !path.isEmpty, !path.contains("<UDIM>"), !path.contains(":") else { return nil }
        var parts = (path.hasPrefix("/") ? [] : base.split(separator: "/").map(String.init))
        for part in path.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": guard !parts.isEmpty else { return nil }; parts.removeLast()
            default: parts.append(String(part))
            }
        }
        let relative = parts.joined(separator: "/")
        if let folder {
            guard !path.hasPrefix("/") else { return nil }
            return try? Data(contentsOf: folder.appendingPathComponent(relative), options: .mappedIfSafe)
        }
        return members[relative]
    }

    func value(_ prim: USDPrim, _ name: String) -> USDValue? {
        prim.attributes[name]?.value(at: time)
    }

    /// A value at a time code, interpolated linearly between numeric samples.
    func value(_ prim: USDPrim, _ name: String, at time: Double?) -> USDValue? {
        guard let time else { return value(prim, name) }
        return prim.attributes[name]?.interpolated(at: time)
    }

    func number(_ prim: USDPrim, _ name: String) -> Double? { value(prim, name)?.number }

    /// Connected source prim and output name, e.g. `</M/Tex.outputs:rgb>`.
    func source(_ prim: USDPrim, _ name: String) -> (prim: USDPrim, output: String)? {
        guard let target = prim.attributes[name]?.connections.first else { return nil }
        let split = target.split(separator: ".", maxSplits: 1)
        guard split.count == 2, let node = layer.index[String(split[0])] else { return nil }
        return (node, String(split[1]))
    }

    /// Whether the prim ignores every transform above it.
    func resets(_ prim: USDPrim) -> Bool { value(prim, "xformOpOrder")?.items.first?.text == "!resetXformStack!" }

    /// The prim's local transform from its `xformOpOrder`, as USD row vectors.
    func local(_ prim: USDPrim, at time: Double? = nil) throws -> USDAffine {
        var matrix = USDAffine.identity
        guard let order = value(prim, "xformOpOrder")?.items.compactMap(\.text) else { return matrix }
        // Points pass through the last op first.
        for raw in order.reversed() {
            let invert = raw.hasPrefix("!invert!")
            let name = invert ? String(raw.dropFirst(8)) : raw
            if name == "!resetXformStack!" { continue }
            guard let v = value(prim, name, at: time) else { throw USDError("\(prim.path): missing \(name)") }
            var op = try Self.operation(name, v, path: prim.path)
            if invert { guard let inverse = op.inverse else { throw USDError("\(prim.path): singular \(name)") }; op = inverse }
            matrix = matrix.then(op)
        }
        return matrix
    }

    static func operation(_ name: String, _ v: USDValue, path: String) throws -> USDAffine {
        let kind = name.split(separator: ":").dropFirst().first.map(String.init) ?? ""
        let n = v.numbers
        func rotation(_ axis: Character, _ degrees: Double) -> USDAffine {
            let a = degrees * .pi / 180, c = cos(a), s = sin(a)
            switch axis {
            case "X": return USDAffine(x: D3(1, 0, 0), y: D3(0, c, s), z: D3(0, -s, c), t: .zero)
            case "Y": return USDAffine(x: D3(c, 0, -s), y: D3(0, 1, 0), z: D3(s, 0, c), t: .zero)
            default: return USDAffine(x: D3(c, s, 0), y: D3(-s, c, 0), z: D3(0, 0, 1), t: .zero)
            }
        }
        switch kind {
        case "transform":
            let rows = v.items.map(\.numbers)
            guard rows.count == 4, rows.allSatisfy({ $0.count == 4 }) else { break }
            return USDAffine(x: D3(rows[0][0], rows[0][1], rows[0][2]), y: D3(rows[1][0], rows[1][1], rows[1][2]),
                             z: D3(rows[2][0], rows[2][1], rows[2][2]), t: D3(rows[3][0], rows[3][1], rows[3][2]))
        case "translate":
            guard n.count == 3 else { break }
            return USDAffine(x: D3(1, 0, 0), y: D3(0, 1, 0), z: D3(0, 0, 1), t: D3(n[0], n[1], n[2]))
        case "scale":
            let s = n.count == 3 ? D3(n[0], n[1], n[2]) : n.count == 1 ? D3(repeating: n[0]) : nil
            guard let s else { break }
            return USDAffine(x: D3(s.x, 0, 0), y: D3(0, s.y, 0), z: D3(0, 0, s.z), t: .zero)
        case "rotateX", "rotateY", "rotateZ":
            guard let a = v.number else { break }
            return rotation(kind.last!, a)
        case "orient":
            guard n.count == 4 else { break }
            let length = (n[0] * n[0] + n[1] * n[1] + n[2] * n[2] + n[3] * n[3]).squareRoot()
            guard length > 0 else { break }
            let w = n[0] / length, x = n[1] / length, y = n[2] / length, z = n[3] / length
            return USDAffine(x: D3(1 - 2 * (y * y + z * z), 2 * (x * y + w * z), 2 * (x * z - w * y)),
                             y: D3(2 * (x * y - w * z), 1 - 2 * (x * x + z * z), 2 * (y * z + w * x)),
                             z: D3(2 * (x * z + w * y), 2 * (y * z - w * x), 1 - 2 * (x * x + y * y)), t: .zero)
        default:
            // rotateXYZ applies X first; the letters give the order.
            guard kind.count == 9, kind.hasPrefix("rotate"), n.count == 3 else { break }
            var m = USDAffine.identity
            for axis in kind.dropFirst(6) { m = m.then(rotation(axis, n[Int(axis.asciiValue! - 88)])) }
            return m
        }
        throw USDError("\(path): unsupported \(name)")
    }
}
