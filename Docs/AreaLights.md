# Area Lights and Local Shadow Maps

Meridian supports physically based analytic area lights (`AreaLight`) attached to entities alongside perspective local shadow maps for spot `PointLight` and directional `AreaLight` fixtures.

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

`PointLight` also accepts optional `castsShadow: Bool?` with the same default semantics (`nil` = `false` in raster, `true` in path tracers).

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
  - Local shadow atlas: a lazily allocated `2048x2048` 2x2 depth atlas (four `1024x1024` tiles) with 4-tap rotated PCF.
  - Raster local shadows apply to up to 4 active enabled lights whose `castsShadow` is `true`, supporting spot `PointLight` (`cone != nil`) and directional `AreaLight` (`rectangle` and `disk`).
  - Omnidirectional `PointLight`, `sphere`, and `tube` local shadows are path-tracer-only.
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

Create a spherical bulb with path-tracer occlusion disabled:

```jsonl
{"op":"put","name":"bulb","mesh":"cube","position":[0,2,0],"hidden":true}
{"op":"setAreaLight","name":"bulb","shape":"sphere","intensity":25,"radius":0.25,"castsShadow":false,"range":12}
{"op":"clearAreaLight","name":"bulb"}
```

## Measured Speeds

Measured on Apple Silicon (`swift test -c release`, `512x384` frame, 4 active area lights with 2 shadow-casting local lights, 1 glossy floor, 1 `carPaint` sphere, 1 matte sphere, 1 pillar, 1 wall):

| Renderer | Configuration | Frame Time |
| --- | --- | --- |
| `MetalRenderer` (Metal 3) | raster + 2 local shadow tiles | 1.3 ms |
| `DirectMetalRenderer` (Metal 4) | raster + 2 local shadow tiles | 1.3 ms |
| `SoftwareRenderer` | raster + 2 local shadow tiles | 27.4 ms |
| `MetalRayRenderer` | 128 spp, 2 bounces | 91.0 ms |

