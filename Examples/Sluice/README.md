# Sluice No. 4

[Watch the seawater run](Review/Tidal-release.mp4) · [Compare higher viscosity](Review/High-viscosity.mp4) · [Listen to the casting](Review/Shell.wav) · [Compare one-quarter stiffness](Review/Quarter-stiffness.wav) · [Hear just the water](Review/Channel.wav)

Open [Meridian.project.json](Meridian.project.json) in Studio. **Levels/main.scene.json** starts just after 1.36 cubic metres of seawater enter the channel. **Levels/Still-water.scene.json** contains the same rig before that input. The six camera keys never command the float, the clapper or a sound. The water and the fixture contacts drive the response.

In Studio, try **Test physics** with **Tide race** or **Fog bell** selected and enable **Solo selected object**. The channel accepts a pour, drain or push at any wetted point. Try changing gravity, then press **Restart**. **Discard** restores the authored scene.

Run `node Examples/VerifyPhysics.mjs` at the repository root for a [five-trial report](../VerifyPhysics.mjs) that reads back the generated waveform, compares motion and removes its temporary takes. The following commands use the native CLI and leave the default project link unchanged.

```sh
.build/release/meridian run @scripts/Verify.jsonl --project Examples/Sluice
.build/release/meridian run @scripts/Listen.jsonl --project Examples/Sluice
.build/release/meridian run @scripts/Viscosity.jsonl --project Examples/Sluice
```

The last command requires Metal and replaces the two high-viscosity review files. The [world guide](../../Docs/WorldPhysics.md) covers the full [authoring recipe](../Sluice.jsonl) and [film recipe](../SluiceFilm.jsonl). The [mesh study](../../Docs/MeshModes.md) reports the calculated mode frequencies and their sensitivity to polynomial order. The casting is a free-body approximation. Its predicted pitch is sensitive to the solve resolution and does not include the exact mounting conditions.

The native project generates the geometry, markings, surface maps, water, motion and sound. The overcast environment map is Greg Zaal’s [Tucker Wreck](https://polyhaven.com/a/tucker_wreck), distributed under [CC0](https://polyhaven.com/license) and shared with Breakwater.
