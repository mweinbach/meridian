import Foundation
import Meridian

/// Shared contact-sheet and picture-coordinate resolution across sculpt and paint
/// operations. Preserves every existing form while offering explicit `uv`
/// (normalized `0...1` of one picture) and `imagePixels` (whole-image `[x, y]`).
extension AgentSession {
    /// Decode `sheet` from either a `PreviewPicture` array or `{pictures, picture}`.
    func decodePictureSheet(_ sheet: JSON, picture: JSON?, at place: String) throws -> (pictures: [PreviewPicture], name: String?) {
        var list = sheet
        var name: String?
        if let picture {
            guard case .string(let named) = picture else { throw Fault("\(place): picture must name a picture of the sheet") }
            name = named
        }
        if case .object(var fields) = sheet {
            guard let pictures = fields.removeValue(forKey: "pictures") else { throw Fault("\(place): sheet needs pictures") }
            if let named = fields.removeValue(forKey: "picture") {
                guard case .string(let text) = named else { throw Fault("\(place): sheet.picture must be a name") }
                name = name ?? text
            }
            guard fields.isEmpty else { throw Fault("\(place): sheet takes pictures and picture") }
            list = pictures
        }
        let pictures = try decodeSculpt([PreviewPicture].self, list, at: place + " sheet")
        return (pictures, name)
    }

    /// Resolve a picture-coordinate list (`uv`, `imagePixels`, or existing `pixels`)
    /// into normalized `[u, v]` in `0...1` and its `InspectionView`.
    /// When a contact sheet is supplied, `pixels` and `imagePixels` are whole-image `[x, y]`
    /// coordinates; without a sheet, `pixels` retains its normalized `[u, v]` meaning and
    /// `imagePixels` gives `[x, y]` within `view.width × view.height`.
    func resolvePictureCoordinates(
        uv: [V2]?,
        imagePixels: [V2]?,
        pixels: [V2]?,
        sheet: JSON?,
        picture: JSON?,
        view: JSON?,
        preview: JSON?,
        defaultView: InspectionView? = nil,
        defaultSheet: [PreviewPicture]? = nil,
        namedPicture: ((String) throws -> (view: InspectionView, picture: PreviewPicture?))? = nil,
        at place: String
    ) throws -> (uvs: [V2], view: InspectionView) {
        let count = (uv != nil ? 1 : 0) + (imagePixels != nil ? 1 : 0) + (pixels != nil ? 1 : 0)
        guard count == 1 else { throw Fault("\(place): pass exactly one of: \(BrushPath.acceptedForms)") }
        guard !(view != nil && sheet != nil) else { throw Fault("\(place): give view or sheet, not both") }
        let coords = uv ?? imagePixels ?? pixels!
        guard !coords.isEmpty else { throw Fault("\(place): picture coordinates must not be empty") }
        guard coords.count <= 4096 else { throw Fault("\(place): at most 4096 picture coordinates are allowed") }
        if let uv, !uv.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 16 && abs($0.y) <= 16 }) {
            throw Fault("\(place): uv coordinates must be finite and within ±16 (0...1 inside the picture)")
        }
        if let imagePixels, !imagePixels.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 131_072 && abs($0.y) <= 131_072 }) {
            throw Fault("\(place): imagePixels must be finite pixel coordinates within ±131072")
        }

        func mapSheet(_ pictures: [PreviewPicture], named: String?) throws -> (uvs: [V2], view: InspectionView) {
            let chosen: PreviewPicture
            do {
                if let uv {
                    chosen = try PreviewPicture.resolve(in: pictures, named: named, at: place)
                    try chosen.view.validate()
                    return (uv, chosen.view)
                }
                guard coords.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 131_072 && abs($0.y) <= 131_072 }) else {
                    throw Fault("\(place): pixels with sheet must be finite pixel coordinates within ±131072")
                }
                chosen = try PreviewPicture.resolve(in: pictures, named: named, containing: coords[0], at: place)
                try chosen.view.validate()
                return (coords.map { chosen.place(ofPixel: $0) }, chosen.view)
            } catch let error as ModelingError { throw Fault(error.description) }
        }

        if let sheet {
            let (pictures, sheetName) = try decodePictureSheet(sheet, picture: picture, at: place)
            var named = sheetName
            if let preview {
                guard case .string(let previewName) = preview else {
                    throw Fault("\(place): preview must name a picture, such as front")
                }
                guard named == nil else { throw Fault("\(place): give picture or preview, not both") }
                named = previewName
            }
            return try mapSheet(pictures, named: named)
        }
        guard picture == nil else { throw Fault("\(place): picture goes with sheet") }

        if let pixels, !pixels.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 16 && abs($0.y) <= 16 }) {
            throw Fault("\(place): pixels with view or preview takes normalized [u, v] in 0...1 (within ±16); for image pixels [x, y] pass imagePixels (or pixels with sheet), and for normalized coordinates pass uv")
        }

        func resolveNamed(_ name: String) throws -> (uvs: [V2], view: InspectionView) {
            guard let namedPicture else { throw Fault("\(place): view must be an InspectionView object") }
            let resolved = try namedPicture(name)
            do { try resolved.view.validate() } catch let error as ModelingError { throw Fault("\(place): \(error.description)") }
            if let imagePixels {
                if let pic = resolved.picture {
                    do { try pic.validateRect(at: place) } catch let error as ModelingError { throw Fault(error.description) }
                    return (imagePixels.map { pic.place(ofPixel: $0) }, resolved.view)
                }
                return (imagePixels.map { resolved.view.place(ofPixel: $0) }, resolved.view)
            }
            return (coords, resolved.view)
        }

        if let view {
            switch view {
            case .object:
                guard preview == nil else { throw Fault("\(place): give view or preview, not both") }
                let decoded = try decodeSculpt(InspectionView.self, view, at: place + ".view")
                do { try decoded.validate() } catch let error as ModelingError { throw Fault("\(place): \(error.description)") }
                if let imagePixels { return (imagePixels.map { decoded.place(ofPixel: $0) }, decoded) }
                return (coords, decoded)
            case .string(let name):
                guard preview == nil else { throw Fault("\(place): give view or preview, not both") }
                return try resolveNamed(name)
            default:
                throw Fault("\(place): view must be an InspectionView object or a picture name")
            }
        }
        if let preview {
            guard case .string(let name) = preview else { throw Fault("\(place): preview must name a picture, such as front") }
            return try resolveNamed(name)
        }
        if let defaultView {
            if let imagePixels { return (imagePixels.map { defaultView.place(ofPixel: $0) }, defaultView) }
            return (coords, defaultView)
        }
        if imagePixels != nil, let defaultSheet, !defaultSheet.isEmpty {
            return try mapSheet(defaultSheet, named: nil)
        }
        throw Fault("\(place): needs its view, preview, or sheet (accepted forms: \(BrushPath.acceptedForms))")
    }

    /// Look up a named sculpt picture (preserving its sheet `rect` when it came from the last preview).
    func sculptNamedPicture(_ name: String, for sculptName: String, sculpt: Sculpt) throws -> (view: InspectionView, picture: PreviewPicture?) {
        if let picture = sculptDesk.pictures[sculptName]?.first(where: { $0.name == name }) {
            return (picture.view, picture)
        }
        return (try sculptView(named: name, for: sculptName, sculpt: sculpt), nil)
    }

    /// Decode a JSON array of `[x, y]` 2D vectors.
    func decodeVector2Array(_ value: JSON?, at place: String) throws -> [V2]? {
        guard let value else { return nil }
        guard case .array(let list) = value else { throw Fault("\(place) must be an array of [x, y] pairs") }
        return try list.enumerated().map { try $1.vector("\(place)[\($0)]") }
    }
}
