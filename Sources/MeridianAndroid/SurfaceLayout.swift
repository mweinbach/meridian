import Meridian

/// Let the Android compositor upscale the software framebuffer. Touch events
/// are in physical window coordinates, even after changing buffer geometry.
struct SurfaceLayout {
    let windowSize: V2
    let settings: RenderSettings

    init?(width: Int32, height: Int32) {
        guard width > 0, height > 0 else { return nil }
        windowSize = V2(Float(width), Float(height))
        let scale = min(1, 640 / max(windowSize.x, windowSize.y))
        guard let settings = try? RenderSettings(
            width: max(1, Int((windowSize.x * scale).rounded())),
            height: max(1, Int((windowSize.y * scale).rounded()))
        ) else { return nil }
        self.settings = settings
    }

    func writeRGBA(_ pixels: [UInt8], to bits: UnsafeMutableRawPointer, stride: Int) {
        let rowBytes = settings.width * 4
        pixels.withUnsafeBytes { source in
            let start = source.baseAddress!
            if stride == settings.width {
                bits.copyMemory(from: start, byteCount: source.count)
            } else {
                for y in 0..<settings.height {
                    bits.advanced(by: y * stride * 4).copyMemory(
                        from: start.advanced(by: y * rowBytes), byteCount: rowBytes
                    )
                }
            }
        }
    }
}

/// Preserve native display and HUD dimensions. Quantize internal width in
/// 64-pixel increments so normal pacing noise doesn't churn render targets.
struct MobileResolution {
    private var adjustment: DynamicResolution
    private(set) var settings: RenderSettings

    init(_ layout: SurfaceLayout) throws {
        let edge = max(layout.windowSize.x, layout.windowSize.y)
        let low = max(0.1, min(1, 640 / edge)), high = max(low, min(1, 1536 / edge))
        adjustment = try DynamicResolution(targetFPS: 60, minimumScale: low, maximumScale: high, initialScale: 1280 / edge)
        settings = try RenderSettings(width: Int(layout.windowSize.x), height: Int(layout.windowSize.y), scale: adjustment.scale)
    }

    mutating func update(seconds: Double) throws {
        let raw = adjustment.update(frameSeconds: seconds)
        let edge = Float(max(settings.width, settings.height))
        let quantized = (raw * edge / 64).rounded() * 64 / edge
        let next = min(adjustment.maximumScale, max(adjustment.minimumScale, quantized))
        if next != settings.scale {
            settings = try RenderSettings(width: settings.width, height: settings.height, scale: next)
        }
    }
}
