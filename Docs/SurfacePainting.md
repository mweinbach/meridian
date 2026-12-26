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
`flattenPaint`. People use Studio's paint mode, which makes the same engine
calls and writes the same files, so a person and an agent can take turns on
one document (see [Studio](#studio)).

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
{"op":"paintSurface","name":"CrateWear","source":"Crate","width":512,"heightScale":0.004,"base":{"color":"#96683e","roughness":0.8},"layers":[{"name":"grain","kind":"fill","fill":{"projection":"box","scale":1,"blend":0.25,"graph":{"size":512,"seed":5,"nodes":{"boards":{"kind":"stripes","axis":"v","count":6,"width":0.955,"softness":0.01},"boardId":{"kind":"bricks","count":[1,6],"bond":"stack","output":"id"},"lines":{"kind":"rings","count":34,"center":[0.17,0.31],"stretch":12,"distortion":0.45,"sharpness":0.55},"grain":{"kind":"rotate","input":"lines","angle":90},"wood":{"kind":"ramp","input":"grain","stops":[[0,"#a97a4b"],[0.55,"#916339"],[0.85,"#744a27"],[1,"#523017"]]},"boardTone":{"kind":"variation","input":"wood","id":"boardId","value":0.16,"hue":0.01,"saturation":0.07},"colour":{"kind":"mix","a":"#26170c","b":"boardTone","t":"boards"},"grainDepth":{"kind":"multiply","a":"grain","b":-0.025},"boardHeight":{"kind":"add","a":"grainDepth","b":0.5},"height":{"kind":"mix","a":0.32,"b":"boardHeight","t":"boards"}},"outputs":{"color":"colour","height":"height","roughness":0.8}}}},{"name":"dirt","kind":"fill","channels":["color","roughness","occlusion"],"opacity":0.9,"fill":{"values":{"color":"#1e160f","roughness":0.95,"occlusion":0.4}},"mask":{"base":0,"generators":[{"kind":"occlusion","radius":0.25,"rays":32,"combine":"add","levels":[0.08,0.55]},{"kind":"cavity","radius":0.05,"combine":"add","levels":[0,0.4]},{"kind":"noise","scale":7,"seed":4,"levels":[0.2,0.7]}]}},{"name":"wear","kind":"fill","channels":["color","roughness"],"fill":{"values":{"color":"#c4a27a","roughness":0.45}},"mask":{"generators":[{"kind":"curvature","radius":0.035,"levels":[0.25,0.7]},{"kind":"noise","scale":18,"seed":2,"levels":[0.35,0.65]}]}},{"name":"marks","kind":"paint"}]}
{"op":"paintStrokes","name":"CrateWear","layer":"marks","strokes":[{"path":{"points":[[0.05,0.2,0.47],[0.3,0.2,0.47]]},"brush":{"radius":0.04,"strength":1,"hardness":0.6,"symmetry":{"mirror":["x"]}},"values":{"color":"#a01c12","roughness":0.5,"height":-0.3}}]}
{"op":"paintInfo","name":"CrateWear"}
{"op":"paintStrokes","name":"CrateWear","layer":"wear","mask":true,"strokes":[{"path":{"points":[[-0.3,0.47,-0.3],[0.3,0.47,0.3]]},"brush":{"radius":0.1,"strength":1},"tool":"erase"}]}
{"op":"flattenPaint","name":"CrateWear"}
{"op":"put","name":"Crate","mesh":"Crate","material":"CrateWear","position":[0,0.5,0]}
```

To change the crate's grain in Studio, select the crate, press **B**, and
choose the **grain** fill in **CrateWear**. Click **Edit Texture Graph…**,
select the output node, change the seed from `5` to `17`, and choose
**Apply to Fill**. Compare the two patterns with scene Undo and Redo.
Use **Save As** in a second project, reopen the copy, and select **grain**
again to continue editing the nodes.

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

## An agent painting from pictures

The script below was written the way an agent works: each line was decided
from the pictures the line before it returned, and from nothing else.

1. The crate and the head are made, and each gets a document whose `show`
   answers with a sheet of views: wood grain, grime and worn edges on the
   crate, bare skin on the head.
2. Reading the crate's sheet, the agent draws two plank gaps across the front
   and the right side, a scratch on the front and a gouge on the lid. Each
   path is whole-sheet pixels, with the reply's `pictures` given back as
   `sheet`. On the head it draws an eye and a brow mirrored across x, a
   mouth, cheeks and a nose.
3. In the next pictures the cheeks were too faint and the crate's right side
   carried nothing but the gaps. The agent aims a red cross at the right side through the
   three-quarter picture and paints the cheeks again, stronger.
4. Both documents are flattened to maps.

```jsonl
{"op":"generateForm","name":"Chest","form":{"kind":"box","size":[1,0.7,0.7],"round":0.025},"resolution":40,"unwrap":true}
{"op":"paintSurface","name":"Weathered","source":"Chest","width":1024,"heightScale":0.004,"base":{"color":"#96683e","roughness":0.8},"layers":[{"name":"grain","kind":"fill","fill":{"projection":"box","scale":1.5,"blend":0.25,"graph":{"size":256,"seed":3,"nodes":{"lines":{"kind":"rings","count":26,"center":[0.17,0.31],"stretch":12,"distortion":0.4,"sharpness":0.55},"grain":{"kind":"rotate","input":"lines","angle":90},"wood":{"kind":"ramp","input":"grain","stops":[[0,"#a97a4b"],[0.55,"#916339"],[0.85,"#744a27"],[1,"#523017"]]},"grainDepth":{"kind":"multiply","a":"grain","b":-0.025},"height":{"kind":"add","a":"grainDepth","b":0.5}},"outputs":{"color":"wood","height":"height","roughness":0.8}}}},{"name":"grime","kind":"fill","channels":["color","roughness","occlusion"],"opacity":0.85,"fill":{"values":{"color":"#1c140d","roughness":0.95,"occlusion":0.45}},"mask":{"base":0,"generators":[{"kind":"occlusion","radius":0.2,"rays":24,"combine":"add","levels":[0.05,0.5]},{"kind":"noise","scale":6,"seed":9,"levels":[0.25,0.75]}]}},{"name":"worn","kind":"fill","channels":["color","roughness"],"fill":{"values":{"color":"#c9a57c","roughness":0.4}},"mask":{"generators":[{"kind":"curvature","radius":0.03,"levels":[0.2,0.6]},{"kind":"noise","scale":16,"seed":4,"levels":[0.3,0.7]}]}},{"name":"marks","kind":"paint"}],"show":{"views":["front","right","top","threeQuarter"],"width":800,"height":800}}
{"op":"generateForm","name":"Head","form":{"kind":"sphere","radius":0.5},"resolution":40,"unwrap":true}
{"op":"paintSurface","name":"Face","source":"Head","width":1024,"base":{"color":"#d9a27e","roughness":0.6},"layers":[{"name":"features","kind":"paint"}],"show":{"views":["front","threeQuarter"],"width":800,"height":400}}
{"op":"paintStrokes","name":"Weathered","layer":"marks","sheet":[{"name":"front","rect":[0,0,399,399],"view":{"height":399,"pitch":0,"size":1.4071248,"target":[0,0,0],"width":399,"yaw":0,"zoom":1}},{"name":"right","rect":[401,0,399,399],"view":{"height":399,"pitch":0,"size":1.4071248,"target":[0,0,0],"width":399,"yaw":-1.5707963,"zoom":1}},{"name":"top","rect":[0,401,399,399],"view":{"height":399,"pitch":-1.5707963,"size":1.4071248,"target":[0,0,0],"width":399,"yaw":0,"zoom":1}},{"name":"threeQuarter","rect":[401,401,399,399],"view":{"height":399,"pitch":-0.42,"size":1.4071248,"target":[0,0,0],"width":399,"yaw":-0.7,"zoom":1}}],"strokes":[{"path":{"pixels":[[84,171],[316,171]]},"brush":{"radius":0.012,"strength":1,"hardness":0.7},"values":{"color":"#24170d","roughness":0.95,"height":-0.6}},{"path":{"pixels":[[84,227],[316,227]]},"brush":{"radius":0.012,"strength":1,"hardness":0.7},"values":{"color":"#24170d","roughness":0.95,"height":-0.6}},{"path":{"pixels":[[516,170],[686,170]]},"brush":{"radius":0.012,"strength":1,"hardness":0.7},"values":{"color":"#24170d","roughness":0.95,"height":-0.6}},{"path":{"pixels":[[516,230],[686,230]]},"brush":{"radius":0.012,"strength":1,"hardness":0.7},"values":{"color":"#24170d","roughness":0.95,"height":-0.6}},{"path":{"pixels":[[120,250],[155,232],[190,205]],"curved":true},"brush":{"radius":0.004,"strength":1,"hardness":0.5},"values":{"color":"#d8b48a","roughness":0.45,"height":-0.2}},{"path":{"pixels":[[560,522],[650,538]]},"brush":{"radius":0.006,"strength":1,"hardness":0.5},"values":{"color":"#d8b48a","roughness":0.45,"height":-0.3}}],"show":{"views":["front","threeQuarter"],"width":800,"height":400}}
{"op":"paintStrokes","name":"Face","layer":"features","sheet":[{"name":"front","rect":[0,0,399,400],"view":{"height":400,"pitch":0,"size":1.7320508,"target":[0,0,0],"width":399,"yaw":0,"zoom":1}},{"name":"threeQuarter","rect":[400,0,399,400],"view":{"height":400,"pitch":-0.42,"size":1.7320508,"target":[0,0,0],"width":399,"yaw":-0.7,"zoom":1}}],"strokes":[{"path":{"pixels":[[168,180],[176,180]]},"brush":{"radius":0.045,"strength":1,"hardness":0.8,"symmetry":{"mirror":["x"]}},"values":{"color":"#2b1d16","roughness":0.2}},{"path":{"pixels":[[155,160],[170,155],[185,158]],"curved":true},"brush":{"radius":0.015,"strength":1,"hardness":0.6,"symmetry":{"mirror":["x"]}},"values":{"color":"#5a3a26"}},{"path":{"pixels":[[175,235],[200,242],[225,235]],"curved":true},"brush":{"radius":0.018,"strength":1,"hardness":0.6},"values":{"color":"#a8443c","roughness":0.35}},{"path":{"pixels":[[160,215]]},"brush":{"radius":0.07,"strength":0.35,"hardness":0,"symmetry":{"mirror":["x"]}},"values":{"color":"#e07a6a"}},{"path":{"pixels":[[200,205]]},"brush":{"radius":0.02,"strength":0.5,"hardness":0},"values":{"color":"#c07f60"}}],"show":{"views":["front","threeQuarter"],"width":800,"height":400}}
{"op":"paintStrokes","name":"Weathered","layer":"marks","sheet":[{"name":"front","rect":[0,0,399,400],"view":{"height":400,"pitch":0,"size":1.4071248,"target":[0,0,0],"width":399,"yaw":0,"zoom":1}},{"name":"threeQuarter","rect":[400,0,399,400],"view":{"height":400,"pitch":-0.42,"size":1.4071248,"target":[0,0,0],"width":399,"yaw":-0.7,"zoom":1}}],"strokes":[{"path":{"pixels":[[668,200],[712,250]]},"brush":{"radius":0.012,"strength":0.85,"hardness":0.4},"values":{"color":"#8c2a1c","roughness":0.6}},{"path":{"pixels":[[712,200],[668,250]]},"brush":{"radius":0.012,"strength":0.85,"hardness":0.4},"values":{"color":"#8c2a1c","roughness":0.6}}],"show":{"views":["right"],"width":400,"height":400}}
{"op":"paintStrokes","name":"Face","layer":"features","sheet":[{"name":"front","rect":[0,0,399,400],"view":{"height":400,"pitch":0,"size":1.7320508,"target":[0,0,0],"width":399,"yaw":0,"zoom":1}},{"name":"threeQuarter","rect":[400,0,399,400],"view":{"height":400,"pitch":-0.42,"size":1.7320508,"target":[0,0,0],"width":399,"yaw":-0.7,"zoom":1}}],"strokes":[{"path":{"pixels":[[160,215]]},"brush":{"radius":0.06,"strength":0.6,"hardness":0,"symmetry":{"mirror":["x"]}},"values":{"color":"#e07a6a"}}],"show":{"views":["front"],"width":400,"height":400}}
{"op":"flattenPaint","name":"Weathered"}
{"op":"flattenPaint","name":"Face"}
```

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
| `show` | `{views, width, height, shading, channel, ...}` | Answer with a picture of the object wearing the document as it is now (see below). |

### paintStrokes

| Field | Range | Meaning |
| --- | --- | --- |
| `name` | document | |
| `layer` | layer name | A paint layer, or with `mask` any layer. |
| `mask` | bool | Paint the layer's mask: `paint` sets coverage to the stroke's `mask` value, `erase` clears it. |
| `strokes` | array | Each is a stroke (below) with a `path`, or with `brush.samples` as a pen gave them. |
| `preview` | `{yaw, pitch, zoom, target, width, height}` | The `previewAsset` picture that pixel paths were read from, when a path gives no `view`. Framed on the whole source, as `previewAsset` frames it. |
| `sheet` | pictures, or `{pictures, picture}` | The `pictures` of a `previewAsset` or `show` reply, for every pixel path that gives neither `view` nor its own `sheet`. Its pixels are then pixels of that whole image. |
| `previewOnly` | bool | Lay the paths on the surface and report strokes and samples, without painting or writing. |
| `show` | as for `paintSurface` | Answer with a picture of the result. |

A path is `{points}` in object space, each moved to the nearest point of the
surface, or picture coordinates read from a view, preview or contact sheet:
`{uv}` (explicit normalized `[u, v]` in `0...1` of one picture), `{imagePixels}`
(explicit `[x, y]` pixels: whole-sheet with `sheet`, or within
`view.width × view.height` with `view`), or `{pixels}` (the existing form:
normalized `[u, v]` with `view` or `preview`, and whole-image `[x, y]` with
`sheet`). `pressure` gives one value per point and `curved` passes through the
points along a smooth curve. A pixel path that leaves the object splits into
separate strokes. Samples are laid every quarter of the brush radius (unless
`dots: true` is set, which places one dab per point).

When aiming at a sheet of pictures, pass `"sheet": <the reply's pictures>` (or
`{"pictures": [...], "picture": "right"}`). With `imagePixels` or `pixels`, the
first pixel selects the panel that holds it unless `"picture"` names one; with
`uv`, `"picture"` is required when the sheet has more than one panel.

A stroke with no `path` gives `brush.samples`, each `{position, normal,
pressure}` in object space. They are laid exactly as given, with no
resampling: this is how a stroke copied out of a Studio document paints the
same bytes again.

`show` takes `previewAsset`'s view fields (`views`, `width`, `height`,
`shading`, `yaw`, `pitch`, `zoom`, `grid` and the rest) and adds `channel`:
`color`, `roughness`, `metallic`, `occlusion`, `height`, `emission`,
`normal`, or `mask:<layer>`, shown flat as its values. The picture comes from
the canvas in memory, so nothing is flattened or written to show it, and the
reply carries `pictures` exactly as `previewAsset` returns them, ready to be
the next call's `sheet`.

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
| `show` | As for `paintSurface`: a picture once the maps are written. |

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
| `blend` | 0...0.5 | `box` only. Width over which adjacent projections fade into one another (matching `UVMapping.blend`). At 0 they switch sharply; when set, replaces `sharpness`. Saved only when set. |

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
| `brush.spacing` | 0.02...100 | Distance between dabs as a share of the radius. Default 0.2. Values above 2 leave gaps between dabs. |
| `brush.pressureRadius`, `brush.pressureStrength` | 0...1 | How far pressure reaches into the radius and the flow. |
| `brush.symmetry` | `{mirror, radial, axis, pivot}` | Mirror across x, y and z, and repeat 1...64 times about an axis. |
| `tool` | `paint`, `erase`, `blur`, `smudge`, `clone` | Default `paint`. |
| `values` | values | Paint: the channels to lay down. Channels left out are not touched. |
| `mask` | 0...1 | The value a mask stroke lays down. Default 1. |
| `opacity` | 0...1 | The most the whole stroke can reach, however often it passes a spot. |
| `stamp` | `{texture, channel, rotation, angle, seed}` | A greyscale picture that shapes each dab. `rotation` is `follow` (turns with the travel), `fixed` or `seeded`. |
| `clone` | nonzero offset | Clone: copy from this far away in object space. |
| `paintThrough` | bool | Default false. When true, paints the connected front-facing patch under the dab and the first opposing back-facing exit surface behind it within `depth` (fading smoothly as the exit normal turns away from opposing the dab), stopping before later surfaces or other parts. |
| `depth` | 0.000001...1000000 m | Maximum distance behind the dab when `paintThrough` is true. Default twice the dab's radius. Refused when `paintThrough` is false. |
| `dots` | bool | Default false. When true, lays one separate dab at each sample with no interpolation between them (for spots and scales). Incompatible with `path.curved`. |

A stamp's picture stays upright: its up follows world up, or -z on surfaces
facing straight up or down.

## Studio

Select an object that draws a mesh or model and press **B**, or click the
paintbrush in the stage bar. Paint mode opens the first document in the
project's texture folder whose `source` is the object's mesh. With none, the
panel offers to make one: a name, a size (512 to 4096), a part for a model of
several parts, and base colour, roughness and metallic. If the mesh has no
texture layout, making the document first unwraps a copy of it, as
`unwrapMesh` does, names it `<mesh>-unwrapped` and points the object
at it, in one undo step. On an imported model this is a saved scene recipe.
It charts only the selected parts with missing layouts and keeps the sibling
parts, materials, skin, clips and morphs. Other objects keep the source asset.
The document itself is made by the same calls
`paintSurface` makes and written to the same `@textures/<name>/paint.json`.

While painting, the object wears the document's maps in place of its
material, in every view the modeling bar offers. Nothing is registered or
saved to show them.

### Keys

| Key | Does |
| --- | --- |
| B | Enter or leave paint mode. Esc also leaves. |
| Drag | Paint. Every pointer report is one stroke sample, with the pen's pressure; a mouse presses at 1. |
| Command-click | Set the point the clone tool copies from. |
| Option-drag | Orbit, as everywhere in the viewport. |
| `[` and `]` | Radius down and up by a fifth. With Shift, strength down and up by 0.05. |
| Hold F, move | Change the radius in place, the ring staying where it was. Shift-F changes the strength. Release F or click to keep it, Esc to go back. |
| I | Take the values the finished maps show under the pointer into the brush. |
| E | Swap between paint and erase. |

### Panels

- **Document**: pick among the object's documents, make a new one, write
  the maps (as `flattenPaint` with no layers, then registering them), and draw
  the object with the registered maps.
- **Brush**: the tool (paint, erase, blur, smudge, clone), the eyedropper,
  and one row per channel: colour, roughness, metallic, height, occlusion and
  emission, each with a switch saying whether strokes lay it down. On a mask
  the rows give way to the mask value.
- **Stroke**: radius in metres, strength (flow per dab), opacity (the most one
  stroke reaches), hardness, method (`Free` for continuous strokes or `Dots` for
  separate dabs spaced along a drag), spacing, `Paint through` with optional
  `Depth · m` (0 uses twice the radius), falloff, how far pen pressure reaches
  into size and flow, an alpha stamp from the project's textures, and
  symmetry: mirror across x, y and z, and a radial count about an axis.
- **Layers**: the stack top first, groups indented. The eye hides a layer.
  A click picks the layer strokes go on; the mask badge picks its mask
  instead. Drag a row onto another to move it above that one, or onto a
  group to put it inside. Buttons add a paint layer, a fill layer or a group,
  duplicate, delete, move up and down, and flatten a layer into tiles.
- **Layer**: name, opacity, blend and channels. **Fill**: values, a
  registered texture set, projection, scale, rotation, box blend and box sharpness.
  On a fill with an embedded graph, choose **Edit Texture Graph…** to open the
  node editor. **Apply to Fill** updates the layer in `paint.json` as one paint
  undo step. **Cancel** discards the draft. The fill keeps its projection, mask
  and value overrides. Fill graphs have one square size (64…4096), a seed,
  nodes and outputs. They do not publish maps or a library material.
  **Mask**: base, a layer or mask switch for painting, and the generators
  with their radius, scale, part, map, levels, invert and combine.
- **View**: the material, or one channel shown flat: colour, roughness,
  metallic, occlusion, height, emission, normal, or a layer's mask.

The viewport draws the brush as a ring on the surface, as wide as the
radius, with an inner ring at the hardness. With symmetry, each mirrored or
radial copy has its own ring, and the planes of symmetry show as lines
across the surface.

### Undo and files

**Save As** into another project copies the editable documents for the scene's
meshes and models, including those without flattened maps. Studio follows
each project's `@textures` setting. For example, a document at
`Art/Surfaces/CrateWear/paint.json` can move to
`Maps/Editable/CrateWear/paint.json`. Referenced layer and mask tiles go with
it. Registered paint maps keep their keys, and the copied scene points to
their new paths. Open documents and layer undo steps follow the copy.
Choose a different destination if a file there already differs.
Undo in the copy stops at a bake or an older scene snapshot that needs
files outside the copy. The original project's files stay untouched.

A stroke is one undo step from pen down to pen up, and so is each layer
edit; dragging a slider is one step. Undo puts the canvas's tiles back as
they were instead of replaying strokes. Every step writes `paint.json` at
once, so switching objects, closing paint mode or quitting loses nothing.
Saving the scene, and leaving paint mode, also writes `paint.cache`, so the
document reopens without replaying its strokes. A reopened document carries
on to the same bytes as one never closed.

### Agents and Studio together

Studio watches the open document's `paint.json` a few times a second. When
an agent's `paintStrokes` or `paintSurface` changes it, Studio takes the new
document into the canvas it has open, replaying only the new strokes, and
keeps the change as one undo step named "Agent paint". The agent reads what
Studio wrote the same way. A stroke copied out of Studio's document and sent
back through `paintStrokes` as `brush.samples` paints the same bytes.

## How it works

**Atlas tiles.** The atlas is split into 64 by 64 texel tiles. Each layer
keeps its own channels only on the tiles it has touched. Before any painting,
every covered texel gets its object-space point and normal from the mesh.

**3D dabs.** A dab finds the triangles within its radius through a bounding
volume tree. For each triangle it walks only the texels that triangle covers,
weighs them by distance in object space, and skips texels whose normal faces
away from the dab. A dab on one side of a seam reaches the other chart with no
extra work. Symmetry copies are laid in the same pass. With `paintThrough` enabled, each dab stamps the front-facing triangle patch reachable across welded edges within the radius from the hit triangle, projects candidate triangles in the dab cylinder into a flat 2D grid sorted front to back, and accepts only unoccluded texels on that front patch plus back-facing texels whose earliest earlier hit along the dab axis is on that front patch within `depth` (with no intervening surface strictly after that entry) and whose smooth normal opposes the dab (fading from 0 at `dot(n, normal) = -0.46` to 1 at `-0.55`).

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

**Agents.** A session keeps the canvases of the four documents painted last.
A canvas is dropped when its document file, the mesh or any texture it read
changes, and after any failed call on it, so the next call starts again from
the files.

**Live textures.** To show a document while it is painted, its maps are
`LiveTexture`s: 64 by 64 pages, matching the atlas tiles, each with its own
version, and a full mip chain. A stroke rewrites the pages of the tiles it
changed and averages only the mip texels above them; colour is averaged in
linear light. A snapshot of a live texture is an ordinary `Texture2D` whose
levels share the pages, so the software renderer reads it like any other.
The Metal renderers keep a GPU copy per submission slot in flight and, each
frame, copy just the pages whose version moved since that slot last saw
them, every mip level included. A document shown in Studio is never
re-uploaded whole after it opens.

**Undo.** A canvas's tiles are shared, copied the first time a write reaches
one that something else holds. A `PaintRevision` is the document plus every
layer's tile list; taking one copies no texels. Putting one back swaps the
tiles that differ and recomposites only those. Studio keeps a revision at
each end of every step, and counts against its undo budget only the tiles a
step alone holds.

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

On a single-layer 1024 by 1024 canvas of the 2,834-quad Fenling cage (release build on Apple M5 Ultra, 36 cores, mirrored curved horn stroke of 4 points, radius 0.024 m), `paintStrokes` through `meridian serve` takes 5.7 ms with `paintThrough` off (5.4 ms cold / 6.0 ms warm in re-checks), 18.2 ms cold / 17.0 ms warm with `paintThrough: true` (`depth: 0.055`, up from 13.6 ms before first-exit filtering; the cold call builds the per-surface welded triangle adjacency once; in-process `SurfacePaintCanvas.paint` takes 15.7 ms vs 10.9 ms before), and 3.9 ms for a 5-point mirrored `dots: true` stroke (radius 0.013 m).

`SurfacePaintSpeedTests.testSpeedAt4096` measures the dab and the replay, and
fails above an 8 ms median dab or a 10 s replay.

Live painting, as Studio does it, measured on an Apple M5 Ultra (36 cores,
256 GB) in a release build: a stroke session on the same sphere, one
200-texel dab every 50 texels, 80 dabs, all channels but emission. A dab
there changes a median of 144 tiles, since height reaches the normals of the
tiles around it.

| What | Median | 95th percentile |
| --- | --- | --- |
| Open the live display (four maps and their mips) | 36 ms, once | |
| Dab in the engine (`SurfacePaintStroke.add`) | 5.03 ms | 5.81 ms |
| Copy the changed tiles into the live maps and remake their mips | 1.23 ms | 1.53 ms |
| Copy the changed pages of colour, normal and ORM to Metal | 0.63 ms | 0.98 ms |

At most 13.3 MB of pages went to the GPU for one dab. Set
`MERIDIAN_MEASURE_PAINT=1` to run `SurfacePaintLiveTests.testLiveDabCostAt4096`,
which fails above an 8 ms engine median or a 2 ms median from engine to GPU.

On the same Apple M5 Ultra in a release build, running the worked-example crate
at 128 cells with a 2048 by 2048 atlas, a 1024 by 1024 planks graph and box
`blend` 0.25 takes 4.42 s end to end (3.20 s for `generateForm` and 1.22 s for
`paintSurface`, the two stroke edits and `flattenPaint`).

## Limits

- `paintThrough` stops after the first opposing back-facing exit surface along the dab direction within `depth` (default `2 * radius`). Back-facing texels whose smooth normal turns more than about 63 degrees away from opposing the dab normal (`dot(n, normal) >= -0.46`) are faded out instead of painted, which prevents bleeding onto adjacent smoothly joined thick surfaces (such as a skull behind a horn base); cover steeply curved sides near the silhouette with a stroke aimed closer to them.
- At 4096 by 4096, a canvas with every channel holds about 670 MB. At 8192 it
  is four times that.
- `blur` on a mask generator and the `blur` tool soften in UV space within one
  chart, so blur does not cross a seam. Dabs do.
- Texels more than 16 steps from any chart are filled only when maps are
  written.
- Box projection mixes three sides by the normal. Set `blend` (0...0.5) to fade
  across rounded edges without flipping where a normal component crosses zero;
  at low `sharpness` or wide `blend`, a fill's pattern still overlaps inside the transition band.
- Where UVs overlap, the pieces share texels, so paint on one shows on the
  others. Unwrap first.
- A normal near a UV seam reads gutter texels, which copy the nearest chart
  texel, so relief that crosses a seam is a little flatter right at the seam.
- An agent session keeps the canvases of four documents. Painting a fifth in
  turn rebuilds the oldest, from the cache when it is current.
- Each Metal submission slot in flight keeps its own GPU copy of every live
  map. At 4096 by 4096, three slots of four maps with mips hold about 1 GB.
- A channel shown flat in Studio still passes through the viewport's tone
  mapping, so a value of 0.5 is close to, not exactly, middle grey. The
  eyedropper and `paintInfo` give exact values.
- Studio notices an agent's edit by reading `paint.json` four times a second,
  so it appears up to a quarter of a second late.
- A worker draft can make a new document. It cannot repaint one the project
  already has, since merging never replaces a file that changed.
- The renderer crashes at some camera positions, such as
  `[-1.9, 0.75, -1.4]` looking at the origin, even on an empty scene. The
  fault is in the renderer, not in painting, and the proof pictures avoid
  those positions.
