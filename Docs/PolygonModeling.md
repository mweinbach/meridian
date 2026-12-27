# Polygon modeling

A shape recipe can carry a stack of polygon edits. The engine builds the primitive, welds it into quads and n-gons, applies the edits in order and triangulates the result for rendering, physics and export. The stack is saved with the scene in place of the mesh, so a reload rebuilds the same vertices bit for bit on every platform. Change an early step, such as the box size, and the later steps run again on the new geometry.

Every example below runs as agent operations. Use them with `meridian call`, a JSONL script or the MCP tools. The repository test `PolygonModelingDocTests` runs each block in this file.

## A bevelled crate

```jsonl
{"op":"shape","name":"crate","kind":"box","radius":0.4,"height":0.8,"edits":[{"kind":"bevel","select":{"kind":"sharp"},"amount":0.025,"count":3},{"kind":"inset","select":{"kind":"union","of":[{"kind":"normal","direction":[1,0,0]},{"kind":"normal","direction":[-1,0,0]},{"kind":"normal","direction":[0,0,1]},{"kind":"normal","direction":[0,0,-1]}]},"amount":0.06,"depth":-0.015}]}
{"op":"put","name":"Crate","mesh":"crate","position":[0,0.4,0]}
{"op":"shapeTopology","name":"crate"}
```

The box arrives with its twelve edges marked sharp, because its triangles carry split normals there. `bevel` rounds those edges with three segments 25 mm wide; where three strips meet at a corner, the hole is closed with a fan around a pole on the rounded profile. `inset` then shrinks each side panel 60 mm inside its border and sinks it 15 mm. `shapeTopology` reports 96 vertices, 224 edges and 130 faces, one closed shell with Euler characteristic 2.

## A chair from one slab

```jsonl
{"op":"shape","name":"chair","kind":"box","radius":0.22,"height":0.04,"edits":[{"kind":"loopCut","select":{"kind":"nearest","element":"edge","point":[0,0.02,0.22]},"count":4},{"kind":"loopCut","select":{"kind":"nearest","element":"edge","point":[0.22,0.02,0]},"count":4},{"kind":"extrude","mode":"individual","select":{"kind":"union","of":[{"kind":"nearest","element":"face","point":[0.18,-0.02,0.18]},{"kind":"nearest","element":"face","point":[-0.18,-0.02,0.18]},{"kind":"nearest","element":"face","point":[0.18,-0.02,-0.18]},{"kind":"nearest","element":"face","point":[-0.18,-0.02,-0.18]}]},"amount":0.42},{"kind":"extrude","select":{"kind":"box","element":"face","low":[-1,0.01,-1],"high":[1,0.03,-0.15]},"amount":0.45},{"kind":"bevel","select":{"kind":"sharp","angle":0.5},"amount":0.004}]}
{"op":"put","name":"Chair","mesh":"chair","position":[1.2,0.44,0]}
{"op":"shapeTopology","name":"chair","select":{"kind":"normal","direction":[0,-1,0]}}
```

The seat is a 44 cm slab 4 cm thick. The first loop cut seeds on an edge that runs along X, so its four cuts cross X; the second seeds along Z. Top and bottom become a 5 × 5 grid. The four bottom corner cells extrude 42 cm down as separate legs. The back is the rear row of top cells, picked by face centroid, raised 45 cm. A 4 mm bevel softens every edge bent more than 0.5 rad. With an `angle` the sharp selector measures the current geometry, so it also finds the right-angled edges the extrusions just made, which carry no sharp flag. The final query lists the downward faces: the seat underside and the four leg feet.

## A mug with a handle

```jsonl
{"op":"shape","name":"mug","kind":"cylinder","radius":0.04,"height":0.1,"segments":16,"edits":[{"kind":"loopCut","select":{"kind":"nearest","element":"edge","point":[0.04,0,0]},"count":3},{"kind":"inset","select":{"kind":"normal","direction":[0,1,0]},"amount":0.005},{"kind":"extrude","select":{"kind":"shrink","of":[{"kind":"normal","direction":[0,1,0]}]},"amount":-0.09},{"kind":"extrude","select":{"kind":"union","of":[{"kind":"box","element":"face","low":[0.03,0.026,-0.01],"high":[0.05,0.049,0.01]},{"kind":"box","element":"face","low":[0.03,-0.049,-0.01],"high":[0.05,-0.026,0.01]}]},"amount":0.03},{"kind":"transform","select":{"kind":"box","element":"face","low":[0.06,0.026,-0.01],"high":[0.08,0.049,0.01]},"rotation":[0,0,-1.5708],"pivot":[0.0685,0.025,0]},{"kind":"transform","select":{"kind":"box","element":"face","low":[0.06,-0.049,-0.01],"high":[0.08,-0.026,0.01]},"rotation":[0,0,1.5708],"pivot":[0.0685,-0.025,0]},{"kind":"delete","select":{"kind":"box","element":"face","low":[0.06,-0.03,-0.01],"high":[0.1,0.03,0.01]}},{"kind":"bridge","select":{"kind":"boundary"},"count":2},{"kind":"crease","select":{"kind":"union","of":[{"kind":"box","element":"edge","low":[-1,0.049,-1],"high":[1,0.051,1]},{"kind":"box","element":"edge","low":[-1,-0.051,-1],"high":[1,-0.049,1]}]},"amount":1},{"kind":"subdivide","count":2}]}
{"op":"put","name":"Mug","mesh":"mug","position":[-1,0.05,0]}
{"op":"shapeTopology","name":"mug","upTo":8}
{"op":"shapeTopology","name":"mug"}
{"op":"exportOBJ","name":"mug","path":"mug.obj","polygons":true}
```

Three horizontal cuts divide the wall into four 25 mm bands. The top is inset 5 mm, and `shrink` narrows the upward faces to the inner cap alone, leaving the rim ring where it is, before the cap is pushed 9 cm down to hollow the cup. Two faces straddle +X in the top and bottom bands; both pairs extrude 3 cm outward. Each cap then turns 90° about its inner edge, so the two caps face each other. Deleting them leaves two open loops, and `bridge` joins them with two rows of quads. The query after eight steps reports a closed shell with Euler characteristic 0, the signature of one handle. Creasing the rim and base edges keeps those lines while two Catmull-Clark levels round everything else. The export writes the 2,112 quads, not the render triangles.

## Imported parts and multiple objects

Select one or more mesh objects and press Tab. For an import, the part menu
identifies each primitive by index and node or material name. Start on part 0
or use **Editable Mesh** to create a new object from a specific part. Switching
parts starts another stack on the current result. The source file stays intact.

The object menu switches the active stack. Click or drag to select elements
across objects, or use Select All. Selection masks belong to their own meshes.
Transforms, extrusions and edits on the selection commit together. Undo and
redo move every affected stack one step. Objects already using the same shape
share an edit. **Edit a copy** isolates each selected object's stack. Converting
an imported model or a plain mesh links only selected objects with the same
source to the new stack. Other users keep their original asset.

For example, move two selected surfaces up together as an agent.

```jsonl
{"op":"put","name":"Left","mesh":"cube","position":[-1,0,-4]}
{"op":"put","name":"Right","mesh":"sphere","position":[1,0,-4]}
{"op":"editMeshes","objects":["Left","Right"],"edits":[{"kind":"transform","offset":[0,0.25,0]}]}
```

`editMeshes` returns each entity's editable key. Pass `part` to pick a
zero-based primitive, or `singleUser:true` to isolate linked shapes. With no
edits it just prepares the stacks. Stack coordinates are local to each object.
For an asset-level stack, build `{"op":"shape","name":"Jacket","kind":"mesh","source":"Actor","sourcePart":"Coat","preserveModel":true}`
after registering the Actor model. Resolve a single primitive by index or
unambiguous node or material name. Use `shapeTopology` and `shapeEdits` on Jacket,
and `put.mesh` to draw the complete model. The agent enables preservation by
default for animated sources. Old recipes without the flag retain their
single-mesh extraction behavior.

Imported model stacks keep the source model reference, materials, siblings,
skeleton, animation and morph channels. UV chart splits copy the exact source
corner. New topology samples the nearest original triangle for joint weights
and morph deltas. Check areas where the skin folds close to itself. Stack
application to plain polygons would drop this information, so model stacks
stay live. Singular transforms and imported subdivision control cages are
refused. For a Studio-authored binding, edit the bound shape.

## How a stack runs

For a procedural base, connect [geometry nodes](GeometryNodes.md) and choose one mesh as the graph output. The stack follows that output on each rebuild. Apply the stack through zero to bake just the generator and retain the editable stack.

The base is the shape's primitive, or with `"kind":"mesh"` the mesh named by `source`: `cube`, `sphere`, a registered OBJ mesh asset, one part of a model chosen by `sourcePart` (index or material name), or another shape. A shape source hands over its polygons exactly as its own stack left them, n-gons, creases, sharp edges, parts and UVs included, so "start from that shape and keep editing" needs no copy. Shapes can also be read as [boolean operands](Modifiers.md#dependencies). Sources and operands load first, changing one rebuilds every shape that reads it, and a loop through either is refused. When the source file changes, every shape built from it rebuilds. Kind `polygons` starts from `base`, the polygons an [applied stack](#applying-a-stack) left behind.

Conversion welds vertices closer than a millionth of the mesh extent (floor 1e-12 m on non-empty meshes). It keeps UV seams as per-corner coordinates and marks an edge sharp where the triangles' normals disagree. Triangle pairs that clearly form a flat, convex quad across their longest edge merge, grouping scores within 1e-4 by vertex indices so symmetric caps pair identically across scales. Collapsed triangles are dropped and bowtie vertices are split.

Each edit resolves its `select` against the mesh produced by the steps before it, then rebuilds a validated mesh: every face has at least three distinct corners, each edge has at most two faces used in opposite directions, and positions stay within ±1,000 km. The first failure stops the stack and names it, for example `Edit 3 (bridge): Bridge needs edges on exactly two open loops with equal edge counts`. A failed operation leaves the previous shape untouched.

Rendering triangulates each face in its own plane. Normals are corner-angle weighted within smooth fans. A fan breaks at sharp edges, UV seams, part boundaries and edges bent more than `smoothing` radians (default 30°). Faces keep their `part` number as an OBJ group in polygon export.

An entry with `"disabled": true` stays in the stack with its values but is skipped wherever the stack runs: the shape's build, `upTo` prefixes, the step cache (a skipped entry adds nothing to the key, so turning one off reuses the cached prefix), USD export (a cage ends before the last enabled `subdivide`) and Studio's view. It is still validated. Later entries that pick elements by number may no longer fit without it; such an entry fails with the usual message naming it, `Edit 4 (part): face 9 does not exist; the mesh has 6`, and the change is refused. A disabled `boolean` still counts as a dependency, so its operand cannot be removed or renamed out from under it. The field is written only when true.

Limits: 256 edits, 2,097,152 triangles after any step and six subdivision levels. A plain recipe without `edits`, `source` or `smoothing` builds exactly as before and saves without those fields, so existing scenes load unchanged. Cloth needs an unedited plane, hair cannot carry edits, and ocean and acoustic code treats an edited lathe as general geometry. `bevel` refuses interior vertices with fewer than three incident faces and amounts wide enough to collapse a side or invert a face. When a partial edge bevel terminates at a retained vertex whose neighbouring edges angle back along the bevelled edge (for example on a cone base rim or a curved subdivided box), the small end-cap triangle pinned to that vertex forms a slight undercut step rather than folding back over itself.

## Selections

A selector is a small saved query, not a list of indices, so an edit still finds its faces after an earlier step changes the counts. Every selector has a `kind`; `element` (`vertex`, `edge` or `face`) converts its result. Raising to edges or faces requires every vertex or edge of the element; lowering takes all of them.

| kind | fields | selects |
| --- | --- | --- |
| `all` | `element` (default face) | everything |
| `index` | `element`, `indices` | listed elements of the current mesh; fragile across upstream changes |
| `normal` | `direction`, `angle` (default 0.0175) | faces within `angle` radians of the direction |
| `box` | `low`, `high`, `element` (default vertex) | vertex positions, edge midpoints or face centroids inside the box |
| `nearest` | `point`, `count` (default 1), `element` (default vertex) | the closest elements; ties go to the lower index |
| `part` | `part` | faces with that part number |
| `sharp` | `angle` | edges flagged sharp, or bent more than `angle` |
| `boundary` | | open edges |
| `coplanar` | `of`, `angle` | faces reachable from the operand across edges flatter than `angle` |
| `loop`, `ring` | `of` | edge loops through valence-4 vertices, or rings across quads |
| `linked` | `of` | everything connected to the operand |
| `grow`, `shrink` | `of`, `steps` (default 1) | rings added or removed through shared vertices |
| `union`, `intersect`, `subtract` | `of` (two or more) | set operations in the first operand's element |
| `invert` | `of` (one) | the complement |

Query a selector with `shapeTopology` before saving an edit that uses it. The result lists the element, count, bounds and up to `limit` indices and positions.

## Edits

All distances are metres and all angles radians. Unless a row says otherwise, `select` defaults to the whole mesh, converted to the element the edit needs.

| kind | fields | effect |
| --- | --- | --- |
| `transform` | `scale`, `rotation` (XYZ Euler), `offset`, `pivot` (default selection centroid), `radius`, `falloff` | scales, rotates and then moves selected vertices. With `radius`, neighbours follow by `smooth`, `linear`, `sharp`, `root` or `constant` falloff of their distance. A whole-mesh mirror reverses faces. |
| `extrude` | `amount` or `offset`, `mode` `region` / `individual` | lifts each connected face region along its mean normal and walls the gap. A selection of open edges extrudes them outward in their face plane instead. |
| `inset` | `amount`, `depth`, `mode` | shrinks each region's border inward by `amount` and raises the region by `depth` |
| `bevel` | `amount` (default 0.1), `count` 1–16, `profile` 0 chamfer – 0.5 round – 1 square | replaces interior edges with strips. Partial selections at poles and other high-valence vertices split holes into separate petals at the original vertex when separated by three or more unbevelled edges. A vertex selection cuts corners off instead. |
| `loopCut` | `count` 1–64, `amount` slide −1…1 | cuts loops through the quad ring that crosses the selected edges |
| `edgeSlide` | `amount` −1…1 | slides edge chains along their neighbouring edges |
| `subdivideEdges` | `count` | inserts evenly spaced vertices on the edges |
| `bisect` | `point`, `normal`, `mode` `split` / `above` / `below`, `fill` | cuts faces along a plane and optionally keeps one side, capping the opening |
| `knife` | `point`, `normal` | splits the selected faces along the plane without removing anything |
| `delete` | | removes faces, or every face touching selected vertices or edges |
| `dissolve` | | merges faces of a region, the two faces of each edge or the fan of each vertex. Refuses a result with a hole. |
| `fill` | | closes open loops whose edges are all selected with one n-gon |
| `gridFill` | `count`, `point` | patches one even open loop with a Coons grid of quads, starting at the loop vertex nearest `point` |
| `bridge` | `count` rows | joins two open loops with equal edge counts |
| `merge` | `mode` `distance` / `center` / `collapse`, `amount` | welds selected vertices within a distance, all at their centroid, or each connected group at its own |
| `split` | | detaches the selected faces from the rest |
| `rip` | | disconnects the mesh along the selected edges |
| `flip` | | reverses faces; a partial selection is ripped free first |
| `recalculateNormals` | `mode` `outside` / `inside` | orients every touched shell by signed volume, or open shells by their normals |
| `triangulate` | | splits n-gons into triangles in the face plane |
| `trisToQuads` | `angle` (default 0.7) | joins triangle pairs into convex quads |
| `mirror` | `axis`, `point`, `amount` weld distance, `clip` | reflects a copy and shares vertices on the plane |
| `array` | `count`, `offset`, `rotation`, `pivot`, `amount` weld distance, `mode` `linear` / `radial`, `scale` | repeats the mesh, each copy stepped further |
| `solidify` | `amount` (default 0.1), `side`, `even`, `rim` | adds an inner offset shell and rims on open boundaries |
| `subdivide` | `count` levels 1–6 | Catmull-Clark with boundary, crease and corner rules |
| `sharp` | `mode` `mark` / `clear` | sets the edges' sharp flag |
| `crease` | `amount` 0…1 | 1 keeps an edge through subdivision; smaller values soften after `10 × amount` levels |
| `autoSmooth` | `angle` | marks edges bent more than `angle` sharp |
| `part` | `part` 0–65535 | assigns faces to a material part |
| `boolean`, `decimate`, `repair`, `unwrap`, `limitedDissolve`, `spin`, `extrudeAlong`, `extrudeAlongPath`, `deform`, `displace` | see [Modifiers](Modifiers.md) and below | non-destructive modifiers, and the extra `mirror`, `array` and `solidify` fields |

Subdivision smooths UVs within each chart and holds chart borders like creases, so seams never open. Corners of a single face, and vertices on three or more creases, stay in place.

Measured in a release build on an Apple M5 Ultra (36 cores, fastest of five runs, three non-adjacent pole spokes with `count` 3): `bevel` takes 0.00020 s on a 24-segment sphere (288 faces), 0.0011 s on a 64-segment sphere (2,048 faces) and 0.0045 s on a 128-segment sphere (8,192 faces).

## Applying a stack

Applying the whole stack, or its first `upTo` entries, makes their result the shape's base polygons and removes them. The recipe becomes `"kind":"polygons"` with a `base` and the remaining entries; `smoothing` stays. Nothing is lost: vertex order, n-gons, creases, sharp edges, parts and per-corner UVs come back bit for bit, and the shape builds the identical mesh. Disabled entries among the applied ones simply go. A plain primitive without a stack has nothing to apply.

`base` is embedded in the recipe rather than written as a project file, so a scene stays one self-contained, loadable file and undo needs no file bookkeeping. It is compact: each array is little-endian binary in base64 (`positions` float32 x, y, z; `faces` uint32 corner counts; `corners` uint32 vertices; optional `uvs` float32 per corner, `parts` uint16 per face, `creases` as uint32 vertex pair plus float32, `sharp` as uint32 vertex pairs). That is about 16 bytes per corner plus 16 per vertex, roughly half of the same numbers as JSON text on curved geometry, and floats survive exactly. Loading rebuilds the mesh through the same checks as any edit, so damaged data is refused rather than drawn. `PolyMesh` is `Codable` in this form.

## Agent operations

- `shape` accepts `edits`, `source` (alias `model` for glTF/GLB assets), `sourcePart` (alias `part`: zero-based index, glTF node name, or material name), and `smoothing` alongside the usual recipe fields. Kind `mesh` needs a `source` (or `model`). Unknown part names fail atomically and list every available part index, node name, and material name.
- `spin` accepts `normal` (3D axis vector, default `[0,1,0]`) or `axis` (`x`, `y`, `z`), `pivot`, `sweep` (or `angle`, radians, non-zero, up to `±2*pi` in extended mode), `count` (or `steps`, `1...256`), `duplicate` (boolean, default `false`: copies geometry radially without connecting walls), `autoMerge` (boolean, default `true` when `|angle|` is within `1e-5` of `2*pi`: welds coincident start/end vertices and drops internal duplicate caps), and `mergeDistance` (metres, default `1e-5`). It acts on selected faces, open boundary edges, connected vertices, or the whole mesh when `select` is omitted.
- `extrudeAlongPath` extrudes selected faces along the first spline of a named `curve` shape in the scene's shape library using arc-length resampling and Wang et al. rotation-minimizing (parallel-transport) frames. Fields: `curve` (required shape name), `steps` (`1...256`, default `16`), `twist` (radians, default `0`), `taper` (`0.01...10.0`, default `1.0`), `flipNormals` (boolean, default `false`). Curve dependencies are tracked automatically for rebuilds, renames, removal, and cycle rejection.
- `shapeEdits` changes the stack of an existing shape: `set`, `append`, `insert` at `index`, `replace` at `index`, `remove` `count` edits from `index`, `clear`, `disable` or `enable` the entry at `index`, or `apply` the first `upTo` entries (default all). It returns the stack length and topology; `apply` also returns how many entries it applied. Every edit object accepts `disabled`.
- `shapeTopology` reports vertex, edge, face and triangle counts, Euler characteristic, shells, open and sharp edges, bounds, area, enclosed volume and parts. `upTo` stops after that many edits; `select` resolves a selector on the result.
- `exportOBJ` with `"polygons":true` writes a shape's quads and n-gons with `g part<n>` groups.
- `shapeDependencies`, `shapeRename`, `shapeRemove` and `shapeModifiers` are described in [Modifiers](Modifiers.md#agent-operations).

## Swift API

`PolyMesh` is an immutable half-edge mesh with constant-time adjacency: `next`, `prev`, `twins`, `edges`, `outgoing(_:)`, `vertexFaces(_:)`, `edgeFaces(_:)` and geometric helpers such as `faceNormal`, `dihedral` and `volume`. Create one from a `Mesh` with `PolyMesh(_:)` or from explicit polygons with `PolyMesh(positions:faces:uvs:parts:)`. `select(_:)` resolves a `PolySelector`; `converting(_:to:)` changes element. `applying(_:)` runs one `PolyEdit` or a stack; `mesh(smoothingAngle:)` triangulates for rendering; `exportOBJ()` writes polygons. `ShapeRecipe.polygons(source:upTo:)`, or `polygons(sourcePolygons:upTo:)` for a shape source, returns the polygon mesh behind an edited shape, which is what an interactive edit mode should display and pick against before it appends the edit through `Game.modelShape`. `Game.applyShapeEdits(_:upTo:)` applies a stack; `ShapeRecipe.applying(_:through:)` builds the applied recipe from a prefix's result.

Booleans, UV unwrapping, decimation and repair are also stack entries; see [Modifiers](Modifiers.md). The [mesh tools](MeshTools.md) apply them once to a mesh or model and register the result.

Measured on Apple M5 Ultra (release build): `spin` (10-vertex hollow vase profile, 40 steps, `autoMerge: true`, 400 faces) ran in `0.64 ms`; `extrudeAlongPath` (quad profile along a 4-point 3D spline, 36 steps, twist + taper, 146 faces) ran in `0.17 ms`.
