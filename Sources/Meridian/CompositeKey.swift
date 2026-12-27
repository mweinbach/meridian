import Foundation

/// Straight scene-linear foreground, separate grayscale coverage. Keep opacity
/// separate until over so spill correction never gets applied to the background.
public struct CompositeKey: Codable, Equatable, Sendable {
    public enum Screen: String, Codable, CaseIterable, Sendable { case green, blue }
    public enum View: String, Codable, CaseIterable, Sendable { case over, matte, despill }

    public var screen: Screen
    public var threshold, softness, spill: Float
    public var view: View

    public init(screen: Screen = .green, threshold: Float = 0.05, softness: Float = 0.7,
                spill: Float = 1, view: View = .over) {
        self.screen = screen
        self.threshold = threshold
        self.softness = softness
        self.spill = spill
        self.view = view
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        try c.rejectUnknown(["screen", "threshold", "softness", "spill", "view"], context: "key")
        try self.init(screen: c.decodeIfPresent(Screen.self, forKey: AnyCodingKey("screen")) ?? .green,
                      threshold: c.decodeIfPresent(Float.self, forKey: AnyCodingKey("threshold")) ?? 0.05,
                      softness: c.decodeIfPresent(Float.self, forKey: AnyCodingKey("softness")) ?? 0.7,
                      spill: c.decodeIfPresent(Float.self, forKey: AnyCodingKey("spill")) ?? 1,
                      view: c.decodeIfPresent(View.self, forKey: AnyCodingKey("view")) ?? .over)
    }

    func validate() throws {
        guard (0...0.99).contains(threshold), (0.001...1).contains(softness), (0...1).contains(spill) else {
            throw CompositeError("key: threshold 0...0.99, softness 0.001...1, spill 0...1")
        }
    }

    func composite(background: HDRFrame?, foreground: HDRFrame, mask: HDRFrame?) -> HDRFrame {
        let channel = screen == .green ? 1 : 2
        let other = screen == .green ? 2 : 1
        let high = min(1, threshold + softness)
        let pixels = foreground.pixels.indices.map { i -> V3 in
            var rgb = foreground.pixels[i]
            let neutral = max(0, max(rgb.x, rgb[other]))
            let excess = max(0, rgb[channel] - neutral)
            if view == .despill {
                rgb[channel] -= spill * excess
                return rgb
            }
            let total = max(0, rgb.x) + max(0, rgb.y) + max(0, rgb.z)
            let screenFraction = excess / max(0.0001, total)
            let retained = 1 - CompositeOps.smoothstep(threshold, high, screenFraction)
            let coverage = mask.map { CompositeOps.clamp01(CompositeOps.luminance($0.pixels[i])) } ?? 1
            let alpha = retained * coverage
            if view == .matte { return V3(repeating: alpha) }
            rgb[channel] -= spill * excess
            // The validated over branch has a live background. Matte and
            // despill previews can inspect a shot without loading that branch.
            return rgb * alpha + background!.pixels[i] * (1 - alpha)
        }
        return HDRFrame(width: foreground.width, height: foreground.height, pixels: pixels)
    }
}
