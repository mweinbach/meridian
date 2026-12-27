# Exchange scenes and shots as USD

Meridian writes `.usda` text layers and `.usdz` packages, and reads `.usda`, `.usdz` and (on macOS with `usdcat`) binary `.usdc` layers back. The parser and exporter use only Foundation, so `.usda` and text-layer `.usdz` behave the same on macOS, Linux, Windows and Android. On macOS, when an imported `.usdc` file or `.usdz` root/referenced layer begins with the binary `PXR-USDC` header and `convertBinary` is `true` (default), Meridian runs `usdcat` (located via `xcrun -f usdcat` or `PATH`) into a fresh temporary `.usda` file cleaned up immediately after conversion. On other platforms, when `usdcat` is absent, or when `convertBinary` is `false`, the importer refuses `.usdc` with an error naming `usdcat` and `.usda`.

The [round-trip script](../Examples/USDRoundTrip.jsonl) builds a small harbour scene and exports an animated shot and a packaged model. It then imports both into a fresh project and checks the hierarchy, materials, lights and placement:

```sh
m="$PWD/.build/release/meridian"
ws="$(mktemp -d)"
"$m" run Examples/USDRoundTrip.jsonl --workspace "$ws"
usdchecker "$ws/Harbor/Builds/approach.usda"
usdchecker --arkit "$ws/Harbor/Builds/tug.usdz"
```

Both checks print `Success!`. `usdchecker`, `usdcat`, `usdtree` and `usdzip` ship with Xcode's command-line tools on macOS. They are only used to inspect files; Meridian never needs them.

## Export

`exportUSD` writes the live scene, or the subtree under `root`, to a project path:

```json
{"op":"exportUSD","path":"@builds/approach.usda","sequence":"Approach","stride":4}
{"op":"exportUSD","path":"@builds/tug.usdz","root":"Tug","camera":false}
{"op":"exportUSD","path":"@builds/storm.usda","ticks":600,"stride":2,"deforming":true}
```

- A `.usda` export writes its textures to `<name>_textures/` next to the layer. A `.usdz` export stores the layer and its textures uncompressed, with each file aligned to 64 bytes, as USDZ requires.
- With no `ticks` and no `sequence`, the stage is static and holds the current state.
- `ticks` simulates that many ticks after the current state (up to 216,000), sampling every `stride` ticks (1 to 600).
- `sequence` plays a cutscene from its first tick and samples it to its end, unless `ticks` is shorter.
- Simulation runs on a private `fork()`. The live scene's tick, entities, caches and director are unchanged afterwards, and so is a playing cutscene.
- Exports are deterministic. The same scene and options produce the same bytes.

| Meridian | USD |
| --- | --- |
| Y-up metres | `upAxis = "Y"`, `metersPerUnit = 1` |
| 60 Hz ticks | `timeCodesPerSecond = 60`, `framesPerSecond = 60 / stride`, time codes in ticks from 0 |
| Entity | `Xform` with `xformOp:transform` in its parent's frame and `customData.meridianId` |
| Each rendered draw | `Mesh` (`Geom0`, `Geom1` …) with points, vertex normals, `primvars:st` (V flipped to USD's bottom-left origin), triangles, `doubleSided` |
| Resolved look | `Material` with a `UsdPreviewSurface` and `UsdUVTexture` nodes, shared by identical looks |
| `texture` × `color` | `diffuseColor` ← BaseColor `rgb`, colour factor in `inputs:scale` |
| `orm` × roughness, metallic | One ORM texture; `r`, `g` and `b` drive occlusion, roughness and metallic; factors in `inputs:scale` |
| `normalMap` | `normal` ← Normal `rgb`, scale 2, bias −1 |
| Blended box projection (`uv.blend`) | The mesh on a layout of its own, with the blend baked into `<entity>_color`, `_orm`, `_normal` and `_emission` maps; `"bakeBlend":false` keeps the charts. See [the bake](Materials.md#box-projection-without-seams) |
| `height` | `displacement` ← Height `r` |
| `alphaCutoff` | `opacity` ← BaseColor `a`, `opacityThreshold` (when `opacityMap` is also set, `meridian:opacityMap`) |
| `clearcoatMap`, `opacityMap` (with `alphaCutoff == 0`) | `UsdPreviewSurface` `inputs:clearcoat` / `inputs:opacity` ← `UsdUVTexture` `r` with constant factor in `inputs:scale` |
| `anisotropy`, `anisotropyRotation`, `energyCompensation`, `sheenMap`, `transmissionMap` | Custom attributes `meridian:anisotropy`, `meridian:anisotropyRotation`, `meridian:energyCompensation`, `meridian:sheenMap`, `meridian:transmissionMap` |
| `shading`, physical material, library name | `meridian:shading`, `meridian:physicalMaterial`, `meridian:visualMaterial` |
| View or sequence camera | `Camera` with focal length from `fovY`, `aspect` aperture, clipping range, lens `fStop` and `focusDistance` |
| Camera entity (`cameras`) | `Camera` prim in place of the entity's `Xform`, lens in tenths of a stage unit |
| Animated skinned model (`skeletons`) | `SkelRoot` › `Skeleton` › `SkelAnimation "Motion"`, skinned `Mesh` with `BlendShape` children |
| Modelled shape (`polygons`) | n-gon `Mesh` with creases and corners, or its `catmullClark` cage with `subdivision` |
| Sun | `DistantLight "Sun"`; the brightest channel of the radiance becomes `intensity` |
| Entity and scene lights | `SphereLight` with `treatAsPoint`; spots add `ShapingAPI`; `meridian:range` and `meridian:innerAngle` |
| Area lights | `RectLight` (`width`, `height`), `DiskLight` (`radius`), `SphereLight` (`radius`, `treatAsPoint = 0`) and `CylinderLight` (`length`, `radius`). Animated transform, `inputs:intensity`, `inputs:color`, dimensions, `inputs:shaping:cone:angle` and `meridian:enabled` emit `.timeSamples`; static area lights write plain defaults. |
| Sky light | `DomeLight "Sky"` with a lat-long EXR of the environment probe |

### Shots, loops, ranges and frame rates

These options sample the posed scene at a frame rate and keep only the samples a straight line between their neighbours cannot reproduce:

```json
{"op":"exportUSD","path":"@builds/mane.usda","sequence":"Last shift","shot":"mane","fps":24,"cameras":true}
{"op":"exportUSD","path":"@builds/spin.usda","loop":"Beacon","fps":30}
{"op":"exportUSD","path":"@builds/storm.usda","start":120,"end":600,"fps":24,"tolerance":0.001,"skeletons":true}
```

- `shot` exports one shot of `sequence`, through the shot's camera, exposure, hides and lens. `start` and `end` give a tick range of the sequence, or of the world clock without one. `loop` exports one cycle of a scene loop from its local time 0.
- `fps` (1…60) sets `timeCodesPerSecond`, `framesPerSecond` and the frame grid. Frame *f* is the posed state at tick ⌊*f* × 60 / fps⌋, the tick Meridian's own movie render shows for it, so `startTimeCode` and `endTimeCode` are frames of that clock. A shot from tick 144 to 300 at 24 fps runs from frame 58 to 119. Without `fps`, time codes stay ticks at `stride`.
- `tolerance` (0…1, default 1e-6, relative above 1) bounds the error of each dropped sample, per channel. A static channel becomes one default value. Linear motion keeps its two ends. A held value keeps its last frame before the jump, so USD's linear interpolation still steps. At rates that do not divide 60, such as 24, frames fall on alternating 2- and 3-tick steps. Steady motion then keeps every frame.
- Any of these options samples every channel: transforms (parented ones too), visibility, lights (colour, intensity, range and cone), the sun and sky, the view camera and its lens, and material factors. An entity whose colour, emission, metallic, roughness or cutoff animates gets its own `<entity>_<part>_animated` material with sampled `diffuseColor`, `emissiveColor`, `metallic`, `roughness`, `opacityThreshold`, and texture `inputs:scale`.
- Without these options the writer retains transform samples needed for exact playback on the sampled grid, including the last still pose before a jump. A constant transform remains a single default.

### Cameras, skeletons and polygons

- A parallel camera uses USD's `orthographic` projection. Vertical aperture is the span in tenths of a stage unit. A 6 m span on a metre stage writes `verticalAperture = 60`. Animated heights use aperture samples. USD's projection token is uniform per camera prim, so use separate camera entities for cuts between projection modes.
- `cameras` writes each camera entity as a `Camera` prim with its sampled transform, focal length, gate (`sensorHeightMM`, default 24 mm), `fStop`, `focusDistance` and clipping range. The lens is in tenths of a stage unit, as the schema defines it, so a 50 mm lens is `focalLength = 0.5`. The view or sequence camera switches to the same units. `fStop = 0` means a pinhole. Without `cameras` a camera entity is an empty `Xform` that keeps its placement; it has no mesh either way, as it is never drawn.
- `skeletons` writes each animated skinned model as a `SkelRoot`. It holds a `Skeleton` with every rig joint, its bind and rest transforms, and a `SkelAnimation` named `Motion`. `Motion` holds sampled translations, quaternion rotations, scales and morph `blendShapeWeights`. Skinned meshes are written in bind pose with `primvars:skel:jointIndices` and `jointWeights`, and each morph target becomes a `BlendShape`. `usdrecord` poses them as Meridian does. Without `skeletons`, skinned models stay baked meshes, deforming only with `deforming`.
- `polygons` writes a single-part entity drawn from a modelled shape as polygons, not triangles. These are n-gons with face-varying normals and UVs, `creaseIndices` with `creaseSharpnesses` (10 × crease), and `cornerIndices` where three or more creased edges meet. With `subdivision` too, a stack that ends in `subdivide` writes its cage with `subdivisionScheme = "catmullClark"`, `interpolateBoundary = "edgeAndCorner"`, `faceVaryingLinearInterpolation = "cornersPlus1"` and `meridian:subdivisionLevels`. USD renderers then subdivide to the limit surface that Meridian approximates.

Without these options, animated channels are written only when they change. A static crate keeps a single default transform even in a 600-tick export. Visibility is time-sampled when an entity appears, hides or is spawned mid-shot. Meshes are captured once unless `deforming` is set. In that case cloth, garments, ropes, soft bodies and other [deformables](Deformables.md), hair, liquids, fracture pieces and skinned or animated models time-sample their points, normals and UVs, and their topology when it changes.

Meridian composes child scale per axis, not as a matrix. Each `xformOp:transform` is therefore the entity's world matrix multiplied by its exported parent's inverse world matrix. Composing the USD stage reproduces Meridian's world placement exactly, even under non-uniform parent scale.

## Import

`importUSD` reads a workspace file, or a project path that starts with `@`:

```json
{"op":"importUSD","source":"Downloads/pier.usdz","name":"Pier"}
{"op":"importUSD","source":"@builds/approach.usda","name":"Shot","parent":"Set","camera":false,"lights":false}
```

`name` is the asset key prefix and the subfolder for written files. Meshes are written to `@models/<name>/*.obj` and textures to `@textures/<name>/*`. A name already used by registered files is refused, so a second import never overwrites the first. All files are written and the import is rehearsed on a copy of the scene before anything commits. On failure the scene is unchanged and the new files are removed. The result lists the entities, materials and assets that were created, the light count, whether a camera or sun was set, and any warnings.

- **Stage:** `upAxis` Y or Z, and `metersPerUnit` (USD's default is 0.01 when unset). Each prim's value is read at `startTimeCode`, or from its default value or first sample. Time samples are imported only into a `sequence` (see below).
- **Transforms:** `transform`, `translate`, `scale`, `rotateX/Y/Z`, the six `rotateXYZ` orders and `orient`, including `!invert!` and `!resetXformStack!`. A prim that resets its transform stack is placed at the top of the import, not under the entity above it, so nothing above it in the stage moves it. Each entity keeps the closest rotation and per-axis scale. Shear, mirroring and units are baked into its mesh, so scale is in metres.
- **Hierarchy:** an `Xform` with exactly one `Mesh` child becomes one entity, which is the layout Meridian exports. Other meshes become their own entities. Pure group `Xform`s and `Scope`s are flattened: their children attach to the nearest ancestor entity, or to `parent` when one is given, and keep their world placement. Under a `parent` with uneven scale, the local scale divides the parent's out per axis (a 0.18 gem under a [0.8, 1, 0.8] shelf reads [0.225, 0.18, 0.225]), so the world shape is unchanged. `customData.meridianId` restores the original ID. IDs that collide with the scene get a `_2` suffix. An invisible prim hides its entity, whether it is the `Xform`, its mesh or a flattened group above them. A mesh that is hidden on its own while its siblings show becomes its own entity, because hiding an entity hides everything under it.
- **Meshes:** points, `faceVertexCounts` and `faceVertexIndices`, with `orientation`. Normals are `normals` or `primvars:normals`, with vertex, face-varying, uniform or constant interpolation and optional indices. UVs come from `primvars:st` or another `texCoord2f[]` primvar. Polygons of any size go through the engine's OBJ reader and polygon triangulator. Zero-area faces are skipped with a warning. Identical meshes share one asset.
- **Materials:** each bound `UsdPreviewSurface`, found from the mesh or an ancestor, becomes a library material.
  - Texture `inputs:scale` sets the colour, roughness and metallic factors.
  - Separate occlusion, roughness and metallic maps are packed into one new ORM PNG. So is a shared map with a channel the surface does not connect, unless that channel is white, because Meridian reads all three.
  - An emissive map becomes the material's `emissionMap`, and its `inputs:scale` the emission colour.
  - `useSpecularWorkflow` and partial opacity are approximated, with a warning.
  - A material equal to an existing library material or preset reuses it.
  - Unbound meshes take a constant `primvars:displayColor`.
  - Textures must be PNG, PPM or OpenEXR files at paths relative to the layer, or inside the `.usdz`.
- **Lights:**
  - The first `DistantLight` becomes the sun.
  - `SphereLight` with `treatAsPoint = 1` (or radius `0`) becomes a point light; `ShapingAPI` cones become spots, and `exposure` scales intensity by `2^exposure`.
  - `RectLight`, `DiskLight`, `SphereLight` (positive radius without `treatAsPoint`) and `CylinderLight` become `AreaLight` entities (with `rectangle`, `disk`, `sphere` and `tube` shapes; `inputs:length` maps to `areaLight.width`).
  - A light inside an imported entity's `Xform` attaches to that entity when coincident and un-animated; otherwise it becomes a child or standalone entity. Point lights outside any entity join `environment.lights`.
- **Skeletons and skinning** (`skeletons`, default `true`): a `SkelRoot` with a `Skeleton` (`joints`, `bindTransforms`, `restTransforms`) and skinned `Mesh` prims (`SkelBindingAPI`: `primvars:skel:jointIndices`, `primvars:skel:jointWeights`, `primvars:skel:geomBindTransform` or `skel:geomBindTransform`, optional `skel:joints` palette, `skel:skeleton`, `skel:animationSource`, and `BlendShape` targets) is imported into a Meridian `Skeleton`, a binary `.glb` skinned `Model` (preserving exact `inverseBindMatrices`, up to 8 normalized influences per vertex, and stage `upAxis` / `metersPerUnit` conversion), an `Entity`, and (when a `SkelAnimation` is bound) a `PoseClip` with linear translation, slerped quaternion rotation, scale and morph weight curves. Set `skeletons: false` to fall back to static meshes.
- **Binary `.usdc` helper** (`convertBinary`, default `true`): on macOS, layers beginning with `PXR-USDC` (standalone `.usdc` or `.usdz` root/referenced layers) are converted through `usdcat` into a temporary `.usda` file removed in `defer`. Each reachable crate layer is converted individually. Meridian resolves its authored paths and composes it alongside text layers. An unreferenced binary member does not require conversion.
- **Camera:** the first `Camera` becomes the view camera, with its roll. Its focal length and vertical aperture set `fovY`. Its clipping range and focus distance are converted to metres, and its fStop becomes the lens aperture.
- **Camera entities** (`cameras`): every `Camera` prim also becomes a camera entity. It keeps the prim's placement, focal length, gate, fStop, focus distance and clipping range. The lens is read in tenths of a stage unit, unless that gives a gate outside 1…70 mm. Then it is read in millimetres, as Meridian's default export and many DCCs write it. A lens Meridian cannot hold keeps only its field of view, with a warning. Children of the camera prim attach to the camera entity.
- **Dome light** (`dome`, with `lights`): the first `latlong` `DomeLight` with an `.exr` (RGB, lowercase rgb, `rgba.R/G/B`, or grayscale `Y` via `ImageLayers(exr:)`) or Radiance `.hdr` map becomes `environment.skyLight`. Relative paths resolve beside the `.usda` or inside `.usdz` (with or without leading `./`). Its map is written to `@textures/<name>/sky.hdr` and registered as an environment. Rotation about Y, `color * intensity * 2^exposure` and tint come from the light. Missing, corrupt, unsupported, or out-of-range (`intensity > 10000`) dome lights emit a warning and are skipped without modifying the scene. The map must be 2:1.
- **Animation** (`sequence`): time samples on an imported entity's transform ops, its ancestors' ops up to its parent entity, the `visibility` of the same prims and of its mesh, a camera entity's `focalLength`, `verticalAperture`, `fStop` and `focusDistance`, and an area light's `inputs:color`, `inputs:intensity`, `inputs:exposure`, `inputs:width`, `inputs:height`, `inputs:radius`, `inputs:length`, `inputs:shaping:cone:angle` and `meridian:enabled` become property tracks of a new sequence (`areaLight.color`, `areaLight.intensity`, `areaLight.width`, `areaLight.height`, `areaLight.radius`, `areaLight.spread`, `areaLight.enabled`). Ticks are 60 a second from `startTimeCode` (default the first sample), using `timeCodesPerSecond`. The sequence lasts through `endTimeCode`, which lasts one code like any other, so a stage Meridian exported at 30 fps over 120 ticks comes back 120 ticks long. Without `endTimeCode`, or with one before the last sample, it ends at the last sample. Each sample is a linear key; visibility is a constant `hidden` key. Keys turn the short way round, so rotation and orient ops that turn more than 90° between two samples get keys in between, and ones that turn an entity about a pivot get one every 15°, or every 90° if those would not fit in a track. A turn too long even for that warns. Samples win over a default value, and samples before `startTimeCode` only set the opening pose, with a warning. A channel that stays within 1e-6 of the imported entity gets no track. The sequence gets a camera key at tick 0 from the view camera, and a shot through the first camera entity. The rest pose is the stage at `startTimeCode`. The import is refused before any change if the stage has more distinct sample times than `maxSamples` (default 100,000, at most 1,000,000), runs past 216,000 ticks, or names an existing sequence. A stage with nothing animated warns and creates no sequence. A mesh with its own sampled transform stays a separate editable entity.
- **Polygons** (`polygons`): a mesh with `creaseIndices`, or an authored `subdivisionScheme = "catmullClark"`, becomes a modelled shape over its OBJ asset (key `<asset>_shape`). Creases become `crease` edits on the welded polygon edges, grouped by sharpness / 10, and the scheme becomes a `subdivide` edit of `meridian:subdivisionLevels` levels, or 2 with a warning. Corners are implied by creases in Meridian, so authored `cornerIndices` are reported and dropped. Triangle pairs are recovered as quads, but larger n-gons are triangulated in the asset, so only the cage's quads and triangles survive as editable faces.

Time samples are sorted, a repeated time keeps its last value, and a non-finite time code is a parse error. Inherits, specializes, splines, `DomeLight` (without `dome`), standalone `Skeleton` prims outside a `SkelRoot`, and implicit shapes such as `Cube` and `Sphere` are reported as warnings and skipped.

### Layered stages

[The example](../Examples/LayeredUSD/stage.usda) references the same painted prop twice through a point instancer. Copy the [asset](../Examples/LayeredUSD/asset.usda) and stage together into a workspace folder named `LayeredUSD`. Import the stage with `{"op":"importUSD","source":"LayeredUSD/stage.usda","name":"Stand"}`. The two visible points share geometry and read the material from the prop.

- A reference such as `references = @./asset.usda@</Prop>` places only the named subtree at the referencing prim. Omitting the target uses the file's `defaultPrim`. A path alone, as in `references = </Library/Prop>`, selects a prim in the same layer stack. Payloads load at import. An authored `variants = { string finish = "blue" }` selects the corresponding branch of a `variantSet`. An unselected branch does not load its assets.
- Local values override referenced values. The root is stronger than its `subLayers`, and earlier sublayers are stronger than later ones. An `over` can replace a channel or select a variant while retaining other properties and children. Offsets and positive time scales retime authored samples. Material bindings, shader connections and other targets within a referenced subtree follow it into the destination namespace.
- Resolve files relative to the layer that authored the value. Keep dependencies under the opening file's directory or inside the same USDZ package. A nested file may use `../` within that boundary. Absolute paths and paths that escape it are not read. Missing layers, missing prim targets, and cycles name the affected arc in the import warnings. If there is no importable content, those details appear in the error.
- `PointInstancer` expands each visible occurrence into editable entities. A prototype can itself contain instancers. Transforms compose from the prototype through each point and instancer to the stage. Prototype roots do not draw separately. Copies with the same geometry, UV layout and baked transform share an asset.
- Give `importUSD` a `sequence` to follow sampled positions, quaternion orientations, scales, IDs, prototype indices and visibility. Signed 64-bit `ids` follow points through array reordering. Without IDs, array indices identify points. `protoIndices`, `invisibleIds` and ID membership change at their sample times. Prototype switches create one subtree per used point/prototype pair and switch their visibility. Permanently inactive IDs stay out. Without a sequence, the importer keeps the opening pose and warns about motion it leaves out.
- Time codes cross layer boundaries at the parent-to-child rate ratio, multiplied by the arc scale, then shifted by the offset in the parent clock. The opening stage supplies the axis and units. A reference imports its target's own transform and descendants, excluding any ancestors outside the referenced subtree.
- Invalid samples, missing targets, prototype cycles and unsupported velocity-based motion report the prim path. The importer uses authored poses. Expansion stops before files or entities are committed if it would exceed 128 nested levels, 100,000 generated prims, one million point and mask samples, one million mounted frame samples or one million evaluated entity poses. The sequence's sample, key and track limits still apply.
- A material with `@maps/paint.<UDIM>.png@` uses a shared atlas for its maps. Tile 1001 is at (0,0), 1002 at (1,0), 1011 at (0,1). The importer rescales the mesh UVs and repeats ordinary maps across the grid. Missing cells within the grid are transparent and produce a warning. Atlas images use 8-bit PNG, with at most 16,777,216 pixels per map. Large tiles are reduced to fit. Separate map mips and authored wrap modes are not preserved.

The importer supports a subset of OpenUSD composition. External asset resolvers and package-within-package references are unsupported. For broader composition, export a flattened stage with portable relative paths.

#### Animated prop handoff

Place the [LayeredUSD folder](../Examples/LayeredUSD) in the workspace. The [opening layer](../Examples/LayeredUSD/animated.usda) mounts the [carrier](../Examples/LayeredUSD/parts/carrier.usda) by its default prim, selects the red variant and overrides its stamp texture. Each tray instances two lamps. Tick 30 hands visibility from the first lamp to the second. At tick 60 both show. The 24-code layer plays at half the authored time scale on a 60-code stage starting at code 10.

```jsonl
{"op":"createProject","path":"Delivery"}
{"op":"reset","terrain":false,"seed":5}
{"op":"importUSD","source":"LayeredUSD/animated.usda","name":"Props","sequence":"Carry","lights":false,"camera":false}
{"op":"save"}
{"op":"exportUSD","path":"@builds/carry.usdz","sequence":"Carry","camera":false,"lights":false}
{"op":"createProject","path":"Return","remember":false}
{"op":"importUSD","source":"Delivery/Builds/carry.usdz","name":"Props","sequence":"Return"}
{"op":"save"}
```

The exported stage has one transform per editable entity. Identical static triangle meshes use internal references and each occurrence retains its own material binding. Import resolves point arrays, variant sets and external composition arcs. The round trip preserves the resulting poses and visibility changes. Changing shear and reflections can only be baked at the opening pose and produce a warning.

The portable comparison reads the fixture and the written USDA and USDZ back at five ticks. Run `swift test --filter USDPointAnimationTests`. On macOS the optional `usdcat --flatten` check also compares prototype paths, point arrays, masks and remapped times against OpenUSD.

## Round trip

Export, then import into an empty project:

- IDs, parents, world transforms and triangle counts are preserved. The tests compare world matrices to within 1e-5.
- The resolved colour, emission, metallic, roughness and texture pixels are preserved. An emission map is written as an 8-bit PNG scaled into zero to one, with its brightest value folded into the texture's `inputs:scale`, so a map above one comes back at the same brightness with 8-bit steps.
- The light position, colour × intensity, range and cone are preserved, as are the sun and the camera.
- Inline looks come back as library materials named `<entity>_<part>`. Library and preset bindings keep their names.
- Generated shapes and models come back as OBJ mesh assets. A model with several parts comes back as one entity per part.
- Bodies, scripts, sounds and other gameplay data are not part of USD. Animation comes back as its first sample, or as sequence tracks with `sequence`. A camera entity's focus target comes back as a sampled focus distance.

### Worked example: animated area light round trip

```jsonl
{"op":"createProject","path":"USDDemo"}
{"op":"reset","terrain":false,"seed":3}
{"op":"put","name":"KeyLight","mesh":"cube","position":[-1,3,2],"hidden":true}
{"op":"setAreaLight","name":"KeyLight","shape":"rectangle","color":[1,0.8,0.6],"intensity":2,"width":1.5,"height":1.0}
{"op":"cutscene","name":"pulse","timeline":{"duration":60,"cameras":[{"tick":0,"position":[0,2,6]}],"tracks":[{"target":"entity:KeyLight","path":"areaLight.intensity","channels":[{"keys":[{"tick":0,"value":2,"interpolation":"linear"},{"tick":60,"value":8,"interpolation":"linear"}]}]},{"target":"entity:KeyLight","path":"areaLight.width","channels":[{"keys":[{"tick":0,"value":1.5,"interpolation":"linear"},{"tick":60,"value":3.0,"interpolation":"linear"}]}]}]}}
{"op":"exportUSD","path":"@builds/pulse.usda","sequence":"pulse","start":0,"end":60,"fps":30}
{"op":"createProject","path":"USDDemoBack","remember":false,"discardChanges":true}
{"op":"importUSD","source":"USDDemo/Builds/pulse.usda","name":"Pulse","sequence":"pulseBack"}
```

### Worked example: a stormwatch shot and its camera

[USDShotRoundTrip.jsonl](../Examples/USDShotRoundTrip.jsonl) frames the copper mane in the stormwatch scene through a new `Mane cam` entity (50 mm, f/2), makes the `mane` shot and dollies the camera through it. It exports that shot at 24 fps with camera entities and skeletons, then imports the file into a fresh project as the `Mane return` sequence:

```json
{"op":"exportUSD","path":".build/stormwatch-mane.usda","sequence":"Last shift","shot":"mane","fps":24,"cameras":true,"skeletons":true}
{"op":"createProject","path":".build/stormwatch-mane-return","remember":false}
{"op":"importUSD","source":".build/stormwatch-mane.usda","name":"Mane","cameras":true,"sequence":"Mane return"}
```

Run it from the repository root, because the scene loads its assets from `Examples/`. Delete `.build/stormwatch-mane-return` before running it again:

```sh
swift run meridian run Examples/USDShotRoundTrip.jsonl
usdchecker .build/stormwatch-mane.usda
usdrecord --frames 58:119x30 --camera /World/Mane_cam .build/stormwatch-mane.usda mane_###.png
```

Run it from the repository root. It will not overwrite an earlier run: remove `.build/stormwatch-mane-return` before running it again.

The stage spans frames 58 to 119 at 24 per second. The re-imported `Mane cam` has its 50 mm lens and f/2. Its dolly and focus pull are tracks of `Mane return`, which runs 153 ticks with one shot through `Mane cam`. Moving parts such as the bell clapper and the corona come back as position and rotation tracks.

## Swift API

```swift
let package = try game.exportUSD(USDExportOptions(sequence: "Approach", stride: 4))
var shot = USDExportOptions(sequence: "Last shift")
shot.shot = "mane"; shot.frameRate = 24; shot.cameras = true; shot.skeletons = true
try game.exportUSD(shot).write(to: URL(fileURLWithPath: "mane.usda"))
var back = USDImportOptions(name: "Mane")
back.cameras = true; back.dome = true; back.sequence = "Mane return"; back.polygons = true
try package.write(to: URL(fileURLWithPath: "approach.usdz"))
let report = try game.importUSD(from: URL(fileURLWithPath: "pier.usdz"), assetRoot: projectRoot,
                                options: USDImportOptions(name: "Pier", modelFolder: "Models", textureFolder: "Textures"))
```

`USDPackage.layer` is the root layer text and `files` are its relative texture paths and bytes, for hosts that write files themselves.

## Measured release speeds (Apple silicon)

- `UsdSkel` export, import (3-joint articulated rig, inverse bind matrices, skin weights, blend shape, 30-frame `PoseClip`), and 5-tick pose comparison plus Z-up centimetre `geomBindTransform` import: ~5 ms.
- Animated `UsdLux` area lights round trip (`RectLight`, `DiskLight`, `SphereLight`, `CylinderLight` + static `RectLight`, 60 ticks at 30 fps) and 5-tick comparison: ~2 ms.
- `DomeLight` ZIP-compressed OpenEXR import from disk and `.usdz` (plus missing/corrupt/out-of-range validation): ~27 ms.
- Binary `.usdc` auto-conversion via `/usr/bin/usdcat` (direct `.usdc`, `.usdz` with `.usdc` root, and `.usdz` with a referenced `.usdc` layer): ~677 ms total (dominated by external `usdcat` process launch).
