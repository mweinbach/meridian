# Texture residency on Metal

Set a working set for material textures in a scene when the project uses large maps. Both Metal rasterizers select which mip levels to upload. Start with a moderate budget, walk up to a textured object and watch the reported bytes as it fills the viewport.

```jsonl
{"op":"environment","textureBudgetMiB":256}
{"op":"render","backend":"metal","width":1920,"height":1080}
{"op":"inspect","path":"/frame/textureResidency"}
```

Use an integer from 1 to 16,384 MiB. A value of `null` or an omitted setting on a new scene gives every sampled texture its full mip chain. The same option is available in Swift on `SceneEnvironment` and `RenderScene`. The renderer reads it at frame creation. No asset recook is needed.

## What changes with distance

In a game with cutscenes and a custom player avatar, an unrestricted Metal view prepares the player’s maps, attached garments and groom coverage before the camera first cuts to the actor. An explicit texture budget disables this extra residency and the camera lookahead below. Normal view and reflection requests then control the player’s material levels.

During playback the renderer looks 48 ticks ahead. In the final 96 ticks, the known return view can also start to load behind the next cut. During play the renderer looks toward the opening shot of the current objective once the player comes within four metres of the interaction zone. This uses existing draw bounds in the predicted cameras and their reflections. It never plays the shot early or moves the sound listener. Pausing the sequence or supplying a separate inspection camera cancels lookahead.

Visible maps take priority. In the ordinary case the cache prepares one extra mip chain per rendered frame with a 20 MiB transfer limit and 192 MiB of lookahead storage. If the incoming view includes a base level above 24 MiB, the cache distributes whole rows across frames. That path allows several smaller maps in one 10 MiB transfer budget and up to 768 MiB of predictive storage. Both storage limits are capped at 1/64 of physical memory. An explicit project budget disables speculative uploads.

The GPU sees a complete texture, including the full requested mip tail. If the player jumps to a view early, the renderer finishes only the outstanding rows. Abandoned work leaves the cache when it drops out of both views. Converting linear pixels to half-floats uses at most 8 MiB of scratch space per upload. New geometry and unpredicted turns can still cost time on the first visible frame. The [ocean review](OceanContacts.md) exercises the return from a distant shot of the buoy to the detailed character.

The renderer estimates the screen footprint of each oriented mesh bound at its closest depth. It requests two texels per pixel across the projected diagonal and targets at least 64 texels on the long edge when space permits. Instances share one request per texture. The finest request from the main camera or its planar reflection wins.

Each image keeps its coarsest level. Remaining space goes to finer levels in order of projected undersampling. Previously resident levels get a 25% margin to avoid repeated uploads near a threshold. When the selected resolution changes, Metal receives a new texture containing that level and its smaller mips. No higher level occupies space in that texture. Unchanged selections reuse the existing allocation across captures.

Alpha-tested albedo, recurrent preloads, sky panoramas, irradiance charts, coastline data, and the ocean and terrain texture sets retain their full authored chains. This preserves silhouette shadows and lookups that require exact dimensions or a particular mip index. Pinned allocations and minimum tails can exceed a very small budget.

## Reading the counters

`MetalRenderer`, `DirectMetalRenderer` and `AppleRenderer` expose `textureResidency` for the last encoded frame. Each unique sampled texture counts once, including shared maps used by multiple passes.

| Counter | Meaning |
| --- | --- |
| `budgetBytes` | Configured target in bytes, omitted when disabled |
| `requestedBytes` | Total full mip chains in the GPU pixel formats |
| `residentBytes` | Logical texel bytes in the selected chains |
| `allocatedBytes` | Sum of Metal [allocation sizes](https://developer.apple.com/documentation/metal/mtlresource/allocatedsize), including device padding |
| `pinnedBytes` | Logical bytes exempt from reduction while the budget is enabled |
| `entries`, `reducedEntries` | Total textures and those uploaded with a smaller base mip |
| `uploads`, `uploadBytes` | Transfers and logical bytes written this frame, including partial mip rows |
| `prefetchedBytes` | Subset of resident bytes kept only for the predicted camera |
| `prefetchUploadBytes` | Subset of upload bytes spent on the predicted camera this frame |

The budget targets `residentBytes`. Include additional headroom for alignment, prior frames still using retired textures, camera targets, shadow buffers and geometry. The original CPU mip chains remain available for authoring, CPU rendering and later promotion. This feature changes whole mip levels in the Metal raster paths. Large individual charts can still require large uploads on a camera cut. The footprint estimate uses the mesh bound, so a small UV island in an atlas may need a higher budget or full resolution.

## Reproduce the 4K check

The [residency recipe](../Examples/TextureResidency.jsonl) creates a displaced sphere with three 4096 × 4096 material maps and an independent 16-bit height map. Run it in an empty temporary project. The commands inspect the renderer without opening a player window.

```sh
m="$PWD/.build/release/meridian"
ws="$(mktemp -d)"
echo "$ws"
"$m" project create Detail --workspace "$ws"
"$m" run Examples/TextureResidency.jsonl --workspace "$ws" --linked
```

The source material is about 256 MiB on the GPU. The height map supplies the mesh displacement during authoring and does not occupy a material slot. The recipe checks that a 64 MiB target keeps three 2048 × 2048 chains close to the sphere, drops to 256 × 256 at 20 m, then restores detail as the camera returns. It repeats each constrained view to catch unnecessary uploads. The final call restores full resolution.

### Measured on Apple M5 Ultra

The release CLI ran all 23 commands on December 10, 2026 UTC, using Metal 4.1 at 960 × 540. The three sampled maps shared the same resolution at each step.

| View | Triangles | Logical bytes | Metal allocation bytes | Uploads |
| --- | ---: | ---: | ---: | ---: |
| 2.25 m, unlimited | 261,120 | 268,435,452 | 270,581,760 | 3 |
| 2.25 m, 64 MiB | 261,120 | 67,108,860 | 67,682,304 | 3 |
| Same frame again | 261,120 | 67,108,860 | 67,682,304 | 0 |
| 20 m, 64 MiB | 46,642 | 1,048,572 | 1,081,344 | 3 |
| Same frame again | 46,642 | 1,048,572 | 1,081,344 | 0 |
| Return to 2.25 m | 261,120 | 67,108,860 | 67,682,304 | 3 |
| Restore unlimited | 261,120 | 268,435,452 | 270,581,760 | 3 |

Returning to each near-camera setting reproduced its earlier HDR fingerprint. A second run fixed `geometryError` at zero and compared the same 261,120 triangles with and without the 64 MiB budget at both distances. At 20 m the linear PFM and display PPM images matched byte for byte. At 2.25 m the mean absolute display difference was 0.005 levels on the 0–255 scale, with a maximum of 4 over 1,555,200 channels. These measurements describe this material and camera.
