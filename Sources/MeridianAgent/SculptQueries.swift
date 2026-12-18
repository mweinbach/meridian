import Foundation
import Meridian

struct SculptInfoReport: Encodable {
    struct Group: Encodable {
        let group: Int32
        let faces: Int
        let center, low, high: V3
    }
    struct Mirror: Encodable {
        /// How far mirrored vertices land from the surface, metres, and the vertex that lands farthest.
        let mean, largest: Float
        let worst: V3
        /// True when the largest is under a quarter of the mean edge, which is as alike as two sides of one mesh get.
        let symmetric: Bool
    }
    let name: String
    var path: String?
    var level, maxLevel: Int?
    let vertices, faces, triangles, edges: Int
    let low, high, size: V3
    let shortestEdge, meanEdge, longestEdge: Float
    /// Vertices held more than a half, and the mean mask value.
    let masked: Int
    let maskCoverage: Float
    let groups: [Group]
    /// Vertices on an open border. 0 is a closed surface, which `sculptForm` needs.
    let borderVertices: Int
    let closed: Bool
    /// Enclosed volume in cubic metres; below 0 when the surface faces inward.
    let volume: Double
    /// True when the form the restore brush returns to differs from the surface now.
    let hasSavedForm: Bool
    /// Across the plane through `pivot` square to each axis.
    let symmetry: [String: Mirror]
    let pivot: V3
    let landmarks: [String: V3]
    /// Strokes laid on the sculpt since it was made.
    let strokes: Int
    /// Size of its .sculpt file as it would be written now.
    let fileBytes: Int
    let undoable, redoable: Int
    var checkpoints: [String: Int]?
    var preview: SculptPreviewReport?
}

struct SculptProbeReport: Encodable {
    struct Point: Encodable {
        let index: Int
        let position, normal: V3
        let face: Int
        let group: Int32
        let mask, curvature: Float
        var thickness: Float?
        /// How far the surface point is from a point given in space.
        var offset: Float?
    }
    struct Pair: Encodable {
        let from, to: Int
        /// Straight distance in metres, and degrees between the two normals.
        let distance, normalAngle: Float
    }
    struct Corner: Encodable {
        /// Degrees at point `at` between the points before and after it in the list.
        let at: Int
        let angle: Float
    }
    let name: String
    let points: [Point]
    var pairs: [Pair]?
    var corners: [Corner]?
}

struct SculptCompareReport: Encodable {
    struct Gap: Encodable {
        let number: Int
        /// out: the surface has to come out to the reference. in: it has to go in.
        let direction: String
        /// Pixels of the gap, of a picture `width` by `height`.
        let area: Int
        /// Where the surface is and where its outline should be, as pixels of the picture named compare.
        let from, to: V2
        /// How far that is, in metres at the surface, and the move in the sculpt's space that closes it.
        let distance: Float
        var point: V3?
        let move: V3
    }
    let name: String
    let width, height: Int
    /// Pixels both outlines cover over pixels either covers: 1 is the same outline.
    let overlap: Float
    /// Shares of the reference's outline the sculpt does not cover, and of the sculpt's that the reference does not.
    let missing, extra: Float
    let gaps: [Gap]
    let picture: PreviewPicture
    var png: String?
}

extension AgentSession {
    func sculptInfo(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), sculpt = try sculptNamed(name), notes = game.sculptNotes(name)
        let pivot = try a.fields["pivot"].map { try sculptPoint($0, on: sculpt, name: name, notes: notes, at: "pivot") } ?? .zero
        guard abs(pivot.x) <= 1e6, abs(pivot.y) <= 1e6, abs(pivot.z) <= 1e6 else { throw Fault("pivot must be within ±1000000 meters") }
        let facts = sculpt.statistics(), history = try sculptHistory(name)
        var mirrors: [String: SculptInfoReport.Mirror] = [:]
        for (axis, label) in ["x", "y", "z"].enumerated() {
            let mirror = sculpt.symmetry(axis: axis, pivot: pivot[axis])
            mirrors[label] = .init(mean: mirror.mean, largest: mirror.largest, worst: mirror.worst, symmetric: mirror.largest < 0.25 * facts.meanEdge)
        }
        var landmarks: [String: V3] = [:]
        for (key, landmark) in notes.landmarks { landmarks[key] = sculpt.position(of: landmark) }
        let mr = game.multires(name)
        var report = SculptInfoReport(
            name: name, path: game.meridianAssets[name]?.path, level: mr?.activeLevel, maxLevel: mr?.maxLevel,
            vertices: facts.vertices, faces: facts.faces, triangles: facts.triangles,
            edges: facts.edges, low: facts.low, high: facts.high, size: facts.high - facts.low, shortestEdge: facts.shortestEdge,
            meanEdge: facts.meanEdge, longestEdge: facts.longestEdge, masked: facts.masked, maskCoverage: facts.maskCoverage,
            groups: facts.groups.map { .init(group: $0.group, faces: $0.faces, center: $0.center, low: $0.low, high: $0.high) },
            borderVertices: facts.borderVertices, closed: facts.borderVertices == 0, volume: sculpt.volume, hasSavedForm: facts.hasSavedForm,
            symmetry: mirrors, pivot: pivot, landmarks: landmarks, strokes: notes.strokes,
            fileBytes: game.sculptFileByteCount(name) ?? sculpt.fileByteCount,
            undoable: history.position, redoable: history.entries.count - history.position,
            checkpoints: history.checkpoints.isEmpty ? nil : history.checkpoints)
        if let preview = a.fields["preview"] {
            report.preview = try sculptPreview(preview, name: name, sculpt: sculpt, before: nil, notes: notes, renderer: renderer)
        }
        return report
    }

    func sculptProbe(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name"), sculpt = try sculptNamed(name), notes = game.sculptNotes(name)
        let asked = try a.array("points")
        guard (1...64).contains(asked.count) else { throw Fault("points takes 1...64 points") }
        var probes: [SculptProbe] = [], points: [SculptProbeReport.Point] = []
        for (i, value) in asked.enumerated() {
            let place = "points[\(i)]"
            let hit = try sculptHit(value, on: sculpt, name: name, notes: notes, at: place)
            let probe = sculpt.probe(hit)
            var point = SculptProbeReport.Point(index: i, position: probe.position, normal: probe.normal, face: probe.face, group: probe.group,
                                                mask: probe.mask, curvature: probe.curvature, thickness: probe.thickness)
            if case .array = value { point.offset = hit.distance }
            probes.append(probe)
            points.append(point)
        }
        func degrees(_ a: V3, _ b: V3) -> Float {
            let la = length(a), lb = length(b)
            guard la > 0, lb > 0 else { return 0 }
            return acosf(max(-1, min(1, dot(a, b) / (la * lb)))) * 180 / .pi
        }
        var report = SculptProbeReport(name: name, points: points)
        if probes.count > 1 {
            // Every pair of a short list; of a long one only neighbours, which keeps the reply readable.
            var pairs: [SculptProbeReport.Pair] = []
            for i in probes.indices {
                for j in probes.indices where j > i && (probes.count <= 8 || j == i + 1) {
                    pairs.append(.init(from: i, to: j, distance: length(probes[j].position - probes[i].position),
                                       normalAngle: degrees(probes[i].normal, probes[j].normal)))
                }
            }
            report.pairs = pairs
        }
        if probes.count > 2 {
            report.corners = (1..<(probes.count - 1)).map { i in
                .init(at: i, angle: degrees(probes[i - 1].position - probes[i].position, probes[i + 1].position - probes[i].position))
            }
        }
        return report
    }

    func sculptLandmarks(_ a: Arguments, renderer: AgentRenderer) throws -> any Encodable {
        let name = try a.string("name"), sculpt = try sculptNamed(name), before = game.sculptNotes(name)
        let history = try sculptHistory(name)
        var notes = before
        if a.fields["remove"] != nil {
            for (i, item) in try a.array("remove").enumerated() {
                guard case .string(let landmark) = item else { throw Fault("remove[\(i)] must be a landmark's name") }
                guard notes.landmarks.removeValue(forKey: landmark) != nil else { throw Fault("Sculpt \(name) has no landmark named \(landmark)") }
            }
        }
        if let set = a.fields["set"] {
            guard case .object(let entries) = set else { throw Fault("set must be an object of landmark name to point") }
            // Each new landmark is placed on the sculpt with the landmarks it already had, so one may be given by another.
            for landmark in entries.keys.sorted() {
                guard landmark.count <= 160, !landmark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw Fault("A landmark needs a name of 1...160 characters")
                }
                guard InspectionSide(rawValue: landmark) == nil else { throw Fault("\(landmark) names a view; choose another name for the landmark") }
                let hit = try sculptHit(entries[landmark]!, on: sculpt, name: name, notes: before, at: "set.\(landmark)")
                notes.landmarks[landmark] = SculptLandmark(vertices: hit.vertices, weights: hit.weights)
            }
        }
        do { try notes.validate(on: sculpt) } catch let error as ModelingError { throw Fault(error.description) }
        var report = try sculptReport(name, sculpt, since: nil, notes: notes, a, renderer: renderer)
        var places: [String: V3] = [:]
        for (key, landmark) in notes.landmarks { places[key] = sculpt.position(of: landmark) }
        report.landmarks = places
        guard notes != before else { return report }
        try game.setSculptNotes(notes, for: name)
        recordSculpt(name, label: "sculptLandmarks", before: sculpt, notesBefore: before, history: history)
        if let recorded = sculptDesk.histories[name] { report.history(recorded) }
        return changed(report)
    }

    private func sculptBackground(_ value: JSON) throws -> V3 {
        if case .string(let text) = value {
            let digits = text.hasPrefix("#") ? String(text.dropFirst()) : text
            guard digits.count == 6, let packed = UInt32(digits, radix: 16) else { throw Fault("background must be \"#rrggbb\" or [r,g,b] in 0...1") }
            return V3(Float(packed >> 16 & 255), Float(packed >> 8 & 255), Float(packed & 255)) / 255
        }
        let colour: V3 = try value.vector("background")
        guard colour.min() >= 0, colour.max() <= 1 else { throw Fault("background must be \"#rrggbb\" or [r,g,b] in 0...1") }
        return colour
    }

    func sculptCompare(_ a: Arguments) throws -> any Encodable {
        let name = try a.string("name"), sculpt = try sculptNamed(name), source = try a.string("reference")
        let height = try a.integer("size", default: 384), most = try a.integer("gaps", default: 6)
        guard (64...1024).contains(height) else { throw Fault("size must be 64...1024 pixels") }
        guard (0...32).contains(most) else { throw Fault("gaps must be 0...32") }
        let tolerance = try a.float("tolerance", default: 0.12)
        guard (0...1).contains(tolerance) else { throw Fault("tolerance must be 0...1") }
        let background = try a.fields["background"].map(sculptBackground)
        let picture: Texture2D
        if let texture = game.texture(source) {
            picture = texture
        } else {
            guard source.lowercased().hasSuffix(".png") else { throw Fault("reference must be the path of a .png or the key of a texture; \(source) is neither") }
            let url = try SceneAsset.resolve(expanded(source), root: root)
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw Fault("No picture at \(source)", code: "notFound") }
            do { picture = try Texture2D(data: data, sRGB: false) } catch { throw Fault("\(source) could not be read as a PNG: \(error)") }
        }
        var view: InspectionView
        switch a.fields["view"] {
        case nil: view = try sculptView(named: "front", for: name, sculpt: sculpt)
        case .string(let side)?: view = try sculptView(named: side, for: name, sculpt: sculpt)
        case .object?: view = try decodeSculpt(InspectionView.self, a.fields["view"]!, at: "view")
        default: throw Fault("view must be a side, a picture's name or a view object")
        }
        // The comparison is made at its own size, in the shape of the view's picture.
        let shape = Float(view.width) / Float(max(1, view.height))
        (view.width, view.height) = (min(4096, max(1, Int((Float(height) * shape).rounded()))), height)
        try view.validate()
        let wanted = Silhouette(picture: picture, background: background, tolerance: tolerance)
        guard wanted.count > 0 else { throw Fault("The reference picture shows no object: check background, or give a picture with alpha") }
        guard wanted.count < wanted.width * wanted.height else { throw Fault("The reference picture is all object: check background and tolerance") }
        let mine = sculpt.silhouette(view)
        guard mine.count > 0 else { throw Fault("The sculpt is not in this view") }
        let reference = wanted.placed(over: mine, fit: try a.bool("fit", default: true))
        let compared = try sculpt.compare(to: reference, in: view, most: most)
        let image = SculptPictures.picture(of: compared), settings = try RenderSettings(width: view.width, height: view.height, exposure: 0)
        let shown = PreviewPicture(name: "compare", view: view, rect: PreviewSheet.Cell(x: 0, y: 0, width: view.width, height: view.height).rect)
        var report = SculptCompareReport(
            name: name, width: view.width, height: view.height, overlap: compared.overlap,
            missing: Float(compared.missing) / Float(max(1, reference.count)), extra: Float(compared.extra) / Float(max(1, mine.count)),
            gaps: compared.gaps.enumerated().map { i, gap in
                .init(number: i + 1, direction: gap.outward ? "out" : "in", area: gap.area, from: gap.from, to: gap.to, distance: gap.distance,
                      point: gap.point, move: gap.move)
            }, picture: shown)
        if let output = try a.optionalString("png") {
            try image.png(settings: settings).write(to: file(output, suffix: ".png"), options: .atomic)
            report.png = output
        }
        try onRender?(image, settings, nil)
        // Keep the pictures of the last preview, and this one beside them.
        sculptDesk.pictures[name] = (sculptDesk.pictures[name] ?? []).filter { $0.name != "compare" } + [shown]
        return report
    }
}
