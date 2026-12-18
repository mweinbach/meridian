# Directional sun shadows

The Software renderer, classic Metal renderer and Metal 4.1 renderer share one function, `RenderScene.shadowCascades(aspect:)`, to choose the near and optional far orthographic sun shadow cascades. Path tracers trace shadows directly against scene geometry and do not use shadow maps.

When `shadowRadius` is unset, the cascade layout uses dimensionless ratios of the visible scene depth and camera field of view, with no fixed meter cap. Scaling a bounded scene and its camera by 0.01, 1/64, 1, 64, 100 or 1000 produces the same shadow framing and byte-identical pixels on all three raster backends. Close-ups of small objects resting on huge surfaces (such as a 1 cm ring on a 400 m slab viewed from 3 cm) clip the frustum to the visible foreground so the near cascade stays tight instead of stretching across the entire slab.

## Worked example

This script builds the same floor, unit box and thin post at scale 1 and at scale 64, then renders both with `shadowRadius` left unset so the cascade fits automatically. The third block switches to explicit `shadowRadius` and `effects.farShadowRadius` values. The repository test `ShadowsDocTests` runs every `jsonl` block on this page.

```jsonl
{"op":"reset","terrain":false}
{"op":"environment","sunDirection":[-0.404848,0.582982,0.704436],"sunColor":[4.2,3.74,3.28],"fogDensity":0}
{"op":"camera","position":[2.2,1.6,2.6],"yaw":-0.702257,"pitch":-0.338751,"fovY":1.05,"near":0.01,"far":50}
{"op":"put","name":"floor","mesh":"cube","position":[0,-0.1,0],"scale":[6,0.2,6],"color":[0.6,0.58,0.55],"roughness":0.8}
{"op":"put","name":"box","mesh":"cube","position":[0,0.5,0],"scale":[1,1,1],"color":[0.52,0.52,0.55],"roughness":0.7}
{"op":"put","name":"post","mesh":"cube","position":[-1.2,1.0,0.3],"scale":[0.1,2.0,0.1],"color":[0.52,0.52,0.55],"roughness":0.7}
{"op":"render","width":200,"height":200,"backend":"software","png":"shadow-s1.png"}
```

```jsonl
{"op":"reset","terrain":false}
{"op":"environment","sunDirection":[-0.404848,0.582982,0.704436],"sunColor":[4.2,3.74,3.28],"fogDensity":0}
{"op":"camera","position":[140.8,102.4,166.4],"yaw":-0.702257,"pitch":-0.338751,"fovY":1.05,"near":0.64,"far":3200}
{"op":"put","name":"floor","mesh":"cube","position":[0,-6.4,0],"scale":[384,12.8,384],"color":[0.6,0.58,0.55],"roughness":0.8}
{"op":"put","name":"box","mesh":"cube","position":[0,32,0],"scale":[64,64,64],"color":[0.52,0.52,0.55],"roughness":0.7}
{"op":"put","name":"post","mesh":"cube","position":[-76.8,64,19.2],"scale":[6.4,128,6.4],"color":[0.52,0.52,0.55],"roughness":0.7}
{"op":"render","width":200,"height":200,"backend":"software","png":"shadow-s64.png"}
```

```jsonl
{"op":"environment","shadowRadius":12,"effects":{"farShadowRadius":80,"sunAngle":0.00465}}
{"op":"render","width":200,"height":200,"backend":"software","png":"shadow-explicit.png"}
```

## Fields

| Field | Default | Range | Meaning |
| --- | --- | --- | --- |
| `environment.shadowRadius` | null | 0.1...1000 m | Explicit half-width of the near sun shadow volume. Null fits automatically. |
| `camera.lens.shadowRadius` | null | 0.1...1000 m | Per-camera or per-shot override of the near half-width. Takes precedence over `environment.shadowRadius`. |
| `environment.effects.farShadowRadius` | null | 0.1...5000 m | Explicit half-width of the optional far cascade when greater than the near half-width. Null lets the automatic layout add a far cascade when needed, and disables it when `shadowRadius` is explicit. |
| `environment.effects.sunAngle` | 0.00465 | 0...0.62 rad | Angular radius of the sun for contact-hardening shadow filtering. Zero uses a compact fixed PCF kernel. |

In Studio, `environment.shadowRadius` is edited in **Environment** (**Sun shadow radius**), `camera.lens.shadowRadius` in **Shot shadow radius**, and `environment.effects.farShadowRadius` in **Weather** (**Distant shadows**).

## How it works

1. **Explicit values stay as authored.** When `shadowRadius` is set (with or without `shadowCenter`), the near cascade uses that exact radius and depth convention (`max(explicit * 3, 2)` when `shadowCenter` is given, `max(24, explicit * 3)` otherwise). A far cascade is emitted only when `effects.farShadowRadius` is set and exceeds the near half-width.
2. **Bounded scenes fit one cascade.** When `shadowRadius` is nil and the visible depth ratio `zMax / zMin` is at most 16 with total caster width within 2.5 times the visible width, a single near cascade fits the light-space bounds of all shadow casters with a 1.3x margin (keeping receivers inside Metal's 0.82 fade edge). Because its half-width depends only on scene bounds and sun direction, it does not change as the camera moves or rotates.
3. **Open and close-up scenes split by depth.** When the scene spans much further than the near view, `zMin` is computed from frustum-clipped oriented boxes, refined from actual geometry (clipped triangles up to 2048 indices, or deterministically strided vertices for denser merged meshes such as scenery tiles) deferred behind simple draws so empty bounding-box air around the camera does not collapse `zMin` to `camera.near`. Thick or wide draws contribute only their camera-facing box faces so buried undersides do not stretch the slice. The near slice ends at `zMin * clamp(24 * tan(fovY / 2), 4, 20)`, and if visible geometry extends past `zSplit * 1.05`, an automatic far cascade covers up to `min(zMax, zSplit * 12)`. Both half-widths round up to quarter-octave steps (`2^(ceil(4 * log2(r)) / 4)`) so world-space texel snapping keeps shadow edges stationary during small camera moves.
4. **Depth range and precision.** Each frustum-fitted cascade clips partially overlapping casters to its light-space XY column before computing `halfDepth`, so a distant corner of a 400 m slab does not bloat the depth range around a 1 cm ring. Metal enables depth clamping (`MTLDepthClipMode.clamp`) during directional shadow passes so casters closer to the sun than the depth cap still cast shadows. The Software shadow rasterizer switches to `Double`-precision projection and barycentric interpolation for draws whose radius exceeds twice the shadow map width, preventing `Float` precision drift on giant triangles. Software's cascade coverage also fades across `halfDepth` to match Metal, which removes the faint dark silhouette that previously appeared on steep top-down `previewAsset` backdrops.

## Measured costs

Measured on an Apple M5 Ultra (macOS 27.4, release `meridian-metal` build, 1920 x 1080 offscreen; before: 10 warmup / 60 frames; after: 15 warmup / 120 frames for `--benchmark-live`, 60 frames for synchronous `--benchmark` including HDR readback). Concurrent sibling Swift compiler builds were active on the host during measurement.

| Scene / backend | Before | After | Delta |
| --- | --- | --- | --- |
| `foundry`, live Metal 4.1 | 4.96 ms/frame (201.6 fps, cpuSub p50 1.54 ms) | 5.52 ms/frame (181.0 fps, cpuSub p50 2.02 ms) | +0.56 ms/frame (+0.48 ms cpuSub) |
| `foundry`, live classic Metal | 4.66 ms/frame (214.8 fps, cpuSub p50 1.45 ms) | 5.29 ms/frame (189.1 fps, cpuSub p50 1.93 ms) | +0.63 ms/frame (+0.48 ms cpuSub) |
| `harbor`, live Metal 4.1 | 2.14 ms/frame (468.0 fps, cpuSub p50 0.89 ms) | 2.81 ms/frame (355.8 fps, cpuSub p50 1.70 ms) | +0.67 ms/frame (+0.81 ms cpuSub) |
| `foundry`, sync classic Metal | render p50 6.47 ms (total p50 9.52 ms) | render p50 7.06 ms (total p50 10.14 ms) | +0.59 ms render (~0.11 ms minus cpuSub) |
| `foundry`, sync Metal 4.1 | render p50 6.38 ms (total p50 9.39 ms) | render p50 7.58 ms (repeat runs 7.28, 7.49 ms) | +0.90...+1.20 ms render (~0.42...0.72 ms minus cpuSub) |

Both `foundry` and `harbor` are CPU-bound in `--benchmark-live` (`cpuFrameP50` is 96...100% of wall frame time), so the live delta tracks `cpuSubmissionP50`. On a single thread (100 iterations in `ShadowScaleTests.testExampleSceneCascades`), `shadowCascades(aspect:)` itself takes 0.33 ms on `foundry` (682 draws), 0.35 ms on `harbor` (704 draws), 0.39 ms on `lightkeeper` (770 draws) and 0.33 ms on `stormwatch` (723 draws); the remaining CPU submission cost is encoding the automatic 1024 x 1024 far cascade (320 draws on `foundry`, 549 on `harbor`) that Metal previously omitted when `effects.farShadowRadius` was nil. Repeat live runs under heavier host compiler load measured 5.44 ms/frame on `foundry` classic Metal, 2.94 ms/frame on `harbor` Metal 4.1 and 7.10 ms/frame on `foundry` Metal 4.1 (with `cpuFrameP50` at 6.75 ms). `meridian-metal` does not report raw hardware GPU-only command buffer timestamps, so GPU-only delta above is estimated by subtracting the `cpuSubmissionP50` delta from synchronous `render` p50.

Across `s = 0.01, 1/64, 1, 64, 100, 1000` on the 200 x 200 floor-box-post scene (`ShadowScaleTests`), Software, classic Metal and Metal 4.1 all measure 0.0000 mean channel difference and 0.000% pixels off by more than 24 against `s = 1`.

## Limits

- **Two cascades maximum.** Automatic fitting produces at most one near and one far cascade. In a very deep view (for example a 1 cm object on a 400 m slab viewed nearly edge-on), shadows beyond `zSplit * 12` are not covered by a third cascade.
- **Quarter-octave transitions.** In open scenes, walking or tilting far enough to cross a quarter-octave `halfWidth` step (~18.9%) changes the shadow texel size once, which can shift shadow edges by up to one texel on that frame.
- **Explicit `shadowRadius` disables the automatic far cascade.** Setting `shadowRadius` without `effects.farShadowRadius` matches Metal's previous single-cascade behavior; set `effects.farShadowRadius` as well if distant shadows are needed alongside a fixed near radius.
- **Software vs Metal resolution.** The layout function is shared across all three raster backends, while map resolutions remain backend-specific (2048 x 2048 near and explicit far, 1024 x 1024 automatic far on Metal; `min(2048, max(256, resolution * 2))` near and `min(1280, max(192, resolution))` far on Software).
