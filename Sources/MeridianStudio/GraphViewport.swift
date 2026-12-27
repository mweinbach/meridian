#if os(macOS)
import Foundation
import MetalKit
import Meridian

/// One plan per camera. Only the CPU fallback uses the edit overlay, so a live
/// graph never changes the path tracer's interaction or accumulation decision.
struct GraphViewport {
    let stack: CompositeStack
    let plan: CompositeGraphPreview
    var settings: RenderSettings { plan.settings }
    var fallback: String? {
        guard case let .cpu(reason) = plan.backend else { return nil }
        return "CPU graph preview (raster) · \(reason)"
    }

    init?(stack: CompositeStack?, settings: RenderSettings, device: any MTLDevice, quad: Bool = false) throws {
        guard let stack, stack.isEnabled, stack.graph != nil else { return nil }
        self.stack = stack
        // Reserve most of the device for scene textures, progressive history
        // and in-flight frames. All four panes share the same renderer.
        let workingSet = device.recommendedMaxWorkingSetSize
        let budget = min(192 * 1024 * 1024, device.maxBufferLength,
                         workingSet == 0 ? device.maxBufferLength : Int(workingSet / 12))
        plan = try CompositeGraphPreview(stack: stack, settings: settings,
                                         metalAvailable: !quad || device.hasUnifiedMemory,
                                         floatFiltering: device.supports32BitFloatFiltering,
                                         budgetBytes: budget, views: quad ? QuadViewPane.allCases.count : 1)
    }
}

extension Editor {
    func portableGraph(_ renderer: AppleRenderer, scene: RenderScene, preview: GraphViewport) throws -> HDRFrame {
        let raw = try renderer.render(scene, settings: preview.settings)
        return try CompositeGraphPreview.portableFrame(stack: preview.stack, beauty: raw, scene: scene,
                                                        settings: preview.settings, frameIndex: game.tick, assetRoot: root)
    }
}
#endif
