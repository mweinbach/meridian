# Rebuild Mara

Mara has an editable [control GLB](../../Art/Models/Mara/Mara.control.glb) and a [finished GLB](../../Art/Models/Mara/Mara.glb) used by both Breakwater levels. The [native detail pass](Detail.swift) builds the finished asset directly from the control. Neither Python nor the external source downloads are needed to render or refine the shipped character.

## Rebuild the finished model

These commands use the SwiftPM release module on the development Mac. Run them from the repository root. Choose a new output filename for each bake.

```sh
swift build -c release -j 4 --product meridian
bin="$(swift build -c release --show-bin-path)"
actor=Examples/Breakwater/Art/Models/Mara
swiftc -O -parse-as-library -I "$bin" "$bin/Meridian.o" \
  Examples/Breakwater/Scripts/Character/Detail.swift -o .build/finish-mara
.build/finish-mara "$actor/Mara.control.glb" .build/Mara.detail.glb
cmp "$actor/Mara.glb" .build/Mara.detail.glb
```

The input has 410,628 triangles. The finish splits twelve indexed surfaces, including the face, both eyes, lid margin, tear ducts, coat, knit, cuffs and fingers. The output has 1,099,014 triangles, 606,956 vertices, 48 parts, 54 joints, six animation clips and the original ten face shapes. New vertices inherit skin influences by joint identity. Each expression is evaluated on the refined surface before storing its new deltas. The original vertices remain a prefix for motion and cloth binding.

The face uses 4096 × 4096 base color, tangent normal and packed occlusion, roughness and oil maps. Follicle pigment and slopes share the same field. The iris, canvas, knit and leather charts use 2048 × 2048 maps. The fine grooves in the hide affect both its normals and its roughness. The brass fittings use 1024 × 1024 maps. These details are procedural additions to the source charts.

Run `meridian run @scripts/MaraDetail.jsonl --project Examples/Breakwater` with the release CLI on macOS to regenerate the [portrait](../../Review/Mara-portrait.png), [front view](../../Review/Mara-front.png), [skin study](../../Review/Mara-detail.png), [coat](../../Review/Mara-fabric.png), [handwheel grip](../../Review/Mara-grip.png) and [seven-second in-engine shot](../../Review/Mara-Detail.mp4). This replaces those review files and restores Last Light in the session. The grip comes from tick 1,714 of the actual player replay.

Run `MERIDIAN_VERIFY_MARA=1 swift test -c release -j 4 --filter 'RefinedRigTests|GarmentTests|BootPlacementTests'` to check every clip at 60 Hz, cloth contact and footing. The triangle check projects each child onto its moving parent. It detects collapsed or reversed children without flagging a legitimate turn of the whole limb. It does not test for crossings between unrelated parts.

## Build with the project tools

After compiling `.build/finish-mara`, run `node Examples/VerifyMara.mjs` from the repository root. The [verification script](../../../VerifyMara.mjs) opens a temporary project through MCP with separate model, surface and scene folders. The character worker reads `sourceImages`, bakes the 16 PNGs and stages the model. A second session reviews and merges it. A fresh session verifies the rig, compares the complete GLB to the shipped file and checks that the control stayed intact. The temporary project is removed on exit.

To keep the charts for your own edits, choose a new folder in a project copy and run the following command from the repository root.

```sh
.build/finish-mara Examples/Breakwater/Art/Models/Mara/Mara.control.glb \
  --maps Examples/Breakwater/Art/Surfaces/Mara-study
```

The filenames are GLB image indices. Pass just the desired charts to [`refineModel`](../../../../Docs/GeometryDetail.md#animated-control-meshes) using `replaceImages`. For example, use index 3 for the iris, 5 for canvas normals or 15 for the shared leather surface properties. Omitted maps retain their original bytes.

## Rebuild the control from its original sources

Download the raw [head](https://github.com/ibrews/VitruvianGodot/blob/8b643c3e72f39cb2f775ddeeac1612f70a9e1606/godot_project/vitruvian_head.glb) and [body](https://github.com/ibrews/VitruvianGodot/blob/8b643c3e72f39cb2f775ddeeac1612f70a9e1606/godot_project/vitruvian_body.glb) from the pinned VitruvianGodot revision. Keep the original names, `vitruvian_head.glb` and `vitruvian_body.glb`, in a folder outside the project. See the [character credits](../../CREDITS.md).

Run these commands from the repository root. The reference build used Python 3.14.10 on Apple silicon. The pinned numerical packages help reproduce the same floating-point results.

```sh
python3.14 -m venv .build/mara-artist
.build/mara-artist/bin/python -m pip install numpy==2.5.5 scipy==1.18.1
.build/mara-artist/bin/python Examples/Breakwater/Scripts/Character/rebuild.py \
  --source "$HOME/Downloads/vitruvian-source" \
  --output .build/Mara.control-check.glb --check
```

The wrapper copies the artist modules and both inputs to a temporary directory. It reads the 16 embedded PNGs directly from `Art/Models/Mara/Mara.control.glb`, including the original face color and normal maps. It verifies both source GLBs and both face maps by SHA-256, then runs `keeper.py -all -fitted`. Breakwater’s animation code generates the clips. The build uses no upstream motion tracks.

`--check` compares the entire control output against its reference. A difference returns exit code 1 and leaves the new file for inspection. `--reference PATH` selects another control copy. Recheck the part selection and expected triangle count in Detail.swift after topology edits.

## Rebuild the tied hair

The four groom files keep the hand-placed scalp guides. [bun.py](bun.py) reads the fitted scalp edge from the adjacent Mara.glb and adds short hairs at the forehead, temples and part. It also regenerates the nape, the interleaved locks in the bun, the finer underlayer and the loose tips. It uses the Python standard library and a fixed seed.

```sh
python3 -B Examples/Breakwater/Scripts/Character/bun.py \
  --output .build/MaraHair.check --check
```

Choose a new output directory for each check. The command verifies all four files byte for byte against the full-resolution project. Use `--source PATH` to select another Mara groom folder. To change the style, edit the recipe and omit `--check`. Replace all four approved grooms together in a project copy, then run [Assemble.jsonl](../Assemble.jsonl) to update the settled hair poses saved in both levels. The script also replaces those levels, so preserve any unscripted edits first.

## Change the character

* Start with `uniform.py` for the gloves, trousers and boots, and `actions.py` for the grip and release timing.
* Edit the coat in `tailoring.py`, the scarf return in `wool.py`, and the fastenings and badge in `hardware.py` and `emblem.py`. Keep the scarf attachment aligned with its cloth driver.
* Use `portrait.py` and `scalp.py` for the face and hairline. The separate groom files, earrings and garment settings are attached in [Keeper.jsonl](../Keeper.jsonl).
* `atelier.py`, `surface.py` and `geo.py` supply geometry and export helpers. `performance.py` and `locomotion.py` generate facial motion and travel cycles. The blink, refocus and small head movement around the opening flash belong to **On watch**. The pump and bell use separate action clips.

Keep new helper modules beside `keeper.py` and import them from the generator. Rebuild without `--check` and choose a fresh output such as `.build/Mara.study.glb`. Existing files are never replaced. Before promoting a candidate, compare the printed part indices with the garment bindings in `Keeper.jsonl` and review the hands, seams and animation in a project copy. Keep the edited source modules with the approved GLB.
