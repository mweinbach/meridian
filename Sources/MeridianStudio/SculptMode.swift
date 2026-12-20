#if os(macOS)
import Foundation
import Meridian

/// How the pointer's path becomes a stroke.
enum SculptStrokeMethod: String, Codable, CaseIterable {
    /// Dabs follow the pointer at the brush's spacing.
    case free
    /// Separate dabs a brush width or more apart.
    case dots
    /// One dab where the button went down, sized by how far the pointer is dragged from it.
    case anchored
    /// A straight line from where the button went down to where it comes up.
    case line
    /// The brush trails behind the pointer, which evens out a shaky hand.
    case stabilized

    var title: String {
        switch self {
        case .free: "Free"
        case .dots: "Dots"
        case .anchored: "Anchored"
        case .line: "Line"
        case .stabilized: "Steady"
        }
    }

    var hint: String {
        switch self {
        case .free: "Dabs follow the pointer"
        case .dots: "Separate dabs, spaced widely"
        case .anchored: "One dab where you press, sized by the drag"
        case .line: "A straight line from press to release"
        case .stabilized: "The brush trails the pointer to steady the line"
        }
    }
}

/// One brush's settings in sculpt mode. They become the fields of the
/// `SculptStroke` each stroke stores; nothing here is read at replay.
struct SculptBrushSettings: Codable, Equatable {
    var strength: Float = 0.5
    var falloff = BrushFalloff.smooth
    /// A drawn falloff, from the center to the rim. Nil uses `falloff`.
    var curve: [Float]?
    var hardness: Float = 0
    var spacing: Float = 0.2
    var method = SculptStrokeMethod.free
    /// How far the brush trails the pointer with the steady method, in radii.
    var trail: Float = 1
    /// How much the pen's pressure changes the radius and the strength, 0...1.
    var pressureRadius: Float = 0
    var pressureStrength: Float = 1
    /// The power the pen's pressure is raised to before it is stored with a
    /// sample: below 1 answers a light touch sooner, above 1 needs a firmer one.
    var pressureCurve: Float = 1
    /// How strongly pen tilt leans directional brushes, 0...1. Nil is 1.
    var tiltStrength: Float?
    var autosmooth: Float = 0
    /// Nil follows the brush: clay builds up, the others hold one depth a stroke.
    var accumulate: Bool?
    var frontOnly = false
    var connected = false
    var sameGroup = false
    var holdBorders = false
    /// Optional per-brush `SculptStroke` overrides; nil uses the engine's default.
    var depth: Float?
    var pinch: Float?
    var volume: Float?
    var turn: Float?
    var alpha: SculptAlpha?

    static func standard(_ brush: SculptBrush) -> SculptBrushSettings {
        var settings = SculptBrushSettings()
        switch brush {
        case .grab, .elastic, .snakeHook, .thumb, .mask, .group, .restore: settings.strength = 1
        case .cloth: settings.strength = 0.7; settings.spacing = 0.25
        case .simplify: settings.strength = 0.5
        case .inflate: settings.strength = 0.3
        case .crease, .blob: settings.strength = 0.4
        case .clay, .clayStrips, .flatten, .fill, .scrape, .smooth: settings.strength = 0.6
        default: break
        }
        if brush == .mask { settings.pressureStrength = 0 }
        if brush == .group { settings.falloff = .constant; settings.pressureStrength = 0 }
        return settings
    }

    /// The pressure stored with a sample for what the pen reports.
    func pressure(_ raw: Float) -> Float { BrushSample.curvedPressure(raw, curve: pressureCurve) }
}

/// What the pointer does in sculpt mode: a brush, an outline mask or trim, or the transform handles.
enum SculptTool: Hashable {
    case brush(SculptBrush)
    case boxMask, lassoMask, gradientMask
    case boxTrim, lassoTrim
    case transform
    case form, landmark, measure

    var brush: SculptBrush? { if case .brush(let brush) = self { brush } else { nil } }
    var isTrim: Bool { self == .boxTrim || self == .lassoTrim }
}

/// A tool as the palette lists it: its name, its symbol and its key.
struct SculptToolEntry: Equatable {
    let tool: SculptTool
    let title: String
    let symbol: String
    /// The key without modifiers, lowercase, and whether Shift goes with it.
    let key: String
    var shift = false
    let hint: String

    var keyLabel: String { (shift ? "⇧" : "") + key.uppercased() }

    static let all: [SculptToolEntry] = [
        SculptToolEntry(tool: .brush(.draw), title: "Draw", symbol: "pencil.tip", key: "1", hint: "Raise along the surface's normal"),
        SculptToolEntry(tool: .brush(.drawSharp), title: "Draw sharp", symbol: "pencil.line", key: "2", hint: "A narrow ridge or cut"),
        SculptToolEntry(tool: .brush(.clay), title: "Clay", symbol: "square.stack.3d.up", key: "3", hint: "Build up to a plane above the area"),
        SculptToolEntry(tool: .brush(.clayStrips), title: "Clay strips", symbol: "rectangle.stack", key: "4",
                        hint: "Clay with a square tip turned along the stroke"),
        SculptToolEntry(tool: .brush(.layer), title: "Layer", symbol: "square.3.layers.3d", key: "5", hint: "Raise to one height with a flat top"),
        SculptToolEntry(tool: .brush(.inflate), title: "Inflate", symbol: "arrow.up.left.and.arrow.down.right", key: "6",
                        hint: "Move every vertex along its own normal"),
        SculptToolEntry(tool: .brush(.blob), title: "Blob", symbol: "drop", key: "7", hint: "Swell like a ball pushed up from inside"),
        SculptToolEntry(tool: .brush(.crease), title: "Crease", symbol: "chevron.compact.down", key: "8",
                        hint: "Cut a valley and pull its sides together"),
        SculptToolEntry(tool: .brush(.smooth), title: "Smooth", symbol: "water.waves", key: "9", hint: "Even out the surface. Shift does this with any brush"),
        SculptToolEntry(tool: .brush(.flatten), title: "Flatten", symbol: "rectangle.compress.vertical", key: "0",
                        hint: "Move both ways onto the area's plane"),
        SculptToolEntry(tool: .brush(.fill), title: "Fill", symbol: "arrow.up.to.line", key: "1", shift: true, hint: "Raise what is below the area's plane"),
        SculptToolEntry(tool: .brush(.scrape), title: "Scrape", symbol: "arrow.down.to.line", key: "2", shift: true,
                        hint: "Lower what is above the area's plane"),
        SculptToolEntry(tool: .brush(.pinch), title: "Pinch", symbol: "arrow.down.right.and.arrow.up.left", key: "3", shift: true,
                        hint: "Draw vertices toward the stroke"),
        SculptToolEntry(tool: .brush(.simplify), title: "Simplify", symbol: "triangle", key: "4", shift: true,
                        hint: "Refine or coarsen triangles to the dynamic topology detail size"),
        SculptToolEntry(tool: .brush(.cloth), title: "Cloth", symbol: "tshirt", key: "5", shift: true,
                        hint: "Pull and pinch the surface with cloth-like folds"),
        SculptToolEntry(tool: .brush(.grab), title: "Grab", symbol: "hand.raised", key: "g", hint: "Drag what was under the press"),
        SculptToolEntry(tool: .brush(.elastic), title: "Elastic", symbol: "hand.draw", key: "g", shift: true,
                        hint: "Drag as through an elastic solid"),
        SculptToolEntry(tool: .brush(.snakeHook), title: "Snake hook", symbol: "scribble", key: "k", hint: "Pull material out along the path"),
        SculptToolEntry(tool: .brush(.nudge), title: "Nudge", symbol: "arrow.right", key: "n", hint: "Push along the surface"),
        SculptToolEntry(tool: .brush(.thumb), title: "Thumb", symbol: "hand.thumbsup", key: "t", hint: "Smear along the surface"),
        SculptToolEntry(tool: .brush(.twist), title: "Twist", symbol: "arrow.triangle.2.circlepath", key: "t", shift: true,
                        hint: "Turn the area about its normal"),
        SculptToolEntry(tool: .brush(.restore), title: "Restore", symbol: "arrow.uturn.backward.circle", key: "r", shift: true,
                        hint: "Return toward the saved form"),
        SculptToolEntry(tool: .brush(.mask), title: "Mask", symbol: "theatermasks", key: "m", hint: "Paint what the brushes leave alone. Command erases"),
        SculptToolEntry(tool: .brush(.group), title: "Face group", symbol: "square.grid.2x2", key: "m", shift: true,
                        hint: "Paint a face group"),
        SculptToolEntry(tool: .boxMask, title: "Box mask", symbol: "rectangle.dashed", key: "b", hint: "Mask what a dragged box covers"),
        SculptToolEntry(tool: .lassoMask, title: "Lasso mask", symbol: "lasso", key: "l", hint: "Mask what a drawn outline covers"),
        SculptToolEntry(tool: .gradientMask, title: "Gradient mask", symbol: "square.lefthalf.filled", key: "6", shift: true,
                        hint: "Drag between two points for a linear mask gradient. Command subtracts"),
        SculptToolEntry(tool: .boxTrim, title: "Box trim", symbol: "crop", key: "b", shift: true,
                        hint: "Cut away what a dragged box covers and close the cut. Command keeps the inside"),
        SculptToolEntry(tool: .lassoTrim, title: "Lasso trim", symbol: "scissors", key: "l", shift: true,
                        hint: "Cut away what a drawn outline covers and close the cut. Command keeps the inside"),
        SculptToolEntry(tool: .transform, title: "Transform", symbol: "move.3d", key: "r", hint: "Move, turn and size what the mask leaves free"),
        SculptToolEntry(tool: .form, title: "Form", symbol: "cube.transparent", key: "o", hint: "Add, carve or intersect a form or asset"),
        SculptToolEntry(tool: .landmark, title: "Landmark", symbol: "mappin", key: "p", hint: "Place or drag named points on the surface"),
        SculptToolEntry(tool: .measure, title: "Measure", symbol: "ruler", key: "i", hint: "Read curvature, thickness, distances and angles"),
    ]

    static func entry(_ tool: SculptTool) -> SculptToolEntry { all.first { $0.tool == tool }! }
}

/// The filter the panel is set to. `SculptFilter` is what applying it stores.
struct SculptFilterDraft: Equatable {
    var kind = SculptFilter.Kind.smooth
    var strength: Float = 0.5
    var count = 1
    /// `inflate` and `noise`, as a share of the surface's largest side.
    var distance: Float = 0.02
    var size: Float = 0.1
    var octaves = 3
    var seed: UInt64 = 0
}

/// The transform the handles and the fields are set to, about a pivot in the object's space.
struct SculptTransformDraft: Equatable {
    enum Pivot: String, CaseIterable {
        case center, unmasked, origin, lastStroke

        var title: String {
            switch self {
            case .center: "Center of the object"
            case .unmasked: "Middle of the unmasked part"
            case .origin: "Origin"
            case .lastStroke: "Last stroke"
            }
        }
    }

    var pivot = Pivot.unmasked
    var move = V3.zero
    /// Turn in degrees: pitch about x, yaw about y and roll about z, composed as an object's turn is.
    var turn = V3.zero
    var scale = V3(repeating: 1)

    var isIdentity: Bool { move == .zero && turn == .zero && scale == V3(repeating: 1) }
}

/// Dynamic topology controls kept in the sculpt panel. `pixels` converts to `SculptDetail.Sizing.perDab`
/// using the cursor depth on each pointer sample so recorded strokes replay identically without the camera.
struct SculptDetailDraft: Codable, Equatable {
    enum Sizing: String, Codable, CaseIterable {
        case relative, constant, pixels

        var title: String {
            switch self {
            case .relative: "Relative"
            case .constant: "Constant"
            case .pixels: "Pixels"
            }
        }
    }

    var enabled = false
    var sizing = Sizing.relative
    /// Share of brush radius (0.01...2) when `relative`.
    var relative: Float = 0.2
    /// Target edge length in metres when `constant`.
    var constant: Float = 0.01
    /// Target edge length in screen pixels (2...64) at the cursor depth when `pixels`.
    var pixels: Float = 12
    var mode = SculptDetail.Mode.both
    var timing = SculptDetail.Timing.both
    var collapseRatio: Float = 0.4
    /// Optional status note from the most recent entry into dynamic topology.
    var entryNote: String?

    enum CodingKeys: String, CodingKey { case enabled, sizing, relative, constant, pixels, mode, timing, collapseRatio }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        sizing = try c.decodeIfPresent(Sizing.self, forKey: .sizing) ?? .relative
        relative = min(2, max(0.01, try c.decodeIfPresent(Float.self, forKey: .relative) ?? 0.2))
        constant = min(1e6, max(1e-6, try c.decodeIfPresent(Float.self, forKey: .constant) ?? 0.01))
        pixels = min(64, max(2, try c.decodeIfPresent(Float.self, forKey: .pixels) ?? 12))
        mode = try c.decodeIfPresent(SculptDetail.Mode.self, forKey: .mode) ?? .both
        timing = try c.decodeIfPresent(SculptDetail.Timing.self, forKey: .timing) ?? .both
        collapseRatio = min(0.49, max(0.1, try c.decodeIfPresent(Float.self, forKey: .collapseRatio) ?? 0.4))
    }

    /// Target edge length in object-space metres at a point where 1 object metre covers `pixelsPerMeter` pixels.
    func meters(radius: Float, pixelsPerMeter: Float?) -> Float {
        switch sizing {
        case .relative: return max(1e-6, radius * relative)
        case .constant: return max(1e-6, constant)
        case .pixels:
            let ppm = max(pixelsPerMeter ?? 100, 1e-4)
            return max(1e-6, min(1e6, pixels / ppm))
        }
    }

    /// Engine `SculptDetail` recorded on a `SculptStroke`.
    func engine(fallbackMeters: Float) -> SculptDetail {
        switch sizing {
        case .relative:
            return SculptDetail(sizing: .relative, size: min(2, max(0.01, relative)), mode: mode, timing: timing, collapseRatio: collapseRatio)
        case .constant:
            return SculptDetail(sizing: .constant, size: min(1e6, max(1e-6, constant)), mode: mode, timing: timing, collapseRatio: collapseRatio)
        case .pixels:
            return SculptDetail(sizing: .perDab, size: min(1e6, max(1e-6, fallbackMeters)), mode: mode, timing: timing, collapseRatio: collapseRatio)
        }
    }
}

struct SculptTrimDraft: Equatable {
    var mode = SculptTrim.Mode.remove
    var orthographic = false
    /// When true, retriangulate the cut cap to the active dynamic topology detail size.
    var refineCap = true
}

struct SculptRemeshDraft: Equatable {
    var mode = SculptRemeshMode.voxel
    var sizing = SculptVoxelSizing.size
    /// Voxel edge in meters. Nil until the mode proposes one from the surface.
    var size: Float?
    var resolution = 128
    var faces = 10_000
    var project: Float = 1
    var smooth = 0
    var adaptivity: Float = 0
    var symmetry: String?
    /// Voxel sharp angle threshold in degrees (0...180), or nil to keep smooth.
    var sharpAngle: Float?
    /// Backwards-compatible shorthand for `symmetry == "x"`.
    var mirror: Bool {
        get { symmetry == "x" }
        set { symmetry = newValue ? "x" : (symmetry == "x" ? nil : symmetry) }
    }
    /// What a remesh at `size` would make, once asked for.
    var plan: VoxelRemeshPlan?
    var quadSizing = SculptQuadSizing.quads
    /// Quads wanted in a quad remesh or retopologised cage.
    var quads = 2000
    var edgeLength: Float?
    var adaptive: Float = 0
    /// Quad remesh sharp angle threshold in degrees (3...180).
    var quadSharpAngle: Float = 40
    /// Subdivision levels after a voxel or quad remesh (0...6).
    var subdivide = 0
    /// Subdivision levels when `mode == .subdivide` (1...6).
    var subdivideLevels = 1
}

/// A picture to sculpt against, standing in the object's space behind one of its sides.
struct SculptReference: Codable, Equatable, Identifiable {
    enum Side: String, Codable, CaseIterable {
        case front, side, top

        var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
        /// The direction the picture faces, toward its viewer.
        var normal: V3 {
            switch self {
            case .front: V3(0, 0, 1)
            case .side: V3(1, 0, 0)
            case .top: V3(0, 1, 0)
            }
        }
        /// Right and up of the picture as its viewer sees it.
        var axes: (right: V3, up: V3) {
            switch self {
            case .front: (V3(1, 0, 0), V3(0, 1, 0))
            case .side: (V3(0, 0, -1), V3(0, 1, 0))
            case .top: (V3(1, 0, 0), V3(0, 0, -1))
            }
        }
    }

    var side: Side
    /// The picture's file: absolute, or relative to the project.
    var path: String
    var opacity: Float = 0.5
    /// The picture's height as a multiple of the object's own in that view.
    var scale: Float = 1
    var id: String { side.rawValue }
}

/// What sculpt mode keeps with a workspace, beside its captures and never in
/// a scene: each brush's settings, the symmetry and the reference pictures.
struct SculptModeFile: Codable, Equatable {
    var brushes: [String: SculptBrushSettings] = [:]
    var symmetry = BrushSymmetry.none
    var references: [SculptReference] = []
    var detail: SculptDetailDraft?

    static func url(in root: URL) -> URL { root.appendingPathComponent(".meridian/sculpt-mode.json") }

    static func read(in root: URL) -> SculptModeFile? {
        guard let data = try? Data(contentsOf: url(in: root)) else { return nil }
        return try? JSONDecoder().decode(SculptModeFile.self, from: data)
    }

    func write(in root: URL) throws {
        let file = Self.url(in: root)
        if self == SculptModeFile() {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard (try? Data(contentsOf: file)) != data else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }
}

/// Sculpt mode on one object: the tool, the brushes and what is shown. The
/// surface under the brush is in `SculptBench`. None of this is saved with
/// the scene; every change the mode makes is an engine value handed to the
/// same engine function an agent calls.
struct SculptMode: Equatable {
    let entity: String
    /// The sculpt asset the entity draws.
    let name: String
    var tool = SculptTool.brush(.draw)
    /// Brush radius in meters, in the object's own space. One radius serves every brush.
    var radius: Float
    var brushes: [SculptBrush: SculptBrushSettings] = [:]
    var symmetry = BrushSymmetry.none
    var showMask = true
    var showGroups = false
    var showLandmarks = true
    /// Face groups that are neither drawn nor touched.
    var hidden: Set<Int32> = []
    /// The number the face group brush paints. Nil starts a new group with each stroke.
    var paintGroup: Int32?
    var filter = SculptFilterDraft()
    var transform = SculptTransformDraft()
    var form = SculptFormDraft()
    var detail = SculptDetailDraft()
    var trim = SculptTrimDraft()
    var remesh = SculptRemeshDraft()
    var extract = SculptExtractDraft()
    var compare = SculptCompareDraft()
    var landmarkName = ""
    var checkpointName = ""
    var multires = SculptMultiresDraft()
    /// Thickness of an extracted shell in meters.
    var thickness: Float {
        get { extract.thickness }
        set { extract.thickness = newValue }
    }
    var references: [SculptReference] = []
    /// The modeling view to go back to on leaving, when the mode switched a scene view to clay.
    var restoreView: ModelingView?

    func settings(_ brush: SculptBrush) -> SculptBrushSettings { brushes[brush] ?? .standard(brush) }

    /// The settings of the brush in hand; of the mask brush for the outline tools.
    var current: SculptBrushSettings { settings(tool.brush ?? .mask) }

    var file: SculptModeFile {
        var cleanDetail = detail
        cleanDetail.entryNote = nil
        var file = SculptModeFile(symmetry: symmetry, references: references,
                                  detail: cleanDetail == SculptDetailDraft() ? nil : cleanDetail)
        for (brush, settings) in brushes where settings != .standard(brush) { file.brushes[brush.rawValue] = settings }
        return file
    }

    mutating func take(_ file: SculptModeFile) {
        brushes = [:]
        for (name, settings) in file.brushes { if let brush = SculptBrush(rawValue: name) { brushes[brush] = settings } }
        symmetry = (try? file.symmetry.validate()) == nil ? .none : file.symmetry
        references = file.references
        detail = file.detail ?? SculptDetailDraft()
    }
}
#endif
