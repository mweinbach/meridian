# Vibration from mesh geometry

In Studio, select a rigid part. Expand **Physical material → Vibration** and choose a closed solid or, after entering wall thickness, a thin sheet. The inspector lists the first four free frequencies, triangle count and integrated vibrating mass. **Analytic** restores the inexpensive plate or ring approximation. The rigid body retains its own mass and collision shape in either case.

## Use the actual casting

Open [Sluice No. 4](../Examples/Sluice/Meridian.project.json) or start a project session with `meridian serve --project Examples/Sluice`. These operations also work as MCP tools. They use a hollow casting whose inner and outer surfaces are joined at the lip.

```jsonl
{"op":"put","name":"Fog bell","vibration":{"shell":false,"order":10}}
{"op":"vibrationReport","name":"Fog bell","point":[0.045,0.788,0.169],"direction":[0,0,1]}
{"op":"vibrationReport","name":"Fog bell","point":[0.045,0.948,0.076],"direction":[0,0,1]}
{"op":"acoustics","name":"Fog bell","ticks":72}
{"op":"sound","simulate":true,"solo":"Fog bell","path":"@renders/Shell.wav","seconds":5}
```

The first two probes change only the point of application. The `participation` values are signed projections of the mass-normalized displacement onto the specified force direction. The first two modes form a near-degenerate pair. Compare the magnitude of the two components together, since a rotation can redistribute the response within that pair. The `acoustics` probe examines the actual impact and includes wet loading and damping. The entry scene has no recording assets.

## Author another object

Set `put.vibration` to an object to enable mesh modes, or to null to clear them. Omit `mesh` to analyze the visible geometry. An explicit mesh key selects a proxy with the same pivot and units. `shell` defaults to true when the entity has a `wallThickness`. A true shell setting requires that gauge. With `shell:false` the triangles enclose all the material, including any modeled cavity. The default polynomial order is 4. Choose 2–10 depending on convergence and the preparation budget. Do not use a closed outer skin alone as a solid when the interior should be empty.

The engine prepares eight modes per part by default. Set `vibration.modes` from 1 to 24 or use the **Modes** stepper. The report includes the individual eigenvalues. The mixer combines the squared projections of repeated eigenvalues, leaving up to eight distinct bands per member. For example, the [open bronze cup](OceanContacts.md) solves 16 modes so pairs of bending directions leave room for higher partials. A preview fork shares the solution. Scaling Young’s modulus or density rescales frequency and mass normalization without another eigensolve. Changing mesh, scale, thickness, order, mode count or Poisson ratio prepares a new basis. Mesh replacement and project reload validate dependent solutions before publication.

The solver takes the finest available static detail level within its face budget. The report includes the chosen face count and a conservative geometric error in metres. A simplified rendering mesh can break continuity or lose thin parts. Use an explicit, connected physics proxy in that case. Animated skinning and blended materials within a single structure are outside this model.

## Elastic model

`MeshModes.solve` computes the free vibration of one connected elastic part. It integrates the actual triangles. A long strip and a tapered part with the same bounding box can have different natural frequencies, node positions and responses to a strike.

Use a single midsurface and **wall thickness in metres** for sheet stock, skins or an open shell. Each triangle contributes a symmetric triangular prism of volume `area × thickness`. The model integrates each prism independently. At sharp folds it neglects the small volume corrections where adjoining prisms overlap or separate. If the mesh already includes the inner and outer wall with an edge joining them, analyze the closed solid instead. Supplying a thickness on both sides would count the wall twice.

For a solid, omit thickness. The oriented surface and a nearby reference point define signed tetrahedra. Their contributions retain concavities. Either global winding works, provided each edge of the closed boundary is traversed once in each direction.

The solver welds UV and normal splits by exact position. It rejects degenerate triangles, duplicate faces, edges incident to more than two faces, disconnected fans around a vertex and separate parts in a single solve. Open edges are valid for midsurfaces. The solver does not test every pair of triangles for self-intersection. Use a clean connected proxy for assemblies, holes in a solid or large scans. The offline limit is 131,072 triangles.

### Free vibration and units

The implementation uses the Cartesian polynomial [Rayleigh–Ritz method of Visscher and colleagues](https://doi.org/10.1121/1.401643). Each trial displacement is a scalar monomial in three normalized coordinates multiplied by a unit axis. Choose a maximum total degree from 2 through 10. The default is 4. After removing all three translations and all three rigid rotations, the eigenproblems have 24, 54, 99, 162, 246, 354, 489, 654 and 852 degrees of freedom, respectively. Raising the degree lets a mode bend and change direction over shorter distances.

The solver integrates moments through twice the requested degree. Three tetrahedra exactly cover a triangular prism. Inside a tetrahedron the generating polynomial for its moments is the series expansion of `∏ᵢ (1 − pᵢ · t)⁻¹`, where each `pᵢ` is one normalized corner. The coefficient at powers `(a,b,c)` multiplied by `6 a! b! c! / (a+b+c+3)!` gives the volume average of that monomial. This integrates both the mass and stiffness terms through the wall, including their bending contribution.

The material is homogeneous and isotropic. For each pair of trial fields `u` and `v`, the matrices use

- `M = ∫ ρ (u · v) dV`
- `K = ∫ [λ div(u) div(v) + 2 μ ε(u) : ε(v)] dV`

Here `ρ` is density, `ε` is symmetric strain, and the Lamé coefficients use Young's modulus and Poisson's ratio. Poisson's ratio is capped at 0.4999 to keep the bulk modulus finite. Nearly incompressible materials and minute features may need more than a low-order approximation can resolve.

A principal-axis frame reduces conditioning problems on tilted thin walls. Orthogonalizing the trial fields against the six rigid fields using the mass matrix removes rigid motion analytically. The solver factors the reduced stiffness matrix and solves for reciprocal squared frequencies. This puts soft bending modes at the large end of the spectrum, which improves precision on very thin parts. A [symmetric tridiagonal reduction](https://www.netlib.org/lapack/explore-html/df/d34/group__hetrd_gac6c89000449da7196e0273911fe492b2.html) and [implicit QL iteration](https://www.netlib.org/lapack/explore-html/d3/d16/group__steqr_ga889db27ed60b61d3855c5bf5a0853a68.html) run in portable Swift. The engine transforms the requested modes back to mesh coordinates and reports `ω / (2π)` in hertz, retaining 1 to 24 modes. Symmetric parts can have several modes at the same frequency. The solver groups eigenvalues within 16 times the relative precision of the input floats, uses their mean and projects a fixed sequence of axes into each group before truncation. This keeps small changes in tessellation from arbitrarily swapping the directions of a pair.

### Check the resolution before relying on a pitch

Starting at order 4, Studio displays the change in the first frequency relative to the calculation two orders lower. `vibrationReport.refinement` includes the `referenceOrder` and a `relativeFrequencyChanges` array for every reported frequency. A value of −0.036 means a 3.6% drop. The comparison keeps the geometry, material, pose and pivot fixed. It reuses the leading block of the reduced matrix. No second surface integration is needed.

The two-order interval matters for symmetric parts. Even and odd displacement patterns can alternate, so a single extra degree may change a mode very little while the next degree changes it substantially. Values compare sorted frequencies. Near a crossing, index alone cannot identify the same shape. Changing density or Young’s modulus rescales both sets equally and preserves the ratios. These changes measure sensitivity to basis resolution. They do not bound the difference from a real object.

### Strike coordinates and verification

Pass points to `displacement(mode:at:)` and `participation(at:direction:)` in **scaled mesh-local metres including the pivot offset**. Do not subtract `center` a second time. Use a direction in the same local frame. The returned signed projections have units kg⁻¹ᐟ² because the fields satisfy `∫ ρ |u|² dV = 1`. A strike at a node contributes little to that mode. Reversing the force reverses its sign.

The scene-level `vibrationReport` accepts world points and directions and converts them to that frame. A point beyond the oriented bounds of the part is clamped along the principal axes to limit polynomial extrapolation. All points inside those bounds retain their original coordinates, including points in empty cavities. Use a collision proxy that follows the actual wall.

For fixed geometry and Poisson's ratio, multiplying Young's modulus by four doubles frequency. Multiplying density by four halves both frequency and mass-normalized displacement. Doubling every dimension, including wall thickness, multiplies mass by eight and halves frequency.

Run `swift test -c release -j 4 --filter MeshModesTests` for the [free beam reference](https://www.oden.utexas.edu/media/reports/2021/2107.pdf#page=11), a separate five-point Gauss integration check of mass normalization and rigid orthogonality, matching sheet and solid domains, and shape, scale, pose and topology tests.

### Measured accuracy and preparation cost

A free steel strip measured 1 × 0.07 × 0.01 m with a Young’s modulus of 200 GPa, density of 7,850 kg/m³ and Poisson’s ratio of 0.29. The first Euler–Bernoulli bending frequency, `4.73004² × thickness × √(E / ρ) / (2π √12 × length²)`, is 51.88472 Hz. The 3D solve gave 52.33043 Hz at order 4, 51.88045 Hz at order 6 and 51.87861 Hz at order 10. These results held to five decimal places when the midsurface went from 288 to 131,072 faces. The larger sheet took 134 ms, 328 ms and 2,030 ms respectively in single release runs.

The second check used the Sluice bronze casting with inner and outer walls, 128 radial segments and 4,864 triangles. Its Young’s modulus was 112 GPa, density 8,620 kg/m³ and Poisson’s ratio 0.29. The integrated volume of 0.001488197 m³ agreed with an independent sum of polygonal frustum volumes to within one part per million. Its mass was 12.8283 kg.

| Order | Lowest frequency | Change from two orders lower | Median preparation time |
| --- | ---: | ---: | ---: |
| 4 | 1,889.55 Hz | −67.99% | 4.6 ms |
| 5 | 1,516.20 Hz | −27.62% | 10.3 ms |
| 6 | 1,338.31 Hz | −29.17% | 26.1 ms |
| 7 | 1,296.89 Hz | −14.46% | 67.0 ms |
| 8 | 1,232.52 Hz | −7.90% | 166.7 ms |
| 9 | 1,215.43 Hz | −6.28% | 397.2 ms |
| 10 | 1,188.32 Hz | −3.59% | 868.8 ms |

On an Apple M5 Ultra, a release CLI session timed five `put` operations per row after mesh creation, clearing the prepared response before each run. Repeated reports matched exactly. The median includes the coarser comparison. No eigenvalue calculation runs during an impact or an audio callback.

At order 10 the same +Z impulse gave a combined first-pair response of 0.43527 kg⁻¹ᐟ² near the rim at `[0, 0.35, 0.123]` and 0.00335 kg⁻¹ᐟ² near the crown at `[0, 0.51, 0.03]` in local metres. The two points excite the same free frequencies at very different strengths.

**The casting is still sensitive to polynomial order.** At order 10, increasing the mesh from 128 to 512 radial segments changed the lowest computed frequency by 0.0178%. At 128 segments, raising order 8 to 10 lowered that frequency by 3.59%. Check both kinds of refinement before using a predicted frequency as a design target. The free-part model omits mounting stiffness, joint compliance and the mass of liquid moving with the part.
