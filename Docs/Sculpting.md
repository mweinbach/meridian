# Sculpting

A sculpt is a dense surface that is shaped with brushes instead of edits: millions of vertices, each with a position and a mask, and a group number on every face. It is made from a shape, a mesh, a part of a model or another sculpt, optionally subdivided on the way, and it is saved with the scene as a named asset in a binary file of its own. An entity draws it by name like any mesh, and a shape can start from it.

This page describes the engine: the surface, the 22 brushes, filters, masks, face groups, storage and what it all costs. Everything here is one set of functions in `Sources/Meridian`. Studio's sculpt mode, described under [Studio](#studio), and the agent's operations, described in [Sculpting through the agent](#sculpting-through-the-agent), call these same functions.

## A worked example

The values that drive sculpting are plain `Codable` structs, so a stroke drawn with a pointer, a stroke written by an agent and a stroke read from a file are the same thing. The blocks below are their JSON forms, each under the name of its kind. The repository test `SculptingDocTests` builds a ball of 1 m radius with 13,826 vertices, decodes every block on this page and applies them in order.

```json
{"stroke": {"brush": "draw", "stroke": {"samples": [{"position": [0.1, 0.5, 0.86]}, {"position": [0.35, 0.45, 0.82]}, {"position": [0.6, 0.3, 0.74]}], "radius": 0.15, "strength": 0.8, "symmetry": {"mirror": ["x"]}}}}
```

A ridge 15 cm wide across the upper front of the ball, and its mirror image on the other side. Samples need no normals: each dab is put on the surface nearest to it and reads the direction the area faces. At full strength a long `draw` stroke raises the surface half its radius, so this one stands `0.5 × 0.15 × 0.8` = 6 cm high in the middle of its run.

```json
{"stroke": {"brush": "crease", "stroke": {"samples": [{"position": [-0.4, -0.2, 0.89]}, {"position": [0, -0.28, 0.96]}, {"position": [0.4, -0.2, 0.89]}], "radius": 0.06, "strength": 1, "symmetry": {"mirror": ["x"]}}}}
```

A sharp valley drawn across the mirror plane. The stroke and its image lie on top of each other, and a stretch of path counts once however many copies pass over it, so the valley is as deep on the plane as beside it and no deeper than one stroke makes it.

```json
{"mask": {"kind": "normal", "direction": [0, 1, 0], "angle": 1.2}}
```

```json
{"groups": {"kind": "mask", "group": 1}}
```

```json
{"filter": {"kind": "noise", "distance": 0.02, "size": 0.25, "octaves": 4, "seed": 7}}
```

The mask holds everything that faces within 1.2 rad of straight up, and those faces become group 1. The noise filter then roughens the rest by up to 2 cm; a vertex masked a half moves half as far.

```json
{"mask": {"kind": "clear"}}
```

```json
{"stroke": {"brush": "smooth", "stroke": {"samples": [{"position": [0.9, 0.1, 0.42]}, {"position": [0.8, 0.45, 0.4]}, {"position": [0.55, 0.75, 0.36]}], "radius": 0.2, "strength": 0.8}, "sameGroup": true}}
```

The smoothing stroke starts on the rough side and runs up into the cap. With `sameGroup` it changes only the group under its first dab, group 0, so it calms the noise right up to the edge of the cap and leaves the cap alone.

```json
{"mask": {"kind": "gradient", "from": [0, -1, 0], "to": [0, 1, 0]}}
```

```json
{"transform": {"move": [0, -0.2, 0], "scale": [1.3, 1, 1.3]}}
```

The masked transform moves and sizes what the mask leaves free. With a gradient from the bottom to the top the base of the ball spreads and sinks and the top stays, with everything between going part of the way.

In Swift the same work reads:

```swift
var sculpt = try Sculpt(mesh, subdivide: 2)                  // from a PolyMesh
let before = sculpt                                          // free: no storage is copied
let change = try sculpt.apply(stroke)                        // one SculptStroke
try sculpt.apply(SculptFilter(.smooth, strength: 0.5, count: 2))
try sculpt.undo(change)                                      // only if nothing came after it
let mesh = sculpt.mesh()                                     // to draw
let polygons = try sculpt.polyMesh()                         // to go on editing as polygons
```

## The surface

`Sculpt` is a value. Its vertices, normals, face groups and the tree that answers queries live in pages of 256, and a copy shares every page with the original until one of them changes it. A stroke that touches 10,000 of a million vertices leaves a copy that owns about 40 pages; the state before each stroke can be kept for the cost of what the stroke changed.

| | |
| --- | --- |
| Faces | triangles and quads; anything larger is cut into a fan when the surface is built |
| Per vertex | position, mask 0...1 (0 moves freely, 1 is held), smooth normal (always current) |
| Per face | group number, 0 or more; the part number it came with; UVs per corner if the source had them |
| Most vertices | 16,777,216 |
| Positions | within ±1,000,000 m |

Vertices and faces are renumbered when the surface is built so that neighbors in space are neighbors in memory. `Sculpt.build(_:)` returns the source vertex of each sculpt vertex. The order never changes afterwards, so a number read from one state means the same in every later state.

`Sculpt(_ mesh: PolyMesh)`, `Sculpt(_ mesh: PolyMesh, subdivide:)` and `Sculpt(_ mesh: Mesh, part:)` build one; `Sculpt.build([(mesh, part)])` joins several meshes. A `Mesh` is welded where positions coincide. `polyMesh()` goes back to polygons with groups as parts and is limited to 2,097,152 triangles, the limit of `PolyMesh`; `mesh()` gives render triangles with the sculpt's own normals and has no such limit.

Neighbors of a vertex, the faces around it and whether it lies on an open border are read in constant time (`neighbors`, `faces(around:)`, `isBorder`). The ring is in order around the vertex.

### Queries

`raycast(from:direction:within:frontOnly:)` returns the first face a ray meets, `closest(to:within:)` the nearest surface point, and `vertices(within:of:)` the vertices in a ball. A hit carries the face, the triangle's three vertices with their weights, the position and the smooth normal. The tree behind them is refitted after every dab, so they answer for the surface as it is in the middle of a stroke. Ties go to the lower face number. `volume` is the enclosed volume of a closed surface.

## Strokes

A `SculptStroke` is a brush, the stroke's geometry and the brush's settings. The same sculpt and the same stroke give the same bytes on every run, with any number of threads, whether the stroke arrives sample by sample or all at once.

The geometry is the `BrushStroke` every brush tool in the engine shares:

| field | range | default | |
| --- | --- | --- | --- |
| `samples` | up to 65,536 | | `position`, optional `normal`, `pressure` 0...1 (default 1) |
| `radius` | 0.000001...1,000,000 m | | |
| `strength` | 0...1 | 0.5 | |
| `falloff` | `smooth`, `sphere`, `root`, `sharp`, `linear`, `constant` | `smooth` | how the brush fades from center to rim |
| `hardness` | 0...0.99 | 0 | share of the radius at full weight before the falloff starts |
| `spacing` | 0.02...100 radii | 0.2 | distance between dabs |
| `pressureRadius`, `pressureStrength` | 0...1 | 0, 1 | how far pressure reaches into each |
| `symmetry` | | none | `mirror`: any of `x`, `y`, `z`; `radial`: 1...64 copies about `axis`; `pivot` |

The settings of `SculptStroke`:

| field | range | default | |
| --- | --- | --- | --- |
| `brush` | one of the 22 below | | |
| `invert` | | false | cut instead of raise, spread instead of pinch, erase instead of mask |
| `depth` | 0...2 radii | per brush | how far one pass at full strength goes |
| `pinch` | 0...1 | 0.5 for `crease`, else 0 | how strongly `crease`, `blob` and `snakeHook` gather the surface toward the stroke |
| `volume` | 0...1 | 1 | `elastic`: 0 lets the solid squash, 1 keeps its volume |
| `turn` | ±6.3 rad per radius | 1 | `twist`: angle for each radius the stroke travels |
| `group` | 0 or more | next unused | `group`: the number to paint |
| `autosmooth` | 0...1 | 0 | smooth under the brush after each dab |
| `accumulate` | | true for `clay` and `clayStrips` | whether passing the same place again in one stroke goes deeper |
| `frontOnly` | | false | leave surface that faces away alone, such as the back of a thin part |
| `connected` | | false | reach only what is joined to the point under the brush within its radius |
| `sameGroup` | | false | change only the face group under the first dab |
| `holdBorders` | | false | keep open borders where they are |
| `alpha` | | none | a texture that shapes the brush, below |

A value outside its range is refused with a message that names the field and the range, such as `depth must be 0...2 radii`. Unknown fields are refused. Fields at their defaults are left out when a stroke is written.

### Brushes

| brush | what it does | depth at full strength |
| --- | --- | --- |
| `draw` | raises along the direction the area faces | 0.5 radii |
| `drawSharp` | a narrow ridge or cut, measured from the surface as it was | 0.4 |
| `clay` | adds material up to a plane just above the area | 0.25 |
| `clayStrips` | the same with a square tip turned along the stroke | 0.25 |
| `layer` | raises to one fixed height with a flat top | 0.25 |
| `inflate` | moves every vertex along its own normal | 0.5 |
| `blob` | swells the area like a ball pushed up from inside | 0.5 |
| `crease` | cuts a sharp valley and pulls its sides together; inverted, a ridge | 0.4 |
| `smooth` | moves vertices toward the middle of their neighbors | |
| `flatten` | moves both ways onto the area's plane; `depth` lowers the plane | |
| `fill` | raises only what is below the plane | |
| `scrape` | lowers only what is above the plane | |
| `pinch` | draws vertices toward the stroke; inverted, spreads them | |
| `grab` | drags what was under the first sample along with the stroke | |
| `elastic` | drags as through an elastic solid, reaching three radii | |
| `snakeHook` | pulls material out along the path | |
| `nudge` | pushes along the surface in the direction of travel | |
| `thumb` | smears what was under the first sample along the surface | |
| `twist` | turns the area about its normal as the stroke travels | |
| `mask` | paints the mask; inverted, erases it | |
| `group` | paints a face group; inverted, paints group 0 | |
| `restore` | returns toward the sculpt's saved form | |

### How a stroke is applied

The samples are joined by straight lines and cut into dabs `spacing` radii apart, by distance travelled and not by how often the pointer reported. The path usually runs on a little past the last of them, and the stroke ends with one more dab on its last sample, as much lighter as that last stretch is shorter than the spacing: a stroke reaches exactly as far as it was drawn. Each dab is put on the surface: on the nearest point if the sample is on it, else straight above or below the sample. It reads the average normal and height of the area under it, weighted toward the middle; a brush smaller than the faces it sits on reads twice as wide.

Strength and depth give a height: `depth × radius × strength`. That is what a stroke at least a few radii long reaches along its middle. Each dab gives a share of it, so that dabs set closer do not go deeper, and a single dab or a very short stroke gives less. For the same reason a stroke fades over the last radius at either end, where fewer dabs reach. That holds for `mask` too: a painted mask comes off cleanly under a wider brush that starts and ends beyond it and goes over it twice, or with the `clear` mask edit. For the brushes that add height a vertex is held to what one straight pass leaves at its distance from the path, so crossing your own path or going back over it in one stroke does not pile up, and the ridge is as high between two dabs as under one; `accumulate` lifts that, and `clay` and `clayStrips` build up unless it is set false. With the default spacing of 0.2 a ridge is even along its length to within 0.2%; at 0.5 a narrow tip such as `drawSharp` shows the dabs by about 1%. These brushes, and `layer` and `drawSharp` always, measure from the surface as it was when the stroke began, so a pass over ground the stroke already raised finds the ground and not the ridge.

`grab`, `elastic`, `thumb` and `twist` work on what the first sample covered. Every further sample recomputes them from the surface as it was: the result depends on the first sample, the last sample and, for `twist`, the length of the path, not on how the pointer got there. Their samples after the first are points in space and need not lie on the surface. `snakeHook` follows the path too, but picks up what is near its tip as it goes.

The mask scales everything but the `mask` brush: a vertex masked a half takes half of each move.

### Symmetry

Every copy of a stroke is worked out in the stroke's own frame and carried across, so mirrored vertices of a mirrored surface end as exact mirror images, bit for bit. A surface that is mirrored only to within rounding, as one made by subdividing is, stays mirrored to within rounding.

The copies work one surface between them, and a stretch of path counts once however many of them pass over it. For the brushes whose dabs add up (`draw`, `drawSharp`, `layer`, `inflate`, `blob`, `crease` and `mask`) a copy's dab counts for nothing where another copy has already been, copies that land on one spot together share the dab, and a vertex takes the sum of what the copies gave it, up to what one pass leaves there. Four cases follow. A stroke along a mirror plane works the surface once, not twice. A stroke that crosses the plane, which lies on its own image, also works it once, the same on the plane as beside it, whether it is long or shorter than the brush is wide. Two halves that end on the plane, or start from it, join as one stroke with no notch and no bump. A single dab on the plane is one dab. In each case the result is within 1% of the same path drawn with no symmetry (3% for `crease` and `blob`, whose sideways pull depends on which way the brush was heading).

The other brushes head for a plane or follow the pointer, and their dabs do not add up. Where their copies overlap, a vertex moves the way the copies agree on and as far as the copy that has given it the most. `clay` builds on what it finds under it, and near a mirror plane it finds its own image: a clay stroke across the plane comes out within about a third of its height of the unmirrored one, smooth and exactly symmetric, but not the same.

### Alphas

`alpha` names a texture; the caller passes the textures by name to `apply` or `SculptSession`. White works fully and black not at all.

| field | range | default | |
| --- | --- | --- | --- |
| `texture` | a name | | |
| `rotation` | `fixed`, `travel`, `random` | `fixed` | `travel` points the top of the picture along the stroke; a stroke's first dab has no direction yet and is stamped as `fixed` |
| `angle` | ±1000 rad | 0 | extra turn, counterclockwise seen from outside |
| `seed` | | 0 | for `random` |
| `tile` | 0.000001...1,000,000 m | none | repeat the texture every so many meters over the object instead of stamping it, projected along the three axes and blended by the normal |
| `middle` | 0...0.95 | 0 | the gray that leaves the surface where it is; darker values push the other way |

The texture is read at the level whose texels are about as large as the surface's edges, so a fine picture on a coarse surface does not turn to noise.

### Live strokes and undo

`SculptSession(sculpt, stroke:)` begins a stroke, `add(_:)` feeds it samples, `end()` closes it when the pointer lifts and `finish()` returns it as one change (and ends it first if that was not done). After each `add` the session's `sculpt` is current: positions, normals and queries. The `SculptUpdate` that `add` and `end` return lists the pages of vertices and faces that changed and the box around what moved, and `meshRanges(in:)` turns that into ranges of the vertices `mesh()` would emit, which `meshVertices(_:)` fills, so a viewer uploads only what changed. The finished surface is exactly what `Sculpt.apply` makes of the recorded stroke.

Every edit returns a `SculptChange`, which holds the pages that differ before and after and nothing else. `undo` and `redo` put them back; either is refused if the sculpt is not in the state the change expects. Keeping a whole earlier `Sculpt` costs the same, since unchanged pages are shared.

## Filters

A `SculptFilter` changes the whole surface at once, through the mask, and with `groups` only the vertices whose faces are all in those groups. `strength` is 0...1 and `count` is 1...200 passes.

| kind | what it does | fields |
| --- | --- | --- |
| `smooth` | moves each vertex three quarters of the way to the middle of its neighbors at full strength; shrinks | |
| `volumeSmooth` | smooths, then pushes back out, so the form keeps its size | |
| `relax` | evens out the spacing of vertices along the surface and keeps the form | |
| `sharpen` | exaggerates what smoothing would remove | |
| `inflate` | moves along the normals | `distance` in m, negative inward; default a fiftieth of the largest side |
| `noise` | moves along the normals by seeded noise | `distance`; `size` of the largest features in m, default a tenth of the largest side; `octaves` 1...8, default 3; `seed` |
| `sphere` | moves toward the sphere that fits the affected vertices | |
| `flattenFacets` | planarizes local neighborhoods toward crisp dominant facet planes via bilateral face-normal filtering and vertex projection | `strength`, `count`, `groups` |

A vertex on an open border stays on the border, and a border corner stays where it is.

## Masks

A `SculptMask` edits the mask and leaves positions alone. Kinds that compute a mask take `combine` (`replace`, `add`, `subtract`, `multiply`) and `invert`.

| kind | what it does | fields |
| --- | --- | --- |
| `fill` | every vertex to `value` | `value` 0...1, default 1 |
| `clear`, `invert` | | |
| `blur`, `sharpen` | soften the edge, or steepen it about a half | `count` 1...200 |
| `grow`, `shrink` | one ring of vertices outward or inward | `count` 1...200 |
| `select` | what a polygon selector picks | `selector`, as in [polygon modeling](PolygonModeling.md#selections) |
| `gradient` | 0 at `from` rising evenly to 1 at `to` | `from`, `to` |
| `normal` | where the surface faces within `angle` of `direction` | `direction`; `angle` 0...3.1416 rad, default a quarter turn |
| `cavity` | hollows; with a negative strength, ridges | `strength` 0.01...100 either side of zero, default 1 |
| `group` | every vertex of a face in `groups` | `groups` |

`extractMask(thickness:)` returns the masked faces as a `PolyMesh` of their own: every face whose corners are all masked a half or more. With a thickness the patch becomes a closed shell that far out along the normals, or in for a negative one. Patches that touch at a single vertex come out as separate pieces.

## Face groups

A `SculptGroups` edit sets the number each face carries. Brushes can be held to a group with `sameGroup`, filters with `groups`, and the mask can be made from groups.

| kind | what it does | fields |
| --- | --- | --- |
| `parts` | each face takes the number of the part it came with | |
| `shells` | each separate shell becomes a group, numbered from 0 in order of first vertex | |
| `mask` | masked faces become `group` | `group`, default the next unused number |
| `flood` | faces joined across edges that bend less than `angle` share a group | `angle` 0...3.1416 rad, default 0.5 |
| `grow`, `shrink` | `group` takes or gives up its outermost faces | `group`; `count` 1...1000 |
| `set` | every face, or every face of the groups in `from`, becomes `group` | `group`, `from` |

## The masked transform

`SculptTransform` moves, turns and sizes what the mask leaves free: `move`, a turn of `angle` radians (±100) about `axis` through `pivot`, and `scale` per axis (0.001...1000) about `pivot`. A vertex masked a half gets half of each. It is how a masked arm is posed or a masked nose is made longer.

## In a scene

A sculpt is an asset of kind `sculpt` with a name and a path ending in `.sculpt`. `Game` keeps a library of them:

| function | |
| --- | --- |
| `createSculpt(_:from:subdivide:path:)` | from `.shape(name)`, `.mesh(name)`, `.model(name, part:)`, `.sculpt(name)` or `.polygons(mesh)`, with 0...6 levels of Catmull-Clark |
| `sculpt(_:)`, `sculpts` | read |
| `setSculpt(_:named:)` | replace the state |
| `editSculpt(_:_:)` | change it in place: the closure gets the sculpt `inout`, and a throw leaves the scene as it was |
| `removeSculpt(_:)` | refused while a shape or an entity names it |
| `writeSculpts(assetRoot:)` | write the files that are out of date; returns the names written |

The sculpt's triangles are registered as a mesh under the same name, so `put` draws it with `"mesh": "name"`, and a shape recipe of kind `mesh` can name it as its `source` and carry on with polygon edits. Changing the sculpt rebuilds every shape that reads it and brings colliders and deformables that use it up to date; if one of them cannot follow, the change is refused and nothing moves.

Subdivision at creation uses the polygon rules for as many levels as fit their limits, since those know creases and faces of any size, and the sculpt's own rules for the rest.

**Saving.** The scene file holds each sculpt's content key, 32 hexadecimal digits, and not its geometry. `writeSculpts` compares the key with the one in the header of the file on disk and writes only the files that differ; a scene saved twice in a row writes no sculpt file the second time. Studio's save and Save As, the agent's project save and `saveBundle` all call it.

**Loading.** A scene loaded from a folder reads each `.sculpt` file. A file that is missing or damaged is refused with the sculpt's name, its path and what is wrong, for example `Sculpt head (sculpts/head.sculpt): The sculpt file is damaged: it is 400 bytes long, and 26 vertices with 24 faces need 944`. If the file's key differs from the one in the scene, the file wins, as an edited texture would, unless the state the scene names is still in memory.

**Undo.** A scene loaded from memory, which is how Studio undoes and how an agent forks a draft, has no folder to read. It finds each sculpt by its key in a store of recent states that every edit adds to. The store shares pages with the live sculpts, so an entry costs what its stroke changed; it keeps up to 1 GiB of differences and never fewer than the four newest states. Studio also pins the sculpts of every checkpoint on its undo stack. A key that is in neither is refused: `The saved scene is invalid: sculpt head was in state 3f…, which is no longer in memory. Load the scene from its folder`.

## Subdivision

`subdivided(levels:)` applies 0...6 levels of Catmull-Clark to a sculpt. Open borders follow the curve rule and a border corner with a single face stays put. Masks are smoothed with the positions, new faces inherit their group and part, UVs are interpolated, and the saved form is subdivided with the surface when it differs. The result is refused if it would pass 16,777,216 vertices.

## The file

A `.sculpt` file is little endian:

| bytes | |
| --- | --- |
| 8 | `MRDNSCLP` |
| 4 | version, 1 |
| 4 | flags: 1 parts, 2 UVs, 4 saved form |
| 8 + 8 | vertex count, face count |
| 16 | content key |
| 16 per vertex | position and mask, four floats |
| 16 per face | four vertex numbers; the fourth is -1 for a triangle |
| 4 per face | group |
| 2 per face, padded to 4 | part, if flagged |
| 32 per face | UVs of four corners, if flagged |
| 16 per vertex | saved form, if flagged and it differs from the surface |

Loading checks the magic, the version, the flags, that the length matches the counts, that positions are finite and in range and masks are 0...1, that every face names existing and distinct vertices and the faces are in order, and that the faces join into a clean skin. Then it computes the key of what it read and compares it with the header. A million vertices are 52 MB.

## The head

`Tests/Fixtures/sculpt-head.json` is a head sculpted by hand: a 0.2 m cube subdivided seven times to 393,218 vertices, then worked with 73 strokes, every one mirrored in X. It has a brow, eye sockets with lids, a nose with wings and nostrils, lips, ears with a rim and a bowl, a jaw and a neck. The strokes use every brush but `restore`, which has nothing to go back to on a fresh surface: the large forms are `grab` strokes, the features are drawn, creased, inflated, flattened and pinched, the ears are masked while the side of the head is smoothed and unmasked again, and the ears and the lips end as face groups 2 and 3. No mask is left on it. The file lists the base polygons and the strokes; `SculptHeadTests` replays it, checks its features in numbers and compares the content key. `sculpt-head.recipe.json` beside it is the form the strokes were written in, as points seen from the front, the side, above and below; `testWriteTheHead` turns it into the fixture by laying each stroke's points on the surface as it is when that stroke begins.

The subdivided cube is its own mirror image to within rounding, 0.03 µm, and not to the bit, so the finished head is too: mirrored vertices are within 0.5 µm of each other.

Use it wherever a test or a tool needs a surface with real features.

## Sculpting through the agent

An agent sculpts with the operations below. Each one calls the engine functions this page describes (`apply`, `combined`, `voxelRemeshed`, `quadRemeshed`, `subdivided`, `raycast`, `closest`, `symmetry`), so a stroke an agent sends and the same stroke drawn in Studio change the surface the same way: `SculptCommandTests.testAStrokeFromPointsIsTheEngineStroke` and `SculptParityTests` compare the bytes.

The agent works from pictures. Every operation that changes a sculpt takes `preview` and returns the picture inline, names each picture in it, and reports where each landmark falls in each picture. A point can be given as a pixel of one of those pictures, so what the agent sees is what it aims at.

### A worked example

A snowman in twelve requests. `SculptAgentDocTests` runs every `jsonl` block of this section in one session and checks the numbers given here.

Block the body and head. The second ball is added as a form and joined with a 2 cm rounded seam:

```jsonl
{"op":"sculptCreate","name":"snowman","form":{"kind":"sphere","radius":0.1},"resolution":64}
{"op":"sculptRemesh","name":"snowman","size":0.004,"symmetry":"x"}
{"op":"sculptForm","name":"snowman","symmetry":"x","form":{"kind":"sphere","radius":0.065,"position":[0,0.14,0]},"blend":0.02,"preview":{"views":["front","right"],"width":768,"height":384,"grid":true}}
```

The body is 11,856 faces after the rebuild and 15,992 with the head, which came in as face group 1 (4,440 faces). The front picture has a grid of tenths. The head's middle is near the line marked 2, a little over a fifth of the way down, so the face is at pixel `[0.5, 0.22]` of the picture named `front`. The belly is easier to name with a ray straight in from the front:

```jsonl
{"op":"sculptLandmarks","name":"snowman","set":{"face":{"pixel":[0.5,0.22],"preview":"front"},"belly":{"from":[0,0,1],"direction":[0,0,-1]}}}
```

The reply puts `face` at `[0, 0.139, 0.065]`, on the front of the head. The carrot, the coal eyes and the buttons are all solids, so they go on as one more form, placed from that position. Subdividing in place then halves the edges without a rebuild, so the smile, a mirrored crease stroke aimed with rays, has a brush of three mean edges:

```jsonl
{"op":"sculptForm","name":"snowman","symmetry":"x","form":{"kind":"union","children":[{"kind":"cone","from":[0,0.139,0.055],"to":[0,0.134,0.115],"radius":0.009},{"kind":"mirror","axis":"x","children":[{"kind":"sphere","radius":0.007,"position":[0.022,0.162,0.056]}]},{"kind":"sphere","radius":0.008,"position":[0,0.05,0.0846]},{"kind":"sphere","radius":0.008,"position":[0,0.015,0.0969]},{"kind":"sphere","radius":0.008,"position":[0,-0.02,0.096]}]},"blend":0.004}
{"op":"sculptRemesh","name":"snowman","subdivide":1}
{"op":"sculptStrokes","name":"snowman","symmetry":{"mirror":["x"]},"strokes":[{"brush":"crease","stroke":{"radius":0.005,"strength":1},"path":{"points":[{"from":[0.026,0.122,1],"direction":[0,0,-1]},{"from":[0.013,0.113,1],"direction":[0,0,-1]},{"from":[0,0.111,1],"direction":[0,0,-1]}],"curved":true}}],"preview":{"views":["front","right"],"width":768,"height":384,"difference":true}}
```

![The snowman after the smile, with the change tinted](Previews/Sculpting/agent-snowman.png)

Measure, try something, and take it back:

```jsonl
{"op":"sculptProbe","name":"snowman","points":["face","belly",{"from":[0,0.135,1],"direction":[0,0,-1]}]}
{"op":"sculptCheckpoint","name":"snowman","checkpoint":"dressed"}
{"op":"sculptFilter","name":"snowman","filter":{"kind":"smooth","count":20}}
{"op":"sculptUndo","name":"snowman","to":"dressed"}
```

The probe reports the face and the belly 0.148 m apart, and the ray at the carrot's root lands on the carrot, 3 cm in front of the face. Twenty passes of smoothing soften everything; `sculptUndo` with `to` returns to the checkpoint. A last look:

```jsonl
{"op":"sculptInfo","name":"snowman","preview":{"views":["front","threeQuarter"],"width":768,"height":384}}
```

The snowman is closed, mirror-symmetric across x, and has three face groups: the body, the head and the dressing.

### Operations

Lengths are metres and angles radians unless a field says degrees. A point, wherever one is taken, is any of: `[x, y, z]` in the sculpt's own space; a landmark name; `{pixel: [u, v], preview: "front"}`, the surface under that pixel of a picture from the last preview (u and v run from `[0, 0]` at the top left to `[1, 1]` at the bottom right of that picture); or `{from: [x, y, z], direction: [x, y, z]}`, the first surface along that ray. A point in space that is not a ray is answered for the nearest surface point.

| operation | changes | fields |
| --- | --- | --- |
| `sculptCreate` | adds a sculpt | `name`; one source of `shape`, `mesh` (asset or `cube`, `sphere`), `model` with `part`, `sculpt` (a copy with masks, groups and landmarks) or `form` (a signed distance form as `generateForm` takes it, with `detail`, `resolution` or `triangleBudget`); `subdivide` 0...6; `path`, default `@models/<name>.sculpt` |
| `sculptStrokes` | surface, mask or groups | `strokes`, 1...256, each `{brush, stroke, path}` and brush settings; `symmetry` `{mirror: ["x"], radial, axis, pivot}` for strokes that give none |
| `sculptFilter` | surface | `filter` `{kind, strength 0...1, count 1...200, groups, distance, size, octaves, seed}`; kinds `smooth`, `volumeSmooth`, `relax`, `sharpen`, `inflate`, `noise`, `sphere`, `flattenFacets` |
| `sculptMask` | mask | `mask` `{kind, combine, invert, value, count, selector, from, to, direction, angle, strength, groups, outline, lens, view, preview, frontOnly}` |
| `sculptGroups` | face groups and saved visibility | `groups` `{kind, group, angle, count, from}`; kinds `parts`, `shells`, `mask`, `flood`, `grow`, `shrink`, `set`. Visibility (saved per sculpt): `hide` `[groups]`, `show` `[groups]`, `isolate` `group`, `showAll` `true` |
| `sculptSymmetrize` | surface and mask | `axis` `x`, `y` or `z` (default `x`); `keep` `positive` (default) or `negative`; `pivot` point (default `[0, 0, 0]`) |
| `sculptTransform` | surface, through the mask | `transform` `{move, axis, angle, scale, pivot, groups}` |
| `sculptExtract` | adds a sculpt | `as`; `path`; `thickness` 0 for a sheet, positive outward or negative inward metres for a closed shell; `subdivide` 0...6 |
| `sculptForm` | rebuilds the skin | `form` (signed distance node) or `source` (shape, sculpt, model with `part`, or mesh, with `position`, `yaw`, `pitch`, `roll`, `scale`); `mode` `add`, `carve` or `intersect`; `blend` metres, 0 or more; `size` voxel metres; `symmetry` `x`, `y` or `z`; `sharpAngle` 0...180 degrees; `smooth` 0...100; `group` |
| `sculptRemesh` | rebuilds the skin | `size`, `resolution` 4...2048 or `faces` 8...1,048,576 for a voxel remesh; `quads` 6...120,000 or `edgeLength` for a retopology, with `adaptive` 0...1; `subdivide` 0...6, alone to subdivide in place; `sharpAngle`, `project` 0...1, `smooth` 0...100, `adaptivity` 0...1, `symmetry` |
| `sculptLandmarks` | landmarks | `set` `{name: point}`, `remove` `[names]`. A view name (`front`, `top` and so on) is not a landmark name |
| `sculptCheckpoint` | save or replace a persistent state | `checkpoint` name |
| `sculptRestore` | restore a persistent state in one undo step | `checkpoint`, optional `previewOnly`, `preview` |
| `sculptRemoveCheckpoint` | delete one persistent state | `checkpoint` |
| `sculptUndo`, `sculptRedo` | the sculpt | `count`, or `to` a checkpoint |
| `sculptInfo` | nothing | `pivot` for the mirror planes |
| `sculptProbe` | nothing | `points`, 1...64 |
| `sculptCompare` | nothing | `reference` (a .png path or texture key), `view`, `background`, `tolerance` 0...1, `fit`, `size` 64...1024, `gaps` 0...32, `png` |

Every operation that changes a sculpt also takes `preview`, and `previewOnly: true`, which does the work, reports it and draws the picture, then leaves the sculpt as it was. A refused request changes nothing; in `sculptStrokes` the refusal names the stroke. `sculptProbe` is in the read-only set of the tool index. `sculptInfo` and `sculptCompare` are not, because they can write a .png, as `previewAsset` can. Every sculpt operation is marked not destructive: undo takes any of them back.

A stroke is `{brush, stroke: {radius or pictureRadius, strength 0...1 (default 0.5), falloff, curve, hardness, spacing, pressureRadius, pressureStrength}, path}`, with `pressureCurve` (0.25...4), `invert`, `depth`, `pinch`, `volume`, `turn`, `group`, `autosmooth`, `accumulate`, `frontOnly`, `connected`, `sameGroup`, `holdBorders`, `groups` and `alpha` as the brushes above take them. `path` is `{points: [point, ...]}` or `{pixels: [[u, v], ...], preview: "front"}`, and `curved: true` rounds its corners. `pictureRadius` is a fraction of the picture's height, turned into metres at the depth where the path first meets the surface. The dragging brushes (`grab`, `elastic`, `snakeHook`, `thumb`, `twist`) take one point and `move: [x, y, z]`, or `pull`, metres along the normal; with either, strength defaults to 1 so the surface under the point travels the whole distance. The reply has one entry per stroke: its radius in metres and in mean edges, samples, vertices moved, largest and mean displacement, and the box of the change.

`sculptForm` and `sculptRemesh` rebuild the skin as even quads. Masks and face groups carry over by transfer, landmarks move to the nearest point of the new skin, and the restore brush returns to the new skin as it was built. The faces a form brings are unmasked and in a group of their own. With no size, both pick the voxel that keeps the mean edge (`Sculpt.steadyVoxelSize`, about 1.19 mean edges), so rebuilding again and again does not make the skin finer. `blend` rounds the seam where form and sculpt meet over that many metres by smoothing a band around it; masked vertices stay where they are.

`sculptInfo` reports vertices, faces, bounds, edge lengths, mask coverage, each face group's size, centre and box, whether the skin is closed, its volume, how far it is from mirror symmetry across each axis (`symmetric` is true when no mirrored vertex lands more than a quarter of the mean edge from the surface), landmarks, strokes, file size, and what can be undone and redone. `sculptProbe` reports, for each point, the surface point, its normal, face group, mask, curvature (1/m, above 0 on a bump, 1/r on a ball, fitted over three mean edges) and thickness straight through; for up to eight points the distance and normal angle of every pair; and the angle at each point between its neighbours in the list. `sculptCompare` lays the sculpt's outline over a reference picture's for one view and lists where they part: where the surface is, where it should be, how far, and the move that closes the gap. Its picture is kept under the name `compare`, so a stroke can aim with `pixels: [from, to], preview: "compare"`.

The last 256 changes per sculpt belong to the session. Named checkpoints are saved with the scene. Undo uses the engine's change records, so undoing a stroke on a million vertices costs what the stroke touched. A worker draft can run every sculpt operation; changed .sculpt files are staged in the draft and replace the project's files when the draft merges, and are put back if the merge fails. A work task that sculpts needs `/assets/<name>`, `/sculpts`, `/sculptNotes` and `/sculptCheckpoints` in its scopes.

### Aiming from pictures

`preview` takes `views` (any of `front`, `back`, `left`, `right`, `top`, `bottom`, `threeQuarter`, as one contact sheet with each picture named on it) or one `yaw` and `pitch` (within ±6.28 and ±1.55 radians; a positive pitch looks up from below), plus `target` (a point), `zoom`, `width`, `height` 64...4096, `shading` (clay by default) or `matcap`, `cavity`, `wireframe`, `flat`, `grid`, `difference`, `show` (`mask` or `groups`), `landmarks`, `hiddenGroups` and `png`. Every picture of one sheet has the same scale, so a length on one is the same length on another. Through MCP the picture comes back inline at up to 1,024 pixels on its longer side.

- `grid: true` draws lines at tenths of each picture and numbers them. Read a pixel as tenths: the line marked 2 is `v = 0.2`.
- Every picture-aiming operation (`sculptStrokes`, `sculptLandmarks`, `sculptProbe`, `sculptMask` `lasso` and `sculptTrim`) accepts explicit `uv` (normalized `[u, v]` in `0...1`) and `imagePixels` (`imagePixel` on single points; whole-image `[x, y]` with `sheet` or a named preview picture, or `[x, y]` within `view.width × view.height` with a standalone `view`), plus the existing `pixels` (`pixel` on single points: normalized with `view`/`preview`, whole-image with `sheet`). `sheet` accepts a `pictures` array or `{pictures, picture}`, with optional `picture`. `sculptTrim` also accepts `boxUV` and `boxPixels` alongside `box` and `outline`.
- The reply lists each landmark's pixel in each picture and names the pictures where something hides it. A pixel near a landmark's is near that landmark.
- `target` and `zoom` make a close-up about a point, often a landmark: `{target: "earLeft", zoom: 4}`. Every view of the sheet keeps the same centre and scale.
- `difference: true` tints what moved outward orange and inward blue since the request began, and reports the largest move each way. Use it with `previewOnly` to try a stroke before keeping it.
- `show: "mask"` draws the mask deep blue; `show: "groups"` gives each face group a colour.
- A ray is the way to find how far forward something is: `{from: [0.026, -0.011, 0.3], direction: [0, 0, -1]}` lands on whatever the front view shows at that place.

### Advice

These came from sculpting the head and the newt below.

- Block with forms, then detail with strokes. A form is placed exactly, comes in its own face group and joins with a seam you choose; a stroke is for what grows out of the surface.
- Rebuild finer before the small features. A brush under two mean edges leaves facets, and three or more look smooth; the reply gives `radiusInEdges`, and a hint when it is under two, and a feature smaller than about two mean edges does not survive a rebuild.
- Give `symmetry: "x"` to every form and remesh of a symmetric model. Without it the voxel grid is not centred on the mirror plane, and thin parts such as toes come out up to half a voxel apart from side to side. Mirror the strokes with `symmetry: {mirror: ["x"]}`.
- A linear gradient mask leaves a ridge where it ends when it drives a transform. Blur it first: `{kind: "blur", count: 80}`.
- A long thin part pulled out with `snakeHook` can be thinner than a pixel. Make it with a form (a cone for a carrot, capsules for toes).
- A brush bump of a millimetre or two on a 0.2 m object barely shows in clay shading. Look again with `target` and `zoom`, use a stronger stroke, or use a form.
- Probe with rays, not points in space: a point in space is answered for the nearest surface, which may be beside the place you meant.
- Check `sculptInfo` for `closed` before a form (a form needs a closed sculpt), and for `symmetric` at the end.

### The head and the newt

`Tests/Fixtures/sculpt-agent-head.jsonl` is a stylised head sculpted from a sphere through these operations, and `sculpt-agent-creature.jsonl` is a small newt blocked out with forms and finished with strokes. Both were written request by request while looking at the pictures each one returned, and keep their notes as `#` lines. `SculptScriptTests` replays them and checks that each is closed and mirror-symmetric, its face groups, and its proportions from its landmarks: the head's eyes halfway between crown and chin and 0.049 m apart, the nose in front of the brow, the ears behind the eyes; the newt 0.435 m from snout to tail tip with its feet on the ground.

![The head: front, three-quarter and right](Previews/Sculpting/agent-head.png)

The head is 21 requests and 129,000 faces with 1 mm edges. The skull is a sphere narrowed and lengthened through a blurred gradient mask; the neck, eyeballs, ears and nose are forms; the jaw, brow, sockets, cheeks, lips, eyelids, ear bowls and rims are strokes; the nostrils are carved where rays from below found the underside of the nose.

![The nose from below, with the landmarks](Previews/Sculpting/agent-head-nose.png)

![The newt: front, right, top and three-quarter](Previews/Sculpting/agent-newt.png)

The newt is 16 requests and 67,000 faces: a body, head, legs with palms and toes, tail and eyes as forms, the tail flattened through a mask, then a crest, mouth, nostrils, eyelids, a flat belly and grooves along the flanks as strokes.

### Costs

Apple M5 Ultra, 36 cores, release build, one request at a time through `AgentSession`, measured with the `SculptScriptTests` workbench (`MERIDIAN_SCULPT_SCRIPT`). The sculpt is a ball 0.2 m across at two densities; the stroke is one `draw` of two points with a 1 cm radius. Each figure is the middle of three runs, or the slower of two for `previewOnly`, forms and remeshes.

| request | 130,680 faces | 1,018,944 faces |
| --- | --- | --- |
| `sculptInfo` | 18 ms | 50 ms |
| `sculptStrokes`, one stroke | 13 ms | 87 ms |
| the same, mirrored | 14 ms | 89 ms |
| the same, with a 768-pixel picture | 37 ms | 180 ms |
| `sculptInfo` with a 4-view sheet, 1,024 pixels | 77 ms | 302 ms |
| `previewOnly` stroke with a `difference` picture | 43 ms | 289 ms |
| `sculptProbe`, 8 points | 0.5 ms | 0.8 ms |
| `sculptLandmarks`, 3 points | 4.7 ms | 35 ms |
| `sculptCompare`, 384 pixels | 250 ms | 260 ms |
| `sculptCheckpoint` | 4.5 ms | 35 ms |
| `sculptUndo` | 5.5 ms | 40 ms |
| `sculptForm`, a 3 cm ball, default size | 750 ms | 5.4 s at a 0.5 mm voxel (785,512 faces) |
| the same with `blend` 0.01 | 920 ms | 6.1 s |
| `sculptRemesh`, default size | 575 ms | 4.4 s at 0.5 mm (760,972 faces) |
| `sculptRemesh` with `subdivide` 1 | 81 ms, to 522,720 faces | |

The head script runs in 4.3 s and the newt in 1.3 s. A form or remesh of the million-face ball at its default size is refused: it would make more than 1,048,576 quads, the most a voxel remesh makes, and the reply says to use larger voxels.

## Measured costs

Apple M5 Ultra, 36 cores, release build, a ball of 998,786 vertices and 998,784 quads, 2 m across. `SculptBenchmarks` prints these with `MERIDIAN_SCULPT_BENCHMARKS=1`.

The machine was building other things while these ran, and one run could be three times slower than the next; each figure is the best of five runs.

A dab is one stamp of the brush. The time is for one dab of a stroke, with every core at work, and includes finding the vertices, moving them, and the new normals and bounds.

| brush | 10,245 vertices in reach | 114,697 vertices in reach |
| --- | --- | --- |
| `draw` | 0.90 ms | 4.35 ms |
| `clay` | 0.96 ms | 4.26 ms |
| `inflate` | 0.93 ms | 4.23 ms |
| `crease` | 0.96 ms | 4.39 ms |
| `flatten` | 0.97 ms | 4.51 ms |
| `pinch` | 1.13 ms | 4.82 ms |
| `layer` | 1.02 ms | 4.37 ms |
| `snakeHook` | 0.83 ms | 3.80 ms |
| `grab`, per sample | 0.67 ms | 2.88 ms |
| `mask` | 0.55 ms | 2.76 ms |
| `smooth` | 1.60 ms | 10.58 ms |

`elastic` reaches three radii, so at the same two radii it has 161,481 vertices and then all 998,786 in reach: 3.31 ms and 16.04 ms per sample.

| what | time |
| --- | --- |
| build from a `PolyMesh` | 100 ms |
| a whole `draw` stroke of 8 dabs, mirrored, with autosmooth, 10,245 vertices under the brush | 18.6 ms |
| the same with 114,697 under the brush, 3 dabs | 33.5 ms |
| content key after a stroke | 0.02 ms |
| file bytes (52 MB) | 2.0 ms |
| save: bytes and write | 8.6 ms |
| load: read, check and build | 56 ms |
| `mesh()` | 5.4 ms |
| `polyMesh()` | 26 ms |
| `subdivided()` to 3,995,138 vertices | 564 ms |
| `smooth` filter, one pass over everything | 10.3 ms |
| mask `blur`, one pass | 3.7 ms |
| `raycast` | 5.8 µs |
| `closest(to:)` | 35 µs |
| `Game.editSculpt` with one stroke, registered mesh included | 25 ms |
| `Game.load` of a scene with the sculpt after one stroke | 6.1 ms |

Results do not depend on the number of threads: `SculptTests` applies the same strokes on one thread and on all of them and compares the bytes.

## Studio

Sculpt mode in Studio puts a pen on the functions above. Every stroke a person draws is recorded as the `SculptStroke` an agent would send, run through a `SculptSession` while the pen moves, and stored in the undo history as that value and the `SculptChange` it made. Replayed with `Sculpt.apply`, the stored strokes give the same file bytes as the surface on screen; `SculptModeTests` checks this for eleven recorded strokes that use every stroke method, the pen's pressure, the eraser end, Shift, Command and mirroring. Filters, masks, face groups, the transform, symmetrize and remesh are stored the same way, as the engine value the panel built.

`Editor.applySculptStroke(_:to:)` takes a finished `SculptStroke` from outside, as an agent connection would hand it in. It applies it with the same engine call, shows it in the viewport and records it as one undo step.

### Entering and leaving

Select an object and press ⇧Tab, or use the hand button in the stage bar. On a sculpt this enters the mode. On a shape, mesh or model it offers **Sculpt this**: a subdivision count with the number of vertices and faces it would make (`Game.sculptSize`), proposed as the fewest levels that give 60,000 vertices without passing 2,000,000. Making the sculpt and switching the object to draw it are one undo step; the sculpt is stored at `Sculpts/<object> sculpt.sculpt` and written when the scene is saved. Entering turns a scene view to clay, and leaving turns it back. Done, Tab, Escape or ⇧Tab leave the mode, and the sculpt stays in the scene.

### Keys

| key | what it does |
| --- | --- |
| drag | the brush in hand; Shift smooths with any brush; Command or the pen's eraser end inverts |
| Option drag | orbit about where the last stroke ended |
| 1 to 0, ⇧1 to ⇧6 | draw, draw sharp, clay, clay strips, layer, inflate, blob, crease, smooth, flatten; fill, scrape, pinch, simplify, cloth, gradient mask |
| G, ⇧G, K, N, T, ⇧T, ⇧R | grab, elastic, snake hook, nudge, thumb, twist, restore |
| M, ⇧M | mask brush, face group brush |
| B, L, R | box mask, lasso mask, transform |
| ⇧B, ⇧L | box trim, lasso trim |
| O, P, I | form tool, landmark tool, measure tool |
| F, ⇧F | hold and move the pointer to set the radius or the strength; let go to keep it |
| [ and ] | radius smaller and larger by 15%; with Shift, strength by 0.05 |
| X, Y, Z | mirror on that axis, on or off |
| Option M, Control I | clear the mask, invert it |
| Control B, Control Shift B | blur, sharpen the mask |
| Control =, Control - | grow, shrink the mask |
| Control click, Control Shift click | mask the face group under the pointer; show only that group |
| H, Shift H, Option H | hide the group under the pointer, show only it, show every group |
| . | turn the view to the point under the pointer |
| Escape | cancel the stroke or drag under way; otherwise leave |

### Panels

The panel replaces the inspector while the mode is on. From the top:

- **Palette.** Every brush and tool with its symbol and key. The current one is also drawn beside the pointer with the brush ring, and with its mirror images when symmetry is on.
- **Shading.** Clay, matcaps, scene, wireframe and cavity, as in `Docs/ModelingViews.md`.
- **Brush.** Radius in meters, strength, per-brush depth, pinch, volume or turn when the brush uses them, falloff presets and a curve of nine points to draw your own, hardness, and how much the pen's pressure changes the radius and the strength through a power curve kept for each brush.
- **Stroke.** Method: free, dots (dabs a brush width or more apart), anchored (one dab sized by the drag), line (a straight stroke from press to release) or steady (the brush trails the pointer by a set distance). Spacing, autosmooth, and the options accumulate, front faces only, connected only, own face group only and hold borders.
- **Alpha.** A texture of the project as the brush tip, with its rotation mode, angle, random seed, tiling and middle gray (0...0.95).
- **Symmetry.** Mirror axes, a radial count about an axis, the pivot, and Make symmetric, which copies one half over the other.
- **Mask.** Clear, fill, invert, blur, sharpen, grow, shrink, mask by cavity, by the direction the view faces or by the paint group, and Extract, which makes the masked part a new sculpt and object with `As` name, `Path`, shell thickness (negative goes inward) and subdivision levels (0...6).
- **Face groups.** The group the brush paints, making groups from parts, separate shells, creases or the mask, growing, shrinking or clearing groups to 0, and a list with hide, mask and show-only for each group. Groups can be shown as overlay colours; hidden groups are neither drawn nor touched by any brush, filter or transform.
- **Filter.** Kind, strength, passes, and for inflate and noise the distance, size, octaves and seed. Dragging the strength shows the filter on the surface without storing it; letting go applies it as one step.
- **Transform.** Move, turn and scale the unmasked part about the center, the middle of what is unmasked, the origin or the last stroke. The transform tool draws handles for the same thing in the viewport, previewed while dragged.
- **Form.** Pick a primitive (sphere, ellipsoid, box, capsule, cylinder, cone or torus) or another shape, mesh, model or sculpt asset. Place, turn and size it in the viewport with the gizmo while seeing it as a translucent ghost, choose add, carve or intersect, blend, group, voxel size, smoothing, symmetry and sharp angle, and apply.
- **Remesh.** Switch between voxel remesh (by size, resolution or faces, with project, smooth, adaptivity, symmetry, sharp angle, cell preview and optional post-subdivision), quad retopology (by quads or edge length, adaptive, sharp angle, symmetry and optional post-subdivision, keeping masks and face groups) and subdivide alone (1...6 Catmull-Clark levels). Retopologise makes a quad cage of the wanted count as a new object beside the sculpt.
- **Landmarks.** Toggle landmark pins on the surface, place a named pin by clicking with the Landmark tool, drag an existing pin along the surface, rename, frame or remove pins. Landmarks are saved with the scene and shared with the agent.
- **Checkpoints.** Name the current state, restore it or remove it. Names stay with the sculpt in the saved scene. An undo position is a shortcut for the current session. A saved state outside that history restores as one undoable edit.
- **Measure.** With the Measure tool active, hover to read position, normal, face group, mask, curvature and thickness under the pointer, and click points on the surface to display distances, normal angles and corner angles.
- **Reference pictures.** A picture pinned in front of, beside or above the object, with opacity and scale. It shows when the view looks along its side within 30 degrees. Click Compare to run the outline comparison for that side (with fit, tolerance, size and max gaps) and draw missing/extra regions and numbered move arrows over the viewport.

Brush settings, symmetry and reference pictures are workspace preferences, kept in `.meridian/sculpt-mode.json` and never in the scene.

### What each action stores

| action | stored value | undo |
| --- | --- | --- |
| a stroke | `SculptStroke` with every sample, pressure, symmetry, options and the visible groups | the stroke's `SculptChange` |
| box or lasso mask | `SculptMask(.lasso)` with the outline in 0...1 and the view's `SculptLens` | change |
| mask keys and menu | `SculptMask` of that kind | change |
| face groups | `SculptGroups` | change |
| filter | `SculptFilter` | change |
| transform | `SculptTransform` with its pivot and groups | change |
| Make symmetric | `SculptSymmetrize` | change |
| voxel, quad or subdivide remesh | `VoxelRemeshOptions`, `QuadRemeshOptions` or level count | the surfaces and notes before and after |
| Form (add, carve, intersect) | `SculptFormAction` | the surfaces and notes before and after |
| Landmark add, move, rename, remove | `SculptNotes` | the notes before and after |
| Checkpoint | named surface and notes | session undo shortcut or one-step restore |
| Sculpt this, Retopologise, Extract | a scene edit | a scene checkpoint |

A change holds only the pages the edit touched, so undoing a stroke costs what the stroke touched however large the sculpt is. A remesh makes a new surface that shares nothing with the old one, so its step keeps both.

### A worked example

An agent and a person share the work. The agent makes a rounded block and saves the scene:

```jsonl
{"op":"shape","name":"bust","kind":"box","radius":0.1,"height":0.2,"edits":[{"kind":"subdivide","count":2}]}
{"op":"put","name":"Bust","mesh":"bust","position":[0,0.1,0]}
{"op":"shapeTopology","name":"bust"}
{"op":"save","path":"bust.scene.json"}
```

The shape has 96 faces. In Studio a person opens `bust.scene.json`, selects Bust and presses ⇧Tab. Sculpt this proposes 5 levels, 98,306 vertices; the object now draws the sculpt `Bust sculpt`. They draw with clay, mirrored in X, leave the mode and save, which writes `Sculpts/Bust sculpt.sculpt`. The agent then loads the scene, finds the sculpt as drawn and lays a cage of about 400 quads over it, mirrored in X:

```jsonl
{"op":"load","path":"bust.scene.json","details":false}
{"op":"retopologizeMesh","name":"bust cage","source":"Bust sculpt","as":"shape","quads":400,"symmetry":"x"}
{"op":"put","name":"Bust cage","mesh":"bust cage","position":[0.3,0.1,0]}
```

`SculptModeDocTests` runs both blocks with the Studio steps between them through the editor's own functions, and checks that the sculpt the agent loads has the content key of the file Studio wrote.

### Measured in Studio

Apple M5 Ultra, release build, a ball of 2,018,402 vertices made from a cube of 126,150 quads subdivided twice, drawn at 1440×900 in clay. `SculptModeBenchmarks` drives the editor's own pointer functions with 180 recorded pen samples, a figure of eight with the pressure rising and falling, and renders a Metal frame after every one, waiting for the GPU. Set `MERIDIAN_SCULPT_MODE_BENCHMARKS=1` to run it. Other builds were running on the machine; the figures are from the two quietest of seven runs, which agreed with each other to within 5 ms on entering and 0.5 ms on everything else. Under heavy load every figure was up to three times higher.

| what | time |
| --- | --- |
| enter the mode | 79 ms, then 68 ms for the first frame |
| a still frame | 1.4 ms |
| a frame during a `clay` stroke with 22,009 vertices under the brush, from the event to the finished frame | median 1.56 ms, 95th percentile 5.7 ms, worst 6.4 ms |
| the event alone: samples into the session, dabs, live mesh brought up to date | median 0.04 ms, worst 3.6 ms |
| the press, to its first frame | 5.2 ms |
| lifting the pen: the change record, the scene's copy, one undo step | 25 ms |
| undo of that stroke, which moved 151,152 vertices | median 15 ms, worst 27 ms |
| undo through to the next frame drawn | 19.5 ms |

A dab lands every two or three events at this brush spacing, so the median is an event without one and the 95th percentile is one with a dab. Every frame finished within one frame of a 120 Hz display, 8.3 ms, so what the pen does shows on the next frame.

Undo is dominated by the scene's copy of the sculpt: `setSculpt` takes 11 ms, 10.5 of them building the whole drawable mesh the scene registers under the sculpt's name. Putting back the stroke's pages takes 0.5 ms and the viewport's partial update 3.4 ms.

On an Apple M5 Ultra in a release build, a missed `Sculpt.castRay` (`outside`, computing the exact nearest surface point to the ray via the BVH) averages 0.084 ms per ray on a 184,322-vertex sculpt, and `Sculpt.partMeshes` splits a 4,612-vertex two-part sculpt in 1.10 ms.

### Limits in Studio

- Sculpt steps share one budget of 1 GiB of pages in the undo history, counted from the pages each step replaced; past it the oldest steps are dropped and a dismissible notice appears in the status bar and the History popover.
- Voxel remesh rebuilds a single closed surface and collapses per-face material parts back to part 0.
- The brush ring, lasso lens, box trim and turn handle account for non-uniform entity scale (`BrushRing.objectSpace`, `SculptLens.scale` and `SculptTransform.spaceScale`).
- Sculpt this from a model keeps each part's material while sculpting (visible in Scene shading) and when the sculpt is drawn, previewed or used as a shape or model.
- Pen tilt and barrel rotation are read from tablet events, projected into the canonical surface tangent frame and stored on stroke samples so recorded strokes replay the same bytes without a camera.

## Studio and the agent

Every sculpt capability calls one engine function in `Sources/Meridian`. Given the same sculpt and parameters, Studio and the agent produce the same bytes (`Sculpt.contentKey()`).

| capability | agent operation and fields | Studio control | engine function |
| --- | --- | --- | --- |
| Create sculpt | `sculptCreate` (`name`, `path`, `shape` / `mesh` / `model`+`part` / `sculpt` / `form`, `subdivide`); keeps part materials from a model | **Sculpt this** popover (shape, mesh, model, `subdivide`); keeps part materials in Scene shading | `Game.createSculpt(_:from:subdivide:path:)`, `Game.sculptMaterials(_:)`, `Game.sculptModel(_:)`, `Sculpt.partMeshes(hiding:tints:)` |
| Brush stroke | `sculptStrokes` (`strokes[]`: `brush`, `stroke` `{radius\|pictureRadius, strength, falloff, curve, hardness, spacing, pressureRadius, pressureStrength, symmetry}`, `path` `{points\|pixels, pressure, tilt, rotation, curved}` or `samples` with optional `tilt` and `rotation`, `move`, `pull`, `pressureCurve`, `tiltStrength`, `invert`, `depth`, `pinch`, `volume`, `turn`, `group`, `autosmooth`, `accumulate`, `frontOnly`, `connected`, `sameGroup`, `holdBorders`, `groups`, `alpha` `{texture, rotation, angle, seed, tile, middle}` where `rotation` includes `tilt`); reports per-entry `misses` when some rays miss | Palette brushes (1..0, ⇧1..⇧3, G, ⇧G, K, N, T, ⇧T, ⇧R, M, ⇧M), Brush / Stroke / Alpha / Symmetry panels, **Pen tilt** slider and **Pen tilt** alpha turn; methods free, dots (`spacing: 2`), anchored (1 sample), line (2 samples), steady | `Sculpt.apply(_:alphas:)` / `SculptSession`, `BrushSample.curvedPressure(_:curve:)`, `BrushSample.tangentFrame(normal:)` |
| Box / lasso mask | `sculptMask` (`kind: lasso`, `outline`, `lens` with optional `scale`, or `view` / `preview`, `combine`, `invert`, `frontOnly`) | Box mask (`B`), Lasso mask (`L`) | `Sculpt.apply(_: SculptMask)` |
| Mask edits | `sculptMask` (`clear`, `fill`+`value`, `invert`, `blur`/`sharpen`/`grow`/`shrink`+`count`, `select`+`selector`, `gradient`+`from`/`to`, `normal`+`direction` or `view`/`preview`+`angle`, `cavity`+`strength`, `group`+`groups`, `combine`, `invert`) | Mask panel (Clear, Fill, Invert, Blur, Sharpen, Grow, Shrink, Gradient, Mask by cavities / facing the view / paint group), `⇧6` two-point viewport drag (Command subtracts), ⌥M, ⌃I, ⌃B, ⌃⇧B, ⌃=, ⌃-, ⌃-click group | `Sculpt.apply(_: SculptMask)` |
| Extract masked part | `sculptExtract` (`name`, `as`, `path`, `thickness` ±m, `subdivide` 0...6) | Mask panel -> Extract (`As`, `Path`, `Thickness`, `Subdivide`) | `Sculpt.extractMask(thickness:)`, `Game.createSculpt` |
| Face group edits | `sculptGroups` (`groups`: `parts`, `shells`, `mask`+`group`, `flood`+`angle`, `grow`/`shrink`+`group`/`count`, `set`+`group`/`from`) | Face groups panel (Make groups from parts / shells / creases / mask, Grow, Shrink, Clear to 0) | `Sculpt.apply(_: SculptGroups)` |
| Hide / isolate face groups | `sculptGroups` (`hide`, `show`, `isolate`, `showAll`); saved with the scene, also reflected in `sculptInfo.hiddenGroups`, `preview`, raycasts and edits | Face groups list (eye, scope, Show all), `H`, `⇧H`, `⌥H`; saved with the scene | `Sculpt.visibleGroups(in:hiding:)`, `Sculpt.mesh(tints:hiding:)`, `Sculpt.raycast(..., hiding:)` |
| Filter | `sculptFilter` (`kind`, `strength`, `count`, `groups`, `distance`, `size`, `octaves`, `seed`) | Filter panel (all 7 kinds, strength with live drag preview, passes, distance, size, octaves, seed) | `Sculpt.apply(_: SculptFilter)` |
| Masked transform | `sculptTransform` (`move`, `axis`, `angle`, `scale`, `pivot`, `groups`, `spaceScale`) | Transform tool (`R`) gizmo and Transform panel (pivot, move, turn, scale) | `Sculpt.apply(_: SculptTransform)` |
| Make symmetric | `sculptSymmetrize` (`axis`, `keep`, `pivot`) | Symmetry panel -> Make symmetric (+X onto -X, etc.) using symmetry pivot | `Sculpt.apply(_: SculptSymmetrize)` |
| Combine form or asset | `sculptForm` (`form` or `source`+`part`+`position`/`yaw`/`pitch`/`roll`/`scale`, `mode` `add`/`carve`/`intersect`, `blend`, `group`, `size`, `smooth`, `symmetry`, `sharpAngle`) | Form tool (`O`) gizmo and ghost, Form panel (primitives or project asset, mode, blend, group, size, smooth, symmetry, sharp angle) | `Sculpt.combined(with:_:_:group:blend:)`, `FormRecipe.build`, `Sculpt.transformFormMeshes` |
| Voxel remesh | `sculptRemesh` (`size` / `resolution` / `faces`, `project`, `smooth`, `adaptivity`, `symmetry`, `sharpAngle`, `subdivide`) | Remesh panel -> Voxel (size / resolution / faces, project, smooth, adaptivity, symmetry, sharp angle, preview cells, subdivide) | `Sculpt.voxelRemeshed(_:)`, `Sculpt.voxelRemeshPlan(_:)`, `Sculpt.subdivided(levels:)` |
| Quad remesh (in place) | `sculptRemesh` (`quads` / `edgeLength`, `adaptive`, `sharpAngle`, `symmetry`, `subdivide`) | Remesh panel -> Quads (quads / edge length, adaptive, sharp angle, symmetry, subdivide) | `Sculpt.quadRemeshed(_:)`, `Sculpt.subdivided(levels:)` |
| Subdivide in place | `sculptRemesh` (`subdivide` 1...6 alone) | Remesh panel -> Subdivide (levels 1...6) | `Sculpt.subdivided(levels:)` |
| Retopologise to cage | `retopologizeMesh` (`source` naming a sculpt, `as: shape\|model`, `quads` / `edgeLength`, `adaptive`, `sharpAngle`, `symmetry`, ...) | Remesh panel -> Retopologise (new polygon cage object beside sculpt) | `Sculpt.retopologized(_:)` |
| Landmarks | `sculptLandmarks` (`set`, `remove`), saved in `SculptNotes` | Landmark tool (`P`) click to place and drag to move, Landmarks panel (show toggle, rename, frame, remove), saved in `SculptNotes` | `Game.sculptNotes(_:)`, `Game.setSculptNotes(_:for:)`, `Sculpt.validateLandmarkName(_:)` |
| Checkpoints and undo/redo | `sculptCheckpoint`, `sculptRestore`, `sculptRemoveCheckpoint` and `sculptUndo` / `sculptRedo` | Checkpoints panel and History | `Game.saveSculptCheckpoint`, `Game.restoreSculptCheckpoint` |
| Measure / probe | `sculptProbe` (`points` 1...64); answers per ray with `hit`, reporting `miss` (`outside`, `hidden`, `behind`), `nearest` and `distance` on misses and refusing only when every ray misses | Measure tool (`I`) hover readout and clicked point chain, Measure panel | `Sculpt.probe(_:)`, `Sculpt.measureProbes(_:)`, `Sculpt.castRay(from:direction:frontOnly:hiding:)`, `Sculpt.closest(toRayFrom:direction:hiding:)`, `SculptFormat` |
| Compare outline | `sculptCompare` (`reference`, `view`, `background`, `tolerance`, `fit`, `size`, `gaps`, `png`) | Reference pictures -> Compare (per side, with fit, tolerance, size, gaps, snap view and viewport overlay) | `Sculpt.sideView(_:size:)`, `Sculpt.compare(sculpt:to:in:background:tolerance:fit:most:)` |
| Dynamic topology on or off | `sculptDynamicTopology` (`enabled`, `symmetry`) | Dynamic topology panel -> Enable, Compact | `Sculpt.enableDynamicTopology(symmetry:)`, `Sculpt.disableDynamicTopology()` |
| Detail while stroking, simplify brush | `sculptStrokes` (`detail` `{sizing, size, sizes, mode, timing, collapseRatio}` shared or per stroke, brush `simplify`) | Dynamic topology panel (sizing Relative / Constant / Pixels, detail, mode, when, collapse), Simplify tool (`⇧4`) | `Sculpt.apply(_: [SculptStroke])` with `SculptStroke.detail` |
| Detail flood | `sculptDetailFlood` (`size`, `mode`, `collapseRatio`, `passes`, `symmetry`, `groups`, `holdBorders`) | Dynamic topology panel -> Flood fill | `Sculpt.apply(_: SculptDetailFlood)` |
| Box / lasso trim | `sculptTrim` (`box` or `outline`, `view` or `lens` with optional `scale`, `mode`, `orthographic`, `detail`, `group`) | Box trim (`⇧B`), Lasso trim (`⇧L`), Trim panel | `Sculpt.apply(_: SculptTrim)` |
| Inspect sculpt | `sculptInfo` (`pivot`, `preview`) | Panel header counts, Shading bar, Mask/Group toggles, Landmarks, Checkpoints | `Sculpt.statistics()`, `Sculpt.symmetry(axis:pivot:)` |

Only named states and per-sculpt visibility persist. The undo stack and preview pictures expire with the session.

A short script exercising the operations added for parity (`SculptParityAgentTests` runs every `jsonl` line of this section):

```jsonl
{"op":"sculptCreate","name":"puck","mesh":"sphere","subdivide":1}
{"op":"sculptMask","name":"puck","mask":{"kind":"normal","preview":"front","angle":0.8}}
{"op":"sculptGroups","name":"puck","groups":{"kind":"mask","group":1}}
{"op":"sculptGroups","name":"puck","hide":[1]}
{"op":"sculptFilter","name":"puck","filter":{"kind":"inflate","distance":0.05}}
{"op":"sculptGroups","name":"puck","showAll":true}
{"op":"sculptSymmetrize","name":"puck","axis":"x","keep":"positive"}
{"op":"sculptExtract","name":"puck","as":"puckLiner","thickness":-0.04,"subdivide":1}
{"op":"shape","name":"peg","kind":"box","radius":0.2,"height":0.4}
{"op":"sculptForm","name":"puck","source":"peg","position":[0,0.85,0],"size":0.08}
{"op":"retopologizeMesh","name":"puckCage","source":"puck","as":"shape","quads":120,"symmetry":"x"}
```

Measured parity operations on Apple M5 Ultra (36 cores, release build, 129,912-face ball, median of three runs, `MERIDIAN_SCULPT_PARITY_BENCH=1 swift test -c release --filter SculptParityTests/testMeasureParitySpeed`):

| operation | time |
| --- | --- |
| `sculptProbe` (8 points + pairs and corners) | 0.11 ms |
| `sculptSymmetrize` (axis `x`) | 3.81 ms |
| `sculptRemesh` (`subdivide: 1`, to ~520k faces) | 49.9 ms |
| `sculptCompare` (384 px) | 260 ms |
| `retopologizeMesh` / `Sculpt.retopologized` (2,000 quads, `x`) | 344 ms |
| `sculptForm` (`source` asset add, `blend: 0.005`, `x`) | 776 ms |

On the same Apple M5 Ultra (release build, 4,706-vertex quad sphere): `flattenFacets` (10 passes, `strength: 1`) ran in `2.56 ms`, and `cloth` brush (10-sample arc, `radius: 0.34`, `strength: 0.9`, `pinch: 0.65`) ran in `4.27 ms`.

## Dynamic topology

Dynamic topology is a triangle-only mode of `Sculpt` in which brushes refine and coarsen triangles inside the brush as a stroke runs, so long shapes pulled with `snakeHook` or `grab` stay evenly tessellated instead of stretching. Entering the mode splits every quad symmetrically into triangles and drops texture coordinates, reporting `quadsSplit` and `uvsDropped` in `SculptDynamicEntry`.

### A worked example

`SculptDynamicCommandTests.testDynamicTopologyDocExampleRuns` runs every `jsonl` block in this section in one session.

```jsonl
{"op":"sculptCreate","name":"hornHead","form":{"kind":"sphere","radius":0.12},"resolution":24}
{"op":"sculptDynamicTopology","name":"hornHead","enabled":true,"symmetry":{"mirror":["x"]}}
{"op":"sculptStrokes","name":"hornHead","symmetry":{"mirror":["x"]},"detail":{"sizing":"constant","size":0.008,"mode":"both"},"strokes":[{"brush":"snakeHook","stroke":{"radius":0.036,"strength":0.95,"spacing":0.15},"pinch":0.2,"path":{"points":[[0.055,0.095,0.015],[0.09,0.16,-0.02],[0.12,0.23,-0.01]],"curved":true}},{"brush":"snakeHook","stroke":{"radius":0.045,"strength":0.9,"spacing":0.15},"path":{"points":[[0,-0.005,0.115],[0,-0.015,0.19]]}},{"brush":"draw","stroke":{"radius":0.018,"strength":0.7},"path":{"points":[[0.015,0.055,0.105],[0.06,0.055,0.08]],"curved":true}}]}
{"op":"sculptStrokes","name":"hornHead","symmetry":{"mirror":["x"]},"strokes":[{"brush":"simplify","stroke":{"radius":0.04,"strength":1},"detail":{"sizing":"constant","size":0.014,"mode":"coarsen"},"path":{"points":[[0.055,0.095,0.015]]}}]}
{"op":"sculptDetailFlood","name":"hornHead","size":0.01,"mode":"refine","passes":2,"symmetry":{"mirror":["x"]}}
{"op":"sculptTrim","name":"hornHead","box":[[0,0.8],[1,1]],"view":"front","orthographic":true,"detail":0.01}
{"op":"sculptInfo","name":"hornHead"}
```

### Detail settings, brushes and operations

A `SculptStroke` takes an optional `detail` object (`SculptDetail`). If `detail` is set on a plain sculpt, the first dab that hits enters dynamic topology automatically. Painting brushes (`mask` and `group`) ignore `detail`.

| field | values | default | meaning |
| --- | --- | --- | --- |
| `sizing` | `constant`, `relative`, `perDab` | `constant` | `constant` uses metres, `relative` uses a share of the brush radius, `perDab` records one metre size per dab (used by Studio's pixel-size mode so strokes replay identically without the camera) |
| `size` | 0.000001...1,000,000 m, or 0.01...2 radii for `relative` | 0.01 (0.2 for `relative`) | target maximum edge length; fallback for `perDab` |
| `sizes` | up to 65,536 numbers in 0.000001...1,000,000 m | none | per-dab metre sizes when `sizing` is `perDab` |
| `mode` | `refine`, `coarsen`, `both` | `both` | split long edges only, collapse short edges only, or both |
| `timing` | `before`, `after`, `both` | `both` | when local remeshing runs relative to a dab's displacement |
| `collapseRatio` | 0.1...0.49 | 0.4 | collapse edges shorter than `detail * collapseRatio` (strictly below 0.5 to prevent split-collapse oscillation) |

Additional brush and operations:

| item | what it does | fields |
| --- | --- | --- |
| `simplify` brush | refines, coarsens and flips triangles to `detail` without displacing vertices | uses `detail` and `strength` |
| `cloth` brush | local deterministic Jacobi XPBD stretch and opposite-vertex bending relaxation with damped drag, pinch (`pinch`, default `0.35`), and subtle normal push inside a padded region (`1.5 * radius`); vertices outside the radius and masked vertices stay pinned | uses `strength`, `pinch`, `invert`, mask, symmetry |
| `sculptDynamicTopology` | turns dynamic topology on (splitting quads, dropping UVs) or off (compacting back to fixed topology) | `name`, `enabled`, optional `symmetry` |
| `sculptDetailFlood` | brings the whole surface to one detail size, respecting masks and `groups` | `name`, `size`, `mode`, `collapseRatio`, `passes` 1...16, `symmetry`, `groups`, `holdBorders` |
| `sculptTrim` | cuts a closed sculpt with a box or lasso swept along the view direction and closes the cut, transferring masks, groups and parts and putting the cap in its own group | `name`, `outline` (3...4096 `[u,v]`) or `box` (`[[u0,v0],[u1,v1]]`), `view` or `lens`, `mode` (`remove` or `keep`), `orthographic`, `detail`, `group` |

In Studio, the **Dynamic topology** panel provides the enable toggle, sizing mode (`Relative`, `Constant`, `Pixels`), detail slider, mode, timing, collapse ratio, **Flood fill**, and **Compact**. While active, a hexagonal triangle patch of the target edge length is drawn at the cursor depth. The palette adds **Simplify** (`⇧4`), **Box trim** (`⇧B`) and **Lasso trim** (`⇧L`); holding Command during trim flips between remove and keep. Each operation, toggle, flood and trim records one `SculptStep` in Studio's undo history.

### How it works

While dynamic topology is active, `Sculpt` stores a packed corner table (12-byte triangles, 12-byte twin half-edges, and one canonical outgoing half-edge per vertex) inside the same copy-on-write 256-slot `SculptPages` used for positions. Splits, collapses and flips are O(1) local edits that reuse freed slots within the same page before appending, so only touched pages are copied for undo (`SculptChange`) and uploaded to `LiveMesh` (`SculptUpdate.trianglePages`). Interior edge splits place their new vertex along a clamped cubic-Hermite midpoint guided by endpoint normals so curved ridges stay crisp instead of stepping flat (falling back to the linear midpoint on borders, attribute seams, filtered groups, or sharp creases). Two edge-flip passes improve minimum angles and align diagonals across creased ridges while keeping the fast path skip over nearly flat faces, followed by a single curvature- and mask-damped tangential relaxation pass. Collapses enforce the 2-manifold link condition, border-bridge prevention, minimum-angle preservation, and face-normal fold checks (45 degrees), and unlink dead or reused mirror partners. Open borders stay borders, masks interpolate across splits and collapses, face groups and parts stay intact across splits and never flip across seams, and hidden groups (`groups`) are skipped. With mirror symmetry, candidate edges are grouped into mirror orbits and ordered by reflection-invariant length and midpoint keys, with exact reflected vertex placement so mirrored sides stay mirror images triangle for triangle. Two incremental paged AABB trees (`faceBVH` and `vertexBVH`) update only modified pages and insert new leaves with surface-area-guided balancing. `detailFlood` uses parallel red-green (1-to-2, 1-to-3, 1-to-4) subdivision for splitting so million-triangle surfaces refine in one pass. `SculptTrim` extrudes the validated simple polygon along the `SculptLens` frustum (or parallel to `forward` when `orthographic` is true), builds an exact `MeshBooleanArrangement` without welding or altering untouched faces, and patches only the cut faces and caps (in place on dynamic sculpts, preserving dynamic lineage, untouched vertex positions, masks, groups and landmarks). When a cap detail size is requested, `SculptTrim` collapses tiny cap-boundary edges, subdivides long ones, and retriangulates each planar cap in `SculptTrimCap` with a constrained Delaunay triangulation over an equilateral lattice followed by interior Laplacian relaxation and Lawson flips.

### Measured dynamic topology costs

Apple M5 Ultra (36 cores), release build (`MERIDIAN_SCULPT_BENCHMARKS=1 swift test -c release --filter 'MeridianTests.SculptDynamicBenchmarks'`). Best and median of three runs (five inner iterations per dab, three for `detailFlood`):

| what | result |
| --- | --- |
| enter dynamic topology on 98,304 quads (196,608 triangles) | 10.57 ms best, 10.96 ms median |
| `draw` dab over 21,184 triangles in reach, `refine` after, `size` = 1.18× local median edge (+12,672 triangles, 1.60× local density) | 7.72 ms best, 7.82 ms median |
| `draw` dab over 21,184 triangles in reach, `both` before and after, `size` = 1.18× local median edge (+12,024 triangles) | 9.18 ms best, 9.59 ms median |
| `draw` dab over 21,184 triangles in reach, heavy `refine` before, `size` = 0.90× local median edge (+45,104 triangles, 3.13× local density) | 19.48 ms best, 20.11 ms median |
| `detailFlood` 1,002,252 to 2,688,648 triangles (2.68× density, 1 pass, `mode: .both`) | 109.67 ms best, 110.48 ms median |
| stored page and topology memory at 1,002,252 triangles (compacted) | 44.6 MiB dynamic vs 59.7 MiB plain (0.75×) |

Memory is lower than a plain `Sculpt` of the same triangle count because 12-byte packed corner-table triangles and twins replace the fixed-topology 16-byte face array and full ring/spoke/adjacency tables (`SculptTopology.empty` is shared while dynamic mode is active).

### Dynamic topology limits

- Texture coordinates are dropped on entering dynamic topology and do not come back when leaving it (undoing the entry step restores them).
- Saving writes the compacted version 1 `.sculpt` file without dead slots; loading it back opens it as a plain triangle sculpt until dynamic topology is enabled again.
- Exact triangle-for-triangle symmetry applies to mirror-plane symmetry (`x`, `y`, `z`); radial symmetry and asymmetric inputs remesh without mirror-orbit pairing.
- `SculptTrim` requires a closed sculpt and a simple non-self-intersecting outline, and refuses cuts that would remove the entire surface. Untouched faces (including degenerate or coincident-position faces away from the cut, such as those produced when `sculptSymmetrize` projects unpaired asymmetric vertices) are left intact. If the sculpt crosses itself directly where the cutter passes and the arrangement cannot resolve it, trim refuses the cut with the approximate location and advises smoothing, voxel-remeshing, or moving the trim line.
- When `detail` is omitted on a dynamic sculpt, `SculptTrim` caps using `max(edgeLength, span / 256)`, where `edgeLength` is the sculpt's recorded mean edge length (which can be finer than coarse regions of a mixed-density sculpt).
- While dynamic topology is active, `vertexCount` and `faceCount` count live elements; `vertexSlotCount`, `faceSlotCount`, `isVertexAlive(_:)` and `isFaceAlive(_:)` inspect the underlying paged slots, which may contain dead slots until `disableDynamicTopology()`.
- On a multires sculpt, opt into the active-level conversion described below before changing topology.

## Named checkpoints and topology changes

In Studio choose **Multiresolution → Allow topology edit…**, check the active level and give a new checkpoint name. **Cancel conversion** disarms the next edit. Applying a remesh, subdivision, trim, form, dynamic-topology entry, detail flood or dynamic brush saves the entire original hierarchy and edits the active level as a plain sculpt. The operation and conversion form one undo step. Undo restores the levels. Redo returns to the edited surface. The backup remains available in **Checkpoints** across branches and after reopening. Use a new name for the next conversion.

For agent requests, include `topologyCheckpoint` with a fresh name on `sculptRemesh`, `sculptTrim`, `sculptForm`, `sculptDynamicTopology`, `sculptDetailFlood`, or `sculptStrokes` with dynamic detail or Simplify. The default still refuses a topology change on multires. Select the level with `multiresLevel` first. A failed edit or `previewOnly` leaves the hierarchy and the saved names alone.

The [topology example](../Examples/Models/SculptTopology.jsonl) edits a masked box at two levels, saves its remeshed branch and restores the hierarchy. For an existing clay sculpt, send this command to the agent.

```jsonl
{"op":"sculptRemesh","name":"clay","size":0.08,"topologyCheckpoint":"original levels"}
```

Save the scene and its sculpt files normally. To recover all levels in a new session, send `{"op":"sculptRestore","name":"clay","checkpoint":"original levels"}`. Save the edited plain version under another name first if you want both. `sculptInfo.checkpoints` lists saved names. The value is the session undo position, or -1 for a state outside that stack. `sculptUndo` and `sculptRedo` with `to` use the session mark when available and restore the saved snapshot otherwise. To discard a backup, use `sculptRemoveCheckpoint`. The snapshot also restores landmarks, stroke count and hidden groups. Empty visibility and absent checkpoints add no new fields to existing scenes.

To keep the changed topology, use [Recover detail](Multires.md#recovering-detail-after-a-topology-edit) in the plain sculpt's Multiresolution panel or preview `{"op":"multiresRecover","name":"clay","checkpoint":"original levels","levels":1,"previewOnly":true}`. Inspect missed projections and error in both directions. Omit `previewOnly` to apply in one undo step. The saved finest surface supplies the detail and compatible paint, masks and face groups. The current surface or a chosen polygon shape supplies the new cage.

Subdivision displacements depend on the original cage and tangent frames. Cutting faces, merging regions or splitting a vertex breaks that correspondence. Rebuilt levels approximate the saved surface. Restoring the checkpoint instead returns the original cage, active level, displacements, masks and groups exactly and replaces the new cuts. A modifier that requires a multires cage can prevent conversion. A failed dependency check leaves the scene unchanged.

Each named snapshot adds one existing binary sculpt or multires file as base64 data to the optional scene checkpoint table. The combined binary payload is limited to 256 MiB per sculpt and grows when more names are saved. Base64 increases the encoded size by about a third. Remove obsolete names when finished. Dynamic snapshots save the compact fixed-triangle surface, matching ordinary sculpt file saves. Re-enable dynamic topology to continue refining. The existing .sculpt codecs and unnamed undo logs are unchanged.

### Solid trees and selector masks in Studio

In **Form**, choose **Primitive**, enable **Solid tree**, then select an example or combine a shape with the tree using union, intersection or subtraction. Edit children in the text field or paste the node from an agent's `form`. The gizmo and position, rotation and scale settings place the entire tree. **Preview tree** evaluates the real combine. Cancel drops the preview. Applying the tree creates one undo step. For example, use this object to cut a bore through a box before adding it to a sculpt.

`{"kind":"subtract","children":[{"kind":"box","size":1},{"kind":"cylinder","radius":0.22,"height":1.5}]}`

Open **Mask → Polygon selection** to choose an example or paste a `PolySelector` such as `{"kind":"normal","direction":[0,1,0],"angle":0.8}`. Choose Replace, Add, Subtract or Multiply and optionally invert. Preview without committing, cancel, or apply once. Selection indices belong to the active level. The engine validates the selector and resolves it on that level's polygon surface. Recipes and selectors use the same fields and units as the agent. Studio edits the tree and selector drafts during the session, and saves the resulting surface and mask.

## Limits

- In fixed-topology mode the number of vertices and how they join never changes under a brush. Enable dynamic topology (`SculptDetail` / `sculptDynamicTopology`) for local refinement and coarsening under the brush.
- A voxel rebuild makes at most 1,048,576 quads, so a form on a sculpt of about a million faces needs a coarser `size` than its own.
- Plain subdivision builds one fixed surface. For an editable hierarchy, create a multires sculpt or use Convert to multires.
- `polyMesh()`, and so a shape that takes a sculpt as its `source`, stops at 2,097,152 triangles. Drawing a sculpt by name has no such limit.
- A sculpt is registered as one mesh with no detail levels.
- `restore` returns to the form the sculpt was created or last saved with (`keepForm()`), not to an arbitrary earlier state. Use undo for that.
- With `alpha.rotation` `travel`, the first dab of a stroke is stamped unturned.
- `flattenFacets` uses one bilateral face-normal filter pass (`sigma = 0.25`) per `count` iteration and clamps each vertex update to half the mean edge length so sharp creases stay intact without spiking; very soft spheres need several passes (`count: 5...20`) to sharpen into distinct facets.
- `cloth` is a local quasi-static XPBD brush (6 damped Jacobi iterations per dab, no cross-dab inertia or self-collision); it preserves rest lengths from the start of the stroke on fixed-topology sculpts and from the current dab under dynamic topology.
- Brushes move vertices and paint the mask and groups. They do not paint color; texture painting is a separate tool.
