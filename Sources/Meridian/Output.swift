import Foundation

public enum OutputError: Error, LocalizedError, Equatable, Sendable {
    case invalidDimensions
    case invalidScale
    case invalidExposure
    case invalidFrameRate

    public var errorDescription: String? {
        switch self {
        case .invalidDimensions:
            "Both output and render sizes require 1…16384 pixels per axis and at most 150994944 pixels (16384 × 9216)."
        case .invalidScale:
            "Resolution scale must be between 0.1 and 4, with minimum no greater than maximum."
        case .invalidExposure:
            "Exposure must be between −24 and +24 EV."
        case .invalidFrameRate:
            "Target frame rate must be between 1 and 1000 FPS."
        }
    }
}

public struct RenderSettings: Sendable {
    public let width: Int
    public let height: Int
    public let scale: Float
    /// Exposure compensation in stops, applied after linear-light reconstruction.
    public let exposure: Float
    public let renderWidth: Int
    public let renderHeight: Int
    public var renderAspect: Float { Float(renderWidth) / Float(renderHeight) }

    public static let scaleRange: ClosedRange<Float> = 0.1...4

    static func validSize(_ width: Int, _ height: Int) -> Bool {
        (1...16384).contains(width) && (1...16384).contains(height) && width * height <= 150_994_944
    }

    /// Output size stays fixed. Scales above one supersample the image.
    public init(width: Int, height: Int, scale: Float = 1, exposure: Float = 0) throws {
        guard Self.validSize(width, height) else { throw OutputError.invalidDimensions }
        guard Self.scaleRange.contains(scale) else { throw OutputError.invalidScale }
        guard (-24...24).contains(exposure) else { throw OutputError.invalidExposure }
        let rw = max(1, Int((Float(width) * scale).rounded()))
        let rh = max(1, Int((Float(height) * scale).rounded()))
        guard Self.validSize(rw, rh) else { throw OutputError.invalidDimensions }
        self.width = width
        self.height = height
        self.scale = scale
        self.exposure = exposure
        renderWidth = rw
        renderHeight = rh
    }
}

/// Adjusts render scale, not presentation size. Feed it render times excluding presentation waits.
public struct DynamicResolution: Sendable {
    public let targetFPS: Double
    public let minimumScale: Float
    public let maximumScale: Float
    public private(set) var scale: Float

    private var samples = 0
    private var total = 0.0
    private var shortest = Double.infinity
    private var longest = 0.0

    public init(
        targetFPS: Double = 60, minimumScale: Float = 0.5, maximumScale: Float = 1,
        initialScale: Float = 1
    ) throws {
        guard (1...1000).contains(targetFPS) else { throw OutputError.invalidFrameRate }
        guard RenderSettings.scaleRange.contains(minimumScale),
              RenderSettings.scaleRange.contains(maximumScale),
              minimumScale <= maximumScale, initialScale.isFinite else { throw OutputError.invalidScale }
        self.targetFPS = targetFPS
        self.minimumScale = minimumScale
        self.maximumScale = maximumScale
        scale = min(maximumScale, max(minimumScale, initialScale))
    }

    /// Returns the scale to use for the next frame. Ignores invalid timing samples.
    @discardableResult
    public mutating func update(frameSeconds: Double) -> Float {
        guard frameSeconds.isFinite, frameSeconds > 0 else { return scale }
        // Measure in frame budgets. The trimmed mean rejects isolated stalls and timer glitches.
        let cost = min(4, frameSeconds * targetFPS)
        total += cost
        shortest = min(shortest, cost)
        longest = max(longest, cost)
        samples += 1
        guard samples == 8 else { return scale }
        let mean = (total - shortest - longest) / Double(samples - 2)
        samples = 0
        shortest = .infinity
        longest = 0
        total = 0

        // Pixel cost grows quadratically. Keep a dead band and recover more slowly than we drop.
        if mean > 1.05 || mean < 0.90 {
            let factor = min(1.08, max(0.85, 1 / max(0.01, mean).squareRoot()))
            scale = min(maximumScale, max(minimumScale, scale * Float(factor)))
        }
        return scale
    }
}
