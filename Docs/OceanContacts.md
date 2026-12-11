# Ocean contacts in Breakwater

[![The buoy, three ledges and timber pier at world tick 786](../Examples/Breakwater/Review/Ocean-Overview.png)](../Examples/Breakwater/Review/Ocean-Overview.png)

[Follow the water in 4K at 60 fps](../Examples/Breakwater/Review/Ocean-Contacts-4K60.mp4), [watch the same close-ups in HD](../Examples/Breakwater/Review/Ocean-Contacts.mp4) or [stay at one position for the entire event](../Examples/Breakwater/Review/Ocean-Uncut.mp4). The [ordinary swell](../Examples/Breakwater/Review/Ocean-Swell.mp4) uses the fixed viewpoint with an empty breaker list. Each film starts at world tick 328 and lasts 17 seconds. The world advances at 60 Hz. The 4K film shows every tick and the three HD films run at 30 fps.

The event is part of **LastLight** and **Workbench**. Play the level or move the camera in Studio to hear it from a different position. The game still uses seven authored clips for other harbor sounds. The film recipes disable recorded audio, mute mission cues, omit lightning and use constant mix settings to make the contact sounds easier to hear. The director only moves the camera. The steady views have no active director.

In Studio, select a pile, skerry or float, enter **Test physics**, choose **Shore** and enable **Solo selected object**. The meter reports energy in joules and impulse in newton-seconds. **Water** isolates the fluid. **Surface** isolates vibration. **Mix** brings back mechanical impacts such as the clapper. Restart repeats the experiment. Discard returns to the authored document.

For a live demonstration of the coating, solo **Sea Starboard** and **Sea Starboard fender** in separate previews. **Shore** listens to the exact selected surface. **Mix** with the owner selected follows its whole mechanical assembly. Leaving solo off monitors the shoreline together.

## Listen at the same instant

Each [48 kHz stereo track](../Examples/Breakwater/Review/Ocean-Contacts.wav) has 816,000 frames. The isolated recordings follow the same camera and preserve the original gain. Turn up the quieter tracks for detail, then compare at equal playback volume to hear their relative levels.

| Track | What drives it | Listen near |
| --- | --- | --- |
| [Wooden pier](../Examples/Breakwater/Review/Ocean-Pier.wav) | Pressure and vibration on 32 timber piles | 5.6 s, as the crest wraps around the post |
| [Rocks](../Examples/Breakwater/Review/Ocean-Rock.wav) | Direct waterline contact, wet sheet friction and landings on three skerries | 8.2 s, as water pours over the ledges |
| [Metal buoy](../Examples/Breakwater/Review/Ocean-Buoy.wav) | Water striking the steel shell and rubber fender, both coupled to the shell | 5.1 s and 13.6 s, before the clapper hits |
| [Bell](../Examples/Breakwater/Review/Ocean-Bell.wav) | The steel clapper colliding with the moving bronze rim | 5.32, 9.42, 13.79 and 14.61 s |

Compare the [exposed steel](../Examples/Breakwater/Review/Ocean-Steel.wav) with the [rubber fender](../Examples/Breakwater/Review/Ocean-Fender.wav). A segment hidden inside another closed member receives no direct wave work. Water can still excite the underlying shell through the fender. This is easiest to hear at 5.1 seconds.

The full mix includes free surf, other bodies, underwater drag, returning water, weather and spatial reflections. The mixer ranks sources by their audible pressure after propagation. Isolating a group frees voices for its quieter contacts, so summing audition files cannot reconstruct the master.

## Reproduce it

From the repository root on macOS with Metal, run the following. The render commands replace the named review files and operate in a private CLI process. The verification command removes its temporary output.

```sh
swift build -c release -j 4 --product meridian
swift build -c release -j 4 --product meridian-metal
.build/release/meridian run @scripts/OceanFilm.jsonl --project Examples/Breakwater
.build/release/meridian run @scripts/OceanFilm4K.jsonl --project Examples/Breakwater
.build/release/meridian run @scripts/OceanSwell.jsonl --project Examples/Breakwater
.build/release/meridian run @scripts/OceanListen.jsonl --project Examples/Breakwater
node Examples/VerifyOceanContacts.mjs
```

For a live view with the regular game mix, run `.build/release/meridian-metal --scene Examples/Breakwater --sequence "High Water"`. This plays the existing gameplay sequence with the new water physics. The review cameras and monitor gains live in the recipes. The optional [4K capture](../Examples/Breakwater/Scripts/OceanFilm4K.jsonl) uses a 1.5× render scale and a sharp shutter for frame-by-frame inspection.

The [assembly recipe](../Examples/Breakwater/Scripts/OceanContacts.jsonl) binds the geometry and materials and builds the two floating assemblies. [OceanStudy](../Examples/Breakwater/Scripts/OceanStudy.jsonl) loads the level and starts the moving camera. [OceanFilm](../Examples/Breakwater/Scripts/OceanFilm.jsonl) renders the moving and stationary versions. [OceanSwell](../Examples/Breakwater/Scripts/OceanSwell.jsonl) explicitly supplies the original ocean settings with the three incoming packets removed. [OceanListen](../Examples/Breakwater/Scripts/OceanListen.jsonl) exports the seven synchronized WAVs.

### Inspect in an agent session

Connect a fresh Meridian MCP worker to `Examples/Breakwater`. Run these operations in a private session because the first line loads the saved level. For MCP use the operation name as the tool and send the other fields as its arguments.

```jsonl
{"op":"runScript","path":"@scripts/OceanStudy.jsonl"}
{"op":"acoustics","ticks":479}
{"op":"bodyReport","name":"Sea Starboard","ticks":479}
{"op":"vibrationReport","name":"Sea Starboard cup"}
{"op":"sound","oceanContacts":["Sea Starboard","Sea Starboard fender"],"simulate":true,"seconds":17,"path":"@renders/Hull-contact.wav"}
{"op":"sound","oceanContacts":["Sea Starboard"],"receiverOnly":true,"simulate":true,"seconds":17,"path":"@renders/Hull-flexure.wav"}
{"op":"assert","path":"/tick","equals":328}
```

- `acoustics.oceanReceivers` lists loads before listener culling. The response has a world-space point and normal. The input uses coordinates relative to `origin`, with world axes. `body` identifies a moving owner. `breaker` identifies the bed when a sheet or landing supplied the force.
- `acoustics.oceanReturns` reports water falling back into the sea. `breakers` retains the previous estimate for unresolved shoreline groups. For a moving float, `fluids` reports residual drag after the surface charges. Add that residual to the owner's surface power once. Compare with `bodyReport.hydraulicWork × 60`.
- `sound.oceanContacts` takes a nonempty list of exact surface IDs. Include both the float and its fender to hear the whole wet boundary. Selecting just the fender leaves its share of the hull budget unchanged. Add `waterOnly` to hear the liquid or `receiverOnly` for the vibrating solid. Use `solo` separately for a whole mechanical assembly or the clapper. On MCP add `includeMedia:false` when only the file and levels are needed.
- Swift clients can query `game.oceanReceivers(involving:)`, read `game.fluidRadiation(_:)` and pass a set of IDs to `GameSound.preview` or `SoundScene`. Sound inspection and film export leave the live playhead in place.

At world tick **807** the measured timber input was 189.84 W and the three rocks received 3,268.60 W. At the same moment 5.72 W reached the buoy shell and 3.58 W reached its fender. The remaining 153.62 W plus the surface contacts account for the buoy's 162.92 W of drag, to rounding. These are mechanical watts available to the response model. Listening levels use a calibrated conversion. The [replay report](Ocean-contacts-verification.json) includes the per-tick balance, silent controls, strike times, material modes and PCM hashes.

The same contacts exist in the ordinary swell. With the breaker list empty at tick **633**, 92.10 W reached the piles, 167.03 W reached the rocks and 130.98 W reached the fender. The fender shielded the steel from direct pressure. By tick **1144** there was 21.97 W on exposed steel and 146.44 W on rubber. Remove the ocean or set gravity to zero and the isolated ocean-contact mix is silent.

### Check the material law

The verification worker also holds **Quay Rinse pile 4** at tick 668 of the ordinary swell. Giving its wood an identical material under another name produces the same samples. Changing only Young's modulus from 10 GPa to 2.5 GPa keeps the point, 0.94947 J of incident work and 1.22504 N·s of impulse unchanged. The predicted first wet mode falls from 127.62 Hz to 63.81 Hz. A separate spectrum measurement of the 0.7-second surface recordings found peaks at 126.5 Hz and 62.5 Hz. These are local resonances in a noisy, time-varying signal.

### Performance

The Apple M5 Ultra completed 1,008 offscreen frames after 12 warm-up frames of the moving-camera study. The final release averaged 74.1 fps at 1920 × 1080 and 72.9 fps at 3840 × 2160. The 99th-percentile CPU frame times were 15.50 and 15.69 ms respectively. The test advances one simulation tick and mixes 800 stereo samples per frame. Display pacing and movie compression are outside the measurement. A separate 180-frame 1080p test of the mission replay near the pump averaged 62.8 fps.

The return to gameplay still costs extra. Streaming [partial texture rows](TextureResidency.md) before the cut brought the return-frame upload down from 565,786,804 bytes to 2,352,040 bytes. The measured 80-frame comparison saw the slowest frame fall from 78.46 ms to 22.48 ms. These are observations on one machine, including the sound and geometry work that changed between builds.

## How the coupling works

1. **Wave and geometry.** The ocean evaluates gravity waves, wind and any incoming breaker packets at the simulation clock. Intersecting the moving surface with the actual triangles gives wet segments. The closing speed is the incoming velocity relative to translation and rotation, projected into the face. A receding face contributes zero new normal work. The material's impedance, porosity, friction and surface relief also control the spread, breakup and drainage of the visible wash.
2. **Available work.** For a segment of length `L` and closing speed `u`, the local model uses `h = min(u²/(2g), 0.146 m)`, `ΔV = L h u Δt`, `J = ρ ΔV u` and `E = J u/2`. Zero gravity stops this gravity-driven source. Narrow stationary members use their integrated intercepted volume to reconstruct the last half-second of spray, including at a camera cut. The final centimetres of run-up follow each face. A fine, filtered foam layer rides the water through changes in slope.
3. **Overtopping.** A local finite-volume grid moves the admitted water over the skerry. The engine measures lost work as it flows, strikes a second face or falls back into the moving sea. A resolved bed suppresses the older first-drop sound estimate. Film, return and sound share this simulation even if there is no renderer.
4. **Buoy and hardware.** The hull displaces water and responds to gravity, drag, ballast, the tether and distributed damping relative to local water velocity. Its 6 mm shell and the assembly's 265.7 kg rigid mass serve different purposes. A rod carries a hollow steel clapper inside the open bronze cup. Twelve passive rim colliders transfer collisions to the same cup geometry. Pressure on the hull and its fender shares the accepted rigid drag and impulse budget. Hydrostatic lift, viscous heat and wave damping cannot each generate another splash.
5. **Sound.** The same load drives the liquid pressure field and the member's elastic modes. Water carried by an immersed thin shell changes the modal mass and damping. Repeated elastic modes share energy in a single band. The listener receives spatially delayed, attenuated and obstructed sound. All mesh queries and mode preparation happen outside the per-sample callback.

### Authoring controls

| Control | Interpretation |
| --- | --- |
| `put.physicalMaterial` | Physical preset or shared measured properties, including a binding on the color asset. A visual `surface` tag alone retains legacy treatment. |
| `put.vibration` | Optional connected mesh, polynomial `order` 2–10, 1–24 `modes` and a `shell` choice. Eight distinct bands per member reach playback. The ledge uses a closed connected component of the visual mesh, keeping the small detached details in the render. |
| `put.radiusOfGyration` | Three local radii in metres. Each principal moment is mass times radius squared. Omit for the collider-derived moments. |
| `put.waveDamping` | 0–4 times the critical linear heave damping approximation for a positive sealed displacement. The distributed impulses also resist roll. |
| `constraint.link.swingDamping` | Rod swing resistance relative to endpoint B's rotating frame in N·m·s/rad. It applies opposite impulses at the same world point. |

### Model limits

The far field is an analytic swell. In the game the three larger incoming waves have authored locations, heights and times. Actual intersections, friction, landing energy, buoy motion and ringing are solved from state. The packet-free film isolates the background wave field. A finite local bed handles overtopping. Pressure fronts, return wakes and spray approximate the effect on the surrounding sea. This model does not solve a global two-way 3D ocean, an air cavity or a fully elastic hull. The assembly uses a displacement proxy, and the bell's free elastic modes omit details such as mounting compliance. Interior masking applies to connected, watertight mesh members of one moving displacer within the 131,072-triangle topology limit. Open sheets can receive pressure but cannot hide another member. Dense shelf drainage can form parallel streams. The live budgets are eight local liquid voices and twelve contact voices.

For the physical background, see [MIT's notes on excitation and radiation](https://ocw.mit.edu/courses/2-24-ocean-wave-interaction-with-ships-and-offshore-energy-systems-13-022-spring-2002/resources/lecture10/) and [OpenFAST's discussion of distributed loading and damping](https://openfast.readthedocs.io/en/main/source/user/hydrodyn/modeling_considerations.html). Meridian uses a finite-span approximation to the [reactive load on a submerged bending plate, equations 10–14](https://www.mdpi.com/2077-1312/13/8/1551). The [bell modelling study](https://www.nature.com/articles/s40494-021-00620-2) provides context for geometry-dependent partials. Material constants, loss controls, playback limits and motion measurements here are specific to this project.
