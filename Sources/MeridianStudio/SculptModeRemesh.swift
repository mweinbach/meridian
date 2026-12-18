#if os(macOS)
import Foundation
import Meridian
import SwiftUI

/// Which rebuild path the Remesh panel runs.
enum SculptRemeshMode: String, CaseIterable, Equatable {
    case voxel, quads, subdivide

    var title: String {
        switch self {
        case .voxel: "Voxel"
        case .quads: "Quads"
        case .subdivide: "Subdivide"
        }
    }
}

enum SculptVoxelSizing: String, CaseIterable, Equatable {
    case size, resolution, faces

    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

enum SculptQuadSizing: String, CaseIterable, Equatable {
    case quads, edgeLength

    var title: String { self == .quads ? "Quads" : "Edge" }
}

/// Settings for extracting the masked part of a sculpt, matching `sculptExtract`.
struct SculptExtractDraft: Codable, Equatable {
    var name = ""
    var path = ""
    var thickness: Float = 0.01
    var subdivide = 0
}

extension Editor {
    /// Proposed quad edge length when switching quad remesh to edge-length sizing.
    var proposedEdgeLength: Float {
        guard let sculpt = sculptMode.flatMap({ game.sculpt($0.name) }) else { return 0.02 }
        return max(1e-4, sculpt.edgeLength * 4)
    }

    /// `QuadRemeshOptions` matching `sculptRemesh` in the agent.
    func quadRemeshOptions(_ draft: SculptRemeshDraft) -> QuadRemeshOptions {
        var options = QuadRemeshOptions(
            adaptive: draft.adaptive,
            sharpAngle: draft.quadSharpAngle * .pi / 180,
            symmetry: draft.symmetry
        )
        switch draft.quadSizing {
        case .quads: options.quads = draft.quads
        case .edgeLength: options.edgeLength = draft.edgeLength ?? proposedEdgeLength
        }
        return options
    }

    /// Apply the Remesh panel's chosen mode (voxel, quad retopology or subdivide) as one undo step.
    func applySculptRemesh() {
        guard let mode = sculptMode else { return }
        let draft = mode.remesh
        switch draft.mode {
        case .voxel:
            let options = voxelOptions(draft)
            if draft.subdivide > 0 {
                sculptEdit("Voxel remesh", .voxelRemesh(options, subdivide: draft.subdivide))
            } else {
                sculptEdit("Voxel remesh", .remesh(options))
            }
            changeSculptMode(store: false) { $0.remesh.plan = nil }
        case .quads:
            sculptEdit("Quad remesh", .quadRemesh(quadRemeshOptions(draft), subdivide: draft.subdivide))
        case .subdivide:
            sculptEdit("Subdivide sculpt", .subdivide(draft.subdivideLevels))
        }
    }
}

/// Full Remesh section: voxel (size/resolution/faces, project, smooth, adaptivity, symmetry, sharp angle, subdivide),
/// quad remesh in place (quads/edgeLength, adaptive, sharp angle, symmetry, subdivide), subdivide alone, and Retopologise.
struct SculptRemeshSection: View {
    @ObservedObject var editor: Editor
    let mode: SculptMode

    var body: some View {
        let draft = mode.remesh
        Picker("Kind", selection: Binding(get: { draft.mode }, set: { v in
            editor.changeSculptMode(store: false) { $0.remesh.mode = v; $0.remesh.plan = nil }
        })) {
            ForEach(SculptRemeshMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented).controlSize(.small)
        switch draft.mode {
        case .voxel: voxelControls(draft)
        case .quads: quadControls(draft)
        case .subdivide: subdivideControls(draft)
        }
        Divider().padding(.vertical, 3)
        Stepper("Cage of \(draft.quads.formatted()) quads", value: Binding(get: { draft.quads }, set: { n in
            editor.changeSculptMode(store: false) { $0.remesh.quads = n }
        }), in: 6...120_000, step: 250).controlSize(.small)
        Button("Retopologise") { editor.retopologizeSculpt() }.controlSize(.small)
            .help("A new polygon cage object beside the sculpt (uses symmetry, adaptive and sharp angle above)")
    }

    @ViewBuilder private func voxelControls(_ draft: SculptRemeshDraft) -> some View {
        let base = editor.proposedVoxelSize
        let size = draft.size ?? base
        Picker("By", selection: Binding(get: { draft.sizing }, set: { v in
            editor.changeSculptMode(store: false) { $0.remesh.sizing = v; $0.remesh.plan = nil }
        })) {
            ForEach(SculptVoxelSizing.allCases, id: \.self) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented).controlSize(.small)
        switch draft.sizing {
        case .size:
            sculptSlider("Voxel · m", size, max(1e-5, base / 20)...max(base * 20, 1e-3)) { v in
                editor.changeSculptMode(store: false) { $0.remesh.size = v; $0.remesh.plan = nil }
            }
        case .resolution:
            Stepper("Resolution \(draft.resolution)", value: Binding(get: { draft.resolution }, set: { n in
                editor.changeSculptMode(store: false) { $0.remesh.resolution = n; $0.remesh.plan = nil }
            }), in: 4...2048, step: 16).controlSize(.small)
        case .faces:
            Stepper("Faces \(draft.faces.formatted())", value: Binding(get: { draft.faces }, set: { n in
                editor.changeSculptMode(store: false) { $0.remesh.faces = n; $0.remesh.plan = nil }
            }), in: 8...1_048_576, step: 2000).controlSize(.small)
        }
        sculptSlider("Project", draft.project, 0...1) { v in
            editor.changeSculptMode(store: false) { $0.remesh.project = v }
        }.help("Pull vertices toward the old surface, 0...1")
        Stepper("Smooth \(draft.smooth)", value: Binding(get: { draft.smooth }, set: { n in
            editor.changeSculptMode(store: false) { $0.remesh.smooth = n }
        }), in: 0...100).controlSize(.small)
        sculptSlider("Adaptivity", draft.adaptivity, 0...1) { v in
            editor.changeSculptMode(store: false) { $0.remesh.adaptivity = v }
        }.help("Merge quads in flat areas")
        symmetryPicker(draft.symmetry)
        sculptToggle("Keep sharp edges", draft.sharpAngle != nil, hint: "Preserve creases bent more than the angle") { on in
            editor.changeSculptMode(store: false) { $0.remesh.sharpAngle = on ? 40 : nil }
        }
        if let angle = draft.sharpAngle {
            sculptSlider("Sharp · °", angle, 0...180) { v in editor.changeSculptMode(store: false) { $0.remesh.sharpAngle = v } }
        }
        Stepper("Subdivide after \(draft.subdivide)", value: Binding(get: { draft.subdivide }, set: { n in
            editor.changeSculptMode(store: false) { $0.remesh.subdivide = n }
        }), in: 0...6).controlSize(.small)
        HStack {
            Button("Preview") { editor.planSculptRemesh() }.help("Count what the remesh makes, and show its cells under the pointer")
            Button("Remesh") { editor.applySculptRemesh() }.help("One even skin of quads; the mask and face groups carry over")
        }.controlSize(.small)
        if let plan = draft.plan {
            sculptNote("\(plan.vertices.formatted()) vertices, \(plan.faces.formatted()) faces, lattice \(plan.cells.map(String.init).joined(separator: " × "))")
        }
    }

    @ViewBuilder private func quadControls(_ draft: SculptRemeshDraft) -> some View {
        let baseEdge = editor.proposedEdgeLength
        let edge = draft.edgeLength ?? baseEdge
        Picker("By", selection: Binding(get: { draft.quadSizing }, set: { v in
            editor.changeSculptMode(store: false) { $0.remesh.quadSizing = v }
        })) {
            ForEach(SculptQuadSizing.allCases, id: \.self) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented).controlSize(.small)
        if draft.quadSizing == .quads {
            Stepper("Quads \(draft.quads.formatted())", value: Binding(get: { draft.quads }, set: { n in
                editor.changeSculptMode(store: false) { $0.remesh.quads = n }
            }), in: 6...120_000, step: 250).controlSize(.small)
        } else {
            sculptSlider("Edge · m", edge, max(1e-5, baseEdge / 20)...max(baseEdge * 20, 1e-3)) { v in
                editor.changeSculptMode(store: false) { $0.remesh.edgeLength = v }
            }
        }
        sculptSlider("Adaptive", draft.adaptive, 0...1) { v in
            editor.changeSculptMode(store: false) { $0.remesh.adaptive = v }
        }.help("Smaller quads where the surface bends")
        sculptSlider("Sharp · °", draft.quadSharpAngle, 3...180) { v in
            editor.changeSculptMode(store: false) { $0.remesh.quadSharpAngle = v }
        }
        symmetryPicker(draft.symmetry)
        Stepper("Subdivide after \(draft.subdivide)", value: Binding(get: { draft.subdivide }, set: { n in
            editor.changeSculptMode(store: false) { $0.remesh.subdivide = n }
        }), in: 0...6).controlSize(.small)
        Button("Quad remesh") { editor.applySculptRemesh() }.controlSize(.small)
            .help("Retopologise in place, keeping masks and face groups")
    }

    @ViewBuilder private func subdivideControls(_ draft: SculptRemeshDraft) -> some View {
        Stepper("Levels \(draft.subdivideLevels)", value: Binding(get: { draft.subdivideLevels }, set: { n in
            editor.changeSculptMode(store: false) { $0.remesh.subdivideLevels = n }
        }), in: 1...6).controlSize(.small)
        if let size = try? editor.game.sculptSize(from: .sculpt(mode.name), subdivide: draft.subdivideLevels) {
            sculptNote("Result: \(size.vertices.formatted()) vertices, \(size.faces.formatted()) faces")
        }
        Button("Subdivide") { editor.applySculptRemesh() }.controlSize(.small)
            .help("Apply Catmull-Clark subdivision in place without remeshing")
    }

    private func symmetryPicker(_ current: String?) -> some View {
        Picker("Symmetry", selection: Binding(get: { current ?? "" }, set: { v in
            editor.changeSculptMode(store: false) { $0.remesh.symmetry = v.isEmpty ? nil : v; $0.remesh.plan = nil }
        })) {
            Text("Off").tag("")
            Text("X").tag("x")
            Text("Y").tag("y")
            Text("Z").tag("z")
        }.pickerStyle(.segmented).controlSize(.small)
    }
}

/// Extract controls inside the Mask panel, matching `sculptExtract` (`as`, `path`, `thickness`, `subdivide`).
struct SculptExtractSection: View {
    @ObservedObject var editor: Editor
    let mode: SculptMode

    var body: some View {
        let draft = mode.extract
        Divider().padding(.vertical, 3)
        HStack(spacing: 6) {
            Text("As").foregroundStyle(Ink.muted).frame(width: 44, alignment: .leading)
            TextField("\(mode.entity) extract", text: Binding(get: { draft.name }, set: { v in
                editor.changeSculptMode(store: false) { $0.extract.name = v }
            })).textFieldStyle(.roundedBorder).controlSize(.small)
        }
        HStack(spacing: 6) {
            Text("Path").foregroundStyle(Ink.muted).frame(width: 44, alignment: .leading)
            TextField("Sculpts/<name>.sculpt", text: Binding(get: { draft.path }, set: { v in
                editor.changeSculptMode(store: false) { $0.extract.path = v }
            })).textFieldStyle(.roundedBorder).controlSize(.small)
        }
        sculptSlider("Shell · m", draft.thickness, -0.1...0.1) { v in
            editor.changeSculptMode(store: false) { $0.extract.thickness = v }
        }.help("0 for an open sheet, positive outward, negative inward")
        Stepper("Subdivide \(draft.subdivide)", value: Binding(get: { draft.subdivide }, set: { n in
            editor.changeSculptMode(store: false) { $0.extract.subdivide = n }
        }), in: 0...6).controlSize(.small)
        Button("Extract masked part") { editor.extractSculptMask() }.controlSize(.small)
            .help("A new sculpt and object from faces masked a half or more")
    }
}
#endif
