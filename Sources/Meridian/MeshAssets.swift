import Foundation

public extension Mesh {
    /// Unit cube centered on the origin. Each face has its own normals and full UV square.
    static func cube() -> Mesh {
        var vertices: [Vertex] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity(24)
        indices.reserveCapacity(36)

        func face(right: V3, up: V3) {
            let n = cross(right, up)
            let first = UInt32(vertices.count)
            vertices.append(Vertex(position: (n - right - up) * 0.5, normal: n, uv: V2(0, 1)))
            vertices.append(Vertex(position: (n + right - up) * 0.5, normal: n, uv: V2(1, 1)))
            vertices.append(Vertex(position: (n + right + up) * 0.5, normal: n, uv: V2(1, 0)))
            vertices.append(Vertex(position: (n - right + up) * 0.5, normal: n, uv: V2(0, 0)))
            indices.append(contentsOf: [first, first + 1, first + 2, first, first + 2, first + 3])
        }

        let x = V3(1, 0, 0), y = V3(0, 1, 0), z = V3(0, 0, 1)
        face(right: x, up: y)
        face(right: -x, up: y)
        face(right: -z, up: y)
        face(right: z, up: y)
        face(right: x, up: -z)
        face(right: x, up: z)
        // Each face is a quad cut from its first corner to its third.
        return Mesh(vertices: vertices, indices: indices, strandColumns: 0, polygonEdges: (0..<12).map { $0 % 2 == 0 ? 3 : 6 })
    }

    /// Unit-radius UV sphere with 3...1024 longitude segments and a seam at -Z.
    static func sphere(segments: Int = 32) -> Mesh {
        let columns = min(1024, max(3, segments))
        let rows = (columns + 1) / 2
        let stride = columns + 1
        var vertices: [Vertex] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity((rows - 1) * stride + 2 * columns)
        indices.reserveCapacity(6 * columns * (rows - 1))

        let circle = (0..<columns).map { column -> V2 in
            if column == 0 { return V2(0, -1) }
            let angle = (Float(column) / Float(columns) - 0.5) * (2 * Float.pi)
            return V2(sinf(angle), cosf(angle))
        }
        for row in 1..<rows {
            let v = Float(row) / Float(rows)
            let radius = sinf(v * .pi), height = cosf(v * .pi)
            for column in 0...columns {
                let xz = circle[column == columns ? 0 : column] * radius
                let p = V3(xz.x, height, xz.y)
                vertices.append(Vertex(position: p, normal: p, uv: V2(Float(column) / Float(columns), v)))
            }
            if row > 1 {
                for column in 0..<columns {
                    let a = UInt32((row - 2) * stride + column)
                    let b = a + UInt32(stride)
                    indices.append(contentsOf: [a, b, b + 1, a, b + 1, a + 1])
                }
            }
        }

        // One pole vertex per wedge prevents interpolation across the seam and zero-area quads.
        for column in 0..<columns {
            let u = (Float(column) + 0.5) / Float(columns)
            let pole = UInt32(vertices.count)
            let north = V3(0, 1, 0)
            vertices.append(Vertex(position: north, normal: north, uv: V2(u, 0)))
            vertices.append(Vertex(position: -north, normal: -north, uv: V2(u, 1)))
            let a = UInt32(column), b = UInt32((rows - 2) * stride + column)
            indices.append(contentsOf: [pole, a, a + 1, b, pole + 1, b + 1])
        }
        // The rings are quads cut from their first corner to their third; the caps are triangles.
        let quads = 2 * columns * (rows - 2)
        let sides = (0..<indices.count / 3).map { UInt8($0 >= quads ? 7 : $0 % 2 == 0 ? 3 : 6) }
        return Mesh(vertices: vertices, indices: indices, strandColumns: 0, polygonEdges: sides)
    }

    /// Imports the polygonal geometry of a Wavefront OBJ as a single mesh, preserving winding.
    /// Texture V is converted from the OBJ bottom origin to the engine's top origin.
    convenience init(obj: String) throws {
        var reader = OBJReader()
        try reader.read(obj)
        self.init(vertices: reader.vertices, indices: reader.indices)
    }
}

public struct OBJError: LocalizedError, CustomStringConvertible, Sendable {
    public let line: Int
    public let reason: String
    public var description: String { "OBJ line \(line): \(reason)" }
    public var errorDescription: String? { description }

    public init(line: Int, reason: String) {
        self.line = line
        self.reason = reason
    }
}

private struct OBJReader {
    private struct SmoothKey: Hashable {
        let position: Int
        let group: Int
    }

    private struct Corner: Hashable {
        let position: Int
        let texture: Int?
        let normal: Int?
        let group: Int
        var smoothKey: SmoothKey { SmoothKey(position: position, group: group) }
    }

    private var line = 0
    private var group = 0
    private var positions: [V3] = []
    private var textures: [V2] = []
    private var normals: [V3] = []
    private var lookup: [Corner: UInt32] = [:]
    private var smoothAreas: [SmoothKey: D3] = [:]
    private var corners: [Corner] = []
    private var polygon: [ProjectedCorner] = []
    private(set) var vertices: [Vertex] = []
    private(set) var indices: [UInt32] = []

    private func error(_ reason: String) -> OBJError {
        OBJError(line: max(1, line), reason: reason)
    }

    mutating func read(_ obj: String) throws {
        var source = obj[...]
        if source.first == "\u{FEFF}" { source.removeFirst() }
        var fields: [Substring] = []
        while !source.isEmpty {
            line += 1
            let end = source.firstIndex(where: \.isNewline) ?? source.endIndex
            var text = source[..<end]
            source = source[end...].dropFirst()
            while !text.isEmpty {
                text = text.drop(while: \.isWhitespace)
                if text.isEmpty || text.first == "#" { break }
                let word = text.prefix { !$0.isWhitespace && $0 != "#" }
                fields.append(word)
                text = text[word.endIndex...]
            }
            if fields.last == "\\" {
                fields.removeLast()
                guard !source.isEmpty else { throw error("Unfinished line continuation") }
                continue
            }
            if !fields.isEmpty {
                try record(fields)
                fields.removeAll(keepingCapacity: true)
            }
        }
        guard !indices.isEmpty else { throw error("No polygon faces") }

        // Smooth by position, not render vertex: seams in the UVs must not split lighting.
        for (corner, index) in lookup where corner.group != 0 {
            if let area = smoothAreas[corner.smoothKey], area != .zero {
                vertices[Int(index)].normal = unit(area)
            }
        }
    }

    private mutating func record(_ fields: [Substring]) throws {
        switch fields[0] {
        case "v":
            // Accept optional weight or RGB(A) attributes, which don't affect the polygon position.
            switch fields.count {
            case 4, 5, 7, 8: break
            default: throw error("Expected a three-dimensional position")
            }
            let p = try vector(fields)
            guard dot(p, p).isFinite else { throw error("Position exceeds mesh bounds") }
            for field in fields.dropFirst(4) { _ = try scalar(field) }
            positions.append(p)
        case "vt":
            guard (2...4).contains(fields.count) else { throw error("Expected 1–3 texture coordinates") }
            let u = try scalar(fields[1])
            let v = fields.count >= 3 ? try scalar(fields[2]) : 0
            if fields.count == 4 { _ = try scalar(fields[3]) }
            textures.append(V2(u, 1 - v))
        case "vn":
            guard fields.count == 4 else { throw error("Expected a three-dimensional normal") }
            let n = try vector(fields)
            guard n != .zero else { throw error("Zero normal") }
            normals.append(unit(D3(n)))
        case "s":
            guard fields.count == 2 else { throw error("Expected a smoothing group") }
            switch fields[1] {
            case "off": group = 0
            case "on": group = 1
            default:
                guard let id = Int(fields[1]), id >= 0 else { throw error("Invalid smoothing group") }
                group = id
            }
        case "f":
            guard fields.count >= 4 else { throw error("Face needs at least three corners") }
            // Bound the work of intersection checks and concave polygon triangulation.
            guard fields.count <= 4097 else { throw error("Face exceeds 4096 corners") }
            corners.removeAll(keepingCapacity: true)
            for token in fields.dropFirst() {
                let corner = try parseCorner(token)
                corners.append(corner)
            }
            // Some exporters explicitly close the loop. Never drop a distinct
            // corner with its own texture coordinate, normal or position index.
            if corners.count > 3, corners.first == corners.last { corners.removeLast() }
            try face()
        default: break // Names, materials and non-polygonal records do not change geometry.
        }
    }

    private func scalar(_ token: Substring) throws -> Float {
        guard let value = Float(token), value.isFinite else { throw error("Invalid or non-finite number") }
        return value
    }

    private func vector(_ fields: [Substring]) throws -> V3 {
        try V3(scalar(fields[1]), scalar(fields[2]), scalar(fields[3]))
    }

    private func index(_ token: Substring, count: Int) throws -> Int {
        guard let raw = Int(token) else { throw error("Invalid face index") }
        let offset = raw > 0 ? raw - 1 : count + raw
        guard offset >= 0 && offset < count else { throw error("Face index out of range") }
        return offset
    }

    private func parseCorner(_ token: Substring) throws -> Corner {
        let slash = token.firstIndex(of: "/") ?? token.endIndex
        let position = try index(token[..<slash], count: positions.count)
        var texture: Int?
        var normal: Int?
        if slash != token.endIndex {
            let tail = token[slash...].dropFirst()
            if let second = tail.firstIndex(of: "/") {
                if second != tail.startIndex { texture = try index(tail[..<second], count: textures.count) }
                normal = try index(tail[second...].dropFirst(), count: normals.count)
            } else {
                texture = try index(tail, count: textures.count)
            }
        }
        return Corner(position: position, texture: texture, normal: normal, group: normal == nil ? group : 0)
    }

    private func unit(_ v: D3) -> V3 {
        V3(v / (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot())
    }

    private mutating func face() throws {
        // Sum oriented area in double precision about a local origin. Each corner receives
        // the entire polygon's contribution, independent of the diagonals used to render it.
        let origin = D3(positions[corners[0].position])
        var a = D3(positions[corners[1].position]) - origin
        var area = D3.zero
        for corner in corners.dropFirst(2) {
            let b = D3(positions[corner.position]) - origin
            area += D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
            a = b
        }
        guard area != .zero else { throw error("Zero-area face") }
        let flat = unit(area)
        polygon.removeAll(keepingCapacity: true)
        var axis = abs(area.x) > abs(area.y) ? 0 : 1
        if abs(area.z) > abs(area[axis]) { axis = 2 }
        // Choose the projection's handedness so that convex turns are always positive.
        let u = (axis + (area[axis] > 0 ? 1 : 2)) % 3
        let v = (axis + (area[axis] > 0 ? 2 : 1)) % 3
        for corner in corners {
            if corner.group != 0 { smoothAreas[corner.smoothKey, default: .zero] += area }
            let shared = corner.normal != nil || corner.group != 0
            let index: UInt32
            if shared, let existing = lookup[corner] {
                index = existing
            } else {
                guard let next = UInt32(exactly: vertices.count) else { throw error("Too many vertices") }
                index = next
                let normal = corner.normal.map { normals[$0] } ?? flat
                let uv = corner.texture.map { textures[$0] } ?? .zero
                vertices.append(Vertex(position: positions[corner.position], normal: normal, uv: uv))
                if shared { lookup[corner] = index }
            }
            if corners.count == 3 {
                indices.append(index)
            } else {
                let p = positions[corner.position]
                polygon.append(ProjectedCorner(x: Double(p[u]), y: Double(p[v]), index: index))
            }
        }
        if corners.count > 3 {
            do { try ProjectedCorner.triangulate(&polygon, into: &indices) }
            catch { throw self.error(error.description) }
        }
    }
}
