#if os(macOS)
import Foundation
import Meridian

/// Brush settings kept between grooming strokes in Studio. Converted straight
/// into a `GroomStroke` so Studio and `groomStrokes` run the exact same code.
struct GroomBrush: Equatable {
    var tool = GroomTool.comb
    /// Brush radius in meters, in the groom's own local space.
    var radius: Float = 0.04
    /// Brush strength in 0...1.
    var strength: Float = 0.6
    var falloff = BrushFalloff.smooth
    var hardness: Float = 0
    var spacing: Float = 0.2
    var pressureRadius: Float = 0
    var pressureStrength: Float = 1
    var mirror: [String] = []
    var radial = 1
    var axis = "y"
    /// Signed length delta in meters for `length`.
    var amount: Float = 0.02
    /// Guides per square meter for `add`.
    var density: Float = 2000
    /// Seed incremented after each `add` stroke so repeated dabs stay deterministic.
    var seed: UInt64 = 1
    /// Keep moved points of `comb`, `puff`, `smooth`, `clump` and `part` outside the scalp.
    var collision = true

    static let radii: ClosedRange<Float> = 0.0005...5

    var symmetry: BrushSymmetry { BrushSymmetry(mirror: mirror, radial: radial, axis: axis) }

    /// Build the engine `GroomStroke` with empty samples (live dragging feeds them via `GroomSession`).
    func stroke(view: InspectionView? = nil) -> GroomStroke {
        let brush = BrushStroke(
            radius: radius, strength: strength, falloff: falloff, hardness: hardness,
            spacing: spacing, pressureRadius: pressureRadius, pressureStrength: pressureStrength,
            symmetry: symmetry
        )
        return GroomStroke(
            tool: tool,
            brush: brush,
            amount: tool == .length ? amount : nil,
            density: tool == .add ? density : nil,
            seed: tool == .add ? seed : nil,
            view: tool == .cut ? view : nil,
            collision: collision ? nil : false
        )
    }
}

/// Palette metadata for each grooming tool.
struct GroomToolEntry: Equatable {
    let tool: GroomTool
    let title: String
    let symbol: String
    let key: String
    let keyCode: UInt16
    let hint: String

    static let all: [GroomToolEntry] = [
        GroomToolEntry(tool: .comb, title: "Comb", symbol: "wind", key: "1", keyCode: 18,
                       hint: "Move guide points along the stroke, keeping roots and segment lengths"),
        GroomToolEntry(tool: .length, title: "Length", symbol: "arrow.up.and.down", key: "2", keyCode: 19,
                       hint: "Grow or shrink guides along their own direction by amount"),
        GroomToolEntry(tool: .cut, title: "Cut", symbol: "scissors", key: "3", keyCode: 20,
                       hint: "Cut guides where they cross the brush in the view"),
        GroomToolEntry(tool: .puff, title: "Puff", symbol: "arrow.up.to.line", key: "4", keyCode: 21,
                       hint: "Lift guides away from the surface near the root"),
        GroomToolEntry(tool: .smooth, title: "Smooth", symbol: "water.waves", key: "5", keyCode: 23,
                       hint: "Relax bends inside each guide, keeping roots and lengths"),
        GroomToolEntry(tool: .clump, title: "Clump", symbol: "arrow.down.right.and.arrow.up.left", key: "6", keyCode: 22,
                       hint: "Pull nearby guide tips toward their local center"),
        GroomToolEntry(tool: .part, title: "Part", symbol: "arrow.left.and.right", key: "7", keyCode: 26,
                       hint: "Push guides away from the stroke line on both sides"),
        GroomToolEntry(tool: .add, title: "Add", symbol: "plus.circle", key: "8", keyCode: 28,
                       hint: "Plant new guides interpolated from nearest neighbors"),
        GroomToolEntry(tool: .delete, title: "Delete", symbol: "minus.circle", key: "9", keyCode: 25,
                       hint: "Remove guides whose roots are under the brush"),
    ]
}

/// Pointer hit in the groom entity's local space.
struct GroomHit: Equatable {
    var point: V3
    var normal: V3
    /// True when the ray met the surface mesh directly rather than the fallback view plane.
    var onSurface: Bool
}

/// Radius or strength adjustment while holding `F` or `Shift+F`.
struct GroomAdjust: Equatable {
    enum Kind: Equatable { case radius, strength }
    var kind: Kind
    var start: V2
    var value: Float
    var hit: GroomHit?
}

/// Studio state while grooming one `HairGroom` entity. Never saved to the scene.
struct GroomMode: Equatable {
    /// Entity holding the groom asset being brushed.
    var entity: String
    /// Groom asset key (`entity.mesh`).
    var name: String
    /// Optional sibling/parent entity carrying the scalp or body mesh (for drawing the brush ring).
    var surfaceEntity: String?
    /// Surface asset key used to build `GroomSurface`.
    var surfaceKey: String?
    /// Other groom entities attached to the same character, for quick switching.
    var candidates: [String] = []
    var brush = GroomBrush()
    var cursor: V2?
    var hover: GroomHit?
    var adjust: GroomAdjust?
}

/// Mutable runtime state of an active groom mode session: cached surface, live
/// stroke evaluator, last saved bytes (for agent sync), and preview mesh.
@MainActor final class GroomBench {
    let name: String
    let entity: String
    let path: String
    let root: URL
    var surfaceKey: String?
    var surface: GroomSurface
    var bytes: Data
    var session: GroomSession?
    var recordedSamples: [BrushSample] = []
    var beforeBytes: Data?
    var previewMesh: Mesh?
    var lastStroke: GroomStroke?
    /// Entity whose `ModelingDisplay` last carried the groom brush ring.
    var ringed: String?
    /// Entity whose mesh was temporarily overridden by `previewMesh`.
    var presented: String?

    init(name: String, entity: String, path: String, root: URL, surfaceKey: String?, surface: GroomSurface, bytes: Data) {
        self.name = name
        self.entity = entity
        self.path = path
        self.root = root
        self.surfaceKey = surfaceKey
        self.surface = surface
        self.bytes = bytes
    }
}

/// One undoable groom edit: the encoded `.groom.json` bytes before and after.
struct GroomStep {
    let name: String
    let path: String
    let root: URL
    let before, after: Data
}
#endif
