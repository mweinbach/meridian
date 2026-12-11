# Water sound from the simulation

The [ocean study](OceanContacts.md) applies the same fluid pressure and material response to Breakwater's skerries, timber piles and floating assemblies. Its seven stereo tracks follow one simulation clock.

A falling parcel, a channel and a breaking wave all supply mechanical work to the sound engine. The liquid produces a pressure pulse and, when the motion can fold in air, a population of short-lived bubble resonances. A still pool produces no hydraulic signal. A camera can hear a jet even when the water is outside its view.

## Hear the water by itself

Open **Test physics** in Studio and select **Water**. This monitor keeps the sea, streams, displaced water and the liquid part of wet contacts. **Surface** isolates objects vibrating under particle impacts. **Mix** includes both. Combine any monitor with **Solo selected object** to hear just one source, collider, shell or body. Restart keeps the monitor settings. Ending the preview clears them.

Use [Water on four materials](WaterMaterials.md) to hear the same pour and stream on wood, stone, steel and rubber. The four editable bench levels and all 24 sound captures use the native engine.

Listen to [water running into the pump basin](../Examples/Breakwater/Review/Pump-water.wav), [waves and runoff at the ledge](../Examples/Breakwater/Review/Breakers-water.wav) and [the channel crossing the sluice](../Examples/Sluice/Review/Channel.wav). These are stereo 48 kHz PCM exports at engine gain. The [shore mix](../Examples/Breakwater/Review/Shore-mix.wav) adds the weather and local effects at the same camera. Both shore reviews mute the interface bus so the 523.25 Hz objective beacon stays out of the comparison. It remains enabled during play.

To regenerate the Breakwater takes, run the [water recipe](../Examples/Breakwater/Scripts/WaterAudio.jsonl) from the repository root. It restores the entry scene when finished. The command replaces its three review WAVs.

```sh
.build/release/meridian run @scripts/WaterAudio.jsonl --project Examples/Breakwater
```

The same switch is available through Swift, the CLI and MCP. A private capture advances the simulation on a copy.

```jsonl
{"op":"sound","simulate":true,"seconds":5,"waterOnly":true,"path":"@renders/Water.wav"}
{"op":"sound","simulate":true,"seconds":5,"waterOnly":true,"solo":"Tide race","path":"@renders/Channel.wav"}
```

The second command selects the channel in [Sluice No. 4](../Examples/Sluice/Meridian.project.json). The monitor honors the existing master, ambience and effects gain. Sea and breakers use ambience. Local liquids and contact pressure use effects. Muting effects in the shore recipe excludes the pump and other finite emitters. The monitor is temporary and never becomes part of the saved project. Use `receiverOnly:true` instead of `waterOnly:true` for a solid driven by particle water.

### Listen for pitch in the splash

[Play the stereo pitch comparison](../dist/Previews/Water-Pitch-AB.wav). The previous tuning plays first in each pair. Listen for the short rising notes after the pump splashes, especially as the individual drops become audible between bursts. The shore excerpt starts in the quieter wash before the first crest.

| Water source | Previous | Refined | Full take, mono RMS before and after |
| --- | ---: | ---: | ---: |
| Pump | 0 s | 4 s | −36.94 → −37.29 dBFS |
| Shore | 8 s | 12 s | −29.01 → −29.11 dBFS |
| Channel | 16 s | 20 s | −29.78 → −30.25 dBFS |

Each 3.75-second excerpt uses the same simulation and listener as its partner. The comparison matches stereo RMS to −24 dBFS, with 10 ms fades and 250 ms gaps. The full takes retain their engine gain. Neither version uses recorded sound.

The pulse check stops admitting air after the first arrival, then measures the time between zero crossings over two periods. It repeats the measurement five cycles later. Across 1,024 seeds at the same flow, the median frequency rise fell from 11.3% to 1.0%. This measures the bend within individual pulses. A wave contains many overlapping pulses and has no single pitch.

### Earlier comparison of high-frequency balance

[Play the earlier stereo comparison](../dist/Previews/Water-AB.wav). This preserves the first change to the wind-like noise in the water. It predates the pitch refinement and uses the same level matching and timing between excerpts.

| Water source | Original | Tuned | Energy above 3.2 kHz, original → tuned |
| --- | ---: | ---: | ---: |
| Pump | 0 s | 4 s | 23.24% → 7.70% |
| Shore | 8 s | 12 s | 10.86% → 7.99% |
| Channel | 16 s | 20 s | 12.20% → 4.61% |

The energy fractions use the complete, isolated takes before excerpting. The analysis averages left and right, resamples to 24 kHz through a low-pass filter, then sums squared magnitudes from 1,024-sample Hann windows spaced 10 ms apart. It excludes DC. The percentages describe high-frequency balance. They are not a rating of realism.

The earlier isolated shore comparison muted weather and wildlife for both versions and used the same breaker schedule. Its mono RMS moved from −28.98 to −28.97 dBFS. In the current [shore mix](../Examples/Breakwater/Review/Shore-mix.wav), the strongest 250 ms window begins at 7.35 s, compared with 7.40 s in the supplied reference. This timing is measured after the render. No event is scheduled at either timestamp.

## Listen without a recording

Run [FluidAudio.jsonl](../Examples/FluidAudio.jsonl) from the repository root. It creates seven stereo 48 kHz WAV files in a new workspace. No audio clips or render assets are required.

```sh
swift build -c release -j 4 --product meridian
out="$(mktemp -d)"
.build/release/meridian run Examples/FluidAudio.jsonl --workspace "$out"
printf '%s\n' "$out"
```

The recipe disables recorded audio and captures each take on a private copy. In MCP, use the same operation names and omit `op`. Add `includeMedia:false` to `sound` for file and level data without an inline preview.

| Files | What changes |
| --- | --- |
| Water-Still, Water-Channel, Water-Distant | A quiet channel receives 0.38 m³ of water and a horizontal velocity change. A second pass moves the listener 6 m farther away. |
| Water-Steel, Water-Rubber | A one-litre parcel falls 40 cm. Swapping the receiving surface changes how much pressure reaches the listener. |
| Water-Low-Gravity | The steel test repeats at one-quarter of standard gravity. The parcel takes roughly twice as long to arrive and carries about one-quarter of the energy. |
| Water-Jet | A metered outlet recirculates the water already in the tank. The sound follows its actual pressure and collision losses. |

For the independently modeled sound of a boot entering a puddle or a tool falling onto a surface, use [Contact acoustics](ContactAcoustics.md).

## Inspect a source

Pass a fluid entity name to `acoustics` and look under `fluids` in the result. Ocean impacts on physical members appear under `oceanReceivers`. For a moving hull, `fluids` carries its remaining drag. Omit the name to see `oceanReturns` and any unbound ambient `breakers` by wave index. An inactive source has no entry. The following commands run on a clean scene.

```jsonl
{"op":"reset","terrain":false}
{"op":"physics","usesRecordedAudio":false,"gravity":9.80665}
{"op":"put","name":"Drop","liquid":{"size":[1,1,1],"spacing":0.1,"fillMin":[0.45,0.65,0.45],"fillMax":[0.55,0.75,0.55],"viscosity":0}}
{"op":"put","name":"Plate","position":[0,-0.3,0],"scale":[0.75,0.1,0.75],"solid":true,"physicalMaterial":"metal"}
{"op":"acoustics","name":"Drop","ticks":17}
{"op":"assert","path":"/tick","equals":0}
```

| Field | Interpretation |
| --- | --- |
| `point` | Energy-weighted position in world metres |
| `power` | Hydraulic work available per second in W, before acoustic conversion |
| `volumeRate`, `speed` | Equivalent participating flow in m³/s and impact speed in m/s. This rate can include repeated interactions of the same parcel. For metered outflow, use `LiquidState.dissipation?.dischargedVolume` in m³ per tick. |
| `density`, `gravity`, `surfaceTension` | Working liquid properties in kg/m³, m/s² and N/m |
| `head`, `pressure` | Local immersion estimate in m and absolute pressure in Pa, including `physics.airPressure` (101,325 Pa by default) |
| `airFraction`, `radius` | Estimated fraction of the excitation that can entrain air and breakup radius in m |
| `coupling` | Fraction available after the receiving material's impedance, damping and porosity response |

In Swift, `game.fluidRadiation("Drop")` returns the same measurement at the current tick. `game.oceanReceivers(involving:)` reports emission before listener filtering. The fallback shore query `game.breakerRadiation()` includes travel time to the listener. Use `GameSound.preview(game, frames: 48_000, simulating: Input())` for a second of synchronized sound from a private simulation.

## Measured comparisons

The release CLI and MCP executed the same 34 commands on an Apple M5 Ultra. All seven WAV files matched byte for byte. Independent decoding of the 16-bit PCM reproduced the reported sample peaks and mono RMS levels. No sample reached full scale. The first sound is the first nonzero sample after propagation and digital quantization.

| Take | First sound | Stereo peak | Mono RMS |
| --- | ---: | ---: | ---: |
| Stationary channel | Silent | Silent | Silent |
| Flowing channel | 0.025 s | −17.68 dBFS | −41.26 dBFS |
| Same flow, listener 6 m farther back | 0.041 s | −28.87 dBFS | −50.67 dBFS |
| Steel plate | 0.288 s | −18.77 dBFS | −46.63 dBFS |
| Rubber plate | 0.288 s | −39.43 dBFS | −66.32 dBFS |
| Steel plate, quarter gravity | 0.588 s | −27.47 dBFS | −53.95 dBFS |
| Recirculating jet | 0.023 s | −11.68 dBFS | −34.47 dBFS |

At tick 17 the falling litre delivered 3.86 J to either fixed plate, or 231.61 W averaged over one tick. The material coupling factors were 0.9350 for steel and 0.0252 for rubber. At quarter gravity the parcel arrived at tick 35 with 0.99 J. The differences in timing and energy come from the simulation. The size of the audible change depends on damping, the effective conversion below and the listener path.

## How work becomes a pressure signal

- **Tanks.** Each substep measures blocked normal motion in the contact frame. A moving rigid body accepts momentum. A welded paddle uses the material of its blade and the inertia of its parent. Multiple blades share one body and apply torque about its center of mass. The signed work of the constraint accounts for both translation and rotation. Internal exchanges can move energy between particles, so the total attributed to pressure and shear cannot exceed the net kinetic loss in that pass. The solver removes support bias along each contact normal. Vertical gravity cannot mute a horizontal strike. Air gaps end the local pressure column, so a detached stream passing above the pool adds no hydrostatic head.
- **Channels.** Cell faces measure converging flow and discharge over bed drops. Bed friction uses the same Manning coefficient as the transport solver. Total available power is capped by the loss of kinetic and gravitational potential energy over the accepted tick. Adding water or moving a hull is outside that integration interval. The same face excitation drives foam production.
- **Falling spray.** Launch spends part of that loss on each parcel’s motion, lift and new surface area. When a parcel returns, the engine measures its vertical impact and its horizontal motion relative to the receiving water. It reserves those joules at the landing cell before apportioning losses from channel flow. This lets a vertical drop into still water make a local splash. A wet cell can also trap air. A dry bed receives impact work without generating underwater bubbles.
- **Floating bodies.** A plume at a hull uses work removed by relative drag at the wet centroid and by angular resistance. The basin subtracts the work it returns to the spreading wave. Only the remaining loss can drive the immediate hull sound. Lift itself is excluded.
- **Coast.** The [shoreline response](CoastalWater.md#listen-to-the-ledge) uses the admitted discharge and first downstream drop of each active lane. Film thickness comes from the flow rate, local speed and cell width. Up to 16% of the existing local foam power excites discrete bubbles. The share of sheet power assigned to foam increases as more of that power comes from the falling return. The unimpeded front and the nearby swell have separate populations driven by crest motion and local orbital flow.

The bubble model uses the [Minnaert resonance](https://www.nature.com/articles/s41467-024-54693-1) with a surface tension correction. Near atmospheric pressure a 1 mm radius air bubble in freshwater resonates close to 3.28 kHz. Doubling its radius approximately halves the frequency. Radiation, viscosity and an effective thermal term damp the pulse. Each population has 16 oscillator slots. The individual bubble distribution above the breakup scale follows the large-bubble exponent measured by [Deane and Stokes](https://www.nature.com/articles/nature00967), weighted by projected area.

The broadband pressure band changes gradually with flow speed. In the previous mix, a one-cell change in water depth could sweep a strong band up and down in pitch. Head now controls pressure and liquid loading. Short irregular groups of splashes carry the faster changes. The turbulent and spray filters are normalized before mixing. Receiving materials still determine how much fast pressure reaches the listener.

The engine uses a statistical version of [bubble-based fluid sound](https://research.cs.cornell.edu/HarmonicFluids/). The moving surface has both individual bubbles and effective larger pockets. Their sizes follow breakup radius and the volume of air available per burst. This approximates the lower resonances associated with [coupled bubble clouds](https://graphics.stanford.edu/papers/coupledbubbles/).

In a moving cloud, neighboring bubbles lose phase coherence. The renderer approximates this by shortening each pulse while preserving the frequency set by pressure, radius and liquid damping. The extra pitch rise slows with the pulse envelope and is bounded by 7% over the entire tail. Isolated test bubbles retain their original resonance and damping. The cloud decay and bend are tuning parameters. The engine does not solve the motion of every gas cavity.

The input to the pressure envelope is squared pressure. The direct part, airborne part and returning part spend that input once. Gravity and impact speed set the return time. Viscosity and entrainment limit the share that returns. With zero gravity the model schedules no ballistic return. The energy calculation is a control budget, before stochastic oscillators, propagation, the final limiter and speaker response.

Wet contact uses the same pressure field as channel and particle flow. Its input is the squeeze work left after partitioning the collision. A deep contact can still radiate pressure but cannot trap surface air. Continued sliding carries the previous state across simulation updates, avoiding a new attack at 60 Hz.

## Where and when the sound arrives

The local pressure probe and each contact carry the liquid’s dynamic viscosity. The linearized [bubble equation](https://pages.jh.edu/aprospe1/publications/PapersPublished/GasBubbles/SubharmonicJASA.pdf#page=2) adds a viscous amplitude decay rate of `2μ/(ρR²)`. An overdamped pulse excites no ringing mode. Increasing the damping cannot boost the oscillator gain to recover the heat loss. When viscosity is unspecified, bubble damping retains the previous water reference of 0.001 Pa·s.

For a surface source the listener hears reflections leaving the emitting side. An underwater floor cannot mirror an airborne stream directly through the water. The local tank’s gravity determines the normal. A flow’s equivalent cross section also sets its stereo width. Path differences across the source reduce the coherent part of the reflected high frequencies. This is a compact approximation to [spatially extended source rendering](https://leomccormack.github.io/sparta-site/docs/help/related-publications/mccormack2021rendering.pdf).

Local sources and vibrating solids share [direct transmission and early reflections](ContactAcoustics.md#geometry-and-propagation). To isolate flow while keeping the other objects active, use `{"op":"sound","solo":"Tide race","simulate":true,"seconds":5,"path":"@renders/Channel.wav"}` on the Sluice project.

The tank probe still reports the entire hydraulic budget. For the individual loads, read `acoustics.liquidReceivers`. A record includes the struck face, work, impulse, world contact, receiver material, wet mass per unit area, pressure rise time and modes. The renderer subtracts the named pressure sources from the remaining tank energy, including the velocity and position moments. A weaker follow-up drop blends its flight time with the energy still airborne.

The `acoustics` probe retains one complete power measurement per basin. For listening, each region spans up to 64 cells per side and at most 8 m, or one cell where the grid is coarser. Each source follows the energy-weighted position within its region. A wave traveling downstream keeps its source identity until it leaves the region. Distinct sources in the same region can still merge acoustically.

Each region receives the same fraction of its horizontal flow work. Removing distant regions from the mix never redistributes their energy to a nearby bank. During foam production, an active grid can retain up to 256 regional sums of flow and position, with no additional solver step or saved cache data. On larger grids, the global budget still covers the entire basin. Only already-solved cells within potentially audible regions need a local reduction.

Landing records survive for a single tick, including across a save and reload. The engine stores only the cells struck and the corresponding parcel data, bounded by the 3,072 drops a basin can carry. A purely vertical landing with no horizontal flow loss skips the grid-wide sound reduction. The listener ranks sources by expected pressure after spreading, distance fade and source compression. It tests at most 16 basin paths for obstruction, then shares eight active voices across the strongest local fluids and hulls.

Once a listener is active, fluid controls span up to 15 fixed 60 Hz ticks. This preserves short impacts between display updates. A delayed strike uses the flight time that remains when the next audio block arrives. A sound that is already due starts at that block, since previously played samples cannot be changed. When several overdue controls coincide at one source, the strongest supplies the onset. Restarting from a checkpoint clears played history and uses only the restored tick’s excitation.

## Limits and calibration

The engine tracks bulk water, airborne spray and a transported estimate of dispersed air. It estimates entrainment, local head and a characteristic breakup scale from the resolved motion. It does not solve an air mesh, interacting bubble cavities or a full acoustic pressure field. A falling parcel and a continuous wave both drive the model, but the solver cannot resolve the detailed acoustics of each microscopic splash.

Finite volumes use an effective conversion of one part per million from mechanical power to radiated sound power, hemispherical spreading in air and a soft source-level ceiling. One pascal maps to digital unity before the mixer. This calibration makes relative changes audible and does not predict sound pressure at the user's speakers. Air density and travel time follow the scene atmosphere. The default speed is 343 m/s at 20 °C. The mixer assumes 17 cm of ear separation and fades local sources to silence by 64 m. Walls and terrain attenuate direct sound. The nearest metre is the level reference. Room reverberation and the master limiter act after this stage.

Use `swift test --filter WaterPressureTests` for pulse pitch and decay, wet contact, moving sources, reflection geometry, the monitor, burst variation and the time-integrated pressure budget. Use `swift test --filter FluidSoundTests` for impact work, pressure scaling, still water, dry inlets, propagation delay, wet fronts, energy bounds, shoreline transfer and repeatable playback checks.
