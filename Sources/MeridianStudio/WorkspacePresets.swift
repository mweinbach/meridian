#if os(macOS)
import Foundation
import Meridian
import SwiftUI

/// Named session-only Studio panel and mode layouts.
enum WorkspacePreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case layout
    case modeling
    case sculpting
    case lookdev
    case animation
    case compositing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .layout: "Layout"
        case .modeling: "Modeling"
        case .sculpting: "Sculpting"
        case .lookdev: "Lookdev"
        case .animation: "Animation"
        case .compositing: "Compositing"
        }
    }

    var symbol: String {
        switch self {
        case .layout: "rectangle.3.group"
        case .modeling: "cube.transparent"
        case .sculpting: "scribble.variable"
        case .lookdev: "circle.hexagongrid"
        case .animation: "timeline.selection"
        case .compositing: "camera.filters"
        }
    }

    var summary: String {
        switch self {
        case .layout: "Outliner, Inspector, and Raster viewport"
        case .modeling: "Mesh editing tools with Outliner and Inspector"
        case .sculpting: "Focused viewport with Sculpt mode and Inspector"
        case .lookdev: "Material library, live grade, and Rendered viewport"
        case .animation: "Timeline, Drivers, and Pose mode when rigged"
        case .compositing: "Look & Grade panel, live grade, and Asset Browser"
        }
    }
}

extension Editor {
    /// Exit every active specialized edit mode and return to object mode.
    func leaveActiveEditModes(keeping kept: String? = nil) {
        if kept != "mesh", meshEdit != nil { leaveMeshEdit() }
        if kept != "sculpt", sculptMode != nil { leaveSculptMode() }
        if kept != "paint", paintMode != nil { leavePaintMode() }
        if kept != "pose", poseMode != nil { exitPoseMode() }
        if kept != "bone", boneEdit != nil { leaveBoneEdit() }
        if kept != "weight", weightPaint != nil { leaveWeightPaint() }
        if kept != "groom", groomMode != nil { leaveGroomMode() }
        if kept != "curve", curveEdit != nil { leaveCurveEdit() }
        if tool == .sculpt { tool = .move }
    }

    /// Reconfigure open panels, drawers, and active mode for `preset`.
    /// Default launch state stays untouched until a preset is applied.
    func applyWorkspacePreset(_ preset: WorkspacePreset) {
        guard !playing else { return }
        finishGesture()
        activeWorkspacePreset = preset

        showingDirector = false
        showingDrivers = false
        showingCompositor = false
        showingMission = false
        showingMaterials = false
        shots.showingShots = false
        shots.showingEdit = false

        switch preset {
        case .layout:
            leaveActiveEditModes()
            showingOutliner = true
            showingInspector = true
            showingTimeline = false
            showingAssetBrowser = false
            if viewportRender.mode != .raster { viewportRender.mode = .raster }

        case .modeling:
            leaveActiveEditModes(keeping: "mesh")
            showingOutliner = true
            showingInspector = true
            showingTimeline = false
            showingAssetBrowser = false
            if viewportRender.mode != .raster { viewportRender.mode = .raster }
            if meshEdit == nil, canEnterMeshEdit { enterMeshEdit() }

        case .sculpting:
            leaveActiveEditModes(keeping: "sculpt")
            showingOutliner = false
            showingInspector = true
            showingTimeline = false
            showingAssetBrowser = false
            if viewportRender.mode != .raster { viewportRender.mode = .raster }
            if sculptMode == nil, canSculpt { enterSculptMode() }

        case .lookdev:
            leaveActiveEditModes()
            showingOutliner = true
            showingInspector = true
            showingMaterials = true
            showingTimeline = false
            showingAssetBrowser = false
            viewportRender.liveGrade = true
            if MetalRayRenderer.isSupported {
                viewportRender.mode = .pathTrace
            }

        case .animation:
            leaveActiveEditModes(keeping: "pose")
            showingOutliner = true
            showingInspector = true
            showingTimeline = true
            showingAssetBrowser = false
            showingDrivers = true
            if sequence == nil, let first = game.cutscenes.keys.sorted().first {
                sequenceName = first
                sequenceTick = 0
            }
            if poseMode == nil, canPose { enterPoseMode() }

        case .compositing:
            leaveActiveEditModes()
            showingOutliner = false
            showingInspector = true
            showingCompositor = true
            showingTimeline = false
            showingAssetBrowser = true
            viewportRender.liveGrade = true
        }
        invalidate()
    }
}

/// Compact workspace preset switcher placed inside the bottom-left status bar.
struct WorkspacePresetMenu: View {
    @ObservedObject var editor: Editor

    var body: some View {
        Menu {
            ForEach(WorkspacePreset.allCases) { preset in
                Button {
                    editor.applyWorkspacePreset(preset)
                } label: {
                    if editor.activeWorkspacePreset == preset {
                        Label(preset.title, systemImage: "checkmark")
                    } else {
                        Label(preset.title, systemImage: preset.symbol)
                    }
                }
            }
        } label: {
            Label(editor.activeWorkspacePreset.title, systemImage: editor.activeWorkspacePreset.symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(editor.activeWorkspacePreset == .layout ? Ink.muted : Ink.mint)
                .padding(.horizontal, 6).frame(height: 19)
                .background(editor.activeWorkspacePreset == .layout ? Color.white.opacity(0.05) : Ink.mint.opacity(0.15),
                            in: RoundedRectangle(cornerRadius: 4))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(editor.playing)
        .help("Switch workspace preset (\(editor.activeWorkspacePreset.title))")
    }
}
#endif
