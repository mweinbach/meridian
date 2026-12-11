# Hearing the surface under the water

[Play the 48 kHz stereo comparison](../dist/Previews/Water-Materials.wav). A short pour plays on wood, stone, steel and rubber. At 6.4 seconds a steady supply starts the same order again. The comparison adds 6 dB to every take and fades the edges. No material gets a separate listening gain. The [individual WAVs](../dist/Previews/WaterMaterials) preserve the digital output of the experiment.

| Fixed panel | Pour starts | Stream starts | Mass | First wet mode | Time to decay 60 dB |
| --- | ---: | ---: | ---: | ---: | ---: |
| [Wood](../dist/Previews/WaterMaterials/Stream-Wood.wav) | 0.0 s | 6.4 s | 2.61 kg | 418.7 Hz | 73 ms |
| [Stone](../dist/Previews/WaterMaterials/Stream-Stone.wav) | 1.6 s | 10.0 s | 10.19 kg | 500.6 Hz | 137 ms |
| [Steel](../dist/Previews/WaterMaterials/Stream-Steel.wav) | 3.2 s | 13.6 s | 30.07 kg | 562.5 Hz | 915 ms |
| [Rubber](../dist/Previews/WaterMaterials/Stream-Rubber.wav) | 4.8 s | 17.2 s | 4.29 kg | 23.1 Hz | 490 ms |

The mode and decay columns describe the first modeled mode within the output band at tick 31 of the stream. They describe a vibrating member. The whole splash contains many frequencies. The rubber panel couples little work into sound, and its lowest mode may be hard to hear on small speakers.

### Change one property

[Listen to just the vibrating panel](../dist/Previews/Panel-Stiffness.wav). At 0, 1.6 and 3.2 seconds the same litre hits the same geometry. Only Young’s modulus changes, from 200 to 112.5 to 50 GPa. All three use the density, damping, surface and mounting of the original test, plus one shared 21 dB listening gain. The last two settings are hypothetical materials.

The verifier reads the rendered samples independently of the physics report. It averages the stereo channels, applies a Hann window and finds the largest peak from 100 to 800 Hz. It uses the last half of the pour recording for the decay and the whole stream recording for the continuing excitation.

| Stiffness | Predicted second mode in the pour | Measured peak in the pour | Measured peak in the stream |
| ---: | ---: | ---: | ---: |
| 200 GPa | 652.81 Hz | 652.40 Hz | 654.05 Hz |
| 112.5 GPa | 489.61 Hz | 488.75 Hz | 489.30 Hz |
| 50 GPa | 326.40 Hz | 326.20 Hz | 326.20 Hz |

For this impact position and panel shape, the second mode radiates more strongly in this band than the first. Moving the jet can change which modes are loudest.

## In Studio

Open one of the four Breakwater levels, [wood](../Examples/Breakwater/Levels/Bench-Wood.scene.json), [stone](../Examples/Breakwater/Levels/Bench-Stone.scene.json), [steel](../Examples/Breakwater/Levels/Bench-Steel.scene.json) or [rubber](../Examples/Breakwater/Levels/Bench-Rubber.scene.json). Select **Panel**, start **Test physics**, then enable **Solo selected object**. This removes unrelated sound from the pump reservoir. Choose **Mix** for the whole contact, **Water** for pressure in the liquid or **Surface** for vibration of the panel. Restart repeats the same simulation with the monitor selection intact. The inspector retains the most recent contact impulse, energy and first mode after the water stops.

![The native physics inspector measuring a steel panel](../dist/Previews/Water-Materials-Studio.png)

The [bench recipe](../Examples/Breakwater/Scripts/WaterBench.jsonl) builds the four levels with an open trough and a steadier nozzle for close inspection. It replaces those four bench files, then restores Last Light in the working session. The tank walls are the particle domain. Only the panel is an additional collider. The fixture hardware is visual.

To hear the exact comparison stream in the detailed rig, load the chosen bench and run [ListeningStream.jsonl](../Examples/Breakwater/Scripts/ListeningStream.jsonl) at tick zero. It repositions the nozzle and listener and increases the flow variation to match the isolated experiment. The four resulting panel solos matched the comparison inputs byte for byte. This batch does not save the altered level.

```jsonl
{"op":"load","path":"@scenes/Bench-Steel.scene.json","details":false}
{"op":"runScript","path":"@scripts/ListeningStream.jsonl"}
{"op":"acoustics","name":"Panel","ticks":31}
{"op":"sound","simulate":true,"seconds":3.45,"solo":"Panel","path":"@renders/Steel.wav"}
{"op":"sound","simulate":true,"seconds":3.45,"solo":"Panel","waterOnly":true,"path":"@renders/Splash.wav"}
{"op":"sound","simulate":true,"seconds":3.45,"solo":"Panel","receiverOnly":true,"path":"@renders/Panel.wav"}
```

## Repeat the controlled experiment

Run the [native batch](../Examples/WaterMaterials.jsonl) in a fresh workspace. It uses no external models, textures or recordings. The same commands work through MCP. Use the operation name as the tool and omit `op` from its arguments. Add `includeMedia:false` to `sound` for text-only replies.

```sh
swift build -c release -j 4 --product meridian
workspace="$(mktemp -d)"
.build/release/meridian run Examples/WaterMaterials.jsonl --workspace "$workspace"
node Examples/VerifyWaterMaterials.mjs --previews "$workspace/Previews"
```

Each experiment changes only `Panel.physicalMaterial` between takes. The fixed solid measures 452 × 326 × 26 mm. It uses the same order-seven mesh vibration solve in all four cases. Within each experiment the water, atmosphere, gravity, camera, random seed, geometry and mixer gains are fixed. Reflections are disabled to leave a direct path. The effects and master gains are both two for every take. Each preview advances a private copy. The master limiter still applies, so separately rendered layers need not sum exactly to the combined PCM.

The [MCP verifier](../Examples/VerifyWaterMaterials.mjs) hashes the water report and incident loads at every tick, excluding the material-dependent coupling. It checks the load budget and repeats the metal case with a new material name and three values of Young’s modulus. The optional `--previews` argument creates a new directory with both comparisons and the 24 original stereo captures. Omit the argument to run just the checks. The [measurement record](Water-materials-verification.json) contains the full hashes.

| Input | Ticks checked per surface | Ticks with contact | Normal impulse | Dissipated at panel |
| --- | ---: | ---: | ---: | ---: |
| Metered stream | 207 | 150 | 9.6763 N·s | 7.9391 J |
| One litre in 32 parcels | 83 | 22 | 1.7403 N·s | 1.7379 J |

For each input, the hashes of all four incident histories were identical. Renaming steel left the combined PCM identical. Changing only its stiffness from 200 GPa to 50 GPa moved the first stream mode from 562.51 to 281.25 Hz. These checks establish that the response follows the inputs. They do not calibrate a particular real board, stone or alloy.

## How an impact reaches the listener

The particle solver measures normal work and compressive impulse against each actual face. Dynamic bodies contribute the signed work of the converged constraint. A rigidly attached face retains its coating and transfers momentum to its owner. The solver excludes resting support and viscous heat. It keeps the eight strongest faces per tank per tick. Unselected pressure remains in the tank source.

For each resolved face, the input energy is removed from the tank aggregate before the contact is spatialized. The [liquid](FluidSound.md) and the [vibrating solid](ContactAcoustics.md) use separate pressure paths. The transfer uses the [longitudinal bulk wave speed, equation 2](https://www-group.slac.stanford.edu/tf/nlcta/Trash/notes%20Fritz%20Caspers/Ultrasound.pdf#page=2) for pressure loading. Slender-member flexure uses the original bending model. With solid and liquid impedances Zs and Zw, let t = Zs / (Zs + Zw) and g = (1 − porosity)(1 − loss factor). The liquid share is g t². At most g t (1 − t) excites the member. The net impulse, effective mass and participating water mass further limit that share.

Surface relief and impact speed spread the pressure front. Wet mass lowers modal frequencies. The same [mesh mode projections](MeshModes.md) used by rigid collisions determine which modes the force excites at the impact point. The mixer retains their phase as the water continues to push and lets the energy decay when it stops. The output uses a calibrated conversion from mechanical energy to listening levels. No material name chooses an oscillator frequency or an audio asset.

This is a reduced model. The fixed panels have identical rigid collision boundaries. Their sound changes with material, while their microscopic flexure does not move individual water particles. Dynamic obstacles can exchange linear and angular momentum. A simultaneous group of contacts on one face is represented by its energy-weighted position and net impulse. The same receiver path accepts particle liquids and [ocean contacts](OceanContacts.md). Shallow basins have their own pressure model.
