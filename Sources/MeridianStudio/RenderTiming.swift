#if os(macOS)
import Foundation
import Meridian

/// Where a render's simulation comes from and how it samples time between
/// 60 Hz ticks. Maps onto the core job fields `cache`, `bake`, `subTick`,
/// `shutterSamples`, `shutterCurve` and `frameRange`; the core validates them.
struct RenderTiming: Equatable {
    enum Cache: Equatable {
        /// Step the simulation, as renders always did.
        case none
        /// Each sequence's cache in the project's `Caches` folder, as the timeline bakes it.
        case project(URL)
        case file(URL)
    }

    var cache = Cache.none
    /// Bake or resume the cache first when it is missing, short or stale.
    var bake = false
    /// Nil leaves the core's default: nearest, or blend with shutter samples.
    var subTick: SubTickMode?
    var shutterSamples: Int?
    var shutterCurve = ShutterCurve.box
    /// Output frame numbers, first and last.
    var frameRange: [Int]?

    /// The `cache` path a job item names; `{sequence}` picks each sequence's file.
    var path: String? {
        switch cache {
        case .none: nil
        case .project(let folder): folder.appendingPathComponent("{sequence}." + SimulationCache.fileExtension).path
        case .file(let url): url.path
        }
    }

    func apply(to item: inout RenderJobItem) {
        item.cache = path
        item.bake = cache != .none && bake ? true : nil
        item.subTick = subTick
        item.shutterSamples = shutterSamples
        item.shutterCurve = shutterSamples != nil && shutterCurve != .box ? shutterCurve : nil
        item.frameRange = frameRange
    }
}
#endif
