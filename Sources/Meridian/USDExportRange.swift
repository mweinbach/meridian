import Foundation

/// Which ticks an export samples and the time code each one is written at.
/// Ticks count steps from the fork's starting state (after the sequence
/// starts, or from the current state); codes are ticks on the export's
/// clock, or frames of `frameRate` on that clock's frame grid.
struct USDSamplePlan: Equatable {
    var ticks: [Int] = []
    var codes: [Int] = []
    var timeCodesPerSecond = 60.0
    var framesPerSecond = 60.0
    /// Sequence to play on the fork and shot to pin, if any.
    var sequence: String?
    var shot: String?

    static let maximumSamples = 216_001

    /// Legacy exports sample `0, stride, … total`, always ending on `total`.
    static func legacy(total: Int, stride: Int) -> USDSamplePlan {
        var plan = USDSamplePlan()
        var time = 0
        while true {
            plan.ticks.append(time)
            plan.codes.append(time)
            if time >= total { break }
            time += min(stride, total - time)
        }
        plan.framesPerSecond = 60 / Double(stride)
        return plan
    }

    /// Samples over `start..<end` on a clock whose tick 0 is `origin` steps
    /// into the fork, at every `stride` ticks or on a `frameRate` grid. A loop
    /// closes on `end` itself.
    static func range(_ start: Int, _ end: Int, origin: Int, stride: Int, frameRate: Int?, closed: Bool) -> USDSamplePlan {
        var plan = USDSamplePlan()
        let last = closed ? end : end - 1
        if let fps = frameRate {
            var frame = (start * fps + 59) / 60
            while frame * 60 / fps <= last {
                plan.ticks.append(origin + frame * 60 / fps)
                plan.codes.append(frame)
                frame += 1
            }
            plan.timeCodesPerSecond = Double(fps)
            plan.framesPerSecond = Double(fps)
        } else {
            var tick = start
            while tick <= last {
                plan.ticks.append(origin + tick)
                plan.codes.append(tick)
                if tick == last { break }
                tick = min(tick + stride, last)
            }
            plan.framesPerSecond = 60 / Double(stride)
        }
        return plan
    }
}

extension USDExportOptions {
    /// Ranges, frame rates and tolerances switch on full channel sampling.
    var samplesEveryChannel: Bool {
        tolerance != nil || frameRate != nil || shot != nil || loop != nil || start != nil || end != nil
    }

    /// The reducer tolerance for channels this export writes.
    var curveTolerance: Double? { samplesEveryChannel ? (tolerance ?? Self.defaultTolerance) : nil }

    func plan(for game: Game) throws -> USDSamplePlan {
        if let problem = problem { throw ModelingError(problem) }
        guard samplesEveryChannel else {
            var total = ticks ?? 0
            if let name = sequence {
                guard let shot = game.cutscenes[name] else { throw ModelingError("No sequence named \(name)") }
                total = min(ticks ?? shot.duration - 1, shot.duration - 1)
            }
            var plan = USDSamplePlan.legacy(total: total, stride: stride)
            plan.sequence = sequence
            return plan
        }
        var plan: USDSamplePlan
        if let name = loop {
            guard let cycle = game.animations[name] else { throw ModelingError("No loop named \(name)") }
            // Start where the loop's local time is zero so the cycle closes on its first sample.
            let phase = (game.tick - (cycle.offset ?? 0)) % cycle.duration
            let origin = phase == 0 ? 0 : cycle.duration - (phase < 0 ? phase + cycle.duration : phase)
            plan = .range(start ?? 0, end ?? cycle.duration, origin: origin, stride: stride, frameRate: frameRate, closed: end == nil)
            guard (start ?? 0) >= 0, (end ?? cycle.duration) <= cycle.duration else {
                throw ModelingError("Loop \(name) range must lie in 0...\(cycle.duration)")
            }
        } else if let name = sequence {
            guard let timeline = game.cutscenes[name] else { throw ModelingError("No sequence named \(name)") }
            var low = 0, high = timeline.duration
            if let shot {
                guard let take = timeline.shot(named: shot) else { throw ModelingError("Sequence \(name) has no shot named \(shot)") }
                (low, high) = (take.start, take.end)
            }
            low = start ?? low
            high = end ?? (ticks.map { min(high, low + $0 + 1) } ?? high)
            guard 0 <= low, low < high, high <= timeline.duration else {
                throw ModelingError("Sequence \(name) range needs 0 ≤ start < end ≤ \(timeline.duration)")
            }
            plan = .range(low, high, origin: 0, stride: stride, frameRate: frameRate, closed: false)
            plan.sequence = name
            plan.shot = shot
        } else {
            let low = start ?? 0, high = end ?? (low + (ticks ?? 0) + 1)
            guard 0 <= low, low < high, high - low <= Self.maximumTicks + 1 else {
                throw ModelingError("Tick range needs 0 ≤ start < end ≤ start + \(Self.maximumTicks + 1)")
            }
            plan = .range(low, high, origin: 0, stride: stride, frameRate: frameRate, closed: false)
        }
        guard !plan.ticks.isEmpty else { throw ModelingError("The range holds no frames at \(frameRate ?? 60) fps") }
        guard plan.ticks.count <= USDSamplePlan.maximumSamples else {
            throw ModelingError("At most \(USDSamplePlan.maximumSamples) samples; raise stride or lower frameRate")
        }
        return plan
    }

    /// Option combinations that cannot be honoured.
    var problem: String? {
        if !(1...600).contains(stride) || ticks.map({ (0...Self.maximumTicks).contains($0) }) == false || !(0.1...10).contains(aspect) {
            return "Use stride 1...600, ticks 0...216000 and aspect 0.1...10"
        }
        if let fps = frameRate {
            guard (1...60).contains(fps) else { return "frameRate must be 1...60 frames per second" }
            guard stride == 1 else { return "Give frameRate or stride, not both" }
        }
        if let tolerance, !(0...1).contains(tolerance) { return "tolerance must be 0...1" }
        if shot != nil && sequence == nil { return "A shot needs its sequence" }
        if loop != nil && (sequence != nil || ticks != nil) { return "Export a loop on its own, without sequence or ticks" }
        if let start, start < 0 { return "start must not be negative" }
        if let end, end < 1 { return "end must be at least 1" }
        if let start, let end, end <= start { return "end must be after start" }
        if subdivision && !polygons { return "subdivision needs polygons" }
        return nil
    }
}
