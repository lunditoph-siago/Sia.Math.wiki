# Instruction-Set Matrix

Sia.Math's whole reason to exist is instruction selection, so the ledger tracks not only *how fast*
an operation is but *which instructions it compiled to*. This page is the design side: what the ISA
landscape looks like, which instructions are worth reaching for, and how to tell whether a call site
actually got them. The measured side is [Reports/ISA-Usage](Reports/ISA-Usage.md).

## Three separate questions

Performance work here keeps conflating three things that the ledger deliberately keeps apart:

| Question | Where the answer lives | Field |
| --- | --- | --- |
| Does the **hardware** support this ISA? | `machine.isa_support` | `System.Runtime.Intrinsics.*.IsSupported`, probed at ingest |
| Was the **JIT allowed** to use it? | `run.intrinsics` | BenchmarkDotNet's `HardwareIntrinsics` summary, incl. `VectorSize` |
| Did **this call site** actually emit it? | `isa_usage` | Mnemonics parsed out of the disassembly export |

A host can support AVX-512 while the JIT caps `Vector<T>` at 256 bits *and* a given method still
compiles to plain SSE. Only the third row is evidence about the code.

## Reference host

The current collection host (`c92f56a2cf72`, i5-11400H, Tiger Lake) supports:

**Vector widths** — `Vector128`, `Vector256`, `Vector512` all hardware-accelerated. `Vector64` is not.

**x86 baseline** — `Sse`, `Sse2`, `Sse3`, `Ssse3`, `Sse41`, `Sse42`, `Avx`, `Avx2`, and their `.X64` forms.

**AVX-512** — `Avx512F`, `Avx512CD`, `Avx512BW`, `Avx512DQ`, `Avx512Vbmi`, `Avx512Vbmi2`, each with
its `.VL` (128/256-bit EVEX) and `.X64` variants.

**Scalar / bit** — `Bmi1`, `Bmi2`, `Lzcnt`, `Popcnt`, `Aes`, `Pclmulqdq`, `Gfni`.

**Not available here** — every `Arm.*` (`AdvSimd`, `Dp`, `Rdm`, `Sve`, `Sve2`), `Wasm.PackedSimd`,
`Avx10v1`, `Avx10v2`, `AvxVnni`, `AvxVnniInt8/Int16`, `X86Serialize`.

⚠️ Note the gap between hardware and JIT policy: BenchmarkDotNet reports
`AVX-512F+CD+BW+DQ+VL+VBMI … VectorSize=256`. AVX-512 is *available* to explicit `Vector512`/`Avx512F`
code, but `Vector<T>` and the JIT's own auto-widening stay at 256 bits. Any AVX-512 win has to be
asked for explicitly.

**What the full sweep actually emitted** (272 classes, 544 benchmark bodies, 14 611 instructions):

| ISA | Call sites | Instructions |
| --- | --- | --- |
| AVX | 542 | 9 068 |
| Scalar | 544 | 4 732 |
| FMA | 88 | 396 |
| AVX-512 | 73 | 202 |
| LZCNT | 21 | 85 |
| BMI | 13 | 47 |
| AVX2 | 27 | 29 |
| POPCNT | 8 | 26 |
| BMI1 | 8 | 26 |

By operand width:

| Width | Bodies | Instructions |
| --- | --- | --- |
| `xmm` | 546 | 8 919 |
| `gpr` | 548 | 5 027 |
| `ymm` | 43 | 580 |
| `mask` | 35 | 80 |
| `zmm` | 15 | 21 |

Three things stand out.

**The library is a 128-bit library.** `xmm` carries 8 919 instructions against `ymm`'s 580 and `zmm`'s
21. For `float2`/`float3`/`float4` that is correct — four floats fit in `xmm` — but it means the wider
register files are essentially untouched, which is an argument for prioritising the `double*` types
(where `Vector256` is the natural width) over further `float4` micro-work.

**AVX-512 appears, but mostly incidentally.** 73 call sites, and the mnemonics are `vpternlogd`,
`vfixupimmss`, `vmovdqu32`, `kortestb`, `vpcmpnleud` — the JIT reaching for EVEX encodings on its own
rather than Sia asking for them. Only 15 bodies touch a `zmm` register at all.

**Shuffles dominate the notable instructions.** `vinsertps` (228 sites, 772 instructions), `vmovshdup`
(124), `vunpckhps` (103), `vpermilps` (38) — lane-moving, not arithmetic. `vdpps` reaches 74 sites,
`vblendvps` 48. Where a matchup is slower with the same arithmetic, look at the shuffles first.

## Instruction opportunities by operation family

The instructions the classifier flags as `notable` — either because reaching them is the win, or
because their absence explains a loss.

### Dot products and normalisation

| Instruction | ISA | Why it matters |
| --- | --- | --- |
| `dpps` / `vdpps` | SSE4.1 | Single-instruction dot product **with a per-lane broadcast control byte** — the broadcast is free, which removes the usual shuffle-after-reduce. Already exploited by `normalize`/`normalizesafe`. |
| `vrsqrtps` | SSE/AVX | 12-bit reciprocal square root approximation; one Newton step reaches float precision. |
| `vrsqrt14ps` | AVX-512F | 14-bit version — often removes the need for a Newton step entirely. **Not observed.** |
| `vrcp14ps` | AVX-512F | Same story for `rcp`. **Not observed.** |

`dpps` has a real caveat: it is high-latency (~11–14 cycles on most Intel parts) and on some
microarchitectures a `mulps` + shuffle chain wins. It is worth measuring per operation, not adopting
globally.

**Measured:** `vdpps` appears at 6 call sites, all in Quaternion, 20 instructions total — consistent
with the `normalize`/`normalizesafe` broadcast work. No `vrsqrt*` or `vrcp*` form has been observed
in any measured path.

### Multiply-accumulate

| Instruction | ISA | Why it matters |
| --- | --- | --- |
| `vfmadd***ps/pd` | FMA | One rounding instead of two, and half the instruction count. The JIT **never** fuses `a * b + c` on its own — it must be written as an explicit `FusedMultiplyAdd` call. |

This is already the biggest landed win in the library: `MatrixMultiplicationEmitter` emits explicit
`Vector128/256.FusedMultiplyAdd` for `mul()` accumulation, which is what put `Matrix4x4Mul`,
`Matrix3x2Mul` and `QuaternionMul` ahead of `System.Numerics`.

**Measured (first sweep, 31 classes):** FMA reaches 11 call sites — `vfmadd231ps` (3 sites),
`vfmadd213ps` (6), `vfmadd132ps` (1), plus the `pd` forms at `ymm` width in the double paths. It is
already emitted for `Matrix4x4` `Transform`/`TransformPoint`/`TransformNormal`, `Float4 Lerp` and
`Float4 Exp`, on **both** the Sia and the `System.Numerics` side — so those are not FMA gaps. The
multiply-accumulate operations with *no* FMA in the emitted code are `mad`, `smoothstep`, `remap`
and `unlerp` (`Float3 Unlerp` compiles to 6 AVX instructions and no FMA at all).

⚠️ FMA changes results. A true FMA rounds once where `a * b + c` rounds twice, so anything converted
must be re-checked against the fuzz suite's `Loose` tier, not `Exact`.

### Selection and masking

| Instruction | ISA | Why it matters |
| --- | --- | --- |
| `vblendvps` | AVX | Variable blend from a mask — the standard `select()` lowering. |
| `vblendmps` | AVX-512F | Blend under an **opmask register** rather than a vector mask; frees a vector register and removes the mask materialisation. **Not observed** — though `kortestb` and `vpcmpnleud` show the JIT already reaches for opmasks elsewhere. |
| `vpternlogd` | AVX-512F | Arbitrary 3-input bitwise function in one instruction. Collapses the `and`/`andnot`/`or` triples that appear all over the NaN-aware `min`/`max`/`select` paths. **Already emitted** at 3 Quaternion sites (10 instructions), but not on the `min`/`max` paths. |

A prior `select()` SIMD rewrite measured faster and was **reverted** once the mask was made to vary per
call — see [Methodology](Methodology.md#traps-that-have-already-produced-false-results-here). Any new
attempt must vary the mask.

### Rounding and transcendentals

| Instruction | ISA | Why it matters |
| --- | --- | --- |
| `vroundps` | SSE4.1 | `floor`/`ceil`/`round`/`trunc` in one instruction. |
| `vrndscaleps` | AVX-512F | Rounding with an explicit scale — folds a multiply into the rounding step. **Not observed** — and `Float4` `Ceil`/`Floor`/`Round`/`Trunc` currently compile to 3 instructions against the baseline's 2, for a measured 1.52–1.55x. |
| `vgetexpps` / `vgetmantps` | AVX-512F | Direct exponent/mantissa extraction — the first two steps of every `log`/`exp2`/`frexp` implementation, done in hardware. **Not observed; the single most promising untried avenue for the transcendental set.** |
| `vscalefps` | AVX-512F | Scale by 2^k without constructing the float — the last step of every `exp` implementation. **Not observed.** |
| `vfixupimm` | AVX-512F | Table-driven special-case fixup (NaN, ±Inf, ±0, negative). Could replace the branchy edge-case handling in `normalizesafe`, `rcp` and the log family. **Already emitted** as `vfixupimmss` at 1 site (8 instructions) — scalar form only, so the vector opportunity stands. |

### Bit manipulation

| Instruction | ISA | Why it matters |
| --- | --- | --- |
| `popcnt`, `lzcnt`, `tzcnt` | POPCNT / LZCNT / BMI1 | Single-instruction; reached via `BitOperations`. Already fixed — the scalar paths delegate rather than open-coding. |
| `blsr`, `blsi`, `bzhi`, `andn` | BMI1 | Fuse common two-instruction bit idioms. |
| `pdep`, `pext` | BMI2 | Arbitrary bit gather/scatter. Fast on Intel, historically microcoded and slow on pre-Zen 3 AMD — a portability trap worth recording before adopting. |

`ceilpow2`'s vector form is the known exception: it has no single-instruction lowering, and delegating
it to `BitOperations` per lane **regressed** and was reverted. It stays composed.

## Portability policy

The repo's standing rule: **prefer the portable generic `Vector128`/`Vector256` API over a
platform-specific intrinsic** unless the platform-specific path is measurably better *and* testable
without a special toolchain. An intrinsic that needs AOT compilation just to observe is not worth the
maintenance.

Concretely:

- `Vector128.X` / `Vector256.X` first. The JIT lowers these to the right instruction on x86 **and** ARM.
- Drop to `Sse41.DotProduct` / `Fma.MultiplyAdd` / `Avx512F.*` only where the generic API has no
  equivalent — `dpps`'s broadcast control byte and explicit FMA are the two established cases.
- Every `IsSupported`-gated fast path needs a portable fallback that is itself tested. `transpose()`
  once shipped an `Sse`-gated path with no fallback, which silently degraded on WASM.

## The browser target

`Wasm.PackedSimd` is a separate world and is tracked with `platform = browser`:

- The dev-server build runs **without AOT**, so *instruction count barely matters and dispatch count
  dominates* — a "slower" instruction sequence with fewer virtual calls usually wins.
- `Vector128` maps to WASM SIMD128; `Vector256`/`Vector512` do not exist. Any `Avx2`/`Avx512` path
  needs a `Vector128` fallback, not just an `IsSupported` guard.
- Browser and desktop numbers are never mixed in a report.

## Reading the evidence

```sql
-- Sia candidates that never emit FMA, on a host where FMA is supported.
SELECT DISTINCT m.component, m.operation, m.bench_class
FROM measurement m
WHERE m.role = 'candidate'
  AND NOT EXISTS (SELECT 1 FROM isa_usage u
                  WHERE u.run_id = m.run_id AND u.full_name = m.full_name AND u.isa = 'FMA')
ORDER BY m.component, m.operation;

-- Where does AVX-512 actually appear today?
SELECT m.component, m.operation, m.provider, u.mnemonic, SUM(u.count)
FROM isa_usage u JOIN measurement m ON m.run_id = u.run_id AND m.full_name = u.full_name
WHERE u.isa = 'AVX512' GROUP BY m.component, m.operation, m.provider, u.mnemonic;

-- Instruction count per matchup: a suspiciously small candidate means dead-code elimination.
SELECT m.bench_class, m.provider, SUM(u.count) AS instructions
FROM isa_usage u JOIN measurement m ON m.run_id = u.run_id AND m.full_name = u.full_name
GROUP BY m.bench_class, m.provider ORDER BY instructions;
```

## Classifier limitations

The disassembly classifier is heuristic, and its limits should be known before its output is trusted:

- **VEX width is inferred from operands.** A `v`-prefixed mnemonic with `ymm` operands is reported as
  AVX/AVX2 and with `xmm` operands as AVX; the AVX2-vs-AVX split for integer ops is a prefix guess.
- **AVX-512 is detected** by a `zmm` operand, an opmask (`k0`–`k7`) operand, or an EVEX-only mnemonic.
  An AVX-512 instruction encoded on `xmm` with no mask is classified as AVX. This *under*-reports.
- **Only parameterless benchmark methods are attributed.** Instructions inside inlined helpers that
  BenchmarkDotNet disassembles separately (`Sink`, and anything not inlined into the benchmark body)
  are excluded, so counts are per-benchmark-body, not whole-call-tree.
- **ARM classification is a mnemonic allowlist** and has never been exercised — no ARM host has
  contributed a run.
