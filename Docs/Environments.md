# Generated and captured environments

An environment is a 2:1 equirectangular HDR image that lights the scene and
fills the background through `environment.skyLight`. Meridian can make one
in two ways:

- `generateEnvironment` builds it from a **recipe** of layers: sky, sun, moon,
  clouds, stars, ground, studio lights and a backdrop.
- `captureEnvironment` renders the scene in every direction from one point.

Both write a Radiance `.hdr` or OpenEXR `.exr` file and register it as an
`environment` asset under `name`. Use it straight away:

```json
{"op":"environment","skyLight":{"map":"Noon"}}
```

The result of either operation includes `skyLight`, ready to pass on as
above. When the image has a sun or moon, it also includes `sunlight`
(`sunDirection` and `sunColor`); see [Sun and raster renders](#sun-and-raster-renders).

## Units and directions

- **Radiance** is scene-linear RGB per steradian. It is the unit
  `environment.sunColor` is in, divided by steradians. A uniform sky of
  radiance L delivers πL to an upward surface, so a white Lambert floor under
  it renders at L.
- **Irradiance** is what a surface facing a light receives. A sun's
  `irradiance` is in the same units as `environment.sunColor`; the engine's
  default sun is about (5.8, 4.4, 3.0).
- **Angles** are in degrees. `elevation` runs from -90 (straight down)
  to 90 (straight up). `azimuth` 0 looks along -Z, which is where the camera
  looks at yaw 0, and 90 looks along +X. This matches the panorama layout
  `skyLight` reads, so the image's centre column is azimuth 0.
- **Colours** are linear RGB. `temperature` is in kelvin, 1667 to 25000. It
  is converted to a colour of luminance 1 and used as a hue, the same way
  as `color`.

## The file and the size

| Field | Default | Meaning |
|---|---|---|
| `name` | required | Asset name to register. |
| `path` | `@environments/<name>.hdr` | Output file. `.hdr` writes Radiance RGBE, `.exr` writes OpenEXR. |
| `pixelType` | `half` | For `.exr` only: `half` or `float`. |
| `width` | 2048 | An even number from 256 to 16384. The height is always half. |
| `seed` | 1 | Seeds the clouds and stars unless a layer has its own seed. |
| `overwrite` | false | Replace an existing file. |
| `previewOnly` | false | Write nothing. Return the file size, memory and estimated time, and the brightness report from a 256-wide trial. |
| `from` | - | Start from the recipe stored with another generated environment. Fields you give replace its fields; a layer set to `null` is removed. |

Layers are composited in a fixed order: sky or backdrop, stars, moon, sun,
clouds, studio lights, then the ground below the horizon. Every layer is
optional, and every field in a layer is optional. Unset fields keep the
defaults below and are not written into the saved recipe.

The same recipe and seed always give the same bytes, whatever the machine's
thread count. Every pixel is computed from its own direction, so the image
wraps without a seam at its left and right edges and has no pinch at the
poles.

## Layers

### `sky`

Use either a `sky` or a `backdrop`, not both.

| Field | Default | Meaning |
|---|---|---|
| `model` | `physical` | `physical` scatters sunlight through a clear atmosphere (Rayleigh, Mie and ozone). `engine` reproduces the renderer's own procedural sky for the same sun. `gradient` blends three colours. |
| `turbidity` | 2.5 | Haze, 1 (pure air) to 10 (thick haze). `physical` only. |
| `groundAlbedo` | 0.3 | Reflectance of the ground under the sky. It brightens the lower sky and is the ground colour when there is no `ground` layer. |
| `intensity` | 1 | Multiplies the whole sky, 0 to 1000. |
| `elevation`, `azimuth` | 45, 0 | Sun direction for a `physical` or `engine` sky when there is no `sun` layer. With a `sun` layer, set the direction there instead. |
| `zenith` | (0.12, 0.26, 0.62) | Gradient colour straight up. |
| `horizon` | (0.7, 0.8, 0.92) | Gradient colour at the horizon. |
| `nadir` | (0.16, 0.15, 0.14) | Gradient colour straight down. |
| `exponent` | 0.5 | Gradient shape, 0.05 to 8. Lower values widen the horizon band. |

The `physical` and `engine` skies have their own ground below the horizon.
The gradient's lower half is its `nadir` colour unless you add a `ground`
layer.

When a `physical` sky has a `sun` layer that gives no brightness of its own,
the sun is the sunlight that passes through that atmosphere. It is reddened
and dimmed near the horizon.

### `backdrop`

A studio sweep: a vertical blend from `bottom` to `top`.

| Field | Default | Meaning |
|---|---|---|
| `top` | (0.6, 0.6, 0.62) | Colour above the blend. |
| `bottom` | (0.08, 0.08, 0.085) | Colour below the blend. |
| `elevation` | 10 | Centre of the blend, in degrees. |
| `spread` | 40 | Height of the blend, 0.1 to 180 degrees. |

### `sun` and `moon`

A limb-darkened disc with a soft edge. Its energy is conserved exactly at
any image size: the pixels it covers are weighted so that radiance × solid
angle summed over them equals its irradiance. A sun smaller than a pixel
still lights the scene correctly.

| Field | Sun default | Moon default | Meaning |
|---|---|---|---|
| `elevation` | 45 | 30 | Degrees above the horizon. |
| `azimuth` | 0 | 0 | Degrees; 0 is -Z, 90 is +X. |
| `size` | 0.53 | 0.52 | Angular diameter, 0.05 to 30 degrees. |
| `irradiance` | 4.6 | 0.03 | Luminance delivered to a surface facing the disc. |
| `radiance` | - | - | Brightness of the disc's face instead of `irradiance`. Give one or the other. |
| `color` | - | - | RGB. On its own it is the RGB irradiance; with `irradiance` or `radiance` it is the hue. |
| `temperature` | 5600 K | 4300 K | Hue in kelvin, instead of `color`. |
| `softness` | 0.04 | 0.03 | Edge width as a fraction of the radius, 0 to 1. |
| `limb` | 0.6 | 0.1 | Limb darkening, 0 (flat) to 1 (dark rim). |
| `inImage` | true | true | False leaves the disc out of the picture but still reports it. Use this when a raster render lights the scene with `environment.sunColor` instead. |

**Real dynamic range.** A real sun is about 0.53° across, and a pixel of
it is very bright. A half float, the GPU panorama and the Radiance loader
all keep at most 65504. If the disc would need brighter pixels at this
width, the generator widens it just enough and keeps its irradiance. It then
reports the size it used as `size` and the size you asked for as
`requestedSize`. The limit is on the brightness of the disc's face, so it
hardly depends on the image width. A 0.53° disc keeps its size up to an
irradiance of about 4 (luminance). A physical noon sun, about 4.9, is drawn
about 0.6 to 0.75° across. Its shadows soften very slightly; its energy
is unchanged.

### `clouds`

Seeded procedural cloud cover on a layer above the camera. It is lit by the
sun and the sky.

| Field | Default | Meaning |
|---|---|---|
| `coverage` | 0.4 | Fraction of sky covered, 0 to 1. At 1 the sky is overcast. |
| `scale` | 1 | Size of the cloud features, 0.1 to 10. |
| `height` | 1 | Height of the layer, 0.25 to 4. Higher layers stay flat to lower elevations. |
| `density` | 0.85 | Opacity of the thickest cloud, 0 to 1. |
| `color` | (1, 1, 1) | Tint, 0 to 16. |
| `seed` | from the recipe | Seeds this layer alone. |

Clouds fade out within about 4° of the horizon, so their pattern does not
band where the layer meets the ground.

### `stars`

| Field | Default | Meaning |
|---|---|---|
| `density` | 0.3 | 0 to 1. Up to 24000 stars over the whole sphere. |
| `brightness` | 0.2 | 0 to 1. The brightest star's irradiance is `brightness` × 1e-4. |
| `spread` | 6 | Magnitudes between the brightest and faintest star, 0 to 12. Faint stars far outnumber bright ones, as in the real sky. |
| `seed` | from the recipe | Seeds this layer alone. |

Each star is splatted bilinearly with its energy conserved, so a star does
not flicker in and out as the image size changes.

### `ground`

The ground below the horizon. It is lit by everything above it: the
generator integrates the upper hemisphere's irradiance and shades the ground
as a Lambert surface.

| Field | Default | Meaning |
|---|---|---|
| `color` | `sky.groundAlbedo`, else 0.3 | Albedo, 0 to 1. |
| `haze` | 3 | Degrees below the horizon over which the ground fades into the sky's horizon colour. 0 gives a sharp line. |
| `mirror` | 0 | 0 to 1. Reflects the upper hemisphere like a polished floor. A product shot uses about 0.6. |

### `lights`

Up to 64 studio lights. Each is a flat emitter seen from the centre, so a
rectangle looks rectangular from the middle and curves in the panorama, as a
real softbox does.

| Field | Default | Meaning |
|---|---|---|
| `shape` | `rect` | `rect`, `strip` (a tall narrow rectangle), `disc` or `ring`. |
| `azimuth`, `elevation` | 0, 0 | Centre of the light. |
| `width` | rect 30, strip 6, disc 20, ring 30 | Angular width, 0.1 to 170 degrees. For a disc or ring, the diameter. |
| `height` | rect 30, strip 45 | Angular height, 0.1 to 170 degrees. Not for a disc or ring. |
| `rotation` | 0 | Roll about the light's centre, in degrees. |
| `radiance` | 8 | Brightness of the face, 0 to 65504. |
| `color` | (1, 1, 1) | Hue. |
| `temperature` | - | Hue in kelvin, instead of `color`. |
| `softness` | 0.15 | Edge falloff as a fraction of the light's size, 0 to 1. |
| `inner` | 0.6 | Ring only: hole diameter as a fraction of the outer diameter, 0 to 0.95. |

## The report

Both operations return `report`:

| Field | Meaning |
|---|---|
| `meanRadiance` | Average over the sphere, weighted by solid angle. |
| `peakRadiance`, `peakDirection` | Brightest pixel and its direction. Never above 65504. |
| `upwardIrradiance` | Irradiance on an upward surface from the upper hemisphere. |
| `dominantDirection` | Direction of the net light flow. Its length is `directionality`, from 0 for an even sky to 1 for a point light. |
| `sun`, `moon` | Direction, size, irradiance and face radiance of each disc, and `requestedSize` when it was widened. |

`fileBytes` and `seconds` are also returned. `seconds` is wall-clock time,
for information only; it never affects the image.

## Sun and raster renders

Both path tracers (`render` with `samples`, on the CPU or with
`"backend":"metal"`) sample bright parts of an environment directly, with
multiple importance sampling. They do this when pixels at least 8 times
brighter than the average carry a quarter or more of the light, as with a
sun, a moon or softboxes. Smoother skies, including every sky bundled with
the examples, are lit exactly as before. A generated sun then gives crisp
shadows. Set `environment.sunColor` to `[0,0,0]` so the sun is not counted
twice.

The Metal path tracer uses the same table as the CPU one: the same test for
a concentrated image, the same weighting of each pixel by the brightest of
its 3 × 3 neighbourhood, and the same balance against scattered rays.

### The two path tracers compared

The six presets in `Examples/Environments`, each rendered at 320 × 180 with
64 samples by both path tracers and compared with a 2048-sample CPU render:

| Preset | CPU mean | Metal mean | Difference | Without highlights | CPU error | Metal error | CPU spikes | Metal spikes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClearNoon | 0.6542 | 0.6480 | -0.9% | +0.2% | 2.9% | 3.0% | 9 | 5 |
| GoldenHour | 0.0952 | 0.1049 | +10.2% | +2.3% | 2.6% | 2.8% | 7 | 7 |
| Night | 0.0053 | 0.0054 | +1.8% | +1.4% | 2.2% | 2.3% | 5 | 10 |
| Overcast | 0.5641 | 0.5658 | +0.3% | +0.3% | 1.2% | 1.4% | 0 | 0 |
| Product | 1.2437 | 1.2475 | +0.3% | +0.3% | 3.3% | 3.4% | 16 | 17 |
| Studio | 0.2966 | 0.2991 | +0.8% | +0.8% | 2.0% | 2.2% | 18 | 17 |

- **Mean** is the average luminance of the frame. **Without highlights**
  leaves out the 29 pixels (0.05%) that are brightest in the reference: the
  mirror images of the lights in the chrome sphere.
- **Error** is the median difference of a pixel from the reference, relative
  to the reference pixel plus 5% of the frame's mean.
- **Spikes** counts pixels more than four times the median of their eight
  neighbours.

The two agree within a few percent and are equally noisy. The one large
difference, GoldenHour's mean, comes from a single pixel: the sun's mirror
image in the chrome sphere is smaller than a pixel, and it reads 422 on the
CPU, 867 on Metal and 315 in the reference. Sixty-four samples do not settle
a pixel like that on either renderer. At 2048 samples the Metal renderer
reads 330 there, and the two frames' means are 0.0942 and 0.0953.

### Bright single pixels

A scene with a small bright light and a polished object has caustics: light
that reaches a rough surface by way of the polished one, like the patch of
sun a chrome sphere throws on the floor. A path tracer that starts at the
camera finds this light only by chance, when a ray scattered by the floor
happens to reflect off the chrome into the sun. Such a sample carries the
sun's full radiance, thousands of times an ordinary one, and shows as a
single bright pixel. GoldenHour's floor near the sphere has a few at 64
samples.

One part of this was a fault and is fixed without bias. At the last vertex
of a path the direct sample of the sun used to stand alone, and on chrome
that sample could be worth hundreds of thousands of times a normal one.
Both path tracers now trace one scattered ray from the last vertex that
looks only for emitters and the sampled environment, weighed against the
direct sample.

What remains is the caustic itself, and it is part of the true image. To
trade it away, set `clamp` on `render` (or on a render job item): the most
luminance one sample may add past its first blurry surface. A surface is
blurry when it is diffuse or rougher than 0.2. Its own direct light, and
anything seen directly or in a sharp mirror, is kept whole; light that
bounces again after it is limited. The clamp is biased, it darkens
caustics and strong bounced light, and it is off unless you set it:

```json
{"op":"render","width":640,"height":360,"samples":128,"bounces":4,"clamp":4,"png":"golden.png"}
```

With `clamp` 4, GoldenHour's spikes at 64 samples drop from 7 to 4 on the
CPU and from 7 to 2 on Metal. Those left are the sun's own mirror image and
pixels holding a sample at the limit, which a lower limit dims further. The
frame's mean moves by less than 1%. Choose a value several times the
brightness of the scene's ordinary bounced light; too low a value removes
bounced light everywhere.

The raster renderer and the real-time view light from the environment's
diffuse and reflection terms only. Their shadows come from the scene's sun.
For a raster render:

1. Generate the sun with `"inImage": false`, or leave it in the image.
2. Copy the result's `sunlight.sunDirection` and `sunlight.sunColor` into
   `environment`.
3. With the sun in the image, the raster renderer counts its energy twice,
   once as image light and once as the sun. `inImage: false` avoids this.

## Worked examples

### A clear noon

```json
{"op":"generateEnvironment","name":"Noon","width":2048,
 "sky":{"turbidity":2.5},
 "sun":{"elevation":62,"azimuth":35},
 "clouds":{"coverage":0.25},
 "ground":{"color":[0.3,0.28,0.25],"haze":3}}
{"op":"environment","skyLight":{"map":"Noon"},"sunColor":[0,0,0],"fogDensity":0}
{"op":"render","width":640,"height":360,"samples":128,"bounces":4,"png":"noon.png"}
```

The physical sky sets the sun's colour and strength: (5.76, 4.62, 3.74)
irradiance at 62° elevation. To keep every pixel below 65504, the sun is
widened from 0.53° to 0.74°, and the report's `sun.requestedSize` says so.
Directionality is 0.44. Upward irradiance is (5.69, 4.84, 4.43), most of
it from the sun.

### A three-softbox studio

```json
{"op":"generateEnvironment","name":"Studio","width":2048,
 "backdrop":{"top":[0.05,0.05,0.05],"bottom":[0.02,0.02,0.02]},
 "lights":[
   {"azimuth":-45,"elevation":30,"width":40,"height":30,"radiance":12,"temperature":5600},
   {"azimuth":50,"elevation":25,"width":45,"height":35,"radiance":3},
   {"shape":"strip","azimuth":170,"elevation":25,"radiance":20}],
 "ground":{"color":[0.2,0.2,0.2],"haze":0}}
```

The key is a warm softbox front-left. The fill is a dimmer box front-right.
The rim is a strip behind the subject. `haze: 0` gives a sharp line between
the dark floor and the backdrop.

### Night with a moon

```json
{"op":"generateEnvironment","name":"Night","width":2048,
 "sky":{"model":"gradient","zenith":[0.002,0.003,0.008],"horizon":[0.008,0.01,0.018],"nadir":[0.002,0.002,0.002]},
 "stars":{"density":0.4},
 "moon":{"elevation":35,"azimuth":25},
 "ground":{"color":[0.15,0.15,0.15]}}
{"op":"render","width":640,"height":360,"samples":128,"bounces":4,"exposure":3.5,"png":"night.png"}
```

Moonlight is about 1/150 of sunlight. An `exposure` around 6 makes a moonlit
scene as bright as day; about 3.5 keeps it reading as night.

Six complete scripts are in `Examples/Environments/`. Each one generates
an environment, lights the same small scene of chrome, matte and red balls
on a floor, and path traces a still:

```
meridian run Examples/Environments/GoldenHour.jsonl --workspace /tmp/env
```

The scripts are `ClearNoon`, `GoldenHour`, `Overcast`, `Night`, `Studio`
and `Product`.

## Capturing the scene

`captureEnvironment` renders every direction from `position` (default: the
camera) into a panorama in world axes. It writes and registers it like a
generated one.

| Field | Default | Meaning |
|---|---|---|
| `name`, `path`, `pixelType`, `overwrite` | as above | The file. |
| `position` | camera position | World position of the capture. |
| `width` | 1024 | An even number from 64 to 16384. |
| `mode` | `trace` | `trace` path traces each pixel. `raster` renders six 90° cube faces and resamples them. |
| `samples` | 64 | Paths per pixel, 1 to 4096. `trace` only. |
| `bounces` | 3 | 1 to 16. `trace` only. |
| `seed` | 0 | Sampling seed. `trace` only. |
| `exclude` | [] | Entities to leave out, with their descendants. |

The usual workflow is to relight an object from its surroundings:

```json
{"op":"captureEnvironment","name":"Hall","position":[0,1.2,-3],"width":1024,"samples":128,"exclude":["Statue"]}
{"op":"environment","skyLight":{"map":"Hall"}}
```

Exclude the object that will sit at `position`. Otherwise the capture sees
the inside of it.

The traced capture computes each pixel from its own direction, so it is
seamless and correct at the poles. The raster capture is much faster but
approximate. Screen-space effects are off, and each face's shadows and fog
are computed for that face's view, so faint differences can appear along
the cube edges. A capture is not a recipe: it is stored without one, and
`from` cannot regenerate it.

## Loading

The `environment` asset kind loads Radiance `.hdr` and OpenEXR `.exr` (half
or float, RGB channels). A loaded environment must be 2:1. A file wider than
8192 pixels loads at half size, with each 2×2 block averaged. Values are
clamped to 0 to 65504 on load.

A generated environment is saved with its recipe. Saved scenes stay readable
by earlier versions of the engine when they use no generated environments,
because the recipe field is written only when present. On load the recipe is
validated, and the file, not the recipe, is what is displayed: regenerating
is always an explicit `generateEnvironment` with `from`.

## Horizon-based ambient occlusion (`effects.ambientOcclusion`)

`environment.effects.ambientOcclusion` (`AmbientOcclusionSettings`, optional and omitted when `nil`) enables deterministic multi-direction horizon-based GTAO (Jimenez et al. integrated cosine-weighted hemisphere visibility using per-pixel interleaved gradient noise with no temporal jitter) on `MetalRenderer`, `DirectMetalRenderer` and `SoftwareRenderer`, followed by an optional depth-aware separable bilateral filter.

When `ambientOcclusion` is `nil` or `enabled` is `false`, zero extra textures or passes are allocated and the legacy 20-tap fixed-radius probe driven by `effects.occlusion` remains bit-identical to prior versions. When `ambientOcclusion.enabled` is `true`, the legacy `effects.occlusion` probe is automatically suppressed so ambient occlusion is not doubled (while `vignette` and `saturation` continue to apply).

| Field | Type / range | Default | Meaning |
| --- | --- | --- | --- |
| `enabled` | `bool` | `false` | Enable GTAO and suppress legacy `effects.occlusion`. |
| `radius` | `float`, `0.05...20.0` | `0.75` | World-space horizon search radius in meters (clamped on screen to `2...256` px). |
| `strength` | `float`, `0...4.0` | `1.0` | Occlusion exponent (`0` disables darkening while still suppressing legacy `occlusion`). |
| `bias` | `float`, `0...0.5` | `0.05` | Horizon cosine bias to avoid self-occlusion on quantized depths. |
| `directions` | `int`, `1...8` | `4` | Slice directions integrated per pixel. |
| `steps` | `int`, `2...12` | `6` | March steps per half-slice (both sides are marched per direction). |
| `falloff` | `float`, `0.1...100.0` | `2.0` | Distance attenuation exponent (`1 - (d / radius)^falloff`). |
| `bilateral` | `bool` | `true` | Apply a 7-tap separable depth-aware bilateral blur to remove spatial noise. |

### Worked example (`ambientOcclusion`)

```jsonl
{"op":"reset","terrain":false,"seed":3}
{"op":"camera","position":[0,1.4,4.0],"yaw":0,"pitch":-0.18,"fovY":0.9}
{"op":"put","name":"floor","mesh":"cube","position":[0,-0.5,0],"scale":[10,1,10],"color":[0.7,0.7,0.7],"roughness":0.85}
{"op":"put","name":"wall","mesh":"cube","position":[0,1.5,-2.0],"scale":[10,4,0.5],"color":[0.72,0.72,0.72],"roughness":0.85}
{"op":"put","name":"box","mesh":"cube","position":[0,0.5,-1.25],"scale":[1,1,1],"color":[0.68,0.68,0.68],"roughness":0.85}
{"op":"environment","effects":{"occlusion":0.6,"ambientOcclusion":{"enabled":true,"radius":1.2,"strength":1.5,"bias":0.04,"directions":4,"steps":6,"falloff":2.0,"bilateral":true}}}
{"op":"render","width":160,"height":90,"png":"gtao.png"}
{"op":"environment","effects":null}
```

In Meridian Studio, expand **Camera finish** in the Environment inspector to toggle **Horizon AO (GTAO)** and adjust its fields (undoable via `Editor.edit`).

- **GTAO limits:** screen-space horizon search sees only visible frontmost depth (no off-screen or occluded-backface bounces), and path-traced renders (`RayRenderer` and `MetalRayRenderer`) compute ambient occlusion physically via GI rather than applying screen-space GTAO.

## Measured time

Release build on an Apple M5 Ultra (36 cores). Times are the `seconds` the
operation reports: generating the image and writing the `.hdr`.

| Recipe | 2048 × 1024 | 4096 × 2048 | 8192 × 4096 |
|---|---|---|---|
| Clear noon: physical sky, sun, clouds, ground | 0.05 s (0.9 MB) | 0.17 s (3.0 MB) | 0.68 s (10.5 MB) |
| Studio: backdrop, three lights, ground | 0.04 s (0.2 MB) | 0.15 s (0.9 MB) | 0.59 s (3.3 MB) |

Measured 1920x1080 GTAO release speed on the same Apple M5 Ultra (4 directions, 6 steps, `radius` 1.4, `bilateral` true, warmup then 5 runs on Metal / 3 runs on CPU):

| Path | 1920x1080 mean |
| --- | ---: |
| `MetalRenderer` corner scene, GTAO off | 0.51 ms |
| `MetalRenderer` corner scene, GTAO on | 1.36 ms |
| `SceneEffects.applyGTAO` CPU (flat depth, elevation guard active) | 33.27 ms |

`previewOnly` reports the size and an estimate scaled from a 256-wide
trial before you commit to a large image.

## Limits

- **Caustics** from a small bright light and a polished object render as
  scattered bright pixels in both path tracers. See "Bright single pixels"
  above for the `clamp` option.
- **65504 per pixel.** Discs too bright for this at the chosen width are
  widened, and the report says so. Studio lights are limited to radiance
  65504.
- **Files wider than 8192** load at half size, because a texture holds at
  most 8192 × 8192 pixels. A 16384-wide file is still useful as a master.
- **The physical sky** is a single-scattering model with approximate
  multiple scattering and ground bounce, from sea level. It is not a
  measured sky. Its sun is the extraterrestrial sun reddened by the same
  atmosphere. At elevations below about 2° the result is plausible but not
  accurate.
- **Clouds** are a single flat layer of value noise lit by an approximate
  single-scattering term. They do not cast shadows on the ground layer.
- **Studio light shapes** are drawn as seen from the centre. A reflection
  from an object well away from the centre sees the same panorama, as with
  any environment map.
- **Raster captures** do not include path-traced indirect light, and their
  cube faces can differ slightly in shadows.
