# Multiresolution sculpting

A multiresolution sculpt stores a base polygon cage (level 0) together with up to 8 Catmull-Clark subdivision levels (levels 1 through 8). Each level `k >= 1` stores a per-vertex `Float32` displacement vector expressed in the orthonormal tangent frame of the surface subdivided from level `k - 1`. Sculpting at a coarse level or moving, bending, or re-UVing the base cage carries every higher level's detail along with the surface without shearing.

The engine implementation lives in `Sources/Meridian` (`MultiresSculpt.swift`, `MultiresUnsubdivide.swift`, `MultiresReproject.swift`, `MultiresFile.swift`, `MultiresScene.swift`). Studio's sculpt mode (`Sources/MeridianStudio/SculptModeMultires.swift`) and the agent commands (`Sources/MeridianAgent/MultiresCommands.swift`) call those same engine functions.

## A worked example

The test `MultiresDocTests` runs every `jsonl` line in this section inside a fresh workspace and checks the reported counts.

Start from an unwrapped unit box cage (8 vertices, 6 quads) and create a multires sculpt with 3 subdivision levels (386 vertices, 384 quads at level 3):

```jsonl
{"op":"shape","name":"cage","kind":"box","edits":[{"kind":"unwrap"}]}
{"op":"multiresCreate","name":"clay","shape":"cage","levels":3}
```

Raise a bump at the top of level 3, then step down to level 1 (26 vertices, 24 quads) and pull a broader feature outward. Returning to level 3 preserves the fine bump on top of the moved surface:

```jsonl
{"op":"sculptStrokes","name":"clay","level":3,"strokes":[{"brush":"draw","stroke":{"radius":0.25,"strength":0.8},"path":{"points":[[0,0.5,0]]}}]}
{"op":"multiresLevel","name":"clay","level":1}
{"op":"sculptStrokes","name":"clay","strokes":[{"brush":"inflate","stroke":{"radius":0.6,"strength":0.3},"path":{"points":[[0.5,0,0]]}}]}
{"op":"multiresLevel","name":"clay","level":3}
```

Subdivide to level 4 (1,538 vertices, 1,536 quads), push the base cage toward the sculpted shape with `multiresApplyBase`, and inspect the hierarchy:

```jsonl
{"op":"multiresSubdivide","name":"clay"}
{"op":"multiresApplyBase","name":"clay"}
{"op":"multiresInfo","name":"clay"}
```

Attach `clay` to a shape stack with level 1 for the viewport and level 4 for final renders, bake `normal` and `height` maps from level 4 onto level 0 (at 128 pixels for the test), export level 1 as a polygon shape, and undo the last edit on `clay`:

```jsonl
{"op":"shape","name":"display","kind":"mesh","source":"cage","edits":[{"kind":"multires","sculpt":"clay","level":1,"renderLevel":4}]}
{"op":"multiresBake","name":"clay","as":"clayMaps","from":4,"to":0,"size":128,"samples":1}
{"op":"multiresExport","name":"clay","as":"clayLow","level":1,"kind":"shape"}
{"op":"sculptUndo","name":"clay"}
```

## Hierarchy and vertex ordering

- Level 0 is any valid `PolyMesh` (quads preferred; triangles and n-gons become quads at level 1 by standard Catmull-Clark splitting).
- Level-1 quads are ordered by a deterministic breadth-first walk across all shells using topology only. Each level-1 quad holds a `(2^(k-1) + 1) x (2^(k-1) + 1)` grid at level `k >= 1`, indexed by `(orderedQuad, morton(ix, iy))` with fixed ownership on shared corners and edges. Because vertex ordering depends only on topology, moving or skinning the cage never renumbers any vertex.
- Step 0 to 1 evaluates Catmull-Clark rules in `Double`, matching `PolyMesh.subdivided` on creases, boundaries, and n-gons. Step `k - 1` to `k` calls `SculptTopology.catmullClarkEvaluate`.
- Sculpting at level `k` calls `sculpt(at: k)` to hand back a regular `Sculpt`, and `commit(_:at: k)` reads only the 256-vertex pages whose positions, masks, or face groups changed. Stepping down and back up without editing leaves every vertex unchanged within `Float32` precision (typically `<= 1e-6` relative to object size).

## Tangent frame

For every displaced vertex `v` at level `k >= 1`, the right-handed orthonormal frame `(t, b, n)` is computed in `Double` from the smooth subdivided positions `S_k` of `v` and its ordered one-ring neighbors `r_0, ..., r_{m-1}`:

1. Discrete surface normal `n`: normalized sum of incident corner cross products around `v` in `S_k`.
2. Raw tangent `u`:
   - Open border vertex: chord between the two boundary neighbors `r_{m-1} - r_0` (or the single boundary edge if `m == 1`).
   - Interior valence 4: `r_0 - r_2`.
   - Interior valence 3: `2 * r_0 - r_1 - r_2`.
   - Interior valence `m >= 5`: `sum_{j=0}^{m-1} cos(2 * pi * j / m) * (r_j - p)` computed with `SculptMath.sincos`.
3. Gram-Schmidt orthogonalization: `t = normalize(u - n * dot(u, n))` and `b = cross(n, t)`.
4. Relative-scale fallback: degenerate checks compare squared lengths against `1e-24` times the squared local one-ring scale (no absolute scale threshold). If `u` or `n` is degenerate, a deterministic perpendicular axis is chosen from the least-aligned world basis vector.
5. World position is `P_k[v] = S_k[v] + t * d.x + b * d.y + n * d.z`, where `d` is stored as packed `Float32 x 3` (`-0.0` normalized to `0.0`).

## Masks and face groups

Masks and face groups are stored canonically at the level where they were last edited (`maskLevel` and `groupLevel`), using sparse 256-element `SculptPages` that share a single immutable zero page whenever a page is all zero.

- Editing positions at a lower level does not overwrite `maskLevel` or `groupLevel`, so fine masks and groups survive round-trips to coarse levels.
- Viewing or editing at a different level resamples on demand:
  - Masks prolong upward with Catmull-Clark weights and restrict downward by weighted averaging.
  - Face groups inherit upward from the parent face and restrict downward by majority vote, breaking ties toward the lowest group number.
- `deleteHigher` resamples masks or groups down to the new top level if they lived above it. `deleteLower` and `unsubdivide` remap masks and groups through the exact vertex and face bijections.

## Operations

All multires operations share the engine types in `MultiresSculpt` and register through `Catalog.sculptCommands`. Every edit records one entry in `SculptHistory` so `sculptUndo` and `sculptRedo` revert or reapply it in one step.

| Operation | Required fields | Optional fields and ranges |
| --- | --- | --- |
| `multiresCreate` | `name` | One of `shape`, `mesh`, `model` (+ `part`), `sculpt`; `levels` (`0...8`, default `0`); or `unsubdivide` (`1...8`, not combined with `levels` or `source`); `source` (+ `sourcePart`, `maxDistance > 0`, `normalAngle` `5...180` deg default `80`, `includeBase` default `false`, `project` `0...1` default `1`, `smooth` `0...20` default `0`); `path` (default `@models/<name>.sculpt`); `preview`, `previewOnly` |
| `multiresLevel` | `name`, `level` | `level` `0...maxLevel`; `preview`, `previewOnly` |
| `multiresSubdivide` | `name` | `count` `1...8` (default `1`); `preview`, `previewOnly` |
| `multiresDeleteHigher` | `name` | `preview`, `previewOnly` |
| `multiresDeleteLower` | `name` | `preview`, `previewOnly` |
| `multiresApplyBase` | `name` | `preview`, `previewOnly` |
| `multiresUnsubdivide` | `name` | `count` `1...8` (default `1`); `preview`, `previewOnly` |
| `multiresReproject` | `name`, `source` | `part`, `maxDistance > 0`, `normalAngle` `5...180` deg (default `80`), `includeBase` (default `false`), `project` `0...1` (default `1`), `smooth` `0...20` (default `0`); `preview`, `previewOnly` |
| `multiresBake` | `name`, `as` | `from` (default `maxLevel`), `to` (`0 <= to < from`, default `0`), `maps` (default `["height"]`, added to `color`, `normal`, `orm`), `size`/`width`/`height` `64...8192` (default `1024`), `samples` (`1`, `4`, `16`, default `4`), `margin` `0...256` (default `8`), `cageDistance`, `cageLimit`, `hardEdges`, `rays` `1...1024`, `occlusionDistance`, `cavityDistance`, `thicknessDistance`, `curvatureRadius`, `flipGreen`, `bits` (`8` or `16`), `exr`, `path` (default `@textures/<as>`), `overwrite`, `previewOnly` |
| `multiresExport` | `name`, `as` | `level` `0...maxLevel` (default `activeLevel`), `kind` (`"mesh"` default or `"shape"`), `path` (`.obj`, only for `"mesh"`, default `@models/<as>.obj`), `overwrite`, `previewOnly` |
| `multiresInfo` | `name` | `preview` |
| `multiresRecover` | `name`, `checkpoint` | `shape`, `levels`, `maxDistance`, `normalAngle`, `preserveBoundary`, `preserveFeatures`, `featureAngle`, `transferMasks`, `transferGroups`, `transferPaint`, `maxMissFraction`, `memoryMiB`, `preview`, `showMisses`, `previewOnly` |

Existing sculpt commands `sculptStrokes`, `sculptFilter`, `sculptMask`, `sculptGroups`, and `sculptTransform` accept an optional `level` (`0...maxLevel`) when targeting a multires sculpt and switch the active level to it. Passing `level` to a plain sculpt is refused. For edits that rebuild faces, choose **Allow topology edit…** in Studio or supply a new `topologyCheckpoint` on the agent operation. This snapshots the entire hierarchy and edits the active level as a plain surface, with one step for undo. Use **Checkpoints** or `sculptRestore` to recover the original hierarchy after saving and reopening. See [Named checkpoints and topology changes](Sculpting.md#named-checkpoints-and-topology-changes) for detail transfer limits and examples.

## Recovering detail after a topology edit

Select a coarse level in Studio, choose **Allow topology edit…** and remesh. Keep the original checkpoint. On the resulting plain sculpt, open **Multiresolution → Recover detail**. Use the edited surface as the new cage or pick a polygon shape in the same local coordinates. Disable dynamic topology first if using the edited surface. Choose the subdivision count and preview. The overlay mask marks missed vertices. Cancel leaves the edited surface alone. Apply records one undo step back to the topology edit and keeps the checkpoint available after saving and reopening.

After an edit with the checkpoint `before`, the first agent call below previews one new subdivision level. Inspect the report before sending the second call.

```jsonl
{"op":"multiresRecover","name":"clay","checkpoint":"before","levels":1,"maxDistance":0.05,"previewOnly":true}
{"op":"multiresRecover","name":"clay","checkpoint":"before","levels":1,"maxDistance":0.05}
```

The response includes a `recovery` object. Use `showMisses:true` with a `preview` containing `"show":"mask"` to see misses in a picture. `missedPoints` includes up to 64 local positions. Forward mean and maximum error measure every rebuilt vertex against the saved triangles in metres. Reverse error samples up to 8,192 saved vertices in stable order against the reconstructed mesh. A small forward error can coexist with a missing ridge or fingertip. Inspect the reverse error and add levels or refine the cage where detail was lost.

- The saved **finest** displaced surface supplies detail even if conversion happened at level 0. Levels 1 through the requested count (default 1, maximum 8) are projected progressively. Level 0 keeps the edited cage positions. A miss leaves the surface subdivided from the previous level. A new cut gets no invented detail.
- The default reach is 8% of the saved surface diagonal. `maxDistance` sets a positive reach in metres. `normalAngle` is the normal gate in degrees (default 80). Border protection pins the subdivided open border against projection. Feature protection pins crease descendants and treats marked sharp edges as hard creases. `featureAngle` optionally promotes additional bends to full creases.
- `maxMissFraction` defaults to 0.25. Apply refuses zero matches, excessive finest-level misses or excessive saved samples outside reach. A preview can still show these failures. Damaged or plain checkpoints, collapsed cages and requests over the estimated working memory limit fail before publication. `memoryMiB` sets the estimate ceiling (default 1024, maximum 2048). This estimates additional storage and does not measure process memory.
- Mask weights interpolate on matched triangles. Groups take the label under the new face centre. Both layers are stored on the rebuilt finest level. Unmatched samples stay at zero. Compatible UVs and material part numbers fill missing cage attributes only when facing coverage is complete. Existing cage UVs and parts win. Paint using those coordinates and material bindings carries over. Recovery leaves texture pixels and other assets alone. Check the transfer flags and unmatched counts.

Recovery fits a new hierarchy. Use **Restore** for the original cage and displacements exactly. Saved topology conversions need no migration. Plain checkpoints cannot supply subdivision detail.

## Shape stack and skinning

A shape recipe accepts a `multires` edit:

- `sculpt`: name of the multires sculpt asset holding the displacements.
- `level`: subdivision level drawn in the viewport (`0...8`, default the sculpt's active level).
- `renderLevel`: subdivision level drawn for final renders (`0...8`, default `level`).

When `multires` is the last enabled edit on a shape, `buildWithMultires` produces the render `Mesh` directly so meshes above `PolyMesh.maximumTriangles` still draw. `Game.scene(..., forRender: true)` (used by offline frames in `frameScene` and agent `render`) selects `renderLevel` and caches the render mesh separately from the viewport mesh.

On a skinned shape (`SkinBinding`), `ShapeRecipe.cageEditCount` strips trailing `subdivide` and `multires` entries so skinning runs on the lightweight cage first, and `BoundMultires` evaluates subdivision and tangent-space displacement after skinning on the posed cage. A `multires` entry on a bound shape must be the last enabled edit.

If a posed multires viewport draw exceeds `MultiresSculpt.skinnedGeometryLimit` (524,288 vertices), interactive draws (`forRender: false`) clamp down to the highest level at or below that limit and, when the cage has UVs and no explicit normal map is set, lazily bake a 1024x1024 tangent-space normal map from `renderLevel` onto that level via `DetailBake`. Final renders (`forRender: true`) always evaluate the full requested `renderLevel`.

## Reprojection and unsubdivision

- `reproject(from:)` builds a `SurfaceTree` over the target (`Sculpt`, `PolyMesh`, or `Mesh` with welded smooth normals) and projects levels progressively from coarse to fine. Each vertex shoots a first-hit bidirectional ray along and opposite its smooth normal to avoid tunneling through opposing thin walls, falling back to a normal-angle-gated closest-point query (`normalAngle`, default 80 degrees). When the projected level is finer than the hit source face (ratio of mean edge lengths below 0.85, ramped linearly to full weight at 0.55, so a level at the same density as the source stays on it), `reproject` evaluates the smooth surface instead of snapping onto flat triangulated facets, preventing diagonal faceting across stretched non-planar quads: regular interior quads of `Sculpt` and smooth `PolyMesh` targets use the C2 Catmull-Clark uniform bicubic B-spline limit patch, irregular or boundary quads use a quadratic-reproducing Phong patch (`alpha = 0.5`) over Catmull-Clark limit corners, and triangles, n-gons and raw `Mesh` targets use a triangle Phong patch (`alpha = 0.5`). Faces touching `sharp` or creased edges on a `PolyMesh`, triangles with split normals on a `Mesh`, and hits at a ratio of 0.85 or more stay on the flat hit point. Missed vertices take the mean of projected neighbors, isolated spikes are clamped, and six passes halve displacements on any face that would invert.
- `unsubdivide(levels:)` requires a manifold all-quad mesh with Catmull-Clark connectivity. Each step runs a bipartite 2-coloring into `{vertex, face}` vs `{edge}` vertices (interior valence 4, boundary valence 3), then 2-colors `{vertex, face}` across quad diagonals. When both partitions are valid, it picks the one minimizing `sum |deg(face) - 4|` (so a subdivided cube returns to 6 quads), breaking ties by face-center residual and then lowest vertex index. Full creases (`>= 1`), UVs, and parts are preserved, and coarse vertex positions are fitted by 12 damped Jacobi steps. Non-quad or non-subdivided meshes are refused with `ModelingError`.

## Studio

In sculpt mode (`Sources/MeridianStudio`):

- The header shows `Level a/b` ahead of the vertex and face counts for multires sculpts.
- The **Sculpt this** popover includes a **Keep subdivision levels** checkbox (off by default) to create a `MultiresSculpt` directly with up to 8 levels.
- The **Multiresolution** panel provides a level stepper and slider, predicted vertex and face counts for the next level, **Subdivide**, **Unsubdivide**, **Delete higher**, **Delete lower**, **Apply base**, **Export level**, **Reproject** (source picker, **Move base** toggle, **Project**), and **Bake** (high/low level pickers and resolution). On a plain sculpt, the panel offers **Convert to multires**.
- Keyboard shortcuts in sculpt mode on a multires sculpt: `D` or `Page Up` steps up a level, `Shift-D` or `Page Down` steps down a level, and `Control-D` subdivides by one level.
- Every multires edit and brush stroke records a single `SculptStep` undo entry (storing only changed displacement pages via `changedBytes(from:)`). Scene checkpoints retain `multires` maps so undo across checkpoint boundaries restores the exact hierarchy.

## Storage format

Multires sculpts are stored as `SceneAsset(kind: "sculpt", path: "*.sculpt")` files in the scene's sculpt library, sharing a 48-byte little-endian header with the 16-byte content key at bytes `32..<48`. Only files whose content key differs from disk are written on save or draft staging.

- Magic: `"MRDNMRES"` (8 bytes). Plain sculpts keep `"MRDNSCLP"` version 1 untouched. Passing an `MRDNMRES` file to `Sculpt(file:)` returns a `ModelingError` naming the format.
- Version: `1`.
- Payload: binary cage (`PolyMesh` positions, faces, UVs, parts, creases, sharp edges, seams, normal weighting; named selection `groups` are excluded from the file and digest), followed by each level `1...maxLevel` as sparse ascending page indices and raw 256-entry `Float32 x 3` displacement pages (all-zero pages are omitted), followed by optional sparse mask and face-group blocks.
- In-memory loads (undo, `Game.fork()`) reuse `MultiresShelf` (1 GiB LRU budget) keyed by the 128-bit content digest. Topologies above `activeLevel` are built lazily on demand when loading a file.

## Limits

`MultiresSculpt.maximumLevel` is `8`. `MultiresSculpt.maximumVertices` matches `Sculpt.maximumVertices` and `LiveMesh.maximumVertices` at `16,777,216` vertices. Requests above either limit fail before allocating displaced pages.

For a closed genus-0 quad cage (`F_k = F_0 * 4^k`, `V_k = F_k + 2`), the largest base quad count that fits at each level is `floor((16,777,216 - 2) / 4^k)`:

| Target level | Max base quads (closed genus-0) | Vertices at limit |
| --- | --- | --- |
| 1 | 4,194,303 | 16,777,214 |
| 2 | 1,048,575 | 16,777,202 |
| 3 | 262,143 | 16,777,154 |
| 4 | 65,535 | 16,776,962 |
| 5 | 16,383 | 16,776,194 |
| 6 | 4,095 | 16,773,122 |
| 7 | 1,023 | 16,760,834 |
| 8 | 255 | 16,711,682 |

A 6,000-quad cage reaches level 5 (6,144,002 vertices); level 6 would require 24,576,002 vertices and is refused. A 10,000-quad cage reaches level 5 (10,240,002 vertices); level 6 would require 40,960,002 vertices and is refused.

Additional limits:

- `deleteLower` requires the active level to fit within `PolyMesh.maximumTriangles`.
- `skinnedGeometryLimit` is `524,288` vertices for interactive (`forRender: false`) skinned draws; higher levels render in full when `forRender: true` and fall back to a baked normal map interactively when the cage has UVs.

## Measured costs

Measured in a release build (`MERIDIAN_MULTIRES_BENCHMARKS=1 swift test -c release --filter MeridianTests.MultiresBenchmarks/testBenchmarks`) on Apple M5 Ultra (36 cores, 256 GiB RAM). The machine was shared with other builds during measurement. Displacement byte counts listed below are the upper bound if every 256-vertex page is non-zero (`vertices * 12`); untouched pages share a single zero page.

### 1,038,338 vertices (1,014-quad cage, level 5)

| Operation | Measurement |
| --- | --- |
| `draw` dab, ~10k vertices in reach | 1.06 ms/dab (plain `Sculpt`: 0.96 ms/dab), 0.43 ms commit |
| `draw` dab, ~100k vertices in reach | 4.36 ms/dab (plain `Sculpt`: 4.33 ms/dab), 1.73 ms commit |
| Step down 5 to 2 (cached) | 0.29 ms |
| Step up 2 to 5 (cached) | < 0.01 ms |
| Commit edit at level 2 | 0.02 ms |
| Step up 2 to 5 after level-2 edit | 5.88 ms |
| `MRDNMRES` file (one stroke) | 66,380 bytes; encode 0.15 ms; decode 1.01 ms |

### Large cages (cold topology build plus evaluation)

| Cage and level | Vertices | Quads | Max dense displacement bytes | Time |
| --- | --- | --- | --- | --- |
| 6,144 quads, L0 | 6,146 | 6,144 | 73,752 | 0.20 ms |
| 6,144 quads, L1 | 24,578 | 24,576 | 294,936 | 4.59 ms |
| 6,144 quads, L2 | 98,306 | 98,304 | 1,179,672 | 8.23 ms |
| 6,144 quads, L3 | 393,218 | 393,216 | 4,718,616 | 23.74 ms |
| 6,144 quads, L4 | 1,572,866 | 1,572,864 | 18,874,392 | 81.90 ms |
| 6,144 quads, L5 | 6,291,458 | 6,291,456 | 75,497,496 | 299.93 ms (`draw` dab: 1.28 ms/dab, 0.57 ms commit) |
| 6,144 quads, L6 | 25,165,826 | 25,165,824 | refused | exceeds 16,777,216 vertex limit |
| 4,056 quads, L6 | 16,613,378 | 16,613,376 | 199,360,536 | 990.46 ms |

### Reprojection

| Source and target | Target vertices | Mean error | Max error | Missed | Clamped |
| --- | --- | --- | --- | --- | --- |
| `sculpt-head.json` (393,218 verts) onto 1,200-quad retopo cage, L5 | 1,274,882 | 4.06e-6 m | 1.96e-4 m | 0 | 0 |
| 5-fingered `SkinGraph` hand onto same cage, L3 | - | 4.33e-5 m | 3.06e-4 m | 0 | - |

Mean and max errors above are measured against the source's flat triangulated faces; with smooth limit evaluation enabled on oversampled hits, `sculpt-head.json` L5 completes in 0.242 s (Apple M5 Ultra, release) and removes the faceted hatching previously baked from the stretched neck quads (up to 4.66 mm edges and 47.5 degree diagonal bends on the source vs 0.43 mm edges on L5). High-frequency normal roughness (`||n_v - normalize(mean(n_u))||`) across the neck crease (`-0.20 < y < -0.10`, verified by `EdgeMarksAndGrainTests`):

| Target and region | Before (mean / p95 / max) | After (mean / p95 / max) |
| --- | --- | --- |
| Plain dense `head` source, neck (reference) | 0.00341 / 0.02057 / 0.09819 | unchanged |
| `Sculpt` target, neck band | 0.00561 / 0.02403 / 0.20309 | 0.00042 / 0.00174 / 0.01980 |
| `Sculpt` target, tight crease patch (`r = 0.03 m`) | 0.01921 / 0.07333 / - | 0.00082 / 0.00283 / - |
| `PolyMesh` target, neck band | - | 0.00042 / 0.00174 / - |
| Raw `Mesh` target, neck band | - | 0.00148 / 0.00849 / - |

### Skinned per-frame evaluation (2-joint bent arm tube)

| Level | Vertices | Frame time |
| --- | --- | --- |
| L1 | 822 | 0.08 ms |
| L2 | 3,282 | 0.21 ms |
| L3 | 13,122 | 0.47 ms |
| L4 | 52,482 | 1.28 ms |
| L5 | 209,922 | 4.23 ms |

Above `skinnedGeometryLimit` (524,288 vertices), interactive draws (`forRender: false`) clamp down to the highest level at or below the limit and lazily bake a 1024x1024 normal map from `renderLevel` via `DetailBake` when the cage has UVs. Final renders (`forRender: true`) evaluate the full `renderLevel`.
