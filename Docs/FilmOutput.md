# Film output

Render frame sequences and finishing-grade movies from a Meridian scene. A shot can be path traced, written as multi-layer OpenEXR with compositing passes, and encoded as ProRes or 10-bit HEVC with HDR colour tags. Every shot can be described as a JSON render job. The `meridian-metal` CLI runs these jobs, and an agent can submit them.

Every command below runs from the repository root after a release build:

```sh
swift build -c release
mm="$PWD/.build/release/meridian-metal"
m="$PWD/.build/release/meridian"
```

## Rendering a cut with movies

Use the named edit as the job source. [Movies and independent video tracks](Shots.md#movies-and-independent-video-tracks) shows how to import footage, trim the linked sound and stack the clips. This example writes ten frames of that cut using the software renderer. The render path also samples independently placed clips at fractional shutter times.

```json
{"items":[{"edit":"Interview","output":"Renders/interview.####.png","renderer":"software","fps":30,"width":320,"height":180,"frameRange":[1,10]}]}
```

Supply the loaded scene when rendering a live job. For a job on disk, add the scene path to the item. Choose a MOV or MP4 output and leave audio enabled for the linked mix. Save the movie alongside its project-relative reference before moving a project to another Mac.

## Path-traced shots

`--raytrace` uses the Metal path tracer, and `--cpu-trace` uses the portable CPU tracer. Both trace `--samples` paths per pixel for each 60 Hz pose (default 16) with `--bounces` indirect bounces (default 3). `--denoise` applies the Metal denoiser to each pose. For interactive progressive path tracing inside Studio's viewport and path-traced `previewAsset` captures, see [ModelingViews.md](ModelingViews.md#path-traced-viewport).

Surfaces that emit, from a colour or an emission map, and bright parts of an environment are sampled directly by both path tracers, so a lamp panel or a neon sign lights a shot without help from the sun. Film output is unbiased by default. The one biased option is `clamp` on a job item: the most luminance a path sample may add past its first blurry surface. Direct light, and anything seen directly or in a sharp mirror, is kept whole; bounced light beyond a diffuse or rough surface is limited to that value. It takes out the bright single pixels of caustics, such as a sun reflected by chrome onto a floor, and the light they carry with them. Leave it out unless a shot needs it, and then set it well above the scene's ordinary indirect light, for example 4 to 10 for a scene exposed around 1.

Accumulation restarts on every pose. Each pose is seeded from its simulation tick (`seed = tick + 1`). As a result, noise does not repeat between frames, and re-rendering a frame reproduces it bit for bit.

### Temporal denoise for animation

Choose **Temporal denoise** in Studio's Render panel or set a job item's
`temporalDenoise` from 0 (off, also the default for older jobs) to 1. Try
0.5 on the review movie before increasing the strength. For example, save
this job beside the project and pass its path to `meridian-metal --job`.

```json
{"items":[{"scene":"Examples/stormwatch.scene.json","output":"renders/review.####.png",
           "renderer":"cpuPath","samples":8,"ticks":12,"width":320,"height":180,
           "fps":30,"temporalDenoise":1,"passes":["depth","motion","object"]}]}
```

The CPU and Metal path tracers filter the scene-linear beauty before grading.
On Metal, `denoise` can smooth each pose first. Adaptive filtering uses the
samples actually traced at each pixel. Pass files keep their own values and
motion interval. EXR beauty rejects temporal filtering. Use PNG or a movie
for review and a separate EXR job for the independent master.

For a sequence or shot, each output frame can borrow from the preceding
**unblended** exposure. A range or resumed gap retraces just that exposure
with its original seed, without publishing it. A new job, a new `startTick`,
a shot boundary or a keyed cut starts cold. Keep `startTick` fixed and use
`frameRange` when matching a longer render. Never read history from a
display-transformed file. Use `"shot":"*"` for edit shots. Whole edits,
animatics, contact sheets and movie HUDs cannot use this mode. Specify
`shutterSamples` for an open shutter. The middle time sample supplies motion
guides for the integrated exposure, so large blur can limit reuse.

The motion pass tracks the same triangle across camera moves and deformation.
An extra primary-visibility trace supplies surface guides. Uncovered pixels,
inconsistent depths or normals, mixed cutout coverage, transparent surfaces,
sky and large lighting changes keep the current pose. The blend clips the
old estimate to the current 3×3 neighborhood. Compare the report's
`temporal.reusedPixels`, `rejectedPixels` and `clippedPixels` across adjacent
poses. `resets` includes the cold first frame. `warmupFrames` counts hidden
predecessors, which add to `renderedPoses`. `historyBytes` counts one
packed pixel buffer (20 bytes per internal pixel, about 40 MiB at 1080p).
During filtering the next buffer, current and output beauty, draw data and
ray acceleration structures also need memory. Jobs above 4,096 × 2,160
internal pixels in total require a smaller scale or independent frames.

### Deterministic adaptive sampling

Both `RayRenderer` and `MetalRayRenderer` support optional per-pixel adaptive sampling via `noiseThreshold` (finite float in `0.0001...1.0`) and `minSamples` (integer in `1...samples`, defaulting to `min(samples, 16)`). When `noiseThreshold` is omitted or `nil`, both tracers allocate no extra buffers, skip all convergence checks, and trace the full `samples` budget on every pixel.

When active, each pixel tracks an online Welford luminance mean and variance (`M2`). Once a pixel reaches `max(2, minSamples)`, convergence is checked at `max(2, minSamples)` and every 4 samples thereafter:

- `variance = M2 / (count - 1)`
- `stdErr = sqrt(variance / count)`
- `scale = max(mean, 0.01)` (the `0.01` luminance floor lets pure-black pixels halt cleanly)
- A pixel halts when `stdErr / scale <= noiseThreshold`.

Because sample ordinals and convergence checkpoints depend only on pixel index, seed, and sample count, identical input and thread count produce identical bytes. The agent `render` and `previewAsset` responses include `averageSamples` and `convergedFraction` when adaptive sampling is active (omitted when `nil`). Setting `minSamples` without `noiseThreshold`, passing values outside range, or passing either on a raster renderer is rejected with a clear error.

Measured on Apple M5 Ultra (macOS 27.4, release build, warmed pipelines):

- Adaptive sampling (`256x192`, 64 spp, 2 bounces, 1 area light, 2 cubes + floor + sky): `11.0 ms` full vs `6.2 ms` with `noiseThreshold: 0.015`, `minSamples: 4` (average `45.5 spp`, `33.4%` converged, 1.77x faster).
- Expanded AOVs (`192x144`, 16 spp, 2 bounces): `3.5 ms` with no expanded AOVs vs `4.8 ms` writing all 8 expanded AOVs plus beauty-aligned `emission` (including per-sample AO rays and readback).

### Exact picture rates

Use the same clock on the edit and the render. For example, choose `30000/1001` in Studio, pass `--fps 30000/1001` to meridian-metal or set these JSON fields on the edit, exportEdit, renderMovie or render job item.

```json
{"items":[{"edit":"Interview","output":"Renders/interview.mov","fps":30000,"fpsDenominator":1001,"frameRange":[3,9]}]}
```

The range includes frames 3 through 9, numbered from 1. The movie starts at zero, lasts exactly `7 × 1001 / 30000` seconds and uses stereo samples `3203..<14414` of the original 48 kHz mix. Adjacent exports share a boundary. Each boundary rounds once from its absolute frame index. The final picture of a frame-aligned cut holds to the exact frame end, with silence beyond the last simulation buffer if the edge falls just past it. Tick-limited gameplay keeps its requested tick duration.

Swift callers can set `edit.pictureRate` or `item.pictureRate` to `PictureRate(30_000, denominator: 1001)`. `PictureRate.timestamp(n)` is in units of 1/numerator second and `sample(n)` is the absolute 48 kHz sample boundary. `EditConform` and the native movie writers accept `fps:` and `fpsDenominator:`. Simulation and authored tick positions stay at 60 Hz. Integer scenes and jobs still omit the denominator.

With a nonzero `--shutter`, each output frame averages the real simulation poses inside the shutter window. No in-between poses are invented. A 180° shutter at 24 fps averages two or three 60 Hz poses per frame.

With `--shutter-samples N`, frames instead open at their exact times (2.5 ticks apart at 24 fps), and each frame integrates N stratified time samples between ticks. Any shutter angle from 0 to 360° then works, and the path tracers split `--samples` across the time samples. `--cache` renders from a baked simulation cache instead of stepping. See [SimulationCache.md](SimulationCache.md).

```sh
"$mm" --scene Examples/stormwatch.scene.json --raytrace --samples 16 \
  --movie /tmp/storm.mov --codec prores422HQ --transform filmicRec709 \
  --size 1920x1080 --fps 24 --duration 4 --shutter 180
```

## Image sequences

`--frames` takes a path with a single run of one to eight `#` characters. The run is replaced by the zero-padded frame number, starting at 1. The extension chooses the format:

| Extension | Contents |
| --- | --- |
| `.exr` | Scene-linear Rec.709 RGB as 16-bit half float (32-bit on request), untouched by exposure or tone mapping. Passes go into the same file as extra layers. |
| `.png` | 8-bit display-referred image using `filmic` (sRGB) or `filmicRec709`. Each pass is also written as its own EXR. |

```sh
"$mm" --scene Examples/stormwatch.scene.json --raytrace --samples 32 \
  --frames /tmp/storm/beauty.####.exr --passes depth,normal,albedo,emission,motion,object \
  --size 1920x1080 --fps 24 --duration 2 --shutter 180
```

### Resuming a sequence

Meridian checks the contents of external LUTs and EXR images used by the active compositor graph, including grades on independent picture tracks. Replacing an image at the same path invalidates the affected render. Disconnected draft nodes do not require files.

Keep the hidden `.meridian-resume` directory beside the numbered PNGs or EXRs. It holds one JSON receipt per frame. A retry skips a frame only when its job settings, renderer, starting scene, referenced assets, grades, simulation caches and frame index match and the beauty and every requested pass still match their recorded SHA-256 hashes. Rendering a subset with the same sampling schedule or changing the job label leaves matching frames reusable. The simulation still steps through skipped frames.

Changing the camera, lighting, size, pass list or encoding causes Meridian to render its own stale frames again. A missing or truncated pass makes the whole frame due. Meridian stages the complete frame set, saves the receipt atomically and renames each output into place. If installation stops between files, a retry checks the old and new hashes before repairing the set. It leaves sidecars no longer requested alone.

An existing file without a readable receipt, including output from an older release, or a file replaced by another tool stops the job before rendering. Choose a new pattern or explicitly set `overwrite: true` to replace the requested files. With `resume: false`, any existing output stops the job unless overwrite is enabled. Movies and contact sheets keep their separate single-file replacement rules.

In a fresh workspace, create a project and submit these jobs in order. The second render skips the matching frame. The last writes a 64x32 image to the same path.

```jsonl
{"op":"createProject","path":"ResumeDemo","remember":false}
{"op":"renderJob","job":{"items":[{"output":"Renders/resume.####.png","renderer":"software","width":32,"height":16,"ticks":2}]}}
{"op":"renderJob","job":{"items":[{"output":"Renders/resume.####.png","renderer":"software","width":32,"height":16,"ticks":2,"resume":true}]}}
{"op":"renderJob","job":{"items":[{"output":"Renders/resume.####.png","renderer":"software","width":64,"height":32,"ticks":2}]}}
```

### Studio queue recovery

Studio saves its queue in `~/Library/Application Support/Meridian Studio/Render Queue`. Jobs retain the scene as queued, including unsaved document edits, sculpts and temporary project assets. Keep saved project files and referenced LUTs available. Studio checks their content before retrying a restored job and reports a failure if the required files are missing or changed.

After a restart, running and waiting jobs appear as **Interrupted**. Use the retry arrow on an individual row to continue from the queued scene. Nothing starts automatically. The original resume and overwrite settings still apply. Removing a row or clearing finished entries also removes the associated queue snapshots. Rendered files and receipts stay in the output folder.

### EXR layout

By default the files are OpenEXR 2 scanline images with HALF and FLOAT channels and `lineOrder` increasing Y. The default compression is ZIP (16 lines per block). PIZ (32 lines per block), ZIPS (one line), RLE and uncompressed files are also available. A block is stored uncompressed when compressing it would not make it smaller, as OpenEXR does. Nuke, Resolve, Blender and `exrinfo` read these files directly. [Pixel types and compression](#pixel-types-and-compression) covers the choices.

| Channels | Pass | Meaning |
| --- | --- | --- |
| `R` `G` `B` | beauty | Scene-linear Rec.709 radiance |
| `Z` | `depth` | Distance along the camera axis in metres. Background is `1e10`. |
| `N.X` `N.Y` `N.Z` | `normal` | World-space unit shading normal. Background is 0. |
| `albedo.R` `.G` `.B` | `albedo` | Base colour after textures |
| `emission.R` `.G` `.B` | `emission` | Emitted radiance: the emission colour times its map and strength |
| `motion.u` `motion.v` | `motion` | Screen-space motion in output pixels, defined below |
| `CryptoObject00.RGBA`, `CryptoObject01.RGBA` | `object` | Cryptomatte object IDs with coverage, four ranks |
| `P.X` `P.Y` `P.Z` | `position` | World-space primary hit position in metres (nearest for sampled passes, otherwise centre or traced sample 0). Background is 0. |
| `UV.u` `UV.v` | `uv` | Primary hit texture coordinates (nearest for sampled passes, otherwise centre or traced sample 0). Background is 0. |
| `ao` | `ao` | Cosine-weighted ambient occlusion visibility in `0...1` (radius 1.0 m). Sky is 1. |
| `mist` | `mist` | Distance mist factor in `0...1`: `1 - exp(-fogDensity * dist)` when fog is active, else `(z - near) / max(1e-4, far - near)`. Sky is 1. |
| `shadow` | `shadow` | Direct-light visibility ratio `shadowedLuma / unshadowedLuma` in `0...1`. Sky and unlit surfaces are 1. |
| `diffuse.R` `.G` `.B` | `diffuse` | Primary-hit direct diffuse scene-linear radiance |
| `specular.R` `.G` `.B` | `specular` | Primary-hit direct specular scene-linear radiance (`direct - diffuse`) |
| `indirect.R` `.G` `.B` | `indirect` | Remaining scene-linear radiance (`max(0, beauty - diffuse - specular - emission)`), including bounced light and sky |

At `scale: 1`, `cpuPath` and `metalPath` evaluate lighting alongside beauty at every exposed pose, including timed and cached shots. They use the same seed, time weighting and sample budget as beauty. With all four components requested, their sum reconstructs the ungraded, unfiltered beauty on opaque, unclamped scenes to floating-point precision. This lighting includes the camera-side response of glass even when a matte selects through glass. Raster and scaled output use CPU estimates of direct lighting, visibility and ambient irradiance. Their components need not sum to beauty.

Geometry and object channels use a portable CPU visibility trace at output resolution. Unrequested channels allocate no buffers.

- **Motion** is the current position minus the previous position, in pixels. `u` points right and `v` points up. It is measured from the previous 60 Hz pose to the current one, not across the shutter, so multiply by the number of ticks in your shutter if your vector blur tool expects whole-frame motion. Items rendered at exact times (`cache`, `subTick`, `shutterSamples` or `frameRange`) measure it over one exact frame interval instead, from the frame before to this frame's opening time. A surface point is followed on its own object, matched by entity and draw, so animated objects carry their own motion. A point on an object that did not exist on the previous tick uses the camera motion alone. Sky pixels move with camera rotation only. `v` points up, the opposite of the image's row order, so negate it for tools that expect y-down vectors.
- **Cryptomatte** follows the 1.2 specification. Each entity name is hashed with MurmurHash3 (x86, 32-bit, seed 0), and the exponent is clamped so the ID is a normal float. Coverage is supersampled `matteSamples²` times per pixel (default 3, giving 9 samples). The header carries `cryptomatte/3ae39a5/name` = `CryptoObject`, the `hash`, the `conversion` and a JSON `manifest` that maps every entity name to its hex ID. The Cryptomatte gizmo in Nuke, Fusion or Blender lists the entities by name.

### Sampled passes

The default `passPolicy` is `surface`. Data passes use one centre pinhole ray at shutter open, and the object matte uses a 3×3 grid. Both skip alpha-test holes, respect near/far and the camera's below-water clip, and assign glass to the front interface. Set `--pass-samples N` (job field `passSamples`, 1...256) to sample the pixel footprint, thin lens and shutter while keeping that ownership.

```sh
"$mm" --scene Examples/stormwatch.scene.json --raytrace --samples 16 \
  --frames /tmp/storm/beauty.####.exr --passes depth,normal,albedo,motion,object --pass-policy visible --pass-samples 16 \
  --size 1920x1080 --fps 24 --duration 2 --shutter 180
```

- **Pixel footprint and lens.** Sample `s` of a pixel takes the CPU path tracer's sub-pixel offset and lens point for that pixel, sample and frame seed. With `cpuPath`, `scale` 1 and `passSamples` equal to `samples`, the pass rays are the beauty's primary rays exactly; a test counts them against a traced image. The Metal path tracer and the raster renderers draw their own samples of the same pixel area and the same thin lens, so the passes match them statistically rather than ray for ray.
- **Shutter.** Passes are added once for every pose the beauty exposes, with the pose's seed and weight. A stepped frame adds each 60 Hz pose in its shutter window with `N` rays. A `shutterSamples` frame adds each time sample and splits `N` across them, as the path tracers split `samples`.
- **Filters.** Each pass has the filter its data needs:

| Pass | Filter |
| --- | --- |
| `albedo`, `emission` | Average of all samples. A sample that misses everything adds zero, so an edge against the sky is premultiplied by coverage. |
| `depth`, `normal`, `motion`, `position`, `uv` | The value at the one sample nearest the camera, over all poses. Each is a real surface point, never a blend of two surfaces, and the five agree with one another. A pixel no sample hits keeps the background values. |
| `object` | Cryptomatte coverage is the weighted share of samples that hit each entity. `matteSamples` does not apply. Up to eight entities are tracked per pixel before ranking. |

- **Motion** is still the motion of one interval: one 60 Hz tick for stepped frames, one frame interval for timed frames. A sample later in the shutter is measured from the same earlier pose and scaled to that interval. It is the difference of the point's pinhole projections, so defocus does not add to it.

### Selecting a subject through glass

Use `"passPolicy":"visible"` for the subject behind glass, mapped opacity or a smooth transmitting surface. The default is **9 rays**. Use `passSamples` to change the budget. Fractional opacity and transmission select an owner per ray. Glass uses the thin-pane renderer's 6 mm displacement. Water and solid transmission bend the ray using the oriented surface normal and index of refraction. Thin-walled transmission continues straight. Total internal reflection selects the interface. These are ownership rules. They do not reconstruct reflections, frosted or nested media, absorption, or scattered volumes. A ray that skips more than 32 interfaces resolves to background.

The closest selected point supplies axial depth, normal, world position, UV and motion together. Motion follows that object's pinhole projection. Moving optics alone do not generate refractive optical flow. Colours and primary light estimates average the sampled hits. The path tracer's own lighting and paired emission still describe the actual beauty.

```json
{"items":[{"output":"frames/shot.####.exr","renderer":"cpuPath","width":64,"height":48,"ticks":3,"fps":30,"shutter":180,"shutterSamples":2,"samples":8,"passPolicy":"visible","passSamples":8,"passes":["object","depth","normal","position","motion","diffuse","specular","indirect","emission"]}]}
```

Job fields override the corresponding grade defaults. A grade may specify `passPolicy` and `passSamples` for object/depth masks without exporting channels. Omit `matteSamples` when using sampled guides. A stepped pose uses the full requested budget. A timed exposure with `k` actual strata uses `max(1, floor(N/k))` rays at each time. Five requested rays over two strata produce four. The report lists the resolved policy and requested budget.

Frame EXR string attributes under `meridian/` record `passPolicy`, `passFilter`, `passTiming`, `passShutter`, `passShutterCurve`, `passPoses` and the actual total `passSamples` for sampled guides or `matteGrid` for grid mattes. `tracedPasses` identifies integrator channels. `lighting` distinguishes `beauty` from `primary-estimate`. Integrator channels use beauty's time and pixel samples. Adaptive beauty can stop early per pixel independently of the guide budget.

### Pixel types and compression

Each channel is stored as 16-bit half float or 32-bit float. With nothing set, the choice follows what the channel holds:

| Channels | Stored as | Why |
| --- | --- | --- |
| `R` `G` `B`, `albedo.*`, `emission.*`, `N.*`, `ao`, `mist`, `shadow`, `diffuse.*`, `specular.*`, `indirect.*` | half | Colour, scalar visibility, and unit vectors need about three significant digits, which a half holds (relative error at most 1/2048) up to 65504. |
| `Z`, `motion.u` `motion.v`, `P.X` `P.Y` `P.Z`, `UV.u` `UV.v` | float | The background depth of `1e10` does not fit a half, and half loses precision for sub-pixel motion, large world positions, and tiled UVs. |
| `CryptoObject*` | float, always | A Cryptomatte ID is a bit pattern, not a number. |

`pixelType` in a job, or `--exr-type`, overrides the rule for every channel except Cryptomatte: `float` stores them all as 32-bit float, which reproduces the files earlier versions wrote byte for byte, and `half` stores them all as half. A value is rounded to the nearest half, ties to even. A value past the largest half is stored as ±65504 instead of infinity, so one hot pixel stays a number a compositor can use; under `half`, that is also what happens to the background depth.

`compression` in a job, or `--exr-compression`, takes `none`, `rle`, `zips`, `zip` (default) or `piz`. All five are lossless. PIZ is OpenEXR's wavelet and Huffman codec, written here in portable Swift, so it is available on platforms without zlib. It does best on grainy half-float colour and worst on float data. Stormwatch's shot `mane` at 960×540, path traced with 16 samples:

| Frame | `none` | `rle` | `zip` | `piz` |
| --- | --- | --- | --- | --- |
| Beauty only, default types (half) | 3.12 MB | 3.06 MB | 2.31 MB | 2.27 MB |
| Beauty only, `pixelType` `float` | 6.23 MB | | 6.05 MB | 6.03 MB |
| Six passes, default types (12 half and 11 float channels) | 35.3 MB | 16.8 MB | 12.5 MB | 14.0 MB |
| Six passes, `pixelType` `float` | 47.7 MB | | 21.9 MB | 21.7 MB |
| Six passes, `pixelType` `half` | | | | 10.5 MB |

Writing the 23-channel frame takes about 0.3 s longer with ZIP or PIZ than uncompressed.

```sh
"$mm" --scene Examples/stormwatch.scene.json --raytrace --samples 32 \
  --frames /tmp/storm/beauty.####.exr --exr-compression piz --exr-type half \
  --size 1920x1080 --fps 24 --duration 2
```

The reader used for resuming and for tests reads everything the writer writes: half and float channels under all five flat codecs. `EXRHalfPizTests` round-trips files through OpenEXR's own library when its `exrmetrics` tool is installed (checked with OpenEXR 3.5.2): the library decodes Meridian's PIZ, ZIP and RLE files to the exact values written, and Meridian decodes the PIZ and ZIP files the library writes. ffmpeg 9.0.2 decodes the ZIP files and the all-half PIZ files, but fails on PIZ files that hold float depth or motion, including OpenEXR's own writes of the same image; use ZIP, or `pixelType` `half`, for frames that go through ffmpeg.

### Tiled and multipart frames

Choose **EXR layout** in Studio's render form, pass `--exr-layout` to `meridian-metal --frames`, or set `exrLayout` in a render job.

| Layout | Beauty and passes |
| --- | --- |
| `scanline` (default) | One image with named channels |
| `tiled` | One image with 64×64 tiles clipped at the edges |
| `multipart` | A scanline part named `beauty`, then one named part per requested pass |
| `tiledMultipart` | The same parts, each stored as 64×64 tiles |

Multipart needs a pass beside beauty. Channels keep their full names. The `object` part carries the Cryptomatte manifest and FLOAT IDs. Additional `passFiles` are single flat images with the same tiling choice. Use a new output pattern or overwrite when changing layout on a completed shot.

```sh
"$m" call renderJob '{"job":{"items":[{"output":"Renders/layers.####.exr","renderer":"software","ticks":2,"width":80,"height":48,"passes":["depth","normal","object"],"exrLayout":"tiledMultipart"}]}}' --project Examples/Sluice
```

Run both layouts and a small deep export with `"$m" run Examples/EXRInterchange.jsonl --project Examples/Sluice`.

### Deep samples

The renderers produce one resolved colour and one set of passes per pixel. A depth pass is a flat channel. A deep file holds a separate list of samples at each pixel, so zero samples and multiple samples have distinct representations. For authored data use `writeDeepEXR` from the agent, MCP or CLI. This example leaves the first pixel empty and puts two depth and alpha samples in the second.

```sh
"$m" call writeDeepEXR '{"path":"Renders/volume.exr","width":2,"height":1,"sampleCounts":[0,2],"channels":{"Z":[2,7],"A":[0.5,0.25]},"half":["A"],"tiled":true}' --project Examples/Sluice
```

The command writes uncompressed deep scanlines unless `tiled` is true. Supply one nonnegative count per pixel, left to right and then top to bottom. Each plane must contain exactly the sum of those counts, in the same pixel and sample order. Values remain in their supplied order. Include `Z`, `A`, `ZBack`, or layer-prefixed channels as your compositor needs. Use the Swift API for large images and for mixing deep and flat parts.

```swift
let volume = try EXRPart(width: 2, height: 1, sampleCounts: [0, 2],
                         channels: ["Z": [2, 7], "A": [0.5, 0.25]], half: ["A"],
                         name: "volume", compression: .rle)
var beauty = ImageLayers(width: 2, height: 1)
beauty.set("Y", [0, 0.25])
try OpenEXR.write([EXRPart(beauty, name: "beauty", tiles: EXRTileSize()), volume], to: url)
let parts = try OpenEXR.read(Data(contentsOf: url))
let flat = try parts[0].imageLayers()
let counts = parts[1].sampleCounts  // [0, 2]
let depths = parts[1].channels["Z"]  // [2, 7]
```

`OpenEXR.read` returns parts in header order, each with its name, tile size, codec, string attributes, HALF names and channel planes. Pass the parts back to `OpenEXR.write` to retain the layout. Deep scanlines and tiles support `none`, `rle` and `zips` (requires zlib). Flat `ImageLayers(exr:)`, texture loading and compositing accept a single flat scanline or tiled part. They reject deep and multipart input. Select a flat part explicitly with `imageLayers()` or composite deep data outside Meridian.

### PNG with passes

A PNG sequence with passes writes each pass to its own EXR beside the frame, for example `beauty.depth.0001.exr` next to `beauty.0001.png`. The pass name goes before the number so the files sort into separate sequences. For EXR sequences, add `"passFiles": true` to a job item to get the same separate files as well as the multi-layer frame.

## Movies and colour

| `--codec` | Container | Bit depth | Transforms |
| --- | --- | --- | --- |
| `h264` (default) | .mp4 or .mov | 8-bit 4:2:0 | `filmic`, `filmicRec709` |
| `hevc10` | .mp4 or .mov | 10-bit 4:2:0 Main10 | all except `linear` |
| `prores422HQ` | .mov | 10-bit 4:2:2 | all except `linear` |
| `prores4444` | .mov | 12-bit 4:4:4 | all except `linear` |

The display transform is chosen explicitly with `--transform`. It is applied after exposure.

| `--transform` | Tags (primaries / transfer / matrix) | Mapping |
| --- | --- | --- |
| `filmic` (default) | Rec.709 / sRGB / Rec.709 | ACES-fit filmic curve with the sRGB curve; the same bytes as PNG captures |
| `filmicRec709` | Rec.709 / BT.709 / Rec.709 | Filmic curve with a pure 2.4 gamma for broadcast-style grading |
| `pq` | Rec.2020 / SMPTE ST 2084 / Rec.2020 | Scene value 1.0 maps to 203 cd/m² (BT.2408 reference white). Highlights above 600 cd/m² roll off smoothly to a 1,000 cd/m² peak. |
| `hlg` | Rec.2020 / ARIB STD-B67 / Rec.2020 | Scene value 1.0 maps to an HLG signal of 0.75 (BT.2408), with a soft shoulder before the signal limit |
| `linear` | none | EXR only: scene-linear data, never display-mapped |

```sh
"$mm" --scene Examples/stormwatch.scene.json --raytrace --samples 16 \
  --movie /tmp/storm-pq.mp4 --codec hevc10 --transform pq --size 1920x1080 --fps 24 --duration 4 --shutter 180
ffprobe -v error -show_entries stream=codec_name,profile,pix_fmt,color_primaries,color_transfer,color_space /tmp/storm-pq.mp4
```

`--hud` burns in captions. It is only allowed with SDR transforms. A still from the agent's `render` with `hud` shows captions and objectives without the skip prompt.

### HDR metadata

A `pq` or `hlg` movie can state the display it was graded on and how bright its pictures get. Every field is optional. Without them the file carries only the colour tags above and players assume their own defaults.

| Job field | Flag | Meaning |
| --- | --- | --- |
| `masteringPrimaries` | `--mastering GAMUT:BLACK:PEAK` | Gamut of the mastering display: `rec709`, `p3D65` or `rec2020`, each with a D65 white point |
| `masteringChromaticities` | none | Instead of a named gamut: CIE xy of red, green, blue and white, eight numbers from 0 to 1 |
| `masteringLuminance` | the same flag | `[black, peak]` of that display in cd/m², with 0 ≤ black < peak ≤ 10000 |
| `maxCLL`, `maxFALL` | `--light-level MAXCLL:MAXFALL` | Stated content light levels in cd/m², 1...65535, MaxFALL no greater than MaxCLL |
| `measureLightLevel` | `--light-level measure` | Measure both from the frames instead. The item report states them as `maxCLL` and `maxFALL`, and the one-line summary prints them. |

```sh
"$mm" --scene Examples/stormwatch.scene.json --movie /tmp/storm-pq.mov --codec prores422HQ --transform pq \
  --mastering p3D65:0.005:1000 --light-level measure --fps 24 --duration 4
ffprobe -v error -select_streams v:0 -show_entries stream_side_data /tmp/storm-pq.mov
```

MaxCLL is the brightest single colour component of any pixel in the movie. MaxFALL is the highest frame average of each pixel's brightest component (CTA-861.3). Both are rounded up. They are measured on the 16-bit codes handed to the encoder, after exposure and the display transform, so they describe the master and not what a lossy codec makes of it: decoding the movie and measuring again gives the same MaxFALL within a few cd/m², while single pixels of a chroma-subsampled decode can land well above MaxCLL. PQ is an absolute signal. HLG is relative, so its levels are those of BT.2100's reference display: a 1,000 cd/m² peak with a system gamma of 1.2. Both transforms roll highlights off to 1,000 cd/m², so a measured MaxCLL never exceeds 1000, and a 1,000 cd/m² mastering peak describes what the transform produces.

Which movies carry what:

| Codec | Container | `pq` | `hlg` | SDR transforms |
| --- | --- | --- | --- | --- |
| `h264` | .mp4, .mov | not available | not available | rejected |
| `hevc10` | .mp4, .mov | mastering display, light levels | mastering display, light levels | rejected |
| `prores422HQ` | .mov | mastering display, light levels | mastering display, light levels | rejected |
| `prores4444` | .mov | mastering display, light levels | mastering display, light levels | rejected |

The fields work the same for sequence, shot, edit and timed (`shutterSamples`) movies, with or without a soundtrack. They are rejected for image sequences, for SDR transforms and when `transform` is left to its default. A display needs both its gamut and its luminance, the two light levels come together, and `measureLightLevel` excludes stated levels. They are fields of a `renderJob` item; `renderMovie` does not take them.

The metadata lives in the video track's sample description (the `mdcv` and `clli` entries that AVFoundation, QuickTime Player and ffprobe read), for every codec above. On macOS 27 with Apple silicon the HEVC encoder writes no mastering-display or light-level SEI messages into the bitstream itself, so a tool that extracts the bare HEVC stream loses them. VideoToolbox also marks every HLG HEVC movie as Dolby Vision profile 8.4, with or without these fields. Stated values are given to the encoder (`kVTCompressionPropertyKey_MasteringDisplayColorVolume` and `kVTCompressionPropertyKey_ContentLightLevelInfo`). Measured levels are known only after the last frame, so the finished file's header is rewritten once, without touching the encoded pictures, before the movie appears at its output path.

## Render jobs

A render job is a JSON object holding an ordered list of `items`, at most 256. Each item is a single shot. `output` is the only required field. The job is validated as a whole before anything renders, and an unknown or misspelt field is rejected. Relative paths are resolved from the folder that holds the job file. When an agent submits a job, they are resolved from the project root.

```json
{
  "items": [
    {
      "name": "storm beauty",
      "scene": "Examples/stormwatch.scene.json",
      "output": "renders/storm/beauty.####.exr",
      "renderer": "metalPath", "samples": 64, "bounces": 4, "denoise": true,
      "width": 1920, "height": 1080, "fps": 24, "shutter": 180, "ticks": 240,
      "passes": ["depth", "normal", "motion", "object"], "compression": "zip"
    },
    {
      "name": "storm review",
      "scene": "Examples/stormwatch.scene.json",
      "output": "renders/storm/review.mov",
      "renderer": "metalPath", "samples": 16,
      "codec": "prores422HQ", "transform": "filmicRec709",
      "width": 1920, "height": 1080, "fps": 24, "shutter": 180, "ticks": 240, "overwrite": true
    }
  ]
}
```

```sh
"$mm" --job storm.job.json   # saved at the repository root
```

Progress is printed as one JSON line per frame, for example `{"progress":{"item":0,"frame":3,"frames":96,"written":true,"seconds":0.41,...}}`. The last line is `{"report":{"items":[...]}}`, which gives each item's frames written and skipped, the integrated frames, the samples, and seconds per frame. If any item fails, the runner exits with a non-zero status after printing the error.

| Field | Default | Notes |
| --- | --- | --- |
| `output` | required | Sequence pattern (`.exr`/`.png`) or movie (`.mp4`/`.mov`) |
| `name` | output | Label used in progress lines |
| `scene` | live scene (agent) | Scene file, project folder or manifest |
| `sequence`, `startTick`, `ticks` | full scene | Cutscene to play; ticks to skip before the first frame; clip length in 60 Hz ticks |
| `width`, `height`, `scale`, `exposure` | 1920, 1080, 1, 0 | Movie sizes must be even. `exposure` does not affect `linear` EXR. |
| `fps`, `fpsDenominator` | 30, 1 | Whole rates 24, 25, 30, 50, 60. For exact fractional rates use numerator 24000, 30000 or 60000 with denominator 1001. An expanded edit job inherits the edit's explicit rate unless overridden. |
| `shutter` | 0 | Sharp at zero. Without `shutterSamples`, an exposure must cover at least one 60 Hz tick (minimum angle = 6 × the exact picture rate). |
| `renderer` | `metal` | `metal` (raster), `software`, `metalPath`, `cpuPath` |
| `transport` | `standard` | `offline` requires `cpuPath`. It enables [nested dielectrics, guided caustics and subsurface boundary transport](Materials.md#offline-transport-for-a-window-shot). |
| `samples`, `bounces`, `denoise` | 64, 3, false | Path renderers only; `denoise` is for `metalPath` only |
| `clamp` | none | Path renderers only. Cap on the bounced light a sample adds past its first blurry surface, above 0. Biased; omit for the true image. |
| `noiseThreshold` | none | Path renderers only. Finite float in `0.0001...1.0` enabling deterministic adaptive sampling. |
| `minSamples` | `min(samples, 16)` | Path renderers only, requires `noiseThreshold`. Integer in `1...samples`. |
| `passes`, `passFiles`, `matteSamples` | none, false, 3 | Sequences only |
| `passPolicy` | `surface` | First alpha-tested interface, or `visible` through opacity and smooth refraction. A grade can supply the default. |
| `passSamples` | pinhole for `surface`, 9 for `visible` | 1...256 rays for pass or mask sampling. Mutually exclusive with `matteSamples`. |
| `codec`, `transform` | h264/filmic (movie), linear (EXR), filmic (PNG) | See above |
| `masteringPrimaries`, `masteringChromaticities`, `masteringLuminance`, `maxCLL`, `maxFALL`, `measureLightLevel` | none | HDR metadata for `pq` and `hlg` movies; see HDR metadata |
| `compression` | `zip` | EXR `none`, `rle`, `zips`, `zip` or `piz` |
| `exrLayout` | `scanline` | EXR frames only. `tiled`, `multipart` or `tiledMultipart` also available. Multipart requires at least one pass. |
| `pixelType` | per channel | `half` or `float` for every EXR channel but Cryptomatte. Omitted: half colour and normals, float depth and motion. |
| `firstFrame`, `resume`, `overwrite` | 1, true, false | `resume: false` fails if any frame exists, unless `overwrite` is set |
| `audio`, `hud` | true, false | Movies only. `hud` burns in the captions of sequence and edit movies on whole ticks, so it excludes `shutterSamples`, sub-tick `subTick` and, for sequences, `cache`. |
| `cache`, `bake` | none, false | Play a baked `.mcache` instead of stepping. `{sequence}` names one cache per sequence, and is required for edits. `bake` bakes or resumes it first. |
| `subTick` | `nearest` | `nearest`, `blend` or `velocity` between 60 Hz ticks, for sequences, shots and edits. `blend` is the default with `shutterSamples` above 1. |
| `shutterSamples`, `shutterCurve` | 1, `box` | Stratified time samples per frame (1…64), and `box`, `triangle` or `cosine` weighting. Any shutter from 0 to 360° then works. |
| `frameRange` | all | `[first, last]` frame numbers, for splitting a sequence or shot across processes |

`software` and `cpuPath` sequences also run in the portable core (`RenderSequence`) on Linux, Windows and Android. Metal renderers and movies need macOS.

## Agent operations

`renderJob` accepts a job inline as `job` or as a project-relative `path`. Every `output` and `scene` must stay inside the project. An item without a `scene` renders a copy of the live session, and the session itself is never advanced. Portable items run in-process. If any item needs Metal or a movie, the whole job runs through `meridian-metal --job` next to the CLI. A value of the wrong type is reported with its path and what was expected, such as `items[0].width: expected a whole number, found a string`.

```jsonl
{"op":"createProject","path":"FilmDemo"}
{"op":"reset","terrain":false}
{"op":"put","name":"floor","mesh":"cube","position":[0,-0.5,0],"scale":[12,1,12],"color":[0.45,0.45,0.45],"roughness":0.85}
{"op":"put","name":"ball","mesh":"cube","position":[0,0.5,0],"color":[0.8,0.2,0.15],"roughness":0.3}
{"op":"render","backend":"software","width":64,"height":48,"samples":32,"bounces":2,"noiseThreshold":0.02,"minSamples":4}
{"op":"renderJob","job":{"items":[{"output":"Renders/aov.####.exr","renderer":"cpuPath","width":64,"height":48,"samples":16,"bounces":2,"noiseThreshold":0.03,"minSamples":4,"ticks":2,"fps":30,"passes":["position","uv","ao","mist","shadow","diffuse","specular","indirect","emission"],"overwrite":true}]}}
```

```sh
"$m" call renderJob '{"job":{"items":[{"output":"Renders/shot.####.exr","renderer":"cpuPath","samples":8,"width":640,"height":360,"ticks":60,"fps":24,"shutter":180,"passes":["depth","motion","object"]}]}}' --project Examples/Sluice
```

`renderMovie` takes the same film options as a job item: `renderer` (`metal`, `metalPath`, `cpuPath`), `samples`, `bounces`, `denoise`, `codec` and `transform`. Invalid combinations, such as PQ in H.264, ProRes in .mp4, or `denoise` with `cpuPath`, are rejected before any rendering starts.

```sh
"$m" call renderMovie '{"path":"Renders/shot.mov","renderer":"metalPath","samples":16,"codec":"prores4444","transform":"hlg","fps":24,"shutter":180,"ticks":120}' --project Examples/Sluice
```

## Repeatability

A frame is a function of the scene, the sequence, the frame's time and the job's settings. Rendering it again gives the same bytes, with every renderer (`metal`, `software`, `metalPath` with or without `denoise`, `cpuPath`), with and without `shutterSamples`:

| The same frame, rendered… | PNG and EXR frames |
| --- | --- |
| again, in the same process or another one | identical bytes |
| by a debug build and by a release build | identical bytes |
| after a resume, or alone through `frameRange` or a later `startTick` | identical bytes |
| by stepping and from a lossless simulation cache | identical bytes |
| as an edit, stepped or from caches, on whole ticks or with `shutterSamples` | identical bytes |

Three things make this hold. They matter when changing the engine:

- **One rounding in every build.** The core calls sine, cosine and `pow` through `StableMath.swift`. An optimised build otherwise pairs `cosf(x)` and `sinf(x)` into one `sincos` call and rewrites some `pow` calls, each of which can round the last bit differently. That made generated foliage, transforms and simulation state differ between a debug and a release build.
- **Raster light without history.** The raster renderers' indirect light is refined from one built scene to the next in the game and the editor. An offline frame builds its scene with `Game.frameScene`, which traces that light from the frame's state alone. On Stormwatch at 640×360 a `metal` frame takes 39 ms instead of 15 ms.
- **A pin changes the view, not the simulation.** Staged cloth, garments and hair are placed at every shot boundary whether or not a shot is pinned, so a shot render, an edit's clip and a cache of the whole sequence hold the same state on every tick.

What is not promised:

- **Movie files.** Two encodes of the same frames differ in container metadata, such as creation times. The decoded pictures are identical; compare them with `ffmpeg -i a.mov -f framemd5 -`.
- **Another machine.** Bytes are only compared on one machine and one OS version. A different GPU, OS or C math library may round differently.
- **Lossy caches.** A cache baked with `floatBits` approximates the simulation between key frames, so frames from it differ from stepped frames.
- **A whole sequence against its shots.** A sequence item renders every tick with the item's own look. A shot item adds the shot's exposure and look, so its pixels differ from the sequence's by that grade and nothing else.
- **Interactive views.** The game window, the Studio viewport and single stills keep raster light history for speed.

`RenderRepeatTests` renders a small frame three times with each renderer, resumes it and renders it from a cache, and compares the bytes.

## Edit passes

A named edit can request the same channels as a shot. This example renders a complete cut, with its transitions, as a scene-linear OpenEXR sequence.

```json
{
  "items": [
    {
      "edit": "Cut A",
      "output": "renders/mix.####.exr",
      "renderer": "software",
      "width": 640, "height": 360, "fps": 30,
      "passes": ["object", "depth", "normal", "albedo"],
      "matteSamples": 3
    }
  ]
}
```

Each frame contains RGB and the requested channels. Set `passFiles` to true for additional per-pass EXRs. PNG sequences put passes in separate EXRs automatically. The report lists the saved passes. Data used only by a grade stays private. The master grade, titles and overlays affect beauty only.

- Every contributing camera is sampled at the same source time as its picture, including retiming, dissolve tails and all shutter poses. The shutter closes at cuts. The whole-tick renderer uses the overlap of each tick with the shutter. The sub-tick renderer gives each stratified sample equal weight. `passSamples` splits the ray budget over those poses with at least one ray per pose.
- Object coverage combines by entity ID. Cryptomatte keeps the four greatest accumulated coverages, breaking ties by unsigned ID. Repeated names across shots denote the same entity. The manifest includes names from both shots. During a fade to black coverage falls with the picture. A halfway dissolve between two solid objects gives each 0.5 coverage.
- Independent tracks position, scale and crop passes with the picture. Opacity and fades reduce the contribution of lower tracks at each covered pixel. Footage covers lower tracks even though it carries no simulated geometry. Motion vectors scale with the inset.
- Depth, normal, position, UV and motion keep the nearest visible surface at each pixel, with the first contribution winning ties. A single Z channel cannot encode two cameras. For independent surfaces use `"shot": "*"` and `{shot}` in the output. Motion uses the same clip’s previous pose, with zero motion for an incoming clip without history.
- Albedo, emission, lighting and scalar passes integrate with the picture weights. A fade leaves the missing share black. Shot display exposure adjusts PNG beauty and movies only. Auxiliary data stays in its original units. Master masks evaluate object and depth together per contribution, independently of the one surface selected for export.

## Limits

- The live mask shows the current pose. Sequence masks can integrate the whole shutter. Edited frame sequences support passes. Movies carry the composited image.
- Under `noiseThreshold`, Metal's spatial denoiser scales each variance estimate by the actual adaptive count at that tap. Offline EXR captures default to `denoise: false`.
- Without sampled geometry, unscaled path-traced `position` and `uv` use sample zero. With sampled geometry they use the nearest point alongside `depth` and `normal`.
- The EXR reader rejects UINT and subsampled channels, mipmaps, ripmaps and unsupported codecs, including DWA, B44 and PXR24. It supports full-resolution HALF and FLOAT channels, single-level tiles and UTF-8 string metadata. Decoded planes and deep counts share a 4 GiB limit per file. A single `--capture` to `.exr` is always uncompressed 32-bit float RGB.
- HDR metadata is static. Dynamic metadata (HDR10+, authored Dolby Vision) is not written, and light levels are measured before compression.
- `frameRange` applies to sequence and shot renders. Animatics and contact sheets hold whole ticks. An edit without `subTick` or `shutterSamples` steps whole ticks and uses caches only to start each clip.
