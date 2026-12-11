#if os(Android)
import CAndroidApp
import Dispatch
import Meridian
import MeridianAndroidGL

/// Owned by the NativeActivity looper. All resources must be released with
/// this context current, before Android takes the native window away.
final class AndroidGraphics {
    enum Failure: Error { case context, size, swap(Int32) }

    private let surface: OpaquePointer
    private var renderer: GLRenderer?
    private var resolution: MobileResolution
    private(set) var layout: SurfaceLayout
    private var firstFrame = true

    init(_ window: OpaquePointer) throws {
        guard let surface = meridian_gl_create(window) else { throw Failure.context }
        do {
            let layout = try Self.layout(surface)
            let resolution = try MobileResolution(layout)
            let renderer = try GLRenderer()
            self.surface = surface
            self.layout = layout
            self.resolution = resolution
            self.renderer = renderer
        } catch {
            meridian_gl_destroy(surface)
            throw error
        }
    }

    deinit {
        renderer = nil
        meridian_gl_destroy(surface)
    }

    private static func layout(_ surface: OpaquePointer) throws -> SurfaceLayout {
        var width: Int32 = 0, height: Int32 = 0
        guard meridian_gl_size(surface, &width, &height) != 0, let layout = SurfaceLayout(width: width, height: height)
        else { throw Failure.size }
        return layout
    }

    func resize() throws {
        let next = try Self.layout(surface)
        guard next.windowSize != layout.windowSize else { return }
        layout = next
        resolution = try MobileResolution(layout)
    }

    func present(_ scene: RenderScene, hud: PortableHUD, frameStart: UInt64?) throws {
        let settings = resolution.settings
        try renderer!.present(scene, settings: settings)
        try renderer!.drawHUD(hud, logicalSize: layout.settings)
        let result = meridian_gl_swap(surface)
        guard result == 0 else { throw Failure.swap(result) }
        // Exclude time deliberately spent waiting in the looper. Including
        // the 60 Hz pacing delay prevents resolution recovery on lighter shots.
        if let frameStart, !firstFrame {
            let elapsed = DispatchTime.now().uptimeNanoseconds - frameStart
            try resolution.update(seconds: Double(elapsed) / 1_000_000_000)
        }
        if firstFrame {
            let input = "\(settings.renderWidth)x\(settings.renderHeight)"
            let output = "\(settings.width)x\(settings.height)"
            __android_log_write(Int32(ANDROID_LOG_INFO.rawValue), "Meridian", "GLES presented \(input) -> \(output)")
            firstFrame = false
        }
    }
}
#endif
