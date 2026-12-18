import Foundation

private let up = V3(0, 1, 0)

extension SceneryMesh {
    // A ribbon can bend and twist between its endpoints. Normals describe the
    // volume of the foliage, not the flat plane carrying the needle texture.
    private mutating func spray(_ plant: SceneryFoliage, _ a: V3, _ b: V3, _ widthA: V3, _ widthB: V3,
                                _ normal: V3, root: Float = 1, tip: Float = 0, spread: Float = 0.67) {
        let (origin, extent) = plant.cell
        let scale: Float = 1 / 1024
        let left = origin.x * scale, right = (origin.x + extent.x) * scale
        let top = (origin.y + tip * extent.y) * scale, bottom = (origin.y + root * extent.y) * scale
        let side = normalized(widthA) * spread
        let l = normalized(normal - side), r = normalized(normal + side)
        let i = UInt32(vertices.count)
        vertices.append(Vertex(position: a - widthA, normal: l, uv: V2(left, bottom)))
        vertices.append(Vertex(position: a + widthA, normal: r, uv: V2(right, bottom)))
        vertices.append(Vertex(position: b + widthB, normal: r, uv: V2(right, top)))
        vertices.append(Vertex(position: b - widthB, normal: l, uv: V2(left, top)))
        quad(i, i + 1, i + 2, i + 3)
    }

    mutating func tuft(_ plant: SceneryFoliage, base: V3, size: Float, angle: Float, blades: Int) {
        let radius = size * (plant == .fern || plant == .shrub ? 0.85 : 0.64)
        for k in 0..<blades {
            let theta = angle + Float(k) * (Float.pi / Float(blades))
            let span = V3(cosf(theta), 0, sinf(theta))
            let outward = cross(up, span)
            let start = base - up * (0.22 * size)
            let end = base + (up + outward * 0.34) * size
            spray(plant, start, end, span * radius, span * (radius * 1.23), up + outward * 0.35)
        }
    }

    mutating func conifer(base: V3, height: Float, angle: Float, fir: Bool, lod: Int,
                          seed: UInt32, bark: inout SceneryMesh, crowns: inout SceneryMesh) {
        var rng = SceneryRandom(seed)
        let east = V3(cosf(angle), 0, sinf(angle))
        let axis = (up + east * (rng.signed() * 0.057)) * height
        let radius = height * ((fir ? 0.25 : 0.213) + 0.039 * rng.signed())
        let card: SceneryFoliage = fir ? .distantFir : .distantSpruce
        let detail = height < 9 ? lod + 1 : lod
        // Keep the same crossed silhouettes and common leader at every level.
        // In the near field they model the dense heart behind individual sprays.
        // Both crossed cards share one upward cone normal along the trunk so a
        // card seen nearly edge-on never jumps across a crease or flips downward.
        let distant = detail >= 2
        let width = radius * (distant ? 1.21 : 0.65)
        let foot = base - up * (distant ? min(4.7, height * 0.18) : 0)
        for i in 0..<2 {
            let span = i == 0 ? east : cross(east, up)
            crowns.spray(card, foot, base + axis, span * width, span * (width * 0.94), up, spread: 0.25)
        }
        if distant { return }

        let trunk = height * (0.012 + rng.unit() * 0.007)
        let sides = detail == 0 ? 9 : 6
        bark.shaft(base - up * 0.88, base + axis * 0.976, trunk, trunk * 0.065, sides: sides)
        if detail == 0 {
            bark.shaft(base - up * 0.71, base + axis * 0.085, trunk * 2.15, trunk * 0.89, sides: sides)
            for i in 0..<5 {
                let theta = angle + Float(i) * 1.25664
                let root = V3(cosf(theta), 0, sinf(theta)) * (trunk * 3.1)
                bark.shaft(base + axis * 0.03, base + root - up * 0.29, trunk * 0.71, trunk * 0.17, sides: 4)
            }
        }

        let first = (fir ? 0.16 : 0.21) + rng.signed() * 0.064
        let plant: SceneryFoliage = fir ? .fir : .spruce
        let tiers = 8 + Int(rng.unit() * 3)
        for tier in 0..<tiers {
            // Broken whorls turn around the trunk as they climb. The first
            // four limbs in each tier persist when fine branchlets drop out.
            let t = (Float(tier) + 0.26 * rng.signed()) / Float(tiers)
            let phase = angle + Float(tier) * 2.399963 + rng.signed() * 0.42
            let center = base + axis * (first + t * (0.972 - first))
            let spread = radius * (1 - t * (0.32 + t * 0.64))
            let branches = detail == 0 ? 6 : 4
            var whorl = SceneryRandom(seed &+ UInt32(tier) &* 0x9e3779b9)
            for i in 0..<branches {
                let theta = phase + Float(i) * 2.399963 + whorl.signed() * 0.28
                let out = V3(cosf(theta), 0, sinf(theta))
                let lateral = cross(out, up)
                let start = center + axis * (whorl.signed() * 0.033)
                let reach = spread * (1 + 0.18 * whorl.signed()) * (i < 4 ? 1 : 0.72)
                let droop = (fir ? 0.24 : 0.38) - t * 0.64 + whorl.signed() * 0.17
                let end = start + out * reach + up * (0.024 * height - droop * reach)
                let half = reach * (detail == 0 ? 0.56 : 0.68) + height * 0.008
                let span = normalized(lateral + up * (whorl.signed() * 0.62)) * half
                let n = up * (0.47 + 0.41 * t) + out
                if detail == 0 {
                    let elbow = mix(start, end, 0.56) - up * (reach * (fir ? 0.17 : 0.1))
                    if tier < 4 && i < 4 {
                        bark.shaft(start, elbow, trunk * (0.24 - 0.13 * t), trunk * 0.049, sides: 3)
                    }
                    spray(plant, start, elbow, span, span, n, tip: 0.44)
                    spray(plant, elbow, end, span, lateral * half, n, root: 0.44)
                    let fan = (up * 0.48 - lateral * 0.26) * half
                    spray(plant, start, end, fan, fan, n)
                } else {
                    spray(plant, start, end, span, span, n)
                    if i == 0 { spray(plant, start, end, up * (half * 0.63), up * (half * 0.56), n) }
                }
            }
        }
    }
}
