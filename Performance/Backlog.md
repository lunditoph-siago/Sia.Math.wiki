# Optimisation Backlog

Open hypotheses, each with the evidence that motivates it and the check that would confirm or kill it.
This page is hand-maintained; [Reports/Leaderboard](Reports/Leaderboard.md) is the mechanical version and
should be consulted first — it ranks by measured ratio, this page ranks by expected value.

Every entry follows the same shape so it can be picked up cold:

> **Hypothesis** · what to change · **Evidence** · why it might work · **Check** · the command that
> decides it · **Risk** · what it could break.

---

## A. Measurement gaps — close these first

Nothing on this list is an optimisation; they are all "we cannot currently tell". Every one of them
costs less than the optimisations below and makes those optimisations measurable.

### A1. Benchmark `Frustum`

**Hypothesis** — `Frustum.Contains`/`Intersects`/`CreateFromViewProjection` were rewritten to
`Vector256` SoA (from six branchy scalar dot products) and to `math.transpose` (from a scalar gather),
but there is no benchmark, so the win is unrecorded and unprotected.
**Evidence** — the rewrite landed; the ledger has zero rows for it.
**Check** — add `FrustumContains` / `FrustumIntersects` / `FrustumFromViewProjection` classes;
Tier 4 (trend-only, no BCL baseline). Then `siaperf run --filter '*Frustum*' --repeat 3`.
**Risk** — none.

### A2. Benchmark the scalar `math` surface

**Hypothesis** — the scalar overloads were swept and concluded optimal, but that conclusion is not in
the ledger and cannot be regression-checked.
**Evidence** — 0 of 272 classes target scalar `math`; the baselines (`System.Math`, `MathF`) are Tier 1
and trivially available.
**Check** — a `scalar.cs` suite mirroring the vector one.
**Risk** — none.

### A3. Benchmark `double2/3/4`

**Hypothesis** — the double vector types are the largest untracked surface with real AVX-512 headroom
(4-wide doubles fit `Vector256`, 8-wide fit `Vector512`), and nothing watches them.
**Evidence** — 12 of 15 generated vector types have no benchmark at all.
**Check** — a `double4.cs` suite; no BCL baseline exists, so Tier 4 unless the Unity oracle is wired in.
**Risk** — none.

### A4. Wire the Unity oracle in as a *performance* competitor

**Hypothesis** — `com.unity.mathematics` is already available locally as a correctness oracle and is
the only Tier 1 baseline that exists for `double*`, `int*`, `uint*`, `float3x3`, quaternion
`exp`/`log`, and scalar `math` — exactly the untracked components.
**Evidence** — see [Baselines](Baselines.md#the-unity-oracle-as-a-performance-competitor). The tracker
already handles arbitrary provider prefixes, so `Unity_` methods need no ingestion change.
**Check** — add `Unity_` methods behind `#if HAS_UNITY_ORACLE`; confirm a fresh clone still builds.
**Risk** — licensing — the constraint is on vendoring source, not on benchmarking a local checkout;
publish results as "Unity 1.3.2, local checkout", never as vendored data.

### A5. Replace the per-lane `MathF` baselines

**Hypothesis** — nine transcendental matchups compare 4-lane SIMD against four scalar calls, so their
ratios mostly measure lane width.
**Evidence** — [Baselines](Baselines.md#per-lane-scalar-baselines-are-weak).
**Check** — hand-written `Vector128<float>` polynomial references for `Acos`, `Asin`, `Atan`, `Pow`,
`Sign`, `Sinh`, `Cosh`, `Tan`, `Tanh`.
**Risk** — the ratios will get worse. That is the point.

---

## B. Instruction-selection hypotheses

### B1. Extend explicit FMA beyond `mul()`

**Hypothesis** — the JIT never fuses `a * b + c` on its own. `MatrixMultiplicationEmitter` was changed
to emit explicit `FusedMultiplyAdd` and that single change put `Matrix4x4Mul`, `Matrix3x2Mul` and
`QuaternionMul` 2–5× ahead of `System.Numerics`. `mad`, `lerp`, `smoothstep`, `remap`, `unlerp` and
the transform paths are all the same shape and were not converted.
**Evidence** — the landed win; plus the ISA report will show which candidates emit zero FMA
instructions on an FMA-capable host (query in [ISA-Matrix](ISA-Matrix.md#reading-the-evidence)).
**Check** — convert one (`mad` is the cleanest), `siaperf run --filter '*Mad*' --repeat 3`, compare
labels `before`/`after`.
**Risk** — FMA rounds once where `a*b+c` rounds twice. Results change in the last ulp; the fuzz suite's
`Exact` tier will fail and those functions must move to `Loose`. Do not convert anything whose exact
rounding is contractual.

### B2. AVX-512 exponent/mantissa instructions for the transcendental set

**Hypothesis** — `vgetexpps`/`vgetmantps`/`vscalefps` do in hardware what every `log`/`exp` software
implementation does by hand in its first and last steps.
**Evidence** — the host supports `Avx512F` with `.VL`, so these are available on 128- and 256-bit
operands, not just `zmm`. The ISA report currently shows no AVX-512 mnemonics anywhere.
**Check** — prototype `exp2` and `log2` behind `Avx512F.IsSupported` with the existing portable path
as fallback; `siaperf run --filter '*Exp2*|*Log2*' --repeat 3`.
**Risk** — high. This is the biggest single opportunity and also the one most likely to fail on
portability grounds: the fallback must stay first-class, and a `Vector512`-only implementation is
useless in the browser. Follow the portability policy in [ISA-Matrix](ISA-Matrix.md#portability-policy).

### B3. `vpternlogd` for the NaN-aware min/max/select triples

**Hypothesis** — `min`/`max` currently build a mask with `BitwiseOr(LessThan(x, y), IsNaN(y))` and
then `ConditionalSelect` — three bitwise ops that `vpternlogd` computes in one.
**Evidence** — the pattern is visible in `MathFunctionCatalog`'s `min`/`max` emitters; AVX-512F is
supported on the host.
**Check** — rewrite one, verify the disassembly actually contains `vpternlog` (this is a sub-2ns
operation, so **the disassembly is the evidence, not the timing**), then measure.
**Risk** — medium. `min`/`max` were deliberately routed through `float.MinNumber`/`MaxNumber` to get
Sia's NaN semantics right — any rewrite must preserve that exactly, and the fuzz suite is the check.

### B4. `vrsqrt14ps` / `vrcp14ps` for `rsqrt` and `rcp`

**Hypothesis** — the AVX-512 14-bit approximations may remove the Newton-Raphson step the 12-bit
SSE forms require.
**Evidence** — `rsqrt`/`rcp` are on the physics hot path (`PhysicsFloat3RcpFull`,
`PhysicsFloat3RsqrtFull` already exist as benchmarks, so this is immediately measurable).
**Check** — `siaperf run --filter '*Rcp*|*Rsqrt*' --repeat 3` before and after.
**Risk** — precision changes; and dropping a Newton step is only valid if callers tolerate ~14 bits.

### B5. `vblendmps` opmask selection

**Hypothesis** — blending under an opmask register instead of a vector mask frees a vector register and
removes the mask materialisation.
**Evidence** — `vblendvps` shows up throughout `select()`-shaped code.
**Check** — disassembly first; timing second.
**Risk** — a previous `select()` SIMD rewrite was a **false positive** caused by a loop-invariant mask
and was reverted. Any new attempt must vary the mask per call.

---

## C. Known open gaps with a diagnosis

### C1. `TransformPoint` / `TransformNormal` shuffle overhead

**Hypothesis** — after the `mul()` FMA fix and the vector copy-constructor fix, these went from 2.49×
and 1.40× slower to 1.38× and 0.98×. The residual gap was diagnosed as shuffle overhead, not
arithmetic, and was judged to need a **new dedicated API** rather than a further micro-optimisation.
**Evidence** — the diagnosis is recorded but the API was never designed.
**Check** — design the API (a point/normal transform that avoids the round-trip through the general
`mul(matrix, vector)` shape), then measure against `Vector3.Transform`/`TransformNormal`.
**Risk** — public API surface change. The repo has not shipped a release, so an incompatible change is
cheap right now — that will not stay true.

### C2. `mul(squareMatrix, rectangularMatrix)` overloads do not exist

**Hypothesis** — `MatrixMultiplicationEmitter.GetSignatures` only emits both-square and both-non-square
combinations, so mixed shapes are simply missing from the API.
**Evidence** — noted in the code repo's `CLAUDE.md`; unrelated to the convention fix.
**Check** — not a performance item; it is an API gap that blocks benchmarking the rectangular shapes.
**Risk** — none.

### C3. `ceilpow2` vector form — closed, do not retry blindly

Delegating the per-lane `ceilpow2` to `BitOperations` **regressed** and was reverted: unlike
`popcount`/`lzcnt`/`tzcnt`, `ceilpow2` is not a single hardware instruction, so the per-lane extract
and re-pack cost more than the composed SIMD form. Recorded here so the idea is not re-proposed.

---

## D. Platform

### D1. Browser/WASM sweep

**Hypothesis** — the browser target has different economics: without AOT, **dispatch count dominates
instruction count**, so an implementation with more instructions but fewer virtual calls wins.
**Evidence** — earlier WASM work fixed the 4x4 inverse, quaternion conjugate/inverse, and gave
`transpose()` a portable non-`Sse` fallback for exactly this reason.
**Check** — `siaperf run --platform browser` against the `Sia.Math.Benchmarks.Browser` project. The
tracker records `platform` and never mixes it with desktop, but the browser runner is **not yet
wired** — `BenchmarkInvocation` only launches the desktop project today.
**Risk** — none; this is a tooling gap.

### D2. No ARM data

Every `Arm.*` ISA reports unsupported on the only collection host, so the `AdvSimd` classification path
in the ingester has never executed. Any claim about ARM performance in this repo is currently
unfounded.
