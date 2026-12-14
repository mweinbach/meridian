# High resolution textures and displacement

Use `generateMaterial` to make a matching color, tangent normal and occlusion, roughness and metalness (ORM) set. Add `"heightMap":true` when a mesh needs actual relief. The height channel and normal gradients come from the same periodic field. A seed and a recipe reproduce the same texels, including across worker boundaries.

## Plan the material

Run `generateMaterial` with `previewOnly` before an expensive bake. It validates the recipe, checks the output paths against the project and returns the mip count and logical CPU pixel bytes. It leaves the project, files and live asset set unchanged.

The 8K dry run at the start of the example returns `mipLevels: 14` and `pixelBytes: 1252698790`. Use `bytesByMap` when assigning parallel workers. Multiple objects can share a single texture.

| Square map | Mip levels | Color, normal and ORM combined | Optional height | All four |
| --- | ---: | ---: | ---: | ---: |
| 4096 | 13 | 256 MiB | 42.7 MiB | 298.7 MiB |
| 8192 | 14 | 1024 MiB | 170.7 MiB | 1194.7 MiB |

These numbers cover CPU pixel data. Allow extra space for the PNG files, decode buffers, geometry and GPU textures. A full GPU copy of an 8K color, normal and ORM set takes another 1 GiB before driver alignment. To bound the Metal raster renderer's texture memory, set [the texture budget](TextureResidency.md) with `environment.textureBudgetMiB`. This changes which mips reach the GPU and retains the CPU originals. Use a smaller package to reduce both.

An emission map is a fifth map on the same terms. In the Metal rasteriser it takes part in texture residency like the colour map. The path tracers are not bound by the budget and read it at full detail. An emission map kept as OpenEXR (`generateTexture` with `"exr":["emission"]`, or an `.exr` registered with `asset`) holds 16 bytes per pixel in memory instead of 4, so an 8192 square one is 1365 MiB with its mips. Keep bright signs and panels small, or let `emissionStrength` carry the brightness of an 8-bit map.

## Build a metre of granite

Send these commands through one connected [Meridian session](AgentProjects.md) in a fresh project. The first command checks the cost of 8K. The remaining commands build a 4K set and render a grazing-angle detail at 928 × 522. A CLI script takes the JSONL as written. In MCP, use each `op` as the tool name and send the other fields as arguments. Choose `software` for the render backend on a machine without Metal.

```jsonl
{"op":"generateMaterial","name":"Slate","pattern":"granite","size":8192,"seed":47,"heightMap":true,"previewOnly":true}
{"op":"generateMaterial","name":"Slate","pattern":"granite","size":4096,"seed":47,"heightMap":true,"relief":0.55}
{"op":"assetInfo","name":"Slate/color"}
{"op":"assetInfo","name":"Slate/height"}
{"op":"generateMesh","name":"Shelf","form":"plane","span":[1,1],"segments":512,"rings":512,"heightMap":"Slate/height","displacement":0.03125}
{"op":"put","name":"Rock","mesh":"Shelf","material":"Slate","surface":"stone","position":[0,0,-1]}
{"op":"previewAsset","name":"Slate","width":640,"png":"@renders/Slate.png"}
{"op":"camera","position":[0,0.088,-0.59],"pitch":-0.407,"yaw":-0.19,"fovY":0.57,"near":0.01}
{"op":"environment","sunDirection":[-0.75,0.31,-0.71],"sunColor":[3.9,3.62,3.22],"fogDensity":0}
{"op":"render","backend":"metal","width":928,"height":522,"png":"@renders/SlateDetail.png"}
{"op":"save"}
```

`Slate.png` shows a material ball. In `SlateDetail.png`, the [displaced mesh](DenseModels.md) has 524,288 triangles. The 512 intervals per side sample mip 3 of the 4096-pixel height map. The finer texture levels remain available for shading. Inspect the source map with `previewAsset` on `Slate/height`. The grayscale values cluster around mid-gray because this map stores signed relief.

The material lives under `@textures/Slate`. Each PNG is a project asset. The `material.json` recipe stays beside them. Repeating a command against identical files reuses them. Set `overwrite` to replace a differing output under its own asset key. A path in use by another texture key is protected. Regenerating a set with an existing `Slate/height` also regenerates that height map unless `heightMap` is explicitly false. Rerun `generateMesh` to bake a changed field into existing geometry.

- `color.png` stores sRGB pigment. The CPU decodes to linear light before interpolation and reduction. Metal and GL use a hardware sRGB format for the packed map.
- `normal.png` stores tangent-space XYZ in linear RGB, remapped from −1…1 to 0…1. `relief` controls this map's strength. At full geometry density, use a lower strength to avoid exaggerating slopes already present in the mesh.
- `orm.png` stores occlusion in red, roughness in green and metalness in blue, all linear.
- `height.png` is a linear, unsigned 16-bit grayscale PNG. The stored value is `0.5 + h / 8` for procedural height `h`. A `generateMesh` displacement of `0.03125` m per height unit and midpoint `0.5` matches the central difference used by a strength-one normal map on a one-metre square tile. Multiply by the tile width in metres for another scale. `relief` leaves geometric heights unchanged. Import external linear displacement with `kind: "height"`.

`assetInfo` reports the base dimensions in `pixels`, CPU storage in `pixelFormat`, the count in `mipLevels` and logical bytes in `pixelBytes`. In Swift, use `texture.sample(uv, lod:)` or `texture.levels[mip][index]` for individual samples. Reading the legacy `level.pixels` property on a compact image explicitly materializes a full linear floating-point array.

## Choose a resolution

`generateMaterial` and `bakeORM` accept 64 through 8192 pixels per side. `paintTexture` accepts independent widths and heights from 1 through 8192. High resolution surface patterns add fine material-specific noise while retaining the large-scale UV pattern. The iris uses its fixed 30 mm chart at all resolutions.

Large 8-bit PNGs, binary 8-bit PPMs and supported JPEG model textures with at least 4,194,304 texels keep byte-packed RGBA mip chains. This includes 2048 × 2048 maps. Smaller images retain the original floating-point path. Linear grayscale 16-bit PNGs without a transparency key use one 16-bit value per texel. HDR inputs and raw float textures retain their range. Mip filtering handles partial edges of odd dimensions and alpha-tested coverage. PNG compression uses system zlib where available for large authored textures. The portable path writes stored DEFLATE blocks and reads compressed PNGs in Swift. Encoded file sizes can differ across platforms.

Procedural baking uses at most four workers with disjoint scanline bands and one halo row above and below each band. A plain vector decal composites four samples per pixel. Its high resolution output retains only the current scanline of working samples. `bakeORM` traces visibility per mesh vertex, rasterizes into a float atlas and grows the four-pixel chart gutter with one row of history. For very dense geometry, check cost with a low ray count first because traced rays scale with vertex count.

Package the same scene for a smaller device with `{"op":"packageScene","path":"@builds/Compact","maxTexture":1024}`. The cook uses existing mips and preserves linear height precision. The source maps are unchanged.

## Measurements on Apple M5 Ultra

Each row is one cold process in a release build. The timed MCP session initialized the server, created a fresh project, estimated the four-map granite recipe above, generated it, reread all four PNGs into their mip chains, issued four `assetInfo` queries and saved the scene. The timer excluded mesh generation and rendering. Both estimates matched the registered pixel bytes exactly.

| Side | Wall time | Four PNGs | Peak process footprint |
| --- | ---: | ---: | ---: |
| 4096 | 1.69 s | 94.26 MiB | 510.63 MiB |
| 8192 | 6.00 s | 330.34 MiB | 1773.80 MiB |

For a second run, set the material size to 8192, both mesh intervals to 1024 and `geometryError` to zero. The 928 × 522 Metal frame drew 2,097,152 triangles. A 128 MiB texture budget reduced the three active maps from 1,073,741,820 to 134,217,724 logical bytes. Device padding brought the smaller allocation to 135,315,456 bytes. The next identical frame uploaded zero bytes. Clearing the budget restored the original PNG byte for byte. A 1024-pixel package retained 16-bit height samples while the source images remained 8192 pixels wide.

For the 4K example, exporting and reimporting the model as a GLB reproduced all three embedded PNGs byte for byte. The final rendered frame differed by one intensity step in three of its 1,453,248 encoded RGB samples. Regenerating the twelve original Breakwater surface sets reproduced all 36 PNGs and twelve recipe files exactly.

## Test full geometry and texture residency together

The [dense material recipe](../Examples/DenseMaterial.jsonl) exercises both limits in one project. Use a fresh project on a Metal Mac with space for the generated assets. It writes about 555 MiB of source geometry and texture files plus the review PNGs. With a release build, run the following commands from the repository root.

```sh
m="$PWD/.build/release/meridian"
ws="$(mktemp -d)"
"$m" project create CommandLab --workspace "$ws" --no-remember --name "Granite lab" \
  --folder models=Art/Geometry --folder textures=Art/Surface \
  --folder renders=Review --folder scenes=Levels
"$m" run Examples/DenseMaterial.jsonl --workspace "$ws" --project CommandLab
printf '%s\n' "$ws/CommandLab"
```

A 2,048 × 2,048 grid samples mip 2 of the 8,192 × 8,192 linear 16-bit height map. It produces 4,198,401 vertices and 8,388,608 triangles. Full-detail rendering draws the entire grid. The other three maps remain available at 8K for shading. Adjusting texture residency leaves the physical mesh and source images unchanged.

On the test Mac, the 128 MiB setting retained 134,217,724 logical bytes on the GPU. A 1,024 MiB setting retained 1,073,741,820. The next identical frame uploaded zero bytes at both settings. Returning to 128 MiB restored the earlier pixels exactly. A second process reopened the project and rendered the same frame. Creating the project independently through CLI and MCP reproduced all 14 generated files byte for byte, including the GLB and six rendered images.

## Repeat the checks

Build with the release configuration for the full 8K check. The optional full-resolution test bakes all four maps, decodes each mip pyramid and checks samples along band boundaries. It writes no images to disk.

```sh
swift test -c release -j 4 --filter TextureAuthoringCommandTests
MERIDIAN_VERIFY_TEXTURES=8192 swift test -c release -j 4 --filter HighResolutionTextureTests
```
