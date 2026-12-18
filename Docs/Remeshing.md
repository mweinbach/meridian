# Remeshing

Remeshing rebuilds a surface with new faces and keeps its shape. This page covers the remeshers one section each.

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
