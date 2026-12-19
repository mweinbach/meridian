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

## A figure from a skin graph

```jsonl
{"op":"shape","name":"body","kind":"skin","skin":{"points":[[0,0.95,0],[0,1.4,0],[0,1.62,0],[0,1.85,0],[-0.3,1.5,0],[-0.58,1.3,0.02],[-0.82,1.12,0.05],[0.3,1.5,0],[0.58,1.3,0.02],[0.82,1.12,0.05],[-0.14,0.86,0],[-0.15,0.48,0.03],[-0.15,0.08,0],[0.14,0.86,0],[0.15,0.48,0.03],[0.15,0.08,0]],"radii":[0.2,0.24,0.07,0.15,0.08,0.065,0.055,0.08,0.065,0.055,0.11,0.085,0.065,0.11,0.085,0.065],"links":[[0,1],[1,2],[2,3],[1,4],[4,5],[5,6],[1,7],[7,8],[8,9],[0,10],[10,11],[11,12],[0,13],[13,14],[14,15]],"names":["pelvis","chest","neck","head","upperArm.L","forearm.L","hand.L","upperArm.R","forearm.R","hand.R","thigh.L","shin.L","foot.L","thigh.R","shin.R","foot.R"]}}
{"op":"shapeTopology","name":"body"}
{"op":"shape","name":"smoothBody","kind":"mesh","source":"body","edits":[{"kind":"subdivide","count":2}]}
{"op":"shapeTopology","name":"smoothBody"}
{"op":"skeleton","name":"bodyBones","fromShape":"body"}
```

A `skin` shape wraps a graph of points, radii and links in a cage of quads. These sixteen points make a pelvis, chest, neck and head on the x = 0 plane, with two arms and two legs. The cage has 142 quads on 144 vertices, closed with Euler characteristic 2, and it is mirrored across x = 0 because the graph is. The `mesh` shape `smoothBody` reads it as a source and subdivides it twice: 2,272 faces, every point of the graph between 0.91 and 1.01 of its radius from the surface. The head, radius 0.15 at y = 1.85, is 0.30 across at its point and reaches y = 2.0. The cage itself is larger than the radii, so that the subdivided surface, which shrinks inside it, lands on them. `skeleton` with `fromShape` makes one joint per point, named by `names` and rooted at the chest, the point whose farthest point along the links (a foot) is nearest. Bind it as in [Rigging](Rigging.md).

## A pebble wrapped, smoothed and pinched

```jsonl
{"op":"shape","name":"ball","kind":"sphere","radius":0.5,"segments":32}
{"op":"shape","name":"pebble","kind":"box","radius":0.5,"height":1,"edits":[{"kind":"subdivide","count":2},{"kind":"shrinkwrap","operand":"ball"},{"kind":"smooth","mode":"cotangent","count":20,"preserve":true},{"kind":"lattice","grid":[2,2,2],"offsets":[[0,0,0],[0,0,0],[0.2,0,0.2],[-0.2,0,0.2],[0,0,0],[0,0,0],[0.2,0,-0.2],[-0.2,0,-0.2]]}]}
{"op":"shapeTopology","name":"pebble","upTo":2}
{"op":"shapeTopology","name":"pebble","upTo":3}
{"op":"shapeTopology","name":"pebble"}
```

Two Catmull-Clark levels turn the box into 96 quads. `shrinkwrap` moves every vertex to the nearest point of the 32-segment sphere `ball`, leaving a volume of 0.4848 m³. Twenty rounds of cotangent smoothing with `preserve` relax the grid without shrinking it: 0.4970 m³. The `lattice` is a 2×2×2 box around the pebble whose four top points move 20 cm inward, so the pebble narrows toward its top, is 0.8 m across at its widest, and holds 0.3185 m³.

## A plank laid on a curve, and a fence between posts

```jsonl
{"op":"shape","name":"plank","kind":"box","radius":0.05,"height":0.04,"edits":[{"kind":"transform","scale":[20,1,1]},{"kind":"loopCut","select":{"kind":"nearest","element":"edge","point":[0,0.02,0.05]},"count":19},{"kind":"curveDeform","path":[[-1,0,0],[-0.5,0.3,0],[0.5,0.3,0],[1,0,0]]}]}
{"op":"shapeTopology","name":"plank","upTo":2}
{"op":"shapeTopology","name":"plank"}
{"op":"shape","name":"post","kind":"box","radius":0.04,"height":0.5}
{"op":"shape","name":"fence","kind":"box","radius":0.02,"height":0.3,"edits":[{"kind":"array","mode":"fit","length":2,"offset":[0.25,0,0],"startCap":"post","endCap":"post"}]}
{"op":"shapeTopology","name":"fence"}
```

Nineteen loop cuts divide a 2 m plank into twenty sections. `curveDeform` lays its x axis along a curve through four points, keeping lengths: the volume stays within 0.2% (0.00800 to 0.00799 m³), and the plank ends 0.86 m along x because the curve is longer than the plank. The fence is an `array` in `fit` mode: as many 25 cm steps as fit in 2 m, eight boards, with a `post` one step before the first and one after the last: ten shells from x = −0.29 to 2.04.

## A wire cage, a spring, an open cup and a split crate

```jsonl
{"op":"shape","name":"cage","kind":"box","radius":0.5,"height":1,"edits":[{"kind":"subdivide","count":1},{"kind":"wireframe","amount":0.04}]}
{"op":"shapeTopology","name":"cage"}
{"op":"shape","name":"spring","kind":"plane","radius":0.02,"height":0.02,"segments":3,"edits":[{"kind":"transform","rotation":[1.5708,0,0],"offset":[0.2,0,0]},{"kind":"screw","sweep":18.8496,"count":72,"amount":0.1}]}
{"op":"shapeTopology","name":"spring"}
{"op":"shape","name":"cup","kind":"box","radius":0.5,"height":1,"edits":[{"kind":"selection","name":"lid","select":{"kind":"normal","direction":[0,1,0]}},{"kind":"subdivide","count":1},{"kind":"mask","mode":"remove","select":{"kind":"named","name":"lid"}}]}
{"op":"shapeTopology","name":"cup"}
{"op":"shape","name":"crate","kind":"box","radius":0.5,"height":1,"edits":[{"kind":"edgeSplit"},{"kind":"weld"}]}
{"op":"shapeTopology","name":"crate","upTo":1}
{"op":"shapeTopology","name":"crate"}
```

`wireframe` makes a strut of every edge of the once-subdivided box: 288 faces with Euler characteristic −44, one handle for each of the 24 faces less one. `screw` sweeps a 2 cm square three turns about the Y axis, rising 10 cm per turn, into one closed coil 0.32 m tall. The cup saves the top face as `lid`, subdivides (the lid's four children stay in the selection), and removes the lid with `mask`: 20 faces with an open rim of 8 edges. `edgeSplit` cuts the crate along its sharp edges, 24 vertices, and `weld` joins them again: 8.

## A marked box cut by a cylinder

```jsonl
{"op":"shape","name":"pin","kind":"cylinder","radius":0.2,"height":2,"segments":24}
{"op":"shape","name":"notched","kind":"box","radius":0.5,"height":1,"edits":[{"kind":"seam","select":{"kind":"union","of":[{"kind":"nearest","element":"edge","point":[0,-0.5,-0.5]},{"kind":"nearest","element":"edge","point":[-0.5,-0.5,0]},{"kind":"nearest","element":"edge","point":[0.5,-0.5,0]},{"kind":"nearest","element":"edge","point":[-0.5,0.5,0]},{"kind":"nearest","element":"edge","point":[0.5,0.5,0]},{"kind":"nearest","element":"edge","point":[-0.5,0,-0.5]},{"kind":"nearest","element":"edge","point":[0.5,0,-0.5]}]}},{"kind":"crease","amount":0.8,"select":{"kind":"nearest","element":"edge","point":[0.5,0.5,0]}},{"kind":"sharp","mode":"clear","select":{"kind":"nearest","element":"edge","point":[0,-0.5,0.5]}},{"kind":"boolean","mode":"difference","operand":"pin","offset":[0.5,0.8,0]},{"kind":"uvUnwrap"}]}
{"op":"shapeTopology","name":"notched"}
{"op":"uvLayout","name":"notched","islands":0}
```

The cylinder cuts a notch through the middle of the box's right-top edge, splitting that creased seam into two pieces while leaving the other six cross seams untouched and the front-bottom edge smooth. The result stays one closed shell (Euler characteristic 2) with 2 creased edges and 8 marked seams, and the cut line along the cylinder is sharp. `uvUnwrap` cuts along those 8 seams and packs 2 non-overlapping islands with 0 flipped triangles.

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
| `quadRemesh` | `count` quads or `size` edge length, `adaptive`, `sharp`, `angle`, `axis` symmetry, `guides`, `density`, `transfer`, `select`, `amount` | rebuilds the surface as a cage of quads whose loops follow its shape; see [Quad retopology](Remeshing.md#quad-retopology). Selected edges become guides, selected faces or vertices get quads `amount` times finer, and `transfer` carries UVs, parts, sharp edges, creases and marked seams over. |
| `spin` | `normal` axis (default +Y), `pivot`, `sweep` (default 2π), `count` steps (default 12) | sweeps selected faces, or open boundary edges, about an axis. Points on the axis are shared. |
| `extrudeAlong` | `path` offsets from each region's centroid, `sweep` twist, `amount` end scale | sweeps selected faces along a path, framing each step by rotation-minimising frames. |
| `deform` | `mode` `bend` / `twist` / `taper`, `axis`, `sweep` or `amount`, `normal`, `pivot` | bends by `sweep` toward `normal` keeping lengths along `axis`, twists by `sweep` about the axis line through `pivot`, or scales across the axis toward `amount`, growing over the selection's extent. |
| `displace` | `mode` `noise` / `cell` / `ridged` / `billow` / `texture`, `amount`, `size`, `seed`, `count` octaves, `texture`, `midlevel`, `normal`, `select` | moves vertices along their normals, or along `normal` when given, by fractal value noise, cellular distance, ridged or billowed noise, or a texture's mean channel at the vertex UV, less `midlevel`. |
| `shrinkwrap` | `operand`, `operandPart`, `mode` `nearest` (default) / `project` / `surface`, `offset`, `rotation`, `scale`, `normal`, `sides` `both` / `forward` / `backward`, `amount` −10…10 (default 1), `limit`, `gap`, `select` | moves vertices onto a placed shape, mesh or model part: to the nearest point, along a ray (each vertex normal, or `normal`) that may hit either side, or to the nearest point and then out along the target's normal (`surface`). `gap` keeps that distance along the target normal; vertices farther than `limit` stay. |
| `smooth` | `mode` `uniform` (default) / `cotangent`, `count` rounds 1…1000, `amount` 0…1 (default 0.5), `preserve`, `border` `along` (default) / `fixed` / `free`, `select` | Laplacian smoothing. Cotangent weights come from each face's triangles, polygon diagonals included, so a flat mesh stays flat however uneven its grid. `preserve` adds Taubin's inflating step so the volume holds. Open edges slide along the border, stay, or move freely. |
| `lattice` | `grid` [x, y, z] of 2…16 points each, `offsets` one per point (x fastest, then y, then z), `low` and `high` box corners (default the selection's bounds), `mode` `bezier` (default) / `linear` / `bspline`, `select` | free-form deformation: each vertex moves by the offsets of the control points, weighted by its place in the box. Points outside the box take the nearest face's weights. |
| `curveDeform` | `path` 2…4096 points, `axis` laid along it (default x), `mode` `keep` (default) / `stretch`, `radii` per point, `sweep` twist, `pivot`, `select` | lays the selection along a curve through the path points, framed by rotation-minimising frames, keeping lengths along the axis or stretching the selection over the whole path. `radii` scale across the path; `sweep` twists over its length. |
| `cast` | `mode` `sphere` / `cylinder` / `box`, `amount` −10…10 (default 1), `radius`, `pivot`, `axis`, `select` | blends vertices toward a sphere, a cylinder about `axis` or a box around `pivot`, sized by `radius` or the mean distance. |
| `wireframe` | `amount` thickness (default 0.02), `side` −1…1 (default 0), `even` (default true) | turns every edge into a strut: each face is inset by half the thickness, its middle dropped, and the frame solidified. |
| `weld` | `amount` distance (default 0.001), `mode` `all` (default) / `boundary` | merges vertices closer than `amount`; `boundary` only merges points on open edges. |
| `screw` | `normal` axis (default +Y), `pivot`, `sweep` (default 2π), `count` steps 1…4096 (default 16), `amount` rise per full turn, `select` | `spin` with a rise: sweeps selected faces, or open edges, along a helix. |
| `weightedNormals` | `mode` `area` (default) / `angle` / `areaAngle`, `amount` weight 1…100 (default 50) | weighs each face's share of a smooth vertex normal by its area raised to `amount / 50`, by its corner angle, or both, so large flat faces stay flat on a bevelled model. Exported meshes and `inspectMesh` use the same normals. |
| `edgeSplit` | `angle` (default 30°), `mode` `both` (default) / `angle` / `sharp` | cuts the mesh apart along edges bent more than `angle`, sharp edges, or both, so each side shades on its own. |
| `mask` | `mode` `keep` (default) / `remove`, `select` | keeps or removes the selected faces. |
| `selection` | `name`, `select` | saves the selection under a name for the `named` selector of later entries. It follows vertices by number and faces where an edit copies them, Catmull-Clark included. Booleans, decimation and repair drop saved selections. |

Existing kinds gain optional fields:

| kind | fields | effect |
| --- | --- | --- |
| `mirror` | `clip` | cuts away what crosses to the far side of the plane before reflecting, keeping the side the mesh's centroid lies on; the halves then weld on the plane |
| `array` | `mode` `linear` / `radial` / `fit` / `path`, `scale` step, `sweep`, `axis`, `pivot`, `length`, `path`, `startCap`, `endCap` | each copy also scales by `scale`; radial copies turn about `axis` through `pivot` (default Y through the origin), `sweep` in total (default 2π). `fit` makes as many whole `offset` steps as fit in `length`; `path` makes as many as fit along `path` (default step: the mesh's width along x) and bends the run along it. `startCap` and `endCap` add a shape, mesh or model one step before the first copy and one after the last. |
| `deform` | `mode` `stretch` / `shear`, `amount`, `gradient` | `stretch` scales along the axis by `amount` and across it by 1/√`amount`, keeping the volume; `shear` slides each point toward `normal` (default the next axis) by `amount` metres per metre along the axis, from the low end or from `pivot` |
| `triangulate` | `mode` `clip` (default) / `beauty` / `shortest` / `longest` / `fan` | ear clipping, then flips toward the largest smallest angle (`beauty`), the shortest or longest diagonals, or a fan from each face's first corner |
| `transform`, `deform`, `displace`, `shrinkwrap`, `smooth`, `lattice`, `curveDeform`, `cast` | `gradient` {`from`, `to`} or {`point`, `radius`}, `curve` `smooth` / `linear` / `sharp` / `root` / `constant`, `invert` | fades the movement: full at `to` and none at `from` along the line between them, or full at `point` and none at `radius`. Points past the ends keep the end value. |
| `solidify` | `side` −1…1, `even`, `rim` | puts the shell inside (−1, default), centred (0) or outside (1); `even` keeps the thickness from face to face at corners; `"rim":false` leaves open boundaries open |
| `subdivide` | `count` 1–6 | already a stack entry: Catmull-Clark levels |

`shapeModifiers` returns these fields and modes for any kind, so an editor that lists kinds generically finds the new ones next to the old.

## The skin shape

`{"op":"shape","kind":"skin","skin":{…}}` builds a closed cage of quads from a graph, made to be subdivided and sculpted.

| field | range | meaning |
| --- | --- | --- |
| `points` | 1…1024 [x, y, z], within ±1,000,000 m | where the cage passes |
| `radii` | one per point, 0.0001…1,000,000 m | how far the subdivided surface lies from the point: half the tube's width there, a joint's reach where no link leaves, and how far a free end reaches past its point |
| `links` | [a, b] index pairs | joins; no loops, no point joined to itself or twice to another, at most 16 links at a point |
| `names` | optional, one per point, 1…160 characters, unique | joint names of the skeleton; default `joint0`, `joint1`, … |
| `secondRadii` | optional, one per point, 0.0001…1,000,000 m or `null` | optional second radius for oval tubes and flat joints (such as a hand palm); `null` matches `radii`. At isolated points and joints it points along the graph's intrinsic through axis (the mirror normal crossed with the major in-plane axis when mirrored, or the smallest principal axis of the radius-weighted points when unmirrored; this coincides with world Z on upright figures, hands, and isolated points), with `radii` across the remaining two axes. Along a tube it points along that through axis projected square to the link tangent, falling back to the graph's primary axis when `|dot(tangent, through)| >= 0.95` (within about 18° of the through axis), and `radii` runs along their cross product. Because the axis comes from the graph rather than fixed world axes, turning the whole graph turns its oval cross-sections with it. Saved only when at least one entry differs from `radii` |
| `flatEnds` | optional, points of exactly one link, each once | ends cut flat at their point, as a sleeve or a pipe ends, instead of wrapped round it; per point, so one figure can have a flat neck stub and round fingertips. Saved only when used |

How it works. Every frame, tolerance, and mirror plane comes from the graph itself rather than fixed world axes, so moving or turning a graph gives the same cage transformed. When the graph (including `radii`, `secondRadii`, `flatEnds`, and `links`) is symmetric across a world-axis, principal-axis, or compatible-pair-normal plane (testing unit `p[i] - p[j]` between vertices with matching degree, `flatEnds`, radii, and centroid distance, filtered by weighted covariance eigenvector residual, so tilted mirrors survive near-equal or tied eigenvalues) that swaps at least one pair of points, every reflected point must lie within 1e-5 (one hundred-thousandth) of the graph's bounding-sphere diameter (`invariantSize`) of its partner (points within that tolerance of the plane snap onto it), the mirror normal serves as the across axis (refined from swapped pairs for tilted planes), mirror-twin joints and rings are copied directly, ring clearance runs symmetrically with Jacobi updates, and on-plane joints are built strictly mirror-symmetric. When unmirrored, the graph frame comes from the principal axes of the radius-weighted points (falling back to the lowest-index point more than 1e-3 of `invariantSize` off the remaining axis whenever two normalized eigenvalues lie within 1e-3, so single-precision rounding cannot tilt a chosen eigenvector past ~1e-4 rad), with signs fixed by third moments (then squared-radius moments and lowest-index point). When mirrored, the in-plane 2D covariance uses the same 1e-3 discriminant ratio and a scale-relative minimum trace (matching 1e-3 of `invariantSize` for the whole graph, and 1e-6 per unit link at a joint) before falling back to the lowest-index off-axis point or world chart axes, so rotated collinear chains never lock onto floating-point noise. Every run of links between points with other than two links becomes a tube of four-sided rings, one ring per point, framed by rotation-minimising frames so it does not twist along a bend (or aligned to the `secondRadii` frame where oval). A ring at a bend is widened along the bend like a mitre. Helper rings before and after a bend are added only when a Catmull-Clark B-spline shortcut would pull the wall inward by more than 4% of the radius or the bend turns sharply (dot product below 0.85), and a side is skipped when an adjacent joint ring already sits within 1.25 radii, so gentle bends keep fewer faces. On sharp hairpin folds (below about 81° between links), straight guard rings flank the corner and the outer shoulder tapers onto the bend sphere so the fold stays round without bulging. Where three or more links meet, a ring is placed on each link (aligned to the joint's plane normal on elliptical or nearly planar hubs of five or more links) and the joint is built from a deterministic incremental 3D convex hull seeded from the farthest point from the centroid, with coplanar facet merging. If the bare hull of the rings is already all quads and keeps every facet within 0.90 of the joint's radius (0.88 on unrolled flat wide hubs), no extra hull corners are added. Otherwise the mesher adds box corners (with axis poles when needed, a four-corner dome cap facing the open side of a nearly planar round joint of four or five links, or mirror-aligned single or paired square caps facing the shallowest facet when needed; on four-link hubs that stay acute or stretched, a retry on an axis-aligned box drops corners within 0.55 of a ring's radius). Rings slide out along their links until clear of neighbour planes and narrow when constrained. Convex facets with five or more sides are split symmetrically when the joint lies on a mirror plane, triangles are paired into quads weighted by coplanarity and corner angle (breaking ties by max-regret on joints of four or more links so decisive flat inter-finger webs commit before near-tied fan faces), and leftover triangles are joined across short strips of quads only when the new quads stay outward and flat instead of cutting through the hull. On joints of four or more links, near-coplanar sliver patches (and optional three-segment splits of long non-ring side ribbons that keep boundary length even) are replaced by chord-length Coons quad grids smoothed with Jacobi Laplacian updates, with an optional single inward inset ring when a direct grid stays acute or stretched, bounded tangential relaxation of extra vertices (before limit fitting when the hub's smallest angle is at least 9°, and after fitting), and optional four-quad pillow collars around smaller rings (at most 1.8 times the joint's smallest ring radius, on hubs of up to eight links) that touch remaining narrow faces (requiring a 10% penalty drop, at most 1e-4 rad smallest-angle regression below 14.5° ramping linearly to 0.5° across 14.5° to 15.5° so a valence-3 ring corner sliding collinearly along its lone hub edge cannot flip acceptance on last-place rounding), keeping all quads, ring edges, and mirror symmetry. If triangles still remain, a fallback tries mirrored pole pairs, longer relaxed symmetric strips, and last a dual-path midpoint splitter that inserts midpoints only on interior non-ring edges while keeping mirror symmetry. Hull construction, facet ordering, pairing, Coons-grid selection, and quarter-turn tube rounding resolve near-ties with size-relative tolerances and index order so scaling, turning, or moving points by rounding does not flip the topology. A tube that ends at a joint meets the joint's ring corner to corner, spreading the turn (at most an eighth of a turn) along its rings. A free end gets one more ring, half as wide, 0.85 of a radius past its point, and closes with one quad across it; a flat end closes with one quad across its own ring. A point on its own becomes a box (a cube when round). The UVs are a box projection per face.

Then the cage is fitted so the subdivided surface, not the cage, lies on the radii. The mesher precomputes each vertex's Catmull-Clark limit-point stencil once in flat compressed-row form and solves it with warm-started Jacobi updates. Each vertex slides along its local ray (clamped so joint ring corners stay below adjacent ring planes and on their side of a mirror plane, and joint extras stay near the ring-plane envelope, with pinned extras beyond 1.25 radii on round hubs held near their initial distance without outward overshoot, preventing spikes and creases): a tube ring's corners move straight out from or in toward the ring's centre (with a 1.10-radius floor at free ends so steeply tapered collars cannot collapse, and a smooth open-axis lift on short direct bridges between comparable round joints so flat square sides do not dip between joints); a joint's ring only widens toward its link's width (at most 1.3 when straight, 1.0 when the next point bends sharply); round a bend the target is the closed-form exit of the ray from the point's sphere and both link frustums; a tip's last ring aims 1.045 radii from the point. Where a joint, checked bend ring, or steep, short or oval free end still sags below its radius on the twice-subdivided surface, an exact generation-stamped local two-level Catmull-Clark evaluator measures only the faces around that point, collecting every level-2 sub-triangle hit within 3% of each face's minimum (so a face straddling a symmetry plane on an unmirrored planar graph does not drift under floating-point tie-breaks), with no full-mesh subdivision or BVH build. When short, the targets of vertices facing every near-tied closest spot (within 0.025 of the minimum ratio) are scaled up smoothly with the square of alignment and smooth low-angle ramps (capped smoothly from 1.35 to 1.85 for ring corners and 1.55 to 2.30 for extras, with `maxDist` relaxed smoothly for extras when a joint dips below 0.82 of its radius, and mirrored symmetrically for points on the mirror plane), and the solver reruns up to five times. These factors are fixed inside the mesher; there is no field for them. The cage therefore stands out past the radii, and the subdivided surface lies on them.

The rule for a free end: the subdivided surface reaches about one radius past the point along its link, and is a radius wide at the point. A two-point stick of radius 0.2 from y = 0 to y = 1 spans y = -0.20 to 1.20 after two subdivisions; with `flatEnds` [1] it stops at y = 0.94, just inside its point. A point on its own is a cube whose subdivided surface comes within 0.98 of the radius of its point.

How far each point of the graph lies from the surface, over its smaller radius (`min(radius, secondRadius)` when oval), at worst and at best, and how far the surface stands out past the round shape the radii describe (a ball at every point, swept along every link), over the local radius:

| graph | quads, before / now | subdivided twice, before | subdivided twice, now | stands out, before / now |
| --- | --- | --- | --- | --- |
| the figure above, 16 points | 150 / 142 | 0.884…0.978 | 0.907…1.014 | 0.38 / 0.21 |
| standing figure with fingers, 40 points | 438 / 500 | 0.833…0.973 | 0.890…0.997 | 0.33 / 0.35 |
| hand (oval palm with `secondRadii` 0.06 at wrist and palm), 17 points | 169 / 162 | 0.927…0.981 | 0.934…0.990 | 0.22 / 0.09 |
| four-legged animal, 19 points | 196 / 196 | 0.889…0.980 | 0.857…0.983 | 0.33 / 0.22 |
| tree: trunk 0.3 to 0.22, four branches of 0.06 and twigs of 0.04, 10 points | 107 / 110 | 0.865…0.968 | 0.880…0.974 | 0.11 / 0.11 |
| spider: eight legs with knees from one body point, 17 points | 193 (2 tris) / 198 | 0.255…0.989 | 0.857…0.961 | 0.26 / 0.14 |
| chair frame: straight right-angle T-junctions, 16 points | 190 / 174 | 0.779…1.055 | 0.907…1.057 | 0.70 / 0.36 |
| elbow of radius 0.1 at 15° | 26 / 34 | 0.704…0.909 | 0.918…0.932 | 0.30 / 0.12 |
| elbow of radius 0.1 at 30° | 26 / 34 | 0.794…0.911 | 0.905…0.931 | 0.29 / 0.11 |
| elbow of radius 0.1 at 45° | 26 / 34 | 0.875…0.912 | 0.894…0.932 | 0.27 / 0.08 |
| elbow of radius 0.1 at 90° | 26 / 26 | 0.912…0.973 | 0.922…0.978 | 0.09 / 0.09 |
| elbow of radius 0.1 at 150° | 26 / 26 | 0.912…0.972 | 0.922…0.972 | 0.06 / 0.07 |

Measured as the maximum adjacent-face dihedral angle on the twice-subdivided surface (excluding edges within 1.25 radii of a flat end), the worst creases dropped sharply: figure shoulders fell from 73.5° to 35.6° (pelvis from 160.1° to 46.8°), animal hips fell from 161.9° to 32.9° (down from 54.2° before hub relaxation; shoulders 35.6°), and hand palm fell from 136.9° to 63.0°. On 120 deterministic random trees of 2 to 15 points, 111 build cleanly (all quads, closed, Euler characteristic 2) and 9 overly cramped trees are refused (down from 11). Across 75 well-posed trees in a 240-tree random suite (215 built, 25 refused), every point keeps a wall of at least 0.80 of its radius (worst 0.803 overall, 0.878 at a leaf).

`skeleton` with `fromShape` (and `Game.skeleton(ofSkin:)`) makes one joint per point. The root is the middle of each tree: the point whose farthest point along the links is nearest, preferring one on the mirror plane. Joints carry identity rotations. A round tip joint sits at its point with a tail as long as its radius, along its link. A flat-end tip joint (in `flatEnds`) is pulled inward along its link by 25% of the link length with a tail of 15% of the link length (ending 10% inside the point, strictly past the 13/162 Catmull-Clark cap pullback), and a root flat end is pulled inward by 10%, so every joint and tail stays strictly inside both the cage and the subdivided surface and receives bone-heat weights.

In Studio, **Skin** in the shape menu adds a standing figure. The inspector lists every point with its place, primary radius (**Radius across**) and optional second radius (**Radius through**, matching the primary radius when round), a **Flat end** switch on points of one link, a button that grows a new point from it (placed past it, away from its neighbours, 80% of its radius and second radius when set) and one that removes it (its neighbours stay joined), and **Make skeleton**.

## What survives a triangle operation

Booleans, decimation and repair work on triangles. The stack converts back to polygons afterwards:

- **Polygons.** A boolean remembers which original face each triangle came from and merges triangles of one face back together, across edges whose UVs agree, once the cut's own straight-border points are folded away. A cube cut by a cube gives back clean n-gons, not a triangle fan. `"merge":false` keeps the triangles. Conversion, triangulation, candidate ordering and collinear-vertex folding break near-ties scale-invariantly (quad pairing clusters scores within 1e-4 by vertex indices, boolean polygon triangulation and dominant-axis projection break ties within 1e-5 relative, arrangement candidate pairs are sorted by triangle index, Delaunay relaxation uses a 1e-5 margin, and straight-border checks run in double precision with a scale-relative perpendicular-distance fallback of 1e-6), so the same cut keeps identical face layout across scales from 0.001 to 1000 with every vertex within 1e-5 of the scaled extent. Decimation triangulates faces with the same scale-invariant rules as booleans, normalizes vertex coordinates by the mesh bounding-box extent (leaving unmoved vertices unchanged), merges wedges at the same point whose normals and UVs agree within 1e-6, subtracts a 1e-6 normalized RMS flat-noise floor from quadric costs, solves interior quadric minima relative to the edge midpoint, groups near-tied collapse costs by a 1e-4 relative step (capped at 2e-3) broken by endpoint index, and uses 1e-12 sliver, 1e-6 sharp-angle cosine, and 1e-6 UV-winding tolerances. It then re-merges coplanar triangles using double-precision normals; with `quads` it also pairs curved triangles into quads. Halving a Catmull-Clark sphere (24 segments, one level) leaves 18.5% of its faces quads by default and 83.1% with `quads`; a quad grid bent across both axes goes from 70.4% to 85.8%. The flag is off by default, so saved stacks rebuild exactly as before. Repair welds by position and recovers quads the same way `PolyMesh(Mesh)` does.
- **Parts.** Each face keeps its part. Faces from a boolean operand take the edit's `part`, or the operand's own when `part` is absent. Decimation keeps part borders.
- **Edge marks (sharp, creases and seams).** Booleans, decimation and repair keep sharp flags, crease weights and marked texture seams (`PolyMesh.seams`) on every surviving edge. A boolean carries each source triangle's edge tags through assembly and splits marks onto every piece of a cut edge from either operand; the cut line between the two operands becomes sharp, while interior diagonals (with `"merge":false`) and bridge edges created when merging faces around holes take no mark. Decimation tracks all marked edges as feature chains, locks their endpoints, junctions and weight or flag transitions, avoids pulling seams onto open borders, and restores marks onto the surviving edges (merging colliding marks with logical OR for flags and max for crease weight). Repair preserves all edge marks across welding, hole filling and shell orientation, merging flags when two differently marked edges weld together. Sharp flags are no longer recomputed from normals after a boolean or decimation, so explicitly cleared or coplanar sharp edges keep their authored state and smooth part borders stay smooth; no saved stack or fixture depended on angle-based recomputation. When angle-based sharpness is wanted, add a `sharp` edit with an angle selector or an `edgeSplit` edit.
- **UVs.** Both boolean sides keep their UVs. Decimation and repair keep UV seams. Unwrap replaces UVs and cuts along kept marked seams when any are present; a face whose corners land in two charts is split into its triangles.
- **Lost.** Saved selections (`selection`), normal weighting (`weightedNormals`), and, without `quads`, quads that a decimation turned into triangles off the flat regions.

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

The boolean result has 51,654 polygons on 103,712 triangles. Carrying edge marks adds no measurable overhead: in `MERIDIAN_EDGE_BENCH=1 swift test -c release --filter EdgeMarksAndGrainTests/testMeasureBenchmarks` (Apple M5 Ultra, cache off), a boolean difference of two 65,024-triangle spheres took 0.305 s plain and 0.304 s with an equatorial seam and crease, and decimating a 16,128-triangle marked sphere to 50% took 0.031 s. Across the 48-cut random scale sweep in `BooleanScaleTests` (unit box cut by 16-segment spheres and cylinders at scales 1, 0.001, 0.37, 3.7, 1000, 1/64 and 64, cache off, Apple M5 Ultra, 36 cores), layout differences dropped from 89 to 0 with worst scaled vertex error 5.63e-7 and slowest single boolean 2.10 ms (3.39 ms before). Across the 40-mesh random scale sweep in `DecimateScaleTests` (subdivided marked boxes and cylinders at scales 1, 0.001, 0.37, 3.7, 1000, 1/64 and 64, cache off, Apple M5 Ultra), count and layout differences dropped from 60 to 0 and vertex gaps above 1e-5 of extent from 85 to 0, with worst scaled vertex error 3.11e-7 (0.251 before). On interleaved release runs (median of three, Apple M5 Ultra), decimating the 261,120-triangle sphere ran in 0.352 s (0.496 s before) to 1/2, 1.067 s (1.341 s before) to 1/10, and 0.818 s (1.108 s before) to 1/100; decimating the 16,128-triangle marked sphere to 50% took 0.026 s (0.032 s before).

Deformers and cleanup kinds, one entry on a sphere of 32,768 faces and 32,514 vertices with the cache off
(`MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter PolyDeformerBenchmarks`, Apple M5 Ultra). The shrinkwrap
target is a box subdivided five times, 12,288 triangles.

| entry | time |
| --- | --- |
| `shrinkwrap` nearest / project / surface | 0.061 / 0.027 / 0.060 s |
| `smooth` uniform, 10 rounds | 0.071 s |
| `smooth` cotangent, 10 rounds, `preserve` | 0.204 s |
| `lattice` 4×4×4 bezier / bspline | 0.014 / 0.031 s |
| `curveDeform` along 4 points | 0.001 s |
| `cast` cylinder with a gradient | 0.001 s |
| `weld` 1 mm | 0.076 s |
| `weightedNormals` | under 0.001 s |
| `edgeSplit` at 10° | 0.019 s |
| `mask` half the faces | 0.009 s |
| `triangulate` beauty | 0.057 s |
| `displace` cell | 0.014 s |
| `deform` shear | 0.001 s |
| `wireframe` of a 2,048-face sphere | 0.018 s |
| `screw` of 256 faces, 256 steps | 0.018 s |

Skin cages, then the same cage subdivided twice (release build, Apple M5 Ultra; `SKIN_TIMINGS=1 swift test -c release --filter SkinDiagnostics/testTimings` and `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter PolyDeformerBenchmarks/testSkinCages`):

| graph | cage, before | cage, now (median / min) | subdivided twice |
| --- | --- | --- | --- |
| the figure above, 16 points | 0.015 s, 150 quads | 0.0019 / 0.0019 s, 142 quads | 0.001 s, 2,272 faces |
| standing figure with fingers, 40 points | 0.040 s, 438 quads | 0.0035 / 0.0035 s, 500 quads | 0.004 s, 8,000 faces |
| hand, 17 points | 0.015 s, 169 quads | 0.0006 / 0.0006 s, 162 quads | 0.001 s, 2,592 faces |
| four-legged animal, 19 points | 0.018 s, 196 quads | 0.0018 / 0.0018 s, 196 quads | 0.002 s, 3,136 faces |
| tree, 10 points | 0.009 s, 107 quads | 0.0008 / 0.0008 s, 110 quads | 0.001 s, 1,760 faces |
| spider, 17 points | | 0.0035 / 0.0035 s, 198 quads | |
| chair frame, 16 points | | 0.0006 / 0.0005 s, 174 quads | |
| elbow of radius 0.1 at 90° | 0.0005 s, 26 quads | 0.0001 / 0.0001 s, 26 quads | |
| elbow of radius 0.1 at 150° | 0.0005 s, 26 quads | 0.0001 / 0.0001 s, 26 quads | |
| binary tree, 1,024 points | 1.33 s, 12,778 quads | 0.031 / 0.031 s, 10,291 quads | 0.109 s, 164,656 faces |

Previously, four rounds of full-mesh subdivision and BVH building took about 1.13 s of the 1.33 s on the 1,024-point binary tree, and `figureFingers` sat at `6.43 / 6.35 ms` (500 quads) after its two palms expanded from 30 to 59 quads each to bring palm aspect from 14.63 down to 3.77. Replacing full-mesh subdivision with a precomputed CSR limit stencil, closed-form frustum rays, and exact local two-level Catmull-Clark evaluation, then removing per-candidate heap allocations in `SkinJointGrid`, switching `SkinHull` edge tables and `SkinMesher.paired()` ownership to stamped/flat arrays with pointer-backed recursive backtracking, and building independent joints in parallel (assembled in exact index order), brings `figureFingers` down to `3.54 ms` median / `3.45 ms` min (45% faster, well under the 5.0 ms target) and `binaryTree1024` from `49.20 / 48.94 ms` down to `31.18 / 31.13 ms` with unchanged topology and exact mirror/rotation invariance. Every small named graph now runs at or below `0.005 s` (checked under `timedHere` in `SkinDiagnostics/testTimings`).

## Agent operations

- `shape`, `shapeEdits` and `shapeTopology` take the new kinds and fields in `edits`. `shape` also accepts `sourcePart`.
- `shapeDependencies` lists what a shape reads, the shapes that read it, and the entities that would change.
- `shapeRename` with `name` and `to`, and `shapeRemove` with `name`.
- `shapeModifiers`, optionally with `kind`, describes kinds, their fields and modes.
- `unwrapMesh` accepts `seamSelect`, an edge `PolySelector` resolved on one part's welded polygons, alongside `seams`.
- `shape` takes `kind` `skin` with a `skin` graph, `flatEnds` and `secondRadii` included; `skeleton` takes `fromShape` to make a skeleton from a skin shape.
- A number in any request beyond the ±3.4 × 10³⁸ a 32-bit float holds, such as `"amount":1e40`, is refused before the request is read, with its place named: `edits[0].amount is 1e+40, beyond the ±3.4028235e+38 a 32-bit float holds`.
- `shapeModifiers` describes the deforming and cleanup kinds, their fields and modes, and `gradient`.

All of these work inside worker drafts.

## Swift API

`PolyMesh.applying(_:inputs:)` runs a stack with `PolyModifierInputs` holding operand polygon meshes and textures by name. `ShapeRecipe.polygons(source:inputs:upTo:)` and `build(source:inputs:)` pass them through. `ShapeRecipe.references` and `dependencies` list what a recipe reads. `ShapeDependencies.order(_:)` sorts shapes so operands come first and throws on a cycle. `Game.shapePolygons(_:upTo:)` resolves everything from the scene. `Game.shapeDependants(of:)`, `renameShape(_:to:)` and `removeShape(_:)` manage the graph. `SkinGraph` holds a skin shape's graph: `polygons()` builds the cage, `skeleton()` the skeleton, `secondRadius(at:)` returns the effective second radius (falling back to `radii[i]`), and `branching(from:)`, `removing(point:)`, `settingFlatEnd(_:_:)` and `settingSecondRadius(_:_:)` edit it as Studio does; a point that stops being a free end stops being flat. `PolyGradient.weight(at:)` gives a gradient's weight at a point. `PolyMesh.groups` lists the named selections a mesh carries.

## Limits

Spin and extrude-along take 1–1024 steps, and noise takes 1–8 octaves. A full-turn spin must sweep a loose profile: faces still joined to the rest of the mesh, or open edges, would meet themselves. Boolean operands must be closed. Modifier fields are optional, saved only when used, and rejected on load when they do not belong to their kind. A lattice has at most 16×16×16 points; a curve deform, array path or set of offsets at most 4,096 points. A gradient fades only kinds that keep the vertex count. `wireframe` struts at sharp corners can cross when the thickness is large beside the faces. `weightedNormals` changes shading only; it is dropped by entries that rebuild the mesh, so put it last. `cast` moves each point along its line from `pivot`, so a box cast of a latitude-longitude sphere keeps its rings round on the top and bottom faces and cuts the corners where faces straddle a box edge; cast a cube-like mesh, or one subdivided with creased edges, for clean corners.

A skin graph has at most 1,024 points and 16 links at a point, and no loops. Links that leave a point too close together for their radii are refused with the point named: spread them, make the radii smaller or the links longer. Every mirrored graph produces a cage that matches its own reflection within 1e-5 of the graph's size, vertex for vertex. Tilted-mirror detection uses a relative tolerance of 1e-5 of the graph's bounding-sphere diameter (`invariantSize`): every reflected point must lie within that distance of its partner (on the standing figure, one off-plane point can drift by up to 9.9e-6 of `invariantSize` and one on-plane point by up to 7.8e-6 across scales 0.01, 1, and 100; when the plane stays fixed, an on-plane point's reflection doubles its offset so the threshold is 0.5e-5). Turning and moving a mirrored graph about its mirror axis or by an arbitrary 3D rotation (preserving a tilted mirror plane, including graphs with close or tied covariance eigenvalues) or an unmirrored graph by an arbitrary 3D rotation keeps the exact face layout (`corners`) and every cage vertex within 1e-4 of graph size, except in degenerate cases that carry no unique intrinsic orientation: single-point graphs, collinear straight chains (all points within 1e-3 of `invariantSize` of one line; the 10x margin above 1e-4 keeps chains near 1e-4 of size cleanly straight under float turns and keeps bent chains conditioned within ~1e-4 rad), graphs whose normalized covariance eigenvalues lie within 1e-3 of a tie when unmirrored (which fall back to lowest-index non-collinear points or world chart axes), and graphs with multiple distinct reflection planes (resolved independently of discovery order by lowest-index swapped point, then largest offset from the plane within 1e-4 of `invariantSize`, then lexicographically smallest swap map, without favouring world-axis planes on ties). Turning a straight chain does not carry its roll because the graph holds none; both mirrored and unmirrored straight chains orient their cross-section by projecting world +X perpendicular to the chain axis when `|dot(axis, +X)| < 0.7` (more than about 45.6° from world X) and world +Y otherwise (so upright Y-tubes keep +X/+Z and Z-tubes keep +X/+Y). To give a straight chain a roll that turns with it, add a third point offset off the line by more than 1e-3 of the graph's size (for example, 1% of the chain's length). Near-coplanar sliver patches on joints of four or more links are replaced with Coons quad grids, inset rings, pillow collars, and bounded tangential relaxation. Five named hubs now sit inside the 30° smallest-corner and 4.0 edge-aspect target post-fit: `figure` pelvis (j=0, 32.4° / 2.54, up from 28.3° / 2.87), `figureFingers` pelvis (j=0, 30.8° / 3.01, up from 27.0° / 3.37), `hand` palm (j=1, 41.6° / 3.27, 0 of 32 quads outside target), `animal` shoulders (j=2, 34.3° / 3.84, up from 27.9° / 5.28), and `branch` outer fork (j=3, 32.9° / 3.81, up from 32.3° / 4.50). Several named hubs still lie just outside 30° or 4.0 when sharp radius ratios, tight ring spacing, or Catmull-Clark limit fitting constrain them: `figure` chest (j=1) shifts slightly during limit fitting (38.5° / 2.50 pre-fit to 27.6° / 3.24 post-fit); `figureFingers` chest (j=1) improves from 8.8° / 11.52 to 28.4° / 4.47 (two shoulder quads bridge a 0.057 m gap to a 0.254 m side edge); `figureFingers` small round palms (j=7, 25; r = 0.045, wrist 0.06, fingers 0.015) improve from 13.7° / 14.63 to 20.8° / 3.77 (26.3° / 3.83 pre-fit; aspect is now inside 4.0, limited post-fit by a single interior inset quad at 20.8° and the direct wrist-thumb-index face at 26.3° / 3.77); `animal` hips (j=0) join a 0.30 spine to 0.12 legs and a 0.08 tail (3.75:1 ratio) and improve from 5.7° / 17.45 to 19.5° / 14.32 (keeping an axis-aligned back with no 45° ridge; the worst aspect sits on a 0.044 m collar strip beside the 0.625 m wide spine ring, which smooths away in clay, dropping the hip crease from 54.2° to 32.9°); `tree` crown (j=1; 0.22 trunk and four 0.06 branches) improves from 25.6° / 4.03 to 31.8° / 4.65 (36.7° / 3.91 pre-fit; post-fit angle is inside 30° while the 0.056 m gap between adjacent branch rings against the 0.260 m trunk reach yields 4.65); `spider` body (j=0; 0.16 body and eight 0.032 legs, 5:1 ratio) improves from 19.7° / 5.16 to 29.5° / 4.04 (31.4° / 3.88 pre-fit, sitting right on the 5:1 geometric limit against the 0.064 m leg ring edge); `branch` inner fork (j=1, degree 4) improves from 15.7° / 2.96 to 21.3° / 4.26 and `branch` middle fork (j=2, degree 3) from 16.2° / 5.20 to 26.2° / 4.17; and `chair` degree-3 right-angle pipe junctions stay constrained by equal-radius orthogonal rings (j=0/9 at 57.7° / 19.42, j=1/2 improved from 22.5° to 29.7° / 17.51, j=5/6 at 44.7° / 72.10). Add an intermediate point to soften those transitions. (A looser post-fit steepest-descent pass without strict face-support preservation can lift `animal` j=0 to 24.5° / 6.20, `figureFingers` palms to 26.3° / 3.77, `spider` j=0 to 30.1° / 4.04, and `branch` j=2 to 30.8° / 4.17, but adds a second dorsal slope inflection on `animal` and trims `spider` j=0 wall support from 0.857 to 0.8495 below the 0.85 limit; enforcing non-decreasing face support distances preserves every silhouette and wall bound, leaving the constrained named hubs unchanged without per-graph special cases.) Across the 1,200 random 5- to 16-link joints (seed 1337, 100 built per degree, 0 non-quads), worst-case corner angle and aspect stay equal to or better than baseline (0.29° worst angle at degree 16, 409.24 worst aspect at degree 15, degree-5 worst aspect down from 218.50 to 32.10, degree-6 worst angle up from 1.6° to 3.0°, 1,190 of 1,200 with at least one sliver quad vs 1,196 before). On the 240-tree random suite (seed 2026: 215 built, 25 refused), 4+-link hubs keep 0.44° worst angle (matching baseline) and improve worst aspect from 66.11 to 45.52 (103 of 107 sliver vs 105 before); on the 120-tree wall suite (111 built, 9 refused), 4+-link hubs improve from 1.71° / 48.41 to 2.90° / 31.26. In testing, 0 of 60 random mirrored spine-and-limb graphs, 0 of 794 random 3- and 4-link joints (399 of degree 3 and 395 of degree 4), and 0 of 1,200 random 5- to 16-link joints (100 built per degree) left triangles. One structural case remains: on a mirrored joint where two self-mirrored triangles are separated into different arcs of the mirror plane by two or more rings straddling that plane and no all-quad hull candidate exists, the mesher keeps the triangle pair rather than breaking mirror symmetry or splitting a ring edge. Fingers closer than their widths, or radii much larger than their links, give rings that overlap after subdivision. Along a tube, `secondRadii` switches its reference axis from the graph's intrinsic through axis to its primary axis when `|dot(tangent, through)| >= 0.95` (within about 18° of the through axis), so an oval tube bent straight through the through axis changes orientation across that threshold. On sharp right-angle T-junctions such as the chair frame, the subdivided surface can still stand out by up to 0.36 of a radius (0.21 on the figure above, below the 0.40 joint limit), and the chair's degree-3 orthogonal pipe junctions keep thin narrow corner quads (up to 72.1 aspect). Hairpin elbows folded to 15° to 45° keep their wall width and stay within 0.12 bulge on the outside, while their inner V remains tightly folded (156° to 166° dihedral).
