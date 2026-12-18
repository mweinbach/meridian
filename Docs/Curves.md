# Curves, text and lofts

Three shape kinds build polygon shapes from splines.

- **`curve`** sweeps a section along splines (a tube, a square bar, any profile). It can also fill flat closed splines into faces with holes, then extrude and bevel them.
- **`loft`** skins a surface through two or more sections, or builds a NURBS patch.
- **`text`** lays out a string in a font with its kerning, then fills, extrudes and bevels the glyphs, flat or along a path.

Each result is an ordinary polygon shape. A modifier stack (`edits`, see [PolygonModeling.md](PolygonModeling.md)) continues from it, and rendering, physics and export treat it like any other shape. The saved scene holds the recipe, not the mesh, so a reload rebuilds the same vertices.

An agent and a person use the same tools. The agent op `curveEdit` and Studio's curve edit mode both call `Game.editCurve`. `importSVG` reads drawings and `fontInfo` reads fonts.

The examples are agent operations; run them with `meridian call`, a JSONL script or the MCP tools. The repository test `CurvesDocTests` runs every block in this file. The text block needs macOS, because it copies an installed font; elsewhere the test skips its lines.

## A wrought-iron scroll

```jsonl
{"op":"shape","name":"scroll","kind":"curve","curve":{"splines":[{"points":[{"position":[-0.53,0.0,0],"radius":0.5},{"position":[-0.45,0.137,0],"radius":0.63},{"position":[-0.257,0.0,0],"radius":0.75},{"position":[-0.45,-0.25,0],"radius":0.85},{"position":[-0.757,0.0,0],"radius":0.93},{"position":[-0.45,0.363,0],"radius":0.98},{"position":[-0.03,0.0,0],"radius":1.0},{"position":[0.45,-0.363,0],"radius":0.98},{"position":[0.757,0.0,0],"radius":0.93},{"position":[0.45,0.25,0],"radius":0.85},{"position":[0.257,0.0,0],"radius":0.75},{"position":[0.45,-0.137,0],"radius":0.63},{"position":[0.53,0.0,0],"radius":0.5}]}],"bevel":{"radius":0.02,"sides":4},"resolution":{"error":0.0005}}}
{"op":"curveEdit","name":"scroll","action":"tilt","point":6,"value":0.785}
{"op":"curveEdit","name":"scroll","action":"radius","point":0,"value":0.3}
{"op":"put","name":"Scroll","mesh":"scroll","position":[0,1,0]}
{"op":"shapeTopology","name":"scroll"}
```

Thirteen Bézier points with auto handles trace two spirals that meet in the middle. A four-point circle drawn with auto handles is round to within 0.03%, so a quarter turn per point is enough. The section is a square: a round bevel with four sides and a 2 cm radius, so 2.8 cm across the flats at point radius 1. Each point's radius scales the section, so the bar is thickest where the spirals meet and thins to half into each eye. The first edit turns the middle point's section 45° about the curve; the twist spreads to the neighbouring points. The second thins the start further. Resolution is set by error: the curve is cut wherever a straight piece would stray more than 0.5 mm. `shapeTopology` reports one closed shell with Euler characteristic 2, 766 faces, 1.56 m wide.

## A bottle and a canopy

```jsonl
{"op":"shape","name":"bottle","kind":"loft","loft":{"sections":[{"points":[[0.3,0,0],[0,0,-0.3],[-0.3,0,0],[0,0,0.3]],"closed":true},{"points":[[0.32,0.04,0],[0,0.04,-0.32],[-0.32,0.04,0],[0,0.04,0.32]],"closed":true},{"points":[[0.32,0.6,0],[0,0.6,-0.32],[-0.32,0.6,0],[0,0.6,0.32]],"closed":true},{"points":[[0.25,0.8,0],[0,0.8,-0.25],[-0.25,0.8,0],[0,0.8,0.25]],"closed":true},{"points":[[0.11,0.98,0],[0,0.98,-0.11],[-0.11,0.98,0],[0,0.98,0.11]],"closed":true},{"points":[[0.095,1.2,0],[0,1.2,-0.095],[-0.095,1.2,0],[0,1.2,0.095]],"closed":true},{"points":[[0.11,1.24,0],[0,1.24,-0.11],[-0.11,1.24,0],[0,1.24,0.11]],"closed":true},{"points":[[0.1,1.28,0],[0,1.28,-0.1],[-0.1,1.28,0],[0,1.28,0.1]],"closed":true}],"points":48,"steps":10}}
{"op":"put","name":"Bottle","mesh":"bottle","position":[1.5,0,0]}
{"op":"shapeTopology","name":"bottle"}
{"op":"shape","name":"canopy","kind":"loft","loft":{"patch":{"points":[[[0,0,0],[1,0,0],[2,0,0]],[[0,0,1],[1,1.2,1],[2,0,1]],[[0,0,2],[1,0,2],[2,0,2]]],"order":[3,3],"resolution":[8,8]}}}
{"op":"shapeTopology","name":"canopy"}
```

Eight circular sections stand along +Y: the base, the body, the shoulder, the neck and the lip. Each is resampled to 48 points spaced by arc length, starting where the section starts. Between each pair of sections, 10 rings follow a Catmull-Rom curve through the matching points, so the shoulder flows into the neck. Both ends are capped. The result is one closed shell of 3,698 faces.

The smooth curve swings a little past the sections it passes through. Here the heel dips 13 mm below the base ring. Put sections closer together where the outline must hold, or set `"smooth":false` for straight runs.

The canopy is a 3 × 3 control grid of order 3 in both directions, a single quadratic patch. Its middle point pulls the surface up to 0.3 m. At 8 × 8 faces per span it is an open sheet of 64 quads.

## A logo from SVG

```jsonl
{"op":"importSVG","name":"logo","svg":"<svg viewBox='0 0 300 120'><path fill-rule='evenodd' d='M10 10H110V110H10Z M60 30A30 30 0 1 0 60 90A30 30 0 1 0 60 30Z'/><polygon points='200,10 214,45 250,45 221,67 232,102 200,80 168,102 179,67 150,45 186,45'/><text x='0' y='0'>Logo</text></svg>","size":1.5,"depth":0.08,"bevel":{"width":0.006,"segments":3}}
{"op":"shapeTopology","name":"logo"}
```

The drawing holds a square with a round hole, cut by the even-odd rule, and a star. It is fitted to 1.5 m across, centered, turned y-up and extruded 8 cm along +Z with a 6 mm round bevel. The report lists what was not drawn: one `text` element. The result is two closed shells, 1.5 m by 0.625 m. The square with its hole has Euler characteristic 0 and the star 2, which makes 2 in total.

## Type

```jsonl
{"op":"fontInfo","systemFont":"Arial","sample":"AVTy"}
{"op":"shape","name":"sign","kind":"text","text":{"string":"Curves\n& Type","systemFont":"Georgia","size":0.4,"lineSpacing":0.9,"alignment":"center","depth":0.08,"bevel":{"width":0.004,"segments":3}}}
{"op":"shapeTopology","name":"sign"}
{"op":"shape","name":"arch","kind":"text","text":{"string":"MERIDIAN","systemFont":"Georgia","size":0.25,"tracking":0.1,"alignment":"center","depth":0.03,"path":{"points":[[-1,0,0],[0,0.6,0],[1,0,0]]}}}
{"op":"shapeTopology","name":"arch"}
```

`fontInfo` reports Arial's 2048 units per em, its advances, and its kerning: A followed by V moves 152 units closer. It also reports that the licence lets its outlines be copied. The sign sets two centered lines of Georgia 0.4 m tall, extruded 8 cm with a 4 mm bevel. The scene copies the outlines of the eleven characters it uses (space included), with their advances and kerning, into the saved shape, so the scene builds on machines without Georgia. The result is 11 letter shells with 5 holes: e, the two counters of &, p and e. The arch spaces eight capitals 0.1 em apart along a curve; each letter stands upright on the curve, centered at its middle.

## Splines

A spline is a list of points, open or closed. Positions and handle offsets are metres, within ±1,000,000.

| Field | Values | Meaning |
|---|---|---|
| `kind` | `bezier` (default), `nurbs`, `poly` | Bézier curves through the points, a NURBS curve controlled by them, or straight lines |
| `points` | 2...16384 (3 when closed) | `[x,y,z]` (or `[x,y]`) or `{position, in, out, handle, radius, tilt, weight}` |
| `closed` | bool, default false | joins the last point back to the first; do not repeat the first point |
| `order` | 2...6, default 4 | NURBS only: degree plus one, at most the point count |
| `knots` | `clamped` (default), `uniform` | NURBS only; a clamped curve starts and ends on its end points, a closed one is always uniform |

Point fields:

| Field | Values | Meaning |
|---|---|---|
| `in`, `out` | `[x,y,z]` | Bézier handle offsets from the point |
| `handle` | `auto`, `vector`, `aligned`, `free` | auto computes smooth handles (span / 2.5614 long, as Blender does); vector points them a third of the way to each neighbour; aligned keeps `in` opposite `out`; free keeps both. Without handles a point is auto; with handles and no kind it is free |
| `radius` | 0...1,000,000, default 1 | scales the bevel section here |
| `tilt` | ±1000 radians, default 0 | turns the section about the curve here |
| `weight` | 0.0001...10,000, default 1 | NURBS only: pulls the curve toward the point |

A shape holds at most 4,096 splines and 262,144 points in all. Two neighbouring points cannot share a position.

`resolution` sets how finely a spline is cut into straight pieces: an integer 1...256 for pieces per span (default 12), or `{"error": metres}` with a value in 0.000001...1000. With an error, each span gets just enough pieces that none strays further than that from the curve.

The engine API on `Spline` also offers:

- reading: `point(at:)`, `tangent(at:)`, `samples(_:)`, `arcLength`, `parameter(atDistance:)`, `resampled(count:)` and `resampled(spacing:)`, `nearest(to:)`
- editing: `reversed`, `inserting(at:)`, `removing(_:)`, `splitting(at:)`, `joined(_:)`, `closing()`, `opening()`, `filleting(at:radius:)` and `offset(by:tolerance:)`

Span k runs from parameter k to k + 1.

## Curve shapes

`"kind":"curve"` with a `curve` field `{splines, resolution, bevel, fill}`. It needs a bevel, a fill, or both.

`bevel` sweeps one section along every spline. Give exactly one of:

| Field | Values | Meaning |
|---|---|---|
| `radius` | 0.000001...1,000,000 m | a round section; `sides` 3...256, default 16 |
| `profile` | as a sweep's profile | `[[x,y],...]` corners in metres, or a generated outline such as `{"sides":6,"radius":0.03}` |
| `curve` | a spline | any section, open or closed, drawn in the XY plane in metres and cut at the shape's resolution |

`caps` (default true) closes the ends of open splines when the section is closed. The section's frame follows the curve without twisting, then turns by each point's tilt, and scales by its radius. A closed spline spreads any twist it gains on the way round evenly along its length, so the seam matches.

`fill` turns the closed splines into faces:

| Field | Values | Meaning |
|---|---|---|
| `rule` | `nonzero` (default), `evenOdd` | which regions count as inside where outlines nest or overlap |
| `depth` | 0...1,000,000 m, default 0 | extrusion along the plane's normal, centered on it; 0 leaves a one-sided sheet facing +Z |
| `bevel` | `{width, depth, segments, round}` | rounds (default) or cuts the extruded edges; `width` reaches in from the outline, `depth` (default `width`) along the extrusion, `segments` 1...32 (default 4 round, 1 straight); needs `depth` at least twice the bevel depth |
| `caps` | `ngons` (default), `triangles` | convex n-gons around holes and one n-gon for a face without holes, or all triangles |

All closed splines of a fill must lie flat at one height in the XY plane. Under nonzero a hole must wind the other way from its outline. Under even-odd any nested loop is a hole. Separate islands become separate shells. A bevel that would make an outline cross itself, close a gap or push a hole out of its outline is refused, and the error names the widest that fits.

## Lofts

`"kind":"loft"` with a `loft` field. Give `sections`, or a `patch`, not both.

| Field | Values | Meaning |
|---|---|---|
| `sections` | 2...256 splines | all closed or all open; any point counts and kinds |
| `points` | 3...4096 | points per ring; default the most any section needs at the resolution |
| `steps` | 0...256, default 8 | rings added between neighbouring sections |
| `smooth` | bool, default true | Catmull-Rom through the sections, or straight between them |
| `caps` | bool or `[start, end]`, default true | closes closed sections' ends with n-gons |
| `rail` | an open spline | carries the sections along it: each section's own XY plane stands across the rail at its place |
| `at` | rising values in 0...1, one per section | where each section sits along the rail; default evenly by length |
| `resolution` | as for splines | how finely sections and rail are read |

Each section is resampled evenly by arc length. A closed section is then turned, and reversed if it runs the other way, so that its points lie nearest the section before; the surface does not twist even when sections start at different places.

A `patch` is a NURBS surface:

| Field | Values | Meaning |
|---|---|---|
| `points` | 2...1024 rows of 2...1024 `[x,y,z]` | the control grid, every row as long; rows run along v, columns along u |
| `weights` | same shape as `points`, 0.0001...10,000 | optional |
| `order` | `[u, v]`, each 2...6 and at most that count | default `[4, 4]` |
| `knots` | `[u, v]` of `clamped` / `uniform` | default clamped |
| `closed` | `[u, v]` bools | wraps a direction |
| `resolution` | `[u, v]`, 1...64 per span | default `[8, 8]` |

## Text

`"kind":"text"` with a `text` field.

| Field | Values | Meaning |
|---|---|---|
| `string` | 1...100,000 characters | `\n` breaks a line; a tab is four spaces |
| `font` | font asset key | a TrueType or OpenType file added with `{"op":"asset","kind":"font",...}` |
| `face` | 0...255, default 0 | the font within a collection (.ttc) |
| `systemFont` | an installed font's name | macOS: the outlines it uses are copied into the shape; give this or `font` |
| `size` | 0.0001...1,000,000 m, default 1 | the em size |
| `lineSpacing` | 0.1...10, default 1 | times the font's line height (ascender − descender + line gap) |
| `tracking` | −1...10 em, default 0 | extra space after each character |
| `kerning` | bool, default true | the font's pair kerning |
| `alignment` | `left` (default), `center`, `right`, `justify` | lines about x = 0; justify stretches the spaces of wrapped lines |
| `width` | 0.0001...1,000,000 m | wrap lines at spaces to this width |
| `depth`, `bevel`, `caps` | as for a fill | extrusion and bevel of the glyphs |
| `path` | a spline, 2 or more points | sets the text along it, baseline on the curve, each letter upright to it; alignment picks the start, middle or end |
| `resolution` | `{"error": metres}` | how closely glyph curves are followed; default 1/1000 em |

The first line's baseline is at y = 0, and later lines go down.

A missing glyph is an error that names the character and its code point. A font with no space glyph uses a quarter em.

## Fonts

The engine reads fonts in portable Swift on every platform:

- TrueType `glyf` outlines with composite glyphs
- CFF and CFF2 outlines (CFF2 at its default instance)
- character maps in formats 4 and 12
- advances from `hmtx`
- kerning from `GPOS` pair adjustments (formats 1 and 2, extension lookups included), falling back to the `kern` table

A font file in a project becomes an asset of kind `font` (`.ttf`, `.otf`, `.ttc`). A text shape names it in `font`, depends on it, and rebuilds when the asset changes.

On macOS `systemFont` picks an installed font by name, through CoreText. The first build copies the glyphs the string uses, their advances, the font's metrics and the kerning pairs among them into the shape's `glyphs` field, so the saved scene builds anywhere without the font. Changing the string copies again. Embedding bits in the font's OS/2 table are respected: a font with restricted licence embedding (fsType 0x2 without 0x4 or 0x8), or bitmap-only embedding (0x200), is refused with a message saying so. Use a font file you may use as an asset instead. No font ships with the engine.

`fontInfo` takes `path`, `font` or `systemFont`, with optional `face` and `sample` characters. It reports:

- family and PostScript name
- units per em, ascender, descender and line gap
- glyph count
- advances and kerning for the sample, and any sample characters missing
- the fsType value, and whether outlines may be copied (with the reason when not)

## SVG import

`importSVG` takes `path` (an .svg in the workspace or project) or `svg` (the text), and makes a curve shape `name`. It reads:

- `path` with the full path grammar, arcs included
- `rect` (rounded with `rx`/`ry`), `circle`, `ellipse`, `line`, `polyline` and `polygon`
- groups and nested `svg` elements
- the `transform` functions matrix, translate, scale, rotate, skewX and skewY
- `style` attributes and presentation attributes, inherited down the tree
- `display:none` and `visibility:hidden`
- lengths in px, pt, pc, mm, cm and in
- `fill`, `fill-rule`, `fill-opacity`, `stroke` and `stroke-width`

`defs`, `symbol`, `clipPath`, `mask` and similar containers are skipped.

Filled shapes become one filled curve. Each shape keeps its own fill rule, so holes cut by even-odd stay holes. Overlapping shapes are painted as their union, whatever colour each fill is. A drawing with no fills becomes tubes along its strokes, each point's radius half the stroke width, times `radius` (default 1).

| Field | Values | Meaning |
|---|---|---|
| `size` | 0.000001...1,000,000 m | fits the drawing's larger side to this |
| `scale` | 0.000000001...1,000,000, default 0.001 | metres per SVG unit when `size` is not given |
| `center` | bool, default true | moves the drawing's middle to the origin |
| `depth`, `bevel`, `caps` | as for a fill | for filled drawings |
| `radius` | multiple of half the stroke width | for stroked drawings |
| `resolution` | as for splines | |

The drawing lies in the XY plane facing +Z with y turned up. The report gives the spline and point counts, whether it filled, the bounds in metres, and `skipped`, a count of what drew nothing: text, images, stroke-only shapes in a filled drawing.

## Editing curves

`curveEdit` changes the splines of a shape and rebuilds it as one step. If the change is invalid, or the shape fails to build, nothing changes and the error says why. `target` picks which splines:

- `splines`: a curve's own splines (the default for curves)
- `bevel`: a curve's custom section
- `path`: a text's path (the default for text)
- `sections`: a loft's sections (the default for lofts)
- `rail`: a loft's rail

A point is chosen by `spline` and `point` indices, or by `near`, a position in the shape's coordinates. Actions:

| Action | Fields | Effect |
|---|---|---|
| `add` | `position`, `point` 0 to prepend | a point at the end (or start) |
| `insert` | `t` or `near` | splits a span there without changing the curve's shape |
| `move` | `position` or `by` | |
| `remove` | | refits the neighbouring handles to keep the shape close |
| `handle` | `kind`, or `side` (`in`/`out`) with `offset` | |
| `radius`, `tilt`, `weight` | `value` | |
| `close`, `open`, `reverse` | | open drops the closing span |
| `split` | `point` | cuts an open spline in two there, or opens a closed one there |
| `join` | `other` | joins two open splines at their nearest ends |
| `fillet` | `point`, `value` | rounds a corner with an arc of that radius |
| `offset` | `value` | moves the spline `value` metres to its left in the XY plane; negative values move it right |
| `addSpline` | `points`, `closed`, `type` | |
| `removeSpline` | `spline` | |

In Studio, select a curve, text or loft object and press **Edit curves** in the inspector. The viewport draws every spline, its points, and the selected point's handles. Each of these actions is one undo step:

- **Move tool:** drag a point or a handle on the plane facing the camera.
- **Add tool:** click on the curve to insert a point there, or elsewhere to extend the selected spline from its nearer end.
- **Radius and Tilt tools:** drag a point sideways.
- **Delete:** removes the selected point.
- **C:** closes or opens its spline.
- **V:** steps through the handle kinds.
- **Esc:** leaves the mode.

The side panel has the same edits as buttons, plus number fields for a point's position, radius, tilt and weight. The inspector edits a text's string and settings live. The New menu offers curve, text and loft starters.

## How it works

**Evaluation.** Bézier spans are evaluated directly. NURBS use de Boor's algorithm on homogeneous points, carrying radius and tilt as extra coordinates so they blend with the same weights. Arc length uses five-point Gauss-Legendre quadrature on 32 steps per span. Positions at a given length come from that table, refined by Newton steps. `nearest` scans 24 samples per span, then runs a golden-section search around the best.

**Sweeps.** Frames along a curve use the double-reflection rotation-minimising method of Wang, Jüttler, Zheng and Liu (2008). A closed curve spreads its leftover turn evenly by distance. Each ring is the section placed in the frame, turned by tilt and scaled by radius. Corners of the section, and points of the curve with vector handles or poly corners, are marked as sharp edges, so they shade crisp. An open spline with a closed section gets flat caps.

**Fills.** Closed splines are flattened into loops at the resolution. Where loops cross, the crossings become vertices. The planar arrangement is then classified by winding number under the fill rule, and each outline collects its holes. Each area is triangulated by ear clipping after holes are bridged to the outline, improved by Delaunay edge flips, and merged into convex n-gons (Hertel-Mehlhorn) unless triangles were asked for. Extrusion adds the back cap, the walls and the bevel rings. Each ring is the outline moved inward, as a straight skeleton would move it, and adjacent rings are joined by quads.

**Lofts.** Sections are resampled evenly by arc length to a common point count. Each closed section takes the rotation and direction that bring its points nearest the previous section's. Rings between them follow Catmull-Rom curves through matching points, or straight lines. Along a rail, frames come from the same rotation-minimising method.

**Text.** Glyph outlines become quadratic or cubic steps. They are flattened adaptively and resolved with the nonzero rule, as fonts are drawn. Layout applies advances, kerning and tracking, breaks lines greedily at spaces to the width, and aligns them. Text on a path places each glyph's middle at its distance along the curve, upright in the curve's frame.

**SVG.** A small XML reader walks the elements with inherited style and a transform stack. Basic shapes become paths and arcs become cubics. Each filled contour is wound so its painted side is on its left, by testing points just off its longest edge against its own shape's fill rule. A nonzero fill over all the contours is then exactly the union of what the drawing paints.

## Measured costs

Release build on an Apple M5 Ultra (36 cores), single-threaded, best of five runs:

| Work | Time | Output |
|---|---|---|
| Read Georgia's tables | 0.05 ms | |
| Read all 1,134 Georgia outlines (TrueType) | 2.8 ms | |
| Read all 3,302 STIX outlines (CFF) | 5.5 ms | |
| Copy Georgia's glyphs for "Meridian" from the installed font | 1.0 ms | |
| "Meridian", Georgia, flat faces | 2.7 ms | |
| "Meridian", Georgia, extruded with a 3-row bevel | 8.2 ms | 6,021 faces |
| 990-character paragraph wrapped at 4 m, extruded and bevelled | 578 ms | 281,204 faces |
| 1,600 glyphs of the test font, extruded and bevelled | 380 ms | 193,600 faces |
| 1,000-point spline: arc length | 0.68 ms | |
| 1,000-point spline: 12,000 samples | 0.15 ms | |
| 1,000-point spline: resample to 5,000 points | 1.1 ms | |
| 1,000-point spline swept with a 12-sided tube | 91 ms | 143,858 faces |
| 400 six-point splines swept with 12 sides | 205 ms | 288,800 faces |
| Read the gear-and-star logo SVG | 0.27 ms | |
| Extrude and bevel that logo | 10 ms | 5,986 faces |
| Bottle loft, 8 sections, 48 points, 10 steps | 1.3 ms | 3,698 faces |

## Limits

- Fills, text and SVG drawings are flat: a fill's splines must share one plane parallel to XY. Text along a path bends the line of letters, not the letters.
- Smooth lofts swing slightly past their sections, as any interpolating curve does.
- A nested `svg` element is read as a group; its own viewBox and size are not applied.
- SVG import reads geometry, not appearance: colours, gradients, strokes on filled drawings, clip paths, masks, `use` references, CSS selectors in `<style>`, text and images are not drawn; text and images are counted in `skipped`. Shapes of any colour are united, so a white shape over a black one is painted, not cut out.
- Variable fonts read at their default instance. Hinting, ligatures, contextual alternates, mark positioning, right-to-left and vertical layout are not applied. Kerning is the font's pair kerning only.
- Installed fonts are reachable by name on macOS only. On other platforms use a font asset, or a scene whose glyphs were already copied.
- A bevel wider than the thinnest part of an outline is refused rather than letting it overlap. The error gives the widest that fits.

## Swift API

```swift
var recipe = ShapeRecipe(kind: "curve")
recipe.curve = CurveShape(splines: [Spline(points: [SplinePoint(V3(0, 0, 0)), SplinePoint(V3(1, 0.5, 0))])],
                          bevel: CurveBevel(radius: 0.05))
try game.modelShape(recipe, as: "rod")
try game.editCurve("rod", SplineEdit(.add, position: V3(2, 0, 0)), target: nil)

let drawing = try SVGImport(size: 2).read(svgText)
let font = try FontFile(data: fontData)
let text = TextShape(string: "Hello", font: "serif", size: 0.3, depth: 0.05, bevel: PlanarBevel(width: 0.003))
```
