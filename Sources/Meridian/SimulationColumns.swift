import Foundation

/// A Codable value split into a structure stream and typed numeric columns.
/// Keys, strings, booleans, nils and container bounds go to `shape`; every
/// Float, Double, integer and Data payload goes to its own column, in the
/// order the value encodes them. Two ticks of one scene usually share a
/// shape exactly, so their columns line up value for value: the cache XORs
/// them for compression, and sub-tick presentation blends them.
/// Keyed containers are written in key order, so a dictionary encodes the
/// same way in every process however its hash table is laid out.
struct SimulationColumns: Equatable, Sendable {
    var shape: [UInt8] = []
    var floats: [UInt32] = []
    var doubles: [UInt64] = []
    var ints: [UInt64] = []
    var bytes: [UInt8] = []

    enum Tag: UInt8 {
        case keyed = 1, keyedEnd, unkeyed, unkeyedEnd, null, no, yes, string, float, double, int, uint, data, rotation
        case key = 16
    }

    var byteCount: Int { shape.count + floats.count * 4 + doubles.count * 8 + ints.count * 8 + bytes.count }

    static func encode<T: Encodable>(_ value: T) throws -> SimulationColumns {
        let writer = ColumnWriter()
        try writer.encodeValue(value)
        return writer.columns
    }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let reader = try ColumnReader(self)
        return try reader.decodeValue(type, at: 0)
    }
}

struct ColumnError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

extension SimulationColumns {
    static func appendVarint(_ value: Int, to out: inout [UInt8]) {
        var v = UInt64(value)
        while v >= 0x80 {
            out.append(UInt8(v & 0x7f) | 0x80)
            v >>= 7
        }
        out.append(UInt8(v))
    }

    static func readVarint(_ bytes: [UInt8], _ i: inout Int) throws -> Int {
        var value: UInt64 = 0, shift: UInt64 = 0
        while true {
            guard i < bytes.count, shift < 63 else { throw ColumnError("truncated length in the structure stream") }
            let b = bytes[i]
            i += 1
            value |= UInt64(b & 0x7f) << shift
            if b < 0x80 { break }
            shift += 7
        }
        guard value <= UInt64(Int32.max) else { throw ColumnError("length \(value) is out of range") }
        return Int(value)
    }
}

/// Streams tokens as values encode. A container closes when the value that
/// opened it returns from `encode(to:)`; keyed entries are then put in order.
final class ColumnWriter {
    var columns = SimulationColumns()

    struct Mark {
        var shape, floats, doubles, ints, bytes: Int
    }

    var mark: Mark {
        Mark(shape: columns.shape.count, floats: columns.floats.count, doubles: columns.doubles.count,
             ints: columns.ints.count, bytes: columns.bytes.count)
    }

    func tag(_ t: SimulationColumns.Tag) { columns.shape.append(t.rawValue) }

    func string(_ s: String, tag t: SimulationColumns.Tag) {
        tag(t)
        let utf8 = Array(s.utf8)
        SimulationColumns.appendVarint(utf8.count, to: &columns.shape)
        columns.shape.append(contentsOf: utf8)
    }

    func encodeValue<T: Encodable>(_ value: T) throws {
        // Fast paths for the vectors that make up particle and vertex arrays.
        if let v = value as? V3 {
            tag(.unkeyed)
            columns.shape.append(contentsOf: [SimulationColumns.Tag.float.rawValue, SimulationColumns.Tag.float.rawValue,
                                              SimulationColumns.Tag.float.rawValue])
            columns.floats.append(contentsOf: [v.x.bitPattern, v.y.bitPattern, v.z.bitPattern])
            tag(.unkeyedEnd)
            return
        }
        if let v = value as? D3 {
            tag(.unkeyed)
            columns.shape.append(contentsOf: [SimulationColumns.Tag.double.rawValue, SimulationColumns.Tag.double.rawValue,
                                              SimulationColumns.Tag.double.rawValue])
            columns.doubles.append(contentsOf: [v.x.bitPattern, v.y.bitPattern, v.z.bitPattern])
            tag(.unkeyedEnd)
            return
        }
        if let data = value as? Data {
            tag(.data)
            SimulationColumns.appendVarint(data.count, to: &columns.shape)
            columns.bytes.append(contentsOf: data)
            return
        }
        if value is Quaternion { tag(.rotation) }
        let encoder = ColumnEncoder(self)
        try value.encode(to: encoder)
        encoder.close()
    }
}

final class ColumnEncoder: Encoder {
    let writer: ColumnWriter
    var codingPath: [any CodingKey] = []
    var userInfo: [CodingUserInfoKey: Any] = [:]
    enum Opened { case none, keyed(KeyedBox), unkeyed, single }
    var opened = Opened.none

    init(_ writer: ColumnWriter) { self.writer = writer }

    final class KeyedBox {
        struct Entry { let key: String; let start: ColumnWriter.Mark }
        var entries: [Entry] = []
        var child: ColumnEncoder?
    }

    func close() {
        switch opened {
        case .keyed(let box):
            box.child?.close()
            box.child = nil
            sortEntries(box)
            writer.tag(.keyedEnd)
        case .unkeyed:
            writer.tag(.unkeyedEnd)
        case .none:
            // A value that encodes nothing is an empty keyed container, as in JSON.
            writer.tag(.keyed)
            writer.tag(.keyedEnd)
        case .single: break
        }
        opened = .single
    }

    /// Reorder the entries' tokens and column values into key order.
    private func sortEntries(_ box: KeyedBox) {
        let entries = box.entries
        guard entries.count > 1, zip(entries, entries.dropFirst()).contains(where: { $0.key >= $1.key }) else { return }
        let end = writer.mark
        var c = writer.columns
        let order = entries.indices.sorted { entries[$0].key < entries[$1].key }
        func slice<E>(_ array: [E], _ start: (ColumnWriter.Mark) -> Int, _ stop: Int) -> [E] {
            var out = [E]()
            out.reserveCapacity(stop - start(entries[0].start))
            for i in order {
                let lo = start(entries[i].start), hi = i + 1 < entries.count ? start(entries[i + 1].start) : stop
                out.append(contentsOf: array[lo..<hi])
            }
            return out
        }
        let first = entries[0].start
        c.shape.replaceSubrange(first.shape..<end.shape, with: slice(c.shape, \.shape, end.shape))
        c.floats.replaceSubrange(first.floats..<end.floats, with: slice(c.floats, \.floats, end.floats))
        c.doubles.replaceSubrange(first.doubles..<end.doubles, with: slice(c.doubles, \.doubles, end.doubles))
        c.ints.replaceSubrange(first.ints..<end.ints, with: slice(c.ints, \.ints, end.ints))
        c.bytes.replaceSubrange(first.bytes..<end.bytes, with: slice(c.bytes, \.bytes, end.bytes))
        writer.columns = c
    }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        if case .keyed(let box) = opened { return KeyedEncodingContainer(KeyedColumns<Key>(encoder: self, box: box)) }
        let box = KeyedBox()
        opened = .keyed(box)
        writer.tag(.keyed)
        return KeyedEncodingContainer(KeyedColumns<Key>(encoder: self, box: box))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        if case .unkeyed = opened {} else {
            opened = .unkeyed
            writer.tag(.unkeyed)
        }
        return UnkeyedColumns(encoder: self)
    }

    func singleValueContainer() -> any SingleValueEncodingContainer {
        opened = .single
        return SingleColumn(writer: writer, codingPath: codingPath)
    }
}

struct KeyedColumns<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let encoder: ColumnEncoder
    let box: ColumnEncoder.KeyedBox
    var codingPath: [any CodingKey] { encoder.codingPath }
    var writer: ColumnWriter { encoder.writer }

    private func begin(_ key: Key) {
        box.child?.close()
        box.child = nil
        box.entries.append(.init(key: key.stringValue, start: writer.mark))
        writer.string(key.stringValue, tag: .key)
    }

    mutating func encodeNil(forKey key: Key) throws { begin(key); writer.tag(.null) }
    mutating func encode(_ value: Bool, forKey key: Key) throws { begin(key); writer.tag(value ? .yes : .no) }
    mutating func encode(_ value: String, forKey key: Key) throws { begin(key); writer.string(value, tag: .string) }
    mutating func encode(_ value: Double, forKey key: Key) throws { begin(key); SingleColumn.put(value, writer) }
    mutating func encode(_ value: Float, forKey key: Key) throws { begin(key); SingleColumn.put(value, writer) }
    mutating func encode(_ value: Int, forKey key: Key) throws { begin(key); SingleColumn.put(Int64(value), writer) }
    mutating func encode(_ value: Int8, forKey key: Key) throws { begin(key); SingleColumn.put(Int64(value), writer) }
    mutating func encode(_ value: Int16, forKey key: Key) throws { begin(key); SingleColumn.put(Int64(value), writer) }
    mutating func encode(_ value: Int32, forKey key: Key) throws { begin(key); SingleColumn.put(Int64(value), writer) }
    mutating func encode(_ value: Int64, forKey key: Key) throws { begin(key); SingleColumn.put(value, writer) }
    mutating func encode(_ value: UInt, forKey key: Key) throws { begin(key); SingleColumn.put(UInt64(value), writer) }
    mutating func encode(_ value: UInt8, forKey key: Key) throws { begin(key); SingleColumn.put(UInt64(value), writer) }
    mutating func encode(_ value: UInt16, forKey key: Key) throws { begin(key); SingleColumn.put(UInt64(value), writer) }
    mutating func encode(_ value: UInt32, forKey key: Key) throws { begin(key); SingleColumn.put(UInt64(value), writer) }
    mutating func encode(_ value: UInt64, forKey key: Key) throws { begin(key); SingleColumn.put(value, writer) }
    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws { begin(key); try writer.encodeValue(value) }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type,
                                                        forKey key: Key) -> KeyedEncodingContainer<NestedKey> {
        begin(key)
        let child = ColumnEncoder(writer)
        box.child = child
        return child.container(keyedBy: keyType)
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer {
        begin(key)
        let child = ColumnEncoder(writer)
        box.child = child
        return child.unkeyedContainer()
    }

    mutating func superEncoder() -> any Encoder { superEncoder(forKey: Key(stringValue: "super")!) }
    mutating func superEncoder(forKey key: Key) -> any Encoder {
        begin(key)
        let child = ColumnEncoder(writer)
        box.child = child
        return child
    }
}

struct UnkeyedColumns: UnkeyedEncodingContainer {
    let encoder: ColumnEncoder
    var codingPath: [any CodingKey] { encoder.codingPath }
    var count = 0
    var writer: ColumnWriter { encoder.writer }
    private var child: ColumnEncoder?

    init(encoder: ColumnEncoder) { self.encoder = encoder }

    private mutating func next() {
        child?.close()
        child = nil
        count += 1
    }

    mutating func encodeNil() throws { next(); writer.tag(.null) }
    mutating func encode(_ value: Bool) throws { next(); writer.tag(value ? .yes : .no) }
    mutating func encode(_ value: String) throws { next(); writer.string(value, tag: .string) }
    mutating func encode(_ value: Double) throws { next(); SingleColumn.put(value, writer) }
    mutating func encode(_ value: Float) throws { next(); SingleColumn.put(value, writer) }
    mutating func encode(_ value: Int) throws { next(); SingleColumn.put(Int64(value), writer) }
    mutating func encode(_ value: Int8) throws { next(); SingleColumn.put(Int64(value), writer) }
    mutating func encode(_ value: Int16) throws { next(); SingleColumn.put(Int64(value), writer) }
    mutating func encode(_ value: Int32) throws { next(); SingleColumn.put(Int64(value), writer) }
    mutating func encode(_ value: Int64) throws { next(); SingleColumn.put(value, writer) }
    mutating func encode(_ value: UInt) throws { next(); SingleColumn.put(UInt64(value), writer) }
    mutating func encode(_ value: UInt8) throws { next(); SingleColumn.put(UInt64(value), writer) }
    mutating func encode(_ value: UInt16) throws { next(); SingleColumn.put(UInt64(value), writer) }
    mutating func encode(_ value: UInt32) throws { next(); SingleColumn.put(UInt64(value), writer) }
    mutating func encode(_ value: UInt64) throws { next(); SingleColumn.put(value, writer) }
    mutating func encode<T: Encodable>(_ value: T) throws { next(); try writer.encodeValue(value) }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type) -> KeyedEncodingContainer<NestedKey> {
        next()
        let c = ColumnEncoder(writer)
        child = c
        return c.container(keyedBy: keyType)
    }

    mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer {
        next()
        let c = ColumnEncoder(writer)
        child = c
        return c.unkeyedContainer()
    }

    mutating func superEncoder() -> any Encoder {
        next()
        let c = ColumnEncoder(writer)
        child = c
        return c
    }
}

struct SingleColumn: SingleValueEncodingContainer {
    let writer: ColumnWriter
    var codingPath: [any CodingKey]

    static func put(_ v: Float, _ w: ColumnWriter) { w.tag(.float); w.columns.floats.append(v.bitPattern) }
    static func put(_ v: Double, _ w: ColumnWriter) { w.tag(.double); w.columns.doubles.append(v.bitPattern) }
    static func put(_ v: Int64, _ w: ColumnWriter) { w.tag(.int); w.columns.ints.append(UInt64(bitPattern: v)) }
    static func put(_ v: UInt64, _ w: ColumnWriter) { w.tag(.uint); w.columns.ints.append(v) }

    mutating func encodeNil() throws { writer.tag(.null) }
    mutating func encode(_ value: Bool) throws { writer.tag(value ? .yes : .no) }
    mutating func encode(_ value: String) throws { writer.string(value, tag: .string) }
    mutating func encode(_ value: Double) throws { Self.put(value, writer) }
    mutating func encode(_ value: Float) throws { Self.put(value, writer) }
    mutating func encode(_ value: Int) throws { Self.put(Int64(value), writer) }
    mutating func encode(_ value: Int8) throws { Self.put(Int64(value), writer) }
    mutating func encode(_ value: Int16) throws { Self.put(Int64(value), writer) }
    mutating func encode(_ value: Int32) throws { Self.put(Int64(value), writer) }
    mutating func encode(_ value: Int64) throws { Self.put(value, writer) }
    mutating func encode(_ value: UInt) throws { Self.put(UInt64(value), writer) }
    mutating func encode(_ value: UInt8) throws { Self.put(UInt64(value), writer) }
    mutating func encode(_ value: UInt16) throws { Self.put(UInt64(value), writer) }
    mutating func encode(_ value: UInt32) throws { Self.put(UInt64(value), writer) }
    mutating func encode(_ value: UInt64) throws { Self.put(value, writer) }
    mutating func encode<T: Encodable>(_ value: T) throws { try writer.encodeValue(value) }
}
