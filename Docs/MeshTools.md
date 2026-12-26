# Mesh tools: booleans, repair, texture layout and reduction

Five operations work on triangle meshes that already exist in a project. `booleanMesh` combines two solids. `repairMesh` turns a damaged surface into a valid one. `unwrapMesh` gives a mesh its own texture layout. `decimateMesh` reduces the triangle count. `inspectMesh` reports topology and layout quality without changing anything.

A source is a built-in `cube` or `sphere`, a `shape`, a mesh asset or a model asset, read at rest. A result is a static GLB registered as a model under a new key, ready for `put.mesh` and for the next tool. The same request always writes the same bytes. Every operation runs through the CLI, as an MCP tool and inside a [worker draft](ParallelAuthoring.md).

These tools bake a result once. To keep a boolean, repair, unwrap or reduction live inside a shape, rerunning when the shape or its operand changes, use the matching [modifier](Modifiers.md) stack entry instead: `boolean`, `repair`, `unwrap` or `decimate`.

## Cut a sheave

This turns a disc into a rope sheave: bore the axle hole, cut the rope groove with a torus, lay out the texture and make a lighter copy.

```jsonl
{"op":"shape","kind":"cylinder","name":"Blank","radius":0.5,"height":0.3,"segments":96}
{"op":"shape","kind":"cylinder","name":"Bore","radius":0.12,"height":1,"segments":48}
{"op":"shape","kind":"torus","name":"Groove","radius":0.5,"thickness":0.09,"segments":96}
{"op":"booleanMesh","name":"Bored","operation":"difference","a":"Blank","b":"Bore"}
{"op":"booleanMesh","name":"Sheave","operation":"difference","a":"Bored","b":"Groove","merge":true}
{"op":"inspectMesh","source":"Sheave"}
{"op":"unwrapMesh","name":"SheaveUV","source":"Sheave","method":"angle","angle":40,"resolution":2048}
{"op":"decimateMesh","name":"SheaveLOD","source":"SheaveUV","ratio":0.25}
{"op":"put","name":"Sheave","mesh":"SheaveUV","position":[0,0.4,-3],"pitch":0.5}
{"op":"save"}
```

Save it as `Scripts/MeshTools.jsonl` in a fresh project and run it.

```sh
m="$PWD/.build/release/meridian"
ws="$(mktemp -d)"
"$m" project create Quay --workspace "$ws" --folder models=Art/Models
"$m" run @scripts/MeshTools.jsonl --workspace "$ws" --linked
"$m" call inspectMesh '{"source":"SheaveLOD"}' --workspace "$ws"
```

The first cut reports a closed, oriented solid of 968 triangles with Euler characteristic 0, one hole through it. Its volume is 0.221918 m³, the 96-sided disc less the 48-sided bore to six digits. The second cut leaves 6,152 triangles and 0.185127 m³. `inspectMesh` then shows why the layout step is needed: the coordinates inherited from the three shapes overlap over 80% of the covered texture.

`unwrapMesh` cuts 10 charts at creases sharper than 40°. Mean angle distortion is 1.006, overlap is 0 and the charts cover 60% of a 2,048 texture at 937 texels per metre. `decimateMesh` keeps a quarter of the triangles, 1,538, with every collapse within 1.2 mm of the surface it replaces. The copy is still closed, its volume is 0.185105 m³ and its ten charts keep their outlines.

A stand-alone `meridian call` needs `--save` to keep its registration. In a session, `save` once after the edits.

## Sources and results

| Field | Meaning |
| --- | --- |
| `source` | Shape, mesh or model key. `booleanMesh` takes `a` and `b` instead. |
| `part` | One zero-based part of a model. Without it each part is processed on its own and keeps its material. `booleanMesh` merges the parts of an operand unless `aPart` or `bPart` picks one. |
| `name` | Key of the new model. It may replace a model of the same key, never a shape or another kind of asset. |
| `path` | Output file, default `@models/<name>.glb`. One file serves one asset. |
| `overwrite` | Replace a file whose contents differ. Identical bytes never need it. |

Every result reports `path`, `fileBytes`, total `vertices` and `triangles`, the local bounds `lower` and `upper` in metres, and one entry in `parts` per part written. Counts describe the registered model as it will reload. The source asset and its file are left as they were.

Materials are carried as far as the GLB format carries them. A shape or mesh asset has no material, so its result gets a neutral one. Use `put.material` to finish an instance.

## Inspect a mesh

```json
{"source":"Sheave","resolution":2048}
```

Each part gets a `topology` and a `uv` report. `merge:true` reports all parts as one mesh. A boolean result split by material is only closed as a whole.

| `topology` | Meaning |
| --- | --- |
| `vertices`, `points`, `triangles`, `edges` | Render vertices, distinct positions, faces and distinct edges |
| `isClosed` | No open edges |
| `isOriented` | Every edge is crossed equally often in each direction |
| `isManifold` | No edge has more than two faces, neighbours agree in winding and the faces around every point form one fan |
| `boundaryEdges`, `boundaryLoops` | Open edges and the holes they outline |
| `nonManifoldEdges`, `nonManifoldVertices`, `misorientedEdges` | Where the three tests above fail |
| `degenerateTriangles`, `duplicateTriangles` | Zero-area faces and repeated faces |
| `shells`, `eulerCharacteristic` | Connected pieces, and points − edges + faces. A sphere has 2, a ring 0. |
| `area`, `volume`, `lower`, `upper` | Square metres, signed cubic metres, bounds. Volume means something only when closed and oriented. |

Points are welded by exact position for these counts, so vertices split for UVs or hard normals do not read as holes.

| `uv` | Meaning |
| --- | --- |
| `charts`, `seamEdges` | Connected pieces of the layout, and interior edges whose two faces disagree in texture coordinates |
| `angleDistortion`, `maximumAngleDistortion` | Ratio of greatest to least stretch in a triangle. 1 is conformal. Area-weighted mean and worst. |
| `areaDistortion`, `maximumAreaDistortion` | Texel density of a triangle against the mesh average, as a ratio of at least 1 |
| `stretch` | Root mean square texture stretch at the average density. 1 when nothing is squeezed. |
| `flippedTriangles` | Faces wound against the rest of the layout |
| `overlap` | Share of covered texels that more than one triangle covers |
| `coverage` | Share of the texture that triangles cover |
| `texelsPerMeter` | Texel density at `resolution` |

Overlap and coverage come from rasterizing the layout at `resolution`, up to 2,048. Edges follow one fill rule, so neighbours in a chart never count as overlapping. The distortion figures leave out slivers whose image is thinner than 1/4096 of the texture. Float coordinates cannot place those, and their area is negligible.

## Combine solids

```json
{"name":"Notch","operation":"difference","a":"Hull","b":"cube","position":[0,0.4,1.2],"scale":[0.3,0.2,0.5],"yaw":0.3}
```

`operation` is `union`, `difference` (a less b) or `intersection`. `position`, `scale`, `yaw`, `pitch` and `roll` place `b` in the space of `a`, with the same meaning as on `put`.

Each operand must be closed, wound outward and free of zero-area triangles. It may have several shells and nested cavities. An operand that fails says how, and `repairMesh` fixes most of them. An operand that intersects itself is not resolved. The command usually detects it and fails.

Intersections are exact. Positions are read as the binary fractions they are. Every decision about which side of a plane a point lies on, including points where three planes meet, is made in integer arithmetic when a floating-point bound cannot settle it. Faces in a common plane, shared edges, shared vertices, touching shells and identical operands are ordinary cases. Solids that only touch do not merge across the contact, and the result may meet itself in a non-manifold edge or point there. `topology.isManifold` reports it.

The result is closed and consistently oriented, or the command fails and writes nothing. An empty result, such as the intersection of solids that do not overlap, is an error. The model has one part per operand, so each side keeps its material. Set `merge:true` for one part. UVs and shading normals are interpolated inside each source triangle. The cut is a hard edge with separate vertices on each side.

Only triangles the other solid crosses are retriangulated, each with a constrained Delaunay triangulation of its own cuts. Triangles away from the cut are untouched. Source triangle boundaries stay, so a flat face cut once does not return to two triangles. Follow with `decimateMesh` where that matters.

| `boolean` | Meaning |
| --- | --- |
| `candidatePairs`, `intersectingPairs`, `coplanarPairs` | Triangle pairs with touching boxes, pairs that meet, and pairs in one plane |
| `cutTriangles`, `intersectionPoints`, `intersectionEdges` | Retriangulated source triangles and the new points and edges of the cut |
| `patches` | Regions between cuts, each classified with one exact ray |
| `exactEvaluations` | Decisions the floating-point bound could not make |
| `collapsedTriangles` | Slivers dropped because their exact corners rounded to the same float |
| `trianglesFromFirst`, `trianglesFromSecond` | Where the result came from |
| `topology` | The report above for the whole result |

## Repair a surface

```jsonl
{"op":"writeMesh","name":"Scan","positions":[[0,0,0],[1,0,0],[0,1,0],[0,0,1]],"indices":[0,2,1, 0,3,1, 0,3,2, 0,2,1]}
{"op":"repairMesh","name":"Mended","source":"Scan"}
```

The tetrahedron has one face missing, one wound backwards and one repeated. The result is closed and oriented with a volume of 1/6 m³. The part reports `removedDuplicates: 1`, `flippedTriangles: 1`, `filledHoles: 1` and `addedTriangles: 1`, with the full topology `before` and after.

| Field | Default | Effect |
| --- | --- | --- |
| `weldDistance` | 0 | Move positions within this distance in metres onto one another. Each keeps its own UV and normal. At zero, only identical positions count as one point. |
| `removeDegenerate` | true | Drop zero-area faces. A collinear face is removed by splitting its neighbour, so no T-junction is left. |
| `removeDuplicates` | true | Drop repeated faces and pairs that cancel |
| `orient` | true | Wind each shell consistently. A closed shell is turned outward by its signed volume. |
| `fillHoles` | 4096 | Close boundary loops of up to this many edges. Zero leaves holes open. |

Steps run in that order. A planar hole is filled by ear clipping, any other with a fan from its centroid. New faces take flat normals. Non-manifold edges and vertices are counted in both reports and left alone, because the right fix depends on what the surface was meant to be. A clean mesh passes through unchanged, vertex for vertex.

## Lay out a texture

For a rigged or animated model, or a live model edit, `unwrapMesh` returns
`operation:"modelLayout"` and a scene key. Leave out `path` and `overwrite`.
The scene saves the chart settings and rebuilds from the source on reload.
Choosing one part retains the other parts unchanged. A tool that can only
write a static model refuses animated input. Use a [live polygon stack](PolygonModeling.md#imported-parts-and-multiple-objects)
to keep the rig.

```json
{"name":"HullUV","source":"Hull","method":"charts","maximumStretch":1.15,"resolution":2048,"margin":4}
```

| Field | Default | Effect |
| --- | --- | --- |
| `method` | `charts` | `charts` grows charts from seed faces while face normals stay within `angle` of the chart's direction, then splits any chart that stretches more than `maximumStretch`. `angle` cuts every edge sharper than `angle`. `seams` cuts only the listed edges. |
| `seams` | none | Edges as `[vertex, vertex]` pairs of indices into one part. Every method honours them. |
| `seamSelect` | none | Edges picked by an edge [`PolySelector`](PolygonModeling.md#selections) on one part, welded into polygons first, added to `seams`. For example `{"kind":"box","element":"edge","low":[-1,0.49,-1],"high":[1,0.51,1]}` cuts around the top of a unit cube. |
| `angle` | 60 | Degrees, 0 to 180 |
| `maximumStretch` | 1.15 | `charts` only, 1 to 1000 |
| `relax` | 0 | Rounds of as-rigid-as-possible relaxation after flattening. Evens out texel density at some cost in angles. |
| `resolution` | 1024 | Texture width in texels, 16 to 16,384 |
| `margin` | 4 | Texels kept clear around each chart, up to a quarter of the resolution |

Each chart is flattened with a least-squares conformal map. The linear system is solved in portable Swift by conjugate gradients with a block Gauss–Seidel preconditioner, the same on every platform. A chart that cannot lie flat without folding or crossing its own outline is cut in two along its middle and flattened again, so a closed surface with no seams still unwraps. This is also why `seams` with a single edge on a cube returns several charts.

Charts are scaled to one texel density, turned to their smallest bounding rectangle and packed by skyline into the unit square. A bisection finds the largest scale that fits with the margin. Vertices are split along seams. Normals, positions and triangle order are unchanged. V runs downward, as in the engine's own shapes.

The result's `uv` report is the one `inspectMesh` gives for the registered model at the same resolution.

## Reduce a mesh

```json
{"name":"HullLOD","source":"Hull","ratio":0.1,"maximumError":0.005}
```

| Field | Effect |
| --- | --- |
| `triangles` | Stop at this many triangles in total. Parts share the budget by size. |
| `ratio` | Or keep this fraction, above 0 and at most 1 |
| `maximumError` | Skip any collapse beyond this distance in metres. Alone, reduces as far as the bound allows. |
| `sharpAngle` | Also keep edges whose faces meet at more than this many degrees, even when shaded smooth |
| `lockBoundaries` | Keep every boundary vertex in place, for pieces that must still fit their neighbours |

Edges collapse in order of quadric error. The error of a collapse is the root mean square distance from the new point to the planes of every original triangle it stands for. It is a good guide to deviation and not a strict bound on it.

Boundaries, UV seams and hard edges are features. A vertex on a feature moves only along it, and a corner where features meet or end stays where it is, so charts keep their outlines and creases stay creased. A point where attributes fan out without a seam, such as the pole of a sphere, also stays. A collapse is skipped when it would turn a face over in space or in the texture, pinch the surface or duplicate a face. Interior vertices move to the point of least error and blend their UVs and normals. Others keep one of the two endpoints.

Each part reports `trianglesBefore`, `collapses`, the worst `error` used, `reachedTarget` and its topology. `reachedTarget` is false when features or the bound stopped the reduction first. A cube asked for four triangles returns twelve.

Collapses distort the texture a little near seams. For the cleanest layout, reduce first and unwrap the result.

## Swift

```swift
import Meridian

let drill = try ShapeRecipe(kind: "cylinder", radius: 0.25, height: 2, segments: 48).build()
let cut = try Mesh.cube().boolean(.difference, with: drill)
print(cut.statistics.topology.isSolid, cut.statistics.topology.volume)
let sides = cut.parts()                       // one mesh per operand

let report = try cut.mesh.topologyReport()
let mended = try scan.repaired(MeshRepairOptions(weldDistance: 1e-4))
print(mended.filledHoles, mended.after.isClosed)

let light = try cut.mesh.decimated(MeshDecimateOptions(targetTriangles: 400, maximumError: 0.002))
let layout = try light.mesh.uvUnwrapped(MeshUnwrapOptions(method: .charts, resolution: 2048, margin: 4))
print(layout.metrics.charts, layout.metrics.overlap, layout.chart.count)
let measured = try layout.mesh.unwrapMetrics(resolution: 2048)
```

`MeshBooleanResult` also carries the operand and source triangle of every result triangle. `MeshUnwrapResult.chart` gives the chart of every triangle. All of it is Foundation only and builds on every target the core does.

Run `swift test --filter "MeshBoolean|MeshRepair|MeshDecimate|MeshUnwrap|MeshToolCommand"` for the checks: closedness, orientation and Euler characteristic of results, volumes against analytic values, coplanar, touching, nested and disjoint operands, layout distortion and overlap, determinism, invalid input, and save and reload through the agent. `MERIDIAN_BOOLEAN_FUZZ=1500` widens the random operand test, which checks `|A∪B| + |A∩B| = |A| + |B|` and `|A−B| = |A| − |A∩B|` on every pair.

## Measured costs

These were single runs on an Apple M5 Ultra with a release build on December 13, 2026 UTC, timed inside one test process while other builds shared the machine. Times cover the Swift call only, without file I/O. Spheres have unit radius. Reproduce them with `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter MeshToolsBenchmarks`.

| Boolean | Triangles in | Union | Difference | Intersection |
| --- | ---: | ---: | ---: | ---: |
| Two offset spheres | 16,128 + 16,128 | 0.041 s | 0.037 s | 0.032 s |
| Two offset spheres | 65,024 + 65,024 | 0.125 s | 0.105 s | 0.089 s |
| Two offset spheres | 261,120 + 261,120 | 0.400 s | 0.340 s | 0.279 s |
| Two offset spheres | 522,728 + 522,728 | 0.787 s | 0.641 s | 0.503 s |
| Sphere less a torus through it | 146,688 + 147,456 | | 0.296 s | |
| Sphere and 400 separate shells | 146,688 + 211,200 | 2.168 s | | |
| A sphere with itself, every face coplanar | 65,024 + 65,024 | | | 1.394 s |

The 261,120-triangle union retriangulated 2,548 source triangles from 14,870 intersecting pairs and needed exact arithmetic for 18,969 decisions. Cost follows the length of the cut and the number of shells to classify more than the size of the operands.

| Operation | Triangles | Time | Result |
| --- | ---: | ---: | --- |
| Topology report | 261,120 | 0.025 s | |
| Repair an unindexed, jittered soup with a 10 µm weld | 261,120 | 1.091 s | closed and oriented |
| Decimate to one half | 261,120 | 0.414 s | error 0.04 mm |
| Decimate to one tenth | 261,120 | 0.871 s | error 0.14 mm |
| Decimate to one hundredth | 261,120 | 0.955 s | error 1.34 mm |
| Unwrap a sphere, `charts`, 2,048 texture | 16,128 | 0.072 s | 13 charts, angle 1.006, coverage 56% |
| Unwrap a sphere, `charts` | 65,024 | 0.411 s | 13 charts, angle 1.003, coverage 57% |
| Unwrap a sphere, `charts` | 261,120 | 3.781 s | 12 charts, angle 1.002, coverage 57% |
| Unwrap a sphere, `angle` | 65,024 | 0.727 s | 2 charts, angle 1.009, area 1.449, coverage 39% |
| Unwrap a sphere, `angle` | 261,120 | 6.986 s | 2 charts, angle 1.005, area 1.447, coverage 40% |
| Unwrap a torus, `charts`, 10 relaxations | 65,536 | 1.713 s | no overlap |

No layout in these runs had overlap or a flipped triangle. Large charts dominate the unwrap time, since each is one sparse solve.

## Limits

- Booleans need closed operands that do not intersect themselves. They do not resolve self-intersections. `booleanMesh` leaves a cut face as triangles; the `boolean` stack entry merges them back into polygons.
- Result positions are floats. Exact intersection points round to the nearest one, and slivers thinner than that are dropped while the surface stays closed. Two sheets closer than float resolution could in principle round through each other. No test has produced it.
- `maximumError` bounds the quadric error, not the Hausdorff distance.
- Chart packing places bounding rectangles, so coverage is typically 40% to 75%. Growing charts by normal direction splits a developable surface such as a cylinder wall that a smarter cut would keep whole. Use `method: "seams"` or `angle` when you know better.
- `seams` names vertices by index, which suits generated meshes. `seamSelect` picks edges by position, normal or topology instead.
- Results are static. A rigged model is read at rest and loses its skin.
