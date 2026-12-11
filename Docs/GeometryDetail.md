# Choosing detail for dense meshes

The rasterizers choose an immutable mesh for each camera and instance. Close shots keep the original triangles. A distant object can use fewer triangles when the projected movement of its vertices fits a pixel budget. Inspection, triangle picking, glTF export, ray tracing and physical contacts retain the source geometry.

## Compare the same model at three distances

Run [GeometryDetail.jsonl](../Examples/GeometryDetail.jsonl) from the repository root with a release build. The example uses Metal and writes a GLB, a scene and six binary PPM images into a new directory. The workspace stays separate from the linked project.

```sh
ws="$(mktemp -d)"
.build/release/meridian run Examples/GeometryDetail.jsonl --workspace "$ws"
echo "$ws"
```

The recipe creates a 1 m radius sphere, saves it and reloads its GLB. It checks the number of visible triangles in the 960 × 540 camera pass after every render. A filename ending in `-0.ppm` uses the full mesh. The paired `-1.ppm` uses a one-pixel tolerance. The same operations are available through MCP using each line's `op` as its tool name.

| Camera distance | Source triangles | Selected triangles | Pixels with any changed RGB channel | Largest channel change out of 255 |
| --- | ---: | ---: | ---: | ---: |
| 2.8 m | 1,048,576 | 1,048,576 | 0 | 0 |
| 19 m | 1,048,576 | 181,072 | 54 | 1 |
| 55 m | 1,048,576 | 12,856 | 64 | 17 |

These are measurements of the complete tone-mapped images on Apple M5 Ultra. Each pair has 518,400 pixels. The smooth sphere is a projection test. For actual texture displacement and a close view of a mooring, see [dense model authoring](DenseModels.md).

To count channel differences, run the following in the same shell with Node.js available.

```sh
node - "$ws" <<'JS'
const read = require("node:fs").readFileSync
function rgb(distance, error) {
  const bytes = read(process.argv[2] + "/sphere" + distance + "-" + error + ".ppm")
  return bytes.subarray(bytes.indexOf("\n255\n") + 5)
}
for (const distance of [2.8, 19, 55]) {
  const a = rgb(distance, 0), b = rgb(distance, 1)
  let changed = 0, largest = 0
  for (let i = 0; i < a.length; i += 3) {
    const delta = Math.max(...[i, i+1, i+2].map(j => Math.abs(a[j] - b[j])))
    if (delta) changed++
    largest = Math.max(largest, delta)
  }
  console.log({distance, changed, largest})
}
JS
```

## Set the tolerance

In Studio, edit **Mesh error · px** in **Environment**. The viewport reports the triangle count for the chosen internal resolution. Use `environment` with `geometryError` from 0 to 16 in an agent script. Zero selects the full source. Set the field to `null` to restore the one-pixel default. Larger values allow coarser shapes and more visible changes during a camera move.

```jsonl
{"op":"assetInfo","name":"Casting"}
{"op":"environment","geometryError":0.5}
{"op":"render","width":1920,"height":1080,"backend":"metal"}
{"op":"inspect","path":"/frame/triangles"}
```

`assetInfo.parts` reports original counts. Each part's `levels` array gives the additional vertex and triangle counts and cumulative error in model units, finest first. The renderer uses the nearest depth of the oriented bounds, field of view, distance from the optical axis and largest scale factor. A bounds intersection with the near plane keeps full detail. Reflections use their own lens position and raster height. A shadow cascade admits at most one tenth of a shadow texel of displacement. Casters can contribute even when the camera cannot see them.

In Swift, use `scene.visibleDraws(aspect: settings.renderAspect, height: settings.renderHeight)` to inspect raster choices. Omit the height for source geometry. The selected draw counts describe the main pass before clipping, including any ranges the software renderer can subsequently skip. They exclude shadow and reflection passes.

## Import and memory

Static GLB, glTF and OBJ imports prepare eligible opaque parts with at least 131,072 triangles. Native meshes go through the same preparation on registration. Call `mesh.preparingDetail()` explicitly when assembling a render scene by hand. Preparation shares the original vertex and index storage. It happens once per imported asset, outside the frame loop.

The importer decodes positions, normals and UVs into the final Swift vertex array. Unskinned identity nodes without morphs reuse that array directly. For a dense mesh, two 32-bit work arrays store the cluster assignments and boundary information. The persistent payload of reduced vertices, indices and spatial bounds is limited to half the source payload or 32 MiB per eligible part, whichever is smaller. These figures exclude the source buffers, allocator overhead, textures and GPU copies.

Each reduction joins adjacent indexed vertices inside a cell. Open manifold boundaries stay pinned, including split normals and UV charts. On a displaced height field, the engine groups vertices in the supporting plane and measures the error in all three dimensions. This avoids slicing ridges into separate layers. A fully collapsed disconnected shell stops the reduction. Each accepted level must at least halve both vertex and triangle counts.

Separate flat corners may prevent reduction altogether. A material change to a cutout or a specialized shader selects the source mesh. Skins, animated glTF scenes, cloth and liquid surfaces do not reuse static bounds after deformation.

The error bound covers vertex displacement. It does not bound a change in highlight intensity, UV derivatives or color. The renderer switches whole parts at the threshold. Check hard specular surfaces and extremely thin geometry during camera motion. Keep `geometryError` at zero when exact topology is needed in the image.

## Animated control meshes

`refineModel` is an offline CLI and MCP operation for self-contained GLBs. A selected triangle gets four children. Adjacent triangles share edge vertices. The midpoint of a smooth interior edge follows a cubic curve constrained by the two endpoint normals. Open boundaries stay linear so UV charts and neighboring materials continue to meet. Skin weights merge by joint identity and retain the strongest four influences. The authoring pass refines each expression in its own shape before subtracting the refined rest pose.

The midpoint offset is bounded by one eighth of the smaller altitude of the two adjacent triangles, using the longest side of each as its base. Meridian applies the same bound after skinning, for individual attachment queries and for vertices moved by the garment simulation. Pinned vertices stay fixed. A control triangle can still fold against another part of the garment.

Run the following in a Breakwater project copy. The first command checks the growth against the requested budget. The second writes a new asset with the original maps. The [character workflow](../Examples/Breakwater/Scripts/Character/README.md) additionally generates the high-resolution skin, iris, knit, canvas, leather and brass channels.

```jsonl
{"op":"refineModel","source":"@models/Mara/Mara.control.glb","path":"@models/Mara/Study.glb","parts":[0,2,3,4,5,20,21,24,25,26,35,39],"triangleBudget":1100000,"previewOnly":true}
{"op":"refineModel","source":"@models/Mara/Mara.control.glb","path":"@models/Mara/Study.glb","parts":[0,2,3,4,5,20,21,24,25,26,35,39],"triangleBudget":1100000,"registerAs":"Study"}
{"op":"assetInfo","name":"Study"}
```

Part numbers are zero-based in the GLB's mesh and primitive order. The selection supports indexed triangles with normals, an optional UV chart, optional four-weight skinning and position or normal morphs. Each edited accessor needs its own dense buffer view. Shared, interleaved and sparse **selected** attributes require a separate packing pass. The rest of the model can keep its existing storage. The triangle budget counts all file primitives, including unselected ones.

The preview also reports `sourceImages`. Each entry includes its zero-based image index, optional label, PNG dimensions when available, all material bindings, and whether the image can be replaced. The image number can differ from the texture and primitive numbers. For example, Mara’s image 13 supplies base color to the gloves, pull tab and boots.

To substitute just the iris, run the following after placing a compatible PNG in the project texture folder. The original bindings select the transfer function for each map. Keep the UV layout and packed channel meanings consistent. Replacements apply to every user of that image, including materials outside the geometry selection. The agent validates the replacement PNGs and a registered rig’s dependencies before writing.

```jsonl
{"op":"refineModel","source":"@models/Mara/Mara.control.glb","path":"@models/Mara/Eye-study.glb","parts":[2,3],"replaceImages":[{"index":3,"path":"@textures/Mara-study/3.png"}],"registerAs":"Eye study"}
```

The [worker check](../Examples/VerifyMara.mjs) runs the full 16-map version from an isolated project. Both the CLI and the `refineModel` MCP tool accept these fields. Omit `op` in MCP arguments.

Standard viewers see the complete refined geometry. In Meridian, `extras.meridianControlVertices` lets the importer recover the original triangles and the original vertex prefix on a skinned part. Before posing, the camera distance, lens, scale and largest rest-pose midpoint displacement determine whether every refined part can switch together. This uses a 1080-line angular reference and the scene's geometry tolerance. It is an estimate for animated surfaces. Set `geometryError:0` to force full geometry. Physics and garment anchors use the same source vertices at either draw detail.

Metal 4 shares immutable index buffers across poses. When vertex data changes on a known topology, each submission slot reuses its own vertex storage after the previous GPU work in that slot completes. Shadow, reflection and main passes read the same upload. A second pose of the same rig in one submission gets independent storage. Static geometry keeps the normal shared cache.

## Measured raster cost

The following release measurements used an Apple M5 Ultra. The `profile` render timer covers rendering and HDR readback. It excludes asset generation, GLB decoding, level preparation, shader warmup, scene construction, audio and simulation. These are small controlled scenes, so they do not predict whole-game frame rates.

| Fixture | Comparison | Median render time |
| --- | --- | ---: |
| 15 spheres, Metal at 960 × 540 | 15,728,640 triangles, full detail | 0.868 ms |
| Same camera and instances | 572,040 triangles, automatic | 0.472 ms |
| 16 m floor, software at 480 × 270 | 2,097,152 triangles, before range rejection | 7.607 ms |
| Same full-resolution floor | Conservative range rejection | 1.883 ms |

The Metal rows give the median of three run medians per setting, each with 12 warmup frames and 72 measured frames. The timings for a single sphere overlapped on this GPU. The larger test isolates the effect of repeated geometry. The floor rows average two run medians, each with two warmup frames and six measured frames, before and after adding range rejection. In a separate check the full floor and a matching 3 × 2 m crop produced identical HDR fingerprints and all 129,600 output pixels matched.

The CPU pass groups original index runs into blocks of 256 triangles and bounds 32 adjacent blocks together. It rejects groups outside the lens, joins contiguous visible spans in source order and transforms only their vertex intervals. A disordered mesh falls back to a linear pass if the intervals would transform more vertices than the source contains. This exact rejection remains active at zero mesh error. Metal and GL use whole draws. Waterline queries reuse the same bounds to exclude dry or distant parts of the original surface.

### Reproduce the timing fixtures

Run the sphere example above first. This short Node script writes native JSONL commands into the same temporary workspace. The two floor meshes have identical spacing. The small patch covers the complete view and serves as a control. The pre-rejection row describes the earlier implementation. The current build always uses the conservative range test on eligible static software draws.

```sh
node - <<'JS' > "$ws/timing.jsonl"
const send = (op, fields) => console.log(JSON.stringify({op, ...fields}))
send("load", {path:"Detail.scene.json", details:false})
send("environment", {sunColor:[0,0,0], fogDensity:0})
send("camera", {position:[0,0,47], pitch:0, yaw:0, fovY:0.9})
for (const y of [-1,0,1]) for (const x of [-2,-1,0,1,2]) {
  send("put", {name:x || y ? "orb-" + x + "-" + y : "Sample", mesh:"Casting",
    position:[4*x,4*y,0], color:[0.3,0.18,0.12], roughness:0.44, emission:[0.12,0.08,0.04]})
}
for (const geometryError of [0,1,1,0,1,0]) {
  send("environment", {geometryError})
  send("profile", {backend:"metal", width:960, height:540, warmup:12, frames:72})
}
send("reset", {terrain:false})
send("generateMesh", {name:"Ground", form:"plane", span:[16,16], segments:1024, rings:1024, path:"Plane.glb"})
send("generateMesh", {name:"Patch", form:"plane", span:[3,2], segments:192, rings:128, path:"Patch.glb"})
send("environment", {sunColor:[0,0,0], fogDensity:0, geometryError:1})
send("camera", {position:[0,1.5,0], pitch:-1.5707963, yaw:0, fovY:0.95})
for (const mesh of ["Patch","Ground","Patch","Ground"]) {
  send("put", {name:"Floor", mesh, position:[0,0,0], color:[0.5,0.2,0.15], emission:[0.1,0.05,0.03]})
  send("profile", {backend:"software", width:480, height:270, warmup:2, frames:6})
}
JS
.build/release/meridian run "$ws/timing.jsonl" --workspace "$ws"
```
