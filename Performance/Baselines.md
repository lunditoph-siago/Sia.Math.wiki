# Baseline Catalog

A ratio is only as meaningful as what it is a ratio *to*. This page defines every baseline family in
use, what each one proves, and the rules for adding a new one.

## Baseline tiers

Tiers are ordered by how much a win against them is worth.

### Tier 1 — an equivalent, tuned library function

`System.Numerics.Vector2/3/4`, `Matrix4x4`, `Matrix3x2`, `Quaternion`, `Plane`, and
`System.Numerics.BitOperations`. These are JIT intrinsics with dedicated hardware lowering; the runtime
team has already optimised them. Beating one is a genuine result and losing to one is a genuine bug.

**Currently used by:** all of Float2/3/4 algebra, Quaternion, Matrix4x4, Matrix3x2, BitOps, and the
`Plane` half of Physics.

### Tier 2 — a hand-written intrinsic reference

`Vector128<T>` / `Vector256<T>` static methods (`Vector128.Sin`, `Vector128.Round`, …). These are
real SIMD implementations, so the comparison is apples-to-apples, but they are general-purpose: they
handle edge cases Sia may legitimately skip. A modest win here is expected; a loss is worth chasing.

**Currently used by:** the transcendental and rounding operations on Float2/3/4.

### Tier 3 — a naive composition

A `Sys_` method that composes the operation out of simpler BCL calls because no single equivalent
exists — e.g. `Rcp` as `Vector3.One / v`, or `Aabb` overlap as three `Vector3` comparisons. This
proves Sia beats the obvious code, which is a weaker claim: the obvious code is not a competitor
anyone would ship.

**Currently used by:** `Rcp`, `Rsqrt`, `Frac`, `Saturate`, `Csum`, `Select`, `All`/`Any`, `Aabb`, and
the `RigidTransform`/`MatrixTransform` compositions.

### Tier 4 — trend-only, no baseline

The operation has no external counterpart at any tier: quaternion `Exp`/`Log`/`UnitExp`/`UnitLog`,
`LookRotationSafe`, `Frustum`, SVD, every non-`float` vector type, every matrix shape other than
`float4x4`/`float3x2`. These can still be tracked — the ledger will show if they get slower — but no
ratio should be reported for them.

## <a id="per-lane-scalar-baselines-are-weak"></a>Per-lane scalar baselines are weak

Nine operations (`Acos`, `Asin`, `Atan`, `Pow`, `Sign`, `Sinh`, `Cosh`, `Tan`, `Tanh`) are baselined
against `MathF` applied lane-by-lane. That is Tier 3 dressed as Tier 1: a 4-lane operation compared
against four scalar calls will always favour the vector implementation, and the reported ratio mostly
measures "SIMD is 4× wider than scalar", which nobody needed a benchmark to learn.

**Planned fix:** move these to a hand-written `Vector128<float>` polynomial reference, so the ratio
measures Sia's approximation quality and instruction selection rather than lane width. Until then,
read those rows as Tier 3.

## Baselines that are not equivalent

Two comparisons in the suite pit Sia against a BCL function that computes a *different* result. They
are kept because the operation counts are similar enough to be informative, but they must be labelled:

| Operation | Divergence |
| --- | --- |
| `Matrix4x4.CreateOrtho*`, `CreatePerspective*` | Sia emits WebGPU NDC (`z ∈ [0,1]`); `System.Numerics` emits OpenGL NDC (`z ∈ [-1,1]`) |
| `mul()` for every matrix shape | Sia matches Unity's column-vector convention; `System.Numerics` uses the row-vector convention. Same work, transposed operands. |

## The Unity oracle as a *performance* competitor

`com.unity.mathematics` is already wired into this repo as a **correctness** oracle
(`Sia.Math.Tests.UnityOracle`, opt-in from a sibling checkout, never vendored because of the license).
It is the most natural Tier 1 baseline that does not yet exist for the untracked components: it covers
`double*`, `int*`, `uint*`, `float3x3`, `float2x2`, quaternion `exp`/`log`, and the whole scalar
`math` surface — precisely the places where the BCL offers nothing.

**Status: not implemented.** Adding it means a `Unity_` provider prefix alongside `Sys_`/`Sia_` in a
benchmark project that references the oracle, guarded by the same `HAS_UNITY_ORACLE` symbol so a
fresh clone still builds. The tracker already understands arbitrary provider prefixes — `Provider` is
just the text before the first `_` — so no ingestion change is needed. The license constraint applies
to *vendoring the source*, not to running a local benchmark against a local checkout, but the resulting
numbers should be published as "Unity 1.3.2, local checkout" rather than as vendored data.

## Rules for adding a benchmark

1. **Pair it.** One `[Benchmark(Baseline = true)] Sys_*` and one `[Benchmark] Sia_*` in the same class.
   The tracker derives `role` from the provider prefix; an unpaired class produces no ratio.
2. **Categorise it.** `[BenchmarkCategory("Operation")]` on both methods, or
   `[BenchmarkCategory("Group", "Operation")]` where the specific name goes **last** — the scanner
   takes the last category as the operation.
3. **Tag its priority.** A class-level `[BenchmarkCategory("HighPriority" | "Normal" | "LowPriority")]`,
   per the code repo's `CLAUDE.md`. Without it, everything defaults to `Normal` and scoped runs get
   less useful.
4. **Sink the result.** Every path must end in `Sink(...)`, or the JIT will delete the benchmark and
   the ledger will record a fiction.
5. **Vary the inputs.** Use `BenchBase`'s pool. A loop-invariant input turns a branch into a
   perfectly-predicted one and has produced at least one false win in this project's history.
6. **State the tier.** If the baseline is a composition or has no counterpart, say so here, so the
   ratio is not read as a Tier 1 result.
