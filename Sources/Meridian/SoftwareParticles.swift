import Foundation

/// Deterministic CPU rasterizer for `ParticleBatch` instances matching `MetalParticleShaders.swift`.
enum SoftwareParticles {
    private struct ClipVertex {
        var rel: V3
        var viewX: Float
        var viewY: Float
        var viewZ: Float
        var normal: V3
        var uv: V2
    }

    private struct ScreenVertex {
        var x: Float
        var y: Float
        var invZ: Float
        var uOverZ: Float
        var vOverZ: Float
        var nxOverZ: Float
        var nyOverZ: Float
        var nzOverZ: Float
        var relYOverZ: Float
    }

    private struct Context {
        let width: Int
        let height: Int
        let wf: Float
        let hf: Float
        let forward: V3
        let right: V3
        let up: V3
        let invExtentX: Float
        let invExtentY: Float
        let orthographic: Bool
        let near: Float
        let far: Float
        let sunDirection: V3
        let sunColor: V3
        let skyUp: V3
        let skyDown: V3
        let fogDensity: Float
        let clipWater: Bool
        let waterYRel: Float
    }

    static func composite(
        scene: RenderScene,
        into pixels: inout [V3],
        opaqueInvZ: UnsafeMutablePointer<Float>,
        width: Int,
        height: Int,
        forward: V3,
        right: V3,
        up: V3,
        extent: V2,
        near: Float,
        far: Float
    ) {
        guard !scene.particles.isEmpty, width > 0, height > 0 else { return }
        let maxSun = max(scene.sunColor.x, max(scene.sunColor.y, scene.sunColor.z))
        let skyGain = min(1.0, max(0.12, maxSun * 0.25))
        let skyUp = V3(0.45, 0.58, 0.85) * skyGain
        let skyDown = V3(0.22, 0.20, 0.18) * skyGain
        let ctx = Context(
            width: width,
            height: height,
            wf: Float(width),
            hf: Float(height),
            forward: forward,
            right: right,
            up: up,
            invExtentX: 1.0 / max(1e-6, extent.x),
            invExtentY: 1.0 / max(1e-6, extent.y),
            orthographic: scene.camera.isOrthographic,
            near: near,
            far: far,
            sunDirection: scene.sunDirection,
            sunColor: scene.sunColor,
            skyUp: skyUp,
            skyDown: skyDown,
            fogDensity: scene.fogDensity,
            clipWater: scene.clipBelowWater,
            waterYRel: Float((scene.waterLevel ?? 0) - scene.camera.position.y)
        )

        let plan = ParticleDrawPlan(batches: scene.particles, forward: forward)
        guard !plan.isEmpty else { return }

        let faceNormal = -forward
        pixels.withUnsafeMutableBufferPointer { buf in
            guard let out = buf.baseAddress else { return }
            for run in plan.runs {
                let batch = plan.sources[run.sourceIndex]
                let instances = run.fromInterleaved
                    ? plan.interleaved[run.start..<(run.start + run.count)]
                    : batch.instances[run.start..<(run.start + run.count)]
                let isAdditive = batch.blend == .additive
                let tex = batch.texture
                let writeDepth = batch.isOpaque
                if case .mesh = batch.mode, let mesh = batch.mesh {
                    let verts = mesh.vertices
                    let indices = mesh.indices
                    let meshRadius = mesh.radius
                    guard !verts.isEmpty && !indices.isEmpty else { continue }
                    for inst in instances {
                        let size = inst.positionAndSize.w
                        if size <= 1e-6 || inst.color.w <= 1e-4 { continue }
                        let center = V3(inst.positionAndSize.x, inst.positionAndSize.y, inst.positionAndSize.z)
                        let cz = dot(center, forward)
                        let bound = meshRadius * size
                        if cz + bound < near || cz - bound > far { continue }
                        let angle = inst.velocityAndRotation.w
                        var t = 0
                        while t + 2 < indices.count {
                            let va = verts[Int(indices[t])]
                            let vb = verts[Int(indices[t + 1])]
                            let vc = verts[Int(indices[t + 2])]
                            let pa = ParticleOrientation.rotateMesh(va.position, angle: angle) * size + center
                            let pb = ParticleOrientation.rotateMesh(vb.position, angle: angle) * size + center
                            let pc = ParticleOrientation.rotateMesh(vc.position, angle: angle) * size + center
                            let na = normalized(ParticleOrientation.rotateMesh(va.normal, angle: angle))
                            let nb = normalized(ParticleOrientation.rotateMesh(vb.normal, angle: angle))
                            let nc = normalized(ParticleOrientation.rotateMesh(vc.normal, angle: angle))
                            drawTriangle(
                                makeClip(pa, na, va.uv, ctx),
                                makeClip(pb, nb, vb.uv, ctx),
                                makeClip(pc, nc, vc.uv, ctx),
                                color: inst.color,
                                isMesh: true,
                                isAdditive: isAdditive,
                                writeDepth: writeDepth,
                                texture: tex,
                                ctx: ctx,
                                out: out,
                                depth: opaqueInvZ
                            )
                            t += 3
                        }
                    }
                } else {
                    let uv0 = V2(0, 0), uv1 = V2(1, 0), uv2 = V2(1, 1), uv3 = V2(0, 1)
                    for inst in instances {
                        let size = inst.positionAndSize.w
                        if size <= 1e-6 || inst.color.w <= 1e-4 { continue }
                        let center = V3(inst.positionAndSize.x, inst.positionAndSize.y, inst.positionAndSize.z)
                        let vel = V3(inst.velocityAndRotation.x, inst.velocityAndRotation.y, inst.velocityAndRotation.z)
                        let axes = ParticleOrientation.billboardAxes(
                            size: size, velocity: vel, rotation: inst.velocityAndRotation.w,
                            mode: batch.mode, cameraRight: right, cameraUp: up, cameraForward: forward
                        )
                        let cz = dot(center, forward)
                        let bound = length(axes.x) + length(axes.y)
                        if cz + bound < near || cz - bound > far { continue }
                        let c0 = makeClip(center - axes.x + axes.y, faceNormal, uv0, ctx)
                        let c1 = makeClip(center + axes.x + axes.y, faceNormal, uv1, ctx)
                        let c2 = makeClip(center + axes.x - axes.y, faceNormal, uv2, ctx)
                        let c3 = makeClip(center - axes.x - axes.y, faceNormal, uv3, ctx)
                        drawTriangle(
                            c0, c1, c2, color: inst.color, isMesh: false, isAdditive: isAdditive,
                            writeDepth: false, texture: tex, ctx: ctx, out: out, depth: opaqueInvZ
                        )
                        drawTriangle(
                            c0, c2, c3, color: inst.color, isMesh: false, isAdditive: isAdditive,
                            writeDepth: false, texture: tex, ctx: ctx, out: out, depth: opaqueInvZ
                        )
                    }
                }
            }
        }
    }

    @inline(__always)
    private static func makeClip(_ rel: V3, _ normal: V3, _ uv: V2, _ ctx: Context) -> ClipVertex {
        ClipVertex(
            rel: rel,
            viewX: dot(rel, ctx.right),
            viewY: dot(rel, ctx.up),
            viewZ: dot(rel, ctx.forward),
            normal: normal,
            uv: uv
        )
    }

    @inline(__always)
    private static func lerpClip(_ a: ClipVertex, _ b: ClipVertex, t: Float) -> ClipVertex {
        ClipVertex(
            rel: a.rel + (b.rel - a.rel) * t,
            viewX: a.viewX + (b.viewX - a.viewX) * t,
            viewY: a.viewY + (b.viewY - a.viewY) * t,
            viewZ: a.viewZ + (b.viewZ - a.viewZ) * t,
            normal: a.normal + (b.normal - a.normal) * t,
            uv: a.uv + (b.uv - a.uv) * t
        )
    }

    @inline(__always)
    private static func project(_ v: ClipVertex, _ ctx: Context) -> ScreenVertex {
        let invZ: Float = ctx.orthographic ? 1 : 1 / v.viewZ
        let ndcX = v.viewX * invZ * ctx.invExtentX
        let ndcY = v.viewY * invZ * ctx.invExtentY
        let sx = (0.5 + 0.5 * ndcX) * ctx.wf
        let sy = (0.5 - 0.5 * ndcY) * ctx.hf
        return ScreenVertex(
            x: sx, y: sy, invZ: ctx.orthographic ? v.viewZ : invZ,
            uOverZ: v.uv.x * invZ, vOverZ: v.uv.y * invZ,
            nxOverZ: v.normal.x * invZ, nyOverZ: v.normal.y * invZ, nzOverZ: v.normal.z * invZ,
            relYOverZ: v.rel.y * invZ
        )
    }

    private static func drawTriangle(
        _ a: ClipVertex, _ b: ClipVertex, _ c: ClipVertex,
        color: V4, isMesh: Bool, isAdditive: Bool, writeDepth: Bool,
        texture: Texture2D?, ctx: Context,
        out: UnsafeMutablePointer<V3>, depth: UnsafeMutablePointer<Float>
    ) {
        let near = ctx.near
        let ia = a.viewZ >= near
        let ib = b.viewZ >= near
        let ic = c.viewZ >= near
        if ia && ib && ic {
            rasterize(
                project(a, ctx), project(b, ctx), project(c, ctx),
                color: color, isMesh: isMesh, isAdditive: isAdditive, writeDepth: writeDepth,
                texture: texture, ctx: ctx, out: out, depth: depth
            )
            return
        }
        if !ia && !ib && !ic { return }
        let input = (a, b, c)
        var poly = (a, a, a, a)
        var count = 0
        func push(_ v: ClipVertex) {
            switch count {
            case 0: poly.0 = v
            case 1: poly.1 = v
            case 2: poly.2 = v
            case 3: poly.3 = v
            default: break
            }
            count += 1
        }
        func clipEdge(_ p0: ClipVertex, _ p1: ClipVertex) {
            let d0 = p0.viewZ - near
            let d1 = p1.viewZ - near
            if d0 >= 0 { push(p0) }
            if (d0 >= 0) != (d1 >= 0) {
                let t = d0 / (d0 - d1)
                push(lerpClip(p0, p1, t: t))
            }
        }
        clipEdge(input.0, input.1)
        clipEdge(input.1, input.2)
        clipEdge(input.2, input.0)
        if count >= 3 {
            let s0 = project(poly.0, ctx)
            let s1 = project(poly.1, ctx)
            let s2 = project(poly.2, ctx)
            rasterize(s0, s1, s2, color: color, isMesh: isMesh, isAdditive: isAdditive, writeDepth: writeDepth,
                      texture: texture, ctx: ctx, out: out, depth: depth)
            if count == 4 {
                let s3 = project(poly.3, ctx)
                rasterize(s0, s2, s3, color: color, isMesh: isMesh, isAdditive: isAdditive, writeDepth: writeDepth,
                          texture: texture, ctx: ctx, out: out, depth: depth)
            }
        }
    }

    private static func rasterize(
        _ v0: ScreenVertex, _ v1In: ScreenVertex, _ v2In: ScreenVertex,
        color: V4, isMesh: Bool, isAdditive: Bool, writeDepth: Bool,
        texture: Texture2D?, ctx: Context,
        out: UnsafeMutablePointer<V3>, depth: UnsafeMutablePointer<Float>
    ) {
        var v1 = v1In
        var v2 = v2In
        var area = (v1.x - v0.x) * (v2.y - v0.y) - (v1.y - v0.y) * (v2.x - v0.x)
        if abs(area) < 1e-6 { return }
        if area < 0 {
            swap(&v1, &v2)
            area = -area
        }
        let invArea = 1.0 / area
        let minXf = min(v0.x, min(v1.x, v2.x))
        let maxXf = max(v0.x, max(v1.x, v2.x))
        let minYf = min(v0.y, min(v1.y, v2.y))
        let maxYf = max(v0.y, max(v1.y, v2.y))
        let x0 = max(0, Int(floorf(minXf)))
        let x1 = min(ctx.width - 1, Int(floorf(maxXf)))
        let y0 = max(0, Int(floorf(minYf)))
        let y1 = min(ctx.height - 1, Int(floorf(maxYf)))
        guard x0 <= x1 && y0 <= y1 else { return }

        let invFar = 1.0 / ctx.far
        let e0dx = v2.x - v1.x, e0dy = v2.y - v1.y
        let e1dx = v0.x - v2.x, e1dy = v0.y - v2.y
        let e2dx = v1.x - v0.x, e2dy = v1.y - v0.y
        let hasTex = texture != nil
        let fog = ctx.fogDensity

        for y in y0...y1 {
            let py = Float(y) + 0.5
            let rowBase = y * ctx.width
            for x in x0...x1 {
                let px = Float(x) + 0.5
                let w0 = e0dx * (py - v1.y) - e0dy * (px - v1.x)
                if w0 < 0 { continue }
                let w1 = e1dx * (py - v2.y) - e1dy * (px - v2.x)
                if w1 < 0 { continue }
                let w2 = e2dx * (py - v0.y) - e2dy * (px - v0.x)
                if w2 < 0 { continue }

                let b0 = w0 * invArea
                let b1 = w1 * invArea
                let b2 = w2 * invArea
                let interpolated = b0 * v0.invZ + b1 * v1.invZ + b2 * v2.invZ
                let invZ = ctx.orthographic ? 1 / interpolated : interpolated
                guard invZ >= invFar else { continue }
                let idx = rowBase + x
                if invZ < depth[idx] { continue }

                let z: Float = ctx.orthographic ? 1 : 1 / invZ
                if ctx.clipWater {
                    let relY = (b0 * v0.relYOverZ + b1 * v1.relYOverZ + b2 * v2.relYOverZ) * z
                    if relY < ctx.waterYRel { continue }
                }

                let u = saturate((b0 * v0.uOverZ + b1 * v1.uOverZ + b2 * v2.uOverZ) * z)
                let v = saturate((b0 * v0.vOverZ + b1 * v1.vOverZ + b2 * v2.vOverZ) * z)
                var r = color.x
                var g = color.y
                var b = color.z
                var a = color.w
                if hasTex, let tex = texture {
                    let s = tex.sample(V2(u, v), lod: 0)
                    r *= s.x; g *= s.y; b *= s.z; a *= s.w
                } else if !isMesh {
                    a *= ParticleOrientation.radialFalloff(u: u, v: v)
                }
                if a <= 1e-3 { continue }
                let alpha = saturate(a)

                var shaded: V3
                if isMesh && !isAdditive {
                    let nx = (b0 * v0.nxOverZ + b1 * v1.nxOverZ + b2 * v2.nxOverZ) * z
                    let ny = (b0 * v0.nyOverZ + b1 * v1.nyOverZ + b2 * v2.nyOverZ) * z
                    let nz = (b0 * v0.nzOverZ + b1 * v1.nzOverZ + b2 * v2.nzOverZ) * z
                    let rawN = V3(nx, ny, nz)
                    let nLen = length(rawN)
                    let n = nLen > 1e-6 ? (rawN / nLen) : V3(0, 1, 0)
                    let baseColor = V3(min(1, r), min(1, g), min(1, b))
                    let hdrEmit = V3(max(0, r - 1), max(0, g - 1), max(0, b - 1))
                    let ndl = max(0, dot(n, ctx.sunDirection))
                    let hemi = n.y * 0.5 + 0.5
                    let ambient = mix(ctx.skyDown, ctx.skyUp, hemi)
                    let sunTerm = ctx.sunColor * (ndl * 0.31830988)
                    shaded = baseColor * (sunTerm + ambient) + hdrEmit
                } else {
                    shaded = V3(r, g, b)
                    if !isMesh && isAdditive && fog > 0 {
                        shaded *= expf(-fog * (ctx.orthographic ? interpolated : z))
                    }
                }

                if writeDepth {
                    depth[idx] = invZ
                    out[idx] = shaded
                } else if isAdditive {
                    out[idx] = out[idx] + shaded * alpha
                } else {
                    let dst = out[idx]
                    out[idx] = dst * (1 - alpha) + shaded * alpha
                }
            }
        }
    }
}
