# Destruction and Force Fields

Meridian provides deterministic 3D Voronoi cell fracture for closed, manifold meshes and deterministic spatial force fields that drive both rigid bodies and deformables. Both capabilities live in `Sources/Meridian` and are shared directly by Studio and `MeridianAgent`.

The legacy masonry wall component (`Entity.fracture` in `Fracture.swift`) is unchanged and remains backward compatible. Scenes that omit `cellFracture` and `forceField` write no new keys and simulate bit-identically to before.

## Voronoi Cell Fracture

`PolyMesh.cellFracture(_:)` and `Mesh.cellFracture(_:)` split any closed, manifold, positive-volume mesh into watertight Voronoi shards. Coordinates are normalized isotropically by the source mesh's longest bounding-box extent before clipping, then mapped back, so uniformly scaled meshes (for example 0.01x, 1x, and 100x) produce identical fragment topology.

- Convex meshes (box, sphere, cylinder, capsule, cone, rounded box) take a double-precision half-space clipping path.
- Non-convex meshes (such as L-brackets, U-brackets, tori, tubes, and hollowed solids) intersect each Voronoi convex polyhedron using Meridian's exact rational triangle boolean (`Mesh.boolean(.intersection, with:)`) and split disconnected outer shells into separate shards while preserving nested cavities.
- Each shard is recentered on its exact signed-volume center of mass (`originOffset`), validated against `ConvexHull.build`, and carries deterministic planar UVs on newly created interior cut faces (grouped under `interiorPart`, default `"interior"`). Cut-rim edges are marked sharp.
- Shared cut-face adjacencies are emitted as sorted `CellFractureBond` records with shared area, centroid, and unit normal from shard `a` toward shard `b`.

### Options (`CellFractureOptions`)

| Field | Range / Values | Default | Notes |
| --- | --- | --- | --- |
| `count` | `2...256` | `16` | Number of generated Voronoi sites. Ignored when `sites` is set. |
| `seed` | `0...4294967295` | `1` | Deterministic SplitMix64 seed. |
| `distribution` | `uniform`, `clustered`, `radial` | `uniform` | Site placement strategy. |
| `impact` | `[x, y, z]` | `nil` | Focal point in source mesh local space for `clustered` and `radial`. |
| `clusterRadius` | `> 0`, `<= 1e9` | `0.25 * extent` | Cluster radius in source mesh local meters. |
| `clusterRatio` | `0...1` | `0.65` | Fraction of sites placed inside `clusterRadius`. |
| `axis` | nonzero `[x, y, z]` | shortest axis | Axis in source mesh local space for `radial` rings. |
| `sites` | `2...256` `[x, y, z]` | `nil` | Explicit seed points in source mesh local space. Must be distinct. |
| `relaxIterations` | `0...5` | `0` | Lloyd centroid relaxation passes. |
| `margin` | `0...0.05` | `0` | Dimensionless inset fraction of the longest bounding-box extent. Each side retreats by `margin * 0.5`. |
| `interiorPart` | `1...160` chars | `"interior"` | Face-group name for newly cut interior faces. |
| `interiorMaterial` | material key | `nil` | Visual material (library or preset) applied to interior faces. |
| `uvScale` | `> 0`, `<= 1e6` | `1.0` | Planar UV repeats per meter on interior faces. |
| `minimumVolumeRatio` | `0...0.1` | `0.0001` | Drops slivers below this fraction of the source volume. |

### Scene Fracture and Glue Bonds

`Game.fractureEntity(_:options:prefix:density:bondStrength:bondTorque:keepSource:dynamic:)` bakes the entity's world scale into the source mesh before fracturing so Voronoi cells stay isotropic in meters even under non-uniform entity scales. Each shard is stored as a savable `polygons` `ShapeRecipe` (with `SculptPartMaterial` when `interiorMaterial` or a multi-part source is used), spawned at its world center of mass with `scale = [1, 1, 1]`, mass `density * volume` (clamped to `0.001...1e6` kg), inherited velocity and angular velocity, and a `.hull` collider.

When `bondStrength` or `bondTorque` is supplied, breakable `.fixed` `Joint`s are created between adjacent shards with `collideConnected = false`:

- `bondStrength`: stress in N/m^2 (Pa, range `0.0001...1e15`). `Joint.breakForce = bondStrength * area`, clamped to `0.0001...1e15` N.
- `bondTorque`: torque strength in N*m/m^2 (range `0.0001...1e15`). `Joint.breakTorque = bondTorque * area`, clamped to `0.0001...1e15` N*m.
- `density`: shard density in kg/m^3 (range `0.001...1e6`, default `1000`).

### Impact-Triggered Fracture

Attach `CellFractureTrigger` to `Entity.cellFracture` via `setCellFracture` or the Studio inspector's **Break on impact** toggle. The entity stays intact until a non-trigger contact delivers `Contact.impactImpulse >= threshold` (N*s). Steady resting weight does not trigger fracture. When `distribution` is `clustered` or `radial` and `impact` is `nil`, the contact point is automatically converted into the entity's local mesh space.

### Example: Pre-fracture and Glued Pillar

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"floor","solid":true,"position":[0,-0.5,0],"scale":[20,1,20]}
{"op":"fractureMesh","source":"cube","count":8,"seed":4,"relaxIterations":1,"interiorMaterial":"gold"}
{"op":"put","name":"pillar","mesh":"cube","position":[0,1.5,0],"scale":[0.6,3,0.6],"solid":true,"visualMaterial":"stone"}
{"op":"fractureEntity","name":"pillar","count":10,"seed":3,"relaxIterations":2,"density":1000,"bondStrength":250000,"bondTorque":250000,"interiorMaterial":"gold"}
{"op":"step","ticks":10}
```

### Example: Break on Impact

```jsonl
{"op":"reset","terrain":false}
{"op":"physics","gravity":0}
{"op":"put","name":"target","mesh":"cube","position":[2,0,0],"scale":[1,3,3],"solid":true}
{"op":"put","name":"crate","mesh":"cube","position":[0,0,0],"scale":[0.8,0.8,0.8],"velocity":[15,0,0],"body":"dynamic","mass":10,"gravity":0}
{"op":"setCellFracture","name":"crate","count":8,"seed":7,"distribution":"clustered","threshold":40,"density":600}
{"op":"step","ticks":25}
```

## Force Fields

Attach `ForceField` to any `Entity` via `Entity.forceField`, `setForceField`, or Studio's **Force field** inspector section. Fields are evaluated in sorted entity ID order on every rigid-body substep and every deformable substep (for non-pinned particles). When a scene has no force fields, no field loop runs.

- `wind`: pushes along the entity's local forward axis (`-basis.z`, matching `Camera.forward`). Optional `noise` adds deterministic 3D value-noise gusts.
- `point`: pushes radially away from (`strength > 0`) or pulls toward (`strength < 0`) the entity center. Returns zero at `r = 0`.
- `vortex`: swirls tangentially around the entity's local `+Y` axis, plus optional radial `inflow` (positive pulls inward) and axial `lift` (positive pushes along local `+Y`).
- `turbulence`: deterministic 3D divergence-free curl-noise vector field.
- `drag`: linear velocity damping opposing velocity (`strength >= 0`). Total drag deceleration across all overlapping fields is clamped to `1 / dt` per substep so drag never reverses velocity.

### Fields (`ForceField`)

| Field | Range / Values | Default | Units / Notes |
| --- | --- | --- | --- |
| `kind` | `wind`, `point`, `vortex`, `turbulence`, `drag` | `wind` | Field type. |
| `strength` | `-1e6...1e6` (`>= 0` for `drag`) | `10` | `m/s^2` (`1/s` for `drag`) in `acceleration` mode; `N` (`N*s/m` for `drag`) in `force` mode. |
| `mode` | `acceleration`, `force` | `acceleration` | Whether `strength` scales with mass. |
| `falloff` | `none`, `linear`, `inverseSquare` | `none` | `inverseSquare` is regularized as `minDistance^2 / (r^2 + minDistance^2)`. |
| `minDistance` | `0.001...1e6` | `0.1` | Inner / regularization distance in meters. |
| `maxDistance` | `0.001...1e6` (`>= minDistance`) | `nil` | Outer cutoff in meters (`nil` = infinite; sphere radius defaults to `5` m). |
| `shape` | `infinite`, `sphere`, `box` | `infinite` | `box` uses `entity.scale * 0.5` as oriented local half-extents. |
| `noise` | `0...2` | `0` | Wind gust amplitude. |
| `noiseFrequency` | `0.01...20` | `0.5` | Spatial noise frequency in `1/m`. |
| `noiseSpeed` | `0...20` | `1.0` | Temporal noise speed in `1/s`. |
| `inflow` | `-5...5` | `0` | Vortex inward pull factor. |
| `lift` | `-5...5` | `0` | Vortex lift factor along local `+Y`. |
| `seed` | `0...4294967295` | `1` | Deterministic noise lattice seed. |
| `affectRigid` | `true`, `false` | `true` | Apply to dynamic rigid bodies. |
| `affectDeformable` | `true`, `false` | `true` | Apply to non-pinned deformable particles. |
| `enabled` | `true`, `false` | `true` | Toggle field on or off. |

### Animation

`AnimationRegistry` exposes `forceField.strength`, `forceField.enabled`, and `forceField.maxDistance` on entities carrying a `forceField`. Active force fields automatically wake sleeping rigid bodies (when net acceleration exceeds `1e-4 m/s^2`) and sleeping deformables (via the deformable environment digest).

### Example: Sampling and Stepping a Force Field

```jsonl
{"op":"reset","terrain":false}
{"op":"physics","gravity":0}
{"op":"put","name":"blower","mesh":"cube","position":[0,0,0],"hidden":true}
{"op":"setForceField","name":"blower","kind":"wind","strength":10,"mode":"acceleration","falloff":"linear","minDistance":1,"maxDistance":6,"shape":"sphere"}
{"op":"sampleForceField","points":[[0,0,0],[3.5,0,0],[8,0,0]],"mass":2}
{"op":"put","name":"crate","mesh":"cube","position":[0,0,0],"body":"dynamic","mass":2,"gravity":0}
{"op":"step","ticks":30}
```

## Performance and Limits

- Measured on Apple Silicon in release mode (`swift test -c release`):
  - 32-shard convex cube fracture (`CellFractureTests/testBenchmark32ShardCubeAndLBracket`): `6.15 ms` (`32` shards, `142` bonds).
  - 32-shard non-convex L-bracket fracture (`CellFractureTests/testBenchmark32ShardCubeAndLBracket`): `5.49 ms` (`32` shards, `125` bonds).
  - Combined `vortex` + `turbulence` field sampling (`ForceFieldTests/testCodableRoundTripAndAnimationRegistry`): `6.53 ms` per `100,000` samples (`65 ns/sample`).
- Maximum Voronoi sites per fracture call: `256`.
- Open, empty, or zero-volume meshes are rejected without modifying the scene.
- Fracturing an entity that cannot be removed (for example, referenced by a joint, cutscene, or avatar) fails cleanly unless `keepSource: true`.
- Glue bonds share the scene's `4096` six-axis joint limit (`Game.bodyJoints`).
