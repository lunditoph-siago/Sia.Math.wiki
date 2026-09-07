# Optimisation Backlog

Open hypotheses, ranked by expected value, each with the evidence that motivates it and the check that
would confirm or kill it. [Reports/Leaderboard](Reports/Leaderboard.md) is the mechanical
ranking by measured ratio; this page is the human one, and it says *why*.

Every entry has the same shape so it can be picked up cold:

> **Hypothesis** · what to change · **Evidence** · why it might work · **Check** · what decides it ·
> **Risk** · what it could break.

Entries marked 📊 are grounded in measured data. Entries marked 💭 are still priors — treat their
numbers as guesses until a sweep says otherwise.

**Data behind this page:** the full suite — 272 matchups, 544 benchmark bodies, 14 611 instructions,
one machine, one repetition (31 `HighPriority` matchups have two). Ratios from a single repetition are
weak (see [Methodology](Methodology.md#noise-and-the-min-of-mins-rule)) — an 8% row means nothing yet,
a 3x row means something.

**Standings:** 🟢 102 faster · ⚪ 127 parity · 🟠 43 slower, geometric-mean ratio **0.87x**.

---

## A. Measured findings — act on these first

### ✅ A1a. SVD fallback was being inlined into every caller — **fixed**

`math.rotation(float3x3)` takes a fast path for well-conditioned matrices and falls back to an SVD
extraction otherwise. Every method in `svd.cs` was marked `AggressiveInlining`, including
`svdRotation`, `svdInverse` and `singularValuesDecomposition`, so the entire cold SVD body was inlined
into the hot path of every `rotation()` and `inverse()` call site.

**The fix is to delete the attribute on those three, not to replace it with `NoInlining`.** Both were
measured, and they produce byte-for-byte identical code:

| variant | `RotationFromMatrix` | code size | instructions |
| --- | --- | --- | --- |
| `AggressiveInlining` (original) | 11.60 ns | 4 213 B | 739 |
| `NoInlining` | 10.49 ns | 1 171 B | 209 |
| **no attribute** | 10.60 ns | **1 171 B** | **209** |

(The first row was measured before the benchmark's input was fixed — see A1c — so compare the last two
against each other, not against it. Their 1% difference is single-sample noise.)

The JIT already refuses to inline a body this large; `NoInlining` adds nothing but a hard assertion
that removes the JIT's freedom for no measured benefit. So the lesson is not "annotate cold paths
differently" — it is that the original annotation should never have been there:

> **Do not put `AggressiveInlining` on a cold fallback reached through a fast-path guard.** It is not
> a hint that the fallback is cheap; it is an instruction to paste the fallback into every caller.

This is the second time this exact failure mode has cost time here — the previous one dragged a
1 672-byte SVD stack frame into every caller of `math.rotation`.

Scope note: `svd.cs` has 8 further `AggressiveInlining` attributes on the SVD's internal helpers
(`jacobiIteration`, `sortSingularValues`, `givensQRFactorization`, …). Removing those too leaves the
hot-path code size **unchanged at 1 171 B**, because they only affect the cold body — which means this
benchmark cannot tell whether they help or hurt. They were left alone; see B6.

### ✅ A1b. The `quaternion` constructor gathered its lanes through scalar registers — **fixed**

Both `quaternion(float3x3)` and `quaternion(float4x4)` had the same body, and it was branchless but not
vectorised. Two things forced values out of the vector register file:

- the masks were computed as **scalars** — `u_sign = asuint(u.x) & 0x80000000`, then
  `uint4((int)u_sign >> 31)` to broadcast the result back — an xmm→gpr→xmm round trip per mask;
- the two gathers `float4(tr, u.y, w.x, v.z)` and `float4(t, v.x, u.z, w.y)` were written as
  four-scalar constructor calls, which the JIT lowers to four extract/insert pairs each.

Together that was **19 of ~60 instructions doing nothing but move data**.

Rewritten so nothing leaves the vector registers: broadcast each component with one shuffle, compute
both masks with `ShiftRightArithmetic` on an already-broadcast lane, and assemble the two gathers with
lane-wise `ConditionalSelect`.

| | before | after |
| --- | --- | --- |
| `Quaternion CreateFromRotationMatrix` | 5.60 ns | **4.04 ns** (−28%) |
| `Quaternion RotationFromMatrix` | 10.49 ns | **7.36 ns** (−30%) |
| `Quaternion LookRotation` | 11.76 ns | **8.36 ns** (−29%) |
| `Quaternion LookRotationSafe` | 26.97 ns | **24.84 ns** (−8%) |
| `vmovd` / `vpinsrd` / `vinsertps` | 7 / 6 / 6 | **0 / 0 / 0** |
| `vpermilps` / `vpternlogd` | 2 / 2 | 11 / 11 |

`LookRotation` and `LookRotationSafe` were not targeted — they build a quaternion from an orthonormal
basis internally and inherited the fix. That is the argument for putting the work in the shared
constructor rather than in each caller.

The instruction *count* barely moved (22 movement instructions against 19). What changed is their
character: nine independent broadcasts schedule freely, where the old insert chain was serial and
crossed the vector/scalar domain on every step. The JIT also folded every `ConditionalSelect` into
`vpternlogd` on its own — 11 of them — which is the AVX-512 three-input logic op that
[ISA-Matrix](ISA-Matrix.md) lists as an opportunity, taken here for free.

**Verified bit-identical**, not assumed: a temporary test ran 200 000 random rotations spanning all
four branch quadrants through both the old scalar body and the new one and compared the raw bit
patterns of all four components. Zero mismatches. That mattered because the
`com.unity.mathematics` oracle is not checked out, so `Fuzz.*.cs` compiles out and the 1863 passing
tests do not cover ULP-level agreement — the rewrite had to be provably plumbing-only, and it is:
same operands, same operations, same order.

**Deliberately stopped short of platform-specific code.** An x86 `Sse.Shuffle(a, b, imm)` two-vector
shuffle would build each gather in 3 instructions instead of 6, cutting the nine broadcasts to about
six shuffles. The portable version already wins 28–30% and works on ARM and WASM unchanged, so per the
policy in [ISA-Matrix](ISA-Matrix.md#portability-policy) that is where this stops until a measurement
demands otherwise.

**Still blocked beyond data movement** — the trailing `normalize` is a `vdpps`/`vsqrtps`/`vdivps`
chain, and replacing it with an `rsqrt` approximation changes results. That needs the oracle.

The same sweep flagged `QuaternionEulerZXY` (13.34 → 15.90 ns) and `QuaternionLengthSq`
(0.37 → 0.63 ns) as regressions. Neither path reaches the changed constructor — `EulerZXY` builds from
sines and cosines, `lengthsq` is a dot product — so the code could not have caused them, but that is an
argument, not a measurement. Re-running both with three repetitions settled it:

| | before | after | re-measured |
| --- | --- | --- | --- |
| `EulerZXY` | 13.34 ns | 15.90 ns | **12.07 ns** (6 samples, 12.07–12.58) |
| `LengthSq` | 0.37 ns | 0.63 ns | 0.345–0.624 ns (3 samples) |

`EulerZXY` re-measures faster than either earlier figure, and `LengthSq`'s spread *within one label*
covers both ends of its apparent regression. Neither was real. This is what a single sub-nanosecond
sample is worth, and why [Regressions](Reports/Regressions.md) is a prompt to re-run rather than a
verdict.

### 📊 A1c. Those two benchmarks were measuring the branch predictor

`QuaternionRotationFromMatrix` and `QuaternionCreateFromRotationMatrix` built **one** rotation matrix in
`OnSetup` and fed it to every iteration. `System.Numerics` branches on the matrix trace to pick one of
four formulas, so a constant input takes the same branch every time and never mispredicts; Sia's
branchless implementation gets no such gift.

Feeding a pool of eight varied rotations instead:

| | fixed input | varied input |
| --- | --- | --- |
| `CreateFromRotationMatrix` baseline | 1.33 ns | **2.31 ns** (+74%) |
| `CreateFromRotationMatrix` ratio | 3.55x | **2.45x** |
| `RotationFromMatrix` ratio (post-A1a) | 5.81x | **4.29x** |

Roughly two thirds of the headline gap was the benchmark, not the code. This is also why measurements
now carry a `revision` hash of the benchmark's source — see
[Schema](Schema.md#why-revision-exists).

### 📊 A2. `Float4` `Ceil`/`Floor`/`Round`/`Trunc` cost one extra instruction for 50% more time

**Hypothesis** — all four compile to **3 instructions against the baseline's 2** and measure
1.52–1.55x. One instruction should not cost 50%; either it is a dependent-chain stall or the extra
instruction is a register move that a different formulation would avoid.

**Evidence** — [Reports/ISA-Usage](Reports/ISA-Usage.md); all four are pure AVX with no scalar
fallback, so nothing exotic is going on. Note the `Float3` forms of the same four operations sit at
**0.90–1.08x** — same operation, same ISA, different width, very different result.

**Check** — diff the `Float3` and `Float4` disassembly for `Round`. At three instructions the timing
is not the evidence; the emitted code is.

**Risk** — none.

### 📊 A3. `UInt2/3/4` bit operations are 1.3–3.1x slower than per-lane `BitOperations`

**Hypothesis** — the vector forms compose per lane and lose to four scalar calls. The full sweep makes
this the most systematic gap in the library: `UInt4` `LeadingZeroCount` **3.12x**, `TrailingZeroCount`
**3.07x**, `PopCount` **3.00x**, `Log2` **2.10x**, `IsPow2` **1.74x**; `UInt3 Log2` **1.71x**. Six of
the twelve worst matchups in the suite are `UInt3`/`UInt4` bit operations.

**Evidence** — the leaderboard, plus `lzcnt` appearing at 11 sites and `blsr` at 4: the scalar
instructions *are* being reached, they are just being reached one lane at a time.

**Check** — `UInt4 LeadingZeroCount` is tagged `LowPriority`, i.e. a previous sweep concluded it was at
parity. Either that conclusion was wrong or something regressed; the ledger cannot say which, because
it starts here. Re-run and confirm, then compare against a `Vector128` formulation.

**Risk** — this is the same shape as `ceilpow2`, where delegating per lane to `BitOperations`
**regressed** and was reverted (see D3). Do not assume the fix is the same.

#### ❌ Attempted and reverted: vector SWAR

The obvious fix — replace the per-lane extract/scalar/insert with branch-free SWAR entirely inside the
vector registers — was implemented, verified correct, measured, and **reverted because it was slower at
every width**:

| | before | with SWAR |
| --- | --- | --- |
| `UInt4 LeadingZeroCount` | 3.12x | **6.71x** |
| `UInt3 Log2` | 1.73x | **4.47x** |
| `UInt4 TrailingZeroCount` | 3.07x | **4.05x** |
| `UInt4 PopCount` | 3.00x | 3.33x |
| `UInt2 LeadingZeroCount` | 1.48x | **5.47x** |

Why it loses: `popcnt`/`lzcnt`/`tzcnt` are single-uop instructions with one-per-cycle throughput, and the
four scalar calls are mutually independent. SWAR replaces them with a **serial dependency chain** —
about 13 operations for a population count, and roughly 24 for `lzcnt` once the bit-smearing prologue is
included. Four independent one-cycle instructions plus a short insert chain beat a 24-deep dependent
chain, and the gap widens as the chain lengthens (hence `lzcnt` being the worst hit and `popcount`,
which has the shortest chain, being nearly a wash).

This is the same lesson as D3's `ceilpow2`, from the other direction: **staying in the vector register
file is only a win when the vector formulation is not dramatically longer.** In A1b it paid off because
the vector form was the *same* length as the scalar one and merely better scheduled. Here it does not.

Any future attempt needs a fundamentally shorter vector formulation — the `pshufb` nibble-lookup
population count (≈8 operations, `Vector128.Shuffle` is the portable spelling) is the only candidate
worth trying, and it only helps `countbits`, not `lzcnt`/`tzcnt`.

### 📊 A4. The library is a 128-bit library

**Hypothesis** — of 14 611 emitted instructions, `xmm` carries 8 919 and `ymm` only 580, across 43 of
544 bodies. `zmm` appears in 15. For `float2`/`float3`/`float4` that is correct — four floats fit in
`xmm` — but it means the wider register files are essentially untouched.

**Evidence** — [ISA-Matrix](ISA-Matrix.md#reference-host); the operand-width table.

**Check** — this is a reason to prioritise [B3](#b3-benchmark-double234) (double vectors, where
`Vector256` is the natural width) over further `float4` micro-work. It also reframes A2 and D1: where a
matchup is slower with identical arithmetic, the difference is in the shuffles — `vinsertps` alone
accounts for 772 instructions across 228 call sites.

**Risk** — none; it is an observation, not a change.

---

## B. Measurement gaps — cheap, and everything else depends on them

Nothing here is an optimisation; they are all "we cannot currently tell".

### B1. Benchmark `Frustum`

**Hypothesis** — `Frustum.Contains`/`Intersects`/`CreateFromViewProjection` were rewritten to
`Vector256` SoA (from six branchy scalar dot products) and to `math.transpose` (from a scalar gather),
but there is no benchmark, so the win is unrecorded and unprotected. Given A4, this is also the most
likely place `ymm` is actually being used — and nothing is watching it.
**Check** — add `FrustumContains` / `FrustumIntersects` / `FrustumFromViewProjection`; Tier 4
(trend-only, no BCL baseline). Then `siaperf run --filter '*Frustum*' --repeat 3`.
**Risk** — none.

### B2. Benchmark the scalar `math` surface

**Hypothesis** — the scalar overloads were swept and concluded optimal, but that conclusion is not in
the ledger and cannot be regression-checked. A3 shows exactly how such a conclusion decays.
**Evidence** — 0 of 272 classes target scalar `math`; the baselines (`System.Math`, `MathF`) are Tier 1
and trivially available.
**Check** — a `scalar.cs` suite mirroring the vector one.
**Risk** — none.

### <a id="b3-benchmark-double234"></a>B3. Benchmark `double2/3/4`

**Hypothesis** — the double vector types are the largest untracked surface and the one place where
`Vector256` is the natural width rather than an upsell. A4 says nothing else is using it.
**Evidence** — 12 of 15 generated vector types have no benchmark at all. The two `ymm` bodies observed
so far are both `vfmadd*pd` — the double paths — so the width *is* reachable there.
**Check** — a `double4.cs` suite; no BCL baseline exists, so Tier 4 unless B4 lands first.
**Risk** — none.

### B4. Wire the Unity oracle in as a *performance* competitor

**Hypothesis** — `com.unity.mathematics` is already available locally as a correctness oracle and is
the only Tier 1 baseline that exists for `double*`, `int*`, `uint*`, `float3x3`, quaternion
`exp`/`log`, and scalar `math` — exactly the untracked components.
**Evidence** — see [Baselines](Baselines.md#the-unity-oracle-as-a-performance-competitor). The ledger
already handles several baselines per benchmark: `role` is `candidate` only for the `Sia_` prefix, and
`v_matchup` emits one row per baseline provider, so `Unity_` methods need no schema change.
**Check** — add `Unity_` methods behind `#if HAS_UNITY_ORACLE`; confirm a fresh clone still builds.
**Risk** — licensing — the constraint is on vendoring source, not on benchmarking a local checkout;
publish results as "Unity 1.3.2, local checkout", never as vendored data.

### B5. Replace the per-lane `MathF` baselines

**Hypothesis** — nine transcendental matchups compare 4-lane SIMD against four scalar calls, so their
ratios mostly measure lane width. A3 is the mirror image of this: there, Sia's per-lane composition
loses to scalar; here, scalar composition loses to Sia and we learn nothing.
**Evidence** — [Baselines](Baselines.md#per-lane-scalar-baselines-are-weak).
**Check** — hand-written `Vector128<float>` polynomial references for `Acos`, `Asin`, `Atan`, `Pow`,
`Sign`, `Sinh`, `Cosh`, `Tan`, `Tanh`.
**Risk** — the ratios will get worse. That is the point.

### B6. Benchmark the SVD cold path itself

**Hypothesis** — `svdRotation` / `svdInverse` are reached only when `rotation()`/`inverse()`'s fast-path
guard fails, and no benchmark ever takes that branch. So the cold path's own cost is unmeasured, and
the 8 `AggressiveInlining` attributes still on the SVD internals cannot be evaluated: removing them
changes hot-path code size by exactly zero, which proves only that the benchmark never goes there.
**Evidence** — A1a; `svd.cs` has no coverage in `Reports/Coverage`.
**Check** — a benchmark built on a near-singular or non-orthonormal `float3x3` so the guard fails and
the SVD actually runs. Tier 4 (no BCL equivalent), so trend-only — but that is enough to decide the
remaining attributes on evidence instead of on taste.
**Risk** — none.

---

## C. Instruction-selection hypotheses

### 📊 C1. Extend explicit FMA to the remaining multiply-accumulate operations

**Hypothesis** — the JIT never fuses `a * b + c` on its own; it has to be written as an explicit
`FusedMultiplyAdd`.
**Evidence** — FMA already reaches 11 call sites, and the operations that have it are the fast ones:
`Float4 Lerp` is **0.64x** and `Matrix4x4 Transform` is **0.74x** — the two biggest wins in the sweep.
The multiply-accumulate operations with **no** FMA in their emitted code are `mad`, `smoothstep`,
`remap` and `unlerp`; `Float3 Unlerp` compiles to six AVX instructions and no FMA, and sits at 0.89x —
a win, but against a nine-instruction baseline that also has no FMA.
**Check** — convert `mad` first (cleanest), then `siaperf run --filter '*Mad*' --repeat 3` with
`--label before` / `--label after`. Confirm `vfmadd*` appears in the disassembly before reading the
timing.
**Risk** — FMA rounds once where `a*b+c` rounds twice. Results change in the last ulp; the fuzz suite's
`Exact` tier will fail and those functions must move to `Loose`. Do not convert anything whose exact
rounding is contractual.

### 📊 C2. `vpternlogd` on the NaN-aware `min`/`max` paths

**Hypothesis** — `min`/`max` build a mask with `BitwiseOr(LessThan(x, y), IsNaN(y))` and then
`ConditionalSelect` — three bitwise ops that `vpternlogd` computes in one.
**Evidence** — the pattern is visible in `MathFunctionCatalog`'s emitters, and `vpternlogd` is
**already emitted at 3 Quaternion sites** (10 instructions), so the JIT will select it here — it just
is not selecting it on the `min`/`max` shape. That makes this a much better bet than it looked before
the sweep.
**Check** — rewrite one, verify the disassembly actually contains `vpternlog` (sub-2ns operation: **the
disassembly is the evidence, not the timing**), then measure.
**Risk** — medium. `min`/`max` were deliberately routed through `float.MinNumber`/`MaxNumber` to get
Sia's NaN semantics right — any rewrite must preserve that exactly, and the fuzz suite is the check.

### 💭 C3. AVX-512 exponent/mantissa instructions for the transcendental set

**Hypothesis** — `vgetexpps`/`vgetmantps`/`vscalefps` do in hardware what every `log`/`exp` software
implementation does by hand in its first and last steps.
**Evidence** — the host supports `Avx512F` with `.VL`, so these are available on 128- and 256-bit
operands, not just `zmm`. None has been observed in any measured path. The related `vfixupimmss` **is**
already emitted (1 site, scalar form), which is weak evidence that the JIT will cooperate.
**Check** — prototype `exp2` and `log2` behind `Avx512F.IsSupported` with the existing portable path as
fallback; `siaperf run --filter '*Exp2*|*Log2*' --repeat 3`.
**Risk** — high. The biggest single opportunity and the one most likely to fail on portability grounds:
the fallback must stay first-class, and a `Vector512`-only implementation is useless in the browser.
Follow the portability policy in [ISA-Matrix](ISA-Matrix.md#portability-policy).

### 💭 C4. `vrsqrt14ps` / `vrcp14ps` for `rsqrt` and `rcp`

**Hypothesis** — the AVX-512 14-bit approximations may remove the Newton-Raphson step the 12-bit SSE
forms require.
**Evidence** — no `vrsqrt*` or `vrcp*` form has been observed in any measured path.
`PhysicsFloat3RcpFull` and `PhysicsFloat3RsqrtFull` already exist as benchmarks, so this is immediately
measurable — but they are not `HighPriority`, so the first sweep did not cover them.
**Check** — `siaperf run --filter '*Rcp*|*Rsqrt*' --repeat 3` before and after.
**Risk** — precision changes; dropping a Newton step is only valid if callers tolerate ~14 bits.

### 💭 C5. `vblendmps` opmask selection

**Hypothesis** — blending under an opmask register instead of a vector mask frees a vector register and
removes the mask materialisation.
**Evidence** — `vblendvps` appears at 2 sites; `kortestb` and `vpcmpnleud` show the JIT already reaches
for opmask registers elsewhere, so the encoding is not off the table.
**Check** — disassembly first; timing second.
**Risk** — a previous `select()` SIMD rewrite was a **false positive** caused by a loop-invariant mask
and was reverted. Any new attempt must vary the mask per call. `Float3 Select` currently measures 0.92x
with 3 AVX + 6 scalar instructions against 4 + 6 — there is not much room here.

---

## D. Known gaps with a diagnosis

### 📊 D1. `TransformPoint` / `TransformNormal` shuffle overhead

**Hypothesis** — after the `mul()` FMA fix and the vector copy-constructor fix these went from 2.49x
and 1.40x slower to 1.38x and 0.98x. The residual was diagnosed as shuffle overhead, not arithmetic,
and judged to need a **new dedicated API** rather than further micro-optimisation.
**Evidence** — the sweep now measures **1.33x** and **1.32x** respectively, and confirms the diagnosis
from the other side: both Sia and `System.Numerics` emit FMA here (3 and 2 instructions), so the gap is
*not* arithmetic. Meanwhile the general `Matrix4x4 Transform` — same machinery, no point/normal
specialisation — is a **0.74x win**. The specialised entry points are the slow ones.
**Check** — design a point/normal transform that avoids the round-trip through the general
`mul(matrix, vector)` shape, then measure against `Vector3.Transform`/`TransformNormal`.
**Risk** — public API surface change. The repo has not shipped a release, so an incompatible change is
cheap right now — that will not stay true.

### ✅ D2. `Matrix4x4 Invert` was scalar code wearing a vector type — **fixed**

The generated `inverse(float4x4)` extracted all 16 components into locals, computed 18 two-by-two minors
and 16 cofactors one float at a time, and closed with four `new float4(m00, -m10, m20, -m30) * rcpDet`
scalar gathers.

Rewritten so each output column is computed four lanes at a time. The key realisation is that the three
operand sets are transposes:

```csharp
var p = transpose(new float4x4(r2, r2, r1, r1));   // p.c0 = (r2.x, r2.x, r1.x, r1.x)
var q = transpose(new float4x4(r3, r3, r3, r2));
var t = transpose(new float4x4(r1, r0, r0, r0));
```

so lane 0 of every minor is the "23" pair, lane 2 the "13" pair and lane 3 the "12" pair — exactly the
operands the scalar cofactors consumed. Six minors and four cofactor columns then become one vector
expression each, and the alternating signs fold into the reciprocal (`x * (-d)` and `(-x) * d` round
identically, since negation only flips a sign bit).

| | before | after |
| --- | --- | --- |
| `Matrix4x4 Invert` | 17.77 ns | **8.61 ns** |
| vs `System.Numerics` | 1.23x slower | **0.59x — 1.7x faster** |
| native code size | 1 319 B | **596 B** |

`double4x4` inherits the same rewrite, since it is expressed in the library's own vector types.

**Verified bit-identical** over 100 000 matrices, one in seven near-singular, comparing raw bit patterns
against the old scalar body. Zero mismatches — the per-lane rule held.

### 📊 D2-legacy. The original diagnosis

**Hypothesis** — 17.76 ns against 14.46 ns, 1 319 bytes against 854. The generated `inverse(float4x4)`
is **entirely scalar**: it opens by extracting all 16 components into locals (`var r0x = r0.x; …`),
computes 18 two-by-two minors and 16 cofactors one float at a time, and closes with four
`new float4(m00, -m10, m20, -m30) * rcpDet` constructions — four scalar gathers of the kind A1b just
removed from the quaternion constructor.

**The vectorisation is bit-identical, and this is the important part.** The four cofactors of a column
share one expression shape:

```
m00 = r1y*zw23 - r1z*yw23 + r1w*yz23
m10 = r0y*zw23 - r0z*yw23 + r0w*yz23
m20 = r0y*zw13 - r0z*yw13 + r0w*yz13
m30 = r0y*zw12 - r0z*yw12 + r0w*yz12
```

Computing those four in four lanes performs, per lane, exactly the multiplications and additions the
scalar code performs, in the same order — and IEEE arithmetic is per-lane, so the results are bitwise
equal. What would *not* be safe is any horizontal step: a `vdpps`, a shuffle-and-add reduction, or
letting the accumulation fuse into an FMA, since each of those changes the rounding of a single result.

So the rule for this rewrite: **vectorise across independent elements, never within one element.** The
18 minors decompose the same way — they are the 2x2 determinants of column pairs, six per pair, each a
per-lane `a*b - c*d`.

**Payoff** — 16 scalar cofactors become 4 vector expressions, the 18 minors collapse similarly, and the
four closing `float4(...)` gathers disappear because each column is already a vector. The sign pattern
folds into the final multiply: `float4(m00, m10, m20, m30) * float4(rcp, -rcp, rcp, -rcp)` is exact,
since negation is a sign flip.

**Check** — the same protocol A1b used: implement it, then run a few hundred thousand random and
near-singular matrices through the old and new bodies and compare raw bit patterns. If any mismatch
appears, a horizontal step crept in.

**Risk** — moderate effort (it is generator work in the `float4x4.Math` emitter, not hand-written
code), low numerical risk *provided* the per-lane rule is respected. Note the baseline emits 3 AVX-512
instructions here and Sia emits none — the one place in the sweep where `System.Numerics` reaches an
ISA Sia does not.

### D3. `ceilpow2` vector form — closed, do not retry blindly

Delegating the per-lane `ceilpow2` to `BitOperations` **regressed** and was reverted: unlike
`popcount`/`lzcnt`/`tzcnt`, `ceilpow2` is not a single hardware instruction, so the per-lane extract
and re-pack cost more than the composed SIMD form. Recorded so the idea is not re-proposed — and see
A3, which is the same shape from the opposite direction.

### D4. `mul(squareMatrix, rectangularMatrix)` overloads do not exist

`MatrixMultiplicationEmitter.GetSignatures` only emits both-square and both-non-square combinations, so
mixed shapes are missing from the API. Not a performance item; an API gap that blocks benchmarking the
rectangular shapes.

---

## E. Platform

### E1. Browser/WASM sweep

**Hypothesis** — the browser target has different economics: without AOT, **dispatch count dominates
instruction count**, so an implementation with more instructions but fewer virtual calls wins.
**Evidence** — earlier WASM work fixed the 4x4 inverse, quaternion conjugate/inverse, and gave
`transpose()` a portable non-`Sse` fallback for exactly this reason. Given A4 — the library is almost
entirely VEX-128 — the desktop code should map onto WASM SIMD128 cleanly, which makes this cheap to try.
**Check** — `siaperf run --platform browser` against `Sia.Math.Benchmarks.Browser`. The ledger keeps
browser and desktop numbers in separate aggregations already, but the browser runner is **not yet
wired** — `BenchmarkInvocation` only launches the desktop project today.
**Risk** — none; a tooling gap.

### E2. No ARM data

Every `Arm.*` ISA reports unsupported on the only collection host, so the `AdvSimd` classification path
in the ingester has never executed. Any claim about ARM performance in this repo is currently
unfounded.
