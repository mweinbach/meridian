# Surface painting

Surface painting builds a material texture set for one mesh from a stack of
layers. Paint layers hold brush strokes. Fill layers lay constant values, a
registered texture set or a texture graph over the whole surface. Group layers
blend their children as one. Every layer writes some of six channels: color,
roughness, metallic, height, emission and occlusion. It has its own opacity and
blend modes, and can have a mask that is painted, generated from the shape of
the surface, or both.

Brushes work in 3D. A dab reaches every texel whose point on the surface lies
within the brush radius in object space, on whichever UV chart that texel
belongs to. A stroke therefore crosses UV seams without a visible line, and
never reaches a surface that faces away, such as the far side of a thin wall.
Strokes are saved as object-space samples, so a document replays to the same
bytes and follows the mesh when the mesh changes.

`flattenPaint` writes the texture set: sRGB color, a tangent normal map (painted
height turned into detail and laid over the mesh's own normal map), occlusion /
roughness / metal, and, when used, 16-bit height and emission. The maps
register as `<name>/color`, `/normal`, `/orm`, `/height` and `/emission`. Like
any texture set made by `generateTexture`, the set is then a material for `put`.

Agents use four operations: `paintSurface`, `paintStrokes`, `paintInfo` and
`flattenPaint`. Studio has no paint mode yet; the engine calls it would use are
the same ones these operations make.

## A worked example

The commands below model a crate with a recessed panel on every side, then lay
four layers over it:

- wood grain projected from three sides,
- dirt in the corners, from occlusion and cavity broken up by noise,
- worn edges, from curvature broken up by noise,
- a hand-painted red stripe on the front panel, mirrored across x.

The fifth command erases the wear mask on part of the top panel. Then the
example lists the stack, writes the maps and puts the crate in the scene.

```jsonl
{"op":"generateForm","name":"Crate","form":{"kind":"subtract","blend":0.008,"children":[{"kind":"box","size":[1,1,1],"round":0.03},{"kind":"box","size":[0.74,0.74,0.08],"position":[0,0,0.5]},{"kind":"box","size":[0.74,0.74,0.08],"position":[0,0,-0.5]},{"kind":"box","size":[0.08,0.74,0.74],"position":[0.5,0,0]},{"kind":"box","size":[0.08,0.74,0.74],"position":[-0.5,0,0]},{"kind":"box","size":[0.74,0.08,0.74],"position":[0,0.5,0]},{"kind":"box","size":[0.74,0.08,0.74],"position":[0,-0.5,0]}]},"resolution":48,"unwrap":true}
{"op":"paintSurface","name":"CrateWear","source":"Crate","width":512,"heightScale":0.004,"base":{"color":"#6b4a2b","roughness":0.7},"layers":[{"name":"grain","kind":"fill","fill":{"projection":"box","scale":2,"graph":{"size":256,"seed":5,"nodes":{"lines":{"kind":"rings","count":12,"stretch":10,"distortion":0.5},"wood":{"kind":"ramp","input":"lines","stops":[[0,"#5a3820"],[1,"#a87648"]]}},"outputs":{"color":"wood","height":"lines"}}}},{"name":"dirt","kind":"fill","channels":["color","roughness","occlusion"],"opacity":0.9,"fill":{"values":{"color":"#1e160f","roughness":0.95,"occlusion":0.4}},"mask":{"base":0,"generators":[{"kind":"occlusion","radius":0.25,"rays":32,"combine":"add","levels":[0.08,0.55]},{"kind":"cavity","radius":0.05,"combine":"add","levels":[0,0.4]},{"kind":"noise","scale":7,"seed":4,"levels":[0.2,0.7]}]}},{"name":"wear","kind":"fill","channels":["color","roughness"],"fill":{"values":{"color":"#c4a27a","roughness":0.45}},"mask":{"generators":[{"kind":"curvature","radius":0.035,"levels":[0.25,0.7]},{"kind":"noise","scale":18,"seed":2,"levels":[0.35,0.65]}]}},{"name":"marks","kind":"paint"}]}
{"op":"paintStrokes","name":"CrateWear","layer":"marks","strokes":[{"path":{"points":[[0.05,0.2,0.47],[0.3,0.2,0.47]]},"brush":{"radius":0.04,"strength":1,"hardness":0.6,"symmetry":{"mirror":["x"]}},"values":{"color":"#a01c12","roughness":0.5,"height":-0.3}}]}
{"op":"paintInfo","name":"CrateWear"}
{"op":"paintStrokes","name":"CrateWear","layer":"wear","mask":true,"strokes":[{"path":{"points":[[-0.3,0.47,-0.3],[0.3,0.47,0.3]]},"brush":{"radius":0.1,"strength":1},"tool":"erase"}]}
{"op":"flattenPaint","name":"CrateWear"}
{"op":"put","name":"Crate","mesh":"Crate","material":"CrateWear","position":[0,0.5,0]}
```

What the results say:

- `paintSurface` reports the stack and the number of texels the mesh covers.
  The crate covers 141,257 texels, about 54% of the 512 by 512 atlas.
- The first `paintStrokes` reports one stroke added and every 64-texel tile it
  changed: tiles on both halves of the front panel, since the mirror copy is
  laid in the same pass.
- `paintInfo` shows each layer's mask as text, `"multiply curvature, multiply noise"`
  for wear, and the one stroke on `marks`.
- `flattenPaint` writes `color.png`, `normal.png`, `orm.png` and `height.png`
  into `@textures/CrateWear/`, along with `paint.json` and `paint.cache`. It
  registers four keys. No layer writes emission, so there is no emission map.

The same recipe at 2048 by 2048 with a 128-cell crate gave the proof pictures
for this feature. Wood boards come from a planks graph. Dirt gathers in the
recess corners and along the inner panel edges. Every convex edge and rim is
worn, with no hand painting.

## Operations

### paintSurface

Makes a document, or opens one and edits its layers. Edits apply in the order
`remove`, `replace`, `add`, `move`. The edited document is checked in full
before anything is painted or written, so a failed call changes nothing.

| Field | Range | Meaning |
| --- | --- | --- |
| `name` | 1...128 letters, digits, spaces, dots, dashes, underscores | Document and texture set name. Files live in `@textures/<name>/`. |
| `source` | mesh, model or shape key | Needed to make a document, fixed afterwards. UVs must lie in 0...1. |
| `part` | 0...4095 | One part of a model. Omit to paint every part, which must then share one UV layout without overlap. Fixed. |
| `width`, `height` | 256...8192 | Atlas size in texels. Default 2048, height defaults to width. Fixed. |
| `heightScale` | 0.000001...10 m | Metres of relief at painted height 1. Default 0.01. |
| `normalMap` | texture key | The mesh's own tangent normal map. Painted relief is laid over it. |
| `base` | values | Channel values under every layer. |
| `layers` | at most 64 | The whole stack, bottom first. Replaces every layer. |
| `remove` | layer names | Layers to take out, with their children. |
| `replace` | layers | Each takes the place of the layer with its name. Strokes, stored pixels, mask strokes and children are kept when the new layer leaves them out. |
| `add`, `group` | layers, group name | Layers to add on top, or on top inside `group`. |
| `move` | `{layer, index, group}` | Put a layer at an index among the top level or a group's children, 0 at the bottom. |
| `previewOnly` | bool | Check and report without painting or writing. |

### paintStrokes

| Field | Range | Meaning |
| --- | --- | --- |
| `name` | document | |
| `layer` | layer name | A paint layer, or with `mask` any layer. |
| `mask` | bool | Paint the layer's mask: `paint` sets coverage to the stroke's `mask` value, `erase` clears it. |
| `strokes` | array | Each is a stroke (below) with a `path`. |
| `preview` | `{yaw, pitch, zoom, target, width, height}` | The `previewAsset` picture that pixel paths were read from, when a path gives no `view`. Framed on the whole source, as `previewAsset` frames it. |
| `previewOnly` | bool | Lay the paths on the surface and report strokes and samples, without painting or writing. |

A path is `{points}` in object space, each moved to the nearest point of the
surface, or `{pixels, view}` read from a picture, each cast through that picture
onto the surface. `pressure` gives one value per point and `curved` passes
through the points along a smooth curve. A pixel path that leaves the object
splits into separate strokes. Samples are laid every quarter of the brush
radius.

### paintInfo

Lists the stack as a tree: kind, channels, opacity, blends, visibility, a
one-line description of the fill and the mask, the stroke count and stored
pixels. Also lists which map files exist. It only reads.

### flattenPaint

| Field | Meaning |
| --- | --- |
| `name` | Document. |
| `layers` | Paint layers, or masked layers, whose strokes become stored pixels in `layers/<name>.tiles`. The maps do not change. |
| `previewOnly` | Report the files and keys without writing or registering. |

It writes the maps, the replay cache and the document, then registers the maps.
A key that another path already owns is refused before anything is written.

All four work inside a worker draft. A draft that paints and flattens a new
document merges `paint.json`, `paint.cache`, the stored layer tiles and the
maps together.

## The document

### Values

| Field | Range | Meaning |
| --- | --- | --- |
| `color`, `emission` | `"#rrggbb"` sRGB, or linear `[r, g, b]` in 0...1 (emission 0...64) | Kept linear. |
| `roughness`, `metallic`, `occlusion` | 0...1 | |
| `height` | -1...1 | Neutral 0. `heightScale` metres at 1. |

### Layers

| Field | Range | Meaning |
| --- | --- | --- |
| `name` | 1...64 letters, digits, spaces, dots, dashes, underscores | Unique in the document. |
| `kind` | `paint`, `fill`, `group` | |
| `channels` | each channel at most once | What the layer writes. Default: a paint layer writes what its strokes name, a fill what its source gives, a group everything. |
| `opacity` | 0...1 | Default 1. |
| `blend` | `normal`, `multiply`, `add`, `subtract`, `screen`, `overlay`, `max`, `min` | For every channel. A group's blend must be `normal`. |
| `channelBlend` | channel to blend | Overrides `blend` for single channels. |
| `visible` | bool | Default true. |
| `mask` | mask | Where the layer shows. |
| `strokes`, `pixels` | paint layers | Saved strokes, and stored pixels under them. |
| `fill` | fill layers | |
| `layers` | groups | Children, bottom first. Groups nest at most 8 deep. |

A document holds at most 64 layers and 100,000 strokes; flatten layers to go
past that.

### Fills

| Field | Range | Meaning |
| --- | --- | --- |
| `values` | values | Constant values. With a material or a graph, they replace the channels they name. |
| `material` | texture set name | Reads `<material>/color`, `/orm`, `/height` and `/emission`. |
| `graph` | `{nodes, outputs, size, seed}` | A texture graph as `generateTexture` takes it. `size` 64...4096, default 512. Height outputs read 0.5 as neutral. |
| `projection` | `uv`, `box`, `plane` | Default `uv`. |
| `scale` | 0.0001...10000 | Repeats per UV unit for `uv`, per metre for `box` and `plane`. |
| `rotation`, `offset` | radians, UV units | |
| `axis` | nonzero direction | The direction a `plane` projection looks along. Default [0, 0, 1]. |
| `sharpness` | 1...64 | How quickly `box` projection turns from one side to the next. Default 8. |

### Masks

| Field | Range | Meaning |
| --- | --- | --- |
| `base` | 0...1 | Starting value before the generators. Default 1. |
| `generators` | at most 16 | Each folds into the mask in order. |
| `strokes`, `pixels` | | Painted values laid over the generated ones. Erasing a painted stroke shows the generated value again. |

| Generator field | Range | Meaning |
| --- | --- | --- |
| `kind` | `curvature`, `cavity`, `occlusion`, `facing`, `height`, `noise`, `part`, `map` | |
| `radius` | 0.000001...1000000 m | Curvature and cavity: how wide an edge reads, default 1% of the surface size. Occlusion: how far rays look, default 10%. |
| `rays` | 4...256 | Occlusion rays per texel. Default 32. |
| `direction` | nonzero | Facing and height. Default [0, 1, 0]. |
| `scale`, `octaves`, `seed` | 0.001...100000 per m, 1...8 | Noise features per metre, default 10 and 4 octaves. |
| `part` | 0...4095 | 1 on that model part. |
| `map`, `channel` | texture key, `r` `g` `b` `a` | A registered texture read by the UVs. |
| `levels` | two different numbers in -16...16 | Input range stretched to 0...1. Low above high reverses it. |
| `gamma` | 0.05...20 | Power after levels. |
| `blur` | 0...1000000 m | Softening radius. |
| `invert` | bool | |
| `combine` | `multiply`, `add`, `subtract` | Default `multiply`. |

Each generator is shaped in a fixed order: levels, then gamma, then blur, then
invert, then combine.

### Strokes

| Field | Range | Meaning |
| --- | --- | --- |
| `brush.radius` | 0.000001...1000000 m | |
| `brush.strength` | 0...1 | Flow: how much each dab lays down. Default 0.5. |
| `brush.falloff` | `smooth`, `sphere`, `root`, `sharp`, `linear`, `constant` | |
| `brush.hardness` | 0...0.99 | Share of the radius at full weight. |
| `brush.spacing` | 0.02...2 | Distance between dabs as a share of the radius. Default 0.2. |
| `brush.pressureRadius`, `brush.pressureStrength` | 0...1 | How far pressure reaches into the radius and the flow. |
| `brush.symmetry` | `{mirror, radial, axis, pivot}` | Mirror across x, y and z, and repeat 1...64 times about an axis. |
| `tool` | `paint`, `erase`, `blur`, `smudge`, `clone` | Default `paint`. |
| `values` | values | Paint: the channels to lay down. Channels left out are not touched. |
| `mask` | 0...1 | The value a mask stroke lays down. Default 1. |
| `opacity` | 0...1 | The most the whole stroke can reach, however often it passes a spot. |
| `stamp` | `{texture, channel, rotation, angle, seed}` | A greyscale picture that shapes each dab. `rotation` is `follow` (turns with the travel), `fixed` or `seeded`. |
| `clone` | nonzero offset | Clone: copy from this far away in object space. |

A stamp's picture stays upright: its up follows world up, or -z on surfaces
facing straight up or down.

## How it works

**Atlas tiles.** The atlas is split into 64 by 64 texel tiles. Each layer
keeps its own channels only on the tiles it has touched. Before any painting,
every covered texel gets its object-space point and normal from the mesh.

**3D dabs.** A dab finds the triangles within its radius through a bounding
volume tree. For each triangle it walks only the texels that triangle covers,
weighs them by distance in object space, and skips texels whose normal faces
away from the dab. A dab on one side of a seam reaches the other chart with no
extra work. Symmetry copies are laid in the same pass.

**Gutters.** Texels that no chart covers are filled from the nearest covered
texel. A breadth-first walk records each uncovered texel's source and distance.
Texels up to 16 steps from a chart follow their source on every change. Those
further away are filled only when the maps are written, so a dab near the edge
of the atlas does not touch distant empty tiles.

**Compositing.** The stack compiles once into a list of plain steps, with
each tile's planes found in advance. A change recomposites only the tiles it
touched. Normals are rebuilt only when height changed, and only on the changed
tiles and the ring of tiles around them.

**Masks.** A generated mask is computed when its layer's mask changes and
kept between strokes. Each generator is shaped in the order levels, gamma,
blur, invert, then folded in. Curvature and cavity come from the edges near a
texel: the angle between each edge's two faces, weighted by how much of the
edge lies within the radius. A flat surface gives 0 and a right-angled outer
edge 1. The edges are measured once and shared by every curvature and cavity
generator. Occlusion casts rays against the mesh from a sparse grid of texels
and fills the texels between from grid points close by on the surface.

**Height and normal.** Painted height turns into a tangent normal by central
differences over the four neighbouring texels, scaled by the metres one texel
spans along u and along v on its triangle. It then combines with the mesh's
own normal map by reoriented normal mapping. Green is +v, matching the
engine's normal map bake.

**Storage.** `paint.json` holds the stack and every saved stroke. Stored
pixels are `.tiles` files: a header, then Float32 channels for the tiles in
use. `paint.cache` keeps the replayed tiles of every paint layer and painted
mask, each with how many of its strokes they hold and a hash of those strokes,
the mesh, the atlas size and the channels. On reopening, a layer whose first
strokes match its cached entry starts from the cache and replays only the
strokes after them. When the mesh changes, no entry matches, and strokes
replay from their object-space samples on the new surface.

**Agents.** A session keeps one canvas open: the last document painted. It is
dropped when the document file, the mesh or any texture it read changes, and
after any failed call, so the next call starts again from the files.

## Measured costs

Measured on Apple silicon in release builds, on a 4096 by 4096 atlas of a
48-segment sphere, all six channels in use:

| What | Cost |
| --- | --- |
| Open the canvas (surface points, normals, gutters) | 0.30 s |
| One 200-texel dab, all channels | median 3.3 ms, 95th percentile 4.0 ms, worst 4.4 ms, at most 83 tiles changed |
| Replay 1,000 strokes of 16 samples, 20...80 texels wide | 1.1 s |
| Write five maps | 0.55 s |
| Resident memory | 673 MB |

`SurfacePaintSpeedTests.testSpeedAt4096` measures the dab and the replay, and
fails above an 8 ms median dab or a 10 s replay.

## Limits

- At 4096 by 4096, a canvas with every channel holds about 670 MB. At 8192 it
  is four times that.
- `blur` on a mask generator and the `blur` tool soften in UV space within one
  chart, so blur does not cross a seam. Dabs do.
- Texels more than 16 steps from any chart are filled only when maps are
  written.
- Box projection blends three sides by the normal. Where the sides meet at
  low `sharpness`, a fill's pattern doubles up.
- Where UVs overlap, the pieces share texels, so paint on one shows on the
  others. Unwrap first.
- A normal near a UV seam reads gutter texels, which copy the nearest chart
  texel, so relief that crosses a seam is a little flatter right at the seam.
- An agent session keeps one canvas. Painting two documents in turn rebuilds
  the canvas each time, from the cache when it is current.
- A worker draft can make a new document. It cannot repaint one the project
  already has, since merging never replaces a file that changed.
- The renderer crashes at some camera positions, such as
  `[-1.9, 0.75, -1.4]` looking at the origin, even on an empty scene. The
  fault is in the renderer, not in painting, and the proof pictures avoid
  those positions.
