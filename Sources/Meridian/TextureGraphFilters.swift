import Foundation

/// Filters that read neighbours. Each reads a whole wrapped input image and
/// writes a new one; every output texel depends only on the input, so rows can
/// run on any number of threads. Radii are in UV so a recipe looks the same at
/// every resolution.
enum TextureFilters {
    static func run(_ node: TextureProgram.Node, program: TextureProgram, input: TexturePlane, threads: Int) -> TexturePlane {
        func number(_ name: String) -> Float { program.arg(node, name).number }
        switch node.kind {
        case .blur: return blur(input, radius: number("radius"), threads: threads)
        case .slope: return slope(input, scale: number("scale"), threads: threads)
        case .normal: return normal(input, strength: number("strength"), threads: threads)
        case .curvature: return curvature(input, radius: number("radius"), strength: number("strength"), threads: threads)
        case .erode:
            return TextureErosion(iterations: program.arg(node, "iterations").whole, strength: number("strength"), deposition: number("deposition"),
                                  talus: number("talus"), thermal: number("thermal"), relief: number("relief"), focus: number("focus")).run(input, threads: threads)
        default: return occlusion(input, radius: number("radius"), depth: number("depth"), strength: number("strength"), threads: threads)
        }
    }

    /// Three wrapped box passes on each axis, close to a Gaussian.
    static func blur(_ input: TexturePlane, radius: Float, threads: Int) -> TexturePlane {
        let w = input.width, h = input.height
        let rx = min(w / 2 - 1, Int((radius * Float(w) / 1.7).rounded())), ry = min(h / 2 - 1, Int((radius * Float(h) / 1.7).rounded()))
        let a = TexturePlane(width: w, height: h, channels: input.channels.count)
        let b = TexturePlane(width: w, height: h, channels: input.channels.count)
        for c in input.channels.indices { a.channels[c].baseAddress!.update(from: input.channels[c].baseAddress!, count: w * h) }
        guard rx > 0 || ry > 0 else { return a }
        for pass in 0..<6 {
            let (source, target) = pass.isMultiple(of: 2) ? (a, b) : (b, a)
            let horizontal = pass < 3, r = horizontal ? rx : ry
            let scale = 1 / Double(2 * r + 1)
            if horizontal {
                TextureWork.rows(h, threads: threads) { y in
                    for c in source.channels.indices {
                        let s = source.channels[c], t = target.channels[c], row = y * w
                        var sum = 0.0
                        for k in -r...r { sum += Double(s[row + TextureNoise.wrap(k, w)]) }
                        for x in 0..<w {
                            t[row + x] = Float(sum * scale)
                            sum += Double(s[row + TextureNoise.wrap(x + r + 1, w)]) - Double(s[row + TextureNoise.wrap(x - r, w)])
                        }
                    }
                }
            } else {
                // Columns in blocks of 64 keep reads row-major.
                let blocks = (w + 63) / 64
                TextureWork.rows(blocks, threads: threads) { block in
                    let x0 = block * 64, x1 = min(w, x0 + 64)
                    for c in source.channels.indices {
                        let s = source.channels[c], t = target.channels[c]
                        var sums = [Double](repeating: 0, count: x1 - x0)
                        for k in -r...r {
                            let row = TextureNoise.wrap(k, h) * w
                            for x in x0..<x1 { sums[x - x0] += Double(s[row + x]) }
                        }
                        for y in 0..<h {
                            let add = TextureNoise.wrap(y + r + 1, h) * w, remove = TextureNoise.wrap(y - r, h) * w
                            for x in x0..<x1 {
                                t[y * w + x] = Float(sums[x - x0] * scale)
                                sums[x - x0] += Double(s[add + x]) - Double(s[remove + x])
                            }
                        }
                    }
                }
            }
        }
        return a
    }

    static func slope(_ input: TexturePlane, scale: Float, threads: Int) -> TexturePlane {
        let w = input.width, h = input.height, out = TexturePlane(width: w, height: h, channels: 1)
        TextureWork.rows(h, threads: threads) { y in
            for x in 0..<w {
                let du = (input.at(0, x + 1, y) - input.at(0, x - 1, y)) * Float(w) * 0.5
                let dv = (input.at(0, x, y + 1) - input.at(0, x, y - 1)) * Float(h) * 0.5
                out.channels[0][y * w + x] = saturate((du * du + dv * dv).squareRoot() * scale)
            }
        }
        return out
    }

    /// Tangent-space normal colour, matching `generateMaterial`: a height of
    /// one over a one-metre tile is 1/32 m of relief at strength one.
    static func normal(_ input: TexturePlane, strength: Float, threads: Int) -> TexturePlane {
        let w = input.width, h = input.height, out = TexturePlane(width: w, height: h, channels: 3)
        TextureWork.rows(h, threads: threads) { y in
            for x in 0..<w {
                let n = normal(input, x, y, strength: strength)
                out.channels[0][y * w + x] = n.x
                out.channels[1][y * w + x] = n.y
                out.channels[2][y * w + x] = n.z
            }
        }
        return out
    }

    /// One encoded normal from wrapped central differences of a height image.
    @inline(__always) static func normal(_ input: TexturePlane, _ x: Int, _ y: Int, strength: Float) -> V3 {
        let dx = (input.at(0, x - 1, y) - input.at(0, x + 1, y)) * strength * Float(input.width) / 64
        let dy = (input.at(0, x, y - 1) - input.at(0, x, y + 1)) * strength * Float(input.height) / 64
        return normalized(V3(dx, dy, 1)) * 0.5 + 0.5
    }

    static func curvature(_ input: TexturePlane, radius: Float, strength: Float, threads: Int) -> TexturePlane {
        let w = input.width, h = input.height, out = TexturePlane(width: w, height: h, channels: 1)
        let rx = max(1, Int((radius * Float(w)).rounded())), ry = max(1, Int((radius * Float(h)).rounded()))
        let dx = max(1, Int((Float(rx) * 0.7071).rounded())), dy = max(1, Int((Float(ry) * 0.7071).rounded()))
        TextureWork.rows(h, threads: threads) { y in
            for x in 0..<w {
                var sum = input.at(0, x - rx, y) + input.at(0, x + rx, y) + input.at(0, x, y - ry) + input.at(0, x, y + ry)
                sum += input.at(0, x - dx, y - dy) + input.at(0, x + dx, y - dy) + input.at(0, x - dx, y + dy) + input.at(0, x + dx, y + dy)
                out.channels[0][y * w + x] = saturate(0.5 + strength * 10 * (input.at(0, x, y) - sum / 8))
            }
        }
        return out
    }

    /// Horizon occlusion over eight directions, six steps each.
    static func occlusion(_ input: TexturePlane, radius: Float, depth: Float, strength: Float, threads: Int) -> TexturePlane {
        let w = input.width, h = input.height, out = TexturePlane(width: w, height: h, channels: 1)
        var taps = [(dx: Int, dy: Int, distance: Float, direction: Int)]()
        for d in 0..<8 {
            let a = Float(d) * .pi / 4 + .pi / 8
            for k in 1...6 {
                let f = Float(k * k) / 36
                let ox = Int((cosf(a) * radius * f * Float(w)).rounded()), oy = Int((sinf(a) * radius * f * Float(h)).rounded())
                guard ox != 0 || oy != 0 else { continue }
                let distance = ((Float(ox) / Float(w)) * (Float(ox) / Float(w)) + (Float(oy) / Float(h)) * (Float(oy) / Float(h))).squareRoot()
                taps.append((ox, oy, distance, d))
            }
        }
        let list = taps
        TextureWork.rows(h, threads: threads) { y in
            var horizon = [Float](repeating: 0, count: 8)
            for x in 0..<w {
                let here = input.at(0, x, y)
                for d in 0..<8 { horizon[d] = 0 }
                for tap in list {
                    let rise = (input.at(0, x + tap.dx, y + tap.dy) - here) * depth / tap.distance
                    if rise > 0 { horizon[tap.direction] = max(horizon[tap.direction], rise / (1 + rise * rise).squareRoot()) }
                }
                out.channels[0][y * w + x] = saturate(1 - strength * horizon.reduce(0, +) / 8)
            }
        }
        return out
    }
}
