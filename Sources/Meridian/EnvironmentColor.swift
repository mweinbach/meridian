import Foundation

/// Colour and direction helpers for generated environments. Colours are
/// scene-linear Rec. 709 RGB, the same space as every other engine colour.
public enum EnvironmentColor {
    /// The range in kelvin where the blackbody fit below is accurate.
    public static let temperatures: ClosedRange<Float> = 1667...25000

    /// Linear RGB of a blackbody at `kelvin`, scaled to a luminance of one.
    /// Uses the Kim et al. cubic fit of the Planckian locus in CIE xy.
    public static func blackbody(_ kelvin: Float) -> V3 {
        let t = Double(min(temperatures.upperBound, max(temperatures.lowerBound, kelvin)))
        let t2 = t * t, t3 = t2 * t
        let x = t <= 4000
            ? -0.2661239e9 / t3 - 0.2343589e6 / t2 + 0.8776956e3 / t + 0.179910
            : -3.0258469e9 / t3 + 2.1070379e6 / t2 + 0.2226347e3 / t + 0.240390
        let x2 = x * x, x3 = x2 * x
        let y: Double
        if t <= 2222 { y = -1.1063814 * x3 - 1.34811020 * x2 + 2.18555832 * x - 0.20219683 }
        else if t <= 4000 { y = -0.9549476 * x3 - 1.37418593 * x2 + 2.09137015 * x - 0.16748867 }
        else { y = 3.0817580 * x3 - 5.87338670 * x2 + 3.75112997 * x - 0.37001483 }
        let capX = x / y, capZ = (1 - x - y) / y
        let r = max(0, 3.2406 * capX - 1.5372 - 0.4986 * capZ)
        let g = max(0, -0.9689 * capX + 1.8758 + 0.0415 * capZ)
        let b = max(0, 0.0557 * capX - 0.2040 + 1.0570 * capZ)
        let rgb = V3(Float(r), Float(g), Float(b))
        return rgb / max(1e-6, luminance(rgb))
    }

    /// Rec. 709 relative luminance.
    public static func luminance(_ c: V3) -> Float { dot(c, V3(0.2126, 0.7152, 0.0722)) }

    /// World direction for an azimuth and elevation in degrees. Azimuth zero
    /// looks along -Z, the default camera forward; 90 looks along +X.
    public static func direction(azimuth: Float, elevation: Float) -> V3 {
        let a = azimuth * .pi / 180, e = elevation * .pi / 180
        return V3(sinf(a) * cosf(e), sinf(e), -cosf(a) * cosf(e))
    }

    /// Azimuth and elevation in degrees of a direction, the inverse of `direction`.
    public static func angles(_ d: V3) -> (azimuth: Float, elevation: Float) {
        let n = normalized(d)
        return (atan2f(n.x, -n.z) * 180 / .pi, asinf(max(-1, min(1, n.y))) * 180 / .pi)
    }

    /// Direction through the centre of a sample in a 2:1 equirectangular
    /// image: u and v in 0...1, u = 0.5 looking along -Z, v = 0 straight up.
    static func panorama(u: Float, v: Float) -> V3 {
        let phi = (u - 0.5) * 2 * .pi, elevation = (0.5 - v) * .pi
        let c = cosf(elevation)
        return V3(sinf(phi) * c, sinf(elevation), -cosf(phi) * c)
    }

    /// Solid angle in steradians of one pixel in row `row` of an image
    /// `width` by `height`. The rows of a sphere sum to exactly 4π.
    static func pixelSolidAngle(row: Int, width: Int, height: Int) -> Double {
        let top = (0.5 - Double(row) / Double(height)) * .pi
        let bottom = (0.5 - Double(row + 1) / Double(height)) * .pi
        return 2 * .pi / Double(width) * (sin(top) - sin(bottom))
    }
}
