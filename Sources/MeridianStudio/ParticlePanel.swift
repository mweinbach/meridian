#if os(macOS)
import AppKit
import Meridian
import SwiftUI

extension Editor {
    /// Attach, update, or remove `particles` on the selected entity as one undo step.
    @discardableResult func setParticleSystem(_ system: ParticleSystem?, coalesce: String? = nil) -> String? {
        guard let item = entity, item.particles != system else { return nil }
        let shown = message
        message = nil
        let label = system == nil ? "Remove particle system on \(item.id)" : "Edit particle system on \(item.id)"
        edit(label, coalesce: coalesce.map { "particles:\(item.id):\($0)" }) { game in
            if let system {
                try game.setParticleSystem(system, for: item.id)
            } else {
                try game.clearParticleSystem(for: item.id)
            }
        }
        defer { message = shown }
        return message
    }

    /// Trigger an immediate burst on the selected entity's particle system.
    func burstSelectedParticles(count: Int = 32) {
        guard let id = entity?.id, entity?.particles != nil else { return }
        _ = try? game.burstParticles(for: id, count: count)
        objectWillChange.send()
    }

    /// Reset transient particle state and rerun `prewarmTicks` for the selected entity.
    func resetSelectedParticleSystem() {
        guard let id = entity?.id, entity?.particles != nil else { return }
        game.resetParticleSystem(id)
        objectWillChange.send()
    }

    /// Create a new hidden particle emitter entity in front of the camera and select it.
    func addParticleSystem() {
        focusViewport()
        let camera = game.camera
        let forward = D3(camera.forward * 4)
        let position = camera.position + forward
        var entity = Entity(id: name("Particle system"), mesh: "sphere", position: position,
                            scale: V3(repeating: 0.4), hidden: true)
        entity.particles = ParticleSystem(prewarmTicks: 30)
        edit("Add particle system") { game in
            try game.upsert(entity)
            showingMission = false
            choose(.entity(entity.id))
            tool = .select
        }
    }
}

/// Compact inspector section (295 pt width) to add, edit, burst, reset, and remove `ParticleSystem`.
struct ParticlePanel: View {
    @ObservedObject var editor: Editor
    let item: Entity
    @State private var refused: String?

    private func update(_ coalesce: String? = nil, _ mutate: (inout ParticleSystem) -> Void) {
        guard var ps = item.particles else { return }
        mutate(&ps)
        refused = editor.setParticleSystem(ps, coalesce: coalesce)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.muted).padding(.top, 4)
    }

    private func hdrColorPicker(_ title: String, value: V4, set: @escaping (V4) -> Void) -> some View {
        let gain = max(1, max(value.x, max(value.y, value.z)))
        let norm = V3(value.x / gain, value.y / gain, value.z / gain)
        let swatch = Color(.sRGBLinear, red: Double(norm.x), green: Double(norm.y), blue: Double(norm.z), opacity: 1)
        return VStack(spacing: 4) {
            ColorPicker(title, selection: Binding(
                get: { swatch },
                set: { picked in
                    if let rgb = NSColor(picked).usingColorSpace(.genericRGB) {
                        let lr = Float(pow(max(0, rgb.redComponent), 2.2)) * gain
                        let lg = Float(pow(max(0, rgb.greenComponent), 2.2)) * gain
                        let lb = Float(pow(max(0, rgb.blueComponent), 2.2)) * gain
                        set(V4(min(100, lr), min(100, lg), min(100, lb), value.w))
                    }
                }
            ), supportsOpacity: false)
            number("\(title) intensity", Double(gain)) { v in
                let nextGain = max(0, min(100, Float(v)))
                set(V4(min(100, norm.x * nextGain), min(100, norm.y * nextGain), min(100, norm.z * nextGain), value.w))
            }
            number("\(title) alpha", Double(value.w)) { v in
                set(V4(value.x, value.y, value.z, Float(v)))
            }
        }
    }

    private var meshOptions: [String] {
        let all = Set(["cube", "sphere"] + Array(editor.game.shapes.keys) + editor.game.modelNames)
        return all.sorted()
    }

    private func startSize(_ ps: ParticleSystem) -> Float { ps.sizeRamp.first?.value ?? 0.16 }
    private func endSize(_ ps: ParticleSystem) -> Float { ps.sizeRamp.last?.value ?? 0.03 }
    private func startColor(_ ps: ParticleSystem) -> V4 { ps.colorRamp.first?.color ?? V4(1, 1, 1, 1) }
    private func endColor(_ ps: ParticleSystem) -> V4 { ps.colorRamp.last?.color ?? V4(1, 1, 1, 0) }

    private func setSizeEndpoint(_ ps: inout ParticleSystem, isStart: Bool, value: Float) {
        if ps.sizeRamp.isEmpty {
            ps.sizeRamp = [ParticleScalarStop(t: 0, value: value), ParticleScalarStop(t: 1, value: value)]
        } else if ps.sizeRamp.count == 1 {
            let only = ps.sizeRamp[0].value
            ps.sizeRamp = isStart
                ? [ParticleScalarStop(t: 0, value: value), ParticleScalarStop(t: 1, value: only)]
                : [ParticleScalarStop(t: 0, value: only), ParticleScalarStop(t: 1, value: value)]
        } else if isStart {
            ps.sizeRamp[0].value = value
        } else {
            ps.sizeRamp[ps.sizeRamp.count - 1].value = value
        }
    }

    private func setColorEndpoint(_ ps: inout ParticleSystem, isStart: Bool, color: V4) {
        if ps.colorRamp.isEmpty {
            ps.colorRamp = [ParticleColorStop(t: 0, color: color), ParticleColorStop(t: 1, color: color)]
        } else if ps.colorRamp.count == 1 {
            let only = ps.colorRamp[0].color
            ps.colorRamp = isStart
                ? [ParticleColorStop(t: 0, color: color), ParticleColorStop(t: 1, color: only)]
                : [ParticleColorStop(t: 0, color: only), ParticleColorStop(t: 1, color: color)]
        } else if isStart {
            ps.colorRamp[0].color = color
        } else {
            ps.colorRamp[ps.colorRamp.count - 1].color = color
        }
    }

    var body: some View {
        GroupPanel("Particles", "sparkles", expanded: item.particles != nil) {
            if let ps = item.particles {
                Toggle("Enabled", isOn: Binding(
                    get: { ps.enabled },
                    set: { on in update("enabled") { $0.enabled = on } }
                ))
                number("Max particles", Double(ps.maxParticles)) { v in
                    update("maxParticles") { $0.maxParticles = Int(v.rounded()) }
                }
                number("Seed", Double(ps.seed)) { v in
                    update("seed") { $0.seed = UInt64(max(0, v.rounded())) }
                }
                number("Prewarm ticks", Double(ps.prewarmTicks)) { v in
                    update("prewarmTicks") { $0.prewarmTicks = Int(v.rounded()) }
                }
                choice("Space", value: ps.space.rawValue,
                       options: ParticleSpace.allCases.map(\.rawValue),
                       optional: false, labelWidth: 72) { picked in
                    guard let picked, let next = ParticleSpace(rawValue: picked) else { return }
                    update("space") { $0.space = next }
                }

                sectionLabel("Emitter")
                choice("Shape", value: ps.shape.kind.rawValue,
                       options: ParticleEmitterShape.Kind.allCases.map(\.rawValue),
                       optional: false, labelWidth: 72) { picked in
                    guard let picked, let kind = ParticleEmitterShape.Kind(rawValue: picked) else { return }
                    update("shape") {
                        switch kind {
                        case .point: $0.shape = .point
                        case .sphere: $0.shape = .sphere(radius: 0.5)
                        case .box: $0.shape = .box(extents: V3(repeating: 1))
                        case .cone: $0.shape = .cone(angle: 0.35, radius: 0.1)
                        case .surfaceMesh: $0.shape = .surfaceMesh
                        }
                    }
                }
                switch ps.shape {
                case .point, .surfaceMesh:
                    EmptyView()
                case .sphere(let radius):
                    number("Radius · m", Double(radius)) { v in
                        update("shapeRadius") { $0.shape = .sphere(radius: Float(v)) }
                    }
                case .box(let extents):
                    vector("Extents · m", D3(extents), ["X", "Y", "Z"]) { axis, v in
                        var next = extents
                        next[axis] = Float(v)
                        update("shapeExtents") { $0.shape = .box(extents: next) }
                    }
                case .cone(let angle, let radius):
                    number("Angle · rad", Double(angle)) { v in
                        update("shapeAngle") { $0.shape = .cone(angle: Float(v), radius: radius) }
                    }
                    number("Radius · m", Double(radius)) { v in
                        update("shapeRadius") { $0.shape = .cone(angle: angle, radius: Float(v)) }
                    }
                }

                sectionLabel("Emission")
                number("Rate · 1/s", Double(ps.rate)) { v in update("rate") { $0.rate = Float(v) } }
                number("Life min · s", Double(ps.lifetimeMin)) { v in update("lifeMin") { $0.lifetimeMin = Float(v) } }
                number("Life max · s", Double(ps.lifetimeMax)) { v in update("lifeMax") { $0.lifetimeMax = Float(v) } }
                number("Speed min", Double(ps.speedMin)) { v in update("speedMin") { $0.speedMin = Float(v) } }
                number("Speed max", Double(ps.speedMax)) { v in update("speedMax") { $0.speedMax = Float(v) } }
                number("Spin min", Double(ps.rotationSpeedMin)) { v in update("spinMin") { $0.rotationSpeedMin = Float(v) } }
                number("Spin max", Double(ps.rotationSpeedMax)) { v in update("spinMax") { $0.rotationSpeedMax = Float(v) } }

                sectionLabel("Forces & Collision")
                number("Drag · 1/s", Double(ps.drag)) { v in update("drag") { $0.drag = Float(v) } }
                number("Gravity scale", Double(ps.gravityScale)) { v in update("gravity") { $0.gravityScale = Float(v) } }
                choice("Collision", value: ps.collision.kind.rawValue,
                       options: ParticleCollision.Kind.allCases.map(\.rawValue),
                       optional: false, labelWidth: 72) { picked in
                    guard let picked, let kind = ParticleCollision.Kind(rawValue: picked) else { return }
                    update("collision") {
                        switch kind {
                        case .none: $0.collision = .none
                        case .bounce: $0.collision = .bounce(restitution: 0.5, friction: 0.2)
                        case .kill: $0.collision = .kill
                        }
                    }
                }
                if case .bounce(let rest, let fric) = ps.collision {
                    number("Restitution", Double(rest)) { v in
                        update("restitution") { $0.collision = .bounce(restitution: Float(v), friction: fric) }
                    }
                    number("Friction", Double(fric)) { v in
                        update("friction") { $0.collision = .bounce(restitution: rest, friction: Float(v)) }
                    }
                }

                sectionLabel("Rendering")
                choice("Mode", value: ps.renderMode.kind.rawValue,
                       options: ParticleRenderMode.Kind.allCases.map(\.rawValue),
                       optional: false, labelWidth: 72) { picked in
                    guard let picked, let kind = ParticleRenderMode.Kind(rawValue: picked) else { return }
                    update("renderMode") {
                        switch kind {
                        case .billboard: $0.renderMode = .billboard
                        case .stretchedBillboard: $0.renderMode = .stretchedBillboard(speedScale: 0.08, lengthScale: 1.0)
                        case .mesh: $0.renderMode = .mesh(shape: "cube")
                        }
                    }
                }
                switch ps.renderMode {
                case .billboard:
                    EmptyView()
                case .stretchedBillboard(let ss, let ls):
                    number("Speed scale", Double(ss)) { v in
                        update("speedScale") { $0.renderMode = .stretchedBillboard(speedScale: Float(v), lengthScale: ls) }
                    }
                    number("Length scale", Double(ls)) { v in
                        update("lengthScale") { $0.renderMode = .stretchedBillboard(speedScale: ss, lengthScale: Float(v)) }
                    }
                case .mesh(let shape):
                    choice("Mesh", value: shape, options: meshOptions, optional: false, labelWidth: 72) { picked in
                        guard let picked else { return }
                        update("meshShape") { $0.renderMode = .mesh(shape: picked) }
                    }
                }
                choice("Blend", value: ps.blend.rawValue,
                       options: ParticleBlend.allCases.map(\.rawValue),
                       optional: false, labelWidth: 72) { picked in
                    guard let picked, let next = ParticleBlend(rawValue: picked) else { return }
                    update("blend") { $0.blend = next }
                }
                choice("Texture", value: ps.texture, options: editor.game.textureNames,
                       optional: true, labelWidth: 72) { picked in
                    update("texture") { $0.texture = picked }
                }

                sectionLabel("Ramps")
                number("Start size", Double(startSize(ps))) { v in
                    update("sizeStart") { setSizeEndpoint(&$0, isStart: true, value: Float(v)) }
                }
                number("End size", Double(endSize(ps))) { v in
                    update("sizeEnd") { setSizeEndpoint(&$0, isStart: false, value: Float(v)) }
                }
                hdrColorPicker("Start", value: startColor(ps)) { c in
                    update("colorStart") { setColorEndpoint(&$0, isStart: true, color: c) }
                }
                hdrColorPicker("End", value: endColor(ps)) { c in
                    update("colorEnd") { setColorEndpoint(&$0, isStart: false, color: c) }
                }

                if let refused {
                    Label(refused, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11)).foregroundStyle(Ink.gold)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
                    Button {
                        editor.burstSelectedParticles(count: 32)
                    } label: {
                        Text("Burst 32").frame(maxWidth: .infinity)
                    }
                    Button {
                        editor.resetSelectedParticleSystem()
                    } label: {
                        Text("Reset").frame(maxWidth: .infinity)
                    }
                }
                Button(role: .destructive) {
                    refused = editor.setParticleSystem(nil)
                } label: {
                    Text("Remove Particle System").frame(maxWidth: .infinity)
                }.disabled(editor.playing)
            } else {
                Button {
                    refused = editor.setParticleSystem(ParticleSystem(prewarmTicks: 30))
                } label: {
                    Text("Add Particle System").frame(maxWidth: .infinity)
                }.disabled(editor.playing)
            }
        }
        .controlSize(.small)
        .onChange(of: item.id) {
            refused = nil
        }
    }
}
#endif
