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

`IdolLow` asks for 60 mm edges on flat parts and lets the quads shrink where the surface bends. It has 1,502 quads, written to a GLB as 3,004 triangles, closed and oriented, with a texture layout of 40 charts. `Knob` shows the same remesher as a live stack entry: the 32-segment sphere becomes 294 quads on 296 vertices, and it rebuilds when the sphere's own fields change.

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
| `symmetry` | `x`, `y` or `z` | keep the positive side of that plane through the object's origin, rebuild it, and mirror it. Coordinates across the plane are exact negations and one edge loop lies on the plane. |
| `guides` | at most 256 | polylines on or near the surface, each with 2…4,096 `points` in object space and a `strength` 0…1 (default 1). Quads near a guide turn to run along it. |
| `density` | 0.1…10 per vertex | how many times finer the quads are at each source vertex. Empty, or one value per vertex. |

The stack entry `quadRemesh` holds the same settings under the names every modifier uses, saved only when set:

| Entry field | Option |
| --- | --- |
| `count` | `quads` |
| `size` | `edgeLength` |
| `angle` | `sharpAngle`, in radians |
| `axis` | `symmetry` |
| `adaptive`, `sharp`, `guides`, `density` | the same |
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
| `unwrap` | give the result a texture layout. Without it the result has no UVs. |

The reply carries `quads`, `triangles`, `vertices`, `irregularVertices`, `repairedFaces`, `shells`, `droppedShells`, `filledHoles`, `flippedFaces`, `angleErrorMean` and `angleError95` in degrees, `distance` and `edgeLengthMean` in metres, the bounds `lower` and `upper`, and for a model `path` and `fileBytes`. `distance` is the greater of the two one-sided distances between result and source. With `unwrap` it adds `uv`, the layout report of `unwrapMesh`.

### How it works

The source is checked and scaled to a unit size. Points closer together than a millionth of that size are joined and the slivers between them dropped, holes smaller than one quad are filled, vertices where two sheets touch are split, and shells wound inside out are turned for the work and turned back at the end. Each shell is then coarsened to an even triangle mesh several times finer than the wanted quads, with every vertex projected back onto the source.

On that working mesh a cross field is smoothed: four directions per triangle that follow the principal curvature where the surface bends clearly, run along creases, borders and guides, and vary as little as possible elsewhere. Where the field cannot stay smooth it leaves an irregular vertex. The surface is cut open into a disc, and two coordinates are solved over it whose gradients follow the field and whose values are whole numbers at irregular vertices, across cuts and along edge lines. The integer lines of those coordinates are the edges of the quads, so loops close and no T-junction can appear. The quads are read off, the few openings the grid leaves are closed, and the cage is relaxed along the surface and projected onto the source. A face left facing against the source, as in a groove narrower than a quad, has its corners pulled to the middle of their neighbours until it faces out again.

Work that runs in parallel is split into fixed blocks and combined in order, so the result is the same bytes for any thread count, on every run and platform.

### Measured costs

Release build on Apple silicon (M5 Ultra, 36 cores), run with `MERIDIAN_MESH_BENCHMARK=1 swift test -c release --filter QuadRemeshBenchmarks`. Each time is one call of `quadRemeshed` with its report, from a `PolyMesh` to a `PolyMesh`. Other builds shared the machine during every run. The table is one run; under the heaviest load the same calls took up to five times as long.

| Source | Triangles | Quads asked | Quads built | Irregular vertices | Angle error, mean and 95th | Time |
|---|---|---|---|---|---|---|
| Bumpy ring | 200,344 | 5,000 | 4,977 | 14 | 4.3° and 10.3° | 1.0 s |
| Bumpy ring, one thread | 200,344 | 5,000 | 4,977 | 14 | 4.3° and 10.3° | 1.6 s |
| Bumpy ring | 1,002,528 | 5,000 | 4,942 | 16 | 4.2° and 10.1° | 2.7 s |
| Bumpy ring | 1,002,528 | 20,000 | 19,879 | 36 | 6.8° and 18.0° | 5.1 s |
| Subdivided figure | 475,136 | 5,000 | 5,095 | 40 | 4.1° and 11.4° | 1.5 s |
| Subdivided figure | 118,784 | 3,000 | 3,067 | 40 | 4.2° and 12.1° | 0.5 s |

None of these results holds a triangle or a repaired face.

Through `retopologizeMesh`, which also joins the model's parts, writes the result and measures it against the source, on sculpts made with `generateForm`:

| Source | Triangles | Quads built | Irregular vertices | Repaired faces | Time |
|---|---|---|---|---|---|
| Standing figure | 346,540 | 2,958 | 66 | 0 | 1.5 s |
| Mug with a handle | 450,156 | 5,108 | 31 | 8 | 3.0 s |
| Bust with eye sockets, mouth and surface noise | 619,848 | 4,025 | 118 | 17 | 6.0 s |
| Gear with 24 teeth and seven bores | 821,986 | 4,927 | 362 | 3 | 19 s |

Time goes to three things. Coarsening the source costs about a second per half million triangles. The cross field and the grid grow with the number of quads. The whole numbers are solved in one dense system whose size is the number of irregular vertices, so a surface with hundreds of them, like the gear with fifteen to a tooth, takes several times longer than a smooth one of the same size.

### Limits

- A GLB cannot hold a curved quad, so a model holds each quad as two triangles sharing its diagonal. Use `"as":"shape"` or the stack entry to keep the quads themselves.
- A closed source gives quads alone in nearly every case. Where the grid leaves an opening with an odd number of sides, one triangle closes it and the reply counts it in `triangles`. The tests retopologize six closed forms (sphere, torus, capsule, rounded box, a figure with limbs, an L-shaped bracket) at eight counts from 100 to 3,400 quads: none of the 48 results holds a triangle, and neither do the dense sculpts in the tables above.
- A shell smaller than two quads of the wanted size is left out and counted in `droppedShells`. If every shell is that small the request is refused.
- A hole whose rim is shorter than four quad edges, so smaller than one quad, is closed and counted in `filledHoles`. Larger openings stay open, with an edge loop around them.
- Features closer together than about two quad edges, such as thin fins or narrow grooves, are bridged or rounded off. Ask for more quads, or raise `density` there.
- Dense networks of creases, such as gear teeth two quads wide, cost many irregular vertices: each tooth corner is one. When a part's creases cannot all be kept, it is rebuilt without them rather than failing: its edges then come out rounded over the width of a quad, and the first try is paid for in time. Ask for more quads to keep such edges.
- A sculpt with surface noise whose parts meet in tight grooves, such as an eyeball set into its socket, gets loops around the eyes and mouth but more irregular vertices beside the grooves than a modeller would place, and quads that bridge a groove narrower than themselves. Faces that still face against the source there are counted in `flippedFaces`: 1 of 4,025 on the bust above, 0 on every other surface measured here.
- Rings of very different length that meet without room between them for irregular vertices share one count around. A rod 1 m wide with a 0.2 m bore through it gets twelve quads around both walls, so the quads of the outer wall are four times wider than tall.
- A surface that cannot be laid out at the wanted count is refused with a message naming the piece. A different count usually works.
- `symmetry` keeps the positive side of the plane and discards the other, so the source should be close to symmetric itself.
- Studio sets `density` through a face or vertex selection and has no density painting. An agent can pass per-vertex values directly.
- The result carries positions, sharp edges and parts. UVs, vertex colours and skin weights of the source are not transferred.
