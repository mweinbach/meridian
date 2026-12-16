# Handoff: box ragdolls settling late, and `corners` against meshes

Branch `t3/ragdoll-settling-mesh-corners`, on top of 4b0d9cc. Everything below is in the WIP commit. Nothing is pushed.

## State of the code (WIP, builds, pins not yet updated)

There are two new switches in `PhysicsChanges.swift`, both on by default:

- **`shared`**: a corner resists spin only with the friction that its slide leaves over: `turning = sqrt(max(0, (μN)² − |slide|²)) / μ`. This is a limit-surface budget. It is in `PhysicsConstraint.solve` (`PhysicsSolver.swift`). Warm start and begin are unchanged. `ContactSurface.shares` carries the flag. It applies only with `corners`.
- **`meshCorners`**: `corners` now also applies against a triangle mesh. "Corner" is decided from the non-mesh body's own feature at the contact: it is a corner unless a face of the body lies along the contact normal. That test is `RigidBody.flat(along:)`, added at the end of `PhysicsNarrowphase.swift`. It handles hull faces, compound hulls and box faces (`radius == 0 && |local|.max > 1−1e-4`). Capsules, cylinders and meshes are never flat. Mesh-against-mesh is never a corner. The code is in `ContactSurfaces.contact` (the `corner` variable). It applies only with `corners`.
- Plumbing: `PhysicsWorld.swift` and `TurningReport.swift` copy `changes.shared` and `changes.meshCorners` into `surfaces`.

Not done yet:

- **Pins.** These fail now. Each failure is a moved checksum, which is expected. Update each pin, and keep the old value checked with `without: [.shared, .meshCorners]`.
  - `PhysicsChangesTests.testWithTheCorrectionsEachSceneIsPinnedAgain`:

    | Scene | Old | New |
    | --- | --- | --- |
    | bridge | 58bef4f9ab9098f | 96ee45cf0ae54e01 |
    | pile | 51444b0f86fd2884 | c0cae5d753613ecd |
    | shapes | 5230e244e7566f50 | 87f675088fc9fb43 |
    | ragdolls | d15e248a097b314b | f623ae04071576df |

  - `PhysicsChangesTests.testTheSwitchesNameEveryCorrection`: append `"shared", "meshCorners"`.
  - `JointBenchmarkTests.testFiguresKeepBoxLimbsUnlessCapsulesAreAskedFor`, lines 89–98:

    | Line | Old | New |
    | --- | --- | --- |
    | 89 | d15e248a097b314b | f623ae04071576df |
    | 90 | 3d5dcea0fc58692 | 1da5e3a53825973e |
    | 97 | 6870cdf9b8889cc6 | 59e49397568cd508 |
    | 98 | 91dc475c65f115ec | d82f0e669f1cfd74 |

  - `RagdollGoldenTests.testBoxLimbsFallAsPinnedWithTheCorrectionsSince`, line 52. The later set has the old values `[10124121200173400806, 439912154788399970, 9230951276952587388, 17273591732319163652]` and the new values `[10124121200173400806, 14622104459662657003, 7870448019303892180, 10492618455748059373]`.
  - `Sources/MeridianAgent/PhysicsBenchmarkCommand.swift`: the "without" help string should name `shared` and `meshCorners`. `Tests/MeridianAgentTests/PhysicsBenchmarkCommandTests.swift`, around line 96: the sorted "without all" list needs `"meshCorners"` and `"shared"`.
- **New tests** to write:
  - `flat(along:)` for a box face, a box edge and corner, and a hull face.
  - meshCorners: a box corner on a mesh resists spin, and a box face on a mesh peak does not.
  - shared: a sliding corner gets less or no spin resistance than one at rest.
- **Docs.** `Docs/Settling.md` needs: "Thirteen" switches → fifteen; the `without` paragraph; new sections for `shared` and `meshCorners`; the tables below; and the two open items revised.
- **Bundled examples.** Not checked yet. Restore `Examples/foundry.scene.json` with `git checkout` after any example run.
- **Per-tick cost.** This must be looked at before merging (see below).

Other files:

- The scratch tracer test was moved out of `Tests/` to `Handoff/ZZTraceTests.swift.txt`, so it does not run in the suite.
- The sweep harness is in `Handoff/sweep`. Its raw outputs are in `Handoff/results`.
- Delete `Handoff/` and this file before merging.

## Item 1: box-limbed ragdolls settle late. Cause: no correction; it is noise

The 60-gravity median is too small a sample. Its standard error is about 12 ticks, and rest ticks are chaotic: per-gravity values do not correlate between conditions.

Box ragdolls, 60 runs (median / mean):

| Condition | Median | Mean |
| --- | --- | --- |
| Now (4b0d9cc) | 185.5 | 211.4 |
| Without rollingLoad | 179 | 213.6 |
| Without corners | 182.5 | 235.5 |
| Without held, wedged or claimed | unchanged | |
| Without springs | unchanged | |
| Without rollingLoad, held, claimed, corners and wedged | 171 | 213.8 |
| Capsule ragdolls, now | 157.5 | 176.6 |

Over larger sets, now vs before rollingLoad:

| Set | Now (median) | Before rollingLoad (median) |
| --- | --- | --- |
| k 0–239 | 181 (mean 204.4) | 181 (mean 211.0) |
| k 240–479 | 177 | 182.5 |
| k 480–959 | 179 | 181 |

So no single correction delays box heaps.

The one real defect: 2 of 960 runs never slept at 4b0d9cc (k=298, k=328), against 0 before rollingLoad. At k=298 a figure crawls across the floor at about 3.6 mm/s forever (13 cm from tick 1000 to 3000) while rocking on corners. Results of things tried on it:

| Change | Result |
| --- | --- |
| Turning any one correction off at tick 1000 | Does not stop it (drift over 600 ticks 0.044–0.047) |
| Velocity iterations 48 / 64 | Drift 0.019 / 0.013 |
| 8 or 2 substeps | It sleeps |
| Cold start | Worse (0.34) |
| Position iterations 24, calming off, tipping resistance at corners | No change |

It is an unconverged-velocity-solve ratchet. With `shared` and `meshCorners` on, k=298 sleeps at 267 and k=328 at 181. That is luck, not a fix; keep it as an open item.

I also tried tipping resistance at corners. 60-run median 184.5; over 240-run sets 181.5 / 182 with never-slept 0. No gain, so not adopted.

With both new switches on, box ragdolls:

| Set | Runs | Median | Mean | Never slept |
| --- | --- | --- | --- | --- |
| 60-gravity sweep | 60 | 178 | 210.4 | 0 |
| k 0–239 | 240 | 181 | 205.1 | 0 |
| k 240–479 | 240 | 181 | 229.0 | 0 |
| k 480–959 | 480 | 181 | 224.2 | 0 |

The target is ≤180 on the standard 60-run sweep, and that is met (178).

## Item 2: `corners` against meshes. Cause found

Landscape, k 0–239 (240 runs):

| Condition | Median | Mean | Never slept |
| --- | --- | --- | --- |
| Now (no mesh corners) | 616 | 726.8 | 0 |
| Corners on every mesh pair | 643 | 774 | 1 |
| Body-feature mesh corners (meshCorners alone, without shared) | 692.5 | 856.4 | 0 |

So the suggested hypothesis, a face resting on a peak or ridge, is wrong: excluding those makes it worse. The 95% CI of the median difference vs now is +27 to +130.

When I took identical states at tick 300 and only then turned mesh corners on, there was no systematic change (54 runs later, 52 earlier, mean +5). The cost is paid while bodies land and tumble, not on the last movers.

The real cause: a corner's spin friction was a separate, full μN budget on top of the sliding friction. A tumbling body that hits a mesh at one point while sliding gets extra spin braking it should not get. That changes how heaps pile up and leaves more bodies rocking in hollows. The last bodies awake are balls and capsules in hollows.

The fix is `shared`, the limit-surface budget above. Both switches on vs today:

| Set | Both on: median / mean / never | Today: median / mean / never |
| --- | --- | --- |
| Landscape k 0–239 | 629 / 729.9 / 0 | 616 / 726.8 / 0 |
| Landscape k 240–479 | 584 / 689.0 / 0 | 594.5 / 685.1 / 0 |
| Landscape, pooled 480 | 606 / 709.5 / 0 | 603.5 / 706.0 / 0 |

Pooled: 246 runs later, 232 earlier, mean difference +3.5, CI −28.5 to +36.5. That is no difference.

Other combinations:

| Condition | Median / mean / never |
| --- | --- |
| `shared` alone, pooled 480 | 658.5 / 768.2 / 1 (later) |
| `shared` plus corners on all mesh pairs, k 0–239 | 653 / 765.4 / 0 |

Other scenes, both on vs today:

| Scene | Runs | Both on: median / mean / never | Today: median / mean / never |
| --- | --- | --- | --- |
| Pile | 240 | 515.5 / 550.5 / 0 | 524 / 558 / 0 |
| Mound | 240 | 542.5 / 603.5 / 0 | 559 / 624 / 0 |
| Shapes | 60 | 476 / 502.1 / 0 | 446 / 462 / 0 |
| Capsule ragdolls | 60 | 161.5 / 171.3 / 0 | |
| Capsule ragdolls, k 0–239 | 240 | 162 / 181.4 / 0 | 163 / 178.8 / 0 |

The shapes regression is worth a look.

## Benchmark table (checksum at 120 ticks; before = without shared,meshCorners)

From `trace bench all` while the machine was loaded (load average 14–20):

```
pile      rest 559 -> 612   ms 5.9 -> 5.84   moved by shared
shapes    rest 461 -> 365   ms 8.06 -> 7.96  shared
landscape rest 516 -> 388   ms 9.21 -> 12.5  shared, meshCorners
scatter   rest 31 -> 31     ms 64.3 -> 64.2  meshCorners (checksum b742a45b46446c6a -> c75c75eb55985b54)
bridge    rest 1457 -> 1429 shared
ragdolls  rest 152 -> 184   shared
mound     rest 633 -> 606   ms 14.9 -> 18.4  shared
crowd     rest 94 -> 96     shared (25fb0fd5b97b3491 -> 2c9b8e713980acb)
ragdolls capsule rest 151 -> 139 shared (c8f3314bdc04d9b -> 2f6b4cf9c7d91fc5)
crowd capsule    rest 94 -> 94  shared (c51622330ae46736 -> 1322fc6ba5b64916)
unchanged: stack, pyramid, chain, cart, piles, field, mill, rollers, sprung, loaded
```

The full output is in `Handoff/results/bench.txt`.

**Open question: per-tick cost.** Milliseconds per solved tick, least of 5 runs over 600 ticks:

| Scene | before (both off) | noMesh (shared on) | noShared (meshCorners on) | now (both on) |
| --- | --- | --- | --- | --- |
| Landscape | 9.17 | 8.47 | 12.4 | 12.4 |
| Mound | 14.7 | 20.1 | 15.2 | 19 |

For mound, the cost follows the trajectory: shared moves the trajectory, and meshCorners does not move mound at all. For landscape, meshCorners adds about 3 ms per tick. I could not tell whether that is the trajectory (more awake bodies or rows) or real per-contact cost (`flat(along:)` loops over hull faces, plus extra spin rows). I was adding a rows / iterations / awake-bodies printout (`trace timing`, in `Handoff/sweep/Sources/trace/bench.swift`) when I stopped. Run it next: `./.build/release/trace timing landscape,mound`.

## What I would do next

1. Run `trace timing landscape,mound`. If rows per slice and awake bodies explain the landscape cost, it is the trajectory. If not, cache `flat` per body feature or test only the support face.
2. Update the pins and the agent command, and write the three new tests (see "Not done yet"). Then run the filtered tests:
   `swift test --filter "PhysicsChangesTests|JointBenchmarkTests|RagdollGoldenTests|CornerSpinTests|WedgedSleepTests|UnclaimedContactTests|RollingLoadTests|SqueezedSleepTests|SweepStallTests|PhysicsBenchmarkTests|RagdollCapsuleTests|PhysicsBenchmarkCommandTests"`.
   The last run, before the pin updates: 44 tests, 10 failures, all of them the moved pins listed above.
3. Check the bundled examples for output changes, and restore the scene files afterwards.
4. Write up `Docs/Settling.md`. Item 1 is explained as noise, with the crawl at k=298 as a new open item. Item 2 is fixed by `shared` together with `meshCorners`. `shared` alone delays the landscape.

## How the sweeps were run

`Handoff/sweep` is a SwiftPM package. It depends on this worktree by absolute path; edit `Package.swift` if the checkout moves. Copy it out of the repo, then:

```
swift build -c release -Xswiftc -enable-testing     # always pass -enable-testing
T=./.build/release/trace
$T landscape 240 0 - 0 fast                    # rest-tick sweep, k 0..239; prints median/mean/never and the tick list
$T landscape 240 240 meshCorners 0 fast        # same, without a switch (comma list, or "all")
$T ragdolls 60 0 - 0 fast                      # box ragdolls; last arg 1 = capsule limbs
$T ragdolls 1 298 - 0                          # bodies blocking sleep, per run
$T ragdolls 1 298 - 0 switch 1000 <prefix>     # turn switches off mid-run
$T landscape 1 5 - 0 branch 300 0              # branch identical state at a tick
$T bench all ; $T bench ragdolls,crowd capsule # checksum before->now, rest tick, ms per tick
$T timing landscape,mound                      # cost split by switch (new)
```

- Gravity for run k is standard·(1+k·10⁻⁶), over 3,000 ticks. A heap still awake at 3,000 counts as 3,000.
- `fast` mode stops each run at rest. It gives the same rest ticks as the full run (checked: 616 / 726.8).
- `Handoff/results/cmp.py` compares two tick lists: later/earlier counts and a bootstrap CI of the median difference. `summ.py` summarises one list.
- A 240-run landscape sweep takes about 20–25 minutes on this machine.
