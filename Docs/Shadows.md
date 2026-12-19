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
5. **Layout caching and distant-map reuse.** `ShadowCascadeCache` keeps per-draw oriented bounds, light-space extents, clipped frustum and slice bounds, and deferred near-depth refinements keyed by immutable `Mesh` identity and bit-exact transform/flag values. When the view and every draw match, the cached layout is returned directly; when only a few draws move, unchanged entries are reused and only changed draws are recomputed. Results match a fresh `shadowCascades(aspect:)` call bit for bit. Live meshes are never cached, and dropped entries are released on the same call so replaced meshes deallocate immediately. Polygon clipping uses stack scratch storage, and `MetalFrame` culls near and far casters in one pass over `allDraws` while reusing cached oriented bounds. On Metal, `DistantShadowCache` skips the far shadow pass when the snapped projection and every caster match, and when at least half of the distant casters stay static across frames alongside a few moving ones it renders the static subset once into a private copy, blits it into the active distant map, and overlays only the dynamic casters.

## Measured costs

Measured on an Apple M5 Ultra (macOS 27.4, clean release `meridian-metal` builds without `-enable-testing`, 1920 x 1080 offscreen, best of three interleaved passes; `--benchmark-live 120 --warmup 15` and synchronous `--benchmark 60 --warmup 10` including HDR readback). Both modes report hardware GPU-only durations from `MTLCommandBuffer.gpuStartTime`/`gpuEndTime` (classic Metal, `gpu` in sync JSON and `gpuFrame*MS` in live JSON) and `MTL4CommitFeedback.gpuStartTime`/`gpuEndTime` (Metal 4.1). The `9121f70` binary is the commit before the shadows lane patched only with that GPU-timing instrumentation; `start` is `b14a2cd` with the same timing patch. A concurrent sibling Swift compiler finished during pass 1; passes 2 and 3 ran on a quiet host, and a second three-pass live check confirmed the same deltas within +/-0.05 ms.

### Live (`--benchmark-live 120 --warmup 15`)

| Scene / backend | `9121f70` | `start` (`b14a2cd`) | `head` | Delta (`head` vs `9121f70`) |
| --- | --- | --- | --- | --- |
| `foundry`, classic Metal | 218.0 fps, cpu 4.584 ms (sub 1.332), gpu 3.297 ms | 198.3 fps, cpu 5.040 ms (sub 1.786), gpu 3.396 ms | 210.6 fps, cpu 4.724 ms (sub 1.453), gpu 3.550 ms | cpu +0.140 ms (sub +0.121), gpu +0.253 ms |
| `foundry`, Metal 4.1 | 207.9 fps, cpu 4.709 ms (sub 1.392), gpu 3.297 ms | 187.3 fps, cpu 5.226 ms (sub 1.941), gpu 3.442 ms | 208.9 fps, cpu 4.604 ms (sub 1.448), gpu 3.728 ms | cpu -0.104 ms (sub +0.056), gpu +0.431 ms |
| `harbor`, classic Metal | 448.4 fps, cpu 2.189 ms (sub 1.243), gpu 2.105 ms | 343.9 fps, cpu 2.839 ms (sub 1.885), gpu 2.202 ms | 427.1 fps, cpu 2.272 ms (sub 1.323), gpu 2.514 ms | cpu +0.083 ms (sub +0.080), gpu +0.409 ms |
| `harbor`, Metal 4.1 | 473.7 fps, cpu 1.827 ms (sub 0.892), gpu 3.747 ms* | 366.9 fps, cpu 2.571 ms (sub 1.607), gpu 2.214 ms | 413.6 fps, cpu 1.824 ms (sub 0.921), gpu 4.210 ms* | cpu -0.003 ms (sub +0.028), gpu +0.463 ms* |

*On `harbor` Metal 4.1 at `9121f70` and `head`, CPU time (1.82 ms) is shorter than GPU time (2.1 to 2.4 ms), so the three-deep live queue overlaps adjacent frames on the GPU and per-buffer `gpuEndTime - gpuStartTime` spans overlapping work. See the synchronous single-frame GPU times below, which match `1 / fps` (2.11 ms vs 473.7 fps, 2.41 ms vs 413.6 fps).

In the repeat three-pass live check, `head` vs `9121f70` deltas were: `foundry` classic cpu +0.089 ms (sub +0.073), gpu +0.263 ms; `foundry` Metal 4.1 cpu +0.014 ms (sub +0.060), gpu +0.411 ms; `harbor` classic cpu +0.117 ms (sub +0.107), gpu +0.255 ms; `harbor` Metal 4.1 cpu +0.083 ms (sub +0.089), gpu +0.451 ms.

### Synchronous (`--benchmark 60 --warmup 10`, isolated GPU duration)

| Scene / backend | `9121f70` | `start` (`b14a2cd`) | `head` | GPU delta (`head` vs `9121f70`) |
| --- | --- | --- | --- | --- |
| `foundry`, classic Metal | render 6.459 ms, gpu 4.123 ms | render 7.093 ms, gpu 4.144 ms | render 6.015 ms, gpu 3.614 ms | -0.510 ms |
| `foundry`, Metal 4.1 | render 6.411 ms, gpu 3.712 ms | render 7.064 ms, gpu 3.640 ms | render 6.290 ms, gpu 3.740 ms | +0.029 ms |
| `harbor`, classic Metal | render 4.580 ms, gpu 2.272 ms | render 6.889 ms, gpu 3.784 ms | render 4.649 ms, gpu 2.360 ms | +0.088 ms |
| `harbor`, Metal 4.1 | render 3.519 ms, gpu 2.108 ms | render 4.970 ms, gpu 2.227 ms | render 4.482 ms, gpu 2.410 ms | +0.302 ms |

On a single thread (100 iterations in `ShadowScaleTests.testExampleSceneCascades`), uncached `shadowCascades(aspect:)` dropped from 0.32 to 0.35 ms to 0.136 ms on `foundry` (682 draws), 0.133 ms on `harbor` (704 draws), 0.125 ms on `lightkeeper` (770 draws) and 0.129 ms on `stormwatch` (723 draws). Across 30 stepped ticks with `ShadowCascadeCache`, average layout time is 0.033 ms on `foundry` (9 moving draws per tick) and 0.034 ms on `harbor` (16 moving draws per tick). `DistantShadowCache` keeps 311 of 318 distant casters static on `foundry` (7 dynamic) and 533 of 549 on `harbor` (15 to 16 dynamic).

Across `s = 0.01, 1/64, 1, 64, 100, 1000` on the 200 x 200 floor-box-post scene (`ShadowScaleTests`), classic Metal and Metal 4.1 measure 0.0000 mean channel difference and 0.000% pixels off by more than 24 against `s = 1`. Software measures 0.0000 at `s = 0.01, 1/64, 1, 64, 100` and 0.0001 at `s = 1000` (6 pixels out of 40,000 differing by 1/255, including 3 sky pixels, 0.000% outliers).

## Limits

- **Two cascades maximum.** Automatic fitting produces at most one near and one far cascade. In a very deep view (for example a 1 cm object on a 400 m slab viewed nearly edge-on), shadows beyond `zSplit * 12` are not covered by a third cascade.
- **Quarter-octave transitions.** In open scenes, walking or tilting far enough to cross a quarter-octave `halfWidth` step (~18.9%) changes the shadow texel size once, which can shift shadow edges by up to one texel on that frame.
- **Explicit `shadowRadius` disables the automatic far cascade.** Setting `shadowRadius` without `effects.farShadowRadius` matches Metal's previous single-cascade behavior; set `effects.farShadowRadius` as well if distant shadows are needed alongside a fixed near radius.
- **Distant shadow cache and moving volumes.** Moving the camera or sun across a snapped texel changes the far projection and rebuilds the full distant shadow map that frame. When at least half of the distant casters stay static alongside moving draws, `DistantShadowCache` allocates one extra private `depth32Float` texture (4 MiB at 1024 x 1024) and copies it before overlaying the dynamic casters, trading roughly 0.15 to 0.28 ms of GPU work (including Metal 4 blit barriers) for skipping hundreds of CPU shadow draws.
- **Live GPU timestamps under queue overlap.** When CPU frame time is below GPU frame time in `--benchmark-live`, overlapping submissions inflate per-buffer `gpuEndTime - gpuStartTime`. Use synchronous `--benchmark` for isolated single-frame GPU duration.
- **Software vs Metal resolution and filtering.** All three raster backends share both the layout function and the shadow map resolutions (2048 x 2048 near and explicit far, 1024 x 1024 automatic far). `SoftwareShadows` projects casters in parallel and rasterizes across fixed 32-row horizontal bands using pinned read-only alpha mip buffers for unique cutout textures so parallel work avoids reference-count contention while remaining bit-identical to serial order. `ShadowMap.visibility` now uses Metal's 4-tap rotated bilinear PCF offsets (`(0.72, -0.32)` near and `(0.87, -0.38)` distant in Software's `+up` map coordinates) with clamped taps and upward-only receiver-plane slope lift, removing the faint 1-texel shadow-edge outline against Metal: on the 400 x 300 box-and-post edge check (`edge` / `wide-edge`), full-frame mean absolute channel error drops from `0.0306` to `0.0091` (`off24` 49 to 2; crop `0.391` to `0.093`, `off24` 14 to 0) and `0.1015` to `0.0307` (`off24` 140 to 0; crop `0.811` to `0.0177`, `maxDiff` 38 to 1); `check-small` drops from `0.028` to `0.008` (`off24` 0.030% to 0.000%), `check-wide` from `0.065` to `0.023` (`off24` 0.070% to 0.000%), `foundry` from `2.712` to `2.521`, `harbor` from `1.545` to `1.405`, `lightkeeper` from `2.141` to `1.773`, and `stormwatch` from `1.563` to `1.474`. Each `SoftwareRenderer` owns a thread-safe `ShadowScratchPool` (up to 4 cached buffers per element count) that allocates 16 MiB for the 2048 x 2048 near map (plus 4 MiB for an automatic far map or 16 MiB for an explicit far map) only when at least one caster overlaps the cascade and reuses the same buffers with zero reallocation on subsequent frames, yielding bit-identical output across sequential and concurrent renders (`SoftwareShadowEdgeTests`). On a 320 x 180 single-cascade scene (40 timed runs after 5 warmups, Apple M5 Ultra), total pooled render time is `0.902 ms` min / `1.128 ms` median / `1.585 ms` p90 with 1 buffer allocation (vs `0.895 / 1.335 / 1.687 ms` and 1 allocation per frame with 1-tap PCF before; `0.930 / 1.158 ms` fresh per frame with 4-tap PCF).
