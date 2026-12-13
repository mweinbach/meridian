import Foundation

/// Reads columns back into Codable values. The structure stream is parsed
/// and checked once: every container is balanced, every scalar has a value
/// in its column and no column has values left over. Damage therefore fails
/// here with an error rather than later as an out-of-range read.
final class ColumnReader {
    struct Token {
        var tag: UInt8
        /// Column index, string offset or matching end token, by tag.
        var a: Int32 = 0
        /// String or data length.
        var b: Int32 = 0
    }

    let columns: SimulationColumns
    private(set) var tokens: [Token] = []

    init(_ columns: SimulationColumns) throws {
        self.columns = columns
        let shape = columns.shape
        tokens.reserveCapacity(shape.count / 2)
        var i = 0
        var counts = (floats: 0, doubles: 0, ints: 0, bytes: 0)
        var stack: [(index: Int, tag: UInt8)] = []
        typealias Tag = SimulationColumns.Tag
        while i < shape.count {
            guard let tag = Tag(rawValue: shape[i]) else { throw ColumnError("unknown structure tag \(shape[i])") }
            i += 1
            var token = Token(tag: tag.rawValue)
            switch tag {
            case .keyed, .unkeyed:
                guard stack.count < 512 else { throw ColumnError("values are nested too deeply") }
                stack.append((tokens.count, tag.rawValue))
            case .keyedEnd, .unkeyedEnd:
                let open = tag == .keyedEnd ? Tag.keyed.rawValue : Tag.unkeyed.rawValue
                guard let top = stack.popLast(), top.tag == open else { throw ColumnError("unbalanced container") }
                tokens[top.index].a = Int32(tokens.count)
            case .string, .key:
                let n = try SimulationColumns.readVarint(shape, &i)
                guard n <= shape.count - i else { throw ColumnError("string runs past the structure stream") }
                token.a = Int32(i)
                token.b = Int32(n)
                i += n
            case .float:
                token.a = Int32(counts.floats)
                counts.floats += 1
            case .double:
                token.a = Int32(counts.doubles)
                counts.doubles += 1
            case .int, .uint:
                token.a = Int32(counts.ints)
                counts.ints += 1
            case .data:
                let n = try SimulationColumns.readVarint(shape, &i)
                guard n <= columns.bytes.count - counts.bytes else { throw ColumnError("data runs past its column") }
                token.a = Int32(counts.bytes)
                token.b = Int32(n)
                counts.bytes += n
            case .null, .no, .yes, .rotation: break
            }
            guard counts.floats <= columns.floats.count, counts.doubles <= columns.doubles.count,
                  counts.ints <= columns.ints.count else { throw ColumnError("a column is shorter than its structure") }
            tokens.append(token)
        }
        guard stack.isEmpty, !tokens.isEmpty else { throw ColumnError("the structure stream ends inside a container") }
        guard counts == (columns.floats.count, columns.doubles.count, columns.ints.count, columns.bytes.count)
        else { throw ColumnError("a column has values its structure does not use") }
    }

    func tag(_ i: Int) -> SimulationColumns.Tag { SimulationColumns.Tag(rawValue: tokens[i].tag)! }

    /// The index after the value that starts at `i`.
    func skip(_ i: Int) throws -> Int {
        guard i < tokens.count else { throw ColumnError("value missing at the end of the stream") }
        switch tag(i) {
        case .rotation: return try skip(i + 1)
        case .keyed, .unkeyed: return Int(tokens[i].a) + 1
        case .keyedEnd, .unkeyedEnd, .key: throw ColumnError("expected a value")
        default: return i + 1
        }
    }

    func string(_ i: Int) -> String {
        let t = tokens[i]
        return String(decoding: columns.shape[Int(t.a)..<Int(t.a + t.b)], as: UTF8.self)
    }

    func value(_ i: Int) -> Int { tokens[i].tag == SimulationColumns.Tag.rotation.rawValue ? i + 1 : i }

    func decodeValue<T: Decodable>(_ type: T.Type, at index: Int) throws -> T {
        let i = value(index)
        guard i < tokens.count else { throw ColumnError("value missing") }
        if T.self == V3.self {
            guard tag(i) == .unkeyed, Int(tokens[i].a) == i + 4, (1...3).allSatisfy({ tag(i + $0) == .float })
            else { throw ColumnError("expected three floats") }
            let f = columns.floats, k = Int(tokens[i + 1].a)
            return V3(Float(bitPattern: f[k]), Float(bitPattern: f[k + 1]), Float(bitPattern: f[k + 2])) as! T
        }
        if T.self == D3.self {
            guard tag(i) == .unkeyed, Int(tokens[i].a) == i + 4, (1...3).allSatisfy({ tag(i + $0) == .double })
            else { throw ColumnError("expected three doubles") }
            let d = columns.doubles, k = Int(tokens[i + 1].a)
            return D3(Double(bitPattern: d[k]), Double(bitPattern: d[k + 1]), Double(bitPattern: d[k + 2])) as! T
        }
        if T.self == Data.self {
            guard tag(i) == .data else { throw ColumnError("expected data") }
            let t = tokens[i]
            return Data(columns.bytes[Int(t.a)..<Int(t.a + t.b)]) as! T
        }
        return try T(from: ColumnDecoder(self, index: i))
    }

    func float(_ i: Int) throws -> Float {
        guard tag(i) == .float else { throw ColumnError("expected a float") }
        return Float(bitPattern: columns.floats[Int(tokens[i].a)])
    }

    func double(_ i: Int) throws -> Double {
        guard tag(i) == .double else { throw ColumnError("expected a double") }
        return Double(bitPattern: columns.doubles[Int(tokens[i].a)])
    }

    func integer<I: FixedWidthInteger>(_ i: Int, as type: I.Type) throws -> I {
        let bits = tag(i) == .int || tag(i) == .uint ? columns.ints[Int(tokens[i].a)] : nil
        guard let bits else { throw ColumnError("expected an integer") }
        let value: I? = tag(i) == .int ? I(exactly: Int64(bitPattern: bits)) : I(exactly: bits)
        guard let value else { throw ColumnError("integer \(bits) does not fit \(I.self)") }
        return value
    }

    func bool(_ i: Int) throws -> Bool {
        switch tag(i) {
        case .yes: return true
        case .no: return false
        default: throw ColumnError("expected a boolean")
        }
    }

    func text(_ i: Int) throws -> String {
        guard tag(i) == .string else { throw ColumnError("expected a string") }
        return string(i)
    }
}

struct ColumnDecoder: Decoder {
    let reader: ColumnReader
    let index: Int
    var codingPath: [any CodingKey] = []
    var userInfo: [CodingUserInfoKey: Any] = [:]

    init(_ reader: ColumnReader, index: Int) {
        self.reader = reader
        self.index = index
    }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        guard reader.tag(index) == .keyed else { throw ColumnError("expected a keyed container") }
        var entries: [String: Int] = [:]
        var j = index + 1
        let end = Int(reader.tokens[index].a)
        while j < end {
            guard reader.tag(j) == .key else { throw ColumnError("expected a key") }
            entries[reader.string(j)] = j + 1
            j = try reader.skip(j + 1)
        }
        guard j == end else { throw ColumnError("keyed container overruns its end") }
        return KeyedDecodingContainer(KeyedColumnReader<Key>(reader: reader, entries: entries))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        guard reader.tag(index) == .unkeyed else { throw ColumnError("expected an unkeyed container") }
        return try UnkeyedColumnReader(reader: reader, start: index)
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer { SingleColumnReader(reader: reader, index: index) }
}

struct KeyedColumnReader<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let reader: ColumnReader
    let entries: [String: Int]
    var codingPath: [any CodingKey] { [] }
    var allKeys: [Key] { entries.keys.sorted().compactMap { Key(stringValue: $0) } }

    func contains(_ key: Key) -> Bool { entries[key.stringValue] != nil }

    private func at(_ key: Key) throws -> Int {
        guard let i = entries[key.stringValue] else { throw ColumnError("no value for \(key.stringValue)") }
        return i
    }

    func decodeNil(forKey key: Key) throws -> Bool { try reader.tag(at(key)) == .null }
    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool { try reader.bool(at(key)) }
    func decode(_ type: String.Type, forKey key: Key) throws -> String { try reader.text(at(key)) }
    func decode(_ type: Double.Type, forKey key: Key) throws -> Double { try reader.double(at(key)) }
    func decode(_ type: Float.Type, forKey key: Key) throws -> Float { try reader.float(at(key)) }
    func decode(_ type: Int.Type, forKey key: Key) throws -> Int { try reader.integer(at(key), as: type) }
    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { try reader.integer(at(key), as: type) }
    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { try reader.integer(at(key), as: type) }
    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { try reader.integer(at(key), as: type) }
    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try reader.integer(at(key), as: type) }
    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { try reader.integer(at(key), as: type) }
    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { try reader.integer(at(key), as: type) }
    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { try reader.integer(at(key), as: type) }
    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { try reader.integer(at(key), as: type) }
    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { try reader.integer(at(key), as: type) }
    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T { try reader.decodeValue(type, at: at(key)) }

    func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type, forKey key: Key) throws -> KeyedDecodingContainer<NestedKey> {
        try ColumnDecoder(reader, index: reader.value(at(key))).container(keyedBy: type)
    }
    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
        try ColumnDecoder(reader, index: reader.value(at(key))).unkeyedContainer()
    }
    func superDecoder() throws -> any Decoder { try superDecoder(forKey: Key(stringValue: "super")!) }
    func superDecoder(forKey key: Key) throws -> any Decoder { try ColumnDecoder(reader, index: reader.value(at(key))) }
}

struct UnkeyedColumnReader: UnkeyedDecodingContainer {
    let reader: ColumnReader
    let end: Int
    var cursor: Int
    var codingPath: [any CodingKey] { [] }
    var count: Int?
    var currentIndex = 0

    init(reader: ColumnReader, start: Int) throws {
        self.reader = reader
        end = Int(reader.tokens[start].a)
        cursor = start + 1
        var n = 0, j = cursor
        while j < end {
            j = try reader.skip(j)
            n += 1
        }
        guard j == end else { throw ColumnError("unkeyed container overruns its end") }
        count = n
    }

    var isAtEnd: Bool { cursor >= end }

    private mutating func next() throws -> Int {
        guard cursor < end else { throw ColumnError("no more values in an unkeyed container") }
        let i = cursor
        cursor = try reader.skip(i)
        currentIndex += 1
        return i
    }

    mutating func decodeNil() throws -> Bool {
        guard cursor < end else { throw ColumnError("no more values in an unkeyed container") }
        if reader.tag(cursor) == .null {
            cursor += 1
            currentIndex += 1
            return true
        }
        return false
    }
    mutating func decode(_ type: Bool.Type) throws -> Bool { try reader.bool(next()) }
    mutating func decode(_ type: String.Type) throws -> String { try reader.text(next()) }
    mutating func decode(_ type: Double.Type) throws -> Double { try reader.double(next()) }
    mutating func decode(_ type: Float.Type) throws -> Float { try reader.float(next()) }
    mutating func decode(_ type: Int.Type) throws -> Int { try reader.integer(next(), as: type) }
    mutating func decode(_ type: Int8.Type) throws -> Int8 { try reader.integer(next(), as: type) }
    mutating func decode(_ type: Int16.Type) throws -> Int16 { try reader.integer(next(), as: type) }
    mutating func decode(_ type: Int32.Type) throws -> Int32 { try reader.integer(next(), as: type) }
    mutating func decode(_ type: Int64.Type) throws -> Int64 { try reader.integer(next(), as: type) }
    mutating func decode(_ type: UInt.Type) throws -> UInt { try reader.integer(next(), as: type) }
    mutating func decode(_ type: UInt8.Type) throws -> UInt8 { try reader.integer(next(), as: type) }
    mutating func decode(_ type: UInt16.Type) throws -> UInt16 { try reader.integer(next(), as: type) }
    mutating func decode(_ type: UInt32.Type) throws -> UInt32 { try reader.integer(next(), as: type) }
    mutating func decode(_ type: UInt64.Type) throws -> UInt64 { try reader.integer(next(), as: type) }
    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T { try reader.decodeValue(type, at: next()) }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type) throws -> KeyedDecodingContainer<NestedKey> {
        try ColumnDecoder(reader, index: reader.value(next())).container(keyedBy: type)
    }
    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
        try ColumnDecoder(reader, index: reader.value(next())).unkeyedContainer()
    }
    mutating func superDecoder() throws -> any Decoder { try ColumnDecoder(reader, index: reader.value(next())) }
}

struct SingleColumnReader: SingleValueDecodingContainer {
    let reader: ColumnReader
    let index: Int
    var codingPath: [any CodingKey] { [] }

    func decodeNil() -> Bool { reader.tag(index) == .null }
    func decode(_ type: Bool.Type) throws -> Bool { try reader.bool(index) }
    func decode(_ type: String.Type) throws -> String { try reader.text(index) }
    func decode(_ type: Double.Type) throws -> Double { try reader.double(index) }
    func decode(_ type: Float.Type) throws -> Float { try reader.float(index) }
    func decode(_ type: Int.Type) throws -> Int { try reader.integer(index, as: type) }
    func decode(_ type: Int8.Type) throws -> Int8 { try reader.integer(index, as: type) }
    func decode(_ type: Int16.Type) throws -> Int16 { try reader.integer(index, as: type) }
    func decode(_ type: Int32.Type) throws -> Int32 { try reader.integer(index, as: type) }
    func decode(_ type: Int64.Type) throws -> Int64 { try reader.integer(index, as: type) }
    func decode(_ type: UInt.Type) throws -> UInt { try reader.integer(index, as: type) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try reader.integer(index, as: type) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try reader.integer(index, as: type) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try reader.integer(index, as: type) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try reader.integer(index, as: type) }
    func decode<T: Decodable>(_ type: T.Type) throws -> T { try reader.decodeValue(type, at: index) }
}
