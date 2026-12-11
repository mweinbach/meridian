# Gravity and moving water

For breaking waves driven by depth, wind and submerged geometry, use the
[3D ocean example](VolumeOcean.md). The comparisons below use the default
analytic ocean and its optional scheduled shore events.

See [Ocean contacts](OceanContacts.md) for the current gameplay scene, including the measured force on each surface, the allocation of hull drag and the three synchronized views. The earlier checks below refer to their own captures.

Set `Game.physics.gravity` in m/s² and `Game.physics.waterDensity` in kg/m³.
Positive gravity points down the Y axis. Existing scenes use 9.80665 m/s²
and 1,000 kg/m³. The world owns both values. Loading an ocean preset
keeps the world settings, and saving a checkpoint preserves them.

## Compare two planets

Run these JSONL commands in a fresh session. Over MCP, use each `op` as
the tool name and send the remaining fields as arguments.

```jsonl
{"op":"reset","terrain":false}
{"op":"environment","ocean":{"height":0.6,"wavelength":12,"direction":[0.8,-0.6],"windSpeed":8}}
{"op":"oceanSample","xz":[4.5,-1.1],"ticks":60}
{"op":"physics","gravity":2.4516625}
{"op":"oceanSample","xz":[4.5,-1.1],"ticks":120}
{"op":"physics","gravity":0}
{"op":"oceanSample","xz":[4.5,-1.1],"ticks":120}
{"op":"assert","path":"/tick","equals":0}
{"op":"physics","reset":true}
```

At one quarter of Earth gravity, the second sample reaches the same
elevation and normal after twice as much time. Its orbital velocity is
half as large. The third sample is a flat surface at mean sea level,
with zero velocity. The probes leave the live clock untouched.

Use `game.environment.ocean` after assigning it to the game to obtain a
Swift ocean value bound to the current world. A standalone `Ocean()`
starts with Earth conditions. A copied ocean value retains the conditions
at the time of the copy.

## What moves

- **Swell.** Each deep-water component uses angular frequency
  ω = √(gk), where k = 2π / wavelength. Its normal and vertical velocity
  come from the same surface derivatives. The buoyancy solver and the
  visible mesh sample this field.
- **Ripples.** The two wind-driven normal-map bands use
  ω² = gk + σk³/ρ with surface tension σ = 0.073 N/m. Density changes
  the shorter waves most. These optical ripples can propagate at zero
  gravity. They do not move a hull.
- **Coastal interactions.** A moving face converts closing speed into
  run-up using v²/(2g), limited by the local contact model and the
  struck material. The breaker follows shallow-water speed √(gh).
  The same gravity drives the sheet over the rock, the arc through the
  air, the return wave and the motion of entrained bubbles. Density
  affects drag on detached drops and the volume that a wet lip can hold.
- **Crown and spray.** The thinnest connected path to the incoming sheet
  determines whether a neck can feed the crest. Disconnected patches
  lose coverage. Each tear can shed small closed droplets at a fixed
  time along its moving rim. They inherit the local launch position and
  velocity, with surface tension adding a recoil speed of √(2σ/(ρh))
  for a film of estimated thickness h. Their paths account for gravity
  and drag. These optical droplets do not add mass to the flow solver.
- **Falling sheets.** Adjacent outlets share a thin film only along a
  connected ledge with consecutive releases on both sides. Thickness
  comes from volume per second divided by the swept width times speed.
  As streams separate, the film thins and tears. That share is deducted
  from the visible jets. Surface reconstruction leaves particle paths,
  water mass and landing times unchanged.
- **Wind and runoff.** The strongest outgoing flux picks the open face.
  The discharge centroid and shear shift the launch point inside that
  cell and turn the stream while preserving its exit speed. Crosswind
  acts on the projected width of the falling water. A newly exposed
  sheet contracts toward a round jet on the time scale √(ρr³/σ).
  The swept collision query uses the resulting trajectory.
- **Rain.** The fall speed for a fixed drop size and air density scales
  with √(gρ). Wind drift stays independent. The same acceleration returns
  splashed drops to the ground or wave surface.

## Dense rocks and piers

For a mesh with a precomputed index partition, the waterline survey
rejects blocks outside the local sea surface before transforming vertices.
The fixed bed also rejects horizontally distant blocks but keeps both
the top and underside of any structure above it. A bridge can therefore
leave an open channel underneath. The narrow phase uses the original
triangles, including their source order and spray seeds, at every
rendering quality. For a model, tag its surface or add a collider so the
ocean includes its parts in the survey.

In a release build on an Apple M5 Ultra, a rotated sloping pier with
2,097,152 source triangles and 1,050,625 vertices required 19,456
triangles and 29,222 transformed vertices for the waterline pass. The
288 × 288 contact texture, nine spray launches and probe result matched
the full scan exactly. The following wall times cover one CPU shoreline
survey after two warmups, with 21 samples per path. They exclude import,
mesh preparation, the rest of the simulation and frame rendering.

| Survey | Median | 95th percentile |
| --- | ---: | ---: |
| Full scan | 5.92 ms | 6.18 ms |
| Selected source ranges | 1.47 ms | 1.54 ms |

Repeat the large case with the command below. The default regression
case uses 131,072 triangles. Actual savings depend on how tightly each
block of source indices groups nearby triangles.

```sh
MERIDIAN_VERIFY_DENSE_SHORE=1 swift test -c release --filter OceanPartitionTests
```

## Breakwater checks

Use the camera and weather commands from [Breakers](../Examples/Breakwater/Scripts/Breakers.jsonl).
For a sharp inspection frame, omit the movie command, step from tick 356
to the target tick and use `render` with Metal, 960 × 540 and scale 1.35.
The following are single-frame checks. The [movie comparison](CoastalWater.md)
uses a longer shutter and a different output size.

| World tick | Check | Earlier sheet | Connected crown and wind-driven discharge |
| ---: | --- | ---: | ---: |
| 788 | Bright area over the crest | 28.3% | 26.4% |
| 796 | Strong edges in the upper right spray | 10.2% | 6.0% |
| 818 | Bright area on the upper rock | 49.0% | 48.9% |
| 842 | Bright area on the lower ledge | 51.1% | 50.3% |

The earlier pass already used tapered runoff. The follow-up removed the
hard outlines of detached sheet fragments and added drag on moving
streams. Average each 3 × 3 block of display RGB pixels first. Bright area
uses the three corresponding [comparison windows](../Examples/Breakwater/Scripts/CompareWater.mjs)
and Rec. 709 luma above 148 on a scale of 0 to 255. In the spray window
`[214,15]…[319,66)`, count a pixel once if its right or bottom neighbour
inside the window differs by more than 59 luma levels. Exclude the last
row and column from that test, then divide by the full window area.
These checks track edge contrast and coverage. They do not measure flow.

For a physical reading use the [probe script](../Examples/Breakwater/Scripts/ProbeWater.jsonl).
At tick 814 the stone sample at XZ (5.24, −15.22) held 61.71 mm of water.
At tick 846 the return at (5.2, −14.12) had foam coverage 0.919 and
drifted at (−0.106, 0.784) m/s. The membrane tests exercise missing
outlet samples, dry corners, contiguous edges and drops shed from tears.
The flight tests sweep thin walls at several angles and check the water
balance through each impact.

## Limits and timing

Set gravity before a shot. Editing it during playback recomputes the
analytic phase and the local shore history at the current world tick.
That can move a crest immediately. Authored impact ticks, formation
times, surge durations and repeat periods remain in simulation time.
Each local shore solve has a bounded lifetime. At low gravity, a slow
sheet can outlast that window.

The 128 × 128 bed can still resolve a long wet edge as a row of near-parallel
jets. This is easiest to see during drainage around ticks 842–866. The
airborne crest uses a finite tessellation and closed drop shapes. Small
spray fragments can still show a faceted silhouette in a sharp close-up.
The shore model does not resolve air pressure inside a curling wave.

At zero gravity the ocean keeps a reference plane for intersections.
Gravity-driven swells, run-up and scheduled breaking waves stop.
Moving objects can still cross the plane. For water that detaches from a
container or floats in three dimensions, use a [liquid volume](Liquids.md).

See [Coastal water](CoastalWater.md) for scene placement and material
contacts. Run `swift test -c release --filter 'OceanGravityTests|BreakerMembraneTests|OceanPartitionTests'`
to check wave periods, capillary motion, run-up, water balance, spray,
rain and the connectivity of falling sheets.
