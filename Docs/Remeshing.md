# Remeshing

Remeshing replaces a mesh's faces with new ones laid out for the next job, and carries what the old faces held over to the new ones.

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
