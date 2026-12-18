import Foundation
import Meridian

extension Catalog {
    /// The `preview` object every sculpt operation takes.
    static let sculptPreview = Operation("A picture of the sculpt as the operation leaves it.", [
        "views": "several pictures in one image, each named on it: any of front, back, left, right, top, bottom, threeQuarter, each framed on the whole sculpt. Replaces yaw and pitch.",
        "yaw": "heading of a single picture, radians within ±6.28, default 0.26", "pitch": "tilt of a single picture, radians within ±1.55, default -0.065; above 0 looks up from below, under 0 down from above",
        "target": "point at the middle of every picture: [x,y,z], a landmark name or {pixel, preview}. Default the centre of the bounds",
        "zoom": "0.25...50, default 1, which shows the whole sculpt. Above 1 looks closer at target: with target a landmark and zoom 3, a close-up of it",
        "width": "image pixels, 64...4096, default 768", "height": "default width",
        "shading": "clay (default), matcap, normals, uvCheck or scene",
        "matcap": "look for shading matcap: clay, redWax, pearl, darkMetal, chrome or zebra. Giving it chooses shading matcap.",
        "cavity": "0...2, default 0.5. Darkens creases and lightens ridges.",
        "wireframe": "true draws polygon edges over the surface", "flat": "true shades each facet by its own plane",
        "grid": "true rules each picture in tenths, numbered 1 to 9 along the top and left: read a place as [column, row] tenths and give it as pixels [0.x, 0.y]",
        "difference": "true tints where the surface moved since the call began: orange out, blue in, full strength at the largest move",
        "show": "mask darkens held vertices, groups colours each face group. Not with difference",
        "landmarks": "false leaves the landmarks' crosses and names off the picture, default true",
        "exposure": "exposure offset in stops, default 0", "backend": "software (default) or metal",
        "hiddenGroups": "face groups to hide in this picture (default the session's hidden groups)",
        "png": "also write the image to this .png path",
    ])
}

/// What a sculpt operation says about the picture it made. The image itself
/// arrives inline over MCP, and in `png` when a path was given.
struct SculptPreviewReport: Encodable {
    struct Landmark: Encodable {
        let name: String
        let position: V3
        /// Where it falls in each picture that frames it, as `path.pixels` are given.
        var pixels: [String: V2]
        /// Pictures in which the surface stands in front of it.
        var hidden: [String]?
    }
    struct Difference: Encodable {
        /// Farthest the surface moved out and in, and the move drawn at full strength, metres.
        let outward, inward, full: Float
    }
    let width, height: Int
    /// Each picture's name, its place in the image and the view it was taken from.
    let pictures: [PreviewPicture]
    var landmarks: [Landmark]?
    var difference: Difference?
    var png: String?
}

/// What a session remembers about the sculpts it works on: the pictures it
/// last returned of each, so a path can name the view it was read from, and
/// the edits that can be undone.
final class SculptDesk {
    var pictures: [String: [PreviewPicture]] = [:]
    var histories: [String: SculptHistory] = [:]
    var hidden: [String: Set<Int32>] = [:]
}

extension AgentSession {
    /// The view a name stands for: a picture of the last preview of this
    /// sculpt, or else that side framed on the sculpt as it is, in a square picture.
    func sculptView(named view: String, for name: String, sculpt: Sculpt) throws -> InspectionView {
        if let picture = sculptDesk.pictures[name]?.first(where: { $0.name == view }) { return picture.view }
        guard let side = InspectionSide(rawValue: view) else {
            let known = (sculptDesk.pictures[name]?.map(\.name) ?? []) + InspectionSide.allCases.map(\.rawValue)
            throw Fault("No picture named \(view) to read pixels from. Use one of \(Set(known).sorted().joined(separator: ", ")), or give the view itself")
        }
        return try sculpt.sideView(side, size: 640)
    }

    /// Render `sculpt` as `preview` asks and report the pictures. `before` is
    /// the state the operation started from, for `difference`.
    func sculptPreview(_ value: JSON, name: String, sculpt: Sculpt, before: Sculpt?, notes: SculptNotes,
                       renderer: AgentRenderer,
                       materials: [(material: Material, name: String?)]? = nil) throws -> SculptPreviewReport {
        try Catalog.sculptPreview.decode(value, at: "preview") { p in
            let width = try p.integer("width", default: 768), height = try p.integer("height", default: width)
            guard (64...4096).contains(width), (64...4096).contains(height) else { throw Fault("width and height must be 64...4096 pixels") }
            let settings = try RenderSettings(width: width, height: height, exposure: p.float("exposure", default: 0))
            var lookFields = p.fields
            if lookFields["shading"] == nil, lookFields["matcap"] == nil { lookFields["shading"] = .string("clay") }
            if lookFields["cavity"] == nil { lookFields["cavity"] = .real(0.5) }
            let look = try Arguments(fields: lookFields).modelingView(), sides = try p.sides(), grid = try p.bool("grid", default: false)
            let show = try p.string("show", default: "none"), tinted = try p.bool("difference", default: false)
            guard ["none", "mask", "groups"].contains(show) else { throw Fault("Unknown show \(show). Use one of: mask, groups, none") }
            guard !tinted || show == "none" else { throw Fault("Choose difference or show, one of them") }
            guard !look.isScene || (!tinted && show == "none") else {
                throw Fault("difference and show are drawn by the modeling shadings: use clay, matcap or normals, not scene")
            }
            var difference: SculptDifference?
            if tinted {
                guard let before else { throw Fault("difference shows what an operation changed; this one changes nothing") }
                difference = sculpt.difference(since: before)
            }
            let tints = difference?.tints ?? (show == "mask" ? sculpt.maskTints() : show == "groups" ? sculpt.groupTints() : nil)
            var hiding = sculptDesk.hidden[name] ?? []
            if p.fields["hiddenGroups"] != nil {
                hiding = Set(try p.array("hiddenGroups").enumerated().map { i, item in
                    guard case .integer(let v) = item, v >= 0 else {
                        throw Fault("hiddenGroups[\(i)] must be a group number, 0 or more")
                    }
                    return Int32(clamping: v)
                })
            }
            let parts: [Model.Part]
            let carried = materials ?? game.sculptMaterials(name)
            if look.isScene, tints == nil, !carried.isEmpty {
                parts = try sculpt.partMeshes(hiding: hiding).map { piece in
                    let entry: (material: Material, name: String?) = carried.indices.contains(piece.part) ? carried[piece.part] : (Material(color: V3(repeating: 0.52)), nil)
                    return Model.Part(mesh: piece.mesh, material: entry.material, materialName: entry.name)
                }
            } else {
                let mesh = try sculpt.mesh(tints: tints, hiding: hiding)
                parts = [Model.Part(mesh: mesh, material: Material(color: V3(repeating: 0.52)))]
            }
            let (low, high) = sculpt.bounds
            guard (high - low).max() > 0 else { throw Fault("The sculpt has no visible extent") }
            let yaw = try p.float("yaw", default: 0.26), pitch = try p.float("pitch", default: -0.065)
            guard abs(yaw) <= 2 * .pi, abs(pitch) <= 1.55 else {
                throw Fault("yaw must be within ±6.28 and pitch within ±1.55, both in radians (pitch 0.7 looks up from 40 degrees below, -0.7 down from above)")
            }
            var view = InspectionView(framing: low, high, yaw: yaw, pitch: pitch, zoom: try p.float("zoom", default: 1), width: width, height: height)
            if let target = p.fields["target"] {
                view.target = try sculptPoint(target, on: sculpt, name: name, notes: notes, at: "target")
            }
            // One scale for every picture, the closest at which each shows the whole sculpt from the middle of its
            // bounds; a target elsewhere and a zoom then look closer without changing it.
            let cells = try sides.map { try PreviewSheet.cells($0.count, width: width, height: height) }
                ?? [PreviewSheet.Cell(x: 0, y: 0, width: width, height: height)]
            let angles = sides?.map { (yaw: $0.angles.0, pitch: $0.angles.1) } ?? [(yaw: view.yaw, pitch: view.pitch)]
            view.size = sculpt.viewSize(from: angles, target: (low + high) * 0.5, width: cells[0].width, height: cells[0].height)
            try view.validate()
            let backdrop = V3(0.034, 0.043, 0.06), backend = try p.string("backend", default: "software")
            guard backend == "software" || backend == "metal" else {
                throw Fault("Unknown backend \(backend). Use one of: software, metal")
            }
            var pictures: [PreviewPicture] = [], image: HDRFrame
            if let sides {
                var tiles: [HDRFrame] = []
                for (side, cell) in zip(sides, cells) {
                    var turned = view
                    (turned.yaw, turned.pitch) = side.angles
                    (turned.width, turned.height) = (cell.width, cell.height)
                    try turned.validate()
                    let tile = try RenderSettings(width: cell.width, height: cell.height, exposure: settings.exposure)
                    let stage = Self.previewStage(parts, view: turned, look: look, backdrop: backdrop)
                    tiles.append(try renderer.render(stage, settings: tile, backend: backend, samples: nil, bounces: 0, denoise: false).0)
                    pictures.append(PreviewPicture(name: side.rawValue, view: turned, rect: cell.rect))
                }
                let sheet = PreviewSheet.assemble(tiles, in: cells, width: width, height: height, backdrop: backdrop * 0.35)
                image = PreviewSheet.marked(sheet, cells: cells, labels: sides.map(\.label), grid: grid, exposure: settings.exposure)
            } else {
                let stage = Self.previewStage(parts, view: view, look: look, backdrop: backdrop)
                image = try renderer.render(stage, settings: settings, backend: backend, samples: nil, bounces: 0, denoise: false).0
                if grid { image = PreviewSheet.marked(image, cells: cells, labels: [nil], grid: true, exposure: settings.exposure) }
                pictures = [PreviewPicture(name: "view", view: view, rect: cells[0].rect)]
            }
            var report = SculptPreviewReport(width: width, height: height, pictures: pictures)
            var pins = [[(name: String, place: V2)]](repeating: [], count: pictures.count)
            for landmark in notes.landmarks.keys.sorted() {
                guard let position = sculpt.position(of: notes.landmarks[landmark]!) else { continue }
                var places: [String: V2] = [:], hidden: [String] = []
                for (k, picture) in pictures.enumerated() {
                    guard let seen = picture.view.project(position), (0...1).contains(seen.uv.x), (0...1).contains(seen.uv.y) else { continue }
                    places[picture.name] = seen.uv
                    let eye = picture.view.eye, reach = length(position - eye)
                    let wall = sculpt.raycast(from: eye, direction: position - eye, within: reach)
                    // A point on the outline is seen along a grazing ray, which may touch the skin just before it.
                    if let wall, wall.distance < reach - 0.03 * picture.view.size / picture.view.zoom { hidden.append(picture.name) }
                    else { pins[k].append((landmark, seen.uv)) }
                }
                report.landmarks = (report.landmarks ?? []) + [.init(name: landmark, position: position, pixels: places, hidden: hidden.isEmpty ? nil : hidden)]
            }
            if try p.bool("landmarks", default: true), pins.contains(where: { !$0.isEmpty }) {
                image = SculptPictures.pinned(image, cells: cells, pins: pins, exposure: settings.exposure)
            }
            if let difference { report.difference = .init(outward: difference.outward, inward: difference.inward, full: difference.full) }
            if let output = try p.optionalString("png") {
                try image.png(settings: settings, compress: true).write(to: file(output, suffix: ".png"), options: .atomic)
                report.png = output
            }
            try onRender?(image, settings, nil)
            sculptDesk.pictures[name] = pictures
            return report
        }
    }
}
