import Foundation
import Meridian

extension Catalog {
    /// The fields `previewAsset` takes for modeling views and sheets of views.
    static let modelingPreviewFields: [String: String] = [
        "shading": "scene (default), clay, matcap, normals or uvCheck. All but scene replace the material and the lights.",
        "matcap": "look for shading matcap: clay (default), redWax, pearl, darkMetal, chrome or zebra. Giving it chooses shading matcap.",
        "cavity": "0...2, default 0. Darkens creases and lightens ridges.",
        "wireframe": "true draws polygon edges over the surface, hidden lines removed",
        "flat": "true shades each facet by its own plane",
        "views": "several pictures in one image, each named on it: any of front, back, left, right, top, bottom, threeQuarter. Replaces yaw and pitch.",
        "grid": "true rules each picture in tenths, numbered 1 to 9 along the top and left",
    ]

    static func modelingPreviewParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard operation == "previewAsset" else { return nil }
        func choices(_ values: [String]) -> [String: JSON] { ["type": .string("string"), "enum": .array(values.map(JSON.string))] }
        var shape: [String: JSON]
        switch name {
        case "shading": shape = choices(ModelingShading.allCases.map(\.rawValue))
        case "matcap": shape = choices(Matcap.allCases.map(\.rawValue))
        case "cavity":
            shape = ["type": .string("number"), "minimum": .real(Double(ModelingView.cavityRange.lowerBound)),
                     "maximum": .real(Double(ModelingView.cavityRange.upperBound))]
        case "wireframe", "flat", "grid": shape = ["type": .string("boolean")]
        case "clamp":
            shape = ["type": .string("number"), "exclusiveMinimum": .integer(0), "maximum": .integer(65504)]
        case "views":
            shape = ["type": .string("array"), "items": .object(choices(InspectionSide.allCases.map(\.rawValue))),
                     "minItems": .integer(1), "maxItems": .integer(InspectionSide.allCases.count), "uniqueItems": .bool(true)]
        default: return nil
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}

extension Arguments {
    private func choice<T: RawRepresentable & CaseIterable>(_ key: String) throws -> T? where T.RawValue == String {
        guard fields[key] != nil else { return nil }
        let name = try string(key)
        guard let value = T(rawValue: name) else {
            throw Fault("Unknown \(key) \(name): \(key) must be one of \(T.allCases.map(\.rawValue).joined(separator: ", ")), not \(name)")
        }
        return value
    }

    /// The modeling view a preview asks for. With no field it is the plain scene view.
    func modelingView() throws -> ModelingView {
        let shading: ModelingShading? = try choice("shading"), matcap: Matcap? = try choice("matcap")
        if let shading, matcap != nil, shading != .matcap {
            throw Fault("matcap chooses the look of shading matcap; leave it out with shading \(shading.rawValue)")
        }
        let view = ModelingView(shading: shading ?? (matcap == nil ? .scene : .matcap), matcap: matcap ?? .clay,
                                cavity: try float("cavity", default: 0), wireframe: try bool("wireframe", default: false),
                                flat: try bool("flat", default: false))
        do { try view.validate() } catch let error as ModelingError { throw Fault(error.description) }
        return view
    }

    /// The sides a sheet of views shows, or nil for one picture from `yaw` and `pitch`.
    func sides() throws -> [InspectionSide]? {
        guard fields["views"] != nil else { return nil }
        let all = InspectionSide.allCases.map(\.rawValue).joined(separator: ", ")
        let sides = try array("views").map { item -> InspectionSide in
            guard case .string(let name) = item else {
                throw Fault("views takes any of \(all)")
            }
            guard let side = InspectionSide(rawValue: name) else {
                throw Fault("Unknown view \(name): views takes any of \(all)")
            }
            return side
        }
        guard !sides.isEmpty, Set(sides).count == sides.count else { throw Fault("views names 1...\(InspectionSide.allCases.count) sides once each: \(all)") }
        guard fields["yaw"] == nil, fields["pitch"] == nil else {
            throw Fault("views chooses where each picture looks from; leave out yaw and pitch")
        }
        return sides
    }
}
