# Sculpting

A sculpt is a dense surface that is shaped with brushes instead of edits: millions of vertices, each with a position and a mask, and a group number on every face. It is made from a shape, a mesh, a part of a model or another sculpt, optionally subdivided on the way, and it is saved with the scene as a named asset in a binary file of its own. An entity draws it by name like any mesh, and a shape can start from it.

This page describes the engine: the surface, the 22 brushes, filters, masks, face groups, storage and what it all costs. Everything here is one set of functions in `Sources/Meridian`. Studio's sculpt mode, described under [Studio](#studio), and the agent's operations call these same functions.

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
| `spacing` | 0.02...2 radii | 0.2 | distance between dabs |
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
| 1 to 0, ⇧1 to ⇧3 | draw, draw sharp, clay, clay strips, layer, inflate, blob, crease, smooth, flatten; fill, scrape, pinch |
| G, ⇧G, K, N, T, ⇧T, ⇧R | grab, elastic, snake hook, nudge, thumb, twist, restore |
| M, ⇧M | mask brush, face group brush |
| B, L, R | box mask, lasso mask, transform |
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
- **Brush.** Radius in meters, strength, falloff presets and a curve of nine points to draw your own, hardness, and how much the pen's pressure changes the radius and the strength through a power curve kept for each brush.
- **Stroke.** Method: free, dots (dabs a brush width or more apart), anchored (one dab sized by the drag), line (a straight stroke from press to release) or steady (the brush trails the pointer by a set distance). Spacing, autosmooth, and the options accumulate, front faces only, connected only, own face group only and hold borders.
- **Alpha.** A texture of the project as the brush tip, with its rotation mode and tiling.
- **Symmetry.** Mirror axes, a radial count about an axis, the pivot, and Make symmetric, which copies one half over the other.
- **Mask.** Clear, invert, blur, sharpen, grow, shrink, mask by cavity, by the direction the view faces or by the paint group, and Extract, which makes the masked part a new object with a shell of the thickness set.
- **Face groups.** The group the brush paints, making groups from parts, separate shells, creases or the mask, and a list with hide, mask and show-only for each group. Groups can be shown as overlay colours; hidden groups are neither drawn nor touched by any brush, filter or transform.
- **Filter.** Kind and strength. Dragging the strength shows the filter on the surface without storing it; letting go applies it as one step.
- **Transform.** Move, turn and scale the unmasked part about the center, the middle of what is unmasked, the origin or the last stroke. The transform tool draws handles for the same thing in the viewport, previewed while dragged.
- **Remesh.** A voxel size, proposed as a 150th of the sculpt's largest side, a preview of the cells it would make with a grid of cells drawn over the surface, and Remesh, which keeps the mask and face groups. Retopologise makes a quad cage of the wanted count as a new object beside the sculpt.
- **Reference pictures.** A picture pinned in front of, beside or above the object, with opacity and scale. It shows when the view looks along its side within 30 degrees.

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
| voxel remesh | `VoxelRemeshOptions` | the surfaces before and after |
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

### Limits in Studio

- The brush ring, the lasso's lens and the transform handles assume the object is scaled the same on every axis.
- Sculpt this from a model takes its surface and part numbers, not its materials.
- Sculpt steps share one budget of 1 GiB of pages in the undo history, counted from the pages each step replaced; past it the oldest steps are dropped.
- The pen's tilt is not read.

## Limits

- The number of vertices and how they join never changes under a brush. There is no dynamic topology and no remeshing; a part pulled far out of the surface, as `snakeHook` and `grab` can, has long faces until the sculpt is rebuilt from a denser source.
- Strokes do not multiply across subdivision levels. `subdivided` makes a new, denser sculpt; there is no stack of levels to step down again.
- `polyMesh()`, and so a shape that takes a sculpt as its `source`, stops at 2,097,152 triangles. Drawing a sculpt by name has no such limit.
- A sculpt is registered as one mesh with no detail levels.
- `restore` returns to the form the sculpt was created or last saved with (`keepForm()`), not to an arbitrary earlier state. Use undo for that.
- With `alpha.rotation` `travel`, the first dab of a stroke is stamped unturned.
- `flattenFacets`, a filter some sculpting programs have, is not here.
- Brushes move vertices and paint the mask and groups. They do not paint color; texture painting is a separate tool.
