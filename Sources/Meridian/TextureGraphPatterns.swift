import Foundation

/// Sources and patterns, evaluated texel by texel over one span. Every
/// lattice has a whole number of cells per tile, so the result repeats.
struct TexturePatterns {
    let program: TextureProgram
    let node: TextureProgram.Node
    let spot: TextureSpot
    let evaluator: TextureSpanEvaluator

    var n: Int { spot.u.count }
    func arg(_ name: String) -> TextureProgram.Arg { program.arg(node, name) }
    func period(_ name: String) -> (Int, Int) {
        let p = arg(name).pairValue
        return (Int(p.x), Int(p.y))
    }

    /// Run `f` for every texel with its u and v.
    func each(_ f: (Float, Float) -> Float) -> TextureLane {
        let u = spot.u, v = spot.v
        return TextureLane(r: [Float](unsafeUninitializedCapacity: u.count) { buffer, count in
            for i in 0..<u.count { buffer[i] = f(u[i], v[i]) }
            count = u.count
        })
    }

    /// Coverage of a signed distance (positive inside) over one texel.
    @inline(__always) static func cover(_ d: Float, _ footprint: Float) -> Float { saturate(0.5 + d / max(footprint, 1e-7)) }

    func lane() -> TextureLane {
        let seed = node.seed, fp = spot.footprint
        switch node.kind {
        case .uv:
            return TextureLane(r: arg("axis").word == "u" ? spot.u : spot.v)
        case .gradient:
            let c = arg("center").pairValue, radius = arg("radius").number, axis = arg("axis").word
            switch arg("shape").word {
            case "linear": return each { u, v in
                let t = axis == "u" ? u : v, f = t - floorf(t)
                return 1 - Swift.abs(2 * f - 1)
            }
            case "radial": return each { u, v in
                var dx = u - c.x, dy = v - c.y
                dx -= dx.rounded(); dy -= dy.rounded()
                return saturate(1 - (dx * dx + dy * dy).squareRoot() / radius)
            }
            default: return each { u, v in atan2f(v - c.y, u - c.x) / (2 * .pi) + 0.5 }
            }
        case .noise:
            let (px, py) = period("scale")
            let basis = ["perlin": 0, "value": 1, "simplex": 2][arg("type").word] ?? 0
            return each { u, v in TextureNoise.basis(basis, u * Float(px), v * Float(py), px, py, seed) * 0.5 + 0.5 }
        case .cellular:
            let (px, py) = period("scale"), jitter = arg("jitter").number, output = arg("output").word
            return each { u, v in
                let c = TextureNoise.cellular(u * Float(px), v * Float(py), px, py, seed, jitter: jitter, edge: output == "edge")
                switch output {
                case "f1": return c.f1
                case "f2": return c.f2
                case "f2-f1": return c.f2 - c.f1
                case "id": return c.id
                default: return c.edge
                }
            }
        case .fractal: return fractal()
        case .checker:
            let (cx, cy) = period("count")
            return each { u, v in
                let a = Self.square(u * Float(cx) * 0.5, fp * Float(cx) * 0.5)
                let b = Self.square(v * Float(cy) * 0.5, fp * Float(cy) * 0.5)
                return 0.5 - 0.5 * a * b
            }
        case .stripes:
            let count = Float(arg("count").whole), slant = Float(arg("slant").whole), width = arg("width").number
            let along = arg("axis").word == "u", soft = arg("softness").number * 0.5
            let reach = fp * count * (1 + slant * slant).squareRoot() + soft
            return each { u, v in
                if width <= 0 { return 0 }
                if width >= 1 { return 1 }
                let t = (along ? u : v) * count + slant * (along ? v : u)
                let f = t - floorf(t)
                let d = f < width ? min(f, width - f) : -min(f - width, 1 - f)
                return Self.cover(d, reach)
            }
        case .dots: return dots()
        case .weave: return weave()
        case .rings:
            let count = arg("count").number, c = arg("center").pairValue, stretch = arg("stretch").number
            let distortion = arg("distortion").number, k = 1 + 8 * arg("sharpness").number
            // Elongate the ring-wobble lattice along v alongside `stretch` while keeping
            // whole-number periods so the tile still repeats seamlessly.
            let vy1 = max(1, Int((4 / stretch).rounded())), vy2 = max(1, Int((8 / stretch).rounded()))
            let fy1 = Float(vy1), fy2 = Float(vy2)
            return each { u, v in
                var dx = u - c.x, dy = v - c.y
                dx -= dx.rounded(); dy -= dy.rounded()
                let wobble = TextureNoise.perlin(u * 4, v * fy1, 4, vy1, seed) + 0.5 * TextureNoise.perlin(u * 16, v * fy2, 16, vy2, seed ^ 7)
                let t = (dx * dx + dy * dy / (stretch * stretch)).squareRoot() * count + distortion * wobble
                return powf(t - floorf(t), k)
            }
        case .bricks, .tiles, .hexagons: return cellsPattern()
        case .scratches: return scratches()
        case .cracks: return cracks()
        default: return TextureLane(r: [Float](repeating: 0, count: n))
        }
    }

    /// A square wave of period one, ±1, softened over `footprint` periods.
    @inline(__always) static func square(_ x: Float, _ footprint: Float) -> Float {
        let f = x - floorf(x)
        let d = min(f, Swift.abs(f - 0.5), 1 - f)
        return (f < 0.5 ? 1 : -1) * saturate(d / max(footprint, 1e-7))
    }

    private func fractal() -> TextureLane {
        let scale = arg("scale").pairValue, octaves = arg("octaves").whole
        let lacunarity = arg("lacunarity").number, gain = arg("gain").number, type = arg("type").word
        let basis = ["perlin": 0, "value": 1, "simplex": 2, "cellular": 3][arg("basis").word] ?? 0
        var periods = [(Int, Int)](), amplitudes = [Float](), seeds = [UInt32]()
        var amplitude: Float = 1, step: Float = 1
        for octave in 0..<octaves {
            periods.append((max(1, Int((scale.x * step).rounded())), max(1, Int((scale.y * step).rounded()))))
            amplitudes.append(amplitude)
            seeds.append(TextureHash.mix(node.seed &+ UInt32(octave) &* 0x9e3779b9))
            amplitude *= gain
            step *= lacunarity
        }
        let total = max(1e-6, amplitudes.reduce(0, +))
        return each { u, v in
            var sum: Float = 0
            for k in 0..<octaves {
                let (px, py) = periods[k]
                let x = TextureNoise.basis(basis, u * Float(px), v * Float(py), px, py, seeds[k])
                switch type {
                case "ridged":
                    let r = 1 - Swift.abs(x)
                    sum += amplitudes[k] * r * r
                case "turbulence": sum += amplitudes[k] * Swift.abs(x)
                default: sum += amplitudes[k] * x
                }
            }
            let mean = sum / total
            return type == "fbm" ? saturate(mean * 0.5 + 0.5) : saturate(type == "turbulence" ? mean * 1.6 : mean)
        }
    }

    private func dots() -> TextureLane {
        let (cx, cy) = period("count"), radius = arg("radius").number, jitter = arg("jitter").number
        let variation = arg("sizeVariation").number, output = arg("output").word, seed = node.seed
        let cell = min(1 / Float(cx), 1 / Float(cy)), fp = spot.footprint / cell
        return each { u, v in
            let x = u * Float(cx), y = v * Float(cy), ci = Int(floorf(x)), cj = Int(floorf(y))
            var best: Float = 0, id: Float = 0
            let reach = jitter > 0 ? 1 : 0
            for b in -reach...reach {
                for a in -reach...reach {
                    let h = TextureHash.cell(TextureNoise.wrap(ci + a, cx), TextureNoise.wrap(cj + b, cy), seed)
                    let ox = jitter * (TextureHash.unit(h) - 0.5), oy = jitter * (TextureHash.unit(TextureHash.mix(h ^ 3)) - 0.5)
                    let r = radius * (1 - variation * TextureHash.unit(TextureHash.mix(h ^ 5)))
                    // Distances in units of the shorter cell side.
                    let dx = (Float(ci + a) + 0.5 + ox - x) / Float(cx), dy = (Float(cj + b) + 0.5 + oy - y) / Float(cy)
                    let d = (dx * dx + dy * dy).squareRoot() / cell
                    let value: Float
                    switch output {
                    case "dome": value = (r > 0 ? saturate(1 - (d / r) * (d / r)) : 0).squareRoot()
                    default: value = Self.cover(r - d, fp)
                    }
                    if value > best { best = value; id = TextureHash.unit(TextureHash.mix(h ^ 9)) }
                }
            }
            return output == "id" ? id : best
        }
    }

    private func weave() -> TextureLane {
        let count = arg("count").whole, twill = arg("pattern").word == "twill", width = arg("width").number * 0.5
        let output = arg("output").word, fp = spot.footprint * Float(count)
        return each { u, v in
            let x = u * Float(count), y = v * Float(count)
            let i = Int(floorf(x)), j = Int(floorf(y)), fx = x - floorf(x), fy = y - floorf(y)
            let warpOver = twill ? TextureNoise.wrap(i - j, 4) < 2 : (i + j) & 1 == 0
            func profile(_ f: Float) -> Float {
                let t = (f - 0.5) / width
                return saturate(1 - t * t).squareRoot() * Self.cover(width - Swift.abs(f - 0.5), fp)
            }
            let bulgeY = sinf(.pi * fy), bulgeX = sinf(.pi * fx)
            let warp = profile(fx) * (warpOver ? 0.5 + 0.5 * bulgeY : 0.5 - 0.3 * bulgeY)
            let weft = profile(fy) * (warpOver ? 0.5 - 0.3 * bulgeX : 0.5 + 0.5 * bulgeX)
            switch output {
            case "mask": return max(Self.cover(width - Swift.abs(fx - 0.5), fp), Self.cover(width - Swift.abs(fy - 0.5), fp))
            case "weft": return weft > warp ? 1 : 0
            default: return max(warp, weft)
            }
        }
    }
}
