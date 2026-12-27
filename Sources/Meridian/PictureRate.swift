import Foundation

/// Exact output clock. The simulation always runs at 60 Hz. Documents keep
/// the legacy integer fps field and omit fpsDenominator for whole rates.
public struct PictureRate: Hashable, Sendable, CustomStringConvertible {
    public let numerator, denominator: Int

    public init(_ numerator: Int, denominator: Int = 1) {
        self.numerator = numerator
        self.denominator = denominator
    }

    public static let choices = [PictureRate(24_000, denominator: 1001), PictureRate(24), PictureRate(25),
                                 PictureRate(30_000, denominator: 1001), PictureRate(30), PictureRate(50),
                                 PictureRate(60_000, denominator: 1001), PictureRate(60)]
    public static let options = choices.map(\.description).joined(separator: ", ")
    public var supported: Bool { Self.choices.contains(self) }
    public var description: String { denominator == 1 ? "\(numerator)" : "\(numerator)/\(denominator)" }
    public var value: Double { Double(numerator) / Double(denominator) }
    public var nominal: Int { (numerator + denominator / 2) / denominator }
    public var ticksPerFrame: Double { Double(60 * denominator) / Double(numerator) }

    /// Time of an absolute frame edge in units of 1/numerator second.
    public func timestamp(_ frame: Int) -> Int64 { Int64(frame) * Int64(denominator) }

    /// Always round an absolute boundary, including the start of a subrange.
    /// Subtract boundaries to obtain the number of 48 kHz samples in a clip.
    public func sample(_ frame: Int) -> Int {
        Self.nearest(Int(timestamp(frame)) * 48_000, numerator)
    }

    package func open(_ frame: Int) -> Double { Double(timestamp(frame) * 60) / Double(numerator) }
    package func covering(_ ticks: Int) -> Int {
        let scale = 60 * denominator
        return (ticks * numerator + scale - 1) / scale
    }

    // Scene and output limits fit in signed 64-bit products, including a
    // full 24-hour edit at 60000/1001. Match Swift's ties away from zero.
    static func nearest(_ value: Int, _ divisor: Int) -> Int {
        (value + (value < 0 ? -divisor / 2 : divisor / 2)) / divisor
    }

    /// SMPTE drop-frame skips labels, never pictures. At 29.97 and 59.94
    /// skip two and four labels respectively except every tenth minute.
    public var dropFrame: Bool { denominator == 1001 && (numerator == 30_000 || numerator == 60_000) }
    public var hour: Int { nominal * 3600 - (dropFrame ? nominal / 15 * 54 : 0) }

    public func timecode(_ frame: Int) -> String {
        let base = nominal
        var label = abs(frame)
        if dropFrame {
            let skip = base / 15, minute = base * 60 - skip, block = minute * 10 + skip
            let minutes = label / block * 9 + max(0, label % block - skip) / minute
            label += skip * minutes
        }
        let seconds = label / base
        return (frame < 0 ? "-" : "") + String(format: "%02d:%02d:%02d%@%02d", seconds / 3600,
            seconds / 60 % 60, seconds % 60, dropFrame ? ";" : ":", label % base)
    }
}
