#if os(macOS)
import Foundation
import CoreGraphics
import Meridian

@MainActor extension Editor {
    var selectedGradeClip: (index: Int, clip: EditClip)? {
        guard let edit = openEdit, let index = shots.clip, edit.clips.indices.contains(index) else { return nil }
        return (index, edit.clips[index])
    }

    func openGrade(_ scope: GradeScope) {
        gradeScope = scope
        showingInspector = true
        showingDirector = false
        showingDrivers = false
        shots.showingShots = false
        showingCompositor = true
    }
}

extension GradeScope {
    @MainActor func title(in editor: Editor) -> String? {
        switch self {
        case .scene: return rawValue
        case .shot: return editor.activeShot.map { "Shot · \($0.name)" }
        case .clip:
            guard let target = editor.selectedGradeClip, let edit = editor.shots.edit else { return nil }
            return "\(edit) · Clip \(target.index + 1) · \(target.clip.label)"
        case .master:
            guard editor.openEdit != nil, let edit = editor.shots.edit else { return nil }
            return "Master · \(edit)"
        }
    }

    /// Stay at the edit playhead when possible. A selected clip may be elsewhere in the cut.
    @MainActor func editPreview(in editor: Editor) -> (edit: Edit, tick: Int, clip: Int?)? {
        guard self == .clip || self == .master, let edit = editor.openEdit,
              let timeline = editor.openEditTimeline else { return nil }
        guard timeline.duration > 0 else { return nil }
        let tick = min(max(0, editor.shots.editTick), timeline.duration - 1)
        if self == .master { return (edit, tick, nil) }
        guard let index = editor.selectedGradeClip?.index else { return nil }
        let span = timeline.spans[index]
        let visible = timeline.layers(at: tick).contains { $0.clip == index && $0.weight > 0 }
        return (edit, visible ? tick : span.record.lowerBound + span.length / 2, index)
    }
}

extension CompositorOperations {
    nonisolated static func editTransform(master: CompositeStack?, scene: CompositeStack?) -> DisplayTransform {
        let display = master ?? scene
        guard display?.isEnabled == true, let transform = display?.transform, transform.isSDR else { return .filmic }
        return transform
    }

    /// Render the actual timeline twice, bypassing only the selected grade for
    /// "before". EditPlayer also handles inherited grades, retiming and dissolves.
    nonisolated static func renderEditPreview(_ game: Game, edit: Edit, tick: Int, clip: Int?,
                                              exposure: Float, assetRoot: URL,
                                              width: Int = 256, height: Int = 144, frameIndex: Int? = nil) throws -> PreviewImages {
        let settings = try RenderSettings(width: width, height: height, exposure: exposure)
        let renderer = try FrameRenderer.portable(.software, samples: 1, bounces: 1)
        func picture(_ cut: Edit) throws -> CGImage {
            let player = try EditPlayer(game, edit: cut)
            for _ in 0..<tick {
                try Task.checkCancellation()
                player.skip()
            }
            let frame = try player.picture(renderer, settings: settings, display: true, frameIndex: frameIndex, assetRoot: assetRoot)
            let transform = editTransform(master: cut.grade, scene: game.environment.grade)
            let rgb = transform.rgb8(frame, settings: settings)
            return cgImage(rgb: rgb, width: width, height: height)
        }
        var before = edit
        if let clip {
            guard before.clips.indices.contains(clip) else { throw StudioError.message("Select a clip to preview.") }
            before.clips[clip].grade = nil
        } else {
            before.grade = nil
        }
        return try PreviewImages(before: picture(before), after: picture(edit), width: width, height: height)
    }
}
#endif
