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

The preview writes nothing. Asked for about 6,000 quads, it solves a voxel of 18.9 mm on a lattice of 63 × 87 × 63 cells and predicts 6,000 quads, 6,002 vertices and 1.36 MB for the polygon mesh. The build then writes one closed skin of exactly that many quads, Euler characteristic 2: the three pieces fuse where they overlap and the buried faces are gone. Edges bent more than 40°, at the slab's rim, the post's foot and where the cap meets the post, keep crisp lines of 469 sharp edges. Each source stays a part of its own with its own material: 2,446 quads on the post, 1,682 on the cap and 1,872 on the slab.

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

The report gives `voxel`, `cells`, `faces`, `vertices`, `triangles`, `polygonBytes`, `meshBytes` and `fileBytes`, `closed` and `eulerCharacteristic`, the local bounds `lower` and `upper`, and one entry per part. `shell` appears when a sheet was thickened, `filledPoints` counts lattice points turned inside to keep the skin manifold, `heldVertices` counts vertices kept back from smoothing, projection or fitting so no quad folds, and `mergedFaces` counts quads adaptivity merged away. `joinedPieces` appears when separate pieces were classed as one because their open edges run within a voxel of each other, and counts those pieces. With `transfer`, `unfacing`, `unmatched`, `sharpEdges` and `creasedEdges` come from the transfer.

## Transfer fields

| Field | Range | Effect |
| --- | --- | --- |
| `target` | shape, mesh or model key | The mesh that receives attributes. Model parts are merged; `targetPart` picks one. |
| `source` | shape, mesh or model key | The mesh to copy from. `part` picks one. |
| `parts`, `uvs`, `edges` | default true | What to copy. `edges` copies sharp flags, crease weights and texture seams. |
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

Run `swift test -c release --filter "VoxelRemesh|AttributeTransfer|RemeshCommand|RemeshingDoc"` for the checks: closedness and Euler characteristic of every result, volumes against analytic values, soups, flipped and inside-out input, holes, open and folded sheets, bowls, cavities, solids of loose faces with hairline gaps, sheets that cross or touch, edges and corners of solids turned off the lattice, thin walls, symmetry, the face target, distances to the input, the same bytes for any thread count, seam-safe UVs, thin plates, and the agent operations and stack entry.

## How voxel remeshing works

1. **Soup.** Triangles from every source are welded where positions match exactly. Pieces joined by edges that two triangles share are wound consistently, the way most of each piece's area already faces, so flipped faces stop mattering. An open edge has a partner when another open edge runs alongside it within one voxel: roughly parallel, straight across rather than beyond its end, with each edge's triangle on its own side of the gap, not both on the same side as the two edges of a sheet folded flat are. Each open edge is sampled every half voxel to find how much of it has a partner. Pieces whose edges partner are classed as one and wound alike, as the faces of a solid exported loose or scanned with hairline gaps are; `joinedPieces` counts them. A piece, or such a group, whose holes, each taken as a disc as long around as the part of its loop of open edges that has no partner, cover a fifth of its area or more is a sheet. So a slit cut in one piece and never welded closes too. Other pieces are skins around a volume; their small holes close. Sheets that only cross or touch along a line inside them have no open edge there and stay sheets.
2. **Inside.** A point is inside when the generalised winding number of the skins is above one half in size, or when it lies within half the shell of a sheet. The winding number sums the solid angle each triangle subtends, so it is near 1 inside a closed skin, near 0 outside, and in between across a hole. A bounding volume tree with a second-order dipole expansion answers it in about logarithmic time. Overlaps, self-intersections, nested shells facing out, and holes a few voxels across all come out right.
3. **Lattice.** Only blocks of 8 × 8 × 8 points within reach of a triangle are sampled point by point, and within them only points within about two voxels of the input ask for the winding number. The rest take the answer of their neighbours. Blocks away from the surface are classified by the winding number at their centres, in groups of 4 × 4 × 4 that agree.
4. **Repair.** Lattice points are turned inside until every cell is well composed, so the skin has no pinched vertex or edge. `filledPoints` counts them.
5. **Extraction.** Every lattice edge that crosses the surface gets one quad, from the vertex of each of the four cells around it: dual contouring. A vertex sits at the mean crossing. With `sharpAngle` each crossing is the exact point where the lattice edge meets the input, with that face's normal, and a vertex whose crossings lie on faces bent more than the angle goes where the faces meet. A quad crosses one lattice edge, so all its corners touch the face that edge meets; a vertex on two faces must sit on their line and one on three faces on their corner, or the quads between them bend. A feature that runs across the lattice often passes near a cell without through it, so such a vertex may stand up to a voxel outside its cell. One vertex keeps each corner, and others near it move to the edge from the corner that passes nearest their cells.
6. **Finishing.** Smoothing, projection and adaptivity run in that order, each holding back any vertex whose move would fold a quad. With `sharpAngle` a corner whose two sides run on along a feature line, as three vertices in a row on a crease make, is straight and not a fold. The guard steps a folded quad's vertices back in turn: those off features toward the middle of their cells along their face, then those on features along their line, then those off features up to a quarter voxel off the surface, and only then any to the middle of its cell. Then the row of quads along each feature line is evened: in four rounds a vertex on a line slides along it halfway toward the middle of its two neighbours on the line, and a face vertex beside one line slides within its face, parallel to the line, halfway toward the middle of its two neighbours beside it. Nothing leaves its line or face, a vertex next to a corner or beside two lines stays, moves under a thousandth of a voxel are dropped, and any quad that would fold gets its vertices back. A box along the lattice's axes is already even and does not change. Adaptivity collapses quads across a diagonal where the surface is flat, keeping corners between 30° and 150°, sides within three to one and every vertex between three and six quads, then relaxes the merged area along the surface. With symmetry the lattice is laid symmetric, so the mirror image is exact.
7. **Polygons.** Edges are indexed by sorting, so a million quads become a half-edge mesh without a hash table. Every step that runs in parallel writes its results in a fixed order, so any thread count gives the same bytes.

The engine already has a dual contouring mesher for [generated models](GeneratedModels.md), which meshes signed distance functions built from primitives. Remeshing needs a different front and back end. Its field comes from a triangle soup with no reliable sign, so inside is a winding-number question, not a distance sign. And its output must be quads in a half-edge mesh, closed and manifold by construction, ready for the polygon tools, where the form mesher emits triangles for rendering. The two share the idea of one vertex per cell and the parallel job runner.

## How attribute transfer works

Every target point looks for the nearest source point on a face that turns its way, within `normalAngle`; a point with none takes the nearest of any facing and counts as `unfacing`. Each face takes its part from the source point nearest its centre. For UVs, the source triangles are first joined into charts across edges whose UVs agree on both sides. Each target corner then takes the nearest point in the chart its face's centre found. When that point lies across a seam within the same chart, as at the wrap-around of a sphere, the corner instead extends the UVs of the centre's triangle, so no face spans a seam. A target edge takes a sharp flag or crease weight when its ends and its middle each lie within a fifth of its length of flagged source edges running within 20° of its direction. Searches that filter by facing or chart look no farther than four times the nearest distance plus a fiftieth of the source's diagonal, which keeps them fast when nothing qualifies.

## Measured costs

These were runs on an Apple M5 Ultra (36 cores, 12 of them performance cores) with a release build on December 18, 2026 UTC, timed inside one test process. The input is four overlapping unit spheres of 249,000 triangles each, 996,000 in all, fused into 500,158 quads at a 9.44 mm voxel on a 375 × 391 × 367 lattice. Reproduce them with `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter VoxelRemeshBenchmarks`; add `MERIDIAN_MESH_BENCHMARK_ONE=1` for the single-thread run and its byte comparison.

Runs of the build before exact feature placement and gap joining alternated with runs of this one, six of each, while other builds shared the machine at a load average of 12 to 22.

| Run, 36 threads | Smooth | `sharpAngle` 0.6 |
| --- | ---: | ---: |
| Before, median of six | 1.088 s | 1.118 s |
| Now, median of six | 1.084 s | 1.190 s |
| Now, fastest and slowest | 1.063 s and 1.845 s | 1.157 s and 1.324 s |

The smooth path costs the same: a closed input has no open edges to join. With `sharpAngle` the remesh is about 6% slower, for one ray along each crossed lattice edge in place of a sample of the field, the corner pass and the evening pass. Transferring attributes onto the result took 1.007 s.

Timed one by one, the stages of the smooth path took this long, each the fastest of three runs:

| Stage | Time |
| --- | ---: |
| Weld and wind the soup | 0.104 s |
| Build the distance and winding trees | 0.323 s |
| Solve the voxel for 500,000 quads from a coarse trial | 0.084 s |
| Sample the field | 0.451 s |
| Repair to a well-composed lattice | 0.010 s |
| Extract quads | 0.023 s |
| Guard against folds | 0.003 s |
| Build the half-edge mesh | 0.056 s |

On one thread the smooth remesh took 12.2 s under the same load, and gave the same bytes as on 36. The plan counts about 113 MB for the polygon mesh of 500,158 quads. `previewOnly` costs the soup, the trees and one coarse trial. Cost grows with the area of the surface in voxels and with the input's triangle count, not with the volume enclosed: only the band around the surface is sampled point by point.

## Limits

- Detail thinner than about one voxel is lost: a closed part thinner than a voxel can vanish, and two surfaces closer than a voxel fuse. Use a smaller `size` for thin walls. Sheets are always at least one and a half voxels thick.
- A sheet's rounded rim is only 1.5 voxels across by default, so along a border that does not follow the lattice its quads step in a small sawtooth. `smooth` or a thicker `shell` hides it.
- With `sharpAngle`, quads along a feature line that runs diagonally to the lattice stay less even than elsewhere, because dual contouring places one vertex per cell and the line crosses cells unevenly. Evening halves the spread of their lengths on the turned brick above (0.39 to 0.20 of the mean) and doubles the fifth-percentile ratio of a row quad's shortest to longest side (0.19 to 0.37), but rows still change width where the line steps from one lattice row to the next.
- With `sharpAngle`, edges and corners of solids turned off the lattice land within a tenth of a voxel at 64 voxels across: on a turned brick 0.000, an L-shaped bracket 0.095 at its edges and 0.007 at its corners, and a 96-sided cylinder's rims 0.006, with volume within 0.06%. Where faces meet at a sharp angle and leave less than a voxel between them, as at the tip of a 30° wedge, the guard must move vertices off the line and the edge misses by up to 0.4 voxel. The same happens in a few cells at other sizes: at 97 voxels across, the bracket's edges miss by up to 0.2 voxel and a hexagonal prism's by 0.1.
- The sheet rule is a judgment: a container with an open top is a sheet, a head open at the neck is a skin. Separate patches whose open edges run within a voxel of each other count as one piece. Patches farther apart than that, as a solid with gaps wider than a voxel, count as sheets and come out hollow; use larger voxels, or give `shell` 0 to treat every piece as a skin. The voxel used for this is known before any trial: for a `faces` target it is the size of the first guess, about the square root of one and a half times the area over the target. Past eight million samples along open edges, nothing is joined.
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
| `transfer` | default false | carry the source's UVs, parts, sharp edges, creases and marked seams onto the result, through the same function as `transferAttributes`. A corner past a chart's border carries on in that chart. |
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

The reply carries `quads`, `triangles`, `vertices`, `irregularVertices`, `repairedFaces`, `shells`, `droppedShells`, `filledHoles`, `flippedFaces`, `closed`, `unclosedEdges`, `angleErrorMean` and `angleError95` in degrees, `distance` and `edgeLengthMean` in metres, the bounds `lower` and `upper`, and for a model `path` and `fileBytes`. `distance` is the greater of the two one-sided distances between result and source. When `unclosedEdges` is greater than zero, the reply also lists `unclosedPlaces` (object-space midpoints of every open edge or unclosed grid notch) and a `warning` string so a partial cage is never reported clean. With `unwrap` it adds `uv`, the layout report of `unwrapMesh`.

`QuadRemeshReport` in Swift also names places, in object space: `repairedPlaces` holds the centre of each repaired face, one per `repairedFaces`, `droppedLinePlaces` the middle of each crease line that was left out, one per `droppedLines`, and `unclosedPlaces` the midpoints of any remaining open edges alongside `unclosedEdges` and `closed`. Studio and an agent can point at them instead of searching the whole surface.

A model written by `retopologizeMesh` keeps its quad edges: each GLB primitive carries `extras.meridianPolygonEdges`, one byte per triangle that says which of its sides are polygon edges, so model previews and Studio draw the quads and not the diagonals. Other GLB readers ignore it.

### How it works

The source is checked and scaled to a unit size. Points closer together than a millionth of that size are joined and the slivers between them dropped, holes smaller than one quad are filled, vertices where two sheets touch are split, and shells wound inside out are turned for the work and turned back at the end. Each shell is then coarsened to an even triangle mesh several times finer than the wanted quads, with every vertex projected back onto the source.

On that working mesh a cross field is smoothed: four directions per triangle that follow the principal curvature where the surface bends clearly, run along creases, borders and guides, and vary as little as possible elsewhere. On flat patches bounded by nearly four-fold-isotropic feature loops (such as a circular annulus or disk, where the area-weighted mean boundary 4-RoSy vector in the patch plane has magnitude below 0.05), the faint world-axis tie-breaker is dropped while keeping its diagonal damping so it cannot cancel the decaying radial-tangential field into spurious singularity pairs. Where the field cannot stay smooth it leaves an irregular vertex. The surface is cut open into a disc, and two coordinates are solved over it whose gradients follow the field and whose values are whole numbers at irregular vertices, across cuts and along edge lines. The nested-dissection ordering, symbolic structure, field off-diagonal entries, and solve assembly cache are reused across solves on the same surface (cutting reused layout assembly from ~21 ms to under 1 ms on the gear), factorization uses strided front scheduling and 4-column tiled dense updates, forward and backward solves run per tree level, layout passes stop early when the fold count stalls, and separation tightening updates a single packed upper-triangular rounding state incrementally (using blocked rank-16 updates and a 4-way inner-product accumulator in the dense inverse on large structured systems with at least 256 free unknowns, while flushing every update immediately with a single accumulator on smaller and smooth-surface systems so sequential summation order is preserved) instead of starting over. To stay insensitive to last-place input rounding and scale, decisions use relative tolerances, quantized bucket sorts with index tie-breaks, a 1e-6 symmetry-plane clip snap matching the weld tolerance, and arc-length-interpolated corner detection on structured meshes; dense polygon inputs (at least 4,096 faces containing at least one non-triangle) split convex quads with scale- and rotation-invariant double-precision triangle quality and a 0.5% relative tie-break ordered by sorted diagonal vertex indices so rounding does not flip near-equal quad diagonals; during coarsening, when a narrow 0.002-wide band of edge lengths near the 0.8 cutoff holds more than 5% of all edges (a uniform-grid diagonal spike from dual contouring), the cutoff shifts to the closest empty gap of width at least 0.005 (or the quietest 0.01 valley just above the spike) so rounding cannot flip tens of thousands of edges at once. The integer lines of those coordinates are the edges of the quads, so loops close and no T-junction can appear. When a greedy rounding on a rescued layout folds more than one in forty working triangles, nearby scales are probed on the already-factored solve, ranking non-catastrophic grids ahead of quad-count closeness and retargeting from the first clean candidate's true quad count when all clean candidates lie outside 12%, so intact feature lines are not dropped near bogus folds. The quads are read off, the few openings the grid leaves are closed, and if a structured mesh still leaves 1 to 6 repaired faces (with at most 64 folded triangles), nearby scales are probed on the already-factored solve and accepted only when they eliminate every repair. The cage is then relaxed along the surface and projected onto the source. When a symmetry half-mesh still leaves an unpaired side that would stay open after mirroring, the shell is retried once (reusing its source tree and working mesh) with symmetry repair enabled: when the clipped source has no off-plane borders, spurious border flags caused by partial grid overlap on unpaired off-plane sides are cleared (leaving paired interior sides intact), open chains that begin and end on the mirror plane (such as a dropped cell along a thin dorsal ridge) are bridged with projected on-plane vertices so every face stays a quad, and every on-plane vertex of a border or unpaired side is locked onto the plane (`line` hold, coordinate snapped to `0`) so irregular-pair cleanup, settling and unfolding cannot pull it off the seam. Shells whose plain layout already closes stay unchanged. On structured meshes that finish cleanly with zero repairs or flips, interior vertices along smooth crease segments slide toward even spacing; on dense structured meshes (at least 4,096 source triangles), free vertices in the 2-ring of quads stretched past 2.4 relax locally on the surface with a corner-angle guard so clean rectangles are not sheared into parallelograms, and if a quad stays stretched past 2.85 or bridges a feature by at least 0.60 mean edges, nearby scales are probed on the already-factored solve while rejecting candidates that keep fewer interior sharp edges than the starting cage. On dense smooth meshes (at least 4,096 source triangles) that finish cleanly, if rounding bridges a groove or ridge by at least 0.90 mean edges, unfolding lifts a vertex by at least 0.20 mean edges, or a face grazes the tangent plane (alignment cosine below 0.01), nearby scales are likewise probed on the already-factored solve to pick a tighter, well-oriented phase. A face left facing against the source, as in a groove narrower than a quad, has its corners pulled to the middle of their neighbours and projected back; if snapping pulls a corner right back into the groove, it is eased in damped half-steps without re-projecting until the face turns out again.

Then pairs of irregular vertices are cancelled with two changes that keep every face a quad: an edge between two quads is turned to the other diagonal of their hexagon, or a quad is collapsed across its diagonal. A change is made when it brings the vertices it touches closer to four quads each and leaves quads no further from square, judged by the worst corner, than the ones it removes. Vertices on edge lines and borders never change. Changes are tried in index order for up to six rounds, so the result depends on the cage alone. This thins the rings of alternating three and five that the rounding leaves around eyes and mouths.

Before remeshing, closed cycles of feature edges shorter than one and a half quads (such as tiny triangle blisters left along a smooth rim by dual contouring or booleans) are broken by clearing their longest non-border chain, and short loose ends are trimmed. Crease lines are split where three or more meet and where they turn by more than 60°, and their directions are averaged symmetrically up to a quarter of a quad either way (stopping at junctions or corners sharper than 60° and clamping both walks to the shorter side) so that wavy sculpted edges do not twist the field and smooth curves or lines near corners stay unskewed. When the grid cannot be laid out cleanly with every line, only the short stretches within 1 to 1.5 quads of repaired faces, unclosed non-border openings, flipped faces or pinched slivers beside a crease are left out (along with any leftover stub shorter than 1.5 quads), and the shell is tried again reusing the same working mesh and source tree. If repairs, unclosed openings or flipped faces remain after creases were cleared, the working mesh is rebuilt once or twice from the source with nearby whole lines removed so curvature hidden under the dropped creases is measured. Only when that still leaves an unclosed opening or more than one face in a hundred (and more than eight) repaired is the part rebuilt with no lines at all.

Work that runs in parallel is split into fixed blocks and combined in order, so the result is the same bytes for any thread count, on every run and platform.

### Measured costs

Release build on Apple silicon (M5 Ultra, 36 cores), run with `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter QuadRemeshBenchmarks`. Each time is one call of `quadRemeshed` with its report, from a `PolyMesh` to a `PolyMesh`. Other builds shared the machine during every run. The table is one run; under the heaviest load the same calls took up to five times as long.

| Source | Triangles | Quads asked | Quads built | Irregular vertices | Angle error, mean and 95th | Time |
|---|---|---|---|---|---|---|
| Bumpy ring | 200,344 | 5,000 | 4,977 | 14 | 4.3° and 10.3° | 0.67 s |
| Bumpy ring, one thread | 200,344 | 5,000 | 4,977 | 14 | 4.3° and 10.3° | 1.03 s |
| Bumpy ring | 1,002,528 | 5,000 | 4,942 | 16 | 4.2° and 10.1° | 1.33 s |
| Bumpy ring | 1,002,528 | 20,000 | 19,879 | 36 | 6.8° and 18.0° | 3.62 s |
| Subdivided figure | 475,136 | 5,000 | 5,095 | 40 | 4.1° and 11.4° | 0.94 s |
| Subdivided figure | 118,784 | 3,000 | 3,067 | 40 | 4.2° and 12.1° | 0.34 s |

None of these results holds a triangle or a repaired face.

Dense sculpts and machined parts, run with `MERIDIAN_QUAD_PICTURES=<folder> swift test -c release --filter QuadRemeshPictures`, which also draws each result with its irregular vertices marked. "Before" is integration commit `53f60a1` (unchanged in `QuadRemesh*.swift` from `2e88e3f`); "after" adds the rounding-robustness changes (relative tolerances, quantized sorts, spike-avoiding collapse cutoff, isotropic flat-patch bias suppression, stable quad triangulation, crease evening, angle-guarded aspect relaxation, and nearby-scale probes on already-factored solves) and the solver speedups. Both were measured on the same Apple M5 Ultra (36 cores, release build).

Each cell gives the value before, then after.

| Source | Triangles | Quads | Irregular vertices | Repaired faces | Flipped faces | Edges kept as lines | Distance, in mean edges | Time |
|---|---|---|---|---|---|---|---|---|
| Bust with eye sockets, mouth and surface noise | 619,848 | 3,987 / 3,987 | 82 / 82 | 0 / 0 | 0 / 0 | 54 / 54 | 0.80 / 0.80 | 3.93 / 3.60 s |
| The same bust, `symmetry` `x` | 619,848 | 4,040 / 4,040 | 103 / 103 | 0 / 0 | 0 / 0 | 92 / 92 | 0.75 / 0.75 | 1.94 / 2.49 s |
| Sculpted head with ears | 786,432 | 1,933 / 2,041 | 58 / 58 | 0 / 0 | 0 / 0 | 0 / 0 | 0.38 / 0.39 | 1.46 / 0.93 s |
| Gear with 24 teeth and seven bores | 821,986 | 4,996 / 4,947 | 340 / 338 | 0 / 0 | 0 / 0 | 988 / 981 | 0.54 / 0.57 | 4.58 / 2.79 s |
| Plate with holes and fillets | 460,410 | 2,976 / 3,005 | 44 / 44 | 0 / 0 | 0 / 0 | 153 / 160 | 0.24 / 0.22 | 1.40 / 0.63 s |
| Mug with a handle | 179,034 | 4,910 / 4,920 | 16 / 16 | 0 / 0 | 0 / 0 | 334 / 330 | 0.16 / 0.16 | 0.58 / 0.57 s |
| Lathed tube, 96 segments | 768 | 612 / 612 | 0 / 0 | 0 / 0 | 0 / 0 | 48 / 48 | 0.15 / 0.15 | 0.08 / 0.09 s |
| Tunnel through a block | 180,072 | 1,490 / 1,490 | 16 / 16 | 0 / 0 | 0 / 0 | 0 / 0 | 0.20 / 0.20 | 0.44 / 0.56 s |

Every surface above finishes with 0 repaired faces and 0 flipped faces. The "after" `QuadRemeshPictures` times above are from the lighter-load run (load average ~9.5; under heavier load around 25 to 30, bust ran in 4.17 s, bust mirrored 2.92 s, gear 3.90 s, plate 0.69 s, mug 0.62 s). In alternating three-run standalone checks at load average 26.0 to 26.8 against `53f60a1`, fastest times moved from 4.500 s to 3.804 s on bust, 1.955 s to 1.914 s on mirrored bust, 1.607 s to 0.757 s on plate, 0.684 s to 0.630 s on mug, 0.101 s to 0.104 s on tube, and 0.611 s to 0.482 s on mirrored sculpted head. On the gear, the 5-run benchmark (`MERIDIAN_QUAD_GEAR_BENCH=5`) drops from 4.576 s fastest (4.591 s slowest, load average 6.6 to 8.2) to 2.791 s fastest at lighter load (3.447 s fastest at load average 20 to 24), well under the 6 s target; single-threaded standalone timing drops from 28.79 s to 7.97 s (at load ~22) with identical counts (`4,947` quads, `338` irregular, `0` repaired, `0` flipped, `981` sharp edges, `80` dropped, worst aspect `2.45`). On the mug, suppressing world-axis bias on the circular bottom cap drops worst quad aspect from 2.08 to 1.54 while keeping 16 irregular vertices and 330 sharp edges. On the plate, skipping the dual-contouring edge-length spike keeps all 160 sharp edges with 0 dropped stretches and cuts time from 1.40 s to 0.63 s. On both the unmirrored and symmetric bust, the base mesh stays exact with `53f60a1` (`3,987` quads, `82` irregular, `0.80` distance, `5.49` worst aspect; mirrored `4,040` quads, `103` irregular, `0.75` distance, `3.06` worst aspect).

Profiling the 821,986-triangle gear before these changes (4,655 ms traced across 3 rounds / 16 passes, load ~7) versus after (3,791 ms traced across 2 rounds / 10 passes at heavier load 27.4): layout solves dropped from 1,755 ms to 1,021 ms (reused assembly 20.85 ms to 0.65 ms per pass), rounding and grid checks from 690 ms to 512 ms (plus 387 ms for one untangle and scale probe on a residual fold), cross-field solves from 948 ms to 571 ms, input preparation and crease marking stayed ~193 ms, source tree 235 to 265 ms, working mesh 212 to 285 ms, and cage finish 200 to 175 ms.

Perturbation tests (`QuadRemeshRobustTests`, 11 variants per form: 8 deterministic +/-3 ULP vertex-jitter seeds, a 1e-6 rad rotation around unit(1, 2, 3), and scales 0.37 and 3.7, checked against the exact `QuadRemeshPolishTests` limits with no extra slack, plus a 900 sharp-edge floor and 120 dropped-stretch cap on the gear and 0 dropped on plate and mug; skipped automatically when `CI` is set, where `QuadRemeshPolishTests` covers each platform's own rounding) pass 0/11 failing on all six forms: gear drops from 10/11 failing (worst aspect 4.31) to 0/11 (0 repaired everywhere, worst aspect 2.681593, max distance 0.593, 970 to 1,068 sharp edges, 70 to 106 dropped); plate from 3/11 to 0/11 (worst aspect 2.030043); mug stays 0/11 (worst aspect 1.537502); lathed tube drops from 5/11 failing (worst aspect 3.407) to 0/11 (0 irregular on all 11, worst aspect 2.894758); sculpted head mirrored drops from 7/11 failing (up to 130 irregular and 9 repaired on the rotated variant) to 0/11 (48 irregular on all 11, worst aspect 1.630959); and the noisy bust drops from 9/11 failing (repaired up to 7, flipped up to 4, worst aspect 7.27, distance up to 1.56) to 0/11 (0 repaired, 0 flipped, irregular 74 to 88, worst aspect 5.659852, distance 0.694 to 0.919). An additional 12-seed gear regression (`testGearExtra12PerturbedSeeds`, `ulp9` through `ulp20`, skipped when `CI` is set) passes 0/12 failing with worst aspect `2.720984` (`ulp19`), 0 repaired, 0 flipped, 984 to 1,060 sharp edges, and 72 to 93 dropped stretches; when the initial nearby-scale probe leaves a structured mesh above aspect `3.0`, a wider fallback probe anchored to `laidScale` (accepting up to 4 grid flips before unfolding and a 96%/92% sharp-edge floor) brings `ulp20` from `3.069074` down to `2.357002` (5,029 quads, 1,006 sharp edges, 72 dropped) without altering meshes already at or below `3.0`.

On the Fenling creature sculpt (`Examples/Models/SculptedCreature.jsonl`, `symmetry: "x"`), `retopologizeMesh` at `quads: 2000` through `3000` in steps of 100 closes all 11 cages with 0 triangles, 0 flipped faces and Euler characteristic 2 (at `quads: 2400`, which triggers the symmetry repair retry, 2,424 quads in 1.42 s faster of two runs through `meridian serve` on Apple M5 Ultra, release build; at `quads: 2500`, the plain layout closes unchanged at 2,834 quads).

### Limits

- On a closed source, symmetry-plane notches and spurious off-plane border flags are normalized and closed before assembling; if an opening still cannot be closed (for example a self-touching grid cell), `closed` is `false`, `unclosedEdges` and `unclosedPlaces` list the open edge midpoints, and `retopologizeMesh` includes a `warning` field.
- A GLB cannot hold a curved quad, so a model holds each quad as two triangles sharing its diagonal. Use `"as":"shape"` or the stack entry to keep the quads themselves.
- A closed source gives quads alone in nearly every case. Where the grid leaves an opening with an odd number of sides, one triangle closes it and the reply counts it in `triangles`. The tests retopologize six closed forms (sphere, torus, capsule, rounded box, a figure with limbs, an L-shaped bracket) at eight counts from 100 to 3,400 quads: none of the 48 results holds a triangle, and neither do the dense sculpts in the tables above.
- A shell smaller than two quads of the wanted size is left out and counted in `droppedShells`. If every shell is that small the request is refused.
- A hole whose rim is shorter than four quad edges, so smaller than one quad, is closed and counted in `filledHoles`. Larger openings stay open, with an edge loop around them.
- Features closer together than about two quad edges, such as thin fins or narrow grooves, are bridged or rounded off. Ask for more quads, or raise `density` there.
- Dense networks of creases, such as gear teeth two quads wide, cost many irregular vertices: each tooth corner is one. When a part's creases cannot all be kept, the short stretches near the trouble are left out and the part is tried again: those edges come out rounded over the width of a quad, `droppedLines` counts them and each try is paid for in time. The gear keeps 981 edges of its outlines (all tooth tips, flanks, keyway outlines, and the complete raised-hub bottom ring) with 0 repaired faces, and drops 80 short stretches where creases meet tightly (perturbed variants keep 970 to 1,068 sharp edges and drop 70 to 106 stretches). Ask for more quads to keep finer edges.
- The gear takes 2.79 s fastest at lighter load (3.45 s fastest at load average 20 to 24) on an M5 Ultra (down from 4.58 s); under heavy load from concurrent builds it takes longer.
- A sculpt with surface noise whose parts meet in tight grooves, such as an eyeball set into its socket, gets loops around the eyes and mouth and 0 flipped faces (both unmirrored and mirrored on the bust above), though quads still bridge grooves narrower than themselves (0.80 mean edges on the unmirrored bust and 0.75 mirrored, with worst quad aspect 5.49 on the smooth crown band between the horns and 3.06 mirrored). Parallelizing top-level nested dissection (`QuadFactor.Ordering`, stitched in exact post-order), reusing per-worker front matrices and `QuadFactor.SolveWorkspace`, deferring the initial working-mesh `classify()` call, and eliminating temporary allocations during working-mesh edits and field assembly bring the unmirrored noisy bust from `4.237 s` / `3.571 s` (runs 1 / 2 at commit `c36361a`) down to `3.184 s` / `3.147 s` (round 0: `1.032 s` to `0.923 s`, ~11.9% faster on steady run 2) with bit-identical counts (`3,987` quads, `82` irregular, `0` repaired, `0` flipped, aspect `5.4854`, distance `0.8028`, `54` sharp edges). Remaining time is dominated by the multi-round crease-trim retry sequence on the dense noisy surface (each round re-solves the cross field and 6 layout passes).
- A tube whose wall and bore carry the same quad count around needs no irregular vertices. A rod 1 m wide with a 0.2 m bore through it gets 12 quads around both rings and 0 irregular vertices, so its outer wall quads reach 2.88:1 aspect; a 0.6 m bore keeps 0 irregular vertices at 1.45:1 aspect.
- On dense continuous-spectrum sculpts, last-place input changes can still shift the exact quad count or pole count by a small amount when rounding crosses an edge-collapse boundary, though every tested perturbation stays within its quality limits.
- A surface that cannot be laid out at the wanted count is refused with a message naming the piece. A different count usually works.
- `symmetry` with `positive` or `negative` discards the other side, so the source should be close to symmetric itself. `average` keeps both but splits a difference between them: a part that is only on one side comes out at half strength on both.
- Studio sets `density` through a face or vertex selection and has no density painting. An agent can pass per-vertex values directly.
- The result carries positions, sharp edges and parts, and with `transfer` (also in Studio's Quad remesh modifier panel) it transfers UVs, parts, sharp edges, creases and marked seams through `transferAttributes`. Vertex colours and skin weights of the source are not transferred: a `PolyMesh` holds neither.
- `unwrap` cuts its seams by the unwrapper's usual rules, not along quad loops.

## Drawing a cage by hand

An automatic cage gets most of a form right. Around the eyes, the mouth and the places a rig bends, an artist redraws its loops by hand. Manual retopology does that with polygon editing on top of another object's surface. A shape names a retopology target. Every vertex an edit creates or moves then lands on the target, and five stack entries draw over it: `drawFace`, `drawStrip`, `extendLoop`, `fillPatch` and `relaxOnSurface`. The agent adds them with `shapeEdits` in object space or by the pixels of a `previewAsset` picture. Studio's edit mode adds the same entries from clicks and drags.

### Redraw the loops of a head

This starts from the automatic cage of the sculpted head in `Tests/Fixtures/sculpt-head.json`, with the head kept as its target. It cuts out the faces over one eye and the mouth, and the neck below the jaw. It grows rings of quads inward from each opening's border, fills what is left with quads, relaxes the new vertices on the surface, and checks the result. Symmetry `x` repeats every edit on the other side, so the other eye is redrawn too.

```jsonl
{"op":"importAsset","source":"head.obj","kind":"mesh","name":"Head"}
{"op":"retopologizeMesh","name":"HeadCage","source":"Head","quads":1200,"symmetry":"x","as":"shape","target":true}
{"op":"retopologyInfo","name":"HeadCage"}
{"op":"shapeEdits","name":"HeadCage","action":"append","edits":[{"kind":"delete","select":{"kind":"nearest","element":"face","point":[0.035,-0.005,0.09],"count":16}},{"kind":"delete","select":{"kind":"box","element":"face","low":[-0.03,-0.09,0.05],"high":[0.03,-0.068,0.2]}},{"kind":"delete","select":{"kind":"box","element":"face","low":[-1,-1,-1],"high":[1,-0.165,1]}}]}
{"op":"shapeEdits","name":"HeadCage","action":"append","edits":[{"kind":"extendLoop","select":{"kind":"box","element":"edge","low":[0.005,-0.05,0],"high":[0.08,0.04,0.2]},"amount":0.012,"count":2},{"kind":"extendLoop","select":{"kind":"box","element":"edge","low":[-0.05,-0.105,0.05],"high":[0.05,-0.058,0.2]},"amount":0.005},{"kind":"extendLoop","select":{"kind":"box","element":"edge","low":[-1,-1,-1],"high":[1,-0.15,1]},"amount":0.025,"count":3}]}
{"op":"shapeEdits","name":"HeadCage","action":"append","edits":[{"kind":"fillPatch","point":[0.035,-0.005,0.09]},{"kind":"fillPatch","point":[0,-0.079,0.11],"count":4}]}
{"op":"shapeEdits","name":"HeadCage","action":"append","edits":[{"kind":"relaxOnSurface","select":{"kind":"nearest","element":"vertex","point":[0.035,-0.005,0.09],"count":60},"count":20},{"kind":"relaxOnSurface","select":{"kind":"nearest","element":"vertex","point":[0,-0.079,0.1],"count":60},"count":20},{"kind":"relaxOnSurface","select":{"kind":"box","element":"vertex","low":[-1,-1,-1],"high":[1,-0.15,1]},"count":20}]}
{"op":"retopologyInfo","name":"HeadCage"}
```

Write the head as `head.obj` with `MERIDIAN_HEAD_OBJ="$PWD/head.obj" swift test -c release --filter RetopologyDrawDocTests`. Then save the script as `Scripts/Cage.jsonl` in a fresh project, copy `head.obj` into it and run it.

```sh
m="$PWD/.build/release/meridian"
ws="$(mktemp -d)"
"$m" project create Clay --workspace "$ws" --folder models=Art/Models
cp head.obj "$ws/"
"$m" run @scripts/Cage.jsonl --workspace "$ws" --linked
```

The head is 393,216 quads. `retopologizeMesh` turns it into `HeadCage`, 1,160 quads that are closed and symmetric, with 36 poles: 22 vertices where three quads meet and 14 where five do. `"target":true` keeps `Head` as the cage's target. The first `retopologyInfo` reports a largest distance of 3.8 mm from the head.

After the eleven entries the cage has 1,222 faces, all quads, with no flipped faces. It is still exactly symmetric, and every vertex is within 0.0001 mm of the head (`vertexDistance` 3.2e-8 m). The largest distance of a face centre is 3.8 mm, where flat quads sag under the cheekbones. The neck now ends in an open loop of 30 edges. Each eye is ringed by two rows of quads, the lips by one row that runs along the mouth line, and the neck by three rings. The poles went from 36 to 101 (54 vertices of valence three, 44 of valence five and 3 of valence six). They sit where a new ring meets the old grid: at the corners of each opening, at the mouth corners and beside the nose. The test of this page checks these numbers.

### The target

A shape of kind `polygons` or `mesh` can name another asset as its retopology target. While it is set:

- every vertex a polygon edit creates or moves is laid on the target's surface, at the nearest point, raised by `offset` along the target's smooth normal;
- the stack's starting polygons are laid on it too. When the target changes, for example when a sculpt gets another stroke or a sphere gets a new radius, the cage rebuilds on the new surface;
- with `symmetry`, after every edit the cage is rebuilt as an exact mirror of the side the edit worked on. Vertices near the plane are put on it and shared by both halves, so the centre loop stays welded.

The target is tracked like a boolean or shrinkwrap operand. Changing it rebuilds the cage, renaming it follows the rename, and deleting it is refused while a cage reads it.

| Field | Range | Meaning |
| --- | --- | --- |
| `target` | a shape, mesh or model | the surface, read in the shape's own object space. Not the shape itself. |
| `part` | index or material name | one part of a model target. Default every part. |
| `offset` | ±1,000,000 m, default 0 | how far the cage stays above the surface, along its normal. A small positive value keeps the cage visible over the target. |
| `symmetry` | `x`, `y` or `z` | keep the cage mirrored across that plane through the origin. |
| `weld` | 0…1,000,000 m, default a five-hundredth of the target's size | vertices this close to the plane, or past it, go onto it. |

The agent sets the target three ways:

- `retopologyTarget` on an existing or new shape. A missing shape is made as an empty cage.
- The `retopology` object of the `shape` operation.
- `"target":true` on `retopologizeMesh` with `"as":"shape"`, which keeps the source as the target of the automatic cage.

`{"op":"retopologyTarget","name":"HeadCage","clear":true}` removes the target and keeps every edit. It is refused while an entry still draws by pixels, because pixels need a surface to land on. `shapeEdits` with `"action":"apply"` bakes the stack and keeps the target.

### Drawing kinds

These are stack entries like every other [modifier](Modifiers.md). `shapeEdits` adds them, `shapeModifiers` lists them, and they are applied, reordered or removed the same way. With a target, each places what it makes on the surface. Without one, points stay where they are given.

| Kind | Fields | What it does |
| --- | --- | --- |
| `drawFace` | `points` (3 or 4), or `uv`/`imagePixels`/`pixels` with `view` or `sheet` (optional `picture`); `limit`; `normal`; `part` | one quad or triangle. A corner within `limit` of an open vertex joins it (default a quarter of the mean side). The face winds to agree with the faces it touches, or else to face out of the target. |
| `drawStrip` | `points`, or `uv`/`imagePixels`/`pixels` (2…4,096) with `view` or `sheet` (optional `picture`); `amount` width; `count` 1…4,096 or `size` quad length; `limit`; `normal` | a row of quads along a line, `amount` wide, laid on the surface. Its ends join open vertices within `limit` (default 0.3 of the smaller quad side), so a strip started on an open edge continues it. |
| `extendLoop` | `select` open edges; `amount`; `count` 1…64; `limit` | `count` rows of quads grown outward from runs of selected open edges, reaching `amount` metres along the surface in all. Rows leave the border at right angles and keep their width around corners. A whole border loop grows a ring. New vertices within `limit` of other open vertices join them, so a row that reaches another piece closes onto it. |
| `fillPatch` | `select` an open edge, or `point` near a hole; `count` 2…5 sides, or `points` near the corners to keep | fills a closed border loop with quads only (see below). |
| `relaxOnSurface` | `select` vertices, default all; `count` 1…1,000 rounds, default 10; `amount` 0…1, default 0.5 | evens the spacing. Each free vertex steps toward the mean of its neighbours within the tangent plane and lands back on the surface. Open borders and vertices of sharp or creased edges stay, so mark a loop sharp to keep it. Vertices on the mirror plane slide along it. Without a target it relaxes along the cage's own normals. |

`uv` gives normalized `[u, v]` coordinates from 0 to 1 from the top left of one picture (`view`, or `sheet` with `picture`). `imagePixels` gives `[x, y]` pixels of the image (whole-sheet pixels with `sheet`, or pixels within `view.width × view.height` with `view`). `pixels` keeps its existing meaning: normalized `[u, v]` with `view`, or whole-image `[x, y]` with `sheet`. Picture coordinates are kept as authored and cast along the resolved view against the target each time the stack runs, so a cage drawn on a picture follows the target too. `points` land on the target at the nearest point, or along `normal` when it is given.

A drawn corner that only touches the cage at a vertex, with no shared edge yet, keeps a copy of that vertex. The copies are welded as soon as the faces around them close, which lets faces be drawn around a ring in any order.

Ordinary polygon edits keep working on a cage and keep it on the surface. A moved vertex goes to the nearest point. `loopCut`, `insertLoop` and `slideLoop` put their new and slid vertices on the surface. Modifiers with their own targets (shrinkwrap, solidify, array, mirror), whole-mesh rebuilds, and UV edits (`seam`, `uv*`) are not snapped or re-mirrored, so unwrapping and packing keep separate UVs on both sides of a symmetric cage. Marked UV seams are preserved and mirrored when a geometry edit runs.

### Filling a border

`fillPatch` picks the loop's corners at the vertices where its border turns most. There are `count` corners, or by default one per sharp turn, from 2 to 5. When the loop is too short for that many sides, the default falls back to four. The corners are then moved as little as possible so the side counts close with quads, and the region is filled:

| Sides | Least border edges | Pattern |
| --- | --- | --- |
| 4 | 4 | one grid when opposite sides have equal counts, with no pole inside. When opposite sides differ, a 4-sided patch steps counts down through interior 3- and 5-poles (nested caps and 3-grid corners) instead of placing a corner on a straight side. |
| 2 | 4 | one grid whose other two corners lie on the two sides, across the loop: rows along a slit, or half its sides for a round opening. No pole inside. |
| 3 | 6 | a 3-pole in the middle, joined to a point on each side, with a grid at each corner. |
| 5 | 10 | a 5-pole in the middle, joined to a point on each side, with a grid at each corner. |

The border needs an even number of edges. An odd one cannot be filled with quads alone and is refused with the count. When the border projects cleanly to a plane, `fillPatch` gathers candidate layouts: the standard 2- to 5-sided patterns, 4-sided step-down layouts when opposite sides differ, and (when neither `count` nor `points` is given) concave-corner decompositions that split at reflex corners along an interior diagonal or through a central hub with matching spoke counts so no boundary vertex receives more than two new quads.

Candidates are evaluated in two stages in the normalised 2D plane before lifting onto the target. For a loop of at least 24 edges that straddles the mirror plane with two opposite crossings (and no explicit `count` or `points`), an `O(m)` fast path screens only the exact-seam pole-free 4-sided grids first and skips enumerating the full candidate set when at least two valid seam-aligned grids are strictly convex with `fan <= 2` and every corner at least 5°. Stage 1 screens topologies with a harmonic (Tutte) embedding and, when a concave border folds, a short unit-disk pullback or seeded untangle. Stage 2 refines the top candidates starting from the Stage 1 embedding (recomputing Tutte or pullback only if a free corner stays concave) with a barrier-regularised conformal Garanzha-Kaporin solver plus up to two reweighted rounds that emphasize corners under 38° and adjacent edges past 3.4:1. When no candidate reaches the target (corners at least 30°, edge-length ratio at most 4:1, no collinear 180° corner and at most two new quads per boundary vertex), every corner is at least 60°, the loop is not thinner than 5:1, and adjacent boundary edges exceed 3.8:1, `fillPatch` also tries pillowing the best candidate with one inset ring.

Every valid candidate is ranked deterministically by a discrete quality tier first (preserving strict weak ordering): (0) boundary fan at most 2 meeting the 30° and 4:1 targets; (1) boundary fan at most 2 with every corner at least 10°; (2) boundary fan of 3 where every vertex with more than two new quads sits at a reflex border corner above 210°, free corners are convex, every corner is at least 15° and no corner exceeds 178°; (3) remaining layouts with boundary fan at most 2 (a corner under 10°); (4+) remaining layouts with boundary fan 3 or more. On a concave loop with no explicit `count` or `points`, Stage 1 evaluates up to 12 reflex-only fan-3 candidates only when no `fan <= 2` layout reaches 10°. Within a tier, candidates rank by a quantised 0...1 deficit or score combining worst and mean corner angle and edge-length ratio, then by fewest interior poles, then by smallest pole valence defect, and finally by corner-mismatch cost. When a loop straddles the symmetry plane, patterns aligned with the two plane crossings are prioritised and checked for seam alignment in 2D before lifting to 3D. Only the top-ranked candidate (or the first few if curved projection or the mirror check rejects one; if the exact-seam fast path finds no valid 3D lift, the full search runs) is lifted onto the target, with cached per-face surface normals during unfolding and up to 12 rounds of quality-guarded surface relaxation on convex borders that stop before any face flips or degrades. Explicit `points` stay pinned to the nearest valid standard pattern for those corners. If no fold-free fill exists with the chosen corners, `fillPatch` refuses and tells you to pick other corners with `points`, draw a strip across the hole first, or change the side count.

### Checks

`retopologyInfo` returns the cage's checks, and `upTo` checks it after the first entries only:

| Field | Meaning |
| --- | --- |
| `vertices`, `faces`, `quads`, `triangles`, `ngons` | counts of used vertices and of faces. |
| `allQuads`, `notQuads` | whether every face is a quad, and the first 256 faces that are not. |
| `poles`, `poleCounts` | inner vertices where other than four edges meet: the first 256 with their `vertex`, `valence` and `position`, and how many there are of each valence. |
| `openEdges`, `borderPoles` | open edges, and border vertices with more than three edges. |
| `target`, `offset` | the target and offset. |
| `vertexDistance` | largest distance of a vertex from the surface raised by `offset`. It is 0 when every vertex lies where it should. |
| `distance`, `meanDistance` | largest and mean distance of vertices and face centres from the surface. A flat quad sags below a curved surface, so this shows how closely the cage follows the form. |
| `flipped`, `flippedCount` | faces whose normal points against the target's: the first 256, and how many. |
| `symmetric` | with symmetry, whether every vertex has its exact mirror image. |

### In Studio

In edit mode, a cage with a target is shown over the target itself. The target is drawn in place in clay, dimmed, and the cage's edges and vertices are drawn on top, never hidden by it. The Retopology panel at the top of the edit tools picks the target, the offset and the mirror plane. It shows the hint for the tool in use and lists the checks.

| Tool | Use |
| --- | --- |
| Draw | Click to place points on the target. A click within 12 points of an open vertex lands on it. The fourth click adds the quad, and every two clicks after that add the next quad of the strip from its last edge. Return adds a triangle from three points, Delete takes the last point back, Escape drops the points, and a second Escape leaves the tool. A press within 6 points of an open vertex always places a point. Elsewhere, a press on an open edge acts on the edge: drag it outward to grow a row as far as the pointer reaches, or click it to fill the loop it belongs to. |
| Strip | Click the points of a line and press Return for a strip along it, a tenth of the line wide or as wide as the last strip. |
| Extend loop | Grows one row from the selected open edges, as wide as they are long on average. |
| Fill patch | Fills the loop of the selected open edge. |
| Relax | Relaxes the selection, or the whole cage. |
| Relax brush | Drag over vertices to relax them, one entry per stroke. |

Each click that adds a face, each drag and each stroke is one stack entry and one undo step.

### How it works

The target's polygons are read once into a surface: a bounding volume tree of its triangles, smooth vertex normals, and the weld size. The surface is kept with the stack's inputs and rebuilt only when the target changes. `PolyMesh`, `Mesh` and `Texture2D` cache their 128-bit `StackDigest` content hash in a thread-safe write-once box (`PolyMesh` replaces its box whenever `positions`, `groups` or `normalWeighting` changes, and unmutated copies share it), so neither Studio nor the agent re-hashes an unchanged target on each edit. In Studio, single-shape recipe edits execute once via `modelShape` and are recorded as compact in-place undo steps (`ShapeStep`) that share unchanged base polygons and leave unrelated assets untouched whenever no binding, collider, deformable, cloth, hair, garment, vibration or retarget state depends on the shape or its dependants; otherwise Studio falls back to a full scene checkpoint. Each entry runs as usual on the cage, and then every vertex it created or moved is placed. A point given in object space goes to the nearest point of the surface. A point given by pixels is cast as a ray from the picture's camera through that pixel, and its first hit is used. Either way it is raised by `offset` along the smoothed normal there. `drawStrip` casts the points between its marks along the normal blended between the marks, so they don't drift sideways off a chord that cuts deep under a curved target.

With symmetry, the side the entry worked on is kept. Its vertices within `weld` of the plane go onto it, and the other side is rebuilt as its exact mirror image, joined along the plane. A vertex where the two halves only touch keeps one copy per side, so the mirror never makes a fan that is not a surface. The stack's starting polygons are placed and mirrored the same way before the first entry. This is what makes a cage follow a changed target.

New faces are joined to the cage through a builder that splits vertices where separate fans of faces touch, then welds those copies as soon as joining them gives a valid surface. `drawFace` and `drawStrip` check every new face against the surface normal (or view direction) and refuse flipped, degenerate, bowtie or self-overlapping quads. `extendLoop` walks each run of open edges, steps square to it along the surface by `amount` divided by `count` per row, clamps rows that would overshoot the mirror plane, and joins new vertices that land within `limit` of open vertices only when doing so does not fold the quad. If a row would fold or cross itself, another row or an existing open edge, `extendLoop` pulls the colliding vertices back or shrinks the row to stop short before the crossing; if even the first row cannot advance without folding, it refuses and names the offending edges. `fillPatch` chooses a fold-free pattern, solves and untangles its inner vertices in a normalised flat plane (falling back to a checked 3D Coons patch only when the border does not project simply to one plane), lifts them onto the target and checks every face against the surface normal (and the mirror seam when the loop straddles the symmetry plane). `relaxOnSurface` moves each free vertex toward its neighbours' mean in the tangent plane and lands it on the surface again, round by round, halving or skipping any step that would fold or flip a previously valid face.

The checks read the cage and the surface: valence per vertex, distance by nearest point, and face normals against the target's normal at the face centre. Every step runs in a fixed order, so the same stack gives the same cage on every run.

### Measured costs

Release build on Apple silicon (M5 Ultra, 36 cores), run with `MERIDIAN_RETOPOLOGY_BENCHMARK=1 swift test -c release --filter RetopologyDrawDocTests`. Each time is the median of five runs on the head and its cage from the example above. Other builds loaded the machine during the run.

| Work | Faces | Before | After |
| --- | --- | ---: | ---: |
| Preparing the target's surface | 393,216 quads | 347 ms | 343 ms |
| `drawFace`, one quad on an empty cage, mirrored | 0 to 2 | 0.02 ms | 0.02 ms |
| `drawStrip` of 16 quads, mirrored | 0 to 32 | 0.15 ms | 0.15 ms |
| `extendLoop`, one row from the neck | 1,222 to 1,252 | 2.21 ms | 1.99 ms |
| `fillPatch` of the eye (step 6, 18 edges, mirrored) | 1,154 to 1,198 | 4.95 ms | 4.88 ms |
| `fillPatch` of the mouth (step 7, 22 edges, `count: 4`) | 1,198 to 1,222 | 5.36 ms | 4.54 ms |
| `fillPatch` of the neck (30 edges) | 1,222 to 1,276 | 13.29 ms | 3.75 ms |
| `relaxOnSurface`, whole cage, 10 rounds | 1,222 | 28.29 ms | 27.49 ms |
| `transform` of every vertex, each laid on the surface | 1,222 | 2.55 ms | 2.25 ms |
| Checks | 1,222 | 4.63 ms | 4.40 ms |
| The whole stack of 11 entries, from its start | 1,222 | 34.23 ms | 33.09 ms |

Measured in Studio (`MERIDIAN_STUDIO_BENCHMARK=1 swift test -c release --filter RetopologyStudioTests`) on the same 393,216-quad head target and 11-entry cage (median of five runs). Before these changes, a fresh `applyMeshEdit` spent 43.7 ms + 41.1 ms in two `game.save()` calls (serialising the 16.8 MB scene), 102.6 ms in `SceneBytes.residualEqual`, about 9.3 ms per `StackDigest` call on the 393,216-quad polygon target (called roughly five times per click; 6.3 ms on an imported `Mesh`), and executed `applying(edit)` twice; undo spent 422.5 ms in `game.load` plus 43.7 ms checkpointing.

| Studio click | Before | Raw engine step | After | Studio overhead |
| --- | ---: | ---: | ---: | ---: |
| Fresh `extendLoop` | 179.68 ms | 2.29 ms | 3.83 ms | +1.54 ms |
| Fresh mouth `fillPatch` | 193.19 ms | 4.28 ms | 5.37 ms | +1.09 ms |
| Fresh neck `fillPatch` | 235.93 ms | 25.90 ms | 28.02 ms | +2.12 ms |
| Cached `extendLoop` + undo | 641.27 ms | 2.29 ms | 1.83 ms | - |

Through the agent on the imported 393,216-quad `head.obj` (`RetopologyDrawDocTests`), a single fresh `shapeEdits` append of `extendLoop` takes 3.15 ms median (1.99 ms in the engine step, +1.16 ms overhead), and `retopologyInfo` takes 4.93 ms median (down from roughly 60 ms). The worked example's multi-edit `shapeEdits` calls drop from about 70 ms each to 4.50 ms (`delete`, 3 entries), 7.23 ms (`extendLoop`, 3 entries), 10.75 ms (`fillPatch`, 2 entries) and 13.35 ms (`relaxOnSurface`, 3 entries). The automatic cage is the slow step: `retopologizeMesh` on the 786,432 triangles of the head took 4.9 s in this run.

### Limits

- A point is placed at the nearest point of the target. A point given far inside a strongly curved target can land beside where it was meant to go. Give `normal`, or draw by pixels, to cast along a direction instead.
- With symmetry, `extendLoop` stops rows at the mirror plane, and any drawing edit whose result would fold or flip faces when mirrored is refused. A `fillPatch` loop that straddles the mirror plane searches for a seam-aligned pattern so mirroring does not open a gap along the plane, which adds candidate checks compared with an off-plane patch.
- `fillPatch` targets at least 30° corners, at most 4:1 edge-length ratios, and at most two new quads per boundary vertex, but borders with extreme adjacent edge-length ratios at sharp corners (such as a 32.5° arrow tip where a 2.24 m edge meets a 0.29 m edge), 15:1 narrow slots with few edges along the long side, or three-sided loops whose longest side equals the sum of the other two cannot satisfy both bounds simultaneously; they still fill fold-free with the best available candidate.
- `fillPatch` can still refuse a deeply concave hole or a choice of explicit `points` when no fold-free quad layout fits those corners, returning a message suggesting other `points`, a strip across the hole first, or a different side count. Strongly non-planar loops that cannot project simply to a single plane fall back to a checked 3D Coons patch and are refused if it folds.
- `fillPatch` with `count: 4` remains pole-free when opposite sides have equal counts, and adds interior pole-pair step-downs when opposite sides differ (such as 7, 2, 1, 2).
- On a strongly concave hole with a large adjacent boundary ratio on a 90° corner (such as an L-hole with sides 1, 4, 4, 3, 2, 4, an 8:1 jump), pillowing brings the edge ratio under 4:1 at the cost of a corner near 23° and extra quads.
- `relaxOnSurface` skips vertex updates smaller than 0.00003 of the target's size and reuses a face's cached surface normal while its centre moves by at most 0.0005 of the target's size; symmetry post-checks still compare exact face normals for every changed face.
- `fillPatch` untangling allows a simple concave (dart) quad at a fixed reflex boundary corner, such as a 4-edge arrowhead, where both triangles along its interior diagonal face outward.
- `extendLoop` stops short when a row would fold or cross itself, another row or an existing open edge, or refuses naming the edges when even a tiny step cannot advance without folding. A row that stops short may end closer than `amount` or add fewer than `count` rows.
- `drawFace` and `drawStrip` refuse flipped, degenerate, bowtie and self-overlapping quads. Ordinary polygon edits such as `transform` are not fold-checked; `relaxOnSurface` never flips or folds a face that was already valid, and leaves already-flipped faces alone unless the move keeps them valid.
- `drawStrip` cannot close a loop on itself. Draw the ring in two strips, or grow it with `extendLoop`.
- A border with an odd number of edges cannot be filled with quads. Add or remove a face on its rim first.
- A drawn face that only touches the cage at a corner keeps its own copy of that vertex until a shared edge joins them.
- Drawing by pixels needs a target, and clearing the target is refused while such entries remain.
- In Studio, a click snaps to open vertices within 12 points, and a press within 6 points of one places a point rather than acting on an edge. Studio has no snapping to edges or the middle of faces.
- New rings add poles where they meet the old grid. The example's cage has 101 poles against the automatic cage's 36. Hand-drawn faces control where the poles go, not how many there are.
- The 18-edge eye loop in step 6 includes a 21.2:1 single-quad slit flanked by four reflex corners (up to 277.6°). No `fan <= 2` 2D candidate exceeds 0.38° (`16` quads, max angle 278.4°). The reflex-only fan-3 fallback chooses a 22-quad split with minimum angle 28.55°, maximum angle 149.1°, maximum edge ratio 21.20 and 3 interior poles (all four fan-3 vertices sit at reflex corners above 210°). One-row pillowing was tested and rejected because it places three parallel strips inside the narrow slit (maximum edge ratio 238.6:1) and leaves a hairline ring around the loop.
- On the imported `head.obj` cage, the exact-seam fast path chooses the 54-quad pole-free neck grid (`minAngle` 27.02°, `meanMinAngle` 62.38°, `maxAngle` 174.4°, `maxEdgeRatio` 23.03, `meanEdgeRatio` 3.11) over the previous 56-quad grid (`minAngle` 14.61°, `meanMinAngle` 68.83°, `maxAngle` 175.0°, `maxEdgeRatio` 23.25, `meanEdgeRatio` 2.77), trading a small dip in mean angle and mean edge ratio for nearly double the worst-corner angle at 3.75 ms. In `RetopologyStudioTests`, the unexported `sculpt.polyMesh()` head yields a slightly different automatic cage whose 30-edge neck loop still has a 5.58° corner (`fan` 3) and takes 25.9 ms raw; Studio overhead stays 2.1 ms.
- `relaxOnSurface` keeps open borders and sharp edges fixed. Any other loop that should stay must be marked sharp first.
