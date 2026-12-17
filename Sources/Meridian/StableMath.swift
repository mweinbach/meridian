import Foundation

// One rounding for every build. An optimised build otherwise rewrites these
// calls: `cosf(x)` beside `sinf(x)` becomes one `__sincosf_stret`,
// `powf(x, 2)` becomes `x * x`, `powf(x, 0.5)` a square root and
// `pow(10, x)` an `exp10`. Each rewrite can differ from the plain library
// call in the last bit, so generated meshes, transforms and simulation state
// differed between a debug and a release build of the same source, and a
// handful of traced pixels with them.
//
// These module-level functions shadow the imported ones for all of the core,
// so call sites stay as written. Each is an opaque call the optimiser cannot
// pair or fold. `@_disfavoredOverload` keeps `@testable` importers, which see
// both these and the library's, on the library's without ambiguity.

@_disfavoredOverload @inline(never) func cosf(_ x: Float) -> Float { Foundation.cosf(x) }
@_disfavoredOverload @inline(never) func sinf(_ x: Float) -> Float { Foundation.sinf(x) }
@_disfavoredOverload @inline(never) func cos(_ x: Float) -> Float { Foundation.cosf(x) }
@_disfavoredOverload @inline(never) func sin(_ x: Float) -> Float { Foundation.sinf(x) }
@_disfavoredOverload @inline(never) func cos(_ x: Double) -> Double { Foundation.cos(x) }
@_disfavoredOverload @inline(never) func sin(_ x: Double) -> Double { Foundation.sin(x) }
@_disfavoredOverload @inline(never) func powf(_ x: Float, _ y: Float) -> Float { Foundation.powf(x, y) }
@_disfavoredOverload @inline(never) func pow(_ x: Float, _ y: Float) -> Float { Foundation.powf(x, y) }
@_disfavoredOverload @inline(never) func pow(_ x: Double, _ y: Double) -> Double { Foundation.pow(x, y) }
