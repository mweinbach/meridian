# Handoff: growth bark at forks (mirrored carried set, three-way slip)

Branch `t3/fix-growth-bark-junctions`, based on 4b0d9cc. Everything below is in the WIP commit and has not been through review. The full suite, the Studio verify, the renders and the docs are all still to do.

## The two flaws and their causes

1. **The carried (parent) set folds.**
   - Cause: it came from radial projection onto the parent's axis (`place(p, on: parent)`).
   - On the crotch side the branch's surface faces back toward the parent's axis, so radial projection turns those triangles over. That flips the normal map's tangent frame.
2. **Slip where three or more branches meet** (0.30–0.39 m on a dense oak).
   - Cause: a triangle eases out of one branch (`from`), while a corner of it would ease out of another.
   - Seam corners shared with a third branch also showed the wrong branch's coordinates.

## What the WIP code does

**`Sources/Meridian/GrowthBarkJoin.swift`**
- **Central projection, `sighted`.** A ray goes from a per-branch eye point inside the parent through the corner. Bisection finds where the ray leaves the parent's wood, and the corner takes the parent's coordinates there.
  - The eye is one branch radius back from `leaves`, toward `points[0]`, set in `join()` as `eye[b]`.
  - Vertices shared with the parent's or a sibling's triangles keep the parent's coordinates at the point itself.
- **`weight()` tracks the nearest and second-nearest source.** A tie term (`static let tie = 0.5`) eases the weight to 1 where the two are about as near.
- **`eases()`** returns per-corner (weight, from). `keeps = -2` forces weight 1.
- **`corners()`** returns `(own, under, weight, from)`. A seam corner shared with a branch other than `from` takes that branch's coordinates (`theirs`), shifted by whole repeats to sit near the others.

**`Sources/Meridian/GrowthBarkLayout.swift`**
- Adds `eye: [V3]`. `apply()` now runs in this order:
  1. `eased`
  2. `keeping` pass: a serial fixpoint that forces a corner to keep its own set wherever a triangle's `from` differs from that corner's source.
  3. per-triangle `Eased` records
  4. `unfold`
  5. vertex assembly
- Quantisation: `uv = under + kept.difference * kept.weight`, so the carried set reads back exactly and rounding error lands in the own set.

**`Sources/Meridian/GrowthBarkUnfold.swift` (new)**
- `keeping(...)`: the three-way slip fix described above.
- `unfold(...)` builds slots. Each slot is one place in one coordinate system, keyed (place, branch, from), or (place, shown branch, -1) at seams.
  - `shown()` follows the `meeting` chain, so a child meeting a parent that meets the grandparent shows the grandparent's coordinates. Without this, slip appears.
  - Own members are the parent's triangles round each seam slot. Their other corners are pinned. Earlier code cascaded through the whole branch; the single ring gave better results.
  - Slots whose users disagree by a non-integer amount are fixed.
- Untangling:
  1. Kernel moves (`open`): each free vertex of a mirrored triangle goes into its link polygon's kernel (Sutherland–Hodgman clipping).
  2. When that stalls, staged easing (`ease`) runs on a regularised mean-ratio energy (`strain`) with δ easing.
     - The reference shape is the triangle's own coordinates.
     - Stages are `[(free,4 rings),(held,4),(free,8),(held,8)]`, each starting from the best state found so far, with patience 40 rounds. "held" means a move may not turn more incident triangles over.
  3. A leftover fold that has a corner with weight 1 (and no `met`) gets a private carried value at that corner. That value gives the triangle its own shape, snapped to a whole number of 1/256 steps from `own` so the displayed uv equals `own` exactly.
- **Remove before merging:** `BARK_BUDGET` / `BARK_PROBE` env reads and their prints. These were a work-budget cap I was about to measure for cost, set by default to 4 × slot count. Keep a fixed budget, or drop it.

**`Tests/MeridianTests/GrowthBarkProbeTests.swift`** is a temporary measurement probe. Do not keep it as a test; replace it with real tests (see below).

## Measurements (release, `GrowthBarkProbeTests`)

"Mirrored first" means the carried set's signed area is below 0. Slip and strain come from `GrowthBarkJoinTests.slips` and `.strain`. Times are generation times.

| tree | old code (baseline) | kernel only | current WIP |
|---|---|---|---|
| test tree (seed 3, 60k) | 634 mirrored, slip 0 | 0 | 0, slip 0, strained 0.189 |
| Oak preset (250k) | 3677, slip 0.30 m, strained 0.4766 | 12 | 0, slip 0, strained 0.4811, 1.38 s |
| Conifer preset (200k) | 2769, slip 0.54 m, strained 0.0527 | 103 | 2, slip 0, strained 0.0561, 1.35 s |
| Coral preset (250k) | 12864, slip 6.42 m | 562 | 61, slip 3.87 m (pre-existing stem–stem "siblings" slip 3.6 m), 12.4 s |

Other numbers:
- Without unfold, the times were oak 1.13 s, conifer 1.04 s and coral 5.5 s. The coral cost (+7 s) is the outstanding problem, hence the budget experiment.
- Own-set ("second") mirrored counts are about 81 on the oak and 125 on the conifer. These are pre-existing and unchanged.
- Strain is within about 1% of baseline on the oak. On the conifer it rose from 0.0527 to 0.056, which fails the "no worse" target and needs a look.

## The leftover folds

- **Conifer.** The 1–2 left are child triangles whose three corners all sit on a sibling–sibling seam (`met` on all corners, weight 0).
  - Their slots are shared only by sibling carried triangles, not by the parent's own triangles.
  - These slots are free, but the optimiser sits in a local minimum. Likely cause: at a ridge between two siblings, both sides map onto the same parent area.
  - A private corner cannot fix these: every corner shows the carried value, so changing one would slip.
- **Coral.** The leftovers mix that same class with interior folds whose weights are below 1 at every corner.

## What I tried that did not work

- Tutte re-embedding of stalled patches: made the coral worse.
- Plain Laplacian smoothing: diverged.
- Easing without the "held" guard: the coral got worse. With the guard alone, the conifer stalls. The staged mix plus keep-best is the current answer.
- Growing the own-member ring to 1–2 rings: no better than a single ring, and slower.

## What I would do next

1. **Settle the coral cost.** Measure `BARK_BUDGET` at 1000, 4, 16 and 64 with the loop at the end of this file. Pick a fixed budget, or make the eased stages cheaper, then remove the env reads.
2. **Sibling-seam leftovers.** Give sibling–sibling seam points their own central projection: today they use the parent's coordinates at the point. Alternatively, run a held easing pass restricted to sibling seam slots with wider rings.
3. **Tests.** Add to `GrowthBarkJoinTests`:
   - The carried set has 0 mirrored triangles on the test tree and on the Oak recipe (copy the oak JSON from the probe).
   - Slip at three-way junctions is 0 on `testBranchesThatTouchRunOnToo`'s crowded crown (80k) or on the oak at 250k.
   - Count mirrored-first triangles with `Vertex.fork.sets(uv)` the way `GrowthBarkProbeTests.mirrored` does.
4. **Docs.** Update `Docs/GeneratedModels.md`: the bark paragraph (around line 351) and the "Growth." limits bullet (around line 577). Mention the remaining coral stem–stem slip, which is pre-existing.
5. **Renders.** Do the before/after crotch close-ups in all four renderers (not started). Renderer code is untouched, so frame cost is unaffected.

## Commands

- **Measure:**
  - Build: `swift build -c release -Xswiftc -enable-testing --build-tests`, about 4–5 minutes.
  - Run: `BARK_PROBE=1 /Applications/Xcode.app/Contents/Developer/usr/bin/xctest -XCTest MeridianTests.GrowthBarkProbeTests/testProbe .build/out/Products/Release/MeridianTests.xctest | grep -E "PROBE|UNFOLD"`
  - Debug builds take about 18 minutes; use release.
- **Filtered tests (as the brief asks):** `swift test -c release -Xswiftc -enable-testing --filter "GrowthBarkJoinTests|GrowthTests|FormBlendCreaseTests"`. These have not been run on the current WIP.
- **Renders (from the brief):**
  - Build with `swift build -c release --product meridian`.
  - Create the project once: `.build/release/meridian project create Lab --workspace <dir> --no-remember`.
  - Render: `.build/release/meridian run <script> --workspace <dir> --project Lab`.
  - Put before and after side by side with `/opt/homebrew/bin/montage`.
- **Budget sweep:**
  ```
  for b in 1000 4 16 64; do BARK_PROBE=1 BARK_BUDGET=$b xctest … | grep -E "PROBE|UNFOLD"; done
  ```
