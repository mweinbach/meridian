import Foundation

// Ogawa 1 uses absolute little-endian offsets. A child reference with
// bit 63 set is data. Array samples alternate payloads and dimensions.
private struct OgawaCursor {
    let bytes: Data
    var offset = 0
    var left: Int { bytes.count - offset }

    mutating func read<T: BitwiseCopyable>(_ type: T.Type) throws -> T {
        guard offset >= 0, left >= MemoryLayout<T>.size else { throw ModelingError("Truncated Alembic record") }
        defer { offset += MemoryLayout<T>.size }
        return bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
    }

    mutating func count(_ width: Int = 4) throws -> Int {
        switch width {
        case 1: return try Int(read(UInt8.self))
        case 2: return try Int(read(UInt16.self))
        case 4: return try Int(read(UInt32.self))
        default: throw ModelingError("Invalid Alembic size hint")
        }
    }

    mutating func string(_ width: Int) throws -> String {
        let size = try count(width)
        guard size <= left, size <= 1 << 20 else { throw ModelingError("Invalid Alembic name or metadata") }
        defer { offset += size }
        let start = bytes.startIndex + offset
        return String(decoding: bytes[start..<(start + size)], as: UTF8.self)
    }
}

struct ABCProperty {
    let type, extent: Int
    let metadata: String
    let times: [Double]
    let samples: [Data]
    let first, last: Int

    func index(at time: Double) -> Int {
        var a = 0, b = times.count
        while a + 1 < b {
            let m = (a + b) / 2
            if times[m] <= time { a = m } else { b = m }
        }
        return a
    }

    private func physicalIndex(_ sample: Int) -> Int {
        sample < first ? 0 : 1 + min(sample, last) - first
    }

    func bytes(at time: Double) -> Int { samples[physicalIndex(index(at: time))].count }

    func changed(from earlier: Double, to time: Double) -> Bool {
        let a = physicalIndex(index(at: earlier)), b = physicalIndex(index(at: time))
        return a != b && samples[a] != samples[b]
    }

    func values<T: BitwiseCopyable>(_ type: T.Type, pod: Int, extent: Int? = nil, sample: Int = 0) throws -> [T] {
        let physical = physicalIndex(sample)
        guard self.type == pod, extent == nil || self.extent == extent,
              samples.indices.contains(physical), samples[physical].count.isMultiple(of: MemoryLayout<T>.stride) else {
            throw ModelingError("Alembic sample \(sample) expected POD \(pod), extent \(extent.map(String.init) ?? "any"), stride \(MemoryLayout<T>.stride). Got POD \(self.type), extent \(self.extent), index \(physical) of \(samples.count), bytes \(samples.indices.contains(physical) ? samples[physical].count : 0)")
        }
        return samples[physical].withUnsafeBytes { raw in
            let width = MemoryLayout<T>.stride
            return (0..<(raw.count / width)).map { raw.loadUnaligned(fromByteOffset: $0 * width, as: T.self) }
        }
    }
}

struct ABCMeshSource {
    let path: String
    let properties: [String: ABCProperty]
    let transforms: [[String: ABCProperty]]
}

/// Reads the Ogawa object tree and only materializes the PolyMesh and
/// Xform properties used for playback. Slices retain the archive in place.
final class ABCArchive {
    private let file: Data
    private var metadata = [""]
    private var clocks: [(period: Double, starts: [Double])] = []
    private(set) var warnings: [String] = []
    private(set) var meshes: [ABCMeshSource] = []
    private var budget = 2_000_000
    private static let tag: UInt64 = 1 << 63

    init(_ data: Data) throws {
        guard data.starts(with: "Ogawa".utf8) else { throw ModelingError("Expected an Ogawa .abc archive. Convert legacy HDF5 with abcconvert.") }
        guard data.starts(with: [79, 103, 97, 119, 97, 255, 0, 1]) else { throw ModelingError("Unfinished or unsupported Ogawa archive") }
        file = data
        var header = OgawaCursor(bytes: data, offset: 8)
        let ref = try header.read(UInt64.self)
        let archive = try group(ref)
        guard archive.count >= 6, try payload(archive[0]) == Data(repeating: 0, count: 4) else {
            throw ModelingError("Unsupported Alembic Ogawa archive version")
        }
        var table = try OgawaCursor(bytes: payload(archive[5]))
        while table.left > 0 {
            guard metadata.count < 255 else { throw ModelingError("Invalid Alembic metadata table") }
            metadata.append(try table.string(1))
        }
        var clock = try OgawaCursor(bytes: payload(archive[4]))
        while clock.left > 0 {
            _ = try clock.count()
            let period = try clock.read(Double.self)
            let size = try clock.count()
            guard size <= budget else { throw ModelingError("Too many Alembic clock samples") }
            budget -= size
            guard period.isFinite, period > 0, (1...216_001).contains(size), size <= clock.left / 8 else {
                throw ModelingError("Invalid Alembic time sampling")
            }
            let starts = try (0..<size).map { _ in try clock.read(Double.self) }
            guard starts.allSatisfy(\.isFinite), zip(starts, starts.dropFirst()).allSatisfy({ $0 < $1 }) else {
                throw ModelingError("Alembic sample times must increase")
            }
            clocks.append((period, starts))
        }
        try visit(archive[2], path: "", transforms: [], depth: 0)
        guard !meshes.isEmpty else { throw ModelingError("Alembic has no PolyMesh objects. Convert curves, SubD or particles to polygons first.") }
    }

    private func group(_ ref: UInt64) throws -> [UInt64] {
        if ref == 0 { return [] }
        guard ref >= 16, ref < UInt64(file.count) else { throw ModelingError("Invalid Ogawa group") }
        var cursor = OgawaCursor(bytes: file, offset: Int(ref))
        let size = try cursor.read(UInt64.self)
        guard size <= UInt64(cursor.left / 8), size <= UInt64(budget) else { throw ModelingError("Oversized Ogawa group") }
        budget -= Int(size)
        return try (0..<Int(size)).map { _ in try cursor.read(UInt64.self) }
    }

    private func payload(_ ref: UInt64) throws -> Data {
        guard ref & Self.tag != 0 else { throw ModelingError("Expected Ogawa data") }
        let position = ref & ~Self.tag
        if position == 0 { return Data() }
        guard position >= 16, position < UInt64(file.count) else { throw ModelingError("Invalid Ogawa data pointer") }
        var cursor = OgawaCursor(bytes: file, offset: Int(position))
        let size = try cursor.read(UInt64.self)
        guard size <= UInt64(cursor.left) else { throw ModelingError("Truncated Alembic data") }
        let start = file.startIndex + cursor.offset
        return file[start..<(start + Int(size))]
    }

    private func meta(_ index: Int, _ width: Int, _ cursor: inout OgawaCursor) throws -> String {
        if index == 255 { return try cursor.string(width) }
        guard metadata.indices.contains(index) else { throw ModelingError("Invalid Alembic metadata index") }
        return metadata[index]
    }

    private func visit(_ ref: UInt64, path: String, transforms: [[String: ABCProperty]], depth: Int) throws {
        guard depth < 128 else { throw ModelingError("Alembic hierarchy exceeds 128 levels") }
        let object = try group(ref)
        guard object.count >= 2, let last = object.last else { throw ModelingError("Invalid Alembic object \(path)") }
        var chain = transforms
        let props = try properties(object[0])
        if let xform = props[".xform"] {
            let ops = try properties(xform.ref)
            if let inherit = ops[".inherits"]?.value {
                guard inherit.samples.count == 1 else { throw ModelingError("Alembic animated transform inheritance is unsupported") }
                if try inherit.values(UInt8.self, pod: 0).first == 0 { chain.removeAll() }
            }
            chain.append(ops.compactMapValues(\.value))
        }
        if let geometry = props[".geom"] {
            guard geometry.metadata.contains("AbcGeom_PolyMesh_v1") else {
                warnings.append("\(path) has an unsupported geometry schema. Only PolyMesh objects are imported.")
                return
            }
            var fields = try properties(geometry.ref)
            for name in ["uv", "N"] {
                if let prop = fields[name], prop.value == nil {
                    let indexed = try properties(prop.ref)
                    if let original = indexed[".vals"], let value = original.value {
                        let scoped = ABCProperty(type: value.type, extent: value.extent, metadata: prop.metadata + ";" + value.metadata,
                                                 times: value.times, samples: value.samples, first: value.first, last: value.last)
                        fields[name] = Property(ref: original.ref, metadata: scoped.metadata, value: scoped)
                    }
                    fields[name + ".indices"] = indexed[".indices"]
                }
            }
            meshes.append(ABCMeshSource(path: path, properties: fields.compactMapValues(\.value), transforms: chain))
        }
        if object.count > 2 {
            let bytes = try payload(last)
            guard bytes.count >= 32 else { throw ModelingError("Missing Alembic child headers") }
            var names = OgawaCursor(bytes: bytes.dropLast(32))
            for child in object.dropFirst().dropLast() {
                let name = try names.string(4), index = try names.count(1)
                _ = try meta(index, 4, &names)
                try visit(child, path: path + "/" + name, transforms: chain, depth: depth + 1)
            }
            guard names.left == 0 else { throw ModelingError("Mismatched Alembic object headers") }
        }
    }

    private struct Property {
        let ref: UInt64
        let metadata: String
        let value: ABCProperty?
    }

    private func properties(_ ref: UInt64) throws -> [String: Property] {
        let rows = try group(ref)
        guard let last = rows.last else { return [:] }
        var cursor = try OgawaCursor(bytes: payload(last))
        var result: [String: Property] = [:]
        for row in rows.dropLast() {
            let flags = try cursor.count(), kind = flags & 3
            let width = 1 << ((flags >> 2) & 3)
            let count = kind == 0 ? 0 : try cursor.count(width)
            var first = 1, end = count - 1
            if flags & 0x200 != 0 {
                first = try cursor.count(width)
                end = try cursor.count(width)
            } else if flags & 0x800 != 0 || count <= 1 { end = 0 }
            let clock = flags & 0x100 == 0 ? 0 : try cursor.count(width)
            let name = try cursor.string(width)
            let md = try meta((flags >> 20) & 255, width, &cursor)
            var value: ABCProperty?
            if count > 0 {
                let stride = kind == 1 ? 1 : 2
                let refs = try group(row)
                guard clocks.indices.contains(clock), count <= 216_001, first > 0, first <= end + 1, end < count,
                      refs.count == (end - first + 2) * stride, count <= budget else {
                    throw ModelingError("Invalid Alembic sample table for \(name)")
                }
                budget -= count
                let (period, starts) = clocks[clock]
                let times = (0..<count).map { starts[$0 % starts.count] + Double($0 / starts.count) * period }
                guard times.last?.isFinite == true, zip(times, times.dropFirst()).allSatisfy({ $0 < $1 }) else {
                    throw ModelingError("Invalid time range for \(name)")
                }
                var samples: [Data] = []
                for index in Swift.stride(from: 0, to: refs.count, by: stride) {
                    let bytes = try payload(refs[index])
                    guard bytes.isEmpty || bytes.count >= 16 else { throw ModelingError("Truncated sample in \(name)") }
                    samples.append(bytes.dropFirst(16))
                }
                value = ABCProperty(type: (flags >> 4) & 15, extent: (flags >> 12) & 255, metadata: md,
                                    times: times, samples: samples, first: first, last: end)
            }
            result[name] = Property(ref: row, metadata: md, value: value)
        }
        guard cursor.left == 0 else { throw ModelingError("Mismatched Alembic property headers") }
        return result
    }
}
