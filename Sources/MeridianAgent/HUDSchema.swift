import Meridian

extension MCPServer {
    var hudSchema: [String: JSON] {
        func named<T: RawRepresentable & CaseIterable>(_ t: T.Type) -> JSON where T.RawValue == String {
            .object(["type": .string("string"), "enum": .array(t.allCases.map { .string($0.rawValue) })])
        }
        func object(_ required: [String], _ fields: [String: JSON]) -> JSON {
            .object(["type": .string("object"), "required": .array(required.map(JSON.string)),
                     "properties": .object(fields), "additionalProperties": .bool(false)])
        }
        func vector(_ n: Int, low: Double, high: Double) -> JSON {
            let value: JSON = .object(["type": .string("number"), "minimum": .real(low), "maximum": .real(high)])
            return .object(["type": .string("array"), "items": value, "minItems": .integer(n), "maxItems": .integer(n)])
        }
        let string = JSON.object(["type": .string("string")])
        let option = object(["title", "action"], ["title": string, "action": named(HUDChoice.Action.self)])
        let widget = object(["id", "kind", "size"], [
            "id": string, "kind": named(HUDWidget.Kind.self), "anchor": named(HUDAnchor.self),
            "offset": vector(2, low: -4096, high: 4096), "size": vector(2, low: 12, high: 4096),
            "color": vector(4, low: 0, high: 1), "text": string, "texture": string,
            "visibility": named(HUDVisibility.self), "binding": named(HUDBinding.self),
            "choices": .object(["type": .string("array"), "items": option, "maxItems": .integer(8)])
        ])
        let fields: [String: JSON] = [
            "margin": .object(["type": .string("number"), "minimum": .integer(0), "maximum": .integer(128)]),
            "scale": .object(["type": .string("number"), "minimum": .real(0.5), "maximum": .integer(2)]),
            "widgets": .object(["type": .string("array"), "items": widget, "minItems": .integer(1), "maxItems": .integer(64)])
        ]
        return ["type": .array([.string("object"), .string("null")]), "properties": .object(fields),
                "required": .array([.string("widgets")]), "additionalProperties": .bool(false)]
    }
}
