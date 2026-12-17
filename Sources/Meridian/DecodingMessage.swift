import Foundation

extension DecodingError {
    /// `path: what was expected`, naming the field of a request that holds a value of the wrong type.
    public var fieldMessage: String {
        func place(_ context: Context, _ key: (any CodingKey)? = nil) -> String {
            Self.path(context.codingPath + (key.map { [$0] } ?? []))
        }
        switch self {
        case .typeMismatch(let type, let context):
            let found = context.debugDescription.range(of: "but found ").map {
                ", found " + context.debugDescription[$0.upperBound...].replacingOccurrences(of: " instead.", with: "")
            } ?? ""
            return "\(place(context)): expected \(Self.expected(type))\(found)"
        case .valueNotFound(let type, let context): return "\(place(context)): expected \(Self.expected(type)), found null"
        case .keyNotFound(let key, let context): return "\(place(context, key)): required"
        case .dataCorrupted(let context): return "\(place(context)): \(context.debugDescription)"
        @unknown default: return "\(self)"
        }
    }

    /// A coding path as `items[0].width`.
    public static func path(_ keys: [any CodingKey]) -> String {
        let text = keys.reduce("") { text, key in
            key.intValue.map { "\(text)[\($0)]" } ?? (text.isEmpty ? key.stringValue : "\(text).\(key.stringValue)")
        }
        return text.isEmpty ? "the value" : text
    }

    static func expected(_ type: Any.Type) -> String {
        if type is any BinaryInteger.Type { return "a whole number" }
        if type is any BinaryFloatingPoint.Type { return "a number" }
        if type == String.self { return "a string" }
        if type == Bool.self { return "true or false" }
        if type == [Any].self { return "an array" }
        if type == [String: Any].self { return "an object" }
        return "\(type)"
    }
}
