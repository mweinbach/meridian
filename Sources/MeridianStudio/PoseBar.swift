#if os(macOS)
import SwiftUI

/// Stage-bar controls while posing: tool, space, overlay and IK options.
struct PoseBar: View {
    @ObservedObject var editor: Editor

    var body: some View {
        let mode = editor.posed
        HStack(spacing: 3) {
            ForEach(Tool.allCases.filter { $0 != .sculpt }, id: \.self) { tool in
                let key = [Tool.move: "G", .rotate: "R", .scale: "S"][tool].map { "  \($0)" } ?? ""
                GlyphButton(tool.icon, "\(tool.rawValue) bones\(key)", active: tool == editor.tool) { editor.activate(tool) }
            }
            Divider().frame(height: 16).padding(.horizontal, 5)
            Menu {
                ForEach(PoseSpace.allCases) { space in Button(space.rawValue) { update { $0.space = space } } }
            } label: { Text(mode?.space.rawValue ?? "Local") }
                .menuStyle(.borderlessButton).fixedSize().help("Space for the gizmo and axis keys")
            GlyphButton("square.3.layers.3d.top.filled", "Bones in front of the mesh", active: mode?.inFront == true) { update { $0.inFront.toggle() } }
            GlyphButton("circle.dashed", "Onion skin: ghosts at the previous and next keys", active: mode?.onion == true) { update { $0.onion.toggle() } }
            Divider().frame(height: 16).padding(.horizontal, 5)
            GlyphButton("point.topleft.down.to.point.bottomright.curvepath", "IK drag: move the active bone's chain to the pointer",
                        active: mode?.ik.enabled == true) { update { $0.ik.enabled.toggle() } }
            if let ik = mode?.ik, ik.enabled {
                Stepper(value: Binding(get: { ik.chain }, set: { v in update { $0.ik.chain = v } }), in: 2...PoseConstraintLimit.chain) {
                    Text("\(ik.chain) bones").monospacedDigit()
                }.controlSize(.mini).fixedSize().help("Bones the IK drag moves, the dragged one included")
                Menu {
                    Button("No pole") { update { $0.ik.pole = .none } }
                    Button("Keep the bend") { update { $0.ik.pole = .bend } }
                    let others = editor.game.entities.keys.sorted().filter { $0 != mode?.entity }
                    if !others.isEmpty {
                        Divider()
                        ForEach(others, id: \.self) { id in Button("Toward \(id)") { update { $0.ik.pole = .entity(id) } } }
                    }
                } label: { Text(poleTitle(ik.pole)) }.menuStyle(.borderlessButton).fixedSize().help("Where the chain's middle bends toward")
                Menu {
                    ForEach(IKOutput.allCases, id: \.self) { output in Button(output.rawValue) { update { $0.ik.output = output } } }
                } label: { Text(ik.output.rawValue) }.menuStyle(.borderlessButton).fixedSize()
                    .help("Write the solved rotations as keys, or place an IK constraint that keeps solving")
            }
            Divider().frame(height: 16).padding(.horizontal, 5)
            GlyphButton("scope", "Frame bones  F", action: editor.frameBones)
            GlyphButton("figure.stand", "Leave pose mode  P", active: true, action: editor.exitPoseMode)
        }
    }

    private func update(_ change: (inout PoseMode) -> Void) {
        guard var mode = editor.poseMode else { return }
        change(&mode)
        editor.poseMode = mode
    }

    private func poleTitle(_ pole: IKPole) -> String {
        switch pole {
        case .none: "No pole"
        case .bend: "Keep bend"
        case .entity(let id): "Pole \(id)"
        }
    }
}

enum PoseConstraintLimit { static let chain = 8 }
#endif
