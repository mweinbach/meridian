# Remeshing

Remeshing replaces a mesh's faces with new ones laid out for the next job, and carries what the old faces held over to the new ones.

There are two remeshers. Voxel remeshing, first on this page, gives an even skin of quads for sculpting and cleanup. [Quad retopology](#quad-retopology), in the last section, gives a light cage whose edge loops follow the shape, for rigging, subdividing and unwrapping.

`remeshMesh` rebuilds any input as an even, all-quad skin that is closed, manifold and wound outward: the starting point for sculpting, for smoothing and subdivision, and for meshes that came from booleans, scans or kitbashing. `transferAttributes` copies parts, UVs, sharp edges and creases from one mesh onto another that covers it. The `voxelRemesh` stack entry does the first and, by default, the second, live inside a shape. Every operation runs through the CLI, as an MCP tool and inside a [worker draft](ParallelAuthoring.md); the operations and the Studio control call the same engine functions.

## Voxel remesh a kitbash

Three pieces placed over each other become one bollard: a post, a ball cap sunk into its top, and a rotated slab under its foot.

```jsonl
{"op":"shape","name":"Post","kind":"cylinder","radius":0.15,"height":0.9,"segments":32}
{"op":"shape","name":"Cap","kind":"sphere","radius":0.2,"segments":32}
{"op":"remeshMesh","name":"Bollard","faces":6000,"sharpAngle":40,"sources":[{"source":"Post"},{"source":"Cap","position":[0,0.45,0]},{"source":"cube","position":[0,-0.45,0],"scale":[0.5,0.1,0.5],"yaw":0.4}],"previewOnly":true}
{"op":"remeshMesh","name":"Bollard","faces":6000,"sharpAngle":40,"sources":[{"source":"Post"},{"source":"Cap","position":[0,0.45,0]},{"source":"cube","position":[0,-0.45,0],"scale":[0.5,0.1,0.5],"yaw":0.4}]}
{"op":"put","name":"Bollard","mesh":"Bollard","position":[0,0.5,0]}
```

The preview writes nothing. Asked for about 6,000 quads, it solves a voxel of 18.9 mm on a lattice of 63 × 87 × 63 cells and predicts 6,000 quads, 6,002 vertices and 1.36 MB for the polygon mesh. The build then writes one closed skin of exactly that many quads, Euler characteristic 2: the three pieces fuse where they overlap and the buried faces are gone. Edges bent more than 40°, at the slab's rim, the post's foot and where the cap meets the post, keep crisp lines of 380 sharp edges. Each source stays a part of its own with its own material: 2,432 quads on the post, 1,696 on the cap and 1,872 on the slab.

A sheet has no inside, so it gets a thickness instead. This tent-shaped awning is four triangles with open borders:

```jsonl
{"op":"writeMesh","name":"Awning","positions":[[-1,0,-0.5],[1,0,-0.5],[1,0.4,0.5],[-1,0,0.5],[0,0.25,0]],"indices":[0,4,1, 1,4,2, 2,4,3, 3,4,0]}
{"op":"remeshMesh","name":"AwningSolid","source":"Awning","resolution":64,"shell":0.04,"smooth":2}
```

The voxel is 2 m / 64 = 31.25 mm. The asked 40 mm shell is raised to the least the lattice can hold, one and a half voxels, and reported as `shell` 0.046875. The result is one closed slab with rounded rims, 6,332 quads, Euler characteristic 2. Its underside faces away from the only surface the input has, so about half its vertices report as `unfacing`: they take attributes from the nearest face of any facing, which on a sheet is the right one.

## Carry attributes to another mesh

```jsonl
{"op":"remeshMesh","name":"Skin","source":"sphere","resolution":32,"transfer":false}
{"op":"transferAttributes","name":"SkinUV","target":"Skin","source":"sphere"}
```

The first line remeshes the built-in sphere without carrying anything: 4,824 quads with no UVs. The second gives each face UVs from one chart of the sphere, so the 9,648 triangles keep their count while the vertices on the seam split, 4,826 into 4,977. Nothing is `unmatched` and nothing `unfacing`.

## The stack entry

```jsonl
{"op":"shape","name":"Lump","kind":"box","radius":0.3,"height":0.4,"edits":[{"kind":"voxelRemesh","resolution":40,"smooth":2,"adaptivity":0.5}]}
{"op":"shapeTopology","name":"Lump"}
```

A 0.6 × 0.4 × 0.6 m box becomes 4,653 quads, coarser across its flat sides where adaptivity merged them, one closed shell with Euler characteristic 2. Its volume is 0.14375 m³ against the box's 0.144 m³. The 101 new edges that lie along the box's edges take its sharp flags. The entry reruns whenever the shape above it changes. In Studio, **Voxel remesh** sits with the modifier tools and offers the same fields.

## Remesh fields

| Field | Range | Effect |
| --- | --- | --- |
| `source` | shape, mesh or model key | The mesh to rebuild, read at rest. `part` picks one zero-based model part. |
| `sources` | list of `{source, part, position, scale, yaw, pitch, roll}` | Or several meshes placed in metres and radians and fused into one. Each keeps its own part. |
| `size` | 0.00001...100000 m | Voxel edge. |
| `resolution` | 4...2048, default 128 | Or voxels along the longest side of the bounds. |
| `faces` | 8...1048576 | Or about this many quads. The voxel is solved from a coarse trial; the count lands within about a tenth. |
| `sharpAngle` | 0...180° | Keep edges bent more than this crisp. Omit it for a smooth skin to sculpt. |
| `project` | 0...1, default 0 | Pull each vertex this far toward the nearest input point that faces the same way. No quad is let fold. |
| `smooth` | 0...100, default 0 | Rounds of volume-keeping smoothing. |
| `adaptivity` | 0...1, default 0 | Merge quads in flat areas into larger quads. 0 keeps every quad one voxel wide. |
| `symmetry` | `x`, `y` or `z` | Mirror exactly across that plane through the origin, keeping the positive side. Mirrored vertices match to the bit. |
| `shell` | 0...100000 m | Thickness for open sheets, default one and a half voxels. Values under that are raised to it. 0 treats every piece as a skin. |
| `transfer` | default true | Carry parts, UVs, sharp edges and creases from the input. False writes one part with no UVs. |
| `threads` | 1...64, default every core | Worker threads. The result is the same bytes for any count. |
| `previewOnly` | | Report the voxel, lattice, predicted quads, vertices and bytes without building or writing. |
| `name`, `path`, `overwrite` | | As for the [mesh tools](MeshTools.md): a new model key, default `@models/<name>.glb`. |

Give at most one of `size`, `resolution` and `faces`. A lattice is at most 2,048 voxels along a side and 24 million blocks of 8³ points in all, and a result at most 1,048,576 quads. A request over either limit is refused with a message saying which way to change the voxel, and nothing is written.

The report gives `voxel`, `cells`, `faces`, `vertices`, `triangles`, `polygonBytes`, `meshBytes` and `fileBytes`, `closed` and `eulerCharacteristic`, the local bounds `lower` and `upper`, and one entry per part. `shell` appears when a sheet was thickened, `filledPoints` counts lattice points turned inside to keep the skin manifold, `heldVertices` counts vertices kept back from smoothing, projection or fitting so no quad folds, and `mergedFaces` counts quads adaptivity merged away. With `transfer`, `unfacing`, `unmatched`, `sharpEdges` and `creasedEdges` come from the transfer.

## Transfer fields

| Field | Range | Effect |
| --- | --- | --- |
| `target` | shape, mesh or model key | The mesh that receives attributes. Model parts are merged; `targetPart` picks one. |
| `source` | shape, mesh or model key | The mesh to copy from. `part` picks one. |
| `parts`, `uvs`, `edges` | default true | What to copy. `edges` copies sharp flags and crease weights. |
| `distance` | above 0, at most 1000000 m | Farthest a point looks for the source. Points beyond keep what they had and count as `unmatched`. Default any distance. |
| `normalAngle` | 0...180°, default 60 | Source faces turned further than this from a point's normal are passed over, so a thin part takes its own side. |
| `threads` | 1...64 | As above. |

The result has one part per source part, each with its material.

## Swift

```swift
import Meridian

let options = VoxelRemeshOptions(faces: 200_000, sharpAngle: 0.6, smooth: 1, threads: 12)
let plan = try PolyMesh.voxelRemeshPlan([hull, mast], options)          // size, lattice, predicted quads and bytes
let fused = try PolyMesh.voxelRemeshed([hull, mast], options)
print(fused.mesh.faceCount, fused.size, fused.filledPoints)

let source = try PolyMesh(hull)
let (remesh, transfer) = try source.voxelRemeshed(options, transfer: AttributeTransferOptions(threads: 12))
let dressed = try remesh.mesh.transferringAttributes(from: source, values: [mask])
print(dressed.unfacing, dressed.values[0].count)
```

`transferringAttributes` also blends per-vertex channels such as masks or skin weights across the source triangle under each target vertex. `PolyMesh.gathering` joins meshes without welding, and `faces(inPart:)` takes one part as a mesh of its own. All of it is Foundation only.

Run `swift test -c release --filter "VoxelRemesh|AttributeTransfer|RemeshCommand|RemeshingDoc"` for the checks: closedness and Euler characteristic of every result, volumes against analytic values, soups, flipped and inside-out input, holes, open and folded sheets, bowls, cavities, thin walls, symmetry, the face target, distances to the input, the same bytes for any thread count, seam-safe UVs, thin plates, and the agent operations and stack entry.

## How voxel remeshing works

1. **Soup.** Triangles from every source are welded where positions match exactly. Pieces joined by edges that two triangles share are wound consistently, the way most of each piece's area already faces, so flipped faces stop mattering. A piece whose holes, each taken as a disc as long around as its loop of open edges, cover a fifth of its area or more is a sheet. Other pieces are skins around a volume; their small holes close.
2. **Inside.** A point is inside when the generalised winding number of the skins is above one half in size, or when it lies within half the shell of a sheet. The winding number sums the solid angle each triangle subtends, so it is near 1 inside a closed skin, near 0 outside, and in between across a hole. A bounding volume tree with a second-order dipole expansion answers it in about logarithmic time. Overlaps, self-intersections, nested shells facing out, and holes a few voxels across all come out right.
3. **Lattice.** Only blocks of 8 × 8 × 8 points within reach of a triangle are sampled point by point, and within them only points within about two voxels of the input ask for the winding number. The rest take the answer of their neighbours. Blocks away from the surface are classified by the winding number at their centres, in groups of 4 × 4 × 4 that agree.
4. **Repair.** Lattice points are turned inside until every cell is well composed, so the skin has no pinched vertex or edge. `filledPoints` counts them.
5. **Extraction.** Every lattice edge that crosses the surface gets one quad, from the vertex of each of the four cells around it: dual contouring. A vertex sits at the mean crossing, or, with `sharpAngle`, at the point that best fits the input's planes, which keeps edges and corners crisp.
6. **Finishing.** Smoothing, projection and adaptivity run in that order, each holding back any vertex whose move would fold a quad. Adaptivity collapses quads across a diagonal where the surface is flat, keeping corners between 30° and 150°, sides within three to one and every vertex between three and six quads, then relaxes the merged area along the surface. With symmetry the lattice is laid symmetric, so the mirror image is exact.
7. **Polygons.** Edges are indexed by sorting, so a million quads become a half-edge mesh without a hash table. Every step that runs in parallel writes its results in a fixed order, so any thread count gives the same bytes.

The engine already has a dual contouring mesher for [generated models](GeneratedModels.md), which meshes signed distance functions built from primitives. Remeshing needs a different front and back end. Its field comes from a triangle soup with no reliable sign, so inside is a winding-number question, not a distance sign. And its output must be quads in a half-edge mesh, closed and manifold by construction, ready for the polygon tools, where the form mesher emits triangles for rendering. The two share the idea of one vertex per cell and the parallel job runner.

## How attribute transfer works

Every target point looks for the nearest source point on a face that turns its way, within `normalAngle`; a point with none takes the nearest of any facing and counts as `unfacing`. Each face takes its part from the source point nearest its centre. For UVs, the source triangles are first joined into charts across edges whose UVs agree on both sides. Each target corner then takes the nearest point in the chart its face's centre found. When that point lies across a seam within the same chart, as at the wrap-around of a sphere, the corner instead extends the UVs of the centre's triangle, so no face spans a seam. A target edge takes a sharp flag or crease weight when its ends and its middle each lie within a fifth of its length of flagged source edges running within 20° of its direction. Searches that filter by facing or chart look no farther than four times the nearest distance plus a fiftieth of the source's diagonal, which keeps them fast when nothing qualifies.

## Measured costs

These were runs on an Apple M5 Ultra (36 cores, 12 of them performance cores) with a release build on December 17, 2026 UTC, timed inside one test process. The input is four overlapping unit spheres of 249,000 triangles each, 996,000 in all, fused into 500,158 quads at a 9.44 mm voxel on a 375 × 391 × 367 lattice. Reproduce them with `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter VoxelRemeshBenchmarks`; add `MERIDIAN_MESH_BENCHMARK_ONE=1` for the single-thread run and its byte comparison.

| Run, 36 threads | Machine | Smooth | `sharpAngle` 0.6 | Transfer onto the result |
| --- | --- | ---: | ---: | ---: |
| Earlier the same day, same path for closed input | otherwise idle | 1.290 s | 1.362 s | |
| Best of four | other builds running, load average 40 to 60 | 1.817 s | 1.617 s | 1.234 s |
| Worst of four | same | 2.790 s | 2.909 s | 1.444 s |

Timed one by one, the stages took this long, each the fastest of the four loaded runs:

| Stage | Time |
| --- | ---: |
| Weld and wind the soup | 0.114 s |
| Build the distance and winding trees | 0.358 s |
| Solve the voxel for 500,000 quads from a coarse trial | 0.104 s |
| Sample the field | 0.699 s |
| Repair to a well-composed lattice | 0.016 s |
| Extract quads | 0.033 s |
| Guard against folds | 0.004 s |
| Build the half-edge mesh | 0.057 s |

On one thread the smooth remesh took 23.6 s under the same load, and gave the same bytes as on 36. The plan counts about 113 MB for the polygon mesh of 500,158 quads. `previewOnly` costs the soup, the trees and one coarse trial. Cost grows with the area of the surface in voxels and with the input's triangle count, not with the volume enclosed: only the band around the surface is sampled point by point.

## Limits

- Detail thinner than about one voxel is lost: a closed part thinner than a voxel can vanish, and two surfaces closer than a voxel fuse. Use a smaller `size` for thin walls. Sheets are always at least one and a half voxels thick.
- A sheet's rounded rim is only 1.5 voxels across by default, so along a border that does not follow the lattice its quads step in a small sawtooth. `smooth` or a thicker `shell` hides it.
- With `sharpAngle`, a feature line that runs diagonally to the lattice gets irregular quads along it, because dual contouring places one vertex per cell.
- The sheet rule is a judgment: a container with an open top is a sheet, a head open at the neck is a skin. A closed object made of separate patches that do not share their corner positions counts as sheets and comes out hollow. Give `shell` 0 to treat every piece as a skin.
- `normalAngle` cannot tell two sides of a sheet apart, since the sheet has one. `unfacing` counts those points without anything going wrong.
- Results are static. A rigged model is read at rest and loses its skin.

## Quad retopology

Quad retopology turns a dense triangle surface, such as a sculpt, a scan or a boolean result, into a light cage of quads whose edge loops follow the shape: around limbs, necks and openings, along creases, and with as few irregular vertices as the form allows. The cage is what an artist would otherwise draw by hand before rigging, subdividing or unwrapping.

It is one engine function, `PolyMesh.quadRemeshed(_:)`. The agent operation `retopologizeMesh`, the stack entry `quadRemesh` and Studio's Quad remesh modifier all call it, so they give the same quads for the same settings.

### Retopologize a sculpt

This sculpts a small idol as a blended form, builds a symmetric 1,500-quad cage of it as an editable shape, builds a second cage by edge length as a model with a texture layout, and shows the stack entry on a plain sphere.

```jsonl
{"op":"generateForm","name":"Idol","triangleBudget":120000,"form":{"kind":"union","blend":0.05,"children":[{"kind":"ellipsoid","radii":[0.22,0.2,0.2],"position":[0,1.05,0]},{"kind":"ellipsoid","radii":[0.26,0.36,0.2],"position":[0,0.55,0]},{"kind":"mirror","axis":"x","blend":0.04,"children":[{"kind":"union","blend":0.04,"children":[{"kind":"capsule","from":[0.24,0.72,0],"to":[0.62,0.6,0.04],"radius":0.07,"radius2":0.05},{"kind":"capsule","from":[0.13,0.3,0],"to":[0.16,-0.2,0.02],"radius":0.1,"radius2":0.07},{"kind":"capsule","from":[0.1,1.2,0],"to":[0.22,1.42,-0.02],"radius":0.05,"radius2":0.025}]}]}]}}
{"op":"retopologizeMesh","name":"IdolCage","source":"Idol","quads":1500,"symmetry":"x","as":"shape"}
{"op":"shapeTopology","name":"IdolCage"}
{"op":"exportOBJ","name":"IdolCage","path":"idol.obj","polygons":true}
{"op":"retopologizeMesh","name":"IdolLow","source":"Idol","edgeLength":0.06,"adaptive":0.5,"unwrap":true}
{"op":"inspectMesh","source":"IdolLow","merge":true}
{"op":"shape","name":"Knob","kind":"sphere","radius":0.3,"segments":32,"edits":[{"kind":"quadRemesh","count":300}]}
{"op":"shapeTopology","name":"Knob"}
{"op":"retopologizeMesh","name":"IdolEven","source":"Idol","quads":800,"symmetry":"x","symmetrySide":"average","as":"shape"}
{"op":"put","name":"Idol","mesh":"IdolLow","position":[0,0.3,-3]}
{"op":"save"}
```

Save it as `Scripts/Retopology.jsonl` in a fresh project and run it.

```sh
m="$PWD/.build/release/meridian"
ws="$(mktemp -d)"
"$m" project create Grove --workspace "$ws" --folder models=Art/Models
"$m" run @scripts/Retopology.jsonl --workspace "$ws" --linked
```

The sculpt is one closed shell of 107,940 triangles. `IdolCage` comes back as 1,444 quads and no triangles on 1,446 vertices, closed, with 40 irregular vertices: three or five quads meet at the ends of the horns, hands and feet, at the shoulders and at the crotch, and four everywhere else. Quad corners are 5.8° from a right angle on average and 15.9° at the 95th percentile. No point of either surface is farther than 14 mm from the other, a third of the 40 mm mean edge. Because `symmetry` is `x`, the left half is the exact mirror of the right, and one edge loop runs up the middle on the plane.

`IdolLow` asks for 60 mm edges on flat parts and lets the quads shrink where the surface bends. It has 1,502 quads, written to a GLB as 3,004 triangles, closed and oriented, with a texture layout of 40 charts. `Knob` shows the same remesher as a live stack entry: the 32-segment sphere becomes 294 quads on 296 vertices, and it rebuilds when the sphere's own fields change. `IdolEven` lets both halves of the idol count: every point is moved halfway to the mirror image of the other side before one side is rebuilt and mirrored.

### Where it runs

| Where | How |
| --- | --- |
| Swift | `PolyMesh.quadRemeshed(_ options: QuadRemeshOptions)`, or `quadRemeshedReporting(_:)` for the mesh and a `QuadRemeshReport` |
| Agent | `retopologizeMesh`, through the CLI, as an MCP tool and inside a [worker draft](ParallelAuthoring.md) |
| Shape stack | an entry of kind `quadRemesh` in `edits`, listed by `shapeModifiers` like every other [modifier](Modifiers.md) |
| Studio | Quad remesh in the modifier list, with the same fields |

### Options

`QuadRemeshOptions` is Codable. Unknown keys are refused, and every value is checked before any work starts.

| Field | Range | Meaning |
| --- | --- | --- |
| `quads` | 6…120,000 | wanted number of quads. The result lands within about a tenth of it. Give this or `edgeLength`, one of them. |
| `edgeLength` | 0.000001…1,000,000 m | wanted quad edge. A size that would need more than 120,000 quads is refused. |
| `adaptive` | 0…1, default 0 | how much smaller quads get where the surface bends. With `quads` the count holds and flat parts get larger quads. With `edgeLength` that length holds on flat parts and bent parts get more quads. Sizes change through pairs of irregular vertices, never through T-junctions. |
| `sharp` | default true | keep creases, edges marked sharp and part borders as edge lines. Open borders always stay edge lines. |
| `sharpAngle` | 0.05…π radians, default 40° | an edge bent more than this is a crease. |
| `symmetry` | `x`, `y` or `z` | rebuild one side of that plane through the object's origin and mirror it. Coordinates across the plane are exact negations and one edge loop lies on the plane. |
| `symmetrySide` | `positive` (default), `negative` or `average`; only with `symmetry` | the side kept. `average` first moves every source point halfway to the mirror image of the surface across the plane, so both sides count. |
| `transfer` | default false | carry the source's UVs onto the result, through the same function as `transferAttributes`. A corner past a chart's border carries on in that chart. |
| `guides` | at most 256 | polylines on or near the surface, each with 2…4,096 `points` in object space and a `strength` 0…1 (default 1). Quads near a guide turn to run along it. |
| `density` | 0.1…10 per vertex | how many times finer the quads are at each source vertex. Empty, or one value per vertex. |

The stack entry `quadRemesh` holds the same settings under the names every modifier uses, saved only when set:

| Entry field | Option |
| --- | --- |
| `count` | `quads` |
| `size` | `edgeLength` |
| `angle` | `sharpAngle`, in radians |
| `axis` | `symmetry` |
| `sides` | `symmetrySide` |
| `adaptive`, `sharp`, `guides`, `density`, `transfer` | the same |
| `select` of edges | the selected edges, chained end to end, become guides of strength 1 |
| `select` of faces or vertices, with `amount` 0.1…10 (default 2) | quads are `amount` times finer in the selection |

`retopologizeMesh` takes the option fields with `sharpAngle` in degrees (3…180, default 40), and these:

| Field | Meaning |
| --- | --- |
| `name` | key of the new model, or of the new shape with `"as":"shape"`. |
| `source` | a shape, mesh or model, read at rest. A shape is read as its polygons, with its sharp edges and parts. |
| `part` | one zero-based part of a model. Without it all parts are rebuilt as one surface: part borders become edge lines and every quad keeps the material of the part under it. |
| `as` | `model` (default) writes a GLB. `shape` registers an editable shape of kind `polygons` that holds the quads exactly. |
| `path`, `overwrite` | as for the other [mesh tools](MeshTools.md). `overwrite` also allows replacing a shape of that name. |
| `unwrap` | give the result a new texture layout. Without it or `transfer` the result has no UVs; asking for both is refused. |

The reply carries `quads`, `triangles`, `vertices`, `irregularVertices`, `repairedFaces`, `shells`, `droppedShells`, `filledHoles`, `flippedFaces`, `angleErrorMean` and `angleError95` in degrees, `distance` and `edgeLengthMean` in metres, the bounds `lower` and `upper`, and for a model `path` and `fileBytes`. `distance` is the greater of the two one-sided distances between result and source. With `unwrap` it adds `uv`, the layout report of `unwrapMesh`.

`QuadRemeshReport` in Swift also names places, in object space: `repairedPlaces` holds the centre of each repaired face, one per `repairedFaces`, and `droppedLinePlaces` the middle of each crease line that was left out, one per `droppedLines`. Studio and an agent can point at them instead of searching the whole surface.

A model written by `retopologizeMesh` keeps its quad edges: each GLB primitive carries `extras.meridianPolygonEdges`, one byte per triangle that says which of its sides are polygon edges, so model previews and Studio draw the quads and not the diagonals. Other GLB readers ignore it.

### How it works

The source is checked and scaled to a unit size. Points closer together than a millionth of that size are joined and the slivers between them dropped, holes smaller than one quad are filled, vertices where two sheets touch are split, and shells wound inside out are turned for the work and turned back at the end. Each shell is then coarsened to an even triangle mesh several times finer than the wanted quads, with every vertex projected back onto the source.

On that working mesh a cross field is smoothed: four directions per triangle that follow the principal curvature where the surface bends clearly, run along creases, borders and guides, and vary as little as possible elsewhere. Where the field cannot stay smooth it leaves an irregular vertex. The surface is cut open into a disc, and two coordinates are solved over it whose gradients follow the field and whose values are whole numbers at irregular vertices, across cuts and along edge lines. The integer lines of those coordinates are the edges of the quads, so loops close and no T-junction can appear. The quads are read off, the few openings the grid leaves are closed, and the cage is relaxed along the surface and projected onto the source. A face left facing against the source, as in a groove narrower than a quad, has its corners pulled to the middle of their neighbours until it faces out again.

Then pairs of irregular vertices are cancelled with two changes that keep every face a quad: an edge between two quads is turned to the other diagonal of their hexagon, or a quad is collapsed across its diagonal. A change is made when it brings the vertices it touches closer to four quads each and leaves quads no further from square, judged by the worst corner, than the ones it removes. Vertices on edge lines and borders never change. Changes are tried in index order for up to six rounds, so the result depends on the cage alone. This thins the rings of alternating three and five that the rounding leaves around eyes and mouths.

Crease lines are split where three or more meet and where they turn by more than 60°, and their directions are averaged over about a quad so that a wavy sculpted edge does not twist the field. When the grid cannot be laid out with every line, only the lines within one and a half quads of the faces that folded or needed repair are left out and the part is tried again, at most twice. Only when that still leaves more than one face in a hundred repaired is the part rebuilt with no lines at all.

Work that runs in parallel is split into fixed blocks and combined in order, so the result is the same bytes for any thread count, on every run and platform.

### Measured costs

Release build on Apple silicon (M5 Ultra, 36 cores), run with `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter QuadRemeshBenchmarks`. Each time is one call of `quadRemeshed` with its report, from a `PolyMesh` to a `PolyMesh`. Other builds shared the machine during every run. The table is one run; under the heaviest load the same calls took up to five times as long.

| Source | Triangles | Quads asked | Quads built | Irregular vertices | Angle error, mean and 95th | Time |
|---|---|---|---|---|---|---|
| Bumpy ring | 200,344 | 5,000 | 4,977 | 14 | 4.3° and 10.3° | 0.9 s |
| Bumpy ring, one thread | 200,344 | 5,000 | 4,977 | 14 | 4.3° and 10.3° | 1.3 s |
| Bumpy ring | 1,002,528 | 5,000 | 4,942 | 16 | 4.2° and 10.1° | 1.9 s |
| Bumpy ring | 1,002,528 | 20,000 | 19,879 | 36 | 6.8° and 18.0° | 4.6 s |
| Subdivided figure | 475,136 | 5,000 | 5,095 | 40 | 4.1° and 11.4° | 1.3 s |
| Subdivided figure | 118,784 | 3,000 | 3,067 | 40 | 4.2° and 12.1° | 0.5 s |

None of these results holds a triangle or a repaired face.

Dense sculpts and machined parts, run with `MERIDIAN_QUAD_PICTURES=<folder> swift test -c release --filter QuadRemeshPictures`, which also draws each result with its irregular vertices marked. "Before" is the remesher without the pair cancelling, the averaged line directions and the local dropping of crease lines; both values were measured on the same machine on the same day.

Each cell gives the value before, then after.

| Source | Triangles | Quads | Irregular vertices | Repaired faces | Flipped faces | Edges kept as lines | Distance, in mean edges | Time |
|---|---|---|---|---|---|---|---|---|
| Bust with eye sockets, mouth and surface noise | 619,848 | 4,025 / 4,098 | 118 / 86 | 17 / 3 | 1 / 1 | 0 / 21 | 1.05 / 1.65 | 4.2 / 5.1 s |
| The same bust, `symmetry` `x` | 619,848 | 4,076 / 3,984 | 115 / 99 | 3 / 0 | 0 / 2 | 0 / 10 | 0.89 / 1.19 | 1.9 / 3.3 s |
| Sculpted head with ears | 786,432 | 1,933 / 1,933 | 64 / 58 | 0 / 0 | 0 / 0 | 0 / 0 | 0.37 / 0.38 | 1.4 / 1.4 s |
| Gear with 24 teeth and seven bores | 821,986 | 4,927 / 5,000 | 362 / 402 | 3 / 6 | 0 / 0 | 0 / 236 | 0.59 / 0.54 | 11.1 / 14.4 s |
| Plate with holes and fillets | 460,410 | 3,020 / 2,952 | 60 / 46 | 18 / 0 | 0 / 0 | 159 / 92 | 0.24 / 0.35 | 1.1 / 1.8 s |
| Mug with a handle | 179,034 | 4,898 / 5,133 | 28 / 32 | 9 / 0 | 1 / 0 | 340 / 136 | 0.17 / 0.47 | 1.2 / 2.2 s |
| Lathed tube, 96 segments | 768 | 612 / 577 | 0 / 16 | 0 / 0 | 0 / 0 | 48 / 52 | 0.15 / 0.15 | 0.1 / 0.2 s |
| Tunnel through a block | 180,072 | 1,476 / 1,548 | 22 / 16 | 1 / 0 | 0 / 0 | 12 / 0 | 0.22 / 0.20 | 0.5 / 1.0 s |

On the bust the pair cancelling thins the rings of irregular vertices around the eyes and mouth, and the averaged line directions let 21 edges of the lips and eyelids stay edge lines where before every crease was dropped. The three faces still repaired, and the one flipped, sit where an eyeball meets its socket. On the plate and the mug every repaired face is gone, paid for with fewer edges kept: the creases near the trouble are left out and come out rounded. The tube's outer wall quads were 2.9 times wider than tall before and are at most 1.9 now: the wall gets more quads around than the bore, through eight pairs of irregular vertices on the end caps. Times are longer mostly because a part whose layout fails is tried again with fewer lines, and partly because other builds shared the machine.

Time goes to three things. Coarsening the source costs about a second per half million triangles. The cross field and the grid grow with the number of quads. The whole numbers are solved in one dense system whose size is the number of irregular vertices, so a surface with hundreds of them, like the gear with fifteen to a tooth, takes several times longer than a smooth one of the same size; that solve now runs its row updates in parallel. The gear is laid out three times: once with every crease, then twice more with only the creases near its failures left out. Each try costs 3 to 4.5 s, of which the field is 0.5 to 1 s and the whole numbers 1 to 2.5 s.

### Limits

- A GLB cannot hold a curved quad, so a model holds each quad as two triangles sharing its diagonal. Use `"as":"shape"` or the stack entry to keep the quads themselves.
- A closed source gives quads alone in nearly every case. Where the grid leaves an opening with an odd number of sides, one triangle closes it and the reply counts it in `triangles`. The tests retopologize six closed forms (sphere, torus, capsule, rounded box, a figure with limbs, an L-shaped bracket) at eight counts from 100 to 3,400 quads: none of the 48 results holds a triangle, and neither do the dense sculpts in the tables above.
- A shell smaller than two quads of the wanted size is left out and counted in `droppedShells`. If every shell is that small the request is refused.
- A hole whose rim is shorter than four quad edges, so smaller than one quad, is closed and counted in `filledHoles`. Larger openings stay open, with an edge loop around them.
- Features closer together than about two quad edges, such as thin fins or narrow grooves, are bridged or rounded off. Ask for more quads, or raise `density` there.
- Dense networks of creases, such as gear teeth two quads wide, cost many irregular vertices: each tooth corner is one. When a part's creases cannot all be kept, the ones near the trouble are left out and the part is tried again: those edges come out rounded over the width of a quad, `droppedLines` counts them and each try is paid for in time. The gear keeps 236 edges of its outlines and loses most tooth tips. Ask for more quads to keep such edges.
- The gear takes 14 s, over the 6 s wanted: three layouts of a surface with about 400 irregular vertices.
- A sculpt with surface noise whose parts meet in tight grooves, such as an eyeball set into its socket, gets loops around the eyes and mouth but more irregular vertices beside the grooves than a modeller would place, and quads that bridge a groove narrower than themselves. Faces that still face against the source there are counted in `flippedFaces`: 1 of 4,098 on the bust above, 2 on its mirrored cage, 0 on every other surface measured here.
- Rings of very different length get different counts around only through pairs of irregular vertices between them. A rod 1 m wide with a 0.2 m bore through it gets eight pairs on each end cap, and its outer wall quads are at most 1.9 times wider than tall.
- On the noisy bust the cage lies farther from the source than before, 1.65 mean edges at worst against 1.05, where quads now bridge the eye grooves instead of folding into them.
- A surface that cannot be laid out at the wanted count is refused with a message naming the piece. A different count usually works.
- `symmetry` with `positive` or `negative` discards the other side, so the source should be close to symmetric itself. `average` keeps both but splits a difference between them: a part that is only on one side comes out at half strength on both.
- Studio sets `density` through a face or vertex selection and has no density painting. An agent can pass per-vertex values directly.
- The result carries positions, sharp edges and parts, and with `transfer` the UVs. Vertex colours and skin weights of the source are not transferred: a `PolyMesh` holds neither.
- `unwrap` cuts its seams by the unwrapper's usual rules, not along quad loops.
