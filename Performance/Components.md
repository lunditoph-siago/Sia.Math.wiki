# Component Registry

The tracking matrix: every component of Sia.Math, what it is measured against, and how much of it is
actually measured today. This page is the *plan*; [Reports/Coverage](Reports/Coverage.md) is the
mechanically-scanned *state*, and [Reports/Leaderboard](Reports/Leaderboard.md) is the current standings.

Note that a component is not fine-grained enough to name a benchmark: `bitops.cs` measures `UInt`,
`UInt2`, `UInt3` and `UInt4` against the same six operations, so the reports identify a row by its
**Type** (the concrete type under test) rather than by its component. Component stays the unit of
navigation and coverage.

Status vocabulary:

| Status | Meaning |
| --- | --- |
| **Tracked** | Benchmarked against an external baseline, results in the ledger |
| **Partial** | Some operations tracked, named gaps below |
| **Untracked** | No benchmark exists yet |
| **No baseline** | Benchmarked, but nothing external to compete against — trend-only |

## Summary

| Component | Suite file | Classes | Baseline family | Status |
| --- | --- | --- | --- | --- |
| [Float2](#float2--float3--float4) | `float2.cs` | 52 | `System.Numerics.Vector2`, `Vector128<float>`, `MathF` | Tracked |
| [Float3](#float2--float3--float4) | `float3.cs` | 53 | `System.Numerics.Vector3`, `Vector128<float>`, `MathF` | Tracked |
| [Float4](#float2--float3--float4) | `float4.cs` | 52 | `System.Numerics.Vector4`, `Vector128<float>`, `MathF` | Tracked |
| [Quaternion](#quaternion) | `quaternion.cs` | 30 | `System.Numerics.Quaternion` | Tracked |
| [Matrix4x4](#matrix4x4) | `matrix4x4.cs` | 27 | `System.Numerics.Matrix4x4` | Tracked |
| [Matrix3x2](#matrix3x2) | `matrix3x2.cs` | 9 | `System.Numerics.Matrix3x2` | Tracked |
| [BitOps](#bitops) | `bitops.cs` | 24 | `System.Numerics.BitOperations` | Tracked |
| [Physics / Geometry / Transform](#physics--geometry--transform) | `physics*.cs` | 25 | `System.Numerics.Plane`, `Vector3`, `Quaternion` | Partial |
| [Scalar `math`](#scalar-math) | — | 0 | `System.Math` / `MathF` | Untracked |
| [Double vectors](#double-int-uint-and-bool-vectors) | — | 0 | none in BCL | Untracked |
| [Int / UInt vectors](#double-int-uint-and-bool-vectors) | — | 0 | `Vector128<int>` | Untracked |
| [Bool vectors](#double-int-uint-and-bool-vectors) | — | 0 | none | Untracked |
| [Square matrices 2x2 / 3x3](#other-matrix-shapes) | — | 0 | none in BCL | Untracked |
| [Rectangular matrices](#other-matrix-shapes) | — | 0 | none | Untracked |
| [SVD](#svd) | — | 0 | none | Untracked |
| [Frustum / Aabb](#physics--geometry--transform) | `physics.cs` | 3 | hand-written scalar | Partial |

**272 benchmark classes today, all as `Sys_`/`Sia_` pairs.** The generated type surface is 60 types
(15 vectors × 5 base types, 45 matrix shapes), of which 3 are benchmarked.

---

## Float2 / Float3 / Float4

The best-covered part of the library: ~52 operations each, covering arithmetic, geometry (`dot`,
`cross`, `length`, `normalize`, `normalizesafe`), rounding, comparison/selection, interpolation
(`lerp`, `mad`, `smoothstep`, `remap`, `unlerp`, `step`), and the full transcendental set.

**Baselines used**

| Kind | Baseline | Example operations |
| --- | --- | --- |
| Vector algebra | `System.Numerics.Vector2/3/4` | `Add`, `Mul`, `Dot`, `Cross`, `Min`, `Max`, `Clamp`, `Lerp`, `Abs`, `Norm`, `Sqrt` |
| Transcendentals | `Vector128<float>` static methods | `Sin`, `Cos`, `Exp`, `Log`, `Round`, `Floor`, `Ceiling`, `Truncate`, `Degrees`, `Radians` |
| Per-component scalar | `MathF`, applied lane-by-lane | `Acos`, `Asin`, `Atan`, `Pow`, `Sign`, `Sinh`, `Cosh`, `Tan`, `Tanh` |

The third tier is the weakest kind of baseline — a per-lane `MathF` loop is not what a competent SIMD
implementation would do, so beating it proves little. Those rows are marked in
[Baselines](Baselines.md#per-lane-scalar-baselines-are-weak) and should eventually move to a hand-written
`Vector128` reference.

**Known open items**

- `float2` is measured against `Vector2`, which is a 2-lane type; Sia's `float2` is a `Vector128` with
  two dead lanes. The comparison is fair on results but not on register pressure.
- `Rcp`, `Rsqrt`, `Frac`, `Saturate`, `Csum`, `Select`, `All`/`Any` have no direct BCL counterpart;
  their `Sys_` methods are compositions, so ratios there measure Sia against a naive composition.

## Quaternion

30 operations: construction (axis-angle, from matrix, all six Euler orders), algebra (`Mul`, `Dot`,
`Conjugate`, `Inverse`, `Normalize`, `NormalizeSafe`), interpolation (`Lerp`, `Slerp`), the
exponential family (`Exp`, `Log`, `UnitExp`, `UnitLog`), and `LookRotation`/`LookRotationSafe`.

Baseline is `System.Numerics.Quaternion` throughout, with `Vector3` for the rotate-a-vector cases.
`Exp`/`Log`/`UnitExp`/`UnitLog`/`LookRotationSafe` have **no BCL equivalent** — those rows are
trend-only.

## Matrix4x4

27 operations covering arithmetic, `Mul`, `Transpose`, `Invert`, `Lerp`, the transform trio
(`Transform`, `TransformPoint`, `TransformNormal`), the six Euler constructors, axis-angle, TRS, and
the four projection constructors (`CreateOrtho`, `CreateOrthoOffCenter`, `CreatePerspectiveFov`,
`CreatePerspectiveOffCenter`).

⚠️ **The projection constructors are not directly comparable to `System.Numerics`.** Sia's projections
emit WebGPU-convention NDC (`z ∈ [0,1]`); `Matrix4x4.CreateOrthographic` and friends emit OpenGL
convention (`z ∈ [-1,1]`). The operation counts are close enough that the timing comparison is still
informative, but the two functions do not compute the same matrix.

## Matrix3x2

9 operations against `System.Numerics.Matrix3x2`. The smallest tracked component and the one whose
baseline is the most exactly matched.

## BitOps

24 operations against `System.Numerics.BitOperations`: `PopCount`, `LeadingZeroCount`,
`TrailingZeroCount`, `Log2`, `IsPow2`, `RoundUpToPowerOf2`, each across the integer widths.

This is the component where the baseline is *strictly* stronger by construction — `BitOperations`
compiles to a single hardware instruction where one exists. Parity is the ceiling; anything above
`1.00x` is a real gap. The vector forms have no BCL counterpart at all and are composed per lane.

## Physics / Geometry / Transform

25 classes across `physics.cs`, `physics_hotpaths.cs` and `physics_remaining.cs`, covering the
operations a physics engine actually calls in its inner loop:

| Area | Operations | Baseline |
| --- | --- | --- |
| `Plane` | construct, distance, projection | `System.Numerics.Plane` |
| `Aabb` | overlap, union, contains | hand-written `Vector3` composition |
| `RigidTransform` | transform point, rotate, inverse, compose | `Vector3.Transform` + `Quaternion` |
| `MatrixTransform` | transform point, inverse, compose | `Vector3.Transform` + `Matrix4x4` |
| float3 hot paths | `rcp`, `rsqrt`, `sqrt`, `lerp`, NaN/finite checks, comparisons | `Vector3` |
| quaternion hot paths | conjugate, normalize, normalizesafe, inverse | `System.Numerics.Quaternion` |

**Gaps:** `Frustum` (`Contains`, `Intersects`, `CreateFromViewProjection`) is untracked despite having
been rewritten to `Vector256` SoA — the component most in need of a benchmark. `AffineTransform` is
entirely untracked. `Aabb`'s baseline is a hand-written composition rather than an external library,
so those ratios say "better than the obvious code", not "better than the state of the art".

## Scalar `math`

Untracked. `math.cs`'s scalar overloads (`min`, `max`, `abs`, `clamp`, `select`, `saturate`, the
bit-manipulation helpers, the transcendental wrappers) have obvious `System.Math`/`MathF` baselines
and no benchmarks at all. A prior sweep concluded the scalar path was optimal, but that conclusion is
not in the ledger and cannot be regression-checked.

## Double, int, uint and bool vectors

Untracked — 12 of the 15 generated vector types have no benchmark.

- **`double2/3/4`** — the highest-value gap. These use `Vector128<double>`/`Vector256<double>`; on an
  AVX-512 host the 4-wide double path has real headroom, and nothing currently watches it.
- **`int2/3/4`, `uint2/3/4`** — comparable against `Vector128<int>` static methods.
- **`bool2/3/4`** — no external baseline; only worth tracking as a trend if mask handling changes.

## Other matrix shapes

Of the 45 generated matrix types only `float4x4` and `float3x2` are benchmarked. Notably untracked:

- **`float3x3`** — used by `math.rotation()`'s SVD fallback and by every normal-matrix path. No BCL
  equivalent exists, so it would be trend-only, but it is a hot type.
- **`float2x2`**, and every non-square shape.
- **`mul(squareMatrix, rectangularMatrix)`** and its mirror are not merely unbenchmarked — the
  overloads do not exist in the generator at all.

## SVD

`svdRotation` / `svdInverse` are untracked. They sit on the fallback path of `math.rotation(float3x3)`,
which is exactly the path whose inlining once cost every caller 1672 bytes of stack frame. A benchmark
here would have caught that as a code-size regression rather than a mystery.
