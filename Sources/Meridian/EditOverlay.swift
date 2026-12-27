import Foundation

/// Portable, deterministic display-space overlay rasterizer for `EditOverlay`.
/// Text overlays reuse `PortableHUD.penPath` for uppercase/digits/punctuation and
/// add matching lowercase stroke paths on the same 6×8 grid, rasterizing each
/// overlay into a single SDF coverage mask so semi-transparent glyphs never
/// double-darken at stroke joints. Image overlays sample `Texture2D` with
/// clamped-to-edge premultiplied bilinear filtering.
public enum EditOverlayRenderer {
    /// Overlays active (nonzero opacity) at `tick`, sorted deterministically by
    /// `(track ?? 0, originalIndex)` so higher tracks draw over lower tracks.
    public static func active(_ overlays: [EditOverlay]?, at tick: Int) -> [(index: Int, overlay: EditOverlay, opacity: Float)] {
        guard let overlays, !overlays.isEmpty else { return [] }
        var result = [(index: Int, overlay: EditOverlay, opacity: Float)]()
        for (i, overlay) in overlays.enumerated() {
            let alpha = overlay.opacity(at: tick)
            if alpha > 0 { result.append((i, overlay, alpha)) }
        }
        result.sort { ($0.overlay.effectiveTrack, $0.index) < ($1.overlay.effectiveTrack, $1.index) }
        return result
    }

    /// Composite active overlays onto an encoded 8-bit RGB frame (3 bytes/pixel, top-down).
    public static func apply(_ overlays: [EditOverlay]?, at tick: Int, toRGB8 rgb: inout [UInt8],
                             width: Int, height: Int, transform: DisplayTransform = .filmic,
                             texture: (String) -> Texture2D?) {
        let items = active(overlays, at: tick)
        guard !items.isEmpty, width > 0, height > 0, rgb.count == width * height * 3 else { return }
        rgb.withUnsafeMutableBufferPointer { dst in
            for item in items {
                draw(item.overlay, alpha: item.opacity, width: width, height: height, transform: transform,
                     texture: texture) { index, color, a in
                    let base = index * 3
                    let r = Float(dst[base]), g = Float(dst[base + 1]), b = Float(dst[base + 2])
                    dst[base] = UInt8(clamping: Int((r + (color.x * 255 - r) * a + 0.5).rounded(.down)))
                    dst[base + 1] = UInt8(clamping: Int((g + (color.y * 255 - g) * a + 0.5).rounded(.down)))
                    dst[base + 2] = UInt8(clamping: Int((b + (color.z * 255 - b) * a + 0.5).rounded(.down)))
                }
            }
        }
    }

    /// Composite active overlays onto an encoded 8-bit RGBA frame (4 bytes/pixel, top-down).
    public static func apply(_ overlays: [EditOverlay]?, at tick: Int, toRGBA8 rgba: inout [UInt8],
                             width: Int, height: Int, transform: DisplayTransform = .filmic,
                             texture: (String) -> Texture2D?) {
        let items = active(overlays, at: tick)
        guard !items.isEmpty, width > 0, height > 0, rgba.count == width * height * 4 else { return }
        rgba.withUnsafeMutableBufferPointer { dst in
            for item in items {
                draw(item.overlay, alpha: item.opacity, width: width, height: height, transform: transform,
                     texture: texture) { index, color, a in
                    let base = index * 4
                    let r = Float(dst[base]), g = Float(dst[base + 1]), b = Float(dst[base + 2])
                    dst[base] = UInt8(clamping: Int((r + (color.x * 255 - r) * a + 0.5).rounded(.down)))
                    dst[base + 1] = UInt8(clamping: Int((g + (color.y * 255 - g) * a + 0.5).rounded(.down)))
                    dst[base + 2] = UInt8(clamping: Int((b + (color.z * 255 - b) * a + 0.5).rounded(.down)))
                }
            }
        }
    }

    /// Composite active overlays onto an encoded 16-bit RGB frame (3 words/pixel, top-down).
    public static func apply(_ overlays: [EditOverlay]?, at tick: Int, toRGB16 rgb: inout [UInt16],
                             width: Int, height: Int, transform: DisplayTransform = .filmic,
                             texture: (String) -> Texture2D?) {
        let items = active(overlays, at: tick)
        guard !items.isEmpty, width > 0, height > 0, rgb.count == width * height * 3 else { return }
        rgb.withUnsafeMutableBufferPointer { dst in
            for item in items {
                draw(item.overlay, alpha: item.opacity, width: width, height: height, transform: transform,
                     texture: texture) { index, color, a in
                    let base = index * 3
                    let r = Float(dst[base]), g = Float(dst[base + 1]), b = Float(dst[base + 2])
                    dst[base] = UInt16(clamping: Int((r + (color.x * 65535 - r) * a + 0.5).rounded(.down)))
                    dst[base + 1] = UInt16(clamping: Int((g + (color.y * 65535 - g) * a + 0.5).rounded(.down)))
                    dst[base + 2] = UInt16(clamping: Int((b + (color.z * 65535 - b) * a + 0.5).rounded(.down)))
                }
            }
        }
    }

    /// Composite active overlays onto a scene-linear `HDRFrame` (for EXR output)
    /// by converting sRGB overlay colors to scene-linear via the inverse sRGB curve.
    /// When no overlay is active at `tick`, returns `frame` untouched.
    public static func apply(_ overlays: [EditOverlay]?, at tick: Int, to frame: HDRFrame,
                             texture: (String) -> Texture2D?) -> HDRFrame {
        let items = active(overlays, at: tick)
        guard !items.isEmpty else { return frame }
        var pixels = frame.pixels
        pixels.withUnsafeMutableBufferPointer { dst in
            for item in items {
                drawLinear(item.overlay, alpha: item.opacity, width: frame.width, height: frame.height,
                           texture: texture) { index, color, a in
                    let cur = dst[index]
                    dst[index] = cur + (color - cur) * a
                }
            }
        }
        return HDRFrame(width: frame.width, height: frame.height, pixels: pixels)
    }

    /// Pixel-space origin of a box anchored at `overlay.effectivePosition`.
    static func origin(for overlay: EditOverlay, boxWidth: Float, boxHeight: Float,
                       frameWidth: Int, frameHeight: Int) -> (x: Float, y: Float) {
        let pos = overlay.effectivePosition
        let px = pos.x * Float(frameWidth)
        let py = pos.y * Float(frameHeight)
        switch overlay.effectiveAnchor {
        case .center: return (px - boxWidth * 0.5, py - boxHeight * 0.5)
        case .topLeft: return (px, py)
        case .topRight: return (px - boxWidth, py)
        case .bottomLeft: return (px, py - boxHeight)
        case .bottomRight: return (px - boxWidth, py - boxHeight)
        }
    }

    @inline(__always) private static func sRGBToLinear(_ v: Float) -> Float {
        let c = saturate(v)
        return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
    }

    @inline(__always) private static func linearToSRGB(_ v: V3) -> V3 {
        V3(DisplayTransform.sRGB(saturate(v.x)),
           DisplayTransform.sRGB(saturate(v.y)),
           DisplayTransform.sRGB(saturate(v.z)))
    }

    /// Encode an sRGB display-referred 0...1 color into the target display transform's signal.
    @inline(__always) private static func encodeDisplay(_ srgb: V3, for transform: DisplayTransform) -> V3 {
        if transform.isSRGB || transform == .linear { return V3(saturate(srgb.x), saturate(srgb.y), saturate(srgb.z)) }
        let lin = V3(sRGBToLinear(srgb.x), sRGBToLinear(srgb.y), sRGBToLinear(srgb.z))
        switch transform {
        case .filmicRec709:
            return V3(powf(lin.x, 1 / 2.4), powf(lin.y, 1 / 2.4), powf(lin.z, 1 / 2.4))
        case .pq:
            let nits = DisplayTransform.rec2020(lin) * DisplayTransform.referenceWhite
            return V3(DisplayTransform.pq(nits.x / 10000),
                      DisplayTransform.pq(nits.y / 10000),
                      DisplayTransform.pq(nits.z / 10000))
        case .hlg:
            let e = DisplayTransform.rec2020(lin) * 0.26496
            return V3(DisplayTransform.hlg(e.x), DisplayTransform.hlg(e.y), DisplayTransform.hlg(e.z))
        default:
            return srgb
        }
    }

    /// Display-space color encoded directly from a linear `Texture2D` sample.
    @inline(__always) private static func encodeLinear(_ lin: V3, for transform: DisplayTransform) -> V3 {
        if transform.isSRGB || transform == .linear { return linearToSRGB(lin) }
        return encodeDisplay(linearToSRGB(lin), for: transform)
    }

    private struct StrokeSegment {
        let ax, ay, bx, by: Float
    }

    private static func layoutText(_ overlay: EditOverlay, width: Int, height: Int)
        -> (ox: Float, oy: Float, bw: Float, bh: Float, radius: Float, strokeRadius: Float, segments: [StrokeSegment])? {
        guard let raw = overlay.text, !raw.isEmpty else { return nil }
        let scale = Float(height) / 1080.0
        let pxSize = max(1.0, overlay.effectiveFontSize * scale)
        let unit = pxSize / 8.0
        let strokeRadius = max(0.55, pxSize * 0.085)
        let advance = pxSize * 0.92
        let lineHeight = pxSize * 1.35
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\t", with: "    ")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let glyphWidth = 6.0 * unit
        let lineWidths = lines.map { line -> Float in
            guard !line.isEmpty else { return 0 }
            return Float(line.count - 1) * advance + glyphWidth + 2.0 * strokeRadius
        }
        let contentW = lineWidths.max() ?? 0
        let contentH = Float(max(0, lines.count - 1)) * lineHeight + 9.0 * unit + 2.0 * strokeRadius
        let pad = overlay.effectivePadding * scale
        let bw = contentW + 2.0 * pad
        let bh = contentH + 2.0 * pad
        let (ox, oy) = origin(for: overlay, boxWidth: bw, boxHeight: bh, frameWidth: width, frameHeight: height)
        let cornerRadius = pad > 0 ? min(bh * 0.4, max(2.0, pad * 0.65)) : 0
        var segments = [StrokeSegment]()
        segments.reserveCapacity(normalized.count * 4)
        for (lineIdx, line) in lines.enumerated() {
            let lw = lineWidths[lineIdx]
            let alignOffset: Float
            switch overlay.effectiveAnchor {
            case .topLeft, .bottomLeft: alignOffset = 0
            case .topRight, .bottomRight: alignOffset = contentW - lw
            case .center: alignOffset = (contentW - lw) * 0.5
            }
            var cursorX = ox + pad + alignOffset + strokeRadius
            let cursorY = oy + pad + Float(lineIdx) * lineHeight + strokeRadius
            for char in line {
                defer { cursorX += advance }
                if char.isWhitespace { continue }
                let path = glyphPath(for: char)
                var pen: (x: Float, y: Float)?
                var it = path.utf8.makeIterator()
                while let a = it.next() {
                    if a == 32 { pen = nil; continue }
                    guard let b = it.next(), a >= 48, a <= 57, b >= 48, b <= 57 else { break }
                    let nx = cursorX + Float(a - 48) * unit
                    let ny = cursorY + Float(b - 48) * unit
                    if let p = pen {
                        segments.append(StrokeSegment(ax: p.x, ay: p.y, bx: nx, by: ny))
                    } else {
                        // Record isolated dot glyphs (e.g. periods, colons) if followed by space or end.
                        pen = (nx, ny)
                        continue
                    }
                    pen = (nx, ny)
                }
            }
        }
        return (ox, oy, bw, bh, cornerRadius, strokeRadius, segments)
    }

    private static func rasterizeText(_ overlay: EditOverlay, alpha: Float, width: Int, height: Int,
                                      bgColor: V3, fgColor: V3,
                                      blend: (Int, V3, Float) -> Void) {
        guard let layout = layoutText(overlay, width: width, height: height) else { return }
        let bgAlpha = overlay.effectiveBackgroundOpacity * alpha
        let bx0 = max(0, Int(floorf(layout.ox - 1)))
        let by0 = max(0, Int(floorf(layout.oy - 1)))
        let bx1 = min(width, Int(ceilf(layout.ox + layout.bw + 1)))
        let by1 = min(height, Int(ceilf(layout.oy + layout.bh + 1)))
        guard bx0 < bx1, by0 < by1 else { return }
        let rw = bx1 - bx0, rh = by1 - by0
        var coverage = [Float](repeating: 0, count: rw * rh)
        let r = layout.strokeRadius
        let pad = r + 0.5
        for seg in layout.segments {
            let sx0 = max(bx0, Int(floorf(min(seg.ax, seg.bx) - pad)))
            let sy0 = max(by0, Int(floorf(min(seg.ay, seg.by) - pad)))
            let sx1 = min(bx1, Int(ceilf(max(seg.ax, seg.bx) + pad)))
            let sy1 = min(by1, Int(ceilf(max(seg.ay, seg.by) + pad)))
            guard sx0 < sx1, sy0 < sy1 else { continue }
            let dx = seg.bx - seg.ax, dy = seg.by - seg.ay
            let lenSq = dx * dx + dy * dy
            let inv = lenSq > 1e-6 ? 1.0 / lenSq : 0
            for y in sy0..<sy1 {
                let py = Float(y) + 0.5 - seg.ay
                let row = (y - by0) * rw
                for x in sx0..<sx1 {
                    let px = Float(x) + 0.5 - seg.ax
                    let t = inv > 0 ? saturate((px * dx + py * dy) * inv) : 0
                    let ux = px - dx * t, uy = py - dy * t
                    let cov = saturate(pad - (ux * ux + uy * uy).squareRoot())
                    if cov > 0 {
                        let idx = row + (x - bx0)
                        if cov > coverage[idx] { coverage[idx] = cov }
                    }
                }
            }
        }
        let cx = layout.ox + layout.bw * 0.5
        let cy = layout.oy + layout.bh * 0.5
        let cr = layout.radius
        let hx = max(0, layout.bw * 0.5 - cr)
        let hy = max(0, layout.bh * 0.5 - cr)
        for y in by0..<by1 {
            let dy = max(0, abs(Float(y) + 0.5 - cy) - hy)
            let row = (y - by0) * rw
            let dstRow = y * width
            for x in bx0..<bx1 {
                let pixel = dstRow + x
                if bgAlpha > 0 {
                    let dx = max(0, abs(Float(x) + 0.5 - cx) - hx)
                    let bc = saturate(cr + 0.5 - (dx * dx + dy * dy).squareRoot())
                    if bc > 0 { blend(pixel, bgColor, bc * bgAlpha) }
                }
                let tc = coverage[row + (x - bx0)]
                if tc > 0 { blend(pixel, fgColor, tc * alpha) }
            }
        }
    }

    @inline(__always) private static func sampleClamped(_ level: Texture2D.Level, u: Float, v: Float) -> V4 {
        let sx = u * Float(level.width) - 0.5
        let sy = v * Float(level.height) - 0.5
        let ix = Int(sx.rounded(.down))
        let iy = Int(sy.rounded(.down))
        let x0 = max(0, min(level.width - 1, ix))
        let y0 = max(0, min(level.height - 1, iy))
        let x1 = max(0, min(level.width - 1, ix + 1))
        let y1 = max(0, min(level.height - 1, iy + 1))
        let fx = saturate(sx - Float(ix))
        let fy = saturate(sy - Float(iy))
        @inline(__always) func premul(_ p: V4) -> V4 {
            let a = saturate(p.w)
            return V4(p.x * a, p.y * a, p.z * a, a)
        }
        let r0 = y0 * level.width, r1 = y1 * level.width
        let a = premul(level[r0 + x0]) * (1 - fx) + premul(level[r0 + x1]) * fx
        let b = premul(level[r1 + x0]) * (1 - fx) + premul(level[r1 + x1]) * fx
        let c = a * (1 - fy) + b * fy
        guard c.w > 1e-6 else { return .zero }
        let inv = 1.0 / c.w
        return V4(c.x * inv, c.y * inv, c.z * inv, c.w)
    }

    private static func draw(_ overlay: EditOverlay, alpha: Float, width: Int, height: Int,
                             transform: DisplayTransform, texture: (String) -> Texture2D?,
                             blend: (Int, V3, Float) -> Void) {
        switch overlay.kind {
        case .text:
            let bg = encodeDisplay(overlay.effectiveBackground, for: transform)
            let fg = encodeDisplay(overlay.effectiveColor, for: transform)
            rasterizeText(overlay, alpha: alpha, width: width, height: height, bgColor: bg, fgColor: fg, blend: blend)
        case .image:
            guard let key = overlay.texture, let tex = texture(key), let level = tex.levels.first,
                  level.width > 0, level.height > 0 else { return }
            let targetH = max(1.0, overlay.effectiveScale * Float(height))
            let targetW = targetH * Float(level.width) / Float(level.height)
            let (ox, oy) = origin(for: overlay, boxWidth: targetW, boxHeight: targetH, frameWidth: width, frameHeight: height)
            let bx0 = max(0, Int(floorf(ox)))
            let by0 = max(0, Int(floorf(oy)))
            let bx1 = min(width, Int(ceilf(ox + targetW)))
            let by1 = min(height, Int(ceilf(oy + targetH)))
            guard bx0 < bx1, by0 < by1 else { return }
            let invW = 1.0 / targetW, invH = 1.0 / targetH
            for y in by0..<by1 {
                let v = (Float(y) + 0.5 - oy) * invH
                guard v >= 0 && v <= 1 else { continue }
                let row = y * width
                for x in bx0..<bx1 {
                    let u = (Float(x) + 0.5 - ox) * invW
                    guard u >= 0 && u <= 1 else { continue }
                    let s = sampleClamped(level, u: u, v: v)
                    let a = saturate(s.w) * alpha
                    guard a > 0 else { continue }
                    let encoded = encodeLinear(V3(s.x, s.y, s.z), for: transform)
                    blend(row + x, encoded, a)
                }
            }
        }
    }

    private static func drawLinear(_ overlay: EditOverlay, alpha: Float, width: Int, height: Int,
                                   texture: (String) -> Texture2D?,
                                   blend: (Int, V3, Float) -> Void) {
        switch overlay.kind {
        case .text:
            let bgS = overlay.effectiveBackground, fgS = overlay.effectiveColor
            let bg = V3(sRGBToLinear(bgS.x), sRGBToLinear(bgS.y), sRGBToLinear(bgS.z))
            let fg = V3(sRGBToLinear(fgS.x), sRGBToLinear(fgS.y), sRGBToLinear(fgS.z))
            rasterizeText(overlay, alpha: alpha, width: width, height: height, bgColor: bg, fgColor: fg, blend: blend)
        case .image:
            guard let key = overlay.texture, let tex = texture(key), let level = tex.levels.first,
                  level.width > 0, level.height > 0 else { return }
            let targetH = max(1.0, overlay.effectiveScale * Float(height))
            let targetW = targetH * Float(level.width) / Float(level.height)
            let (ox, oy) = origin(for: overlay, boxWidth: targetW, boxHeight: targetH, frameWidth: width, frameHeight: height)
            let bx0 = max(0, Int(floorf(ox)))
            let by0 = max(0, Int(floorf(oy)))
            let bx1 = min(width, Int(ceilf(ox + targetW)))
            let by1 = min(height, Int(ceilf(oy + targetH)))
            guard bx0 < bx1, by0 < by1 else { return }
            let invW = 1.0 / targetW, invH = 1.0 / targetH
            for y in by0..<by1 {
                let v = (Float(y) + 0.5 - oy) * invH
                guard v >= 0 && v <= 1 else { continue }
                let row = y * width
                for x in bx0..<bx1 {
                    let u = (Float(x) + 0.5 - ox) * invW
                    guard u >= 0 && u <= 1 else { continue }
                    let s = sampleClamped(level, u: u, v: v)
                    let a = saturate(s.w) * alpha
                    guard a > 0 else { continue }
                    blend(row + x, V3(s.x, s.y, s.z), a)
                }
            }
        }
    }

    // Single-line lettering on the same 6×8 grid as `PortableHUD` (y=0 cap, y=3 x-height,
    // y=8 baseline, y=9 descender) so titles preserve mixed case across all platforms.
    private static let extraGlyphs: [Character: String] = [
        "a": "1423536468 65251617285867",
        "b": "1018 1423435457482817",
        "c": "6453231417285867",
        "d": "5058 5443231417284857",
        "e": "166664532314172858",
        "f": "50302128 0444",
        "g": "5358492918 5443231416274756",
        "h": "1018 1423435458",
        "i": "3131 3338",
        "j": "4141 43483919",
        "k": "1018 5316 2558",
        "l": "303748",
        "m": "0308 0413233438 3443536468",
        "n": "1318 1423435458",
        "o": "234354574828171423",
        "p": "1319 1423435456472716",
        "q": "5359 5443231416274756",
        "r": "1318 152353",
        "s": "5443231425455657482817",
        "t": "21273858 0343",
        "u": "1317284857 5358",
        "v": "133853",
        "w": "0318355863",
        "x": "1358 1853",
        "y": "1337 532919",
        "z": "13531858",
        "=": "0363 0565",
        "<": "511457",
        ">": "115417",
        "*": "3137 0266 0662",
        "@": "4637271614234346566562502002062858",
        "$": "514020111324445557482817 3038",
        "\\": "0068",
        "^": "133153",
        "`": "2042",
        "{": "50303314353858",
        "}": "10303354353818",
        "|": "3038",
        "~": "04234564",
        "×": "1256 1652",
        "·": "3434",
        "°": "2130413221",
    ]

    private static func glyphPath(for char: Character) -> String {
        if let path = extraGlyphs[char] { return path }
        if !char.isASCII, let base = String(char).decomposedStringWithCanonicalMapping.unicodeScalars.first {
            let folded = Character(String(base))
            if let path = extraGlyphs[folded] { return path }
            return PortableHUD.penPath(folded)
        }
        return PortableHUD.penPath(char)
    }
}

/// Deterministic stereo 48 kHz mixer for `EditAudioClip` overlays (music beds, voiceovers, SFX).
public enum EditAudioMixer {
    public static let sampleRate: Double = 48_000
    public static let framesPerTick = 800

    /// Extra audio tracks active at `tick`, with their midpoint effective linear gain.
    public static func active(_ tracks: [EditAudioClip]?, at tick: Int, editDuration: Int,
                              sound: (String) -> AudioClip?) -> [(index: Int, track: EditAudioClip, gain: Float)] {
        guard let tracks, !tracks.isEmpty else { return [] }
        var result = [(index: Int, track: EditAudioClip, gain: Float)]()
        for (i, track) in tracks.enumerated() {
            guard tick >= track.start, let clip = sound(track.audio), !clip.frames.isEmpty else { continue }
            let trim = track.trimStart ?? 0
            let totalTicks = effectiveDuration(track, clip: clip, trim: trim, editDuration: editDuration)
            let local = Double(tick - track.start) + 0.5
            guard local >= 0, local < totalTicks else { continue }
            let g = effectiveGain(track, localTick: local, totalTicks: totalTicks)
            result.append((i, track, g))
        }
        return result
    }

    /// Mix all active `tracks` for `tick` into an interleaved stereo 48 kHz `buffer` (1600 floats).
    /// When `tracks` is nil or empty, leaves `buffer` bit-identical.
    public static func mix(_ tracks: [EditAudioClip]?, at tick: Int, editDuration: Int, rate: PictureRate? = nil,
                           into buffer: inout [Float], sound: (String) -> AudioClip?) {
        guard let tracks, !tracks.isEmpty, buffer.count == framesPerTick * 2 else { return }
        var touched = false
        for track in tracks {
            guard tick + 1 >= track.start, let clip = sound(track.audio), !clip.frames.isEmpty else { continue }
            render(track, clip: clip, at: tick, editDuration: editDuration, pictureRate: rate) { i, sample in
                buffer[i] += sample.x
                buffer[i + 1] += sample.y
                touched = true
            }
        }
        guard touched else { return }
        // Preserve exact gain below the knee; smoothly limit peaks above 0.85 toward 1.0.
        let knee: Float = 0.85
        let headroom: Float = 1.0 - knee
        for i in buffer.indices {
            let v = buffer[i]
            let a = abs(v)
            if a > knee {
                let excess = a - knee
                let limited = knee + headroom * excess / (headroom + excess)
                buffer[i] = v < 0 ? -limited : limited
            }
        }
    }

    /// The same sample positions, loop seam, fades and local automation feed either
    /// the original direct mix or a bus and its optional post-fader send.
    static func render(_ track: EditAudioClip, clip: AudioClip, at tick: Int, editDuration: Int, pictureRate: PictureRate? = nil,
                       add: (Int, V2) -> Void) {
        let trim = track.trimStart ?? 0
        let total = durationTicks(track, clip: clip, trim: trim, editDuration: editDuration, rate: pictureRate)
        let first = startSample(track, rate: pictureRate)
        let start = Double(tick * framesPerTick - first) / Double(framesPerTick)
        guard start < total else { return }
        let rate = Double(clip.sampleRate), count = clip.frames.count
        let loops = track.loop == true
        let gainCurve = AudioAutomation(track.gainCurve), panCurve = AudioAutomation(track.panCurve)
        for s in 0..<framesPerTick {
            let local = start + (Double(s) + 0.5) / Double(framesPerTick)
            guard local >= 0, local < total else { continue }
            let gain = effectiveGain(track, localTick: local, totalTicks: total, automation: gainCurve)
            guard gain > 0 else { continue }
            var pos = (trim + local * Game.timeStep) * rate
            if loops {
                pos = pos.truncatingRemainder(dividingBy: Double(count))
                if pos < 0 { pos += Double(count) }
            } else if pos < 0 || pos >= Double(count) { continue }
            let floorPos = pos.rounded(.down)
            let i0 = Int(floorPos) % count
            let i1 = loops ? (i0 + 1) % count : min(count - 1, i0 + 1)
            let frac = Float(pos - floorPos)
            let sample = clip.frames[i0] * (1 - frac) + clip.frames[i1] * frac
            let pan = (track.pan ?? 0) + Float(panCurve.value(at: local, or: 0))
            add(s * 2, balance(sample * gain, pan: pan))
        }
    }

    static func balance(_ sample: V2, pan: Float) -> V2 {
        let p = min(1, max(-1, pan))
        return V2(sample.x * (1 - max(0, p)), sample.y * (1 + min(0, p)))
    }

    /// Resample an interleaved stereo 48 kHz source chunk cache (keyed by whole 60 Hz source tick,
    /// each 1600 floats) onto one 800-frame output tick using `sourceTick(frame)` with linear
    /// interpolation and a linear gain ramp `(a, b)`, adding into `buffer`.
    public static func resample(
        chunks: [Int: [Float]],
        sourceTick: (Int) -> Double,
        gain: (Double, Double),
        into buffer: inout [Float]
    ) {
        let (a, b) = gain
        guard (a > 0 || b > 0), buffer.count == framesPerTick * 2, !chunks.isEmpty else { return }
        let dFrames = Double(framesPerTick)
        @inline(__always) func sample(atFrame globalFrame: Int) -> (Float, Float) {
            let tick = globalFrame >= 0 ? globalFrame / framesPerTick : (globalFrame - framesPerTick + 1) / framesPerTick
            let offset = globalFrame - tick * framesPerTick
            guard let chunk = chunks[tick], offset >= 0, offset * 2 + 1 < chunk.count else { return (0, 0) }
            return (chunk[offset * 2], chunk[offset * 2 + 1])
        }
        for frame in 0..<framesPerTick {
            let pos = sourceTick(frame) * dFrames - 0.5
            let base = Int(pos.rounded(.down))
            let frac = Float(pos - Double(base))
            let s0 = sample(atFrame: base)
            let s1 = sample(atFrame: base + 1)
            let g = Float(a + (b - a) * (Double(frame) + 0.5) / dFrames)
            buffer[frame * 2] += (s0.0 + (s1.0 - s0.0) * frac) * g
            buffer[frame * 2 + 1] += (s0.1 + (s1.1 - s0.1) * frac) * g
        }
    }

    /// Resample an `AudioClip` over one 800-frame output tick following an arbitrary fractional
    /// source-tick mapping `sourceTick(frame)` (in 60 Hz ticks, offset from `sourceStartTick`),
    /// returning interleaved stereo 48 kHz samples scaled by `gain`.
    public static func resample(
        clip: AudioClip,
        sourceTick: (Int) -> Double,
        gain: Float = 1.0
    ) -> [Float] {
        var out = [Float](repeating: 0, count: framesPerTick * 2)
        let count = clip.frames.count
        guard count > 0, gain > 0 else { return out }
        let srcRate = Double(clip.sampleRate)
        let dCount = Double(count)
        for frame in 0..<framesPerTick {
            let pos = sourceTick(frame) * Game.timeStep * srcRate
            guard pos >= 0, pos < dCount else { continue }
            let floorPos = pos.rounded(.down)
            let i0 = Int(floorPos)
            let i1 = min(count - 1, i0 + 1)
            let frac = Float(pos - floorPos)
            let s = clip.frames[i0] * (1 - frac) + clip.frames[i1] * frac
            out[frame * 2] = s.x * gain
            out[frame * 2 + 1] = s.y * gain
        }
        return out
    }

    static func effectiveDuration(_ track: EditAudioClip, clip: AudioClip, trim: Double, editDuration: Int) -> Double {
        if let duration = track.duration { return Double(duration) }
        if track.loop == true { return Double(max(0, editDuration - track.start)) }
        return max(0, (clip.duration - trim) * 60.0)
    }

    static func startSample(_ track: EditAudioClip, rate: PictureRate?) -> Int {
        let raw = track.start * framesPerTick
        guard let rate else { return raw }
        let grid = EditFrameGrid(rate)
        if let duration = track.duration, grid.boundary(duration) == nil { return raw }
        return grid.sample(at: track.start)
    }

    /// A frame-aligned track can occupy different numbers of samples at
    /// different positions in the cadence. Source trims stay in seconds.
    static func durationTicks(_ track: EditAudioClip, clip: AudioClip, trim: Double, editDuration: Int,
                              rate: PictureRate?) -> Double {
        guard let rate, track.duration != nil || track.loop == true else {
            return effectiveDuration(track, clip: clip, trim: trim, editDuration: editDuration)
        }
        let grid = EditFrameGrid(rate)
        if let duration = track.duration,
           grid.boundary(track.start) == nil || grid.boundary(duration) == nil {
            return Double(duration)
        }
        let end = track.duration.map { grid.offset(track.start, by: $0) } ?? editDuration
        return Double(grid.sample(at: end) - grid.sample(at: track.start)) / Double(framesPerTick)
    }

    static func effectiveGain(_ track: EditAudioClip, localTick: Double, totalTicks: Double) -> Float {
        effectiveGain(track, localTick: localTick, totalTicks: totalTicks, automation: AudioAutomation(track.gainCurve))
    }

    private static func effectiveGain(_ track: EditAudioClip, localTick: Double, totalTicks: Double,
                                      automation: AudioAutomation) -> Float {
        var env = 1.0
        if let fi = track.fadeIn, fi > 0 { env *= min(1, max(0, localTick / Double(fi))) }
        if let fo = track.fadeOut, fo > 0 { env *= min(1, max(0, (totalTicks - localTick) / Double(fo))) }
        var g = Double(track.gain ?? 1.0)
        g *= automation.value(at: localTick, or: 1)
        g = min(Double(EditAudioClip.gainRange.upperBound), max(0, g)) * env
        return Float(g)
    }
}
