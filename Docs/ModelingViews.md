# Live meshes and modeling views

Two things a modeling tool needs from the renderer, for a person in Studio and for an agent alike:

- A **live mesh** is a dense mesh that changes in small parts many times a second. A brush moves a few thousand vertices of a million and the frame pays for those, not for the mesh.
- A **modeling view** draws a surface so its form can be judged: clay, matcaps, normals, a UV checker, cavity shading, polygon wireframe, flat facets, vertex tints, a brush ring and symmetry lines. `previewAsset` takes the same views, lays several directions out in one image and rules a grid on them, so an agent can look at a shape from every side in one call.

Nothing here is saved with a scene. The repository test `ModelingViewsDocTests` runs each `jsonl` block in this file.

## Looking at a shape

```jsonl
{"op":"shape","name":"cup","kind":"cylinder","radius":0.04,"height":0.1,"segments":16,"edits":[{"kind":"loopCut","select":{"kind":"nearest","element":"edge","point":[0.04,0,0]},"count":3},{"kind":"inset","select":{"kind":"normal","direction":[0,1,0]},"amount":0.005},{"kind":"extrude","select":{"kind":"shrink","of":[{"kind":"normal","direction":[0,1,0]}]},"amount":-0.09},{"kind":"extrude","select":{"kind":"union","of":[{"kind":"box","element":"face","low":[0.03,0.026,-0.01],"high":[0.05,0.049,0.01]},{"kind":"box","element":"face","low":[0.03,-0.049,-0.01],"high":[0.05,-0.026,0.01]}]},"amount":0.03},{"kind":"transform","select":{"kind":"box","element":"face","low":[0.06,0.026,-0.01],"high":[0.08,0.049,0.01]},"rotation":[0,0,-1.5708],"pivot":[0.0685,0.025,0]},{"kind":"transform","select":{"kind":"box","element":"face","low":[0.06,-0.049,-0.01],"high":[0.08,-0.026,0.01]},"rotation":[0,0,1.5708],"pivot":[0.0685,-0.025,0]},{"kind":"delete","select":{"kind":"box","element":"face","low":[0.06,-0.03,-0.01],"high":[0.1,0.03,0.01]}},{"kind":"bridge","select":{"kind":"boundary"},"count":2},{"kind":"crease","select":{"kind":"union","of":[{"kind":"box","element":"edge","low":[-1,0.049,-1],"high":[1,0.051,1]},{"kind":"box","element":"edge","low":[-1,-0.051,-1],"high":[1,-0.049,1]}]},"amount":1},{"kind":"subdivide","count":2}]}
{"op":"shapeTopology","name":"cup"}
{"op":"previewAsset","name":"cup","width":480,"height":480,"yaw":0.6,"pitch":-0.5,"zoom":0.8,"shading":"clay","cavity":1,"png":"cup-clay.png"}
{"op":"previewAsset","name":"cup","width":480,"height":480,"yaw":0.6,"pitch":-0.5,"zoom":0.8,"matcap":"redWax","wireframe":true,"png":"cup-wire.png"}
{"op":"previewAsset","name":"cup","width":480,"height":480,"yaw":0.6,"pitch":-0.5,"zoom":0.8,"shading":"uvCheck","png":"cup-uv.png"}
{"op":"previewAsset","name":"cup","width":480,"height":480,"yaw":0.6,"pitch":-0.5,"zoom":0.8,"shading":"normals","flat":true,"png":"cup-facets.png"}
```

The shape is a cup with a 5 mm wall and a handle: 2,112 quads in one closed shell with Euler characteristic 0. Each preview is the same camera with a different view. A single picture frames the built mesh bounds so all eight corners stay inside the frame at `zoom` 1 with a 5% margin on each side; this steep look from above pulls back further with `zoom` 0.8 for extra room around the cup.

- `clay` with `cavity` 1 is a neutral matte lit by a key, a fill and a rim that turn with the camera. Cavity lightens the rim of the cup and darkens the joins of the handle.
- `matcap` `redWax` with `wireframe` draws the polygon edges over the wax. The quads of the subdivided cage show without the diagonal of each pair of triangles, and lines behind the surface are hidden.
- `uvCheck` lays a lettered checker, `A1` to `H8`, in the texture coordinates. Here it shows that the inside wall still uses the coordinates of the cap it was pushed down from: its cells are small and fan out from the middle. Cells turn toward red where a triangle lays the texture longer one way than the other, from 1.3 times and fully at 3 times.
- `normals` with `flat` colours each triangle by the plane it lies in: x, y and z as red, green and blue.

Every reply has the usual frame numbers and `pictures`, one entry for each picture in the image:

```json
{"name": "view", "rect": [0, 0, 480, 480],
 "view": {"yaw": 0.6, "pitch": -0.5, "target": [0.026749995, 0, 0], "size": 0.15116245, "zoom": 0.8, "width": 480, "height": 480}}
```

`rect` is the left, top, width and height of the picture in pixels and `view` the `InspectionView` it was drawn with. A place in the picture and the view give back a ray in the object's own space, which is how a stroke is aimed at something seen in a picture.

## Every side in one image

```jsonl
{"op":"previewAsset","name":"cup","width":960,"height":960,"shading":"clay","cavity":1,"grid":true,"views":["front","back","left","right","top","bottom","threeQuarter"],"png":"cup-sheet.png"}
{"op":"previewAsset","name":"cup","width":960,"height":640,"matcap":"pearl","views":["front","right","top","threeQuarter"],"png":"cup-four.png"}
```

`views` draws one picture a side and writes its name in the corner. The front of an object is the side that faces +z and its right the side that faces +x. `top` has the back of the object at the top of the picture and `bottom` its front; `threeQuarter` sees the front, right and top. All pictures of a sheet share one target and one size, the diagonal of the bounds, so the object is the same scale in each and fits from every side.

Seven pictures in 960 × 960 pixels go in three columns of 318 × 318 with 3 pixels between them. `top` is the fifth, so `pictures[4].rect` is `[321, 321, 318, 318]`. Four pictures in 960 × 640 go two by two at 479 × 319. The number of columns is the one that leaves the pictures largest on their shorter side.

`grid` rules each picture in tenths with the numbers 1 to 9 along its top and left. A point read off the grid as 4.5 across and 6 down is the place `[0.45, 0.6]` of that picture, which is what `InspectionView.ray(through:)` and the `pixels` of a `BrushPath` take together with the picture's `view`.

## Fields of previewAsset

| field | values | meaning |
| --- | --- | --- |
| `yaw` | radians, default `0.26` | Inspection camera heading. Ignored when `views` is set. |
| `pitch` | radians, default `-0.065` | Camera tilt: negative pitch looks from above, positive from below. Ignored when `views` is set. |
| `target` | `[x,y,z]`, default bounds center | Model-space point at the middle of the picture. |
| `zoom` | 0.25...50, default 1 | Above 1 looks closer by narrowing the lens. |
| `shading` | `scene` (default), `clay`, `matcap`, `normals`, `uvCheck` | All but `scene` replace the material and the lights. |
| `matcap` | `clay` (default), `redWax`, `pearl`, `darkMetal`, `chrome`, `zebra` | The look of `shading` `matcap`. Giving it alone chooses that shading. |
| `cavity` | 0...2, default 0 | Darkens creases and lightens ridges. Works with every shading, `scene` included. |
| `wireframe` | boolean | Polygon edges over the surface, hidden lines removed. |
| `flat` | boolean | Shades each triangle by its own plane instead of its smoothed normals. |
| `views` | 1...7 of `front`, `back`, `left`, `right`, `top`, `bottom`, `threeQuarter`, each once | Several pictures in one image. Replaces `yaw` and `pitch`. |
| `grid` | boolean | Rules each picture in tenths. Also works on a texture. |
| `material` | the name of a material set | Draws a mesh or model with `<material>/color`, `/normal`, `/orm` and, when the set has one, `/emission` in place of its own material. This is how to look at a bake or a flattened paint document on the model it was made for. |
| `samples` | integer 1...4096, omitted for raster | Enables path tracing on single views and contact-sheet tiles (CPU `RayRenderer` on `software`, `MetalRayRenderer` on `metal`). |
| `bounces` | integer 1...16, default 4 | Indirect scattering bounces when `samples` is set. Refused without `samples`. |
| `denoise` | boolean, default `false` | Runs the Metal guided à trous denoiser. Requires `backend` `metal` and `samples`. |
| `clamp` | `> 0...65504`, omitted for unbiased | Cap on bounced luminance a path sample adds past its first blurry surface, matching `render`. Refused without `samples`. |

The six matcaps are made in code, so there are no image files to ship:

| matcap | shows |
| --- | --- |
| `clay` | warm matte clay with a faint sheen |
| `redWax` | translucent red wax with a tight highlight, for fine detail |
| `pearl` | pale and soft, with a broad glow at the edges |
| `darkMetal` | dark brushed metal whose highlights slide along shallow bumps |
| `chrome` | a mirror in a studio of soft boxes over a horizon |
| `zebra` | even black and white bands; a band that kinks or changes width marks a bump or a break in curvature |

A value outside these is refused and nothing is drawn: `cavity must be 0...2, not 3.0`, `Unknown shading chalk: shading must be one of scene, clay, matcap, normals, uvCheck, not chalk`, `views chooses where each picture looks from; leave out yaw and pitch`. A sheet needs at least 48 pixels each way for every picture. A texture or a panorama takes `grid` and refuses the fields that draw geometry.

With none of these fields `previewAsset` returns the image it returned before they existed, bit for bit, on the software renderer and on Metal. `"backend":"metal"` draws the same views on the GPU.

## In Studio

The bar above the viewport has a shading control for the selected object: scene, clay, a menu with the six matcaps, normals, the UV checker and flat facets, a wireframe toggle and a cavity toggle with a strength slider. It calls the same `ModelingView` the agent fields make, through `Game.display`. The view follows the selection, steps aside while the game plays, and is kept in `.meridian/modeling-view.json` under the workspace, not in the scene. A plain scene view removes the file.

## Path-traced viewport

Studio can switch its live viewport between the real-time rasterizer (**Raster**) and progressive hardware path tracing (**Rendered**), backed by the same `MetalRayRenderer` that runs `meridian-metal --raytrace` and offline render jobs (see [FilmOutput.md](FilmOutput.md)).

- **Controls and hotkey.** The `Raster` / `Rendered` segmented control sits in the Studio header beside the scene tools (it applies to the whole viewport, so it stays enabled when nothing is selected). Press **Shift+Z** to toggle whenever the viewport has focus outside Play mode, text fields, drags, modal transforms, or an edit mode that claims `Z`. While `Rendered` is active, a compact pill shows `completed / target spp` (or a checkmark `Done` once converged, or `Preview` during interactive raster fallback). Click the pill or chevron to open the popover for **Samples** (1...1024, default 64), **Bounces** (1...16, default 4), **Denoise** (default on), **Clamp** (blank = off / unbiased, otherwise `> 0...65504`), and **Restart**.
- **Session-only and lazy.** Viewport render settings live on `Editor` for the session and are never written into `.scene.json`. `MetalRayRenderer` is allocated only when `Rendered` is enabled and is drained and released when toggled back to `Raster` or when the viewport is dismantled, so startup time and idle GPU memory in `Raster` mode are unchanged. If the GPU lacks Metal hardware ray tracing, Studio reports the error and stays in `Raster`.
- **Interactive fallback and idle convergence.** While playing, displaying an edit-mix transition, or actively dragging/flying/orbiting/transforming/sculpting/painting/grooming, Studio temporarily falls back to fast `AppleRenderer` raster (keeping the ray pipelines warm and draining pending ray history) and resumes full-resolution progressive accumulation on release. Once `accumulatedSamples` reaches the target sample count, the viewport stops tracing and stops requesting frames until the camera, scene, draw emission-light state, resize, exposure, EDR state, bounces, denoise toggle, clamp, or sample target changes. Selection brackets, gizmos, camera guides, and overlays stay drawn on top.
- **Modeling views while path tracing.** `Rendered` mode (and path-traced `previewAsset`) always traces the scene's physically-based materials and lighting; modeling shading views (`clay`, `matcap`, `normals`, `uvCheck`, `cavity`, `wireframe`, `flat`) apply in `Raster` mode.
- **Headless smoke captures.** Pass `--raytrace` (and optional `--samples N`, default 8 for `--smoke`, 64 interactively) to `meridian-studio --smoke PATH.png` to capture a converged offscreen path-traced viewport frame composited with the Studio chrome and overlays.
- **Agent parity (`previewAsset`).** Agents can pass `samples`, `bounces`, `denoise`, and `clamp` to `previewAsset` for both single views and contact sheets. Omitting `samples` keeps raster output identical. On hosts without Metal, `backend: "software"` traces via `RayRenderer` and `backend: "metal"` returns the existing `unavailable` error.

```jsonl
{"op":"previewAsset","name":"cup","width":120,"height":120,"yaw":0.6,"pitch":-0.5,"zoom":0.8,"samples":4,"bounces":2,"png":"cup-pathtrace.png"}
```

**Measured viewport path-tracer cost** (release build, Apple M5 Ultra, macOS 27.4, December 19, 2026, `MetalRayRenderer`, 4 bounces, steady-state `(t_72 − t_8) / 64` sample slope via `meridian serve` excluding shader compile and acceleration-structure build, plus the 1-sample guided à trous denoiser delta; interactive `present` stays on-GPU with no CPU readback):

| scene | 960 × 540 | 1280 × 720 | 1920 × 1080 |
| --- | ---: | ---: | ---: |
| `foundry` (raw / +denoise per frame) | 4.33 ms/sample (+0.2 ms) | 7.83 ms/sample (+0.5 ms) | 17.05 ms/sample (+1.4 ms) |
| `harbor` (raw / +denoise per frame) | 2.54 ms/sample (+0.5 ms) | 4.37 ms/sample (+0.4 ms) | 9.60 ms/sample (+1.5 ms) |

## From Swift

```swift
var live = try LiveMesh(mesh)                      // pages of 256 vertices and 256 triangles
game.present(live.mesh, for: "Statue")             // shown in place of the entity's own mesh
var display = ModelingDisplay(ModelingView(shading: .clay, cavity: 1))
let mirror = BrushSymmetry(mirror: ["x"])
display.addPlanes(of: mirror)

let before = live                                  // a copy is the undo of the stroke
for dab in stroke {
    var moved = dab.ranges.flatMap { live.vertices($0) }
    for i in moved.indices { moved[i].position += dab.push(moved[i]) }
    try live.update(dab.ranges, with: moved)       // touches only the pages of the ranges
    try live.tint(dab.ranges, with: dab.ranges.flatMap { $0.map { _ in VertexTint.mask(1) } })
    display.rings = []
    display.addRing(at: dab.point, normal: dab.normal, radius: 0.05, innerRadius: 0.02, symmetry: mirror)
    game.display(display, for: "Statue")
    game.present(live.mesh, for: "Statue")
}
live.settle()                                      // slow work moves to the new surface
```

| type | what it is |
| --- | --- |
| `LiveMesh` | The mesh in pages. `update`, `updateTriangles`, `resize`, `tint`, `clearTints`, `settle`; `mesh` is the surface as it is, made without copying a vertex. At most 16,777,216 vertices and 33,554,432 triangles, positions within ±1,000,000 m. A failed change throws a `ModelingError` and changes nothing. |
| `VertexTint` | A displayed colour and a strength for one vertex, a byte each. `.mask(_:)`, `.weight(_:)` (blue through green and yellow to red) and `.group(_:)` make the usual ones; `FaceGroupColors.slots` picks group colours so that groups that touch differ. Tints show wherever a draw has a modeling display. |
| `ModelingView` | `shading`, `matcap`, `cavity` 0...2, `wireframe`, `flat`. Codable; writes only what differs from a plain scene view. |
| `ModelingDisplay` | A view with up to 8 `BrushRing`s and 8 `SymmetryPlane`s in the object's own space. `addRing` adds a ring for each image a `BrushSymmetry` makes of the brush and `addPlanes` its mirror planes and radial spokes. |
| `Game.present(_:for:part:)` | Shows a mesh in place of one part of an entity. Nil shows its own again. |
| `Game.display(_:for:)` | Draws an entity as a modeling display says. `modelingDisplay(for:)`, `modelingDisplayed` and `clearModelingStage()` read and clear. |
| `InspectionSide`, `PreviewPicture`, `PreviewSheet` | The named sides and their angles, one picture of a preview with `place(ofPixel:)`, and the layout, assembly and marking of a sheet. |

## How it works

**Pages.** A live mesh keeps its vertices and its triangles in pages of 256, each page with its bounds and a version. `update` writes the pages its ranges touch, measures them again and gives them new versions. A copy shares every page until one side changes it, which is what makes keeping the mesh from before a stroke cheap. The Metal renderers keep one copy of the pages for each submission in flight and upload only the pages whose version that copy has not seen. A page of triangles is bounded by the bounds of the vertex pages it refers to, so a view that sees part of the mesh draws the runs of triangle pages it can see.

**Nothing that grows with the mesh.** A change builds no detail levels, no acceleration structure, no collider and no sound. Work that is too slow to repeat on every dab, such as the structures indirect light is traced through, keeps the surface from the last `settle()`. The software renderer and the path tracers read the pages as plain arrays, gathered once for each snapshot.

**Looks.** Clay and the matcaps are functions of the direction a surface faces the camera, written once and baked to 256 × 256 tables that the software renderer and both Metal renderers sample. Their colours are composed as they should appear on the display and converted back through the display transform, so a look does not change with the scene's lights or its exposure.

**Cavity** compares the facing of the surface at a pixel with its neighbours at two distances in the picture: turning toward them is a crease, away a ridge. A neighbour much nearer or farther is another surface and does not count, so a gap between two objects gets no outline.

**Wireframe.** Meshes made from polygons carry a byte a triangle that says which of its sides are polygon edges, so a quad shows four lines and not five. Lines are drawn as part of shading the visible surface, which hides the ones behind it. A mesh with no polygon record, such as an imported model, shows every triangle side.

**Rings and planes** are tested in the object's space at every shaded pixel: a ring where the distance to the brush centre equals a radius on a surface that faces the brush, a plane where the surface crosses it. Plane lines take the colour of the axis they cross: red for x, green for y, blue for z.

**On Metal** the scene pass runs unchanged and a second pass draws the modeled draws again over it, reading the picture underneath where the view keeps the scene's light. The pass uses framebuffer fetch, barycentric coordinates and primitive ids, which Apple GPUs have; on a GPU without them the scene is drawn without modeling views.

## Measured costs

Release runs on an Apple M5 Ultra (macOS 27.4) on December 17, 2026, by `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter LiveMeshBenchmarks`. The mesh is a displaced sheet of 1,000,000 vertices and 1,996,002 triangles, drawn at 1920 × 1080. Frame times are medians of 60 frames. Frame time runs from the start of the change until the GPU has finished the frame; CPU time is the change and the submission. Frame times repeat to about 0.2 ms from run to run. The first two tables are the last run; the third gives the range of two runs.

| change on the CPU | time |
| --- | ---: |
| update 10,000 vertices in one range (40 pages) | 0.08 ms |
| update a round dab of 10,005 vertices (152 pages) | 0.26 ms |
| update 100,000 vertices in one range (392 pages) | 0.89 ms |
| update a round dab of 100,025 vertices (745 pages) | 1.40 ms |
| the next `mesh`, with page bounds | 0.17 ms |
| replace 20,000 triangles | 0.31 ms |
| grow by 4,000 vertices and 8,000 triangles | 0.27 ms |
| `settle()` | 3.2 ms |

| frame, whole mesh in view | Metal | Metal 4.1 |
| --- | ---: | ---: |
| still, all 1,996,002 triangles | 1.35 ms | 1.35 ms |
| a dab of 10,005 vertices every frame | +0.40 ms, CPU 0.66 ms, 1.8 MiB copied | +0.39 ms, CPU 0.65 ms |
| a dab of 100,025 vertices every frame | +1.96 ms, CPU 2.15 ms, 8.7 MiB copied | +1.87 ms, CPU 2.09 ms |
| close view, 900,096 triangles drawn | 1.64 ms | 1.57 ms |

| modeling view, added to the Metal frame | two runs |
| --- | ---: |
| clay | +0.10 to +0.12 ms |
| clay, flat | +0.11 to +0.12 ms |
| clay, cavity 1 | +0.15 to +0.21 ms |
| clay, wireframe | +0.08 to +0.10 ms |
| scene, cavity 1, wireframe | +0.17 to +0.27 ms |
| chrome, cavity 1, wireframe, two rings, a plane | +0.23 to +0.25 ms |
| tints of a 10,005-vertex dab changed every frame, under clay | +0.19 to +0.23 ms, 153 KiB copied |
| tints of a 100,025-vertex dab changed every frame, under clay | +0.26 to +0.45 ms, 741 KiB copied |

These rows add to a plain scene frame of 1.1 to 1.3 ms. On Metal 4.1 the same views measured between nothing and +0.42 ms over the two runs, with a plain frame of 1.0 to 1.6 ms; its frame time varied more than the views cost. The software renderer drew the plain frame in 101 to 112 ms and every view within 13 ms of that. It is the reference for agents and tests and is not meant for brushing a mesh this size.

## Software renderer parity and costs

Conifer crown cards, non-coastal water, rain puddles, fixed shadow map sizes, and HDR post-processing match Metal across `SoftwareRenderer`, classic Metal, and Metal 4.1:

- **Conifer crown cards.** `SceneryPlants.conifer` places its two crossed crown cards in a separate `SceneryFoliage.crown` draw (`roughness` 1, no ORM map, shared foliage atlas) with upward-biased normals (`spread` 0.25). Both Metal and Software keep crown normals in the upper hemisphere (`y >= 0`), suppress direct and indirect Fresnel glare, and keep roughness at 1 in rain. Near branch sprays stay on `SceneryFoliage.material`.
- **Lake and non-spectral ocean water.** Non-coastal `lake` and non-spectral `oceanLight` in `SoftwareWater` match Metal's swells, 3-octave normal map sampled with 4-tap anisotropic filtering (`aniso4`), white default albedo, Fresnel clamp (`max(-dot(n, ray), -0.55 * ray.y)`), blue scatter `(0.28, 0.43, 0.59)`, shelf tint `exp(-0.29 * depth)`, procedural gravel bed and caustics below 8 m depth, shore foam below 1.5 m, and depth-faded planar reflection parallax. A tile-local 2 × 2 quad pre-pass computes `normalVariance` and the 4-tap clamped reflection filter on lakes, and skips shading occluded bed geometry to match Metal's opaque lake pass.
- **Bloom and linear antialias.** `SoftwareBloom` runs on scene-linear HDR after `SceneEffects.finish` and `LensFilter.apply`, before display mapping, whenever `!scene.clipBelowWater && scene.bloomEnabled`. It extracts highlights with Metal's soft knee from the unfiltered image, builds four 9-tap tent scatter levels, runs Metal's perceptual-luma edge-detecting linear-RGB antialias pass (even when no pixel exceeds 1.0), and adds the four levels with weights `(0.027, 0.023, 0.018, 0.012)` clamped to `65504`.
- **Rain puddles and droplets (`waterFilm`).** `SoftwareSurface.applyWaterFilm` runs right after `applyBasinFilm` in `Triangle.shade` (before lighting), matching Metal's `waterFilm` when `wetness > 0.001`. On upward-facing `standard` and `terrain` surfaces (`geometric.y > 0.78`), it evaluates the same 3-octave world-space puddle pattern (`0.67`, `2.1`, `7.0` cycles per metre) and expanding capillary ripples faded by footprint (`0.015` to `0.14`), pulling normals toward `(ripple.x, 1, ripple.y)` by `cover * 0.93` and roughness toward `0.069`. On `skin` and `fabric`, it draws the same UV-cell droplet beads (`89` and `34` cells per unit UV, roughness `0.217` and `0.165`) using a tangent frame even when no normal map is bound, and skips work when dry (`wetness <= 0.001`) or inside a `WeatherShelter`.
- **Shadow map resolution.** `SoftwareShadows` matches Metal's fixed shadow map sizes (`2048 × 2048` near and explicit far, `1024 × 1024` automatic far) regardless of output resolution, instead of scaling down at small sizes. It skips empty draws, casters completely behind the cascade depth cap, and sub-texel automatic-far casters (`0.5` or `1.0` texel radius, matching Metal). Vertex projection runs in parallel per caster, and depth-map initialization and rasterization run in parallel across fixed 32-row horizontal bands (no shared pixels, bit-identical to serial order) using pinned read-only alpha mip buffers for unique cutout textures so worker threads avoid reference-count contention on `Texture2D.sample`.

Measured on an Apple M5 Ultra (36 logical cores, macOS 27.4) on December 18, 2026 in release builds. Parity compares `SoftwareRenderer` against Metal 4.1 (classic Metal and Metal 4.1 match to `max = 0` on all four scenes; Metal 4.1 digests are unchanged across this update) as mean of the largest per-pixel channel difference out of 255 and share of pixels off by more than 24:

| scene | before full (mean / > 24) | after full (mean / > 24) | before lower third | after lower third |
| --- | ---: | ---: | ---: | ---: |
| `foundry` (320 × 180) | 4.613 / 3.55% | 3.801 / 1.93% | 4.191 / 1.53% | 3.603 / 0.32% |
| `harbor` (320 × 180) | 3.258 / 2.08% | 2.338 / 0.98% | 3.844 / 1.89% | 2.772 / 1.06% |
| `lightkeeper` (320 × 180) | 4.573 / 4.16% | 3.180 / 1.47% | 4.693 / 2.99% | 3.514 / 0.82% |
| `stormwatch` (320 × 180) | 5.746 / 4.71% | 2.322 / 0.84% | 8.104 / 4.48% | 2.333 / 0.28% |

Release `SoftwareRenderer` fastest frame times on the same host (7 runs after 2 warmup at 320 × 180; 3 runs after 1 warmup at 1920 × 1080; shared machine with concurrent sibling builds, 1-minute load average 6.1 for baseline SD, 13.8 for baseline HD, and 24.5 for the combined post-change SD + HD run):

| scene | 320 × 180 before | 320 × 180 after | 1920 × 1080 before | 1920 × 1080 after | shadow map build before / after (320 × 180) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `foundry` | 1164.94 ms | 1070.28 ms (-8.1%) | 43715.5 ms | 45853.2 ms (+4.9%) | 31.52 ms / 12.73 ms |
| `harbor` | 240.56 ms | 227.89 ms (-5.3%) | 7296.2 ms | 7234.4 ms (-0.8%) | 20.73 ms / 10.97 ms |
| `lightkeeper` | 576.51 ms | 535.83 ms (-7.1%) | 18437.5 ms | 18148.0 ms (-1.6%) | 16.12 ms / 7.16 ms |
| `stormwatch` | 535.50 ms | 450.61 ms (-15.9%) | 29057.3 ms | 29415.7 ms (+1.2%) | 27.34 ms / 21.24 ms |

At 1920 × 1080, standalone `SoftwareShadows` construction dropped from 258.02 / 131.08 / 91.84 / 217.94 ms (single-threaded 2048 / 1280) to 12.49 / 10.71 / 7.54 / 30.84 ms (parallel 2048 / 1024; 12.05 / 10.15 / 7.46 / 11.83 ms in an earlier 3-run pass under load 30.1).

## Limits

- A live mesh takes about three times its size in GPU memory, one copy of its pages for each submission in flight.
- A change copies whole pages. Edits scattered one vertex to a page copy 256 vertices each.
- A page of triangles that refers to more than 32 pages of vertices is bounded by the whole mesh and never culled.
- A live mesh on an entity with a `uv` mapping or a mirrored scale is baked whole on each change. Pitch, roll and scale are kept up a page at a time.
- Indirect light, emitter fits and anything else prepared from geometry see the surface of the last `settle()`. The GPU path tracer rebuilds its acceleration structure for a changed live mesh.
- On Metal a draw with a modeling display is drawn twice, and its detail levels are not used. Reflections show the plain material.
- Modeling views apply to opaque surfaces. A shading other than `scene` makes a transparent material opaque for the view. Strands ignore them.
- Wireframe and the red of `uvCheck` come from screen derivatives on Metal and from the triangle on the software renderer. The two agree to within a pixel, not bit for bit.
- A wireframe so dense that lines fall closer than a pixel fades toward an even darker tone.
- Two walls closer together than about a hundred-thousandth of their distance from the camera can show the far one through the near one in a modeling view.
- At most 8 rings and 8 planes a draw, and 16 pictures a sheet.
- In Studio the view applies to the one selected object, and the camera's post effects, such as bloom and grading, still apply to it.
- On the software renderer, `SoftwareShadows` matches Metal's map sizes (`2048 × 2048` near and explicit far, `1024 × 1024` automatic far) and uses a 4-tap rotated bilinear PCF filter matching Metal (`(0.72, 0.32)` near and `(0.87, 0.38)` distant, with Y flipped for software coordinates and receiver-plane slope clamping) (see `Docs/Shadows.md`).
- On the software renderer, opaque surfaces do not run a 2 × 2 quad normal-variance roughness-broadening pass (only lakes do), and `SoftwareSurface.applyWeather` on `skin` without a `SkinFilm` uses unscaled wetness where Metal scales by `0.44` (outside `waterFilm`, which receives raw wetness on both backends). `waterFilm` is not applied in the CPU path tracer (`RayRenderer`).
- Coastal spectral ocean (`hasCoastalSurface`) remains in `SoftwareCoast` with straight-ray bed transmission and its shelter contract. Non-spectral ocean does not run the tile-local 2 × 2 quad `normalVariance` and 4-tap reflection filter pre-pass (enabled for lakes only).
- Lake normal maps differ slightly between software `aniso4` (up to 4 taps) and hardware anisotropic filtering on Metal, and software bloom computes in `Float` while Metal's post chain stores intermediate bloom targets in `rg11b10Float` and `rgba16Float`.
- Because `SoftwareBloom` matches `MetalPost.composite`, disabling `bloom` also disables the linear-RGB `antialias` pass.
- In Studio's `Rendered` viewport mode and path-traced `previewAsset`, modeling shading overrides (`clay`, `matcap`, `normals`, `uvCheck`, `cavity`, `wireframe`, `flat`) and raster-only post effects (such as bloom) are not applied. In Mesh Edit mode, `Z` / `Shift+Z` stays bound to X-ray; use the header button to toggle `Rendered`. Toggling back to `Raster`, dragging/flying, or changing exposure/EDR/clamp/denoise/bounces discards accumulated progressive history and restarts at 1 sample when resumed.
