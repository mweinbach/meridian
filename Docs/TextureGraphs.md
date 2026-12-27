# Texture graphs

`generateTexture` builds a seamless set of surface maps from a graph of named nodes that a script writes. It is the open version of `generateMaterial`: instead of choosing one of the fixed patterns you compose noise, cells, bricks, scratches, maths, colour ramps and filters, and the result is registered and used in exactly the same way. `put` with `"material":"<name>"` picks the maps up, `generateMesh` and `displace` read the height map, and the recipe is saved beside the maps as `material.json`.

The same recipe and seed give the same bytes on every machine, every run and for any thread count.

## A first graph

```json
{"op":"generateTexture","name":"Moss","size":1024,
 "nodes":{
  "bumps":{"kind":"fractal","scale":6},
  "tint":{"kind":"ramp","input":"bumps","stops":[[0,"#2e3b1a"],[1,"#7f9a3c"]]}
 },
 "outputs":{"color":"tint","height":"bumps","roughness":0.85}}
```

`nodes` is a flat object. Each entry has a `kind` and that kind's inputs. An input can be:

- a number;
- a colour, either `[r,g,b]` in linear values or `"#rrggbb"` in sRGB;
- a word from the input's list, such as `"ridged"`;
- the name of another node.

Inputs left out take their defaults. Nodes cannot be nested inside other nodes, so give each step its own name. Node names are 1 to 64 characters and must not start with `#`. A graph holds at most 512 nodes.

A node gives either one value or a colour. Maths nodes keep the wider of their inputs, so `mix` of two colours gives a colour. Where an input needs a single value and receives a colour, the graph is rejected with a hint to use `channel`.

## Fields

| Field | Meaning |
| --- | --- |
| `name` | Material key. Maps register as `<name>/color`, `/normal`, `/orm`, `/height` and `/emission`. |
| `nodes`, `outputs` | The graph and what each map is made from. Both are required. |
| `size`, or `width` and `height` | Pixels, 64…8192 each. The default is 512. Width and height may differ. |
| `seed` | Graph seed, 0…4294967295, default 1. Each node with a `seed` input mixes its own seed with this one. |
| `normalStrength` | Scales normals derived from the height map, 0…64. The default is 1, which matches `generateMesh` displacement 0.03125 on a one-metre tile. |
| `exr` | Also write linear 32-bit OpenEXR files for `height` and/or `emission`. A listed map registers its EXR instead of its PNG, so emission above 1 keeps its range. |
| `path` | Folder for the files. The default is `Textures/<name>`. |
| `surface` | Contact sound and footstep surface for the set, as in `generateMaterial`. |
| `physicalMaterial` | Physical material linked to the set. Instances inherit it. |
| `overwrite` | Replace differing files. Without it, running the same recipe again reuses the files, and a different recipe fails with `fileExists`. |
| `previewOnly` | Check the graph and report maps, files, mip levels, memory, seams and unused nodes without writing anything. |

## Outputs

`outputs` names a node or a constant for each map:

| Output | Gives | Default when left out |
| --- | --- | --- |
| `color` | Base colour, written as sRGB PNG | Black |
| `opacity` | Alpha of the colour PNG. Needs `color`. | Opaque, and the PNG has no alpha channel |
| `normal` | Tangent-space normal as a colour (0.5,0.5,1 is flat). It replaces the normals derived from `height`. | Derived from `height`, else flat |
| `height` | 16-bit height PNG. 0.5 is neutral. | No height map |
| `occlusion`, `roughness`, `metallic` | Packed into the ORM PNG in red, green and blue. Roughness is floored at 0.045, as in `generateMaterial`. | 1, 0.5 and 0 |
| `emission` | Emitted colour, as an sRGB PNG. The PNG stops at 1; list `emission` in `exr` to keep brighter values. | No emission map |

Which files are written follows from the outputs. `color` writes color, normal and orm maps. `height` adds the height map and a normal map. Any of `occlusion`, `roughness` or `metallic` adds the ORM map. A graph with only `height` therefore writes a height map and a normal map and nothing else.

The reply lists the registered assets and the files. It also lists `seams` and `unused`. `seams` names nodes whose result does not tile. `unused` names nodes that no output reaches.

## Emission

A set with an `emission` output glows wherever it is used. `put` with `"material":"<name>"` binds `<name>/emission` along with the other maps, and nothing else is needed: the map's values are the emitted radiance, in the same units as `environment.sunColor`. In both path tracers the surface then lights the scene around it; see [Emission](Materials.md#emission) for what each renderer does.

The graph works in linear values and is not limited to 0…1. Multiply the lit parts by the brightness you want and list `emission` in `exr`:

```json
{"op":"generateTexture","name":"Sign","size":512,"exr":["emission"],"nodes":{"bars":{"kind":"stripes","count":4},"hot":{"kind":"multiply","a":"bars","b":[8,4,1]}},"outputs":{"color":"#101010","emission":"hot"}}
{"op":"put","name":"sign","mesh":"cube","material":"Sign"}
```

Without `exr` the same graph writes a PNG that stops at 1, and the sign is eight times dimmer. `emissionStrength` on `put` or `material` scales either kind of map.

`Examples/Emission` has three scenes lit only by emission: `NeonSign.jsonl` (a generated sign lighting a room), `LavaCracks.jsonl` (glowing cracks from the `cracks` node) and `LampPanel.jsonl` (a plain panel with a colour and a strength). Each renders with the CPU path tracer, the Metal path tracer, the Metal rasteriser and the software rasteriser into `Renders/`. The two rasterisers light the scene from the same surfaces; see [Materials](Materials.md#light-from-emission-in-the-rasterisers).

## Tiling

Every source and pattern repeats exactly at the tile edge. This works because they are built on whole-number lattices: a noise with `scale` 8 has exactly 8 cells across the tile, and fractal octaves round their scales to whole numbers. Filters wrap around the edges.

Some inputs break the repeat. These are rejected:

- odd `checker` counts;
- running bond with an odd number of brick rows;
- third bond with rows that are not a multiple of 3;
- twill with a thread count that is not a multiple of 4.

These are allowed but reported under `seams`:

- `uv`;
- angular gradients;
- `polar`;
- `rotate` by angles that are not multiples of 90°;
- `scale` by numbers that are not whole;
- `rings` counts that are not whole.

## Nodes

Every input is optional unless it says required. Patterns that output an `id` give a random 0…1 per tile, brick or cell, ready for `variation`. Two nodes of the same kind with the same inputs and seed produce the same layout. This is how a `bricks` node with `output` `mask` and another with `output` `id` describe the same bricks.

### Sources

| Kind | Gives | Inputs and defaults |
| --- | --- | --- |
| `constant` | a fixed number or colour | `value` 0 |
| `uv` | the u or v coordinate 0..1 (does not tile) | `axis` u \| v |
| `gradient` | linear (mirrored so it tiles), radial (wrapped distance) or angular (does not tile) | `shape` linear \| radial \| angular<br>`axis` u \| v (linear direction)<br>`center` 0.5<br>`radius` 0.5 (radial reach) |
| `noise` | smooth noise 0..1 | `type` perlin \| value \| simplex<br>`scale` 8 (cells per tile, a whole number or [u,v])<br>`seed` 0 |
| `cellular` | Worley cells | `output` f1 \| f2 \| f2-f1 \| id \| edge (distances are in cell widths, id random 0..1, edge distance to the cell border)<br>`scale` 8<br>`jitter` 1<br>`seed` 0 |
| `fractal` | octaves of noise summed, 0..1 | `type` fbm \| ridged \| turbulence<br>`basis` perlin \| value \| simplex \| cellular<br>`scale` 4<br>`octaves` 5<br>`lacunarity` 2 (scale step per octave, rounded so it still tiles)<br>`gain` 0.5 (amplitude step per octave)<br>`seed` 0 |

### Patterns

| Kind | Gives | Inputs and defaults |
| --- | --- | --- |
| `checker` | alternating 0 and 1 squares | `count` 8 (even squares per tile) |
| `stripes` | 1 on a stripe, 0 between | `count` 8<br>`axis` u \| v (stripes run across this axis)<br>`width` 0.5 (stripe fraction of each period)<br>`slant` 0 (whole-number lean so it tiles)<br>`softness` 0 |
| `bricks` | brick courses with mortar | `count` [4,8] ([columns, rows])<br>`bond` running \| stack \| third (row shift: half, none, a third)<br>`mortar` 0.06 (gap as a fraction of brick height)<br>`bevel` 0.1 (bevel width as a fraction of a tile)<br>`output` mask \| id \| edge \| bevel (mask 1 on a tile 0 in the gap, id random 0..1 per tile, edge distance to the gap in tile heights, bevel 0..1 ramp) |
| `tiles` | a grid of rounded tiles with grout | `count` 4<br>`gap` 0.04 (grout as a fraction of a tile)<br>`round` 0.1 (corner radius as a fraction of a tile)<br>`bevel` 0.1 (bevel width as a fraction of a tile)<br>`output` mask \| id \| edge \| bevel (mask 1 on a tile 0 in the gap, id random 0..1 per tile, edge distance to the gap in tile heights, bevel 0..1 ramp) |
| `hexagons` | hexagonal cells, rows stretched slightly so they tile | `count` 8 (hexagons across)<br>`gap` 0.06<br>`bevel` 0.1 (bevel width as a fraction of a tile)<br>`output` mask \| id \| edge \| bevel (mask 1 on a tile 0 in the gap, id random 0..1 per tile, edge distance to the gap in tile heights, bevel 0..1 ramp) |
| `dots` | one round dot per cell | `count` 8<br>`radius` 0.3 (fraction of a cell)<br>`jitter` 0<br>`sizeVariation` 0<br>`output` mask \| dome \| id (dome is a rounded height 0..1)<br>`seed` 0 |
| `weave` | woven threads; height 0..1 | `count` 16 (threads per tile, a multiple of 4 for twill)<br>`pattern` plain \| twill<br>`width` 0.8 (thread width as a fraction of its spacing)<br>`output` height \| mask \| weft (weft is 1 where the crosswise thread is on top) |
| `rings` | wood growth rings around a wrapped centre, 0..1 | `count` 12 (rings per tile)<br>`center` [0.5,-0.25]<br>`stretch` 4 (elongation along v; also stretches ring-wobble noise periods along v while keeping them whole)<br>`distortion` 0.3 (noise in ring widths)<br>`sharpness` 0.7 (how abruptly late wood ends; higher values cluster near 0 with a sharp peak at 1)<br>`seed` 0 |
| `scratches` | thin random line scratches, 1 on a scratch | `count` 60 (scratches per tile)<br>`length` 0.12<br>`width` 0.0015<br>`angle` 0 (main direction in degrees)<br>`spread` 180 (random turn either side in degrees)<br>`seed` 0 |
| `cracks` | branching cracks along warped cell borders, 1 in a crack | `scale` 6<br>`width` 0.004 (in UV)<br>`distortion` 0.25<br>`jitter` 1<br>`seed` 0 |

### Maths

| Kind | Gives | Inputs and defaults |
| --- | --- | --- |
| `add` | a + b | `a` 0<br>`b` 0 |
| `subtract` | a - b | `a` 0<br>`b` 0 |
| `multiply` | a × b | `a` 0<br>`b` 1 |
| `divide` | a ÷ b (0 where b is 0) | `a` 0<br>`b` 1 |
| `min` | smaller of a and b | `a` 0<br>`b` 0 |
| `max` | larger of a and b | `a` 0<br>`b` 0 |
| `power` | a raised to b (a clamped at 0) | `a` 0<br>`b` 1 |
| `abs` | absolute value | `input` (required) |
| `clamp` | limit to min..max | `input` (required)<br>`min` 0<br>`max` 1 |
| `mix` | a + (b - a) × t | `a` 0<br>`b` 0<br>`t` 0.5 |
| `step` | 0 below edge, 1 at or above | `input` (required)<br>`edge` 0.5 |
| `smoothstep` | smooth 0 to 1 between low and high | `input` (required)<br>`low` 0<br>`high` 1 |
| `remap` | map from [low, high] to [low, high] | `input` (required)<br>`from` [0,1]<br>`to` [0,1]<br>`clamp` false \| true |
| `invert` | 1 - input | `input` (required) |
| `threshold` | 1 above level, 0 below, softened | `input` (required)<br>`level` 0.5<br>`softness` 0 |

### Colour

| Kind | Gives | Inputs and defaults |
| --- | --- | --- |
| `ramp` | colour from a scalar 0..1 through stops | `input` (required)<br>`stops` (required) ([[0, "#202020"], [1, [0.8,0.7,0.6]]]) |
| `hsv` | shift hue (turns), scale saturation and value | `input` (required colour)<br>`hue` 0<br>`saturation` 1<br>`value` 1 |
| `variation` | random colour change per id, e.g | `a` bricks id. input (required colour)<br>`id` (required)<br>`hue` 0.02 (± turns)<br>`saturation` 0.1 (± fraction)<br>`value` 0.15 (± fraction)<br>`seed` 0 |
| `channel` | one channel of a colour as a scalar | `input` (required colour)<br>`channel` luminance \| r \| g \| b |
| `combine` | a colour from three scalars | `r` 0<br>`g` 0<br>`b` 0 |

### Coordinates

| Kind | Gives | Inputs and defaults |
| --- | --- | --- |
| `scale` | repeat the input; whole numbers keep it tiling | `input` (required)<br>`by` 2 |
| `rotate` | turn the input; multiples of 90 keep it tiling | `input` (required)<br>`angle` 90 (degrees)<br>`center` 0.5 |
| `offset` | shift the input in UV | `input` (required)<br>`by` 0.5 |
| `warp` | move the input's lookup by another node | `input` (required)<br>`by` (required) (scalar or colour node<br>`0.5` means no move)<br>`amount` 0.05 (largest move in UV) |
| `mirror` | reflect the input about the tile's middle | `input` (required)<br>`axis` u \| v \| both |
| `polar` | read the input in polar coordinates: u is angle, v is twice the radius (does not tile) | `input` (required)<br>`center` 0.5 |

### Neighbourhood filters

| Kind | Gives | Inputs and defaults |
| --- | --- | --- |
| `blur` | soften the input | `input` (required)<br>`radius` 0.004 (in UV) |
| `slope` | steepness of a height, 0 flat | `input` (required)<br>`scale` 0.05 |
| `normal` | tangent-space normal colour from a height | `input` (required)<br>`strength` 1 |
| `curvature` | 0.5 flat, above on ridges and edges, below in creases | `input` (required)<br>`radius` 0.002 (in UV)<br>`strength` 1 |
| `occlusion` | ambient occlusion of a height, 1 open | `input` (required)<br>`radius` 0.03 (in UV)<br>`depth` 0.05 (tile widths per height unit)<br>`strength` 1 |
| `edgeWear` | 1 on worn convex edges from a curvature | `input` (required) (a curvature node)<br>`amount` 0.5<br>`breakup` 0.5 (a noise to break the wear up)<br>`contrast` 6 |

Filters (`blur`, `slope`, `normal`, `curvature`, `occlusion`) need their input's neighbours. They evaluate that input once into a whole wrapped image and then read from it. `edgeWear` is pointwise and expects a curvature node as its input. A filter used inside a coordinate node, for example a blurred node that is then warped, is read back from its image with bilinear filtering.

## Worked examples

### Painted bricks

Three `bricks` nodes with equal inputs describe the same bricks: a bevelled height, a mask and a per-brick id. The id gives each brick its own shade. One fractal supplies the mortar tone, a speckle on the brick faces and small pits in the height.

```json
{"op":"generateTexture","name":"Brick","size":1024,"seed":3,
 "nodes":{
  "shape":{"kind":"bricks","count":[4,8],"mortar":0.08,"output":"bevel"},
  "mask":{"kind":"bricks","count":[4,8],"mortar":0.08,"output":"mask"},
  "id":{"kind":"bricks","count":[4,8],"mortar":0.08,"output":"id"},
  "red":{"kind":"variation","input":"#8a3b26","id":"id","value":0.2},
  "grain":{"kind":"fractal","scale":16,"octaves":4},
  "mortarColour":{"kind":"ramp","input":"grain","stops":[[0,"#8d877c"],[1,"#b3ada0"]]},
  "colour":{"kind":"mix","a":"mortarColour","b":"face","t":"mask"},
  "pits":{"kind":"multiply","a":"grain","b":0.08},
  "height":{"kind":"add","a":"shape","b":"pits"},
  "rough":{"kind":"mix","a":0.95,"b":0.8,"t":"mask"},
  "speckle":{"kind":"remap","input":"grain","to":[0.75,1.15]},
  "face":{"kind":"hsv","input":"red","value":"speckle"}
 },
 "outputs":{"color":"colour","height":"height","roughness":"rough"}}
```

### Worn steel

Long scratches in one direction and short ones in every direction are combined with `max`. They polish the metal, lowering its roughness, and dent the height slightly. The colour is a constant and `metallic` is 1.

```json
{"op":"generateTexture","name":"WornSteel","size":1024,"seed":9,
 "nodes":{
  "lines":{"kind":"scratches","count":400,"length":0.2,"width":0.0008,"angle":0,"spread":6},
  "swirl":{"kind":"scratches","count":80,"length":0.06,"width":0.0012,"seed":1},
  "marks":{"kind":"max","a":"lines","b":"swirl"},
  "blotch":{"kind":"fractal","scale":6,"octaves":4,"seed":2},
  "rough":{"kind":"remap","input":"blotch","to":[0.25,0.45]},
  "roughMarked":{"kind":"mix","a":"rough","b":0.15,"t":"marks"},
  "dent":{"kind":"multiply","a":"marks","b":-0.02},
  "height":{"kind":"add","a":"dent","b":0.5}
 },
 "outputs":{"color":"#b4b6b8","metallic":1,"roughness":"roughMarked","height":"height"}}
```

### Wood planks

`rings` stretched along v, turned 90° so the grain runs along the boards, then warped by a low fractal. A stacked `bricks` with one column and six rows cuts the boards and gives each one its own shade. Height is raised only on the boards, so the seams read as gaps.

```json
{"op":"generateTexture","name":"Planks","size":1024,"seed":5,
 "nodes":{
  "boards":{"kind":"bricks","count":[1,6],"bond":"stack","mortar":0.02,"output":"mask"},
  "boardId":{"kind":"bricks","count":[1,6],"bond":"stack","mortar":0.02,"output":"id"},
  "grainLines":{"kind":"rings","count":20,"stretch":12,"distortion":0.6},
  "wobble":{"kind":"fractal","scale":[8,2],"octaves":3},
  "grain":{"kind":"warp","input":"grainTurned","by":"wobble","amount":0.03},
  "wood":{"kind":"ramp","input":"grain","stops":[[0,"#6b4325"],[0.7,"#a3703f"],[1,"#c08a52"]]},
  "boardTone":{"kind":"variation","input":"wood","id":"boardId","value":0.18,"hue":0.005,"saturation":0.05},
  "colour":{"kind":"mix","a":"#2a1c12","b":"boardTone","t":"boards"},
  "lift":{"kind":"multiply","a":"grain","b":0.05},
  "height":{"kind":"mix","a":0,"b":"lift","t":"boards"},
  "heightUp":{"kind":"add","a":"height","b":0.5},
  "grainTurned":{"kind":"rotate","input":"grainLines","angle":90}
 },
 "outputs":{"color":"colour","height":"heightUp","roughness":0.6}}
```

Eight finished presets are in `Examples/Textures/`. They are rusted panel, mossy cobbles, cracked mud, scratched plastic, tree bark, ceramic tile, hull plating and sand dunes. Each script generates the set at 2048², builds a displaced tile and a 3×3 repeat, and renders both. They need a project:

```sh
meridian project create Lab --workspace /tmp/tex --no-remember
meridian run Examples/Textures/CeramicTile.jsonl --workspace /tmp/tex --project Lab
```

The stills land in `Lab/Renders/<Name>.png` and `<Name>-repeat.png`.

## Speed and memory

Point nodes are evaluated a whole row at a time. Filters and the height plane are computed across all cores, row by row. Rows go to the PNG writers in batches of a fixed size, so the compressed streams do not depend on how many threads ran. `TextureGraphTests` checks that one thread and several threads give the same bytes for every map, including EXR and the compressed 2056×2048 case.

The table gives end-to-end times from `meridian run` in a release build on an Apple M5 Ultra with 36 cores. Each time covers evaluation, PNG encoding, writing and registration. Each cell shows the time, then the peak memory.

| Preset | 1024² | 4096² | 8192² |
| --- | --- | --- | --- |
| RustedPanel (fractals, scratches, curvature, edge wear) | 0.06 s, 117 MiB | 1.05 s, 645 MiB | 4.42 s, 2.4 GiB |
| MossyCobbles (cells, blur, occlusion, warp) | 0.09 s, 98 MiB | 1.64 s, 661 MiB | 6.32 s, 2.4 GiB |
| HullPlating (tiles, emission, occlusion) | 0.07 s, 125 MiB | 1.12 s, 737 MiB | 4.68 s, 2.7 GiB |

Cost grows with the pixel count. Each filter in a graph holds one float image of the full size: 256 MiB for a single value at 8192², or 1 GiB for a colour. Use `previewOnly` to see the decoded size of the maps before committing to 8192². A full 8192² colour set with height is about 1.25 GB of decoded pixels with mips.

## Editing in Studio

Meridian Studio includes a visual node editor that reads and writes the exact same `material.json` graphs and calls the exact same `TextureGraph` compiler and renderer as `generateTexture`. Graphs created by an agent can be opened and refined in Studio, and graphs saved or baked in Studio match agent output byte-for-byte.

### Opening the editor

- Click the **Texture Graph Editor** button in Studio's main toolbar.
- Choose **Edit → Texture Graph…** (`⌥⌘G`).
- From the **Materials** library panel, click the graph icon in the header, click the graph button on a focused material, or right-click a material and choose **Edit Texture Graph**.

### Canvas navigation and hotkeys

- **Pan:** middle-drag, `Option`+drag, `Space`+drag, or two-finger trackpad scroll.
- **Zoom:** pinch, scroll wheel, or `Control`/`Command`/`Option`+scroll (`0.25×`…`2.5×`, centered on the pointer).
- **Fit view:** `F` (or the **Fit view** toolbar button).
- **Add node:** click **+ Add Node**, right-click empty canvas space, or press `⇧A` to open the searchable, category-grouped catalog covering every engine node kind.
- **Wire & disconnect:** drag from an output socket on a node's header to any input socket (or any map slot on the rightmost **Output** node). Drag off an occupied input socket to reroute or drop into empty space to disconnect, select a wire and press `Delete`/`Backspace`, or click the **×** button beside the wired chip in the inspector. Self-loops and cycles are rejected inline before connecting.
- **Rename, duplicate & delete:** double-click a node's header (or edit its name in the inspector) to rename it and automatically rewire downstream references. Press `⌘D` to duplicate selected nodes (preserving internal links between duplicated nodes) and `Delete`/`Backspace` to remove them (resetting downstream inputs to safe defaults so no dangling references remain).
- **Local undo / redo:** `⌘Z` and `⇧⌘Z` when the Texture Graph window is active keep up to 128 graph edit states independently of the 3D scene's undo stack.
- **Auto-layout:** click **Auto-Layout** to compute a deterministic left-to-right layered arrangement. Graphs opened without saved coordinates (such as agent-authored `material.json` files) are laid out automatically.

### Inspector, live preview, saving and baking

- **Node inspector:** select a node to edit every input with typed controls (sliders and numeric fields, integer steppers, vector pairs, pickers, toggles, color pickers with linear HDR preservation, and multi-stop ramp editors). Click empty canvas or the **Output** node to edit **Graph Settings** (name, width/height presets `64`…`8192`, seed, `normalStrength`, `exr` map toggles, `surface`, and `physicalMaterial`).
- **Live preview & tiling:** the lower-right preview pane renders the active graph at `256×256` on a background task (debounced during edits) with channel tabs for every connected output plus derived `normal`, and a **2×2 Tile** toggle to inspect seamless edges. Optional `64×64` per-node thumbnails (toggleable from the toolbar) evaluate asynchronously, including for unused nodes and valid subgraphs while another node has a validation error.
- **New & Open:** **New** starts from Blank, Stone / Noise, Brick / Tile, or Wood / Stripes presets. **Open** lists existing `material.json` texture graphs under `@textures` or opens any JSON graph file from disk.
- **Save & Bake Maps:** **Save** (`⌘S`) writes `<textures>/<name>/material.json` in the exact sorted, pretty-printed format used by `generateTexture`, plus a separate `material.layout.json` sidecar for node positions so `material.json` stays untouched for strict decoders and byte-equality checks. **Bake Maps** renders full-resolution PNG/EXR maps off the main thread, writes them beside `material.json`, registers `<name>/<map>` assets into the live scene as a single undoable edit, and optionally creates or updates a matching `VisualMaterial`.

On the first bake, **Create / update material on bake** creates the matching
library material when the name is available. Rebaking fills empty map slots
and disconnects removed outputs that still point to this graph. For example,
remove the height output from `StudioWall` and bake again. Its generated
`StudioWall/height` binding clears. An independently assigned height map,
the artist's clearcoat, transmission, anisotropy and other shading settings
remain in place for every object using the material.

Use scene Undo and Redo to switch between bakes, including the pixels in
files rendered again at the same paths. Undo leaves newly created files in
the library. If another editor changed a file since the bake, Studio stops
before replacing that edit. To change a graph embedded in a paint layer,
use **Edit Texture Graph…** in the [Fill panel](SurfacePainting.md#studio).

### Studio editor limits

- Node positions live in the optional `material.layout.json` sidecar; if deleted, the graph still opens with deterministic auto-layout.
- Baking overwrites differing generated files in `<textures>/<name>` while refusing to overwrite paths registered to a different asset key.
- Validation errors highlight the offending node with a red border and tooltip and pause updating the output preview until fixed, while valid nodes continue showing thumbnails.

## Limits

- `opacity` goes into the colour map's alpha. Materials use it through `alphaCutoff`.
- A map listed in `exr` is registered from its EXR. Its PNG is still written beside it, for other tools, and is not used. Worker drafts (`stageWork`) carry both files.
- Height is stored as 0…1 with 0.5 as neutral. To displace geometry, give the map to `generateMesh` or `displace` with the displacement you want.
- `erode` wears a height map down with water and slumping and gives flow and deposition masks. It has its own section, [Eroded terrain](GeneratedModels.md#eroded-terrain).
- `simplex` noise is a tiling simplex-style noise over a square lattice split into triangles. It is not the reference simplex.
- The `normal` filter and the derived normal map share one convention: green up, the same slope as `generateMaterial`.
