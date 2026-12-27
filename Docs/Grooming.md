# Grooming

Grooming shapes authored hair guides (`HairGroom`, saved as `.groom.json`) with the same brush primitives used by sculpting and surface painting. A person brushing in Meridian Studio and an agent calling operations both pass a `GroomStroke` (wrapping `BrushStroke` and a `GroomTool`) into the same engine function, `HairGroom.applying(_:on:)`, so either can save, replay or continue the other's work with identical bytes.

## Worked example

The commands below create a sphere head, generate a hair atlas texture, grow a symmetric cap of guides on the upper hemisphere, inspect a contact sheet, comb the hair back, part it along the center line, clump the tips and trim the lower rim from the right view.

```jsonl
{"op":"reset","terrain":false,"seed":1}
{"op":"shape","name":"Head","kind":"sphere","radius":0.14,"segments":24}
{"op":"generateHairAtlas","name":"HairAtlas","size":512,"seed":5,"color":[0.28,0.13,0.05]}
{"op":"growGroom","name":"Hair","surface":"Head","count":120,"length":0.1,"points":8,"width":0.016,"facing":[0,1,0],"facingMin":0.25,"symmetry":{"mirror":["x"]},"seed":3}
{"op":"groomPreview","name":"Hair","hairTexture":"HairAtlas","views":["front","right","top","threeQuarter"],"width":512,"height":512,"grid":true,"png":"01-grown.png"}
{"op":"groomStrokes","name":"Hair","symmetry":{"mirror":["x"]},"strokes":[{"tool":"comb","brush":{"radius":0.12,"strength":0.9},"path":{"points":[[0.04,0.15,0.08],[0.05,0.16,0.0],[0.05,0.12,-0.1]]}},{"tool":"part","brush":{"radius":0.08,"strength":0.95},"amount":0.025,"path":{"points":[[0,0.15,0.1],[0,0.16,0.0],[0,0.12,-0.1]]}},{"tool":"clump","brush":{"radius":0.06,"strength":0.85},"path":{"points":[[0.07,0.11,-0.12]]}},{"tool":"cut","brush":{"radius":0.04,"strength":1},"path":{"uv":[[0.22,0.52],[0.32,0.52]],"preview":"right"}}],"preview":{"hairTexture":"HairAtlas","views":["front","right"],"width":512,"height":256,"beforePng":"02-before.png","png":"02-after.png"}}
```

A longer example sculpting and grooming a mane on the Fenling head lives at `Examples/Models/FenlingMane.jsonl`.

## Tools

| Tool | Behavior | Extra fields |
| --- | --- | --- |
| `comb` | Moves guide points along the stroke travel (or `direction`), weighted by brush falloff and normalized arc length from root (0) to tip (1), keeping each segment's length and pushing moved points outside the scalp when `collision` is on. | `direction` (optional `[x,y,z]`), `collision` (optional bool, default `true`) |
| `length` | Grows or shrinks guides along their own direction by a signed distance. Tracks the strongest weight seen per guide so overlapping dabs do not pile up. Adds control points when the tip segment exceeds 1.5x the original segment length and removes them when shrinking. | `amount` (signed meters, default `radius * 0.5`) |
| `cut` | Trims guides where they cross the brush so they end there. When `view` is set (automatically populated for picture-aimed paths and Studio drags), cuts along the sight cone and respects occlusion by the surface mesh; otherwise intersects the 3D brush sphere. | `view` (optional `InspectionView`) |
| `puff` | Lifts guides away from the surface near the root along the surface normal, falling off toward the tip while keeping segment lengths and pushing moved points outside the scalp when `collision` is on. | `amount` (optional lift override, default `radius * 0.25`), `collision` (optional bool, default `true`) |
| `smooth` | Relaxes bends inside each guide using arc-length-weighted Laplacian smoothing, keeping roots and segment lengths, and pushing moved points outside the scalp when `collision` is on. | `collision` (optional bool, default `true`) |
| `clump` | Pulls nearby guide tips toward the local weighted tip center inside the brush, distributing motion quadratically from root to tip while keeping segment lengths and pushing moved points outside the scalp when `collision` is on. | `collision` (optional bool, default `true`) |
| `part` | Pushes guides away from the stroke line on both sides along `cross(normal, travel)`. Each guide follows the side its root lies on so strands stay cleanly separated, keeping segment lengths and pushing moved points outside the scalp when `collision` is on. | `amount` (optional push, default `radius * 0.25`), `direction`, `collision` (optional bool, default `true`) |
| `add` | Plants new guides on the surface under the brush at `density` guides per square meter. Interpolates shape (rotated from each neighbor's surface normal to the new root normal), length, width and dynamics from up to four nearest pre-stroke neighbors. Roots sit directly on the surface. | `density` (guides per square meter), `seed` (optional) |
| `delete` | Removes guides whose roots lie within the brush radius. Refuses a stroke that would remove every guide, leaving the groom unchanged. | none |

Every tool preserves these invariants:

- Roots stay on the surface (only `add` creates roots, directly on triangles of `surface`).
- `HairGroom.validate()` passes (1 to 4,096 guides, 2 to 96 points per guide, at most 131,072 total control points, no zero-length segments).
- Deterministic: identical inputs produce identical sorted-key JSON bytes on a single thread across runs and platforms.
- Scale invariant: scaling the surface, groom, stroke positions, radius, `amount` by `s` (and `density` by `1 / s^2`) scales the output within `1e-4` of the object size across scales from `0.01` to `250` (including scalp collision offsets, which are relative to each guide's length).
- Mirror symmetry: mirrored `growGroom` and `add` snap candidate roots within `0.42 * spacing` of a mirror plane onto that plane as a single self-mirrored guide (counted once) instead of leaving a bald strip. Symmetric stroke copies accumulate contributions from pre-dab state, self-mirrored guides stay pinned to their mirror plane(s) after every tool, and mirror pairs sync to eliminate floating-point drift on symmetric scalps.
- Strokes that do not reach any guide (or any surface triangle for `add`) return the groom unchanged.

## Agent operations

### `growGroom`

Plants an initial `.groom.json` asset on a surface and registers it.

- Required: `name` (key), `surface` (mesh, shape, sculpt or model key), `length` (0.00001...10000 m).
- Count or density: `count` (1...4096, default 256) or `density` (0.000001...1e12 guides per square meter). Do not pass both.
- Shape: `points` (2...96, default 8), `width` (0.00001...100 m, default 0.01), `lengthVariation` (0...0.9, default 0), `taper` (0...1), `pinned` (0...1), `response` (0...1), `origin` (`[x,y,z]`, default surface bounds center).
- Direction field: `direction` (`[x,y,z]`), `directionBlend` (0...1, default 0.5), `directionMap` (RGB texture key mapped from `0...1` to `-1...1` by UV), `gravity` (0...4, default 0).
- Region filters: `groups` (integer sculpt face groups or shape/model parts), `selection` (named polygon selection on a shape), `mask` (`true` weights by a sculpt vertex mask), `invertMask` (`true` uses `1 - mask`), `densityMap` (texture key sampled by UV), `densityChannel` (`r`, `g`, `b`, `a`, `luma`), `region` (`{center, radius}` or `{lower, upper}`), `facing` (`[x,y,z]`) with `facingMin` (-1...1, default 0).
- Placement and output: `part` (zero-based model part), `symmetry` (`{mirror, radial, axis, pivot}`), `seed` (nonnegative integer, default 1), `path` (default `@models/<name>.groom.json`), `overwrite` (default `false`), `preview` (`groomPreview` options), `previewOnly` (default `false`).

### `groomStrokes`

Applies 1...256 strokes in order to an existing groom asset, saves the updated `.groom.json`, and updates the live scene.

- Required: `name`, `strokes`.
- Optional: `surface` (defaults to the groom's stored `surface`), `part`, `symmetry` (default for strokes that omit one), `collision` (optional boolean default for strokes that omit `collision`; `true` by default keeps moved points of `comb`, `puff`, `smooth`, `clump` and `part` outside the scalp), `sheet` (contact-sheet `pictures` array or `{pictures, picture}`), `preview` (`groomPreview` options plus `before: true` and `beforePng` to capture matching before/after renders), `previewOnly` (default `false`).
- Each stroke: `tool`, `brush` (`{radius}` in meters or `{pictureRadius}` in 0.001...1 of picture height with a picture path; `strength` 0...1; `falloff`; `hardness` 0...0.99; `spacing` 0.02...100; `pressureRadius`; `pressureStrength`; `symmetry`; `curve`; or raw `samples` as Studio records them), `path` (`points`, `uv`, `imagePixels`, or `pixels`, with `view`, `preview`, `sheet` and `picture`, plus optional `pressure` and `curved`), and optional tool fields `amount`, `density`, `direction`, `seed`, `view`, `collision` (boolean, default `true`).
- Note on aiming: object-space `points` stay where given so strokes aimed at overhanging tips do not snap back onto the scalp. Picture rays hit the front face of `surface` and (except for `add`) fall back to the camera plane through the groom bounds center when crossing hair outside the silhouette.
- Reply: `name`, `path`, `surface`, `beforeGuides`, `guides`, `points`, `moved`, `added`, `removed`, `strokes` (per-stroke report), and optional `beforePreview` and `preview`.

### `groomPreview`

Renders the groom on its surface from named views or a custom angle and remembers the returned `pictures` in the session so subsequent `groomStrokes` can reference them by name (`preview: "front"`).

- Required: `name`.
- Optional: `surface`, `part`, `material` (surface material set key), `hairTexture` (atlas key), `hairColor` (linear `[r,g,b]` or `"#rrggbb"`), `alphaCutoff` (0...1, default 0.34), `views` (`front`, `back`, `left`, `right`, `top`, `bottom`, `threeQuarter`), `yaw` (±6.28), `pitch` (±1.55), `target`, `zoom` (0.25...50), `width` (64...4096, default 768), `height` (default `width`), `shading` (`scene` default, `clay`, `matcap`, `normals`, `uvCheck`), `matcap`, `cavity`, `wireframe`, `flat`, `grid`, `exposure`, `backend` (`software` default or `metal`), `png`.

## How it works

`GroomSurface` wraps a shared `SurfaceTree` with per-triangle smooth normals, UVs, face groups, named selections, vertex masks and a `GroomCollider`. `HairGroom.applying(_:on:)` feeds `stroke.brush.samples` through `BrushSampler` inside `GroomSession`, applying each dab across all `BrushSymmetry.copies` against the pre-dab guide snapshot before restoring exact segment lengths in double precision from root to tip.

**Scalp collision (`GroomCollision.swift`)**: `GroomCollider` precomputes angle-weighted pseudonormals at faces, edges and vertices in ascending triangle order (welding coincident vertex positions by exact IEEE 754 bit pattern so hard edges, booleans and UV seams share edge and vertex normals independent of scale). Inside versus outside works on both closed scalps and oriented open caps, including concave edges. When `collision` is on (default), each dab of `comb`, `puff`, `smooth`, `clump` and `part` checks moved guide points against a scale-relative offset of `min(0.005 * length, 0.25 * arcLength)` and runs up to 4 root-to-tip passes with exact segment-length projection. At corners it collects up to 8 active offset half-spaces over up to 12 inner steps and solves inside their feasible cone so points do not oscillate between walls; if a point lands strictly inside, a front-facing raycast from the previous point supplies the entered feature (so points pushed across a convex lip, thin wall or symmetric ridge resolve against the entered face or ridge edge pseudonormal rather than flipping between faces). On closed surfaces (no boundary edges), a conservative bounding-sphere check and per-point clearance cache skip points provably outside the offset without changing results.

**Mirror-plane placement (`GroomMirror.swift`)**: `add` uses a 3D spatial hash grid sized to the target density (`0.78 / sqrt(density)`) and a `RayBVH` over pre-stroke roots for deterministic 4-nearest-neighbor interpolation, handling both fine meshes (area-CDF sampling) and triangles larger than the brush (in-plane disk sampling). For single-axis mirrored `growGroom`, triangles straddling the mirror plane are included using their exact clipped half-area so the sampled area is not biased near the plane. In both mirrored `growGroom` and `add`, candidate roots within `0.42 * spacing` of a mirror plane are projected onto the plane and surface (via exact triangle-plane edge intersection for one axis, dual raycasts for two axes) and planted once as a self-mirrored guide with symmetrized direction and normal. After every dab on mirrored editing tools, self-mirrored guides keep their on-plane axes pinned, and paired symmetric guides whose roots match within `5e-5` of the initial segment length sync to remove accumulated floating-point drift (without overriding asymmetric surfaces).

## Runtime contacts

**Swept contacts** adds a world-space gap, moving-surface friction and
bounded feedback to dynamic props. Enable **Garments and sheets** to comb
guides over a solved collar. Enable **World collisions** to let the free
knots push a prop. Roots and authored fixed portions stay pinned. See
[swept contacts](Garments.md#swept-contacts) for units, example, query
budgets and diagnostics. Omitting `hair.contactResponse` preserves the
original solver.

In Studio, under **Guide physics**, enable **World collisions** for nearby
solid scene props and terrain. Enable **Garments and sheets** for the
current fixed tick's fitted clothing and simulated sheets. These switches
are independent of local head and shoulder capsules and of the brush
collision option. Both default to off.

```json
{"hair":{"collisions":true,"clothCollisions":true,"damping":0.24}}
```

Both procedural locks and authored mobile guides use these settings.
Attach the groom to the moving head or joint as usual. Roots and authored
pinned sections stay fixed. Contacts sample the moving tips and intermediate
knots in world metres, before render detail selection. Up to 16 rigid
colliders and eight fabric surfaces participate per groom. The fabric
and props move the guides one way by default. Fine rendered fibres between samples
can still intersect thin objects. This feature does not simulate
strand-to-strand contact. See the [moving scene](../Examples/WearableContacts.jsonl)
and [garment layering](Garments.md#panels-hardware-and-contacts).

## Studio

Select a groom entity (or a character entity that owns a child or surface-bound groom) and click the **Groom** button in the toolbar, click **Groom...** in the Hair groom inspector panel, or press `Shift+G`.

- **Tools**: `1` Comb, `2` Length, `3` Cut, `4` Puff, `5` Smooth, `6` Clump, `7` Part, `8` Add, `9` Delete.
- **Brush**: `[` and `]` step radius (`Shift+[` and `Shift+]` step strength); hold `F` and drag to adjust radius (`Shift+F` for strength). Pen pressure modulates radius and strength through `BrushStroke`.
- **Scalp collision**: The **Scalp collision** toggle in the groom panel (default on) sets `GroomStroke.collision`, matching the agent's `collision` field byte for byte.
- **Symmetry and overlays**: `X` toggles mirror symmetry across x; the panel also exposes Y, Z and radial symmetry. The brush ring and symmetry planes are transformed from the groom entity's local space into the surface entity's local space when the groom entity is moved, turned or scaled relative to its surface.
- **Live feedback and undo**: Dragging streams samples into `GroomSession` and presents updated ribbons live. Releasing writes canonical `.groom.json` bytes and pushes one undo step (`Cmd+Z` / `Shift+Cmd+Z`). Edits written by an agent are picked up automatically on disk as undoable steps.
- **Exit**: Press `Esc` (cancels an active `F` adjustment first) or click **Done**.

## Measured costs

Measured in a release build (`swift test -c release --filter 'GroomBrushTests/testCombAndAddSpeedTargets'`) on Apple silicon (Apple M5 Ultra, averaged over 5 runs after warmup):

- `comb` stroke on 4,096 guides of 16 points (580 guides moved, 32-segment sphere): **2.12 ms** with `collision: false`, **2.15 ms** with `collision: true` (1.01x; budget: at most 2x collision-off and 5 ms or less). Before the closed-surface bounding-sphere check (when every point sits inside the surface's bounding sphere), the same stroke with collision on measures **3.84 ms** against **2.01 ms** off (1.91x).
- `add` stroke planting 1,405 guides interpolated from 100 existing guides (32-segment sphere): **7.63 ms** (about 5.4 ms per 1,000 guides; budget: 20 ms or less for 1,000 guides).

## Limits

- At least 1 and at most 4,096 guides per groom, 2 to 96 points per guide, and at most 131,072 total control points (enforced by `HairGroom.validate()`).
- Brush strokes are evaluated on one thread in sample and guide order for byte determinism.
- Scalp collision resolves up to 4 root-to-tip passes per dab with up to 8 active planes and 12 inner steps per point. Very tight acute pockets smaller than the offset (`0.005 * length`) or points moved farther than a segment's reach in one dab may hit the pass cap while keeping exact segment lengths.
- On open caps (surfaces with boundary edges), the signed-distance test uses the nearest feature's angle-weighted pseudonormal; beyond the open rim it does not distinguish an enclosed interior from free space behind the shell, and the closed-surface bounding-sphere skip is disabled.
- Dual-contoured meshes generated by `generateForm` can have slight asymmetry across `x = 0` (for example `fenlingHead` differs by about `3.8e-4 m`, or `6.7e-4` of its size). Because roots stay pinned directly on the surface mesh, off-plane mirrored pairs inherit that mesh asymmetry, while self-mirrored roots sit exactly on `x = 0`.
- When a groom entity is rotated and non-uniformly scaled relative to a separate surface entity, the Studio brush ring displays a circle using the average scale ratio rather than a sheared ellipse.
- `densityMap` and `directionMap` require UVs on the surface mesh.
- **Repeated `cut` scale drift below `1/50` scale.** `cut` and `length` previously clamped short stubs and trailing segments at a fixed `1e-6` floor, producing up to `3.536e-4` of sphere diameter drift across five successive cuts at `1/100` scale (`4.536e-4` at `1/128`, `1.750e-4` at `1/50`, `3.217e-5` at `1/10` with `pinned: 0.5`). Using the minimal valid segment and mobile-rig floor required by `HairGroom.validate()` (`1e-7 + 4 ulp` per segment, scaled for `GroomRig.spans` and `1 - pinned` when `mobile` is true) lowers drift by ~8x to `3.894e-6` at `1/10`, `2.141e-5` at `1/50`, `4.496e-5` at `1/100`, and `5.816e-5` at `1/128` while keeping `validate()` and `build()` passing (`GroomBrushTests/testRepeatedCutScaleDriftBelowOneFiftieth`). Residual drift comes from the absolute `1e-7` segment-length floor in `HairGroom.validate()`.
- **Path-tracing parity.** Both `RayRenderer` (CPU) and `MetalRayRenderer` (Metal, used by Studio's `Rendered` viewport via `Game.scene(aspect:)`) trace double-sided groom ribbon triangles with the shared dual-lobe cuticle response (`CharacterLighting` / `CharacterShader`), alpha cutout, and shadows (`GroomPathTraceTests`). Path tracers sample cutout alpha at mip level 0 (producing slightly crisper feathered tips than mip-filtered raster) and include multi-bounce indirect light from the sky and scalp. Fine strands (`width <= 0.001`, 3-column ribbons) draw as analytical-coverage overlays in `MetalFrame` (not in raster shadow maps), while path tracers intersect them directly and cast fuzzy shadows that can appear speckled at low sample counts.
