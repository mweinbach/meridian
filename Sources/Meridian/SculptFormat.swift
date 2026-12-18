import Foundation

/// Human-readable, locale-stable formatting for sculpt measurements, tool
/// readouts and numeric input fields. Tiny values near zero snap to plain zero
/// without a negative sign or scientific exponent.
public enum SculptFormat {
    private static let posix = Locale(identifier: "en_US_POSIX")
    private static let lengthZero = 5e-7

    private static func stripNegZero(_ text: String) -> String {
        guard text.hasPrefix("-") else { return text }
        let rest = text.dropFirst()
        guard !rest.isEmpty, rest.allSatisfy({ $0 == "0" || $0 == "." }) else { return text }
        return String(rest)
    }

    private static func fixed(_ value: Double, _ places: Int, signed: Bool = false) -> String {
        let format = signed ? "%+.\(places)f" : "%.\(places)f"
        let raw = String(format: format, locale: posix, value)
        return signed ? raw : stripNegZero(raw)
    }

    private static func trimmed(_ value: Double, _ maxPlaces: Int) -> String {
        var text = String(format: "%.\(maxPlaces)f", locale: posix, value)
        if text.contains(".") {
            while text.last == "0" { text.removeLast() }
            if text.last == "." { text.removeLast() }
        }
        return stripNegZero(text)
    }

    /// Format a length in metres with unit (`mm`, `m`, or `km`) and decimals
    /// suited to its magnitude. Magnitudes below 0.5 µm become `"0 m"`.
    public static func length(_ meters: Double) -> String {
        guard meters.isFinite else { return "—" }
        let v = abs(meters) < lengthZero ? 0 : meters
        let a = abs(v)
        if a == 0 { return "0 m" }
        if a < 0.001 { return "\(fixed(v * 1000, 3)) mm" }
        if a < 0.1 { return "\(fixed(v * 1000, 2)) mm" }
        if a < 10 { return "\(fixed(v, 3)) m" }
        if a < 100 { return "\(fixed(v, 2)) m" }
        if a < 1000 { return "\(fixed(v, 1)) m" }
        return "\(fixed(v / 1000, 2)) km"
    }

    public static func length(_ meters: Float) -> String { length(Double(meters)) }

    /// Format a 3D position in metres using one unit chosen from the largest
    /// coordinate, snapping tiny coordinates to zero.
    public static func position(_ p: V3) -> String {
        let x = Double(p.x), y = Double(p.y), z = Double(p.z)
        guard x.isFinite, y.isFinite, z.isFinite else { return "(—, —, —)" }
        let cx = abs(x) < lengthZero ? 0 : x
        let cy = abs(y) < lengthZero ? 0 : y
        let cz = abs(z) < lengthZero ? 0 : z
        let m = max(abs(cx), max(abs(cy), abs(cz)))
        if m == 0 { return "(0, 0, 0) m" }
        let scale: Double, places: Int, unit: String
        if m < 0.001 { (scale, places, unit) = (1000, 3, "mm") }
        else if m < 0.1 { (scale, places, unit) = (1000, 2, "mm") }
        else if m < 10 { (scale, places, unit) = (1, 3, "m") }
        else if m < 100 { (scale, places, unit) = (1, 2, "m") }
        else if m < 1000 { (scale, places, unit) = (1, 1, "m") }
        else { (scale, places, unit) = (0.001, 2, "km") }
        return "(\(fixed(cx * scale, places)), \(fixed(cy * scale, places)), \(fixed(cz * scale, places))) \(unit)"
    }

    /// Format an angle in degrees. Magnitudes below 0.005° become `"0.0°"`.
    public static func angle(_ degrees: Double) -> String {
        guard degrees.isFinite else { return "—" }
        let v = abs(degrees) < 0.005 ? 0 : degrees
        if v == 0 { return "0.0°" }
        if abs(v) < 1 { return "\(fixed(v, 2))°" }
        return "\(fixed(v, 1))°"
    }

    public static func angle(_ degrees: Float) -> String { angle(Double(degrees)) }

    /// Format mean curvature in `1/m`, snapping tiny magnitudes to `"0 /m"`.
    public static func curvature(_ value: Double, places: Int = 2) -> String {
        guard value.isFinite else { return "—" }
        let v = abs(value) < 1e-4 ? 0 : value
        if v == 0 { return "0 /m" }
        return "\(fixed(v, places, signed: true)) /m"
    }

    public static func curvature(_ value: Float, places: Int = 2) -> String { curvature(Double(value), places: places) }

    /// Format a `0...1` share as a percentage, without `"-0%"`.
    public static func percent(_ fraction: Double, places: Int = 0) -> String {
        guard fraction.isFinite else { return "—" }
        let pct = fraction * 100
        let eps = places == 0 ? 0.5 : 0.5 / Double((0..<places).reduce(1) { a, _ in a * 10 })
        let v = abs(pct) < eps ? 0 : pct
        return "\(fixed(v, places))%"
    }

    public static func percent(_ fraction: Float, places: Int = 0) -> String { percent(Double(fraction), places: places) }

    /// Format a number for an editable field: clean up to 6 significant digits,
    /// avoiding scientific notation for values in `1e-6..<1e9` and never
    /// emitting `"-0"`.
    public static func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let a = abs(value)
        if a == 0 || a < 1e-12 { return "0" }
        let general = String(format: "%.6g", locale: posix, value)
        if !general.contains("e") && !general.contains("E") {
            return stripNegZero(general)
        }
        if a >= 1e-6 && a < 1e9 {
            if a >= 1 {
                return trimmed(value, 6)
            }
            let rounded = Double(general) ?? value
            let digits = Int(ceil(-log10(a))) + 5
            return trimmed(rounded, min(12, max(6, digits)))
        }
        return stripNegZero(general)
    }

    /// Higher-precision decimal form for tooltips and full-value readouts.
    public static func fullNumber(_ value: Double) -> String {
        guard value.isFinite else { return String(value) }
        let a = abs(value)
        if a == 0 { return "0" }
        if a >= 1e-9 && a < 1e12 {
            return trimmed(value, a < 1 ? 12 : 6)
        }
        return stripNegZero(String(format: "%.12g", locale: posix, value))
    }
}
