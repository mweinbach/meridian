# Contact acoustics

Contact between two materials drives the same response whether the source is a sliding tool, a rolling load, an airborne prop or the sole of a boot. Increasing a strike's speed shortens the contact pulse and increases its peak force. The same force on a short steel plate and a long timber deck excites different vibration modes.

## Listen to one variable at a time

Run [ContactAudio.jsonl](../Examples/ContactAudio.jsonl) in a fresh workspace. The recipe writes eight stereo 48 kHz WAVs with the same names on each run. It loads no files. For each take it disables recorded audio and the ambience and interface buses. The sound command simulates a private copy and leaves the live clock at zero.

```sh
swift build -c release -j 4 --product meridian
out="$(mktemp -d)"
.build/release/meridian run Examples/ContactAudio.jsonl --workspace "$out"
printf '%s\n' "$out"
```

- **Footsteps** uses one shoe and a wooden deck. `Dry` has no water, `Film` sets weather wetness to 0.86 and `Wading` adds 30 mm of water over the deck. An audible splash has a corresponding impulse in the finite basin. The film is a shallow estimate for surfaces with no modeled water column.
- **Impact** moves a 1.2 kg steel sphere toward a panel. `Gentle` and `Firm` use 0.6 and 3.2 m/s against wood. `Steel` keeps the higher speed and replaces the panel material. Gravity on the striker is disabled to isolate the incoming speed.
- **Motion** starts the same sphere at 2.2 m/s over a level plank. `Skid` begins without rotation. `Roll` begins at −22 radians/s around Z, giving approximately zero slip at the contact point.

## Strike a partially wet surface

Run `meridian run Examples/ContactPatch.jsonl` for a [four-position test](../Examples/ContactPatch.jsonl). One five-kilogram bar hits a flat floor at 2 m/s. Gravity is zero to isolate the collision. The script moves a 35 mm pool from clear of the bar to the left edge, the right edge and the entire contact. The dry and fully wet placements leave almost no spin. Reversing the partial immersion reverses the angular velocity from +1.14 to −1.14 rad/s with the same rebound speed.

The force estimate uses the net normal impulse and the moments of all loaded points about both centers of mass. On a flat face this gives the effective mass at the center of pressure. Each part keeps its own material coordinates on the contact surface when the solver separates the overlapping shapes.

## Inspect a contact

The CLI and MCP expose the same `physics`, `physicalMaterial`, `put`, `sound` and `acoustics` operations. Omit `op` and pass its value as the MCP tool name. Set `includeMedia` to false on MCP `sound` calls when only the file and its levels are needed.

```jsonl
{"op":"reset","terrain":false}
{"op":"physics","usesRecordedAudio":false,"footwear":"rubber"}
{"op":"physicalMaterial","name":"Plank","base":"wood","density":605,"youngModulus":12800000000,"lossFactor":0.07}
{"op":"put","name":"Deck","solid":true,"position":[0,-0.0625,0],"scale":[2,0.125,6],"surface":"wood","physicalMaterial":"Plank"}
{"op":"view","mode":"firstPerson","feet":[0,0,1.5]}
{"op":"sound","path":"Deck.wav","seconds":1.5,"simulate":true,"move":[0,0,2]}
{"op":"step","move":[0,0,2]}
{"op":"acoustics","name":"player"}
```

A report contains the material pair, contact location, incoming normal and tangent speeds, impulse in N·s, work in joules, estimated pulse duration in seconds and peak force in newtons. Filter by actor, support or collider name. For a [compound rigid body](CompoundBodies.md), the struck shape retains its own material and its carrier receives the load. The same measurements are available through `Game.contactSoundEvents` and `Footfall.excitation`. In the default audio mode, a surface-specific footstep bank replaces the solid transient when assigned. An intervening layer of water still reacts. A dedicated authored water sample already covers that layer. Disabling recordings never disables physical interaction.

## From impulse to pressure

A body pressing against a ceiling under buoyancy can exert a large force while remaining quiet. Each constraint measures the velocity contributed by external forces and torque at that contact. The initial normal gap distinguishes an existing load from a new collision during the same integration slice. Sustained friction and rolling can continue without restarting an impact. This distinction also prevents a standing body under unusually high gravity from rebounding at every tick.

Each corner of a broad contact samples its own liquid column and weather exposure. The query accounts for the overlap left by the integration step, so a strike on a wet floor still finds water when its numerical midpoint falls below the floor. A contact spanning a wet edge uses the actual corner constraints. A dry center support could otherwise absorb the entire impact before the wet edge received a load.

The contact report distinguishes film coverage in `wetness` from the fraction of the normal impulse carried by immersed points in `submergedFraction`. Immersed points contribute to pressure, current and depth according to their load. The rest can carry a thin film from weather. Both displaced mass and modal loading use these fractions. This is a discrete approximation of the pressure footprint. A small wet patch between all sampled points can still go undetected.

1. The rigid solver accumulates the final normal and tangential impulses and rolling moments across the contact manifold. Relative motion at the point includes rotation. Work uses the mean pre- and post-solve velocity. Gravity support and numerical position corrections do not count as impacts. The reported impact, sliding and rolling work together cannot exceed the net dissipation for that pair.
2. `ContactExcitation` reconstructs a positive half-sine pulse. For reduced mass m, contact radius R, effective modulus E and closing speed v, the Hertz estimate is `T = 2.87 (m² / (R E² v))^0.2`. The peak is `π J / (2 T)` for the integrated normal impulse J. This follows the [force reconstruction of Chadwick and colleagues](https://www.cs.cornell.edu/projects/Sound/impact/PrecomputedAccelerationNoise2012.pdf#page=3). Short events span at least three audio samples.
3. `ContactResonator` advances up to eight damped modes on each solid. For a panel it uses the two longest spans and the thickness to approximate [rectangular plate bending](https://ntrs.nasa.gov/api/citations/19760066879/downloads/19760066879.pdf#page=152), plus a longitudinal component. Circular thin shells use circumferential bending modes. A coating can govern the strike while the structure underneath governs its decay. Retained water adds mass and damping. Local impact position changes the mode weights. Modes above 17.5 kHz are left out. The transfer factor, energy loss, porosity and mechanical relief control the resulting level and timbre.
4. Friction work and slip drive filtered surface excitation. Rolling resistance removes kinetic energy through opposing torques, even when local slip approaches zero. Continued motion keeps a resonator's phase between solver updates. The physical roughness is measured in metres, independent of the renderer's gloss.
5. The solver snapshots local fluid depth, density, velocity and gravity at contact. The water and solid response share a single work budget. Displaced water mass and relative momentum drive the [shared water pressure field](FluidSound.md#how-work-becomes-a-pressure-signal). Use `sound.waterOnly` to hear the liquid layer without solid vibration. A submerged contact can displace liquid without trapping new air. Ambient pressure and surface tension affect bubble frequencies. The sole transfers the opposite impulse to finite tanks and basins. The landscape ocean uses its swept entry and spray path.
6. Each contact has an independent deterministic noise stream. The listener path includes temperature-dependent propagation (343 m/s at 20 °C), distance attenuation, differences in arrival time at each ear, material-dependent obstruction and room response. The solver keeps up to four high-energy contacts per tick for four ticks. The mixer supports twelve simultaneous body contacts and eight foot contacts.

## What is approximated

### Geometry and propagation

Use [mesh vibration](MeshModes.md) for an asymmetric part or a thin sheet. The default approximation keeps the contact pulse, bending and ring model available on ordinary props. Both paths apply the same wet loading and loss model. For each mode, the engine estimates the radiation resistance of a disk the size of one coherent antinode. This couples the strength of emitted pressure to the energy the structure loses to the air. The choice of a disk and the fraction of work reaching coherent flexure are approximations. [Rigid-body sound research](https://www.cs.cornell.edu/projects/FractureSound/files/fractureSound.pdf#page=10) describes the separation between applied forces, vibration and acoustic transfer.

`acousticPath` checks the direct segment through the collision index. A [panel mass-law estimate](https://eclass.hmu.gr/modules/document/file.php/SMOT109/Fundamentals_of_acoustics.pdf#page=128) at 250 Hz and 4 kHz uses density, thickness, incidence angle and the impedance of the gas. A finite barrier also admits energy [around its edge](https://rosap.ntl.bts.gov/view/dot/38373/dot_38373_DS1.pdf#page=48). The two bands set the gain and a low-pass filter. Terrain exposes a visibility test only, so its diffraction uses a representative path length.

The [image-source method](https://pubs.aip.org/asa/jasa/article-pdf/158/5/R9/20796845/r9_1_10.0039878.pdf#page=2) supplies early returns from finite box faces. The virtual ray must land on the actual face with both segments open. Absorption, open pores and the available reflecting area reduce its pressure. The player hears each return in the direction and at the time of its reflected path. Contacts, tanks, hulls and channel sources share this mechanism. A 65 ms excess-path limit and up to four accepted reflections bound the cost. A manually placed room volume can supply a late return. Curved reflectors, multi-bounce paths and a full wave solution remain outside the approximation.

### Air and water boundaries

Run the [two-microphone study](../Examples/ImmersedAudio.jsonl) in an empty workspace. A 1.2 kg striker hits a plate 0.88 m below the surface. Both receivers are 1.3 m from the same point. The control listens underwater. The second receiver is in air directly above the strike. The solve and every contact input are identical for both recordings.

| Path | In liquid | In air | Calculated transit | Measured arrival after tick 1 | Mono RMS |
| --- | ---: | ---: | ---: | ---: | ---: |
| Submerged | 1.30 m | 0 m | 0.878 ms | 42 samples | −42.33 dBFS |
| Through surface | 0.88 m | 0.42 m | 1.819 ms | 87 samples | −71.83 dBFS |

The 48 kHz WAVs start at tick zero. The first nonzero samples occur at indices 842 and 887. The initial integration tick accounts for 800 samples in both. The 29.50 dB measured difference agrees closely with the 29.52 dB normal-incidence estimate. This comparison checks the engine against its own propagation law.

The engine evaluates liquid sound speed from a representative water bulk modulus of 2.19 GPa and the local density. At 1,000 kg/m³ this gives 1,479.9 m/s. Air uses the scene temperature. At an interface the transmitted fraction of incident power is `4 Z₁ Z₂ / (Z₁ + Z₂)²`, with acoustic impedance `Z = ρc`. The gain uses the square root of that fraction. See the [acoustics notes on interface transmission](https://courses.physics.illinois.edu/phys525/sp2024/units/Acoustics.pdf#page=9). The earlier arrival at one ear uses the medium at the receiver. Free-surface sources already emit into the receiving medium, so they do not incur a second crossing penalty at the source.

`acousticPath` returns `liquidDistance`, `receiverSpeed`, `interfaceCrossings`, `interfaceLossDB` and total `delaySeconds`. The path is a straight ray. It uses at most 24 coarse intervals and four resolved transitions, refining each change by bisection. Closely spaced pockets can fall between samples. It does not trace refracted paths, model salinity-dependent compressibility or calculate reflected returns across multiple media. A dry-to-dry open-ocean path uses the atmospheric shortcut. Finite pools and tanks also support a liquid section between two dry ends.

### Remaining approximations

The character uses a kinematic controller. Its gait, carrier-relative motion, supporting surface and incoming landing speed determine heel loading. The effective mass for a running step is 6.5% of a 75 kg reference walker, rising to 24% on landing. The actual collider beneath each foot supplies the receiving material and, for a moving support, its effective mass at the sole. Travel from the heel to the ball of a 263 mm sole distributes friction over time. The reference mass, sole size and load fractions are fixed model assumptions. The [foot–floor synthesis study by Turchet](https://doi.org/10.1016/j.apacoust.2015.05.013) describes the broader design problem.

The mechanical models use simplified collider dimensions and a local terrain patch where no finite support exists. The reported pulse duration is an estimate, especially for flat contacts and thick solids. Modal vibration is evaluated after the rigid solve. Its energy does not feed back as elastic deformation. The rolling resistance coefficient is a material model. Its actual angular work is measured separately from sliding work. [Zheng and James](https://www.cs.cornell.edu/projects/Sound/mc/) describe a more expensive coupled approach. Levels are digital full-scale measurements from the generated stereo samples. Absolute sound pressure would require a calibrated playback chain.

## Measured checks

On December 10, 2026, both the release CLI and the native MCP server ran the 77 commands on an Apple M5 Ultra. All eight WAVs matched byte for byte. Independent decoding of the stereo 16-bit PCM reproduced the meter values. No sample reached full scale. Force, contact duration and work below refer to the first event. The peak and mono RMS use the complete take.

| Contact | Estimated peak force | Pulse | Water work | Stereo peak | Mono RMS |
| --- | ---: | ---: | ---: | ---: | ---: |
| Rubber foot on dry wood | 648 N | 15.46 ms | 0 J | −12.12 dBFS | −28.87 dBFS |
| Same step on damp wood | 590 N | 15.46 ms | 0.00121 J | −15.75 dBFS | −32.61 dBFS |
| Same step in 30 mm of water | 578 N | 15.46 ms | 0.10688 J | −13.92 dBFS | −33.50 dBFS |
| Steel on wood, 0.6 m/s | 2.97 kN | 0.529 ms | 0 J | −3.92 dBFS | −27.60 dBFS |
| Steel on wood, 3.2 m/s | 22.13 kN | 0.379 ms | 0 J | −0.35 dBFS | −18.26 dBFS |
| Steel on steel, 3.2 m/s | 63.55 kN | 0.149 ms | 0 J | −1.00 dBFS | −12.71 dBFS |

Each 2.35-second walk has six foot plants. The wet film dulls the solid response. Wading produces a distinct splash and a short, irregular tail of bubbles. The faster approach on wood raises the mono RMS by 9.34 dB. Steel has a shorter pulse and a more sustained ring. Its RMS is 5.55 dB above the fast wood strike, even though the instantaneous peak is lower. The master limiter compresses very high peaks.

Skidding starts with 0.193 J of tangential work. Pure rolling starts with less than 0.000001 J of measured slip work and about 0.00104 J of rolling resistance work. The one-second takes peak at −7.21 and −19.20 dBFS respectively. The body retains mechanical support in both cases, without a new normal impact.

Run `swift test -j 4 --filter ContactAcousticsTests` for the pulse and force integrals, material damping, geometry sensitivity, rolling and sliding, measured depth, sample-independent simulation, listener delay, collision history and precision at spawn.
