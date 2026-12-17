#if os(macOS)
import Foundation
import Meridian

/// Why a queued render would fail on its cache, found before it runs: a
/// sequence or shot item that names a missing, stale, damaged or short cache
/// without asking to bake it. Edits are left to the core, which steps any clip
/// whose cache is missing.
enum RenderCacheCheck {
    static func warning(_ plan: RenderJobPlan, base: URL, scene: Game) -> String? {
        guard plan.item.cache != nil, plan.item.bake != true, plan.item.edit == nil, plan.timed,
              let sequence = plan.item.sequence, let url = plan.cacheURL(base: base, sequence: sequence),
              let ticks = try? RenderTimed.clipTicks(plan, game: scene) else { return nil }
        var start = plan.startTick
        if let name = plan.item.shot, let timeline = scene.cutscenes[sequence], let shot = timeline.shot(named: name) {
            start = plan.range(of: shot, in: timeline).lowerBound
        }
        let needed = start + ticks
        switch SimulationCache.status(of: url, scene: scene, source: SimulationCacheSource(sequence: sequence)) {
        case .missing: return "No cache at \(url.lastPathComponent). Bake it on the timeline, or turn on Bake if needed."
        case .stale(let reasons): return "The cache is stale: " + reasons.joined(separator: "; ")
        case .damaged(let message): return "The cache is damaged: \(message)"
        case .ready(let frames, _) where frames < needed: return "The cache holds \(frames) frames; this render needs \(needed)."
        case .ready: return nil
        }
    }

    /// One warning per item `enqueueAll` queues, in the same order, checked off the main actor.
    @concurrent static func warnings(_ item: RenderJobItem, base: URL, scene: sending Game) async -> [String?] {
        let items = item.shot == "*" ? (try? RenderJob(items: [item]).expandingShots { _ in scene }.items) ?? [item] : [item]
        return items.map { each in (try? each.plan()).flatMap { warning($0, base: base, scene: scene) } }
    }
}
#endif
