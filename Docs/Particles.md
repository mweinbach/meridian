# Particle Systems

Meridian supports deterministic CPU-simulated, GPU-instanced particle systems attached to any entity via `Entity.particles`. Engine code, saved scene JSON, agent/MCP commands, and Studio's inspector share the exact same `ParticleSystem` value type and validation rules.

When a scene has no particle systems, simulation skips particle stepping and all five renderers skip particle passes with zero GPU pipeline compilation or buffer allocation.

## Concepts

- **Component (`Entity.particles`)**: Optional configuration stored on `Entity` and omitted from saved JSON when `nil`, so existing scenes stay bit-identical.
- **Transient live state**: Live particle arrays (Structure-of-Arrays) and the SplitMix64 RNG state are stored as a pure value type (`ParticleState`). They are copied by `Game.fork()` so previews and branches stay isolated, and omitted from saved scene JSON. On load, `playAgain()`, or reset, optional `prewarmTicks` rebuilds the steady state deterministically.
- **Visibility**: Setting `Entity.hidden = true` hides only the entity's own mesh (useful for standalone emitter placeholders), while its particles continue emitting and rendering. Setting `particles.enabled = false` stops emitting new particles and hides the system while letting existing particles expire. Outliner collection visibility (`hidden`, `renderHidden`, and `soloCollection`) hides particle batches automatically via `CollectionVisibilityFilter`.
- **Coordinate space**: `world` space detaches each particle from the emitter at spawn and stores coordinates relative to a double-precision world anchor. `local` space keeps particles rigidly attached to the owning entity's position and rotation.
- **Force fields**: Active `ForceField` components (`wind`, `point`, `vortex`, `turbulence`, `drag`) accelerate particles via `ForceField.netForce` using unit particle mass (`1.0 kg`) in sorted entity ID order. Large field-driven systems (`>= 4096` particles) split integration across fixed 2048-particle blocks and compact sequentially in spawn order.
- **Collisions**: `bounce` and `kill` perform deterministic swept collision tests against active terrain (`height`/`normal`) and all solid non-trigger colliders (`RigidBody.firstTouch`, `surface`, and `meshTouch`, excluding the owning entity itself).

## Simulation Step

Each fixed 60 Hz tick (`Game.timeStep = 1 / 60 s`) runs in deterministic sorted entity ID order:

1. Compute scheduled spawns from `rate * dt` (accumulated in `Double`) plus any `bursts` matching the current `stepTick`.
2. Advance existing particles by `dt`: increment age and drop expired particles, apply gravity (`-physics.gravity * gravityScale`), active `ForceField` accelerations, exponential drag (`exp(-drag * dt)`), spin (`rotation += rotationSpeed * dt`), and optional swept collision. Compact surviving particles in place to preserve spawn order.
3. Spawn new particles up to `maxParticles` using the per-system SplitMix64 RNG seeded from `seed`.
4. Increment `stepTick` and `revision`.

Immediate bursts via `Game.burstParticles(for:count:)` or the `burstParticles` command spawn right away without waiting for the next tick, clamped to `maxParticles`.

## Emitter Shapes

| Kind | Parameters | Spawn Position | Initial Direction (local) |
| --- | --- | --- | --- |
| `point` | none | Origin `[0, 0, 0]` | Uniform random unit sphere |
| `sphere` | `radius` (`0...10000` m) | Uniform inside sphere of `radius` | Outward radial from origin |
| `box` | `extents` (`[x, y, z]`, each `0...10000` m) | Uniform inside `[-extents * 0.5, +extents * 0.5]` | Local `+Y` |
| `cone` | `angle` (`0...pi` rad), `radius` (`0...10000` m) | Uniform on base XZ disc of `radius` | Uniform solid angle within half-angle `angle` around local `+Y` |
| `surfaceMesh` | none | Deterministic area-weighted triangle CDF on entity mesh scaled by `visualScale` | Outward triangle normal |

## Rendering Across All 5 Renderers

- **Metal 3 raster (`MetalRenderer`) and Metal 4 raster (`DirectMetalRenderer`)**: Dedicated lazily compiled instanced pipelines (`billboard`, `stretchedBillboard`, `mesh`). Alpha billboards are deterministically sorted back-to-front by `(depth, particleID)`. All modes depth-test against scene depth (reverse-Z `greaterEqual`); opaque `mesh` batches (`blend: alpha` with all alphas `>= 0.999`) write depth, while blended and `additive` batches keep depth-write off. When `texture` is `nil`, billboards use a smooth radial falloff disc.
- **Software raster (`SoftwareRenderer`)**: Matching deterministic CPU rasterizer with near-plane clipping, perspective-correct UV and normal interpolation, depth testing against `opaqueInvZ`, and identical shading and radial falloff.
- **CPU and Metal path tracers (`RayRenderer`, `MetalRayRenderer`)**: When `Game.scene(indirect: false)` or `Game.frameScene(indirect: false)` is called (Meridian's path-tracing convention, where `indirect: true` requests the raster irradiance pass and `indirect: false` targets path tracers), `ParticleBatch.mergedDraws(camera:)` expands each batch into merged indexed `Draw` calls (up to 16 quantized color buckets per batch) and clears `RenderScene.particles` so nothing renders twice. `RenderScene.expandingParticles()` performs the same conversion on an existing raster scene (used by Studio's live path-trace viewport).

## `ParticleSystem` Fields

| Field | Type | Range / Values | Default | Notes |
| --- | --- | --- | --- | --- |
| `enabled` | `Bool` | `true` / `false` | `true` | Stops emission and hides particles when `false` |
| `maxParticles` | `Int` | `1...65536` | `1024` | Hard cap on simultaneous live particles |
| `shape` | `ParticleEmitterShape` | `point`, `sphere`, `box`, `cone`, `surfaceMesh` | `cone(0.35, 0.1)` | Tagged object `{"kind":...}` (or `"point"` / `"surfaceMesh"`) |
| `rate` | `Float` | `0...100000` | `40` | Continuous emission rate in particles/sec |
| `bursts` | `[ParticleBurst]` | `0...256` entries | `[]` | Scheduled bursts (`tick >= 0`, `count` `1...65536`, optional `cycles >= 1`, `intervalTicks >= 1`) |
| `lifetimeMin` | `Float` | `0.01...600` s | `0.8` | Must be `<= lifetimeMax` |
| `lifetimeMax` | `Float` | `0.01...600` s | `1.6` | Must be `>= lifetimeMin` |
| `speedMin` | `Float` | `0...1000` m/s | `2.0` | Must be `<= speedMax` |
| `speedMax` | `Float` | `0...1000` m/s | `5.0` | Must be `>= speedMin` |
| `sizeRamp` | `[ParticleScalarStop]` | `1...64` stops, `t` in `0...1`, `value` in `0...100` | `[0: 0.16, 1: 0.03]` | Linearly interpolated over normalized age |
| `colorRamp` | `[ParticleColorStop]` | `1...64` stops, `t` in `0...1`, RGB `0...100`, alpha `0...1` | warm fade | Linear RGBA; RGB `> 1` emits HDR radiance |
| `rotationSpeedMin` | `Float` | `-100...100` rad/s | `0` | Must be `<= rotationSpeedMax` |
| `rotationSpeedMax` | `Float` | `-100...100` rad/s | `0` | Must be `>= rotationSpeedMin` |
| `drag` | `Float` | `0...100` 1/s | `0.2` | Exponential velocity damping per second |
| `gravityScale` | `Float` | `-10...10` | `1.0` | Multiplier on `physics.gravity` |
| `space` | `String` | `world`, `local` | `world` | Simulation frame |
| `collision` | `ParticleCollision` | `none`, `bounce`, `kill` | `none` | `bounce` accepts `restitution` `0...1`, `friction` `0...1` |
| `renderMode` | `ParticleRenderMode` | `billboard`, `stretchedBillboard`, `mesh` | `billboard` | `stretchedBillboard` takes `speedScale` `0...10`, `lengthScale` `0.01...100`; `mesh` takes `shape` |
| `blend` | `String` | `alpha`, `additive` | `alpha` | Additive scales RGB by alpha |
| `texture` | `String?` | registered texture name or `null` | `null` | Omitted when `nil`; `null` uses radial disc |
| `seed` | `UInt64` | `>= 0` | `1` | SplitMix64 RNG seed |
| `prewarmTicks` | `Int` | `0...6000` | `0` | Ticks simulated on install, load, or reset |

## Agent and MCP Commands

- `setParticleSystem`: attach or update `ParticleSystem` on entity `name`. Accepts all fields above; fails atomically without modifying the scene or live particles if any value is out of range or a referenced `mesh.shape` or `texture` is missing.
- `clearParticleSystem`: remove `ParticleSystem` from `name` and drop its live particles.
- `burstParticles`: immediately spawn `count` (`1...65536`) particles on `name` and return the updated `ParticleReport`.
- `particleReport` (read-only): return `ParticleReport` for `name` (or an array of reports for all particle systems when `name` is omitted). Optional `ticks` (`0...216000`) previews a fork without mutating the live scene.

## Worked Examples

Create a scene with HDR stretched additive sparks bouncing on a solid floor:

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"floor","mesh":"cube","position":[0,-0.25,0],"scale":[20,0.5,20],"solid":true,"color":[0.08,0.09,0.1]}
{"op":"put","name":"sparks","mesh":"sphere","position":[0,0.4,0],"scale":[0.2,0.2,0.2],"hidden":true}
{"op":"setParticleSystem","name":"sparks","maxParticles":2048,"shape":{"kind":"cone","angle":0.45,"radius":0.08},"rate":180,"lifetimeMin":0.7,"lifetimeMax":1.4,"speedMin":3.5,"speedMax":7.5,"gravityScale":1.0,"drag":0.15,"collision":{"kind":"bounce","restitution":0.55,"friction":0.2},"renderMode":{"kind":"stretchedBillboard","speedScale":0.08,"lengthScale":1.2},"blend":"additive","sizeRamp":[{"t":0,"value":0.08},{"t":1,"value":0.02}],"colorRamp":[{"t":0,"color":[8.0,5.5,2.0,1.0]},{"t":0.6,"color":[5.0,1.4,0.2,0.8]},{"t":1,"color":[1.0,0.1,0.02,0.0]}],"seed":7,"prewarmTicks":40}
{"op":"particleReport","name":"sparks"}
```

Add a `ForceField` vortex and preview 30 ticks ahead on a fork without advancing the live clock:

```jsonl
{"op":"put","name":"swirl","mesh":"cube","position":[0,1.5,0],"hidden":true}
{"op":"setForceField","name":"swirl","kind":"vortex","strength":14,"inflow":0.35,"lift":0.6,"shape":"sphere","maxDistance":6,"falloff":"linear"}
{"op":"particleReport","name":"sparks","ticks":30}
```

Trigger a burst of instanced tumbling mesh cubes, query all systems, and then clear one:

```jsonl
{"op":"put","name":"debris","mesh":"cube","position":[2,1.5,0],"hidden":true}
{"op":"setParticleSystem","name":"debris","maxParticles":512,"shape":{"kind":"sphere","radius":0.25},"rate":0,"bursts":[{"tick":10,"count":24,"cycles":2,"intervalTicks":15}],"lifetimeMin":1.0,"lifetimeMax":2.0,"speedMin":1.0,"speedMax":3.0,"rotationSpeedMin":-6,"rotationSpeedMax":6,"renderMode":{"kind":"mesh","shape":"cube"},"blend":"alpha","sizeRamp":[{"t":0,"value":0.18},{"t":1,"value":0.08}],"colorRamp":[{"t":0,"color":[0.2,0.7,0.9,1.0]},{"t":1,"color":[0.1,0.3,0.6,1.0]}]}
{"op":"burstParticles","name":"debris","count":32}
{"op":"step","ticks":12}
{"op":"particleReport"}
{"op":"clearParticleSystem","name":"debris"}
```

## Measured Release Speed

Measured on Apple M5 Ultra (`swift test -c release --filter ParticleSystemTests.testMaxCapacity65536SimulationAndMeasuredSpeed`, 65,536 live particles, gravity + exponential drag, no force fields or collisions):

- 60 fixed ticks (1 simulated second): `88.146 ms` total (`1.469 ms` per tick; ~680 ticks/sec headroom within a `16.67 ms` 60 Hz frame budget).

## Limits

- Live particle state is transient and omitted from saved `.scene.json` files; use `prewarmTicks` to restore steady-state clouds after loading.
- Simulation runs on the CPU (no GPU compute particle solver) and does not compute particle-to-particle collisions.
- `mesh` render mode instances the first part of a multi-part glTF/GLB model, and mesh particles use directional sun plus hemisphere ambient lighting rather than full PBR shadow maps.
- Soft-particle depth feathering is not implemented; billboards intersect scene geometry with a hard reverse-Z depth test.
- In `RayRenderer` and `MetalRayRenderer`, `mergedDraws(camera:)` quantizes instance colors into at most 16 buckets per batch and approximates additive blending using emissive stochastic-opacity cutouts with `alphaCutoff`.
- Updating `seed`, `space`, `maxParticles`, or `prewarmTicks` resets live particles for that entity and reruns `prewarmTicks`; editing other fields preserves existing particles.
