import Meridian
#if canImport(MetalKit)
import MetalKit
#endif

/// One set of serial renderer resources per connection. The caller owns the
/// scene. Neither offscreen backend creates a window, device view or audio host.
final class AgentRenderer {
    typealias DrawFrame = (RenderScene, RenderSettings) throws -> HDRFrame
    typealias Raster = (name: String, draw: DrawFrame, residency: () -> TextureResidency?)
    private(set) var lastTextureResidency: TextureResidency?

    private let cpu = SoftwareRenderer()
    private var rays: RayRenderer?
    #if canImport(MetalKit)
    private var gpu: Raster?
    private var metalRays: MetalRayRenderer?
    #endif

    func raster(_ backend: String) throws -> Raster {
        if backend == "software" { return ("Software", { [cpu] in cpu.render($0, settings: $1) }, { nil }) }
        guard backend == "metal" else { throw Fault("Expected software or metal") }
        #if canImport(MetalKit)
        if let gpu { return gpu }
        #if compiler(>=6.4) && canImport(MetalFX)
        if #available(macOS 27.0, iOS 27.0, *), DirectMetalRenderer.isSupported {
            let metal = try DirectMetalRenderer()
            let next: Raster = ("Metal 4.1 · " + metal.device.name, { try metal.render($0, settings: $1) },
                                { metal.textureResidency })
            gpu = next
            return next
        }
        #endif
        let metal = try MetalRenderer()
        let next: Raster = ("Metal · " + metal.device.name, { try metal.render($0, settings: $1) },
                            { metal.textureResidency })
        gpu = next
        return next
        #else
        throw Fault("Metal is unavailable on this host. Use the software backend.", code: "unavailable")
        #endif
    }

    func render(_ scene: RenderScene, settings: RenderSettings, backend: String,
                samples: Int?, bounces: Int, denoise: Bool, clamp: Float? = nil) throws -> (HDRFrame, String) {
        if denoise && (samples == nil || backend != "metal") {
            throw Fault("Denoising requires Metal path tracing. Specify backend metal and samples.")
        }
        guard clamp == nil || samples != nil else { throw Fault("clamp requires samples") }
        guard clamp.map({ $0 > 0 && $0 <= 65504 }) ?? true else { throw Fault("clamp is above 0, at most 65504") }
        lastTextureResidency = nil
        guard let samples else {
            let renderer = try raster(backend)
            let image = try renderer.draw(scene, settings)
            lastTextureResidency = renderer.residency()
            return (image, renderer.name)
        }
        if backend == "software" {
            let tracer = rays ?? RayRenderer()
            rays = tracer
            tracer.clamp = clamp
            return (try tracer.render(scene, settings: settings, samples: samples, bounces: bounces), "CPU path tracing")
        }
        guard backend == "metal" else { throw Fault("Expected software or metal") }
        #if canImport(MetalKit)
        let tracer = try metalRays ?? MetalRayRenderer()
        metalRays = tracer
        tracer.clamp = clamp
        let image = try tracer.render(scene, settings: settings, samples: samples, bounces: bounces, denoise: denoise)
        return (image, "Metal path tracing · " + tracer.device.name)
        #else
        throw Fault("Metal is unavailable on this host. Use the software backend.", code: "unavailable")
        #endif
    }
}
