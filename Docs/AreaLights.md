# Area Lights and Local Shadow Maps

Meridian supports physically based analytic area lights (`AreaLight`) attached to entities alongside perspective local shadow maps for spot `PointLight`, omnidirectional `PointLight`, and all four `AreaLight` shapes (`rectangle`, `disk`, `sphere`, and `tube`).

## Overview

- `AreaLight` attaches as `entity.areaLight` on any `Entity`.
- It uses the owning entity's world position and orientation. Entity `scale` does not stretch the light.
- `rectangle` and `disk` emit along local `-Z` (and `+Z` when `twoSided` is `true`). `tube` is a capsule centered at the entity origin aligned with local `X`. `sphere` is omnidirectional.
- Standalone light entities should set `hidden: true` so the placeholder mesh does not block emission. Use `enabled: false` to turn the light off.
- Up to 16 active area lights are packed per `RenderScene`. When more than 16 are active, Meridian deterministically ranks lights by estimated influence at the camera and keeps the top 16 in sorted entity ID order.
- When `areaLights` is empty and no local light enables `castsShadow`, rasterizers take the original shader path and path tracers skip area-light sampling with zero extra allocations or RNG draws.

## Unit Convention

- `color` is linear RGB tint with each channel in `0...65504`.
- When `normalize` is `false` or omitted (matching `UsdLux` `inputs:normalize = false`), `intensity` is emitted radiance `L` in `W/(sr*m^2)`:
  - `L = color * intensity`
  - An emissive mesh of identical size and `emission = color * intensity` produces the same radiance and total flux.
  - Total emitted radiant flux is `pi * area * L` (or `2 * pi * area * L` for a two-sided `rectangle` or `disk`).
- When `normalize` is `true` (matching `UsdLux` `inputs:normalize = true`), `intensity` is divided by surface area `A` so total flux stays constant as the light is resized:
  - `L = color * intensity / max(1e-6, A)` (clamped per channel to `1e9`).
- Surface areas `A`:
  - `rectangle`: `width * height`
  - `disk`: `pi * radius^2`
  - `sphere`: `4 * pi * radius^2`
  - `tube`: `2 * pi * radius * width + 4 * pi * radius^2`

## Fields and Ranges

Optional fields are omitted from saved JSON when `nil`.

| Field | Type | Range / Values | Default | Notes |
| --- | --- | --- | --- | --- |
| `shape` | string | `rectangle`, `disk`, `sphere`, `tube` | `rectangle` | Emitter geometry |
| `color` | `[r, g, b]` | `0...65504` per channel | `[1, 1, 1]` | Linear RGB tint |
| `intensity` | float | `0...1e9` | `10` | Radiance `W/(sr*m^2)` or normalized scale |
| `width` | float | `0.001...1e4` m | `1.0` | Rectangle width or tube cylinder length |
| `height` | float | `0.001...1e4` m | `1.0` | Rectangle height |
| `radius` | float | `0.001...1e4` m | `0.5` | Disk, sphere, or tube capsule radius |
| `normalize` | bool? | `true`, `false`, `null` | `false` | Keep total flux constant when resizing |
| `spread` | float? | `0.01...pi` rad | `pi` | Full beam spread angle for `rectangle` and `disk` |
| `twoSided` | bool? | `true`, `false`, `null` | `false` | Emit from both `-Z` and `+Z` (`rectangle`/`disk`) |
| `visibleInCamera` | bool? | `true`, `false`, `null` | `false` | Show emitter surface to primary path-tracer rays |
| `range` | float? | `0.01...1e6` m | auto / unclipped | `null` is unclipped in path tracers, auto-estimated in raster |
| `castsShadow` | bool? | `true`, `false`, `null` | `null` | `null` = `false` in raster, `true` in path tracers |
| `shadowBias` | float? | `0...0.1` m | `0.002` | Normal/depth offset bias for raster shadow maps |
| `enabled` | bool? | `true`, `false`, `null` | `true` | Turn illumination on or off |
| `includeCollections` | `[string]?` | trimmed names, unique | `null` | Restrict illumination to entities in at least one named collection |
| `excludeCollections` | `[string]?` | trimmed names, unique | `null` | Skip illuminating entities in any named collection |

`PointLight` also accepts optional `castsShadow: Bool?` (same default semantics: `nil` = `false` in raster, `true` in path tracers), plus optional `includeCollections: [String]?` and `excludeCollections: [String]?`.

## Collection-Based Light Linking

Both `AreaLight` and `PointLight` (world environment lights and entity-local fixtures) support collection-based light linking reusing `SceneCollection` membership. Both fields are optional and omitted from saved JSON when `nil`.

- **Validation**: Every entry must be a non-empty trimmed collection name (at most 120 characters). Duplicates within a list and placing the same collection in both `includeCollections` and `excludeCollections` are rejected on `Game.upsert`, `Game.load`, and the agent commands.
- **Semantics**: If `includeCollections` is non-nil, a draw must belong to at least one included collection (an empty array `[]` illuminates nothing). If `excludeCollections` is non-nil, belonging to any excluded collection suppresses illumination even when also in an included collection. Unlinked lights (both fields `nil`) illuminate every draw.
- **32-light limit**: Each active linked light is assigned one deterministic bit (`0..<32`) in `Draw.lightMask` (default `0xffffffff`). Scenes with more than 32 simultaneously active linked lights are rejected with a clear error. When no active light specifies linking, `Draw.lightMask` stays `0xffffffff` with zero resolution overhead.
- **Shadows and camera visibility**: Light linking controls direct and secondary illumination (including MIS area-light hits in path tracers), not shadow occlusion. Unlinked geometry still casts shadows from linked lights. Primary camera rays still display an area light when `visibleInCamera` is `true`.
- **Renderer coverage**: Enforced across all five renderers for both standard and principled materials: `RayRenderer` (CPU path tracer), `MetalRayRenderer` (Metal path tracer), `SoftwareRenderer` (CPU rasterizer), and `MetalRenderer` / `DirectMetalRenderer` (Metal 3 and Metal 4 rasterizers).

## Animatable Properties

These entity property paths are registered in `AnimationRegistry` and can be keyframed or driven by `PropertyDriver`:

- `areaLight.intensity`
- `areaLight.color`
- `areaLight.width`
- `areaLight.height`
- `areaLight.radius`
- `areaLight.spread`
- `areaLight.enabled`

Removing `areaLight` from an entity referenced by an `areaLight.*` property driver is rejected on `Game.upsert`.

## Raster vs Path Tracer Behavior

- **CPU and Metal path tracers (`RayRenderer`, `MetalRayRenderer`)**:
  - Direct sampling (uniform area for `rectangle`, concentric polar for `disk`, exact solid-angle cone for `sphere`, uniform capsule surface area for `tube`) combined with analytic ray intersection using the power heuristic for MIS.
  - Primary camera rays see the glowing light surface only when `visibleInCamera` is `true`. Secondary (reflected/transmitted) rays always intersect the light for reflections and MIS.
  - All four shapes cast physically accurate soft shadows unless `castsShadow` is `false`.
- **Metal, Metal 4, and Software rasterizers (`MetalRenderer`, `DirectMetalRenderer`, `SoftwareRenderer`)**:
  - Horizon-clipped analytic diffuse form factors (`rectangle`, `disk`, `sphere`, `tube` strip plus weighted caps) paired with Karis representative-point GGX specular (including separate clearcoat reflection on `PrincipledBSDF` materials).
  - Local shadow atlas: a lazily allocated depth atlas (`texture(14)`) with 4-tap rotated PCF.
    - When only spot `PointLight` (`cone != nil`) and directional `AreaLight` (`rectangle` and `disk`) casters are active, the atlas stays an exact `2048x2048` 2x2 grid of up to 4 `1024x1024` tiles (bit-identical to the legacy layout).
    - When one or more omnidirectional `PointLight` (`cone == nil`), `sphere`, or `tube` casters are active, the atlas expands to `4096x2048` (an 8x4 grid of thirty-two `512x512` tiles): up to 4 omnidirectional lights each occupy a 3x2 block of 6 perspective `512x512` cube faces (with a 2-texel overlap beyond 90 degrees so rotated PCF crosses no seam), and up to 4 spot or directional lights pack into the rightmost two columns (`1024x1024` tiles when 1 or 2 are active, `512x512` tiles when 3 or 4 are active).
    - Perspective cube faces are used instead of paraboloid or octahedral projections so large 2-triangle room walls and floors have straight, undistorted shadow edges.
    - When more than 4 directional/spot or more than 4 omnidirectional shadow casters are active, each pool is deterministically ranked by estimated influence at the camera and truncated to 4.
    - For `tube` lights, the raster cube shadow is centered on the tube origin as an omnidirectional approximation of the path tracer's soft capsule shadow.
  - `visibleInCamera` applies to path tracers only; rasterizers do not draw an analytic glowing card.
  - `Desktop` OpenGL does not evaluate `areaLights` or the local shadow atlas.

## USD Interchange

| Meridian | `UsdLux` Prim | Attributes |
| --- | --- | --- |
| `rectangle` | `RectLight` | `inputs:width`, `inputs:height`, optional `ShapingAPI` (`inputs:shaping:cone:angle` = `spread * 0.5` deg) |
| `disk` | `DiskLight` | `inputs:radius`, optional `ShapingAPI` |
| `sphere` | `SphereLight` | `inputs:radius`, `treatAsPoint = 0` |
| `tube` | `CylinderLight` | `inputs:length`, `inputs:radius` |
| `PointLight` | `SphereLight` | `treatAsPoint = 1`, `custom float meridian:range`, optional `meridian:castsShadow` |

Custom attributes round-trip `meridian:twoSided`, `meridian:visibleInCamera`, `meridian:range`, `meridian:castsShadow`, `meridian:shadowBias`, and `meridian:enabled`. `inputs:normalize` and `inputs:exposure` are supported on import.

## Agent Example

Create a dark studio floor, attach a warm rectangular key softbox, a cool disk rim, an overhead tube strip, and a shadow-casting spot light, then inspect and update them:

```jsonl
{"op":"reset","terrain":false}
{"op":"environment","sunColor":[0,0,0],"lights":[{"position":[0,4,3],"color":[1,0.95,0.85],"intensity":30,"radius":15,"cone":{"direction":[0,-1,-0.4],"inner":0.3,"outer":0.6},"castsShadow":true}]}
{"op":"put","name":"floor","mesh":"cube","position":[0,-0.5,0],"scale":[20,1,20],"color":[0.15,0.15,0.16],"roughness":0.15}
{"op":"put","name":"key","mesh":"cube","position":[-3,3,2],"yaw":0.7,"pitch":-0.45,"hidden":true}
{"op":"setAreaLight","name":"key","shape":"rectangle","color":[1.0,0.85,0.68],"intensity":18,"width":2.0,"height":1.2,"visibleInCamera":true,"castsShadow":true}
{"op":"put","name":"rim","mesh":"cube","position":[3,2.5,-2],"yaw":-2.4,"pitch":-0.3,"hidden":true}
{"op":"setAreaLight","name":"rim","shape":"disk","color":[0.65,0.82,1.0],"intensity":24,"radius":0.75,"spread":1.2}
{"op":"put","name":"strip","mesh":"cube","position":[0,4.5,0],"hidden":true}
{"op":"setAreaLight","name":"strip","shape":"tube","color":[0.95,0.97,1.0],"intensity":14,"width":3.0,"radius":0.12}
{"op":"listAreaLights"}
```

Update a light with area normalization and remove the rim light:

```jsonl
{"op":"setAreaLight","name":"key","normalize":true,"width":3.0,"spread":null}
{"op":"clearAreaLight","name":"rim"}
{"op":"listAreaLights"}
```

Create a spherical bulb with raster shadow mapping enabled (6-face cube atlas), then remove it:

```jsonl
{"op":"put","name":"bulb","mesh":"cube","position":[0,2,0],"hidden":true}
{"op":"setAreaLight","name":"bulb","shape":"sphere","intensity":25,"radius":0.25,"castsShadow":true,"range":12}
{"op":"clearAreaLight","name":"bulb"}
```

Link a warm key area light exclusively to the `hero` collection and exclude `hero` from a cool point light:

```jsonl
{"op":"put","name":"hero","mesh":"cube","position":[-1.5,0.5,0],"color":[0.7,0.7,0.7]}
{"op":"put","name":"prop","mesh":"cube","position":[1.5,0.5,0],"color":[0.7,0.7,0.7]}
{"op":"setCollection","name":"heroSet","entities":["hero"]}
{"op":"put","name":"heroKey","mesh":"cube","position":[0,3,2],"pitch":-0.6,"hidden":true}
{"op":"setAreaLight","name":"heroKey","shape":"rectangle","color":[1.0,0.4,0.2],"intensity":30,"includeCollections":["heroSet"]}
{"op":"environment","sunColor":[0,0,0],"lights":[{"position":[0,3,2],"color":[0.2,0.5,1.0],"intensity":40,"radius":15,"excludeCollections":["heroSet"]}]}
{"op":"setAreaLight","name":"heroKey","includeCollections":null}
```

## Measured Speeds

Measured on Apple Silicon (`swift test -c release`, `512x384` frame, 4 active area lights with 2 shadow-casting local lights, 1 glossy floor, 1 `carPaint` sphere, 1 matte sphere, 1 pillar, 1 wall):

| Renderer | Configuration | Frame Time |
| --- | --- | --- |
| `MetalRenderer` (Metal 3) | raster + 2 local shadow tiles | 1.3 ms |
| `DirectMetalRenderer` (Metal 4) | raster + 2 local shadow tiles | 1.3 ms |
| `SoftwareRenderer` | raster + 2 local shadow tiles | 27.4 ms |
| `MetalRayRenderer` | 128 spp, 2 bounces | 91.0 ms |

Omnidirectional 6-face cube raster shadows measured on Apple Silicon (release build, `384x384`, 4-walled room with 4 cardinal pillars around 1 central caster, warmed pipelines, `4096x2048` atlas):

| Light | `MetalRenderer` (Metal 3) | `DirectMetalRenderer` (Metal 4) | `SoftwareRenderer` | `MetalRayRenderer` (64 spp, 1 bounce) |
| --- | ---: | ---: | ---: | ---: |
| `PointLight` (omni) | 1.54 ms | 1.58 ms | 23.76 ms | 60.92 ms |
| `sphere` `AreaLight` | 1.30 ms | 1.39 ms | 23.47 ms | 15.50 ms |
| `tube` `AreaLight` | 0.58 ms | 0.94 ms | 21.09 ms | 15.66 ms |

Light linking steady-state cost measured on Apple M5 Ultra (macOS 27.4, release build, `192x128`, 16 spp, 1 bounce, 1 area light + 1 point light, warmed pipelines): `2.13 ms` unlinked vs `2.08 ms` linked (within measurement noise).

