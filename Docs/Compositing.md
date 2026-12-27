# Compositing, color grading and AgX

Meridian includes a portable, deterministic scene-linear HDR compositor and two AgX display transforms (`agx` and `agxPunchy`). The same `CompositeStack` data and `Compositor.apply` engine function serve offline render jobs, single stills, agent operations and Meridian Studio's Look & Grade panel.

When no grade is set (or `enabled` is `false`) and `transform` is left at `filmic`, output bytes match prior versions bit for bit. All saved fields are optional and omitted when `nil`.

## Managed colour and plates

In Studio, open **Look & Grade** and choose **Working** on the scene, shot, clip or master. In Nodes, select an EXR image and set **Input** to the encoding of its actual RGB samples. Leave the viewport override at **Default** and Render at **Follow grade**. Save, then refresh Preview. For an EXR plate and rendered CG, a grade can be as small as

```json
{
  "workingSpace": "acescg",
  "transform": "agx",
  "graph": {
    "nodes": [
      {"id":"cg", "kind":"stack"},
      {"id":"sky", "kind":"image", "path":"Plates/sky.exr", "inputColor":"acescct"},
      {"id":"mix", "kind":"blend", "input":"cg", "foreground":"sky", "opacity":0.25}
    ],
    "output":"mix"
  }
}
```

1. Renderer beauty, decoded video, edit mixing and interchange use **linear Rec.709 D65**. The EXR image node defaults to that encoding. Set an explicit input only for samples still in source encoding. Decode occurs once, **before** resampling. Swift decoders can use `HDRFrame.decoded(from:into:)` on full-range RGB. For the main EXR beauty, `compositeFrame` accepts `inputColor` alongside `input`. It leaves auxiliary channels unchanged and rejects input overrides on live CG.
2. Input choices include `linearRec709`, `linearRec2020`, `linearP3D65`, `acescg`, `aces2065_1`, `acescct`, `acescc`, `logC3EI800` (AWG3), `sRGB`, `displayP3`, `rec709` (camera OETF), `gamma24`, `pq` and `hlg`. PQ maps 203 nits to scene 1, HLG maps 75% code to scene 1. Both expect normalized Rec.2020 RGB. Expand video range and reconstruct RGB upstream. A transfer inverse cannot undo a display look or recover clipped highlights.
3. Beauty, plates and RGB passes enter the linear `rec709` (default), `acescg`, `rec2020` or `p3D65` working space. AP0 → AP1 shares ACES white. AP1 ↔ D65 includes Bradford adaptation. A stack, graph layers and blends operate there, including working-space luminance, creative LUT domains and saturation. Masks, depth, positions, normals and other data bypass colour conversion. Negative and above-white RGB survive matrix conversion. Individual looks and LUT domains can clip. ACEScg is a working space. Meridian's Filmic fit, AgX and HDR views do not implement the complete ACES output transform.
4. A completed colour grade returns to linear Rec.709, so the next clip mix or master never inherits a baked view. An explicitly managed beauty EXR includes D65/Rec.709 `chromaticities`, `meridian:sceneSpace`, `meridian:workingSpace` and any pinned processor digests. Passes stay in their native units. Delivery exposure and display encoding apply once at the integer output. EXR omits both. The saved grade and the render dependency manifest identify the source plate, encoding and processor.

Preview and delivery use the same view selection rule below. Viewport overrides last for the session only. On an SDR screen the PQ/HLG preview shows encoded signal values, unsuitable for judging absolute display luminance. For delivery use an HDR-capable 10-bit codec without HUD. Incompatible inherited HDR or linear views use Filmic for SDR delivery. Invalid explicit job views are rejected. Studio Quick Export uses the scene's SDR view. Use the render queue for a shot, an edit or HDR. SDR PNG carries sRGB for AgX or gamma 2.4 and Rec.709 chromaticities for Filmic Rec.709. Default Filmic PNG keeps the historical bytes. HDR movies use Rec.2020 with PQ or HLG. Mastering primaries describe the grading monitor separately.

### Offline OpenColorIO import

Bake **one input-to-scene-linear** processor from your own known OCIO config into an Iridas/Resolve 3D `.cube`. Keep the file inside the workspace. Use a domain covering all expected RGB codes, including any negative or over-range codes. Meridian supports a single 2–65³ table, red fastest, tetrahedral interpolation, `DOMAIN_MIN/MAX` or `LUT_3D_INPUT_RANGE`. Values outside the domain clamp to the nearest face. A finite grid approximates the original processor. Check reference patches from your config, especially near black.

Select the plate and expand **Import OpenColorIO bake**. Enter the config name/version, the input and output names in that config and the actual **linear** output primaries. Import the cube to replace the built-in input decoder. The grade stores the workspace path, declarations and a canonical SHA-256 over the grid, domain and RGB samples. A missing or changed bake stops the active graph with a restore/reimport diagnostic. An inactive branch never opens the bake. Saved names document the user's bake, they cannot prove its source config.

The portable evaluator needs no OCIO library or runtime config. It cannot open a live `.ocio` file, select a display, execute a shaper or infer a processor from metadata. A camera IDT must output scene-linear RGB. Keep display-referred LUTs out of scene-linear grading. `OCIOBake.importing` pins a cube in Swift. `inspectLUT` supplies its canonical `sha256` when authoring a graph in JSON. Provide the image's `ocio` object **instead of** `inputColor`, with fields `path`, `config`, `input`, `output`, `outputSpace` and `digest`. `gradeReport` includes the stored processor, capabilities and resolved signal.

## View transforms

`DisplayTransform` converts exposed scene-linear Rec.709 radiance into an encoded signal:

| Transform | Primaries / transfer | Notes |
| --- | --- | --- |
| `filmic` (default) | Rec.709 / sRGB | ACES filmic fit; historical default for PNG and movies |
| `filmicRec709` | Rec.709 / BT.1886 (gamma 2.4) | Same filmic curve for broadcast Rec.709 |
| `agx` | Rec.709 / sRGB | Row-normalized Blender/AgX inset matrix, log2 shaper (-12.47393 to +4.026069 EV), 6th-order sigmoid, exact inverse outset, linearized from gamma 2.2 and re-encoded to sRGB. Neutral grays stay neutral (`|R - G|, |G - B| < 1e-4`), and bright saturated primaries roll smoothly toward white. |
| `agxPunchy` | Rec.709 / sRGB | `agx` with the punchy look (power 1.35, Rec.709 luminance saturation 1.4) applied in AgX log space before the outset matrix. |
| `pq` | Rec.2020 / ST 2084 | HDR; requires `hevc10`, `prores422HQ` or `prores4444` |
| `hlg` | Rec.2020 / ARIB STD-B67 | HDR; requires `hevc10`, `prores422HQ` or `prores4444` |
| `linear` | Rec.709 / linear | EXR only; scene-linear passthrough |

PNG outputs accept the four SDR transforms (`filmic`, `filmicRec709`, `agx`, `agxPunchy`). EXR outputs always store scene-linear values.

## Moving looks between projects

Keep compositor images (`.exr`) and 3D LUTs (`.cube`) at their saved relative paths under the project root, even when the scene is several folders deep. A standalone copy or unpacked game uses the directory containing the scene. Neither input needs a registration in the asset library.

* **Studio Save As** copies the scene and preset looks, shots, edit masters, clips and independent video tracks. It also carries available files for disabled layers, bypassed stacks and disconnected nodes. Missing draft files can stay offline. Missing enabled inputs and different destination files stop the transfer. Identical files can be reused.
* **Game packages** include enabled inputs for every stored look. Muted branches and disconnected drafts stay out of the resource list.
* **Studio's render queue** copies the selected shot's active inputs from a temporary project into its private snapshot. Saved projects keep their files in place. Retrying a job checks the selected media against its recorded contents. Frames and caches still go to the job's output and cache paths.

## Precedence

Grades can be stored on four levels (with `EditClip.grade` and master `Edit.grade` used in edits):

1. `RenderJobItem.grade` (job item override)
2. `EditClip.grade` (per-clip grade inside an edit, applied before linear-HDR blending during dissolves)
3. `Shot.grade` (per-shot override inside a cutscene)
4. `SceneEnvironment.grade` (scene default)

The highest-precedence grade replaces lower ones (`job > clip > shot > scene`). Setting `"enabled": false` on a higher-precedence grade disables grading for that item, clip or shot instead of falling back. An edit may also set a master `Edit.grade`, which runs once after clip blending and before display overlays (overridden by `RenderJobItem.grade` when set).

Display transform selection follows the same hierarchy (for non-EXR outputs):

1. Explicit `RenderJobItem.transform`
2. Winning enabled `RenderJobItem.grade.transform` (when `RenderJobItem.grade` is set)
3. Explicit `Shot.transform`
4. Winning enabled `Shot.grade.transform` or `SceneEnvironment.grade.transform`
5. Default (`filmic` for PNG and movies; `linear` for EXR)

When `grade` is active on an EXR sequence or `compositeFrame` EXR output, only the beauty `R`, `G`, `B` channels are graded. Auxiliary pass layers (`Z`, `N.*`, `albedo.*`, `emission.*`, `motion.*`, `CryptoObject*`) are preserved untouched.

## Stack and layer schema

A `CompositeStack` is a JSON object with unknown fields rejected:

| Field | Type / range | Default | Notes |
| --- | --- | --- | --- |
| `enabled` | `bool` | `true` | `false` bypasses exposure, layers and `transform` |
| `transform` | `DisplayTransform` | none | Optional view transform override |
| `exposure` | `float`, `-24...24` | `0` | Scene-linear exposure in EV applied before layers |
| `passPolicy` | `surface` or `visible` | `surface` | Select the first interface or follow transmission for object/depth masks. |
| `passSamples` | integer 1...256 | grid or 9 | Opt into lens sampling for masks. The visible policy uses 9 rays if omitted. |
| `layers` | array of `0...64` layers | `[]` | Applied in order from index 0 |
| `graph` | {nodes, output} | absent | Optional HDR node graph. The stack node reads exposure and these layers. |

Each `CompositeLayer` is a flat JSON object discriminated by `kind`:

| Field | Type / range | Default | Notes |
| --- | --- | --- | --- |
| `kind` | string (required) | required | One of the nine operations below |
| `id` | string, `1...160` chars | none | Optional stable identifier |
| `name` | string, `0...160` chars | none | Optional display name |
| `enabled` | `bool` | `true` | `false` skips the layer and its pass requirements |
| `opacity` | `float`, `0...1` | `1` | `0` skips the layer |
| `blend` | `normal`, `add`, `multiply`, `screen`, `overlay` | `normal` | HDR-safe `screen` and `overlay` avoid negative outputs above 1.0 |
| `mask` | `CompositeMask` | none | Optional Cryptomatte and/or depth mask |

### Masks (`CompositeMask`)

Masks are evaluated in this order:

1. If `objects` is nonempty, start from the clamped sum of `PassFrame.coverage(of:)` across those entity names; otherwise start from `1.0`.
2. Subtract `exclude` entity coverage and clamp to `0...1`.
3. If `depth` (`{near, far}`, finite `0 <= near < far <= 1e9`) is set, multiply by a smoothstep ramp where `near` is `0`, `far` is `1` and `PassFrame.background` (`1e10`) is `1`.
4. If `invert` is `true`, replace `m` with `1 - m`.
5. If `feather` (`0...64` px) is above `0`, apply a separable Gaussian blur and clamp to `0...1`.

Pixels with effective weight `0` are kept bit-identical to the layer input. When `objects`/`exclude` or `depth` is used in a render job, `render` PNG or live `compositeFrame`, the required pass (`object` or `depth`) is traced automatically (and auto-traced passes are not added to EXR files unless listed in `passes`). In `Compositor.apply` or EXR-input `compositeFrame`, a missing required pass returns an error naming the layer and pass.

### Layer operations

1. **`exposure`**: `stops` (`-16...16` EV), `temperature` (`-1...1`, positive warm), `tint` (`-1...1`, positive magenta). White balance multipliers are normalized by Rec.709 luminance.
2. **`cdl`** (ASC CDL 1.2): `slope` (`[r,g,b]`, finite `>= 0`, default `[1,1,1]`), `offset` (`[r,g,b]`, `-4...4`, default `[0,0,0]`), `power` (`[r,g,b]`, `> 0` and `<= 8`, default `[1,1,1]`), `saturation` (`0...4`, default `1`). Negative values clamp to `0` before `power`; saturation pivots around Rec.709 luminance.
3. **`contrast`**: `contrast` (`0...4`, default `1`), `pivot` (`0.001...4`, default `0.18`), `highlights`, `shadows`, `whites`, `blacks` (`-1...1`, default `0`). Contrast scales `pivot * (x / pivot)^contrast` (pivot-invariant). Tonal bands apply smooth log-luminance masks centered on `pivot`.
4. **`hueSaturation`**: `hue` (`-180...180` degrees, default `0`), `saturation` (`0...4`, default `1`), `value` (`0...4`, default `1`). Evaluated in HDR-safe HSV where `value` is not clamped to `1.0`.
5. **`curves`**: optional `master`, `red`, `green`, `blue` arrays of `2...32` `[x, y]` points with `x` and `y` in `0...1` and strictly increasing `x`. Interpolated with monotone Fritsch-Carlson cubic Hermite splines (no overshoot on flat segments). `master` runs before per-channel curves. Curves run in the normalized offset-log2 domain `u = log2(1 + max(0, x) / 0.001) / 16` (`0 -> 0`, `0.18 -> 0.469`, `1.0 -> 0.623`, `65.535 -> 1.0`); values above `65.535` scale by the endpoint gain.
6. **`lut3d`**: `path` (workspace/project-relative `.cube` file; supports `@` project aliases, rejects `..` and symlinks), `intensity` (`0...1`, default `1`). Parses Adobe/Iridas 3D `.cube` files (`TITLE`, `LUT_3D_SIZE` `2...65`, `DOMAIN_MIN`, `DOMAIN_MAX`, `#` comments; rejects 1D, truncated and malformed files with 1-based line numbers) and evaluates with 6-tetrahedra interpolation directly over `[DOMAIN_MIN, DOMAIN_MAX]`, clamping outside values to the cube boundary.
7. **`glare`**: `mode` (`bloom`, `fogGlow`, `streaks`, default `bloom`), `threshold` (`0...1000`, default `1`), `softKnee` (`0...1`, default `0.5`), `mix` (`0...2`, default `0.25`), `radius` (`1...128` px, default `16`), `streaks` (`2...16`, default `4`), `angle` (`-360...360` degrees, default `0`). Uses a quadratic soft-knee bright pass; `bloom` uses a downsampled separable Gaussian pyramid above radius 10, `fogGlow` sums four pyramid scales, and `streaks` accumulates exponentially decaying radial taps.
8. **`mist`**: `start` (`0...1e9` m, default `0`), `depth` (`0.001...1e9` m, default `100`), `falloff` (`linear`, `quadratic`, `inverseQuadratic`, default `quadratic`), `color` (`[r,g,b]`, `0...65504`, default `[1,1,1]`), `intensity` (`0...1`, default `1`). Requires the `depth` pass.
9. **`lens`**: `vignette` (`0...1`, default `0`), `vignetteRoundness` (`0.2...2`, default `1`), `chromaticAberration` (`0...16` px radial at corners, default `0`), `sharpen` (`0...2`, default `0`), `grain` (`0...1`, default `0`), `grainSize` (`0.5...8` px, default `1`), `grainSeed` (`UInt32`, default `0`). Grain combines `grainSeed` and `frameIndex` with a deterministic 64-bit hash so grain does not freeze across animation frames while remaining identical across runs and thread counts.

## Node graphs

An enabled grade with a graph evaluates the node named by **output**. IDs are unique strings. Each input names another node, so the same source can feed several branches. Array order has no bearing on evaluation. The engine checks all 1...64 nodes before rendering, including disconnected drafts. A missing output, duplicate or blank ID, dangling socket, cycle, unknown field, wrong socket or invalid parameter rejects the change. Only branches reachable from the output request passes and render.

The **stack** node runs the original exposure and ordered layers on the beauty input. Creating a graph from an existing stack initially makes that node the output, preserving the original pixels. **Beauty** reads the raw rendered image. Leaving the stack disconnected bypasses its exposure and layers. The grade's enabled switch bypasses the entire graph. The output display transform runs once after compositing.

| Kind | Fields | Result |
| --- | --- | --- |
| `beauty`, `stack` | none | Original beauty or the exposed and graded layer stack |
| `image` | path | Workspace-relative OpenEXR with scene-linear R/G/B, resampled to frame size |
| `plate` | plate | Ordered workspace EXRs, one per grade frame with held ends |
| `track` | input, track | Match move, stabilize or corner-pin from saved point observations |
| `roto` | roto | Grayscale animated closed spline with feather and inversion |
| `key` | input, foreground, factor?, key | Scene-linear green or blue screen over the input, matte or despilled RGB |
| `pass` | pass | A render pass such as albedo, emission, normal, depth, AO or direct diffuse. Scalars replicate to RGB. Vector pairs use R/G with B at zero. |
| `mask` | mask | A grayscale matte using the same object coverage, depth, invert and feather controls as a layer. Use this for object IDs. |
| `layer` | input, layer | Apply one existing CompositeLayer object, including its optional blend and mask, to any branch |
| `transform` | input, x?, y?, scale?, angle? | Bilinear translate in pixels (right and down), scale about center (0.01...100), clockwise rotation in degrees (-360...360). Outside is black. |
| `blur` | input, radius? | Gaussian filter in pixels, 0...128, default 4 |
| `blend` | input, foreground, factor?, blend?, opacity? | Blend foreground over input. Opacity (default 1) is multiplied by the connected factor's luminance clamped to 0...1. Modes are normal, add, multiply, screen and overlay. |

An existing EXR can supply the beauty and complete auxiliary channels to compositeFrame. A missing requested pass reports the node that needs it. Graphs request their passes through the same grade as layers. Job output includes only the passes explicitly selected for export.

See [Tracked footage](TrackedFootage.md) for Studio authoring, loss correction, the moving plate fixture and backend requirements.

### Example of a branching grade

The first branch preserves the original look. The second softens emission and adds it through the hero matte. The next command renders the selected output, then reuses that EXR as an external image input.

```jsonl
{"op":"reset","terrain":false,"seed":7}
{"op":"put","name":"hero","mesh":"sphere","position":[0,1,-4],"color":[0.5,0.4,0.2],"emission":[1,0.5,0.125]}
{"op":"setGrade","grade":{"layers":[{"kind":"exposure","stops":0.5}],"graph":{"nodes":[{"id":"look","kind":"stack"},{"id":"light","kind":"pass","pass":"emission"},{"id":"soft","kind":"blur","input":"light","radius":2},{"id":"hero","kind":"mask","mask":{"objects":["hero"],"feather":1}},{"id":"glow","kind":"blend","input":"look","foreground":"soft","factor":"hero","blend":"add","opacity":0.6}],"output":"glow"}}}
{"op":"gradeReport"}
{"op":"compositeFrame","width":48,"height":28,"png":"graph.png","exr":"graph.exr"}
{"op":"compositeFrame","input":"graph.exr","grade":{"graph":{"nodes":[{"id":"plate","kind":"image","path":"graph.exr"},{"id":"offset","kind":"transform","input":"plate","x":2},{"id":"raw","kind":"beauty"},{"id":"mix","kind":"blend","input":"raw","foreground":"offset","opacity":0.25}],"output":"mix"}},"png":"offset.png"}
{"op":"clearGrade"}
```

For setGrade, clearGrade and gradeReport, omit all scope fields for the scene, supply sequence and shot together for a shot, or use an edit name. For example, `{"op":"gradeReport","edit":"cut","clip":0}` selects the first clip (zero-based). Omit clip to address that edit's master. Setting or clearing one target preserves the other grades. A clip report describes the override before blending. The master report describes the grade after blending. Invalid combinations fail before writing. Inline grades in compositeFrame, edit and renderJob use the same graph format.

## Agent operations

- `setGrade`: set or replace the scene grade (or a shot's override via `sequence` + `shot`). Validates all fields and referenced `.cube` files before mutating the scene; returns a layer summary.
- `clearGrade`: clear the scene grade or a shot's override.
- `gradeReport`: inspect the stored grade, effective precedence (`shot`, `scene` or `none`), effective transform, required passes and available options.
- `compositeFrame`: composite the live scene or an existing `.exr` (`input`) through an inline `grade` or the active scene/shot grade, writing `png`, `beforePng` and/or `exr`. Returns scene-linear luminance stats (`min`, `mean`, `p99`, `max`) and `clippedFraction` (share of pixels with any encoded channel `>= 0.999`, or linear luminance `> 1.0` for `linear`).
- `inspectLUT`: parse and validate a `.cube` file, returning `title`, `size`, `entryCount`, `domainMin`, `domainMax` and `sha256`.

`render` also applies the active enabled scene/shot grade when writing a PNG (leaving `exr`, `hdr`, `pfm` and `ppm` raw, and staying bit-identical when no grade is active). `setGrade`, `clearGrade`, `gradeReport` and `inspectLUT` are allowed inside staged `stageWork` drafts.

### Worked example

```jsonl
{"op":"reset","terrain":false,"seed":7}
{"op":"camera","position":[0,1.6,5.2],"yaw":0,"pitch":-0.18,"fovY":0.9}
{"op":"put","name":"floor","mesh":"cube","position":[0,-0.5,0],"scale":[12,1,12],"color":[0.28,0.29,0.32],"roughness":0.8}
{"op":"put","name":"hero","mesh":"sphere","position":[-1.1,0.7,0],"scale":[1.4,1.4,1.4],"color":[0.75,0.72,0.7],"roughness":0.45}
{"op":"put","name":"beacon","mesh":"sphere","position":[1.1,0.7,0],"scale":[1.4,1.4,1.4],"color":[1.0,0.2,0.1],"emission":[12.0,1.5,0.4],"roughness":0.3}
{"op":"setGrade","grade":{"transform":"agx","exposure":0.1,"layers":[{"name":"Balance","kind":"exposure","temperature":0.12,"tint":0.04},{"name":"Look","kind":"cdl","slope":[1.04,1.0,0.96],"power":[1.05,1.03,1.0],"saturation":1.12},{"name":"Glow","kind":"glare","mode":"bloom","threshold":1.2,"softKnee":0.5,"mix":0.35,"radius":18},{"name":"Finish","kind":"lens","vignette":0.22,"grain":0.05,"grainSeed":42}]}}
{"op":"gradeReport"}
{"op":"compositeFrame","width":320,"height":180,"png":"graded.png","beforePng":"before.png","exr":"graded.exr"}
{"op":"setGrade","grade":{"transform":"agx","layers":[{"name":"IsolateHero","kind":"cdl","slope":[0.4,1.6,0.5],"mask":{"objects":["hero"],"feather":2}}]}}
{"op":"compositeFrame","width":320,"height":180,"png":"masked.png"}
{"op":"clearGrade"}
```

## Live GPU viewport

`MetalRenderer`, `DirectMetalRenderer` (Metal 4), `AppleRenderer` and `MetalRayRenderer` accept optional `transform`, `grade`, `frameIndex` and `assetRoot` parameters on `present` (defaulting to `.filmic`, `nil`, `0` and `nil` for backward compatibility):

- **View transforms:** `filmic` (bit-identical existing fast path), `filmicRec709`, `agx`, `agxPunchy`, `pq`, `hlg` and `linear`. For `agx` and `agxPunchy`, the GPU shader uses the exact inset/outset matrices, log2 shaper (-12.47393 to +4.026069 EV), 6th-order sigmoid and punchy look from `OutputColor.swift`, converts gamma-2.2 output back to linear before the sRGB drawable applies its hardware transfer (no double-gamma), and matches CPU `OutputColor.encode` within `1e-3` across neutral ramps and saturated colors. On EDR layers (`headroom > 0`), `filmic` keeps its existing roll-off and `agx`/`agxPunchy` smoothly extend peak luminance above `1.0` into `headroom` while preserving highlight desaturation.
- **Live `CompositeStack`:** runs all 9 layer kinds (`exposure`, `cdl`, `contrast`, `hueSaturation`, `curves` via 256-entry 1D `r32Float` LUT textures, `lut3d` via `rgba32Float` 3D textures with 6-tetrahedra interpolation, `glare` for `bloom`/`fogGlow`/`streaks`, `mist` and `lens`), all 5 blend modes, and all mask features (`objects`, `exclude`, `depth`, `invert` and separable Gaussian `feather`).
- **Object masks.** Raster and Metal 4 draw IDs against an independent reverse-Z buffer. The Metal ray guide uses the beauty's alpha-aware intersection query, including the cutout texture and threshold. It no longer substitutes denoiser geometry for compositing depth. Both paths rank translucent edges and exclusions with the four Cryptomatte ranks, breaking ties by ascending ID. The native matte grid matches the default offline 3×3 at preview sizes. To bound memory, it drops to 2×2 and then 1×1 when the guide would exceed 20 million texels or 16,384 on an axis. The ray renderer caches native guides across progressive samples.
- **Caching and errors:** 1D curve textures (keyed by control-point bits) and 3D `.cube` textures (keyed by resolved path, file metadata and `CubeLUT` SHA-256 digest) stay cached across steady-state frames without re-uploading. If a `.cube` file fails to load, that layer is skipped so the viewport never crashes or blanks, and the error is surfaced in Studio's status message via `lastCompositeError`.
- **Zero-cost fast path:** when `transform == .filmic` and no active enabled `CompositeStack` modifies pixels, zero composite, LUT, glare, mask or object-ID textures are allocated and the exact `display` / `composite` shader path runs untouched.

## Studio panel

The clip and master **Edit in Look & Grade** buttons select the clip and edit directly. The scope menu identifies the open edit and selected clip or master. Missing targets cannot write to another grade. **Refresh Preview** compares the timeline with and without the selected override, using the playhead or the selected clip's midpoint when the playhead is elsewhere. The master preview includes active clip grades. Exposure and grades are applied by the edit player in export order.

Choose **Create graph from stack**, click a node, then use **Add** to branch from it. Select **Blend** and choose the base, foreground and optional factor from the socket pickers. **Output** selects the final result. The graph draws its connections and disables choices that would introduce a cycle. Disconnect consumers and change output before deleting a source. Removing the graph keeps the original stack and supports undo.

With **Live grade** on, scene and shot graphs run after the raster or progressive path-traced beauty, before the view transform. Switch to **Rendered** to watch the same graph as samples accumulate. In **Quad View**, each raster camera evaluates its own graph and guides. The overlay receives one finished SDR image per pane. The edit viewport still uses the edit player for mixed frames. Offline jobs keep the portable HDR evaluator and their requested resolution.

The Metal encoder follows the same connected sockets as export. Each shared branch runs once. A texture becomes available for another branch after its last consumer is encoded, including repeated factor sockets and bypasses. Mask and layer nodes share object coverage, depth, feather, curves and LUTs with the layer stack. Auxiliary passes without native guides use one portable pass trace and upload per frame. EXR plates are cached at the working size. There are no intermediate GPU readbacks.

Studio estimates memory from the live branches, render scale, guides, plates and layer scratch. The graph preview gets up to 192 MiB or one twelfth of the device’s recommended working set, divided among visible panes. A resize recalculates the render grid. On devices missing a required texture capability or a shared Quad View surface, Studio reports **CPU graph preview (raster)** with the reason and limits the portable evaluation to 1024 pixels on the long edge. Import and validation errors are reported separately.

In Meridian Studio, click the **Look & Grade** button (filters icon) in the top toolbar next to the Shots, Edit and Render buttons. Every edit routes through `Editor.edit` with full undo/redo:

- Use the session-only **Viewport** controls (also available inside the **Viewport Render** popover, never saved to the scene) to pick a live **View** override (`Default`, `Filmic sRGB`, `AgX` or `AgX Punchy`) and toggle **Live grade** on or off.
- Switch between **Scene** grade and the active **Shot** grade (when a shot is active).
- Toggle **Enabled**, pick the **View Transform**, and set global **Exposure (EV)**.
- Add any of the nine layer types, toggle visibility, reorder up/down, duplicate, delete, and adjust opacity and blend mode.
- Edit per-layer parameters, including an interactive control-point curve plot, `.cube` file picker (workspace-relative), Cryptomatte object include/exclude pickers, depth ramp near/far, invert and feather.
- Example grade for an object behind a window: `{"passPolicy":"visible","passSamples":12,"layers":[{"kind":"exposure","stops":0.5,"mask":{"objects":["hero"]}}]}`. Select **First surface** to grade the window itself.
- Click **Refresh Preview** to render a small split or side-by-side before/after preview on demand without blocking typing or dragging.

## Determinism and performance

Parallel work splits images into fixed contiguous row blocks using `DispatchQueue.concurrentPerform` where available. Every output pixel depends only on fixed-order inputs, so output bytes are identical across repeated runs and thread counts.

Measured 1920x1080 release speed on Apple silicon (exposure + CDL + curves + bloom radius 16 + vignette + grain + AgX 8-bit encode, 5-run mean after warmup): 8.70 ms for the compositor stack and 6.57 ms for AgX 8-bit display encoding (15.27 ms total).

Measured 1920x1080 live GPU presentation speed on an Apple M5 Ultra (release build, 5-run mean after warmup, synchronous offscreen submit):

| Path | 1920x1080 mean |
| --- | ---: |
| `MetalRenderer` Filmic (no grade) | 1.34 ms |
| `MetalRenderer` AgX (no grade) | 1.03 ms |
| `MetalRenderer` AgX + curves + glare bloom (r = 18) + depth-masked 3D LUT + feathered Cryptomatte object mask | 1.68 ms |

## Limits

- Offline movie exports (`AppleMovie`, `AppleTimedMovie`, `AppleEditMovie`) run `CompositeStack` layers (including `agx` and `agxPunchy` view transforms with Rec.709 / sRGB tags, `.cube` LUT resolution via `assetRoot`, deterministic per-frame `grain` via the output frame index, and a shared `PassTracer` whenever a grade requests `object` or `depth` passes). When no grade is active, `Compositor.apply` and `PassTracer` are skipped completely.
- An edit's master grade runs once on the blended scene-linear image after the shutter closes. Each clip first supplies its own object coverage and depth at the exact pose and camera used for beauty. The compositor evaluates each layer’s full mask on that clip, weights it by the dissolve or fade and the shutter sample, then divides by the total shutter exposure. An object in the outgoing shot cannot pass a depth test using the incoming shot’s depth. Mist evaluates its falloff at each contributing depth. A clip with 25% picture weight contributes 25% coverage at fully covered pixels, even if the shot has a display exposure offset. This applies to preview, frame sequences and movies. See [edit passes](FilmOutput.md#edit-passes) for the data stored in EXR.
- Contact sheets and animatics apply per-clip grades to each clip's held still; the live interactive Metal viewport runs the active enabled grade on GPU for both raster and path-traced modes when `Live grade` is enabled (and uses `Refresh Preview` in Look & Grade for CPU split/side-by-side comparison).
- Choose **Mask rays → Through glass** in the Studio grade panel or set `"passPolicy":"visible"` on the grade to follow fractional opacity and smooth transmission. This opts into the export CPU tracer for object and depth masks, including the lens. It defaults to 9 rays per pixel. Set `passSamples` on the grade to override this budget or to sample a first-surface mask. The opt-in preview uploads four ID/coverage pairs and linear depth as needed, which can reduce frame rate. Native first-surface mode keeps glass pickable and uses raster or centre-ray depth. The viewport shows the current pose. Sequence output integrates shutter poses and uses frame-specific seeds. See [sampled passes](FilmOutput.md#sampled-passes).
- `lut3d` supports 3D `.cube` files only (`LUT_3D_SIZE` `2...65`). 1D `.cube` LUTs and `LUT_3D_INPUT_RANGE` are rejected.
- `lut3d` evaluates directly against scene-linear values using the file's `DOMAIN_MIN` / `DOMAIN_MAX`; a display-referred LUT designed for log footage should be preceded by a matching curve or shaper.
