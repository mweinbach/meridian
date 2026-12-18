#if os(macOS)
import Foundation
import Meridian

/// The brush Studio paints with: everything one `PaintStroke` takes, kept between strokes.
struct PaintBrush: Equatable {
    var tool = PaintTool.paint
    var color = V3(0.62, 0.12, 0.08)
    var roughness: Float = 0.5
    var metallic: Float = 0
    var height: Float = 0
    var occlusion: Float = 1
    var emission = V3(0, 0, 0)
    /// The channels a paint stroke lays down.
    var channels: Set<PaintChannel> = [.color]
    /// Metres, in the object's own space.
    var radius: Float = 0.05
    /// Flow: how much each dab adds, 0...1.
    var strength: Float = 0.5
    /// The most one stroke covers, 0...1.
    var opacity: Float = 1
    var hardness: Float = 0.5
    var falloff = BrushFalloff.smooth
    var spacing: Float = 0.2
    var pressureRadius: Float = 0
    var pressureStrength: Float = 1
    /// A project texture that shapes each dab.
    var stamp: String?
    var mirror: [String] = []
    var radial = 1
    var axis = "y"
    /// The value a stroke on a mask paints toward.
    var maskValue: Float = 1
    /// Paint the connected front patch and first opposing exit face behind each dab within `depth` (0 uses twice the radius).
    var paintThrough = false
    /// Maximum distance in metres behind a dab when `paintThrough` is on; 0 means twice the radius.
    var depth: Float = 0
    /// Lay separate dabs spaced along a drag without interpolating between them.
    var dots = false

    static let radii: ClosedRange<Float> = 0.0005...5

    var values: PaintValues {
        var v = PaintValues()
        if channels.contains(.color) { v.color = color }
        if channels.contains(.roughness) { v.roughness = roughness }
        if channels.contains(.metallic) { v.metallic = metallic }
        if channels.contains(.height) { v.height = height }
        if channels.contains(.occlusion) { v.occlusion = occlusion }
        if channels.contains(.emission) { v.emission = emission }
        return v
    }

    var symmetry: BrushSymmetry { BrushSymmetry(mirror: mirror, radial: radial, axis: axis) }

    /// The stroke this brush starts, with no samples yet.
    func stroke(clone: V3?, mask: Bool) -> PaintStroke {
        let brush = BrushStroke(radius: radius, strength: strength, falloff: falloff, hardness: hardness, spacing: spacing,
                                pressureRadius: pressureRadius, pressureStrength: pressureStrength, symmetry: symmetry)
        return PaintStroke(brush: brush, tool: tool == .paint ? nil : tool, values: mask || tool != .paint ? nil : values,
                           mask: mask ? maskValue : nil, opacity: opacity == 1 ? nil : opacity,
                           stamp: stamp.map { PaintStamp(texture: $0) }, clone: tool == .clone ? clone : nil,
                           paintThrough: paintThrough ? true : nil,
                           depth: paintThrough && depth > 0 ? depth : nil,
                           dots: dots ? true : nil)
    }

    /// Take the values an eyedropper read.
    mutating func pick(_ v: PaintValues) {
        if let c = v.color { color = c }
        if let r = v.roughness { roughness = r }
        if let m = v.metallic { metallic = m }
        if let h = v.height { height = h }
        if let o = v.occlusion { occlusion = o }
        if let e = v.emission { emission = e }
    }
}

/// The fields of a new paint document, as paintSurface takes them.
struct PaintDraft: Equatable {
    var name = ""
    var size = 2048
    var part: Int?
    var color = V3(repeating: 0.214)
    var roughness: Float = 0.5
    var metallic: Float = 0

    static let sizes = [512, 1024, 2048, 4096]
}

/// A point of the painted surface, in the object's own space.
struct PaintHit: Equatable {
    var point: V3
    var normal: V3
}

/// Radius or strength being changed by dragging with a key held.
struct PaintAdjust: Equatable {
    enum Kind: Equatable { case radius, strength }
    var kind: Kind
    var start: V2
    var value: Float
    var hit: PaintHit?
}

/// Paint mode on one object: the document it paints, the brush, and what
/// the pointer is over. Never saved; every change goes through the paint
/// document functions paintSurface and paintStrokes use.
struct PaintMode: Equatable {
    let entity: String
    /// The open document's name, or nil while the panel offers to make one.
    var document: String?
    var brush = PaintBrush()
    /// The layer strokes go on.
    var layer: String?
    /// Strokes go on the layer's mask.
    var onMask = false
    /// One map shown alone, or nil for the whole material.
    var shown: PaintShownMap?
    /// Pointer in view points.
    var cursor: V2?
    /// The surface under the pointer.
    var hover: PaintHit?
    /// Where a clone stroke copies from.
    var cloneSource: V3?
    /// The next click picks values off the surface.
    var picking = false
    var adjust: PaintAdjust?
    var draft = PaintDraft()
    /// Documents painting this object's mesh, by name.
    var documents: [String] = []
}

/// A document open in Studio: its canvas, the textures the viewport shows,
/// and the document bytes as last written or read, to notice an agent's edits.
@MainActor final class OpenPaint {
    let name: String
    let folder: String
    let root: URL
    let source: String
    let canvas: SurfacePaintCanvas
    let display: SurfacePaintDisplay
    var bytes: Data
    /// The stroke under the pen, and the canvas before it began.
    var stroke: SurfacePaintStroke?
    var before: (revision: PaintRevision, bytes: Data)?

    init(name: String, folder: String, root: URL, source: String, canvas: SurfacePaintCanvas, bytes: Data) throws {
        self.name = name
        self.folder = folder
        self.root = root
        self.source = source
        self.canvas = canvas
        display = try SurfacePaintDisplay(canvas: canvas)
        self.bytes = bytes
    }
}

/// The documents Studio has open. Every stroke is written to disk when it
/// ends, so dropping one loses nothing; it is only built again.
@MainActor final class PaintBook {
    static let kept = 4
    private(set) var open: [OpenPaint] = []
    /// The object whose modeling display last carried the brush ring.
    var ringed: String?

    func find(_ name: String, root: URL) -> OpenPaint? {
        open.last { $0.name == name && $0.root == root }
    }

    func keep(_ entry: OpenPaint) {
        open.removeAll { $0.name == entry.name && $0.root == entry.root }
        open.append(entry)
        if open.count > Self.kept { open.removeFirst(open.count - Self.kept) }
    }

    func drop(_ name: String, root: URL) { open.removeAll { $0.name == name && $0.root == root } }

    func clear() { open.removeAll() }
}

/// One undo step of painting: the document before and after, and the canvas
/// at both ends so undo swaps tiles back instead of replaying strokes.
struct PaintStep {
    let name: String
    let folder: String
    let root: URL
    let before, after: Data
    let revisions: (before: PaintRevision, after: PaintRevision)?
    /// Tile bytes this step alone keeps alive.
    let tileBytes: Int
}
#endif
