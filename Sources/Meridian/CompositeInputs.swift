import Foundation

/// Compositor files are relative paths in the grade, independent of the
/// registered asset library. Use the same live graph as the evaluator.
private struct CompositeInputs {
    var paths = Set<String>()
    var includeDisabled = false

    mutating func add(_ grade: CompositeStack?) {
        guard let grade, includeDisabled || grade.isEnabled else { return }
        paths.formUnion(grade.lutPaths(includeDisabled: includeDisabled))
        guard let graph = grade.graph else { return }
        let nodes = includeDisabled ? graph.nodes : graph.activeNodes
        for node in nodes where node.kind == .image {
            if let path = node.path { paths.insert(path) }
        }
    }
}

extension Game {
    /// Every stored look can be selected later, even an unused environment
    /// preset or an edit that is not currently open in Studio.
    func compositePaths(includeDisabled: Bool = false) -> Set<String> {
        var inputs = CompositeInputs(includeDisabled: includeDisabled)
        inputs.add(environment.grade)
        for preset in environmentPresets.values { inputs.add(preset.grade) }
        for sequence in cutscenes.values {
            for shot in sequence.shots ?? [] { inputs.add(shot.grade) }
        }
        for edit in edits.values {
            inputs.add(edit.grade)
            for clip in edit.pictureClips { inputs.add(clip.grade) }
        }
        return inputs.paths
    }

    /// The selected job can override scene, shot and clip looks. Snapshot and
    /// hash the same inputs, including grades supplied only by the job.
    func compositePaths(for plan: RenderJobPlan) throws -> Set<String> {
        var inputs = CompositeInputs()
        if RenderEdit.handles(plan) {
            let edit = try RenderEdit.edit(for: plan, in: self)
            if !plan.contactSheet {
                inputs.add(Compositor.activeEditGrade(item: plan.item.grade, edit: edit.grade))
                if plan.item.grade != nil { return inputs.paths }
            }
            let timeline = try edit.timeline(cutscenes, videos: videos)
            for span in timeline.allSpans {
                let clip = span.clip
                if clip.grade != nil || clip.video != nil {
                    inputs.add(clip.grade)
                    continue
                }
                guard let sequence = cutscenes[clip.sequence] else { continue }
                if let name = clip.shot, let shot = sequence.shot(named: name) {
                    let look = shot.base(environment, presets: environmentPresets) ?? environment
                    inputs.add(Compositor.activeClipGrade(item: nil, clip: nil, shot: shot.grade, environment: look.grade))
                    continue
                }
                // Unpinned clips follow the environment of the shots they cross,
                // including the outgoing side of a dissolve. Stills sample once.
                let range: Range<Int>
                if plan.animatic || plan.contactSheet {
                    let tick = span.source.lowerBound + span.source.count / 2
                    range = tick..<(tick + 1)
                } else {
                    range = span.source.lowerBound..<(span.source.upperBound + timeline.tailSourceTicks(span.index))
                }
                var covered = 0
                for shot in sequence.shots ?? [] where shot.range.overlaps(range) {
                    let look = shot.base(environment, presets: environmentPresets) ?? environment
                    inputs.add(look.grade)
                    covered += shot.range.clamped(to: range).count
                }
                if covered < range.count { inputs.add(environment.grade) }
            }
        } else {
            let sequence = plan.item.sequence.flatMap { cutscenes[$0] }
            let shot = plan.item.shot.flatMap { sequence?.shot(named: $0) }
            // Capture happens before RenderSequence.prepare starts playback.
            // A sequence without a pinned shot uses its opening environment.
            let start = sequence?.shotIndex(at: plan.startTick).flatMap { sequence?.shots?[$0] }
            let look = shot ?? (plan.item.cache == nil ? start : nil)
            let env = look?.base(environment, presets: environmentPresets) ?? currentEnvironment
            inputs.add(plan.grade(for: shot, environment: env))
        }
        return inputs.paths
    }
}
