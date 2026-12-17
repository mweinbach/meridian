import Foundation

/// Bricks, tiles, hexagons, scratches and cracks.
extension TexturePatterns {
    /// Shared output of the cell patterns from a signed distance to the gap
    /// (positive inside, in tile units), the footprint in the same units and an id.
    @inline(__always) static func cellOutput(_ output: Int, _ d: Float, _ footprint: Float, _ bevel: Float, _ id: Float) -> Float {
        switch output {
        case 0: return cover(d, footprint)
        case 1: return id
        case 2: return max(0, d)
        default:
            let t = bevel > 0 ? saturate(d / bevel) : (d > 0 ? 1 : 0)
            return (1 - (1 - t) * (1 - t)) * cover(d, footprint)
        }
    }

    func cellsPattern() -> TextureLane {
        let output = ["mask": 0, "id": 1, "edge": 2, "bevel": 3][arg("output").word] ?? 0
        let bevel = arg("bevel").number, seed = node.seed, fp = spot.footprint
        switch node.kind {
        case .bricks:
            let (c, r) = period("count"), mortar = arg("mortar").number * 0.5
            let bond = arg("bond").word, aspect = Float(r) / Float(c), fpb = fp * Float(r)
            return each { u, v in
                let y = v * Float(r), row = Int(floorf(y))
                let course = TextureNoise.wrap(row, r)
                let shift: Float = bond == "running" ? Float(course & 1) * 0.5 : bond == "third" ? Float(course % 3) / 3 : 0
                let x = u * Float(c) + shift, column = Int(floorf(x))
                let fx = x - floorf(x), fy = y - floorf(y)
                let d = min(min(fx, 1 - fx) * aspect, min(fy, 1 - fy)) - mortar
                let id = TextureHash.unit(TextureHash.cell(TextureNoise.wrap(column, c), course, seed))
                return Self.cellOutput(output, d, fpb, bevel, id)
            }
        case .tiles:
            let (cx, cy) = period("count"), size = min(1 / Float(cx), 1 / Float(cy))
            let gap = arg("gap").number * 0.5, round = arg("round").number
            let half = SIMD2(0.5 / Float(cx) / size - gap, 0.5 / Float(cy) / size - gap)
            return each { u, v in
                let x = u * Float(cx), y = v * Float(cy)
                let px = Swift.abs((x - floorf(x) - 0.5) / Float(cx) / size), py = Swift.abs((y - floorf(y) - 0.5) / Float(cy) / size)
                let radius = min(round, half.x, half.y)
                let qx = px - half.x + radius, qy = py - half.y + radius
                let outside = (max(qx, 0) * max(qx, 0) + max(qy, 0) * max(qy, 0)).squareRoot() + min(max(qx, qy), 0) - radius
                let id = TextureHash.unit(TextureHash.cell(TextureNoise.wrap(Int(floorf(x)), cx), TextureNoise.wrap(Int(floorf(y)), cy), seed))
                return Self.cellOutput(output, -outside, fp / size, bevel, id)
            }
        default:
            let c = arg("count").whole, k = max(1, Int((Float(c) / 3.0.squareRoot().float).rounded()))
            let gap = arg("gap").number * 0.5, s3: Float = 3.0.squareRoot().float, fph = fp * Float(c)
            return each { u, v in
                let x = u * Float(c), y = v * Float(k) * s3
                func local(_ x: Float, _ y: Float) -> SIMD2<Float> {
                    SIMD2(x - floorf(x) - 0.5, (y / s3 - floorf(y / s3) - 0.5) * s3)
                }
                let a = local(x, y), b = local(x - 0.5, y - s3 / 2)
                let g = (a.x * a.x + a.y * a.y) < (b.x * b.x + b.y * b.y) ? a : b
                let ax = Swift.abs(g.x), ay = Swift.abs(g.y)
                let d = 0.5 - max(ax, ax * 0.5 + ay * s3 / 2) - gap
                let cx = x - g.x, cy = y - g.y
                let id = TextureHash.unit(TextureHash.cell(TextureNoise.wrap(Int((cx * 2).rounded()), 2 * c),
                                                           TextureNoise.wrap(Int((cy * 2 / s3).rounded()), 2 * k), seed))
                return Self.cellOutput(output, d, fph, bevel, id)
            }
        }
    }

    func scratches() -> TextureLane {
        let count = arg("count").whole, length = arg("length").number, width = arg("width").number
        let angle = arg("angle").number * .pi / 180, spread = arg("spread").number * .pi / 180, seed = node.seed
        let grid = max(1, min(256, Int(1 / length))), cells = grid * grid
        let slots = (count + cells - 1) / cells, cell = 1 / Float(grid), fp = spot.footprint
        let half = max(width, fp) * 0.5, thin = min(1, width / max(fp, 1e-7))
        return each { u, v in
            let gx = Int(floorf(u * Float(grid))), gy = Int(floorf(v * Float(grid)))
            var best: Float = 0
            for b in -1...1 {
                for a in -1...1 {
                    let wx = TextureNoise.wrap(gx + a, grid), wy = TextureNoise.wrap(gy + b, grid)
                    for slot in 0..<slots where slot * cells + wy * grid + wx < count {
                        let h = TextureHash.cell(wx, wy, seed ^ UInt32(slot) &* 0x27d4eb2d)
                        let r1 = TextureHash.unit(h), r2 = TextureHash.unit(TextureHash.mix(h ^ 11))
                        let r3 = TextureHash.unit(TextureHash.mix(h ^ 13)), r4 = TextureHash.unit(TextureHash.mix(h ^ 17))
                        let r5 = TextureHash.unit(TextureHash.mix(h ^ 19))
                        let cx = (Float(gx + a) + r1) * cell, cy = (Float(gy + b) + r2) * cell
                        let theta = angle + spread * (2 * r3 - 1), reach = length * (0.5 + 0.5 * r4) * 0.5
                        let dx = cosf(theta), dy = sinf(theta)
                        let px = u - cx, py = v - cy
                        let along = px * dx + py * dy
                        guard Swift.abs(along) < reach else { continue }
                        let across = Swift.abs(px * dy - py * dx)
                        guard across < half else { continue }
                        let t = along / reach
                        let taper = (1 - t * t).squareRoot()
                        best = max(best, (0.4 + 0.6 * r5) * thin * taper * saturate(1 - across / half))
                    }
                }
            }
            return best
        }
    }

    func cracks() -> TextureLane {
        let scale = arg("scale").pairValue, (px, py) = (Int(scale.x), Int(scale.y))
        let width = arg("width").number * 0.5, distortion = arg("distortion").number, jitter = arg("jitter").number
        let seed = node.seed, cell = 1 / max(scale.x, scale.y), fp = spot.footprint * 0.5
        let (wx, wy) = (px * 2, py * 2)
        return each { u, v in
            var ou: Float = 0, ov: Float = 0, amplitude: Float = 1
            for k in 0..<3 {
                let m = 1 << k
                ou += amplitude * TextureNoise.perlin(u * Float(wx * m), v * Float(wy * m), wx * m, wy * m, seed ^ UInt32(k + 1))
                ov += amplitude * TextureNoise.perlin(u * Float(wx * m), v * Float(wy * m), wx * m, wy * m, seed ^ UInt32(k + 101))
                amplitude *= 0.5
            }
            let x = (u + ou * distortion * cell * 0.5) * Float(px), y = (v + ov * distortion * cell * 0.5) * Float(py)
            let edge = TextureNoise.cellular(x, y, px, py, seed, jitter: jitter, edge: true).edge * cell
            return saturate(1 - max(0, edge - width) / max(fp, 1e-7)) * saturate(1 - edge / (width + fp) * 0.5)
        }
    }
}

private extension Double {
    var float: Float { Float(self) }
}
