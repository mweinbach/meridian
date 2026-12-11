import Foundation

/// A first-order reflection from a finite collision face. Gain is a
/// pressure factor before distance attenuation, delay is measured from
/// the original event time. The late room return is independent.
public struct AcousticReflection: Encodable, Sendable {
    public let entity: String
    public let point: D3
    public let distance, delaySeconds: Double
    public let gain, filter: Float
}

/// Receiver controls prepared on the simulation thread. The same outgoing
/// pressure signal reaches the two ears at different times on each path.
struct ReflectionTap: Sendable {
    let gain: V2
    let left, right: Int
    let filter: Float

    init(_ path: AcousticReflection, camera: Camera, samplesPerMeter: Float, base: Int, level: Float,
         pathSpread: Float = 0) {
        let r = Float(path.distance), vector = V3(path.point - camera.position)
        let side = min(0.96, max(-0.96, dot(camera.right, vector) / length(vector)))
        let center = r * samplesPerMeter
        let offset = 0.085 * samplesPerMeter * side
        gain = V2(1-side,1+side).squareRoot() * (path.gain * level)
        left = max(0, Int((center + offset).rounded()) - base)
        right = max(0, Int((center - offset).rounded()) - base)
        // Only the coherent part of a distributed source forms a specular
        // return. A one-pole approximation rolls it off as path variation
        // across the source approaches a wavelength. Point strikes use zero.
        let coherent: Float = pathSpread > 0 ? -expm1f(-1 / (pathSpread * samplesPerMeter)) : 1
        filter = min(path.filter, coherent, 1 / (1 + 0.021 * r))
    }
}

/// The longest permitted detour is 65 ms. All voices share this 85 ms
/// return line so an echo does not require a second simulation or voice.
struct ReflectionLine: Sendable {
    private var buffer = [V2](repeating: .zero, count: 4096)
    private var head = 0
    private var remaining = 0
    var idle: Bool { remaining == 0 }

    mutating func send(_ input: Float, to taps: [ReflectionTap], state: inout V4) {
        for i in taps.indices {
            let tap = taps[i]
            state[i] += (input - state[i]) * tap.filter
            let reflection = tap.gain * state[i]
            buffer[(head + tap.left) & 4095].x += reflection.x
            buffer[(head + tap.right) & 4095].y += reflection.y
            remaining = max(remaining, max(tap.left,tap.right) + 1)
        }
    }

    mutating func sample() -> V2 {
        guard remaining > 0 else { return .zero }
        let value = buffer[head]
        buffer[head] = .zero
        head = (head + 1) & 4095
        remaining -= 1
        return value
    }
}

extension Game {
    /// Mirror the source across each candidate plane, then check that the
    /// path lands inside the face and both physical segments are open.
    func reflectedPaths(from ear: D3, to source: D3, excluding a: String?, and b: String?,
                        medium: AcousticMedium, emittingNormal: D3? = nil) -> [AcousticReflection] {
        let limit = physics.reflectionPaths
        let direct = (ear - source).norm
        guard limit > 0, direct < 40 else { return [] }
        let speed = medium.speed, impedance = medium.impedance
        let longest = direct + min(26, 0.065 * speed)
        let mid = ear + (source - ear) * 0.5
        let extent = D3(repeating: longest * 0.5)
        let exclusions = [a,b].compactMap { $0 }.compactMap { entities[$0] }.map { structuralShell(of: $0).id }
        var candidates: [AcousticReflection] = []
        collisionIndex.visit(self, low: mid - extent, high: mid + extent) { object in
            guard object.id != a, object.id != b, object.body?.kind != .trigger, object.body?.shape != .sphere else { return }
            let shape = CharacterObstacle(object)
            let listener = shape.basis.inverse(ear - shape.center)
            let point = shape.basis.inverse(source - shape.center)
            for i in 0..<3 {
                let side = listener[i] >= 0 ? 1.0 : -1.0
                let fromPlane = listener[i] * side - shape.half[i]
                let toPlane = point[i] * side - shape.half[i]
                guard fromPlane > 0.005, toPlane > 0.005 else { continue }
                let distance = sqrt(direct * direct + 4 * fromPlane * toPlane)
                guard distance <= longest else { continue }
                let t = fromPlane / (fromPlane + toPlane)
                var hit = listener + (point - listener) * t
                hit[i] = side * shape.half[i]
                let j = (i + 1) % 3, k = (i + 2) % 3
                let width = shape.half[j] - abs(hit[j]), height = shape.half[k] - abs(hit[k])
                guard min(width,height) > 0 else { continue }
                let shell = structuralShell(of: object)
                guard !exclusions.contains(shell.id) else { continue }
                // At 1 kHz, how much of the first Fresnel zone fits the
                // panel? This fades a reflection as it approaches an edge.
                let incidence = (fromPlane + toPlane) / distance
                let zone = sqrt(0.001 * speed * distance * t * (1-t) / incidence)
                let area = min(1, width / zone) * min(1, height / zone)
                let m = physicalMaterial(of: shell)
                let thickness = shell.wallThickness.map(Double.init) ?? 2 * shape.half[i]
                let mass = thickness * m.density * Double(shell.body?.solidFraction ?? 1)
                let reactance = .pi * 1000 * mass * incidence / impedance
                let reflection = reactance / hypot(1, reactance)
                let gain = reflection * area * (1 - m.porosity) * sqrt(1 - m.lossFactor)
                guard gain > 0.01 else { continue }
                let cutoff = speed / (4 * Double.pi * max(0.0001, m.roughness) * incidence)
                let response = 1 - exp(-2 * .pi * cutoff / 48_000)
                let p = shape.center + shape.basis.rotate(hit)
                // An airborne return cannot leave through the underside
                // of the emitting sheet. Reject it before ranking paths,
                // so a strong submerged floor cannot evict an exposed wall.
                if let emittingNormal, (p - source).projected(on: emittingNormal) < 0 { continue }
                let item = AcousticReflection(entity: object.id, point: p, distance: distance,
                    delaySeconds: distance / speed, gain: Float(gain), filter: Float(response))
                let rank = gain / max(1, distance)
                let insertion = candidates.firstIndex {
                    let other = Double($0.gain) / max(1, $0.distance)
                    return rank > other || (rank == other && object.id < $0.entity)
                } ?? candidates.endIndex
                guard insertion < limit * 3 else { continue }
                candidates.insert(item, at: insertion)
                if candidates.count > limit * 3 { candidates.removeLast() }
            }
        }
        var result = [AcousticReflection]()
        for path in candidates {
            func visible(_ origin: D3) -> Bool {
                let leg = path.point - origin, length = leg.norm
                let end = path.point - leg * (0.003 / length)
                let trace = acousticPath(from: origin, to: end, clearance: 0, excluding: a, and: b,
                                         includeReflections: false, atInterface: !medium.isLiquid)
                return trace.barriers == 0 && (!medium.isLiquid || (trace.interfaceCrossings == 0 && trace.receiverSpeed == speed))
            }
            if visible(ear) && visible(source) { result.append(path) }
            if result.count == limit { break }
        }
        return result
    }
}
