# Wind, depth and a moving hull

[Watch the 10-second render with sound](../Examples/Breakwater/Review/VolumeOcean.mp4). The first swell passes the starboard buoy. The camera moves under the pier, returns to the hull and then looks down over the reef. Each cut changes only the camera. All five shots come from one uninterrupted simulation with recorded audio disabled.

## Reproduce the run

Install Git LFS and fetch the models before running the example. From the repository root, use the portable CLI to inspect the fluid state.

```sh
swift build -c release -j 4 --product meridian
.build/release/meridian run @scripts/VolumeOcean.jsonl --project Examples/Breakwater
```

The [recipe](../Examples/Breakwater/Scripts/VolumeOcean.jsonl) loads Last Light in memory. It clears the scheduled breakers, advances 160 ticks and reads the grid and a point near the buoy. The saved levels still use the [coastal model](OceanPhysics.md). With MCP, run the same recipe via `runScript`, then use `step`, `oceanVolumeReport` and `oceanVolumeSample` to inspect the next wave.

On macOS with Metal, the [movie recipe](../Examples/Breakwater/Scripts/VolumeOceanFilm.jsonl) advances a copy for another 600 ticks. This command regenerates `Examples/Breakwater/Review/VolumeOcean.mp4` and replaces the tracked preview. Run it in a clean copy if you want to compare outputs.

```sh
swift build -c release -j 4 --product meridian-metal
.build/release/meridian run @scripts/VolumeOceanFilm.jsonl --project Examples/Breakwater
```

## What moves the water

The example covers 14 × 5.5 × 23 metres in 56 × 22 × 92 cells. Each cell stores liquid volume, available space and pressure. Velocities live on the faces between cells. The [solver](../Sources/COcean/Ocean.c) advances velocity, solves for pressure, accounts for energy lost at contacts and transports the liquid. The [surface mesh](../Sources/COcean/Contour.c) can follow a sheet of water above an air gap.

| Change in `environment.ocean` | What to check |
| --- | --- |
| Set `height` to zero and vary `windSpeed` and `volume.windFetch`. | Wind sea and surface stress can move the water without background swell. Turn off weather wind as well for a still-water control. |
| Change `volume.bed.depths`. | Soundings are metres below sea level, ordered by row with X varying fastest. The example uses a 29 × 47 survey and three skerry meshes. A shallower shelf changes where the wave steepens and dissipates. |
| Move a pier post or change a hull's mass. | Fixed geometry restricts flow. A moving hull displaces fluid and receives a pressure impulse and torque. Inspect the body entry and material impacts in the report. |
| Set `volume.boundaryCells` to zero and `volume.startAtRest` to true. | The box is closed. Use a submerged `fluidImpulse` to excite the tank. Compare `waterVolume` against `initialVolume` and check `volumeError`. |

The surrounding ocean uses an analytic wave field. The open boundary supplies swell and wind waves and can exchange water with the grid. The volume error subtracts this boundary exchange. A point outside the box has no 3D pressure reading. The 25 cm mesh cannot resolve individual bubbles or thin spray. The audio model uses measured fluid and contact work plus the receiver’s material properties.

Run `swift test --filter OceanVolumeTests` for the [small, controlled comparisons](../Tests/MeridianTests/OceanVolumeTests.swift). These include the same incoming waves over a flat floor and a raised shelf, lift and wake on a free hull, flow deflection by a post, hydrostatic pressure and checkpoint replay.
