import Foundation

extension TerrainField {
    func appendObservatory(around center: D3, to parts: inout [TerrainPart]) {
        let x = 45.0, z = -170.0
        guard abs(center.x - x) < 4096, abs(center.z - z) < 4096 else { return }
        let island = D3(x, height(x, z), z)
        for part in Observatory.batches {
            parts.append(TerrainPart(mesh: part.mesh, material: part.material, center: island))
        }
    }
}

/// A solar armillary carried by a vaulted gallery on the island. The front of
/// the gallery faces +Z. All measurements are in metres above the island crest.
private struct Observatory {
    private var stone = SceneryMesh(repeatMetres: 4)
    private var footings = SceneryMesh(repeatMetres: 3.1)
    private var copper = SceneryMesh(repeatMetres: 1.85)
    private var gilt = SceneryMesh(repeatMetres: 1.85)
    private var fire = SceneryMesh()
    private let floor: Float = 0.07

    static let batches: [TerrainPart] = {
        var hall = Observatory()
        hall.gallery()
        hall.forecourt()
        hall.armillary()
        var parts = [TerrainPart]()
        hall.footings.append(to: &parts, center: .zero, material: ScenerySurfaces.granite)
        hall.stone.append(to: &parts, center: .zero, material: ScenerySurfaces.ashlar)
        hall.copper.append(to: &parts, center: .zero, material: ScenerySurfaces.bronze)
        var gilded = ScenerySurfaces.bronze
        gilded.color = V3(1.85, 1.86, 1.28)
        gilded.roughness = 0.68
        hall.gilt.append(to: &parts, center: .zero, material: gilded)
        hall.fire.append(to: &parts, center: .zero,
                         material: Material(color: V3(0.93, 0.51, 0.136), emission: V3(5.8, 2.02, 0.34)))
        return parts
    }()

    private mutating func gallery() {
        footings.block(.zero, -12, floor - 0.34, 20.6, 5.3, taper: 0.93)
        stone.block(.zero, floor - 0.34, floor, 19.44, 5.25)
        for bay in -2...2 { vault(Float(bay) * 6.4) }
        for pier in -3...2 {
            let x = (Float(pier) + 0.5) * 6.4
            let at = V3(x, 0, 0)
            stone.block(at, floor, 4.13, 0.88, 4.16)
            footings.block(at, floor - 0.01, 0.99, 1.19, 4.74, taper: 0.93)
            stone.block(at, 3.77, 4.17, 1.03, 4.58)
            for side: Float in [-1, 1] {
                let wall = V3(x, 0, side * 4.19)
                stone.shaft(wall + V3(0, 0.87, 0), wall + V3(0, 3.94, 0), 0.47, 0.36, sides: 8)
                copper.block(wall, 3.54, 3.72, 0.43, 0.45)
            }
        }
        footings.block(.zero, 7.93, 8.33, 19.52, 4.69)
        stone.block(.zero, 8.32, 8.87, 19.75, 4.93)
        copper.block(.zero, 8.87, 9.01, 19.88, 5.03)
        for side: Float in [-1, 1] {
            for i in -8...8 {
                let at = V3(Float(i) * 1.84, 0, side * 4.59)
                stone.block(at, 9, 9.93, 0.21, 0.23, taper: 0.76)
                if i.isMultiple(of: 4) { gilt.block(at, 9.85, 10.33, 0.26, 0.26, taper: 0.29) }
            }
            copper.block(V3(0, 0, side * 4.59), 9.9, 10.08, 15.3, 0.22)
            lanternTower(side)
        }
    }

    private mutating func vault(_ x: Float) {
        let center = V3(x, 4.13, 0)
        let segments = 13
        func radial(_ i: Int) -> V3 {
            let a = Float(i) * (.pi / Float(segments))
            return V3(cosf(a), sinf(a), 0)
        }
        // Each voussoir has its own soffit, front and rear. The taller keystone
        // projects from the surrounding stone on both faces of the arcade.
        for i in 0..<segments {
            let a = radial(i), b = radial(i + 1)
            let key = i == segments / 2
            let depth: Float = key ? 4.64 : (i.isMultiple(of: 2) ? 4.41 : 4.34)
            let p = center + a * 3.2, q = center + b * 3.2
            let inner: Float = key ? 2.14 : 2.32
            stone.extrude(center + a * inner, p, q, center + b * inner, depth: depth)
            stone.extrude(q, p, V3(p.x, 7.94, 0), V3(q.x, 7.94, 0), depth: 4.16)
        }
        for side: Float in [-1, 1] {
            let origin = V3(x, 6.96, side * 4.64)
            copper.shaft(origin, origin + V3(0, 0, side * 0.11), 0.307, 0.263, sides: 8, capped: true)
        }
    }

    private mutating func lanternTower(_ side: Float) {
        let at = V3(side * 17.7, 0, 0)
        footings.block(at, -13, 1.77, 4.38, 6.53, taper: 0.85)
        stone.block(at, 1.77, 10.26, 3.72, 5.54, taper: 0.81)
        stone.block(at, 10.26, 10.88, 3.41, 4.95)
        copper.block(at, 10.88, 11.18, 3.33, 4.88)
        stone.block(at, 11.18, 21.37, 2.92, 3.98, taper: 0.68)
        for face: Float in [-1, 1] {
            let axis = at + V3(0, 0, face * 3.6)
            footings.block(axis, 11.18, 18.71, 0.72, 0.62, taper: 0.65)
            copper.block(axis, 18.71, 20.97, 0.59, 0.56, taper: 0.21)
            // Slender flanking buttresses frame the arch and the pivot bearing.
            for edge: Float in [-1, 1] {
                let p = axis + V3(edge * 1.76, 0, 0)
                stone.shaft(p + V3(0, 11.15, 0), p + V3(0, 21.4, -face * 1.21), 0.57, 0.34, sides: 8)
                gilt.block(p, 11.23, 11.57, 0.61, 0.62)
            }
        }
        stone.block(at, 21.37, 21.86, 2.56, 3.12)
        copper.block(at, 21.86, 22.31, 2.73, 3.33, taper: 0.94)
        stone.block(at, 22.31, 25.87, 2.18, 2.46)
        for front: Float in [-1, 1] {
            let normal = V3(0, 0, front)
            let bearing = at + V3(0, 24.51, front * 2.43)
            copper.shaft(bearing, bearing + normal * 0.32, 1.21, 1.14, sides: 16, capped: true)
            gilt.shaft(bearing + normal * 0.31, bearing + normal * 0.49, 0.69, 0.58, sides: 12, capped: true)
        }
        stone.block(at, 25.87, 26.39, 2.42, 2.78)
        // A weathered, open-sided lantern under a ribbed oxidised cap.
        for i in 0..<8 {
            let a = Float(i) * (.pi / 4)
            let rib = at + V3(cosf(a), 0, sinf(a)) * 1.85
            stone.shaft(rib + V3(0, 26.37, 0), rib + V3(0, 30.41, 0), 0.26, 0.18, sides: 6)
            let seam = at + V3(cosf(a), 0, sinf(a)) * 2.19
            gilt.shaft(seam + V3(0, 30.82, 0), at + V3(0, 34.63, 0), 0.092, 0.047, sides: 4)
        }
        fire.shaft(at + V3(0, 26.5, 0), at + V3(0, 29.96, 0), 0.39, 0.19, sides: 8, capped: true)
        copper.shaft(at + V3(0, 30.39, 0), at + V3(0, 30.84, 0), 2.41, 2.27, sides: 12, capped: true)
        copper.shaft(at + V3(0, 30.81, 0), at + V3(0, 34.17, 0), 2.09, 0.23, sides: 12)
        gilt.shaft(at + V3(0, 33.86, 0), at + V3(0, 36.72, 0), 0.34, 0.037, sides: 8)
    }

    private mutating func forecourt() {
        // The controller walks the terrain. Center each tread on its grade so
        // no step rises more than a boot above that continuous surface.
        stone.block(V3(0, 0, 5.625), -5.7, floor, 4.5, 0.375)
        let run: Float = 0.32
        for i in 0..<32 {
            let z = 6 + (Float(i) + 0.5) * run
            let y = floor - (z - 6) * Float(TerrainField.stairGrade)
            stone.block(V3(0, 0, z), y - 5.7, y, 4.5 + Float(i) * 0.048, run * 0.5)
        }
        for side: Float in [-1, 1] {
            for i in 0..<5 {
                let at = V3(side * (7.32 + Float(i) * 1.1), 0, 8.12 + Float(i) * 2.93)
                let h = 0.03 - Float(i * i) * 0.36
                let drums = side > 0 ? [6, 4, 1, 2, 3][i] : [6, 6, 5, 1, 1][i]
                footings.block(at, h - 9, h, 1.48, 1.48, taper: 0.82)
                stone.block(at, h, h + 0.43, 1, 1)
                for j in 0..<drums {
                    let y = h + 0.43 + Float(j) * 0.91
                    let r = 0.73 - Float(j) * 0.048
                    stone.shaft(at + V3(0, y, 0), at + V3(0, y + 0.91, 0), r, r - 0.033,
                                sides: 9, capped: j == drums - 1)
                }
                if drums == 6 {
                    copper.block(at, h + 5.87, h + 6.08, 0.74, 0.74)
                    stone.block(at, h + 6.08, h + 6.55, 0.74, 0.74, taper: 1.29)
                    gilt.block(at, h + 6.55, h + 7.88, 0.57, 0.57, taper: 0.14)
                }
            }
        }
    }

    private mutating func armillary() {
        let center = V3(0, 24.51, 0)
        let x = V3(1, 0, 0), y = V3(0, 1, 0), z = V3(0, 0, 1)
        copper.hoop(center, x, y, 14.14, 16.15, 0.84, segments: 96)
        gilt.hoop(center, x, y, 15.89, 16.25, 1.01, segments: 96)
        gilt.hoop(center, x, y, 14, 14.37, 0.99, segments: 96)
        fire.hoop(center, x, y, 14.54, 14.72, 0.87, segments: 96)
        for i in 0..<72 {
            let a = Float(i) * (.pi / 36)
            let radial = V3(cosf(a), sinf(a), 0), tangent = cross(z, radial)
            let major = i.isMultiple(of: 6)
            let apex = center + radial * (major ? 17.34 : 15.81)
            let foot = center + radial * (major ? 14.83 : 15.21)
            let width = tangent * (major ? 0.34 : 0.071)
            gilt.extrude(foot + width, foot - width, apex - width * 0.21, apex + width * 0.21, depth: 1.07)
        }
        for sign: Float in [-1, 1] {
            let u = V3(0.8660254, sign * 0.5, 0)
            let v = cross(z, u) * 0.48 + z * 0.877268
            let radius: Float = sign > 0 ? 13.4 : 11.86
            copper.hoop(center, u, v, radius - 0.64, radius, 0.24, segments: 72)
            gilt.hoop(center, u, v, radius - 0.17, radius + 0.07, 0.32, segments: 72)
            for direction: Float in [-1, 1] {
                let axle = u * direction
                gilt.shaft(center + axle * 2.31, center + axle * 14.31, 0.096, 0.176, sides: 8)
                copper.shaft(center + axle * 13.51, center + axle * 14.31, 0.48, 0.63, sides: 10, capped: true)
            }
        }
        gilt.hoop(center, x, y, 3.82, 4.07, 0.28, segments: 48)
        fire.sun(center, radius: 2.67)
        copper.hoop(center, x, z, 2.58, 2.96, 0.16, segments: 40)
        for i in 0..<16 {
            let a = Float(i) * (.pi / 8)
            let axis = x * cosf(a) + y * sinf(a)
            let length: Float = i.isMultiple(of: 4) ? 6.24 : 4.56
            gilt.shaft(center + axis * 2.51, center + axis * length, 0.25, 0.031, sides: 4)
        }
    }
}

private extension SceneryMesh {
    mutating func block(_ at: V3, _ low: Float, _ high: Float, _ width: Float, _ depth: Float, taper: Float = 1) {
        let a = V3(-width, 0, depth), b = V3(width, 0, depth)
        let base = at + V3(0, low, 0), top = at + V3(0, high, 0)
        let c = a * taper, d = b * taper
        face(base + a, base + b, top + d, top + c)
        face(base + b, base - a, top - c, top + d)
        face(base - a, base - b, top - d, top - c)
        face(base - b, base + a, top + c, top - d)
        face(top + c, top + d, top - c, top - d)
        face(base + a, base - b, base - a, base + b)
    }

    mutating func extrude(_ a: V3, _ b: V3, _ c: V3, _ d: V3, depth: Float) {
        let z = V3(0, 0, depth)
        face(a + z, b + z, c + z, d + z)
        face(a - z, d - z, c - z, b - z)
        face(a - z, b - z, b + z, a + z)
        face(b - z, c - z, c + z, b + z)
        face(c - z, d - z, d + z, c + z)
        face(d - z, a - z, a + z, d + z)
    }

    mutating func hoop(_ center: V3, _ x: V3, _ y: V3, _ inner: Float, _ outer: Float,
                       _ halfDepth: Float, segments: Int) {
        let z = cross(x, y) * halfDepth
        var a = x
        for i in 1...segments {
            let angle = Float(i % segments) * (2 * .pi / Float(segments))
            let b = x * cosf(angle) + y * sinf(angle)
            let p = center + a * inner, q = center + b * inner
            let r = center + a * outer, s = center + b * outer
            face(p + z, r + z, s + z, q + z)
            face(p - z, q - z, s - z, r - z)
            face(r + z, r - z, s - z, s + z)
            face(p - z, p + z, q + z, q - z)
            a = b
        }
    }

    mutating func sun(_ center: V3, radius: Float) {
        let steps = 12, sides = 24
        for i in 0...steps {
            let latitude = Float(i) * (.pi / Float(steps)) - .pi * 0.5
            for j in 0..<sides {
                let longitude = Float(j) * (2 * .pi / Float(sides))
                let n = V3(cosf(longitude) * cosf(latitude), sinf(latitude), -sinf(longitude) * cosf(latitude))
                let id = UInt32(vertices.count)
                vertices.append(Vertex(position: center + n * radius, normal: n, uv: .zero))
                if i > 0 {
                    let next = j + 1 == sides ? id - UInt32(j) : id + 1
                    let a = id - UInt32(sides), b = next - UInt32(sides)
                    if i != 1 { indices.append(a); indices.append(b); indices.append(next) }
                    if i != steps { indices.append(next); indices.append(id); indices.append(a) }
                }
            }
        }
    }
}
