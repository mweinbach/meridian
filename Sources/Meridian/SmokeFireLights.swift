import Foundation

extension Game {
    /// Share the regular light linking and volume-shadow paths with authored
    /// lights. Appending only to free slots preserves every existing light ID.
    func addingFireLights(to authored: [PointLight], volumes: [RenderVolume], eye: D3) -> [PointLight] {
        var lights = authored
        for vol in volumes {
            guard lights.count < 32 else { break }
            guard let quality = entities[vol.id]?.smokeVolume?.fireLighting, quality != .off,
                  vol.emissionStrength > 0, vol.storage.gridNX > 1 else { continue }
            let available = 32 - lights.count
            let probes = vol.fireLights(eye: eye, split: quality == .offline && available >= 4)
            lights.append(contentsOf: probes)
        }
        return lights
    }
}

extension RenderVolume {
    /// Integrate emission per world-space voxel. Splitting the footprint
    /// preserves two separated flames without changing total radiant power.
    func fireLights(eye: D3, split: Bool) -> [PointLight] {
        struct Moment {
            var power = D3.zero
            var position = D3.zero
            var weight = 0.0
        }
        var bins = [Moment](repeating: Moment(), count: split ? 4 : 1)
        let map = storage.bricks
        let grid = D3(Double(nx), Double(ny), Double(nz))
        let sx = D3(localToWorld.transformVector(V3(1, 0, 0))).norm
        let sy = D3(localToWorld.transformVector(V3(0, 1, 0))).norm
        let sz = D3(localToWorld.transformVector(V3(0, 0, 1))).norm
        let voxelVolume = sx * sy * sz / Double(nx * ny * nz)
        let lut = VolumeHalf.lut
        for k in 0..<nz {
            for j in 0..<ny {
                let row = (k * ny + j) * nx
                for x in stride(from: 0, to: nx, by: 8) {
                    if let map, !map.occupied[map.index(x, j, k)] { continue }
                    for i in x..<min(nx, x + 8) {
                        let t = lut[Int(storage.data[(row + i) * 2 + 1])]
                        guard t > 0.04 && t.isFinite else { continue }
                        let rgb = SoftwareVolumes.blackbodyEmission(temp: t, minK: minKelvin, maxK: maxKelvin,
                                                                   strength: emissionStrength, tint: blackbodyTint)
                        let weight = Double(rgb.max())
                        guard weight > 0 else { continue }
                        let bin = split ? (2 * i >= nx ? 1 : 0) + (2 * k >= nz ? 2 : 0) : 0
                        bins[bin].power += D3(rgb)
                        bins[bin].weight += weight
                        bins[bin].position += D3(Double(i) + 0.5, Double(j) + 0.5, Double(k) + 0.5) * weight
                    }
                }
            }
        }
        var result: [PointLight] = []
        for bin in bins where bin.weight > 0 {
            let center = V3(bin.position / bin.weight / grid)
            let world = eye + D3(localToWorld.transformPoint(center))
            let peak = bin.power.max()
            let intensity = Float(min(1e9, peak * voxelVolume))
            let radius = min(1e6, max(1, 5 * intensity.squareRoot()))
            let light = PointLight(position: world, color: V3(bin.power / peak), intensity: intensity, radius: radius)
            if light.isValid && intensity > 0 { result.append(light) }
        }
        return result
    }
}
