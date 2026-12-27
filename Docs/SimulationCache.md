# Simulation cache

A simulation cache stores every 60 Hz tick of a sequence: rigid bodies, joints, fracture, fabric, classic cloth, hair, liquids, basins, the volume ocean, smoke and fire volumes, weather and everything else the scene saves. Renders, edits, `meridian-metal` and the game can then show any tick, or any time between two ticks, without stepping the simulation to it.

The cache is opt-in. A scene that never bakes one is unchanged, saves byte-identically and steps exactly as before.

## Baking

```sh
m=.build/release/meridian
"$m" call bakeCache '{"path":"Caches/Tidal release.mcache","sequence":"Tidal release"}' --project Examples/Sluice
"$m" call cacheStatus '{"path":"Caches/Tidal release.mcache","sequence":"Tidal release"}' --project Examples/Sluice
```

A cache belongs to a source: a sequence, a sequence with a pinned shot, or the scene as it stands. Frame 0 is the source's first tick, on a copy of the scene with the sequence started. Frame *n* is *n* ticks later. By default a bake holds the whole sequence plus its final state (`duration + 1` frames). `frames` or `seconds` asks for another length.

Each frame is the scene's own save state, taken through the same snapshot and `physicsCache` path as a save. A restored frame therefore passes the scene's own validation, and stepping on from it is bit-identical to stepping on from the live simulation. Solver internals are never read.

Bakes resume. If a bake is interrupted, whether killed, crashed or cancelled, the next bake of the same source continues after the last complete frame and appends. An interrupted file stays readable up to its last complete frame. A bake into an existing cache that no longer matches the scene fails with the reasons, unless `replace` is set.

| Field | Default | Notes |
| --- | --- | --- |
| `path` | required | Project-relative `.mcache` file |
| `scene` | live session | Scene file, project folder or manifest |
| `sequence`, `shot` | the scene | Source. A shot pins the shot's camera and look. The simulation is the sequence's. |
| `frames` or `seconds` | sequence + 1 | Frames held when done, 1…216001 |
| `quality` | the scene's | Offline rate and solver work. See below. |
| `floatBits` | exact | Lossy frames keep this many mantissa bits (4…22) of each changed `Float` |
| `keyInterval` | 30 | Frames between full key frames (1…600). Random access decodes at most this many frames. |
| `replace` | false | Rebuild a stale or damaged cache, retaining a verified prefix if possible |

## Simulation timeline and late edits

In Studio open a sequence, then open **Cache** above its tracks. The panel
shows the shared 60 Hz span, solver rows, coupled inputs and progress. Expand
the inputs to find a pin carrier, parent, collider, force field or wet
surface. The green part of a stale lane is a candidate for Rebake. The file
stays stale for playback until the job finishes. The decoded-frame number is
the raw column payload, excluding scene objects, scratch buffers and the
renderer. The disk estimate uses the existing average bytes per tick, or the
raw starting columns before Bake. Smoke grids have a separate solver estimate.

For a reproducible edit, drive a rigid body with a linear position track
keyed at ticks 0, 20 and 40. Bake a 48-tick sequence, move the last key,
then choose **Rebake** at the same lossless quality. The old curve affects
the segment starting at 20. Allowing one tick for velocity and collider
sweeps leaves ticks 0 through 18 reusable. The writer updates the sequence in those
saves without stepping, restores the coupled world at 18 and simulates
ticks 19 through 48. Earlier seeks now show the new authored keys. Editing a rope's
anchor, collider, topology, initial state or solver work requires starting
at zero. A Bézier edit can reach back an extra segment.

Headless callers can inspect the plan without touching the document.

```swift
let plan = try SimulationCache.timeline(of: file, scene: game, source: source, frames: 49)
let report = try SimulationCache.bake(game, source: source, frames: 49, to: file,
                                      options: .init(replace: true),
                                      progress: showTick, cancelled: shouldStop)
```

The proposed range is half-open. The report's `resumedAt` is the first
newly simulated frame. `continuation` explains a decision independently of
the stale reasons. Inspection predicts a boundary. Import checks each
retained chunk, tick, playback clock and solver event record before accepting
it. All solvers move together through the earliest influence. A single pin can
couple two bodies in both directions. The comparison covers the entire
original start snapshot with only the active sequence substituted. Identity
also includes the source and shot binding, precision, quality, exact initial
grids, live geometry, registered files and sidecars. Other files in the
folder do not participate. A pinned shot, old manifest, lossy picture,
changed structure, particle history or missing exact smoke state forces a
full simulation after an edit. Smoke can continue from an exact terminal
checkpoint when the whole old partial bake precedes the edit.

The first bake can leave a resumable partial file. Extending or replacing an
existing file with a frame target writes to a temporary sibling and installs
the completed index in one filesystem operation. Cancelling during prefix
copying or simulation discards the staged file and keeps the previous
generation. The low-level streaming writer still supports explicit in-place
append and torn-file recovery. Simulation caches do not write or delete
render frame receipts.

## Stale caches

The cache's content key is a SHA-256 of its format, source, quality, precision and the complete start state. If any of those change, the cache is stale. `cacheStatus`, render jobs and the game then refuse it, and each says why:

```
entity crate1, physics changed
it plays take, not the scene
it was baked with different simulation quality
```

Each top-level section of the save and each entity has its own digest in the manifest, so the reasons name what changed rather than only that something did. Settings sections, such as `physics`, are absent from a save at their defaults, so switching one on or off is reported as *changed*. Only entities are reported as *added* or *removed*. Editing anything that does not affect the start state, such as a later camera key, still changes the save, and the cache is stale.

## Rendering from a cache

A render job item, a `meridian-metal` render or an edit plays a cache instead of stepping:

```json
{"items": [{
  "output": "Renders/release.####.exr", "sequence": "Tidal release", "renderer": "cpuPath",
  "cache": "Caches/Tidal release.mcache", "bake": true,
  "fps": 24, "shutter": 180, "shutterSamples": 8, "subTick": "velocity",
  "frameRange": [1, 48]
}]}
```

```sh
mm=.build/release/meridian-metal
"$mm" --scene Examples/Sluice --sequence "Tidal release" --cache "Caches/Tidal release.mcache" --bake-cache \
  --frames /tmp/release.####.exr --fps 24 --shutter 180 --shutter-samples 8 --frame-range 49-96
```

- **Exactness.** A frame rendered from a lossless cache equals the frame rendered by stepping, byte for byte, with every renderer. The tests check this on EXR and PNG output from the software rasterizer and the CPU path tracer, for whole-tick, blended and motion-blurred frames, and for edits rendered both ways. `RenderRepeatTests` checks it with every renderer on a shot whose sequence stages hair.
- **Any order, any process.** With a cache, each frame costs one restore: decoding at most one key interval, then installing the state. `frameRange` renders part of a sequence, so a render can be split across processes or machines. Each range is written to the same pattern, and existing complete frames are skipped. To re-render one frame, delete it and run the job again.
- **Shots and handles.** A cache of the sequence serves every shot and range of that sequence. The shot is pinned on each frame, so handles render through the shot's own camera and look.
- **Edits.** Give an edit item `cache` with `{sequence}` in the path. On whole ticks, each clip whose sequence has a cache starts from the cached frame at its first tick instead of stepping from the sequence's start, then steps live. With `subTick` or `shutterSamples`, each such clip plays from its cache at exact times, as a shot does. A clip that another dissolves out of needs its cache to reach one tick past the end of the dissolve; a shorter cache is an error that names the frame to bake to. `bake: true` bakes or extends any missing caches first. Sequences without a cache step.
- **`bake`.** Bake or resume the cache before rendering when it is missing, too short or stale. Without it, a missing or stale cache is an error that names the reasons.

`renderJob` reports each item's `timeSamples` and `cache`. `meridian-metal` prints them with the seconds per frame.

## Time between ticks

The simulation runs at 60 Hz. Films do not. An item with `shutterSamples`, or with `subTick` set to `blend` or `velocity`, renders each frame at its exact time. 24 fps opens frames at 0, 2.5, 5, … ticks. 25 fps opens them at 0, 2.4, 4.8, … ticks. 30 fps opens them on whole ticks.

| `subTick` | Between two ticks |
| --- | --- |
| `nearest` | The last whole tick. This is the legacy behaviour, and the default without `shutterSamples`. |
| `blend` | Both ticks blended. This is the default with `shutterSamples` above 1. |
| `velocity` | As `blend`, but rigid bodies follow their velocities |

How blending works:

- **Values.** Floats and doubles interpolate. Rotations slerp on the short arc. Angles named `yaw`, `pitch` and `roll` take the short way round, and wherever a record has a quaternion they are mirrored from the blended quaternion, so renderers and tools read the same turn. Integers, flags, strings and data come from the nearer tick. Past the midpoint that is the later tick, so `presentationFraction` is the signed offset from it (−0.5…0.5), and cameras, curves and clips still sample the exact time.
- **Changing structure.** Records with an `id`, such as entities, match by id. A body that spawns or breaks off, a fracture piece or a new particle appears at the nearer tick.
- **Particles.** A particle that moved further than its speed allows was respawned. It follows its old velocity until the midpoint and its new one after, so it never streaks across the tank.
- **Smoke and fire grids.** Active `SmokeVolume` grids (`density`, `temperature`, `fuel` when active, and staggered `u`, `v`, `w` velocity faces) are stored in each frame chunk as portable IEEE-754 binary16 values split into two byte planes (all low bytes, then all high bytes) so XOR delta coding and zlib/RLE compress sparse smoke tightly. Plain `save()` JSON still omits them, and scenes without smoke volumes write zero extra bytes and keep identical cache keys. When `SimulationBake.finish()` closes a cache with active smoke grids, it also appends a single compressed exact Float32 `SMCK` checkpoint (for the last frame of a lossless cache, or the last key frame of a lossy cache) right before the index so resumed or extended bakes continue bit-identically; if that checkpoint is absent or damaged on an interrupted or legacy file, resuming replays exact Float32 smoke from frame 0. Between ticks, `SimulationBlend` linearly interpolates every matching grid voxel-by-voxel (falling back to the nearer tick if dimensions differ or a grid exists on only one side). Restoring skips missing entities, non-smoke entities, or mismatched dimensions without failing, and assigns a deterministic 64-bit FNV-1a `revision` so GPU 3D textures refresh on every distinct frame or sub-tick blend.
- **Cameras, curves and clips.** Sequence cameras, camera moves, tracks, curves, environment keys and animation clips are evaluated at the fractional time, not interpolated from neighbouring poses.
- **`velocity` mode.** A body's position follows the cubic through both ticks' positions and velocities. Its orientation turns forward from one tick and back from the next by its angular velocity, and the two meet in between. A body spinning faster than half a turn per tick therefore turns the right way, where `blend` would take the short arc backwards.

## Motion blur

`shutter` is the shutter angle (0…360°). `shutterSamples` is the number of time samples per frame (1…64). `shutterCurve` weights the exposure: `box` (default), `triangle` or `cosine`.

- **Sampling.** The samples are stratified. There is one in each of `shutterSamples` equal slices of the curve's distribution. Each is jittered by a hash of the frame number, so a re-rendered frame is identical and neighbouring frames do not share a pattern.
- **Shutter angle.** With samples, any angle works, including the short shutters that the whole-tick path refuses at 24 fps (below 144°).
- **Path tracers.** `cpuPath` and `metalPath` split `samples` across the strata. Each time sample traces `samples / shutterSamples` paths per pixel, at least one, so a blurred frame costs about the same as a sharp one.
- **Raster renderers.** The `metal` and `software` rasterizers render one image per time sample and average them in scene-linear light.
- **What blurs.** Everything the scene presents at the sample time: rigid bodies, deforming cloth, hair, liquids and particles, the camera, and animated characters.
- **Cuts.** The shutter closes on the last tick before a cut, so samples never mix two shots. A frame that opens between the two sides of a cut is one sharp picture of the nearer side.
- **Edits.** An edit item takes the same fields. Every shutter sample is an edit time. The clips on screen at that instant are each presented at their own time between ticks and mixed with the edit's dissolve and fade weights, which also move between ticks. The shutter stays open through a dissolve, so both clips blur while they mix, and it closes at a hard cut and at a cut inside either clip. One whole-tick sample per frame (`shutterSamples: 1`) gives the same bytes as the stepped edit.
- **Motion pass.** The `motion` pass is measured over one exact frame interval: from the scene one frame earlier to the frame's opening time, unless a cut lies between them. Each frame's vector is therefore a whole-frame vector, and needs no multiplying.

Before and after, at 24 fps with a 180° shutter, are described under Measurements below.

## Offline rate

`quality` is a separate setting for bakes: `{"rate": 4, "velocityIterations": 24}`.

- **`rate`** (1…16) multiplies the substeps of the solvers that integrate in substeps: rigid bodies, fabric and liquids. They run `rate` times as many steps, each proportionally shorter.
- **The other knobs.** `substeps`, `velocityIterations`, `positionIterations`, `liquidIterations` and `fabricSubsteps` replace the scene's solver work separately.
- **Liquids.** A scene's liquid may author 1…6 substeps and 1…8 iterations. Offline, a tank may run up to 96 substeps and 32 iterations (`liquidIterations` 1…32); saved scenes keep the authored limits.

For general cloth, soft bodies and ropes the offline quality object takes two optional integers. `deformableSubsteps` (1…64) requests an absolute number of steps per tick. It is independent of `rate` so old bakes retain their authored deformable work. `deformableBudget` (1…6400) limits work in **thousands of particle integrations per tick** for each independent body or interacting group. The solver divides by the current particle count, rounds down, and always runs at least one shared substep. A budget below one pass still runs one pass. Contact density, memory and wall time can vary at the same budget. Both fields participate in cache identity.

For example, a bake with `"quality":{"deformableSubsteps":8,"deformableBudget":50}` requests eight substeps. A 20,736-particle sheet gets two (41,472 integrations per tick). Studio exposes both settings in Offline quality. See [the dense bake fixture](../Examples/DeformableOffline.jsonl).

Authored timing stays at 60 Hz. Keys, cues, sequence ticks, triggers and audio still advance once per tick, and the cache still holds one frame per tick. Quality applies only to the bake's own copy of the scene. It is not saved, gameplay never sees it, and a cache baked with it is never used as a stand-in for live play.

## Playing caches in game

```sh
"$mm" --scene Examples/Sluice --baked Examples/Sluice/Caches
"$m" call bakedPlayback '{"folder":"Caches"}' --project Examples/Sluice
```

With baked playback on, a sequence named *X* looks for `X.mcache` in the selected folder. The game checks the sequence, gameplay settings, simulation start state and full-precision smoke grids. The display clock keeps its fractional time. A missing, stale, lossy or offline-quality cache, or a sequence started after tick 0, plays live. Use `bakedPlayback` to check `presented`, `playing` and `fallback`.

Frame 0 establishes the starting state. The first step consumes frame 1. Each unpaused tick follows the live order and calls `onTick` once before advancing, with neutral sequence input. A hook can read the preceding contacts and broken joints. If it edits the scene, that tick continues live with the edit intact. Pausing, resuming or presenting the same picture twice emits no extra events.

The impact and footstep cues come from the baked tick. Liquid, basin and ocean sounds use the restored solver outputs and the live listener. The mixer keeps playing existing tails across frames, key frames and the transition to live play. Timed movies and edits still step a separate copy for their soundtrack. Scrubbing a picture never publishes gameplay cues.

**Older caches** remain readable for presentation. When a cache lacks gameplay events, the sequence steps live and `fallback` explains why. Re-bake the full sequence with `"replace":true` to enable in-game playback. A damaged frame also switches to live simulation on the same tick. Baked playback is a runtime setting and is never saved with the scene.

[BakedPlayback.jsonl](../Examples/BakedPlayback.jsonl) bakes the first two ticks of a short sequence with two impacts. Run it in a fresh workspace. The first `bakedPlayback` query after stepping reports two presented ticks. The next tick runs live.

## Scrubbing

For a live copy to continue past the end, call `try player.continuation()`. A lossless, gameplay-quality bake with active smoke needs a matching final `SMCK` checkpoint. If that checkpoint is unavailable, the method returns `nil`. Studio then steps from its earlier live state. Whole-frame seeks and viewport restores also use a valid final checkpoint when available. Other random seeks retain the compact picture grids.

`SimulationCachePlayer` is the API for timelines:

```swift
let player = try SimulationCachePlayer(url: url, scene: game)    // throws .stale with reasons
let shown = try player.present(at: 132.4, velocity: false)          // a Game at that time
try game.adoptSimulation(from: shown)                               // or render `shown` directly
```

- **`present(at:)` and `seek(_:)`.** `present(at:)` returns the player's own copy of the scene at any time inside the cache; `present(at:velocity:into:)` writes a blended tick straight into another `Game` copy without an extra encode/restore. `seek(_:)` jumps to a whole tick. `frames`, `lossless`, `exact` and `finished` describe the file.
- **`SimulationCache.status` and `info`.** `SimulationCache.status(of:scene:source:)` returns `missing`, `stale(reasons)`, `damaged(message)` or `ready(frames:finished:)`. `SimulationCache.info(of:)` reads the size, bake time and quality without a scene.
- **Agents.** `cacheSample` reads the cached state at a time, with sequence tick, fraction and body transforms, without touching the live session.

A Studio cache control would call:

| Control | Call |
| --- | --- |
| Status badge | `status` |
| Bake button | `SimulationBake` with a progress closure, `bake(through:progress:cancelled:)` |
| Scrub head | `present(at:)` |
| Re-bake after an edit | `replace` |

## File format

A cache is one little-endian file, `MRDNSIMC` version 1:

```
header (24 bytes): magic "MRDNSIMC", u32 version, u32 manifest length, u32 manifest CRC-32, u32 reserved
manifest: JSON {format, key, source, quality, floatBits, keyInterval, sections, gameplayStart?, continuationKey?}
frame chunks, one per tick
optional smoke checkpoint chunk (finalized smoke caches only)
index chunk
trailer (16 bytes): "MSCEND01", u64 index offset
```

- **Frame chunks.** Each has a 28-byte header ("FRAM", u32 frame, u8 kind, u8 codec, u16 pad, u32 stored bytes, u32 raw bytes, u32 payload CRC-32, u32 header CRC-32) and a payload.
- **Sequence events.** Whole-sequence bakes include an optional `gameplayStart` manifest digest that checks the event format and exact initial smoke fields. Frames after frame 0 carry the contacts, broken joints, sleep flag, resolved impacts and footfalls for that tick. Active sound emitters and fluid work already belong to the scene snapshot. Listener history stays on the host.
- **Smoke checkpoint chunk.** When a finalized bake holds active smoke grids, a single "SMCK" chunk (same 28-byte header layout, with kind 0) sits between the last frame chunk and the index. Its compressed payload stores exact Float32 byte planes and carried metadata for the resume frame (last frame when lossless, last key frame when lossy). `frameBytes` and resume truncation exclude it, and non-smoke caches omit it.
- **Index chunk.** "INDX", u32 count, u32 stats length, u32 CRC-32, then one (u64 offset, u8 kind) per frame, then JSON bake statistics.

How a frame is encoded:

- **Columns.** The save state is split into a shape stream and typed columns: tags, keys, strings and container bounds in the shape stream, and floats, doubles, integers and data bytes in their own columns. Keyed containers are written in key order, so the bytes do not depend on dictionary order.
- **Key and delta frames.** A key frame stores the columns whole. Any other frame stores each column as an XOR against the previous frame's. The shape is stored as *same*, a prefix/suffix splice, or whole.
- **Compression.** Columns are split into byte planes and compressed with zlib where the platform has it (macOS, Linux, Android), or with run-length coding otherwise.
- **Lossy frames.** With `floatBits`, a changed `Float` keeps only that many mantissa bits between key frames. Key frames stay exact, and so do doubles: positions, the ocean clock and the solver accumulators.

Reading and recovery:

- **Bounded reads.** Every length is checked against `SimulationCacheLimits` before anything is allocated: a manifest of at most 4 MiB, a frame of at most 1 GiB raw and at most 2²⁷ values, and at most 216001 frames.
- **Damaged frames.** A damaged frame fails with `corrupt` and leaves the earlier frames readable.
- **Torn files.** A file without a valid trailer, such as an interrupted bake, is scanned chunk by chunk up to the last whole, CRC-valid frame. Bake time and session counts live in the index, so a torn session's time is lost. Its frames are not.

The file needs only Foundation and, where present, zlib. The format and the reader run on Linux, Windows and Android.

## Measurements

Measured on this machine (Apple silicon, release build, one process) with `bakeCache` on the example projects, unless noted.

### Cache size and bake time

| Sequence | Ticks | Cache | Size | Per simulated second | Bake | Bake per simulated second |
| --- | --- | --- | --- | --- | --- | --- |
| Breakwater, *Last Light* (opening) | 1,800 | lossless | 177.1 MB | 5.90 MB | 59.9 s | 2.00 s |
| Breakwater, *Last Light* | 1,800 | `floatBits: 12` | 103.5 MB | 3.45 MB | 59.9 s | 2.00 s |
| Sluice, *Tidal release* | 300 | lossless | 84.3 MB | 16.86 MB | 7.42 s | 1.48 s |
| Sluice, *Tidal release* | 300 | `floatBits: 12` | 54.3 MB | 10.85 MB | 6.63 s | 1.33 s |
| Sluice, *Tidal release* | 300 | lossless, `rate: 4` | 84.3 MB | 16.86 MB | 7.89 s | 1.58 s |
| `16x16x16` `fireAndSmoke` (`SmokeWave2Tests`) | 16 | binary16 smoke + `SMCK` | 0.34 MB | 1.34 MB | 0.03 s | 0.13 s |
| `32x24x16` `fireAndSmoke` (`SmokeWave2Tests`) | 26 | binary16 smoke | 1.41 MB | 3.25 MB | - | - |

A bake costs about as much as stepping the sequence. Encoding and compression run while the next tick steps. Sluice is dominated by its basins, which the offline rate does not scale, so `rate: 4` costs only 6% more there.

### Re-rendering one frame

Sluice, frame 113 of *Tidal release*, `meridian-metal` raster at 960×540 and 24 fps:

| From | Per frame | Whole process |
| --- | --- | --- |
| Stepping from the sequence start | 2.177 s | 5.13 s |
| The lossless cache | 0.114 s | 2.24 s |

The two PNGs are byte-identical. The frame shows the red-and-white buoy *04* and its bell in churning basin water, beside a stone slab, with the sluice wall, railings, wooden piles and a depth gauge behind.

### Offline rate

`SimulationQualityTests` measures this; set `MERIDIAN_MEASURE_QUALITY=1` to run it. The numbers are from a debug build.

| Scene | Rate 1 | Rate 2 | Rate 4 | Rate 8 | Rate 1, 4× iterations |
| --- | --- | --- | --- | --- | --- |
| Ten-box leaning stack, 300 ticks: top box's drift | 2.38 m (walks and slumps) | 0.109 m | 0.108 m | 0.108 m | 1.38 m |
| Canvas banner in wind, 180 ticks: mean height | 0.0299 | 0.0309 | 0.0313 | 0.0312 | 0.0299 (fabric has no iteration knob) |
| Liquid tank, 120 ticks: mean height, highest particle | −0.3742, −0.236 | −0.3738, −0.238 | −0.3738, −0.248 | −0.3737, −0.186 | −0.3738, −0.182 |
| Cost per tick, stack, cloth, liquid | 7.6, 3.8, 11.3 ms | 1.4, 7.6, 22.4 ms | 2.9, 15.2, 45.1 ms | 5.8, 30.6, 90.1 ms | 10.0, 3.8, 42.5 ms |

- **Rigid stacks change character.** At rate 1 the leaning column walks 2.4 m and slumps. From rate 2 up it holds its initial 0.11 m lean, and the result has converged: rates 2, 4 and 8 agree to a millimetre. Four times the iterations helps less than doubling the rate. Rate 2 is also cheaper than rate 1 here, because the held stack sleeps instead of tumbling.
- **Fabric has converged at rate 1.** The banner's mean height and spread change by less than 1 mm per rate, while the cost doubles each time.
- **Liquids converge in bulk, not at the surface.** The mean level agrees to 0.5 mm at every rate. The splash height and kinetic energy keep changing, so the surface detail is not converged, and more iterations damp it.

### Motion blur at 24 fps

A stage with a blade spinning at 60 rad/s, a blade at 240 rad/s (four radians a tick) and a camera that whips through 1.2 rad in six ticks, at 24 fps with a 180° shutter, 960×540, `meridian-metal` raster:

| Render | Per frame | Spinning blades | Camera whip |
| --- | --- | --- | --- |
| `shutter: 180` only (whole ticks) | - | Each blade appears twice, as two solid bars at separate angles | A double exposure: two suns, every post doubled |
| 16 samples, `blend` | 0.029 s | The slow blade smears as a soft 72° wedge. The fast blade is a starburst of 16 spokes over the whole circle, swept backwards on the short arc. | 16 separate suns in a row; the posts become a hatched wash |
| 16 samples, `velocity` | 0.026 s | The same wedge. The fast blade's 16 spokes sweep its true 286° arc forwards. | As `blend` |
| 64 samples, `velocity` | 0.084 s | A smooth wedge and a nearly even translucent disc | One continuous sun streak; clouds stream horizontally; the posts smear into a faint wash |
| 64 samples, `velocity`, motion pass | 0.220 s | | |


## Limits

- **Live input.** A cache records one run. Input during a sequence is ignored, so cutscenes are fine, but gameplay with live input cannot be baked as presentation.
- **Lossy caches.** A lossy cache (`floatBits`) is for presentation only. It is not exact between key frames, and the game never plays it.
- **Smoke grids.** Scrubbing with `SimulationCachePlayer` uses binary16 smoke and fire fields, so stepping directly from a scrubbed frame can differ from a continuous Float32 run. In-game playback checks the exact starting grids and advances just smoke and particles from their live buffers using the cached poses. This costs a smoke and particle update on each active tick. The game can resume at full precision even if the file ends early, a later frame is damaged, or playback is disabled. The trailing Float32 `SMCK` checkpoint still serves bake resumption and extension.
- **Restore cost.** Restoring a frame re-validates and reinstalls the whole scene state. For small scenes this costs about as much as a tick. The saving is in heavy solvers, such as liquids, fabric and the volume ocean, and in not stepping to the first frame.
- **Sub-tick sampling.** Animatics and contact sheets hold whole ticks. `frameRange` applies to sequence and shot renders, not to edits.
- **HUD.** The movie HUD draws whole ticks, so it is refused with sub-tick renders and cached sequence renders.
- **Timed movies.** These step a separate copy of the clip on the 60 Hz clock for the soundtrack. A timed edit's soundtrack steps every clip from its sequence's start, with or without caches, so the sound is the same either way.
