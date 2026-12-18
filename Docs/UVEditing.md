# UV editing

A shape's texture layout is edited with entries in its polygon stack, like any other modeling step. Seams are saved on edges. Unwrap, project, relax, transform, align, straighten, stitch, split, weld, pack and set texel density are stack kinds. One engine function runs each, and the agent and Studio call the same one with the same fields. `uvLayout` measures a layout island by island and draws it as a picture.

Every example below runs as agent operations. Use them with `meridian call`, a JSONL script or the MCP tools. The repository test `UVEditingDocTests` runs each block in this file.

## A pipe cut into sleeves

```jsonl
{"op":"shape","name":"pipe","kind":"cylinder","radius":0.1,"height":4,"segments":16,"edits":[{"kind":"loopCut","select":{"kind":"nearest","element":"edge","point":[0.1,0,0]},"count":7}]}
{"op":"shapeEdits","name":"pipe","action":"append","edits":[{"kind":"seam","select":{"kind":"sharp"}},{"kind":"seam","select":{"kind":"loop","of":[{"kind":"nearest","element":"edge","point":[0.1,0.25,0]}]}},{"kind":"seam","select":{"kind":"loop","of":[{"kind":"union","of":[{"kind":"nearest","element":"edge","point":[0.0981,-1,0.0195]},{"kind":"nearest","element":"edge","point":[0.0981,0,0.0195]},{"kind":"nearest","element":"edge","point":[0.0981,1,0.0195]}]}]}},{"kind":"uvUnwrap"}]}
{"op":"uvLayout","name":"pipe","islands":0,"png":"pipe-layout.png"}
```

The cylinder is 4 m long and 0.1 m in radius, with 16 sides and seven loop cuts, so it has rings every half meter. The first `seam` marks the two rims, which the cylinder brings in as sharp edges. The second marks one straight line down the side: the loop through a lengthwise edge. The third marks the rings at y = -1, 0 and 1. The point given is the middle of the first side edge, so `nearest` picks the ring edges rather than the lengthwise ones. `uvUnwrap` cuts only at marked seams, because seams exist. It lays the 64-face sleeves and the two caps flat and packs them.

`uvLayout` reports 6 islands, 88 seams, 0 flipped triangles, 0 overlap and coverage 0.703. Stretch, angle distortion and area distortion are all 1.000 to six places, because a cylinder cut down its side unrolls without bending. The picture shows four upright 0.63 × 1 rectangles turned to fit, with the two caps in the corner. Seams are drawn in orange.

## A crate with a larger lid

```jsonl
{"op":"shape","name":"crate","kind":"box","radius":0.5,"height":1,"edits":[{"kind":"bevel","amount":0.06,"count":2},{"kind":"uvUnwrap"}]}
{"op":"shapeEdits","name":"crate","action":"append","edits":[{"kind":"uvTransform","select":{"kind":"island","of":[{"kind":"nearest","element":"face","point":[0,0.5,0]}]},"uvScale":[1.5,1.5]},{"kind":"uvPack","mode":"keep","margin":8,"rotate":"any","locked":{"kind":"nearest","element":"face","point":[0,-0.5,0]}}]}
{"op":"uvLayout","name":"crate","color":"stretch","checker":true,"islands":6,"png":"crate-layout.png"}
{"op":"shapeEdits","name":"crate","action":"append","edits":[{"kind":"uvDensity","amount":300}]}
{"op":"uvLayout","name":"crate","islands":0}
```

The box has 2-segment bevels on every edge and 78 faces. No seam is marked, so `uvUnwrap` grows charts by facing. It gives six islands, one per side with its share of the bevel, packed at 347 texels per meter on a 1024 texture (coverage 0.651). The second line scales the top's island by 1.5 about its center. It then packs again with `keep`, so the top stays 1.5 times as dense as the other sides. The bottom's island is locked, so it keeps its place and its 347 texels per meter. The free islands are fitted around it with an 8-texel margin. The report lists the top at 508 texels per meter and the four sides at 339, with density spread 1.5 and coverage 0.754. `uvDensity` then scales every island about its own center to 300 texels per meter. Shrinking in place leaves no overlap and nothing outside the square. Coverage falls to 0.485 and the density spread returns to 1.000.

## Models and meshes from files

A GLB model or a mesh asset is not a stack, so it cannot take UV edits directly. Make a shape that wraps it, then edit that shape:

```
{"op":"shape","name":"barrelShape","kind":"mesh","source":"barrel"}
{"op":"shapeEdits","name":"barrelShape","action":"append","edits":[{"kind":"uvUnwrap"}]}
```

`shapeEdits` or `uvLayout` on the asset's own name fails with: `barrel is a model or mesh asset, not a shape. Polygon edits and texture layouts work on shapes: make one with {"op":"shape","name":"barrelShape","kind":"mesh","source":"barrel"} and use that name`.

## Seams

A seam is a saved edge attribute, like `sharp` and `crease`. The edge list is written in the scene only when some edge is marked, so older scenes load unchanged. Seams survive later edits:

- Edits that keep an edge, or cut it in pieces, keep its seam on every piece.
- Subdivision keeps it on both halves of a split edge.
- Bevel keeps untouched seams, keeps seams shortened at one or both ends, carries beveled seams along one deterministic rail of each strip, and connects them across corner patches.
- Decimate tracks marked seam chains along edge collapses and writes the surviving chains back onto the rebuilt mesh without marking unmarked edges.
- Dissolve and face joins never merge faces across a seam.

`unwrap` (the modifier) and `uvUnwrap` cut at marked seams by default when any are marked. With none marked they grow charts by facing.

| `seam` mode | Effect on the selected edges |
|---|---|
| `mark` (default) | mark them |
| `clear` | clear them |
| `islands` | mark those where the texture coordinates already break, so a layout from a file or a projection becomes seams |
| `sharp` | mark those flagged sharp |

### What keeps seams

Measured on a unit box with 7 cross seams (and the same box subdivided twice to 28 seams for deformers and decimation):

| Stack kind | Effect on seams | Measured (before -> after) |
|---|---|---|
| `transform`, `flip`, `repair`, `triangulate`, `trisToQuads` | kept on the same edges | 7 -> 7 |
| `smooth`, `cast`, `deform`, `displace`, `lattice`, `limitedDissolve` | kept on the same edges | 28 -> 28 |
| `subdivide`, `subdivideEdges` | kept on every split piece | 7 -> 14 |
| `loopCut` | kept on every cut piece | 7 -> 9 |
| `extrude`, `inset` | kept on original and offset edges | 7 -> 9 |
| `split` | kept on both sides of the split | 7 -> 9 |
| `weld` | kept, merging coinciding split edges | 9 -> 7 |
| `mirror`, `array`, `solidify`, `wireframe` | kept and copied onto added sides or copies | 7 -> 14 |
| `bevel` | kept; carried along rail `count / 2` and across corner patches | 7 -> 11 (`count` 1), 7 -> 17 (`count` 2, 3) |
| `decimate` | kept along surviving seam chains | 28 -> 14 (50%), 28 -> 13 (20%) |
| `boolean` | kept on surviving edges and split onto pieces of cut edges; the cut line becomes sharp | 7 -> 8 (one edge notched by a cylinder) |
| `quadRemesh`, `voxelRemesh` | rebuild topology; `quadRemesh` carries UVs, parts, sharp edges, creases and seams when `transfer` is true (also in Studio's Quad remesh panel); `voxelRemesh` carries them by default; see `Docs/Remeshing.md` | via `transferAttributes` |

**Bevel rule.** An edge left alone keeps its seam; an unbeveled edge shortened at one or both ends keeps its seam (and crease and sharpness) on the surviving piece. A beveled seam edge becomes a strip of `count` quads between the edge's lower-numbered half-edge side (rail 0) and its twin's side (rail `count`). The seam runs along rail `count / 2` (rail 0 for `count` 1, the center rail for even counts, and the middle rail nearer rail 0 for odd counts), so the choice is always the same for the same input. Around each touched corner with two or more incident seams (or at least one interior seam on a boundary vertex), the vertex fan is divided into local sectors separated by the input seams. Strip quads before `count / 2` join rail 0's sector and the rest join rail `count`'s sector. On a fanned cap, each cap triangle takes its outer edge's sector and spokes between different sectors become seams. On a single-polygon cap, the cap takes the sector holding the most of its boundary edges (ties to the lowest sector) and boundary edges bordering other sectors become seams. Shared strip rows and two-edge openings mark any edge whose two sides have different sectors.

**Decimate rule.** Marked seams, sharp flags and crease weights are all passed to quadric decimation as tracked feature edges, and endpoints (degree 1), junctions (degree 3 or more) and flag or weight transitions are locked so chains simplify only along themselves. Collapses that would merge two marked edges across a triangle or push a seam onto an open boundary are skipped. Surviving marks are transferred back onto the welded polygon mesh (seams on interior edges only, and without recomputing sharp flags from normals so smooth part borders stay smooth) before limited dissolve and optional quad recovery, neither of which crosses a marked edge. Unmarked UV splits and sharp edges are never marked as seams. Measured across three shapes before and after `decimate` (followed by `uvUnwrap`):

- Subdivided cross-seam box (`count` 2, 192 triangles): 28 seams -> 14 at 50% (96 triangles) and 13 at 20% (38 triangles); 1 island throughout.
- UV sphere (24 segments, 528 triangles) with one meridian seam: 12 seams -> 12 at 50% (264 triangles) and 6 at 20% (104 triangles); 1 island throughout.
- `Head` form from `Docs/SurfacePainting.md` (15,168 triangles, seams from islands): 714 seams -> 704 at 50% (7,584 triangles) and 621 at 20% (3,032 triangles); 14 islands throughout.

**Stitch rule (refuse).** `uvStitch` refuses any stitch that would leave a closed shell without a cut or collapse a stitched island to zero texture area, leaving the stack unchanged. Before moving coordinates, it merges corner-UV equivalence classes across every already-continuous edge and every chosen edge; if a closed shell `s` touched by the edit has zero remaining UV seam edges (including a box with 11 of 12 edges chosen, because stitching two edges at each degree-3 corner unifies all three corners of that vertex), it fails with `uvStitch cannot close shell <s>: a closed shell must keep one seam chain`. After computing coordinates, if any stitched island that started with nonzero unsigned UV area ends with signed area at most `1e-4` of its unsigned area (such as welding the lone side seam of an open cylinder laid out as a rectangle), it fails and leaves the stack unchanged.

### Bevel and decimate a seamed box

```jsonl
{"op":"shape","name":"beveledCross","kind":"box","radius":0.5,"height":1,"edits":[{"kind":"seam","select":{"kind":"union","of":[{"kind":"nearest","element":"edge","point":[0,-0.5,-0.5]},{"kind":"nearest","element":"edge","point":[-0.5,-0.5,0]},{"kind":"nearest","element":"edge","point":[0.5,-0.5,0]},{"kind":"nearest","element":"edge","point":[-0.5,0.5,0]},{"kind":"nearest","element":"edge","point":[0.5,0.5,0]},{"kind":"nearest","element":"edge","point":[-0.5,0,-0.5]},{"kind":"nearest","element":"edge","point":[0.5,0,-0.5]}]}},{"kind":"bevel","amount":0.08,"count":2},{"kind":"decimate","ratio":0.5},{"kind":"uvUnwrap"}]}
{"op":"uvLayout","name":"beveledCross","islands":0}
```

Beveling with `count` 2 turns the 7 cross seams into 17 seam edges (7 center rails plus corner cap spokes), and decimating to 50% simplifies the mesh to 54 faces and 11 seam edges. `uvUnwrap` keeps the single cross island (1 island, 0 flipped triangles, stretch 1.011, coverage 0.378).

## Selectors

Three selector kinds read the layout. They combine with every other selector (`union`, `grow`, `loop` and so on).

| Kind | Fields | Picks |
|---|---|---|
| `island` | `indices` island numbers, or one selector in `of` | every face of those islands, or of the islands the selector touches |
| `uvBox` | `uvLow`, `uvHigh` (finite, low ≤ high), `element` (face) | elements inside the box in texture space: a face when the mean of its corners is, a vertex when any of its corners is, an edge when the middle of either side is |
| `seam` | none | edges marked as seams |

Islands are numbered in face order: island 0 holds face 0. Two faces are in one island when they share an edge whose texture coordinates agree on both sides and which is not a seam. `uvLayout` reports the same numbers.

## Kinds

Every kind takes the shared `select` (default every face) and refuses fields it does not read. A failing entry names itself and leaves the shape as it was. `within`, `pins` and `locked` are selectors. The faces they reach are used.

| Kind | Fields (range, default) | Effect |
|---|---|---|
| `uvProject` | `mode` planar / box / cylinder / sphere / quads (planar); `normal` (planar, default the faces' mean normal); `up` (planar, default +Y, or -Z looking along Y); `axis` x / y / z (cylinder, sphere; y); `pivot` (cylinder, sphere; the faces' bounds center); `point` (quads: start from the face nearest it); `fit` (true); `within` | one coordinate per corner from the chosen projection, in meters, then fitted into the unit square unless `fit` is false. `box` projects each face along its main axis. `cylinder` and `sphere` unroll around `axis` with the cut behind the pivot. Each face keeps its corners on its own side of the cut, so no face stretches across the layout. A cylinder's caps (faces turned more than 45° toward the axis) are projected flat below the band. `quads` walks quad to quad through opposite sides and lays a grid at the true side lengths. The walk never crosses a seam or a sharp edge, so on a cylinder or a sweep it stays off the caps. Chosen faces that are not quads keep their coordinates. |
| `uvUnwrap` | `mode` seams / charts / organic (seams when any edge is marked); `pins`; `count` relaxation rounds 0...1000 (0); `resolution` 16...16384 (1024); `margin` 0...resolution/4 texels (4) | flattens each chart of the chosen faces. A chart with two or more pinned vertices is solved conformally with those held. A chart with fewer pins is unwrapped freely at the texel density its faces had and centered where it was; one pin is put back in its place. `organic` places automatic seams along concave and less visible (back and underside) polygon edges while keeping user-marked seams and never splitting quads. Unwrapping every face with no pins packs the result (`rotate: any` in `organic` mode). When `shapeEdits` includes `uvUnwrap` or `unwrap`, its reply includes `uv` (`islands`, `stretch`, `coverage`, `overlap`, `flipped`, `outside`). |
| `uvRelax` | `pins`; `count` 1...1000 (20) | moves free points toward each triangle's true shape at the island's own density. No triangle folds. A point moves only when every corner of it is on a chosen face. |
| `uvTransform` | `uvOffset` [u,v]; `uvScale` [u,v], no component within 1e-6 of 0, negative mirrors; `uvRotation` radians, \|r\| ≤ 8π; `uvPivot` (the selection's UV bounds center); `mode` selection / islands (selection); `within` | moves the chosen corners. In `islands` mode each island scales and turns about its own center. One of offset, scale or rotation is required. |
| `uvAlign` | `mode` u / v / auto (auto); `within` | puts the chosen corners on one vertical (`u`) or horizontal (`v`) line through their mean. `auto` takes the way they spread less. |
| `uvStraighten` | `within` | chosen quads become a rectangle grid in place, at their density, turned to sit closest to where they were. Other chosen faces are passed over, though corners they share with the quads move with them. Chosen edges in an open chain become a straight line between the chain's ends, spaced by true edge lengths. |
| `uvStitch` | `mode` island / average (island) | closes seams along the chosen edges. `island` moves the smaller island rigidly onto the larger, mirrored when they wind oppositely, then joins the corners exactly. `average` moves both sides to their midpoints. Refuses without changing the stack if a closed shell would lose every UV seam chain or if a stitched island would collapse to zero net texture area. |
| `uvSplit` | `uvOffset` (beside the island) | separates the chosen faces from their island. Only their corners move. |
| `uvWeld` | `mode` vertices / point (vertices); `within` | `vertices` joins each chosen vertex's corners at their mean. `point` joins every chosen corner at one point. |
| `uvPack` | `mode` equal / keep (equal); `rotate` none / right / any (right); `locked`; `tiles` 1...100 (1); `resolution` 16...16384 (1024); `margin` 0...resolution/4 (4) | packs the chosen faces' islands into the unit square, or `tiles` squares in a row along u. `equal` gives every island one texel density. `keep` keeps their relative sizes. Locked islands stay where they are and keep their space. |
| `uvDensity` | `amount` texels per meter, above 0, at most 1e6 (required); `resolution` (1024) | scales each island that holds a chosen face about its center, so those faces get `amount` texels per meter. |

Corners: a face selection moves its corners. An edge selection moves the corners at both ends, on either side. A vertex selection moves all of the vertex's corners. Any other corner of the same vertex at the same texture point comes along, so an edit never tears an island it was not asked to tear. `within` keeps only corners on its faces, so a vertex on a seam can be moved on one side alone.

## uvLayout

| Field | Range, default | Meaning |
|---|---|---|
| `name` | required | shape key |
| `upTo` | 0...edits, all | measure the stack after this many entries |
| `resolution` | 16...16384, 1024 | texture width in texels, for density, coverage and margins |
| `tiles` | 1...100, 1 | tiles in a row along u |
| `select` | selector, every face | faces measured and drawn |
| `highlight` | selector | faces drawn highlighted |
| `color` | islands / stretch / angle / plain, islands | island tints, a blue-to-red ramp of stretch or of angle distortion, or flat grey |
| `texture` | texture key | texture drawn under the islands |
| `checker` | bool, false | grey checker under the islands |
| `labels` | bool, true | island numbers |
| `edges` | bool, true | every face edge as well as island borders and seams |
| `width`, `height` | 64...2048, 512 and from the window | picture size |
| `low`, `high` | [u,v], both or neither | window; by default it fits the tiles and every island |
| `islands` | 0...1000, 64 | islands listed in the reply |
| `png` | path | also save the picture |

The reply holds `layout`, with these totals:

| Field | Meaning |
|---|---|
| `islands`, `faces` | counts |
| `coverage` | share of the tiles' texels that some triangle covers |
| `overlap` | share of covered texels that more than one triangle covers |
| `flipped` | triangles wound against their island |
| `mirrored` | islands that read as mirror images |
| `outside` | islands that reach past the tiles |
| `seams`, `uvSeams` | marked edges, and inner edges where coordinates break |
| `texelsPerMeter` | over the whole layout |
| `densitySpread` | densest island's texels per meter over the sparsest's |
| `stretch` | root mean square stretch at the layout's mean density, so uneven island sizes count |
| `angleDistortion`, `areaDistortion` | area-weighted means over every triangle: greatest over least stretch, and a triangle's density against its island's |

`perIsland` repeats these for each island, with `low`, `high`, `uvArea` and `surfaceArea`. The picture is also returned as an inline image over MCP.

## Studio

In polygon edit mode, the map button in the edit bar shows the UV editor beside the viewport. Every button and key below makes one entry in the shape's edit stack, the same entry the agent op would add, and one undo step.

- **Canvas.** The unit square is drawn over a checker, or over a texture chosen from the header menu. Islands are coloured by island, stretch or angle stretch, or left plain. Scroll pans. Command or option with scroll zooms, and so does a pinch. Home or the frame button fits the islands.
- **Selection.** Selection is shared with the 3D view both ways, in the current element mode. A click picks the nearest vertex or edge, or the face under the pointer. Shift adds to the selection and command toggles. A double-click or option-click picks the whole island. Dragging on empty space selects with a box. Command-A selects everything.
- **Move, turn, scale.** G, R and S start a move, turn or scale of the selection that follows the pointer. X or U holds it to the u axis, and Y or V to the v axis. Typed digits, minus and backspace give an exact value. Return or a click applies it. Escape, a right click, or leaving the panel cancels it. While dragging, the model in the viewport shows the new layout.
- **Seams.** Seam and Clear mark and clear seams on the selected edges, in either view. Seams from islands marks every island border.
- **Tools.** The panel has buttons for Unwrap, Organic (automatic organic seams), Pack, Relax, From view (a planar projection as the viewport looks), Straighten, Stitch, Weld, Split, Align u, Align v and Pin selection. The UV group of the tool list has these too (including Unwrap organic), plus Turn UVs 90° and Even texel density, with their fields in the inspector (including `organic` under Cut). Unwrap and Relax hold pinned vertices in place.
- **Checker on the model.** While the panel is open, the edited shape is drawn in the viewport with the panel's checker or texture. Seams and stretch show on the model as breaks and uneven squares. The scene itself is not changed.

## How it works

- **Charts and islands.** A chart is a set of chosen faces joined across edges that are not seams. In `charts` mode, faces are first grouped by facing, within 60 degrees of a group's mean. The grouping is decided per polygon, and a polygon moves to its neighbours' group when that group holds more of its edges, so borders follow polygon edges and have no steps. Each group then goes to the mesh unwrapper, which uses a least-squares conformal map and halves a group that cannot lie flat or stays too stretched, as `unwrap` does. If such a cut crosses a polygon, that polygon becomes triangles.
- **Organic mode.** Starting from the user-seam-separated polygon charts, `organic` assigns each uncut interior edge a seam cost weighted by length, concavity (strong discount for concave creases, moderate discount for sharp convex ridges), facing (preferring back `-z` and underside `-y`), and back/underside symmetry midline. Closed shells are split along low-cost necks with a multi-seed geodesic normalized-cut sweep (slowed across low-cost edges, followed by border smoothing). Multiply-connected pieces bridge boundary loops with shortest low-cost primal paths, and handles are opened with a tree-cotree cut. Each disc is flattened with LSCM (or a convex-circle Tutte embedding when LSCM folds or stretches), followed by ARAP and batched symmetric Dirichlet relaxation verified for positive triangle area and non-crossing borders. If stretch stays above target, up to four partial relief slits are tried from the boundary toward the worst-stretch or deepest interior vertex before splitting the chart. Every cut follows polygon edges, so quads stay intact.
- **Pinned unwrap.** A chart with pins is solved as a least-squares conformal map with the pins held. It uses the same conjugate-gradient solver, starting from the pins' mean. The solve runs in a mirror image when the island was wound clockwise, so it keeps its handedness.
- **Relax.** Relaxing lowers the symmetric Dirichlet energy: the sum over triangles of area times the squared size of the map and of its inverse. Each round steps along the cotangent Laplacian's solution of the gradient. The step goes no further than the first root at which a triangle would fold, then backs off until the energy falls. An island that is folded to begin with is first laid flat conformally about its pins. An island with no fixed points is placed back on its old position and size by a least-squares similarity.
- **Packing.** Each island is drawn conservatively into a grid of up to 512 cells across and grown by the margin. Every grid column keeps the runs of rows already taken. An island goes to the lowest place where each of its columns finds a free run, so it can sit under an overhang or inside a ring.
  - The outer search looks for the largest scale at which everything fits. It goes coarse to fine: a quarter-size grid bisected to 1%, then four steps on each finer grid.
  - Islands go largest first, by area or by bounding box. Bounding-box order places a ring before the small islands that can sit inside it. Both orders are tried on the coarse grid and the better one goes on.
  - With `rotate: any`, each island also tries the turn that makes its smallest enclosing rectangle upright and the diagonal turns, besides the quarter turns.
  - Candidate places are scored in parallel over fixed blocks of 32 columns. The score is the island's far edge, then its row, then its column; ties go to the lower turn. The result is the same on every run and machine.
  - With one tile and nothing locked, the old box packer's result is also tried and kept if it reaches a larger scale.
- **Measuring.** A triangle's stretch is the two singular values of the map from its flat shape to its texture image. Coverage and overlap count texel centers. Coordinates snap to 1/16 texel and edges follow the top-left rule, so two triangles that share an edge never both claim a texel.

## Packing against the box packer

The same islands (from `unwrap`) packed by `unwrap`'s box packer and by `uvPack` with `rotate: any`, at 1024 texels and margin 4. Overlap is 0 and density spread is 1.00 in every case.

| Model | Faces | Islands by boxes, coverage | By outlines, coverage |
|---|---|---|---|
| bevelled crate | 78 | 0.651 | 0.651 (both reach the 3 × 2 grid) |
| mug with handle | 293 | 0.570 | 0.691 |
| character (sphere and five capsules) | 756 | 0.660 | 0.751 |
| long bent pipe | 657 | 0.084 | 0.103 |
| character subdivided once | 2848 | 0.695 | 0.729 |
| UV sphere, 128 segments | 8192 | 0.526 | 0.615 |

The pipe's figure is low because, with no seams, charts follow its bends and come out as long wavy strips. Mark seams on a pipe, as in the first example, to get 0.70.

## Costs

Release build on an Apple M5 Ultra (36 cores), measured by `UVEditingTests.testTimings` (`UV_TIMINGS=1`). Times are in seconds, the faster of two runs. Other builds were running on the machine (load average about 70), so packing, which runs in parallel, is slower here than on an idle machine. `uvUnwrap` of every face includes its pack.

| Mesh | Faces | `uvUnwrap` | `uvRelax` 20 | `uvPack` any | `uvProject` box | `uvLayout` | 512 picture and PNG |
|---|---|---|---|---|---|---|---|
| crate | 78 | 0.11 | 0.001 | 0.15 | 0.0001 | 0.010 | 0.007 |
| mug | 293 | 0.23 | 0.002 | 0.46 | 0.0001 | 0.014 | 0.009 |
| character | 756 | 0.47 | 0.007 | 1.17 | 0.0001 | 0.014 | 0.009 |
| pipe | 657 | 0.11 | 0.014 | 0.31 | 0.0001 | 0.004 | 0.005 |
| character subdivided | 2848 | 0.58 | 0.038 | 0.98 | 0.0003 | 0.017 | 0.011 |
| sphere | 8192 | 1.19 | 0.43 | 1.59 | 0.0008 | 0.021 | 0.015 |

Packing time grows with the number of islands and the grid size more than with faces. Projection, transforms, align, weld and stitch are linear in the corners and take well under a millisecond at these sizes. Carrying seams through `bevel` (`count` 2, all edges) on a 384-face box subdivided three times (56 seams) takes 0.005 s; carrying 714 seams through `decimate` (`ratio` 0.5) on the 15,168-triangle `Head` form takes 0.035 s on the same Apple M5 Ultra. On the 2,834-quad Fenling creature cage (fresh uncached run each, including `uvPack` with `rotate: any` in `organic` mode and the `uvLayout` summary, release build on Apple M5 Ultra), `uvUnwrap` takes 2.14 s in `organic` mode (18 islands, RMS stretch 1.033, coverage 69.4%, overlap 0) versus 0.98 s in `charts` mode (167 islands, RMS stretch 1.002, coverage 60.6%).

## Limits

- Packing works on a grid of at most 512 cells across, so gaps narrower than about 1/512 of the square are not used. It does not fill concave space inside an island's own column runs.
- In `charts` mode, a chart the unwrapper must halve turns the polygons along the cut into triangles.
- `uvRelax` keeps every triangle's winding, but it does not stop an island's outline from crossing itself or another island. Check `overlap` in `uvLayout`.
- `uvDensity` scales islands in place. Growing them can make them overlap or leave the square. Run `uvPack` with `mode: keep` afterwards.
- Seams are marked on edges, so a seam between two faces that share no edge cannot be marked.
- `uvStitch` refuses zero-area collapses (including a box with 11 of 12 edges chosen and an open cylinder whose lone wrap-around seam is welded flat), while a partial stitch that keeps positive net area (such as 10 of 12 edges on a box) can still flip individual faces.
- `organic` mode cuts only along polygon edges (keeping quads intact) and weights visibility assuming the model faces `+z` with `+y` up. Small tips such as toes, horn tips or dorsal spines may retain localized stretch to avoid fracturing the layout into many tiny islands, while overall RMS stretch stays near 1.05.
- `decimate` keeps marked seam chains intact, though `uvUnwrap` may still halve a heavily decimated chart whose conformal map folds (observed on a 24-segment UV sphere with all 58 polar-spoke seams marked at 20% triangles, whereas a single meridian seam stays 1 island).

## Swift API

```swift
let shape = try ShapeRecipe(kind: "box", radius: 0.5, height: 1, edits: [PolyEdit(kind: "uvUnwrap")]).polygons()
let metrics = try shape.uvLayout(resolution: 2048)           // UVLayoutMetrics
var options = UVPictureOptions(); options.color = "stretch"
let png = try shape.uvPicture(options).png()                 // UVPicture
let (island, count) = shape.uvIslands()                      // island number per face
```
