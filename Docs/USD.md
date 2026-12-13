# Exchange scenes and shots as USD

Meridian writes `.usda` text layers and `.usdz` packages, and reads both back. Both directions use only Foundation, so they behave the same on macOS, Linux, Windows and Android. Binary `.usdc` layers are not read. The importer says so and suggests `usdcat -o file.usda` to convert them.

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
| `height` | `displacement` ← Height `r` |
| `alphaCutoff` | `opacity` ← BaseColor `a`, `opacityThreshold` |
| `shading`, physical material, library name | `meridian:shading`, `meridian:physicalMaterial`, `meridian:visualMaterial` |
| View or sequence camera | `Camera` with focal length from `fovY`, `aspect` aperture, clipping range, lens `fStop` and `focusDistance` |
| Sun | `DistantLight "Sun"`; the brightest channel of the radiance becomes `intensity` |
| Entity and scene lights | `SphereLight` with `treatAsPoint`; spots add `ShapingAPI`; `meridian:range` and `meridian:innerAngle` |
| Sky light | `DomeLight "Sky"` with a lat-long EXR of the environment probe |

Animated channels are written only when they change. A static crate keeps a single default transform even in a 600-tick export. Visibility is time-sampled when an entity appears, hides or is spawned mid-shot. Meshes are captured once unless `deforming` is set. In that case cloth, garments, hair, liquids, fracture pieces and skinned or animated models time-sample their points, normals and UVs, and their topology when it changes.

Meridian composes child scale per axis, not as a matrix. Each `xformOp:transform` is therefore the entity's world matrix multiplied by its exported parent's inverse world matrix. Composing the USD stage reproduces Meridian's world placement exactly, even under non-uniform parent scale.

## Import

`importUSD` reads a workspace file, or a project path that starts with `@`:

```json
{"op":"importUSD","source":"Downloads/pier.usdz","name":"Pier"}
{"op":"importUSD","source":"@builds/approach.usda","name":"Shot","parent":"Set","camera":false,"lights":false}
```

`name` is the asset key prefix and the subfolder for written files. Meshes are written to `@models/<name>/*.obj` and textures to `@textures/<name>/*`. A name already used by registered files is refused, so a second import never overwrites the first. All files are written and the import is rehearsed on a copy of the scene before anything commits. On failure the scene is unchanged and the new files are removed. The result lists the entities, materials and assets that were created, the light count, whether a camera or sun was set, and any warnings.

- **Stage:** `upAxis` Y or Z, and `metersPerUnit` (USD's default is 0.01 when unset). Each prim's value is read at `startTimeCode`, or from its default value or first sample. Animation is not imported.
- **Transforms:** `transform`, `translate`, `scale`, `rotateX/Y/Z`, the six `rotateXYZ` orders and `orient`, including `!invert!` and `!resetXformStack!`. Each entity keeps the closest rotation and per-axis scale. Shear, mirroring and units are baked into its mesh, so scale is in metres.
- **Hierarchy:** an `Xform` with exactly one `Mesh` child becomes one entity, which is the layout Meridian exports. Other meshes become their own entities. Pure group `Xform`s and `Scope`s are flattened: their children attach to the nearest ancestor entity, or to `parent` when one is given, and keep their world placement. `customData.meridianId` restores the original ID. IDs that collide with the scene get a `_2` suffix. An invisible prim hides its entity.
- **Meshes:** points, `faceVertexCounts` and `faceVertexIndices`, with `orientation`. Normals are `normals` or `primvars:normals`, with vertex, face-varying, uniform or constant interpolation and optional indices. UVs come from `primvars:st` or another `texCoord2f[]` primvar. Polygons of any size go through the engine's OBJ reader and polygon triangulator. Zero-area faces are skipped with a warning. Identical meshes share one asset.
- **Materials:** each bound `UsdPreviewSurface`, found from the mesh or an ancestor, becomes a library material.
  - Texture `inputs:scale` sets the colour, roughness and metallic factors.
  - Separate occlusion, roughness and metallic maps are packed into one new ORM PNG.
  - `useSpecularWorkflow`, emissive maps and partial opacity are approximated, with a warning.
  - A material equal to an existing library material or preset reuses it.
  - Unbound meshes take a constant `primvars:displayColor`.
  - Textures must be PNG or PPM files at paths relative to the layer, or inside the `.usdz`.
- **Lights:**
  - The first `DistantLight` becomes the sun.
  - `SphereLight` becomes a point light; `DiskLight`, `RectLight` and `CylinderLight` are approximated as point lights. `ShapingAPI` cones become spots, and `exposure` scales the intensity.
  - A light inside an imported entity's `Xform` becomes that entity's light. Other lights join `environment.lights`.
- **Camera:** the first `Camera` becomes the view camera. Its focal length and vertical aperture set `fovY`. Its clipping range and focus distance are converted to metres, and its fStop becomes the lens aperture.

References, payloads, sublayers, inherits, specializes, variant sets, splines, `DomeLight`, `PointInstancer`, skeletons and implicit shapes such as `Cube` and `Sphere` are reported as warnings and skipped. A `.usdz` must have a text root layer, which is its first entry. `usdcat --flatten` rewrites asset paths as absolute paths, which are not read; package with `usdzip` from the original layer instead.

## Round trip

Export, then import into an empty project:

- IDs, parents, world transforms and triangle counts are preserved. The tests compare world matrices to within 1e-5.
- The resolved colour, emission, metallic, roughness and texture pixels are preserved.
- The light position, colour × intensity, range and cone are preserved, as are the sun and the camera.
- Inline looks come back as library materials named `<entity>_<part>`. Library and preset bindings keep their names.
- Generated shapes and models come back as OBJ mesh assets. A model with several parts comes back as one entity per part.
- Bodies, scripts, sounds and other gameplay data are not part of USD, and animation comes back as its first sample.

## Swift API

```swift
let package = try game.exportUSD(USDExportOptions(sequence: "Approach", stride: 4))
try package.write(to: URL(fileURLWithPath: "approach.usdz"))
let report = try game.importUSD(from: URL(fileURLWithPath: "pier.usdz"), assetRoot: projectRoot,
                                options: USDImportOptions(name: "Pier", modelFolder: "Models", textureFolder: "Textures"))
```

`USDPackage.layer` is the root layer text and `files` are its relative texture paths and bytes, for hosts that write files themselves.
