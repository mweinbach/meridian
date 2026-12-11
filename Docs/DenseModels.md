# Dense models from a compact recipe

Use `generateMesh` to build an indexed GLB in the current Meridian project. The MCP request contains dimensions and a sampling grid. Meridian builds the vertices and UInt32 indices locally, displaces the surface from a texture when requested, then registers the finished model for `put`. The same operation runs through the CLI and inside a [worker draft](ParallelAuthoring.md).

## Try the mooring

[DenseModels.jsonl](../Examples/DenseModels.jsonl) builds a granite quay, a pair of turned capstans with a wrapped mooring line, and a close view over the sea. The granite alone has 2,097,152 triangles. The [4,096 × 4,096 material](HighResolutionTextures.md) contains color, normal, packed occlusion/roughness/metalness and a 16-bit height field. The three levels of refinement on the swept rope turn 9,184 triangles into 587,776. Its own height map gives the twisted strands a raised silhouette.

Run this in a fresh project. The last command uses Metal. To render on the CPU, change `"backend":"metal"` to `"backend":"software"` in the copied script.

```sh
m="$PWD/.build/release/meridian"
ws="$(mktemp -d)"
"$m" project create Quay --workspace "$ws" --folder models=Art/Models
cp Examples/DenseModels.jsonl "$ws/Quay/Scripts/DenseModels.jsonl"
"$m" run @scripts/DenseModels.jsonl --workspace "$ws" --linked
"$m" call assetInfo '{"name":"Quayside"}' --workspace "$ws"
echo "$ws/Quay/Renders/Mooring.png"
```

The close view uses `environment.geometryError: 0` to draw the full mesh. Set it to `1` for the default raster error budget. See [geometry detail](GeometryDetail.md) for near and far views. Collision remains a separate choice. A finely displaced render mesh does not add a rigid body or turn every triangle into a physics collider.

## Check the cost before writing

Send this as the `arguments` of an MCP `generateMesh` call. A new connection should call `projectOverview` first. For the CLI, use `meridian call generateMesh` followed by the quoted JSON and `--project` or `--workspace`.

```json
{"name":"Float","form":"sphere","radius":0.6,"segments":2048,"rings":1024,"triangleBudget":4200000,"previewOnly":true}
```

The estimate counts 2,100,223 vertices and 4,190,208 triangles. It validates the allocation and recipe, including the texture key. It skips tessellation, displacement checks on individual triangles, file writes and scene changes. Remove `previewOnly` to build the model. A stand-alone CLI call needs `--save` to persist its registration. In an MCP session use `save` once after the edits.

| Result | Meaning |
| --- | --- |
| `vertices`, `triangles` | Source geometry including vertices split for UVs |
| `meshBytes` | Vertex and index array payload in memory |
| `bufferBytes` | Packed position, normal, UV and index bytes in the GLB |
| `heightLOD` | Fractional mip level sampled for displacement, when present |
| `fileBytes`, `lower`, `upper` | Actual file length and local bounds in metres after a build |

A 2,048 × 2,048 plane reaches the single-model limit of 8,388,608 triangles. Its binary payload is 235,012,128 bytes. On a target with a 48-byte vertex stride its mesh payload is about 288 MiB. These counts exclude source textures, alternate detail levels, temporary construction buffers and GPU copies. Pick a smaller `triangleBudget` for parallel workers. Oversize triangle requests fail before tessellation.

## Build true relief

```jsonl
{"op":"generateMaterial","name":"Granite","pattern":"granite","size":1024,"seed":731,"heightMap":true,"relief":0.4}
{"op":"generateMesh","name":"Plinth","form":"plane","span":[2,1],"segments":512,"rings":256,"uvScale":[2,1],"heightMap":"Granite/height","displacement":0.03125}
{"op":"put","name":"Plinth top","mesh":"Plinth","material":"Granite","surface":"stone"}
{"op":"save"}
```

The first command writes a linear height map and registers it as `Granite/height`. A map imported as `height` also uses linear values. On an existing color texture `generateMesh` samples the decoded linear color. Choose `red`, `green`, `blue`, `alpha` or `luminance` with `channel`. The default is red. The offset along each source normal is `(clamp(sample, 0, 1) − midpoint) × displacement`. The default midpoint is 0.5 and a supplied map defaults to 0.01 m of total displacement. A negative value inverts the relief.

The example uses a one-metre tile. At that scale 0.03125 m matches the generated height field to a normal map at relief 1. Decrease the normal strength when the geometry already carries the broad shape. The engine filters the source map to the coarser of the two grid intervals and rebuilds area-weighted normals on the displaced triangles. Geometry at smooth UV seams shares height and normal. Displaced faces that collapse or reverse relative to the source normals cause the build to fail. This local check does not detect all self-intersections.

## Choose a surface

`segments` and `rings` count intervals along U and V, each up to 16,384. The default is 256 U intervals. Dimensions are in metres.

| Form | Dimensions and layout |
| --- | --- |
| `plane` | `span:[width,depth]`, default `[1,1]`. Centered on XZ, faces +Y. At least one interval on each axis. V intervals default to U. |
| `sphere` | `radius`, default 0.5. At least three segments and two rings. V intervals default to half the U count. |
| `torus` | `radius` measures to the tube centerline. `tubeRadius` defaults to 0.1 and must fit inside the major radius. At least three intervals on each axis. V intervals default to one quarter of U. |
| `lathe` | `profile` takes 2 to 256 bottom-to-top `[radius,Y]` points. Only endpoints may touch the axis. Nonzero endpoints get caps. Use at least three segments and one V interval per profile edge including caps. Additional rings follow arc length. |

On surfaces of revolution, increasing U turns about +Y, from the seam at −Z. Use whole U repeats when displacing any closed shape, plus whole V repeats for a torus. A pole keeps one UV per wedge and uses their average displacement. `uvScale` affects both the map sampling and the exported chart.

## Refine an existing model

Use `form: "refine"` with a registered shape, mesh or model key. Supply a distinct output name and choose a zero-based `part` for multi-part models. Use `levels` instead of `segments` or `rings`. This example refines a static copy of the capstan in the mooring project.

```jsonl
{"op":"generateMesh","name":"Casting","form":"refine","source":"Capstan","part":0,"levels":2,"triangleBudget":3000000,"previewOnly":true}
{"op":"generateMesh","name":"Casting","form":"refine","source":"Capstan","part":0,"levels":2,"triangleBudget":3000000}
{"op":"assetInfo","name":"Casting"}
```

Each level splits a face into four, so the example goes from 183,552 to 2,936,832 triangles. The default is one level. Zero keeps the original topology for displacement. Up to eleven levels fit when the source is small enough. Linear subdivision preserves the source silhouette until you apply a height map. Topology and UVs come from the rest pose. The original rig, animation and project assets stay intact.

Preflight counts the distinct source edges, so a UV split or hard crease counts toward the vertex budget. The builder lays out each refined triangle directly, retaining the original vertices at their existing indices. It shares edge samples between incident faces.

When displacing an irregular chart, the mip estimate uses its average UV area per output triangle. Exact matching positions on split manifold boundaries share displacement. Separate authored normals keep sharp edges. Use a single connected part for a continuous relief surface, since separate model parts have no shared edge data.

Use `put.material` for editable PBR maps. The generated file contains a neutral material so multiple instances can use different finishes. To bake the current materials and attached parts into a standalone GLB, use `exportModel` on the entity with a distinct destination path and keep the total within the importer's geometry limits. For arbitrary indexed triangles use `writeMesh`, or import a prebuilt GLB.

## Swift

```swift
import Meridian

let field = try Texture2D(data: heightPNG, sRGB: false)
let recipe = try DenseMeshRecipe(
    form: .plane(span: V2(2, 1)), segments: 512, rings: 256,
    uvScale: V2(2, 1),
    relief: .init(map: field, displacement: 0.03125),
    triangleBudget: 300_000
)
print(recipe.triangles, recipe.meshBytes)
let mesh = try recipe.build()
let model = Model(parts: [.init(mesh: mesh, material: Material())])
```

Run `swift test --filter DenseMesh` for topology, mip filtering, budget, GLB round-trip, MCP and isolated-worker checks.

For a combined 8K texture and 8,388,608-triangle draw, run the [full-detail residency comparison](HighResolutionTextures.md#test-full-geometry-and-texture-residency-together).

## Measured costs

These were single runs on an Apple M5 Ultra with a release build on December 10, 2026 UTC. Each row used a separate CLI process. Wall time includes launch and file I/O. Peak resident memory comes from `/usr/bin/time -l`. A fresh process can still benefit from the operating system's file cache.

| Operation | Source triangles | Wall time | Peak resident memory |
| --- | ---: | ---: | ---: |
| Create and save a 2,048 × 2,048 plane | 8,388,608 | 0.41 s | 575.0 MiB |
| Reopen that project and inspect the plane | 8,388,608 | 0.49 s | 574.0 MiB |
| Refine the built-in cube nine times and save | 3,145,728 | 0.17 s | 234.5 MiB |
| Reopen that project and inspect the cube | 3,145,728 | 0.19 s | 232.7 MiB |
| Run all 49 mooring commands including material generation and rendering | 3,232,940 drawn | 2.08 s | 1,366.3 MiB |
| Reopen the saved mooring and render the same frame | 3,232,940 drawn | 1.22 s | 1,302.8 MiB |

The plane file was 235,013,284 bytes. Packing the planned glTF views directly into one output buffer reduced measured peak resident memory for the same asset from 927.3 to 575.0 MiB. Both files had the same SHA-256 digest.

The five generated mooring GLBs contained 2,893,624 triangles in 81,202,404 bytes. Instances, procedural shapes and sea geometry brought the rendered view to 46 draws. Metal rendered at 2,880 × 1,800 and saved a 1,920 × 1,200 PNG. All 21 sampled textures fit at full resolution. The original and reopened PNGs were byte-identical, with SHA-256 `0283cfa7b8685ce7c81bae439c2cd58264a94aa9ce7f9c1ba154dcac6eef16e8`.
