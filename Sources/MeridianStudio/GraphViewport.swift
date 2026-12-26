#if os(macOS)
import Foundation
import Meridian

extension Editor {
    /// Metal's layer encoder is sequential. Route graphs through the same HDR
    /// evaluator used by export, using the mixed-frame overlay for presentation.
    func graphPreview(_ renderer: AppleRenderer, scene: RenderScene, settings: RenderSettings,
                      stack: CompositeStack?) throws -> (frame: HDRFrame, settings: RenderSettings)? {
        guard previewedEdit == nil, let stack, stack.isEnabled, stack.graph != nil else { return nil }
        let divisor = max(1, Double(max(settings.width, settings.height)) / 1024)
        let output = try RenderSettings(width: max(1, Int(Double(settings.width) / divisor)),
                                        height: max(1, Int(Double(settings.height) / divisor)),
                                        exposure: settings.exposure)
        let raw = try renderer.render(scene, settings: output).resampled(to: output)
        let passes = stack.requiredPasses
        let data = passes.isEmpty ? nil : PassTracer().render(scene, previous: nil, width: output.width,
                                                              height: output.height, passes: passes,
                                                              matteSamples: 3, names: game.entities.keys.sorted())
        let graded = try Compositor.apply(stack, to: raw, passes: data, frameIndex: game.tick, assetRoot: root)
        return (graded, output)
    }
}
#endif
