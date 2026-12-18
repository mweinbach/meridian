# Modifiers

A shape's `edits` stack (see [Polygon modeling](PolygonModeling.md)) also takes non-destructive modifiers: booleans against other assets, decimation, repair, UV unwrapping, coplanar cleanup, spin and path sweeps, bend, twist and taper, and displacement. They are ordinary stack entries. They save with the recipe, rerun when anything they read changes, and rebuild the same mesh bit for bit from the same saved scene. Each JSONL block below is run by `ModifiersDocTests`, which also checks the numbers quoted in the prose.

## A notched block that follows its cutter

```jsonl
{"op":"shape","name":"cutter","kind":"box","radius":0.5,"height":1}
{"op":"shape","name":"block","kind":"box","radius":0.5,"height":1,"edits":[{"kind":"boolean","mode":"difference","operand":"cutter","offset":[0.5,0.5,0.5]},{"kind":"bevel","select":{"kind":"sharp"},"amount":0.02}]}
{"op":"put","name":"Block","mesh":"block","position":[0,0.5,0]}
{"op":"shapeTopology","name":"block","upTo":1}
{"op":"shape","name":"cutter","kind":"box","radius":0.75,"height":1.5}
{"op":"shapeTopology","name":"block","upTo":1}
{"op":"shapeDependencies","name":"cutter"}
{"op":"shapeRename","name":"cutter","to":"knife"}
```

The cutter is a unit cube moved half a unit along each axis, so it bites one corner off the block. The boolean result is merged back into polygons: three L-shaped hexagons, three untouched squares and the three squares of the notch, 9 faces on 14 vertices, volume 0.875. Every edge is sharp, so the bevel that follows rounds them all. Rebuilding `cutter` 1.5 units wide rebuilds `block` with it, and the notch grows to 0.75³: volume 0.578125, still 9 faces. `shapeDependencies` lists `block` as the shape that reads `cutter` and `Block` as the entity that would change. Renaming `cutter` to `knife` rewrites the operand in `block`'s stack. `shapeRemove` on `knife` would now be refused with `Shape knife is still used by shapes block`.

## A ring spun from a profile, roughened and reduced

```jsonl
{"op":"shape","name":"ring","kind":"plane","radius":0.05,"height":0.1,"segments":3,"edits":[{"kind":"transform","rotation":[1.5708,0,0],"offset":[0.3,0,0]},{"kind":"spin","count":24},{"kind":"displace","mode":"noise","amount":0.01,"size":0.05,"seed":3},{"kind":"decimate","ratio":0.5}]}
{"op":"shapeTopology","name":"ring","upTo":2}
{"op":"shapeTopology","name":"ring"}
```

A 10 cm square plane, stood upright and moved 30 cm out, is the profile. A full `spin` about +Y in 24 steps sweeps its 12 border edges into a closed torus of 288 quads with Euler characteristic 0. A loose profile has no faces around it, so a full turn leaves only the walls, oriented outward. `displace` pushes each vertex along its normal by up to 1 cm of fractal value noise with 5 cm features. `decimate` then keeps half of the 576 triangles: 288 triangles on 144 vertices, still one closed shell.

## Bent spokes in a radial array

```jsonl
{"op":"shape","name":"spoke","kind":"box","radius":0.02,"height":0.6,"edits":[{"kind":"loopCut","select":{"kind":"nearest","element":"edge","point":[0.02,0,0.02]},"count":11},{"kind":"deform","mode":"bend","axis":"y","normal":[1,0,0],"sweep":0.6},{"kind":"array","mode":"radial","axis":"z","count":6,"pivot":[0,-0.3,0]}]}
{"op":"shapeTopology","name":"spoke"}
```

Eleven loop cuts give the 60 cm bar twelve rings to bend through. `deform` bends it by 0.6 rad toward +X, keeping lengths along the bar. The radial `array` places six copies about the Z axis through the bar's foot: six shells, 300 faces in all.

## A cube cleaned up and unwrapped by seam selection

```jsonl
{"op":"shape","name":"panel","kind":"box","radius":0.5,"height":1,"edits":[{"kind":"subdivideEdges","count":2},{"kind":"triangulate"},{"kind":"limitedDissolve"},{"kind":"unwrap","mode":"seams","select":{"kind":"union","of":[{"kind":"box","element":"edge","low":[-1,0.49,-1],"high":[1,0.51,1]},{"kind":"box","element":"edge","low":[-1,-0.1,-1],"high":[1,0.1,1]}]}}]}
{"op":"shapeTopology","name":"panel","upTo":2}
{"op":"shapeTopology","name":"panel"}
{"op":"inspectMesh","source":"panel"}
```

Splitting every edge in three and triangulating leaves 60 triangles. `limitedDissolve` merges faces that lie within 5° of each other and drops the points left in the middle of straight borders, giving back the six quads on eight vertices. `unwrap` cuts seams along the four top edges and the four vertical edges, found by an edge selector, and lays out two charts: the lid, and the bottom with the sides folded out like a cross. Both flatten without distortion, and `inspectMesh` reports angle and area distortion of 1 with no overlap.

## Stack entries

All distances are metres and all angles radians. `select` defaults to the whole mesh.

| kind | fields | effect |
| --- | --- | --- |
| `boolean` | `operand`, `operandPart`, `mode` `union` / `difference` (default) / `intersection`, `offset`, `rotation`, `scale`, `part`, `merge` | combines the mesh with a placed shape, mesh, model or one model part, exactly. The operand is scaled, rotated (XYZ Euler) and moved, in that order. Fails when the result would be empty or the operand is open. |
| `decimate` | `ratio` or `count` triangles, `amount` maximum error, `angle`, `lock`, `quads` | quadric-error edge collapse that never flips a face. Boundaries, UV seams, sharp edges, part borders and edges bent more than `angle` stay. `"quads":true` pairs the resulting triangles back into quads wherever `trisToQuads` would with its defaults (bend at most 0.7 rad, convex, same part, matching UVs, no crease or sharp edge between). |
| `voxelRemesh` | `size`, `resolution` or `count` quads, `angle`, `project`, `smooth`, `adaptivity`, `axis`, `shell`, `transfer` | rebuilds the whole mesh as an even all-quad skin that is closed and manifold, carrying parts, UVs, sharp edges and creases over unless `transfer` is false. Takes no `select`. See [Remeshing](Remeshing.md). |
| `repair` | `amount` weld distance, `count` largest hole in edges (default 4096), `orient` (default true) | welds, fills holes and winds shells outward. As the first entry of a `mesh` shape it mends the source triangles before they are welded into polygons, so a scan with flipped or doubled faces still loads. |
| `unwrap` | `mode` `charts` (default) / `angle` / `seams`, `select` seam edges, `seams` vertex pairs, `angle`, `stretch`, `count` relaxation rounds, `resolution`, `margin` | replaces the UVs with a packed conformal layout. Seams come from an edge selection, explicit vertex pairs, or both. |
| `limitedDissolve` | `angle` (default 5°), `select` | merges neighbouring faces of one part that bend less than `angle` from the region's first face, across edges that are not sharp, creased or UV seams, then removes straight-border points. |
| `quadRemesh` | `count` quads or `size` edge length, `adaptive`, `sharp`, `angle`, `axis` symmetry, `guides`, `density`, `select`, `amount` | rebuilds the surface as a cage of quads whose loops follow its shape; see [Quad retopology](Remeshing.md#quad-retopology). Selected edges become guides, and selected faces or vertices get quads `amount` times finer. |
| `spin` | `normal` axis (default +Y), `pivot`, `sweep` (default 2π), `count` steps (default 12) | sweeps selected faces, or open boundary edges, about an axis. Points on the axis are shared. |
| `extrudeAlong` | `path` offsets from each region's centroid, `sweep` twist, `amount` end scale | sweeps selected faces along a path, framing each step by rotation-minimising frames. |
| `deform` | `mode` `bend` / `twist` / `taper`, `axis`, `sweep` or `amount`, `normal`, `pivot` | bends by `sweep` toward `normal` keeping lengths along `axis`, twists by `sweep` about the axis line through `pivot`, or scales across the axis toward `amount`, growing over the selection's extent. |
| `displace` | `mode` `noise` / `texture`, `amount`, `size`, `seed`, `count` octaves, `texture`, `midlevel`, `select` | moves vertices along their normals by fractal value noise or a texture's mean channel at the vertex UV, less `midlevel`. |

Existing kinds gain optional fields:

| kind | fields | effect |
| --- | --- | --- |
| `mirror` | `clip` | cuts away what crosses to the far side of the plane before reflecting, keeping the side the mesh's centroid lies on; the halves then weld on the plane |
| `array` | `mode` `linear` / `radial`, `scale` step, `sweep`, `axis`, `pivot` | each copy also scales by `scale`; radial copies turn about `axis` through `pivot` (default Y through the origin), `sweep` in total (default 2π) |
| `solidify` | `side` −1…1, `even`, `rim` | puts the shell inside (−1, default), centred (0) or outside (1); `even` keeps the thickness from face to face at corners; `"rim":false` leaves open boundaries open |
| `subdivide` | `count` 1–6 | already a stack entry: Catmull-Clark levels |

`shapeModifiers` returns these fields and modes for any kind, so an editor that lists kinds generically finds the new ones next to the old.

## What survives a triangle operation

Booleans, decimation and repair work on triangles. The stack converts back to polygons afterwards:

- **Polygons.** A boolean remembers which original face each triangle came from and merges triangles of one face back together, across edges whose UVs agree, once the cut's own straight-border points are folded away. A cube cut by a cube gives back clean n-gons, not a triangle fan. `"merge":false` keeps the triangles. Decimation re-merges coplanar triangles; with `quads` it also pairs curved triangles into quads. Halving a Catmull-Clark sphere (24 segments, one level) leaves 0.3% of its faces quads by default and 57.7% with `quads`; a quad grid bent across both axes goes from 0.7% to 74.5%. The flag is off by default, so saved stacks rebuild exactly as before. Repair welds by position and recovers quads the same way `PolyMesh(Mesh)` does.
- **Parts.** Each face keeps its part. Faces from a boolean operand take the edit's `part`, or the operand's own when `part` is absent. Decimation keeps part borders.
- **Sharp edges.** These are recomputed from the result's normals: the boolean cut, and any edge bent more than about 1.8°, is sharp.
- **UVs.** Both boolean sides keep their UVs. Decimation and repair keep UV seams. Unwrap replaces UVs, and a face whose corners land in two charts is split into its triangles.
- **Lost.** Creases on faces a boolean, decimation or repair rebuilt, and, without `quads`, quads that a decimation turned into triangles off the flat regions. Crease after the boolean instead.

## Dependencies

A shape reads its `source` (which may be another shape), its boolean operands and its displacement textures, disabled entries included. When one of those changes, every shape that reads it rebuilds, operands before readers, and entities drawing them pick up the new meshes. A shape that cannot rebuild stops the change: `Shape block, which reads cutter, no longer builds: …`. The same order is used when a scene loads.

A shape may not read itself, directly or through others. The refusal names the loop, with each arrow meaning "reads": `Shapes form a dependency cycle: cutter → slab → block → cutter`. A missing operand is named with its edit: `Edit 0 (boolean): no shape, mesh or model named nothing`. A saved scene with either fails to load with the same message.

`shapeRename` renames a shape and updates every source, boolean operand and entity that uses it, or changes nothing. `shapeRemove` refuses while anything reads or draws the shape and names the users.

A `mesh` shape's `source` may be a model: `sourcePart` picks one part by zero-based index or by material name. A model with several parts and no `sourcePart` is refused with the parts listed. Another shape can be a source too; it hands over its polygons unchanged (see [Polygon modeling](PolygonModeling.md#how-a-stack-runs)). `sourcePart` and hair shapes are refused there.

## Caching

Every step's result is cached under a 128-bit digest of the base, the encoded edits up to that step and the exact contents of every operand and texture they read. Changing a late entry reruns the stack only from the first changed step. A disabled entry adds nothing to the key, and a shape source is keyed by the exact polygons it hands over, so neither can return a stale mesh. The cache is process-wide, holds about 384 MB, and evicts least recently used entries. A hit is the mesh the step would have built. `PolyStackCache.shared.isEnabled = false` turns it off, and the results stay the same.

## Measured costs

Release build, Apple silicon, `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter PolyModifierBenchmarks`:

| step | time |
| --- | --- |
| `boolean` difference of two 101,760-triangle spheres, then a `part` entry, cold | 0.42 s |
| the same stack with only the `part` entry changed | 0.044 s |
| the same stack rebuilt unchanged | 0.028 s |
| the operand sphere changed: operand and reader rebuilt | 0.54 s |
| the same stack with the cache off | 0.67 s |
| `PolyMesh(Mesh)` of a 261,120-triangle sphere, with quad recovery | 0.33 s |
| `PolyMesh.mesh()` of the resulting 131,072 quads | 0.060 s |

The boolean result has 51,654 polygons on 103,712 triangles.

## Agent operations

- `shape`, `shapeEdits` and `shapeTopology` take the new kinds and fields in `edits`. `shape` also accepts `sourcePart`.
- `shapeDependencies` lists what a shape reads, the shapes that read it, and the entities that would change.
- `shapeRename` with `name` and `to`, and `shapeRemove` with `name`.
- `shapeModifiers`, optionally with `kind`, describes kinds, their fields and modes.
- `unwrapMesh` accepts `seamSelect`, an edge `PolySelector` resolved on one part's welded polygons, alongside `seams`.

All of these work inside worker drafts.

## Swift API

`PolyMesh.applying(_:inputs:)` runs a stack with `PolyModifierInputs` holding operand polygon meshes and textures by name. `ShapeRecipe.polygons(source:inputs:upTo:)` and `build(source:inputs:)` pass them through. `ShapeRecipe.references` and `dependencies` list what a recipe reads. `ShapeDependencies.order(_:)` sorts shapes so operands come first and throws on a cycle. `Game.shapePolygons(_:upTo:)` resolves everything from the scene. `Game.shapeDependants(of:)`, `renameShape(_:to:)` and `removeShape(_:)` manage the graph.

## Limits

Spin and extrude-along take 1–1024 steps, and noise takes 1–8 octaves. A full-turn spin must sweep a loose profile: faces still joined to the rest of the mesh, or open edges, would meet themselves. Boolean operands must be closed. Modifier fields are optional, saved only when used, and rejected on load when they do not belong to their kind.
