import Foundation

/// A picture clip on an independent lane. A clip can carry either movie
/// footage or a simulated shot. Its sound follows the same timing as its picture.
public struct EditVideoClip: Codable, Equatable, Sendable {
    public var clip: EditClip
    public var at: Int
    public var track: Int
    public var opacity: Float?
    /// Normalized center, top-left origin. Scale is relative to the full frame.
    public var position: [Float]?
    public var scale: Float?

    public init(clip: EditClip, at: Int, track: Int = 1, opacity: Float? = nil,
                position: [Float]? = nil, scale: Float? = nil) {
        self.clip = clip
        self.at = at
        self.track = track
        self.opacity = opacity
        self.position = position
        self.scale = scale
    }

    func validate() throws {
        guard (0...5_184_000).contains(at), (1...63).contains(track) else {
            throw TrackError("\(clip.label) needs a record tick in 0...5184000 and video track in 1...63")
        }
        guard clip.dissolve == nil else { throw TrackError("Use fades for independently positioned video clips") }
        guard (0...1).contains(opacity ?? 1), (0.01...4).contains(scale ?? 1) else {
            throw TrackError("\(clip.label) needs opacity in 0...1 and scale in 0.01...4")
        }
        if let position, position.count != 2 || !position.allSatisfy({ (0...1).contains($0) }) {
            throw TrackError("\(clip.label) needs a normalized [x,y] position")
        }
    }
}

extension EditTimeline {
    func videoLayers(time: Double) -> [Layer] {
        videoSpans.compactMap { span in
            guard span.record.contains(Int(time.rounded(.down))), let track = span.videoTrack else { return nil }
            let offset = time - Double(track.at)
            let source = sourcePosition(in: span, local: offset, clampToSource: true)
            let opacity = Double(track.opacity ?? 1) * fade(span, at: offset + 0.5)
            return Layer(clip: span.index, tick: Int(source.rounded()), sourceTick: source, weight: opacity)
        }
    }
}

extension EditTimeline.Span {
    /// Primary clips add their dissolve weights. Independent lanes draw over
    /// that result in linear light. Scale and crop affect only the covered area.
    func composite(_ image: HDRFrame, weight: Double, exposure: Float = 1, into pixels: inout [V3]) {
        let gain = Float(weight) * exposure
        guard let track = videoTrack else {
            for i in pixels.indices { pixels[i] += image.pixels[i] * gain }
            return
        }
        let keep = 1 - Float(weight)
        track.forEachPixel(width: image.width, height: image.height) { dst, src in
            pixels[dst] = pixels[dst] * keep + image.pixels[src] * gain
        }
    }
}

extension EditVideoClip {
    /// The picture and every auxiliary channel use the same pixel centers and crop.
    func forEachPixel(width w: Int, height h: Int, _ visit: (Int, Int) -> Void) {
        let scale = Double(self.scale ?? 1)
        let left = Double(w) * (Double(position?[0] ?? 0.5) - scale / 2)
        let top = Double(h) * (Double(position?[1] ?? 0.5) - scale / 2)
        for y in 0..<h {
            let sy = Int(floor((Double(y) + 0.5 - top) / scale))
            guard (0..<h).contains(sy) else { continue }
            for x in 0..<w {
                let sx = Int(floor((Double(x) + 0.5 - left) / scale))
                guard (0..<w).contains(sx) else { continue }
                visit(y * w + x, sy * w + sx)
            }
        }
    }
}
