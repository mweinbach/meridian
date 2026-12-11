import Foundation

// MSL and GLSL both store three consecutive rows per room.
@_spi(MeridianShaders) public let meridianSurfaceWetness = """
if (wet <= 0.0f) return 0.0f;
float4 hit = float4(point, 1.0f);
for (int i = 0; i < 12; i += 3) {
    float4 x = SHELTER_ROW(i);
    if (dot(x.xyz, x.xyz) == 0.0f) break;
    if (abs(dot(hit, x)) <= 1.0f &&
        abs(dot(hit, SHELTER_ROW(i+1))) <= 1.0f &&
        abs(dot(hit, SHELTER_ROW(i+2))) <= 1.0f) return 0.0f;
}
return wet;
"""

/// Oriented room in a local frame. Subtract world positions in Double before
/// narrowing so the same volume serves both distant worlds and camera-relative
/// rain meshes. The precomputed axes are shared by every drop in a frame.
struct WeatherShelter: Equatable, Sendable {
    private(set) var center: V3
    let half: V3
    private let x, y, z: V3

    init(_ volume: Entity, relativeTo origin: D3, margin: Float = 0) {
        let basis = Basis(volume)
        center = V3(volume.position - origin)
        half = volume.scale * 0.5 + margin
        x = V3(basis.x)
        y = V3(basis.y)
        z = V3(basis.z)
    }

    private func local(_ point: V3) -> V3 {
        let d = point - center
        return V3(dot(d, x), dot(d, y), dot(d, z))
    }

    func contains(_ point: V3) -> Bool {
        let p = local(point)
        return abs(p.x) <= half.x && abs(p.y) <= half.y && abs(p.z) <= half.z
    }

    var distanceSquared: Float {
        let p = local(.zero)
        let d = V3(max(0, abs(p.x) - half.x), max(0, abs(p.y) - half.y), max(0, abs(p.z) - half.z))
        return dot(d, d)
    }

    func shifted(by displacement: V3) -> Self {
        var result = self
        result.center += displacement
        return result
    }

    // Three affine rows transform a camera-relative hit into a unit box.
    var rows: (V4, V4, V4) {
        (V4(x, -dot(center, x)) / half.x, V4(y, -dot(center, y)) / half.y, V4(z, -dot(center, z)) / half.z)
    }

    /// Conservatively reject the whole swept billboard at the wall. Checking
    /// only the drop center lets wind-driven tails and splash tips leak in.
    func intersects(_ start: V3, _ end: V3, radius: Float) -> Bool {
        let a = local(start), b = local(end)
        for axis in 0..<3 {
            let extent = half[axis] + radius
            if min(a[axis], b[axis]) > extent || max(a[axis], b[axis]) < -extent { return false }
        }
        return true
    }
}

extension RenderScene {
    /// Four nearest interiors for all surface shaders. The zero row terminates
    /// the list without spending another fragment uniform on the count.
    @_spi(MeridianShaders) public func shelterRows(_ index: Int) -> (V4, V4, V4) {
        shelters.indices.contains(index) ? shelters[index].rows : (.zero, .zero, .zero)
    }
}

extension Game {
    /// Physical shelter is the union of explicitly enabled room interiors.
    /// Audio priority, acoustic falloff and camera position have no effect.
    public func isWeatherSheltered(at point: D3) -> Bool {
        for id in roomVolumeIDs where entities[id]?.reverb?.shelter == true {
            if let volume = presentedEntity(id), WeatherShelter(volume, relativeTo: point).contains(.zero) {
                return true
            }
        }
        return false
    }

    /// Local exposure for actors. Sky lighting, cloud motion and precipitation
    /// outside a doorway still use the world environment.
    public func weather(at point: D3) -> Weather? {
        localWeather(currentEnvironment.weather, at: point)
    }

    func localWeather(_ outside: Weather?, at point: D3) -> Weather? {
        isWeatherSheltered(at: point) ? Weather() : outside
    }

    // Rank by distance to the oriented extent, so a large room containing the
    // camera stays active even when its center is far away. Use the same four
    // for CPU, GPU and mirrored hits. Physics and rain have no four-room cap.
    func surfaceShelters(around eye: D3) -> [WeatherShelter] {
        var nearest = [(room: WeatherShelter, distance: Float)]()
        for id in roomVolumeIDs where entities[id]?.reverb?.shelter == true {
            guard let volume = presentedEntity(id) else { continue }
            // Cover interpolation error when the floor coincides with the
            // bottom of the room. Keep this 0.1 mm margin out of physics.
            let room = WeatherShelter(volume, relativeTo: eye, margin: 0.0001)
            let distance = room.distanceSquared
            let i = nearest.firstIndex { $0.distance > distance } ?? nearest.count
            if i >= 4 { continue }
            nearest.insert((room, distance), at: i)
            if nearest.count > 4 { nearest.removeLast() }
        }
        return nearest.map(\.room)
    }

    func rainShelters(around eye: D3) -> [WeatherShelter] {
        var result = [WeatherShelter]()
        for id in roomVolumeIDs where entities[id]?.reverb?.shelter == true {
            guard let volume = presentedEntity(id) else { continue }
            let room = WeatherShelter(volume, relativeTo: eye)
            if length(room.center) <= Float(RainField.side) + length(room.half) { result.append(room) }
        }
        return result
    }
}
