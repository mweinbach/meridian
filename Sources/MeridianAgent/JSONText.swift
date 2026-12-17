import Foundation

/// Edits a member out of a JSON settings file in place. Comments, trailing
/// commas, key order and spacing elsewhere stay as the user wrote them.
struct JSONText {
    private let bytes: [UInt8]

    init(_ text: String) { bytes = Array(text.utf8) }

    private struct Member {
        var key: String
        var start, value, end: Int
        /// Index of the comma after the value, if there is one.
        var comma: Int?
    }

    /// The text of the value at a path of object keys.
    func value(at path: [String]) -> String? {
        guard let (members, i) = locate(path) else { return nil }
        return String(decoding: bytes[members[i].value..<members[i].end], as: UTF8.self)
    }

    /// The document without the member at the path, or nil if it has none.
    func removing(_ path: [String]) -> String? {
        guard let (members, i) = locate(path) else { return nil }
        let member = members[i]
        let end = member.comma.map { $0 + 1 } ?? member.end
        // Take the spacing before the member, but leave comments: they may be
        // about its neighbours. A line comment also needs its newline kept.
        var start = member.start
        while start > 0, bytes[start - 1] <= 0x20, bytes[start - 1] != 0x0A { start -= 1 }
        if start > 0, bytes[start - 1] == 0x0A, end < bytes.count, bytes[end] == 0x0A || bytes[end] == 0x0D {
            start -= 1
            if start > 0, bytes[start - 1] == 0x0D { start -= 1 }
        }
        var left = Array(bytes[..<start]) + bytes[end...]
        // Without a comma this was the last member, so the one before loses its comma.
        if member.comma == nil, i > 0 { left.remove(at: members[i - 1].comma!) }
        return String(decoding: left, as: UTF8.self)
    }

    private func locate(_ path: [String]) -> ([Member], Int)? {
        var at = skip(0)
        var found: ([Member], Int)?
        for key in path {
            guard let members = members(at), let i = members.firstIndex(where: { $0.key == key }) else { return nil }
            found = (members, i)
            at = members[i].value
        }
        return found
    }

    /// Skips whitespace and comments.
    private func skip(_ start: Int) -> Int {
        var i = start
        while i < bytes.count {
            if bytes[i] <= 0x20 { i += 1 }
            else if bytes[i...].starts(with: Array("//".utf8)) { while i < bytes.count && bytes[i] != 0x0A { i += 1 } }
            else if bytes[i...].starts(with: Array("/*".utf8)) {
                i += 2
                while i < bytes.count && !bytes[i...].starts(with: Array("*/".utf8)) { i += 1 }
                i = min(bytes.count, i + 2)
            } else { break }
        }
        return i
    }

    private func string(_ start: Int) -> Int? {
        guard start < bytes.count, bytes[start] == UInt8(ascii: "\"") else { return nil }
        var i = start + 1
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "\\") { i += 2; continue }
            if bytes[i] == UInt8(ascii: "\"") { return i + 1 }
            i += 1
        }
        return nil
    }

    private func end(_ start: Int) -> Int? {
        guard start < bytes.count else { return nil }
        if bytes[start] == UInt8(ascii: "\"") { return string(start) }
        guard bytes[start] == UInt8(ascii: "{") || bytes[start] == UInt8(ascii: "[") else {
            var i = start
            while i < bytes.count, bytes[i] > 0x20, !Array(",]}/".utf8).contains(bytes[i]) { i += 1 }
            return i > start ? i : nil
        }
        var depth = 0, i = start
        while i < bytes.count {
            switch bytes[i] {
            case UInt8(ascii: "\""):
                guard let next = string(i) else { return nil }
                i = next
                continue
            case UInt8(ascii: "/"):
                let next = skip(i)
                guard next > i else { return nil }
                i = next
                continue
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                if depth == 0 { return i + 1 }
            default: break
            }
            i += 1
        }
        return nil
    }

    private func members(_ start: Int) -> [Member]? {
        guard start < bytes.count, bytes[start] == UInt8(ascii: "{") else { return nil }
        var result: [Member] = []
        var i = skip(start + 1)
        while i < bytes.count, bytes[i] != UInt8(ascii: "}") {
            guard let keyEnd = string(i),
                  let key = try? JSONDecoder().decode(String.self, from: Data(bytes[i..<keyEnd])) else { return nil }
            let colon = skip(keyEnd)
            guard colon < bytes.count, bytes[colon] == UInt8(ascii: ":") else { return nil }
            let value = skip(colon + 1)
            guard let end = end(value) else { return nil }
            var member = Member(key: key, start: i, value: value, end: end)
            i = skip(end)
            if i < bytes.count, bytes[i] == UInt8(ascii: ",") {
                member.comma = i
                i = skip(i + 1)
            } else if i >= bytes.count || bytes[i] != UInt8(ascii: "}") { return nil }
            result.append(member)
        }
        return i < bytes.count ? result : nil
    }
}
