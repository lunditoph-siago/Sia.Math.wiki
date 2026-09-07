# Methodology

How a number in these reports is produced, and — more importantly — how to tell a real result from
this project's very substantial measurement noise.

## The comparison unit

Every benchmark class is a **matchup**: one `Sys_*` method marked `[Benchmark(Baseline = true)]`
and one `Sia_*` method, both under the same `[BenchmarkCategory]`, both fed the same data from
`BenchBase`'s deterministic pool (`new Random(42)`), both ending in a `[MethodImpl(NoInlining)]`
`Sink(...)` call so the JIT cannot delete the work.

The reported figure is always

```
ratio = candidate_ns / baseline_ns          (Sia / reference)
```

so **lower is better** and `1.00x` is parity. Absolute nanoseconds are recorded too, but they are
only meaningful within one machine.

## Noise, and the min-of-mins rule

The reference collection host shows run-to-run variance around **40%** on sub-nanosecond benchmarks.
That is larger than most optimisations being hunted, so a single A/B comparison of means is close to
worthless here.

The defence is structural, in the `v_best` view:

> For each `(machine, platform, benchmark)`, keep `MIN(min_ns)` across **every run that ever measured
> it**, then compare the candidate's best against each baseline's best.

The grouping key is exactly that and nothing more. It does **not** include the benchmark's component or
operation, because those are labels that get renamed and a rename would split the history in two; the
views read the current labels from the benchmark registry instead. It does include `platform`, so a
browser/WASM measurement can never merge into a desktop record.

A best-of-N estimate converges from above towards the true cost of the code, because noise only ever
*adds* time — it cannot make a routine run faster than its own instruction stream allows. Means, by
contrast, drift with whatever the OS was doing. This is why the [Leaderboard](Reports/Leaderboard.md) is
the page to act on and [Latest](Reports/Latest.md) is the page to sanity-check against.

Practical consequences:

- **Collect repeatedly.** `siaperf run --repeat 3` is worth more than one long run; each repetition is
  a separate process launch, which is exactly the variance source being averaged out.
- **Alternate, don't batch.** When A/B testing a source change, interleave the two variants rather than
  running all of A then all of B — a thermal or scheduling drift halfway through will otherwise be
  attributed entirely to the second variant.
- **A single regression row is not a regression.** [Regressions](Reports/Regressions.md) flags anything
  >10% above its own historical best; re-run the named filter before believing it. A worked example: a
  sweep once flagged `QuaternionLengthSq` at 0.37 → 0.63 ns. Re-running it three times produced
  0.345–0.624 ns *within a single label* — the whole "regression" fitted inside one benchmark's own
  spread. Alongside it `QuaternionEulerZXY` looked 19% slower and re-measured faster than both earlier
  figures.
- **Check the `Runtime moved` column.** A record set on a different .NET build is not a like-for-like
  comparison — codegen changed underneath it. The regression report flags those rows explicitly rather
  than silently mixing runtimes into one "best ever".

The runtime version is deliberately *not* part of the aggregation key. Including it would restart every
benchmark's history at each SDK bump; flagging it keeps the history continuous while making the
discontinuity visible.

## Verdict bands

| Ratio | Verdict |
| --- | --- |
| `< 0.50x` | 🟢 dominant |
| `0.50x – 0.90x` | 🟢 faster |
| `0.90x – 1.10x` | ⚪ parity |
| `1.10x – 2.00x` | 🟠 slower |
| `≥ 2.00x` | 🔴 much slower |

The ±10% parity band is deliberately wide. On this hardware, tighter bands produce reports that
flicker between runs and stop being read.

## Traps that have already produced false results here

These are recorded because each one cost real time in this project.

**Dead-code elimination inside the benchmark.** A benchmark that computes a value and never sinks it
measures nothing. This has happened in this suite before (a matrix rotation benchmark whose result
was optimised away entirely). [ISA-Usage](Reports/ISA-Usage.md) has a **Body-size outliers** section
for exactly this: it lists matchups where one side compiled to a body at least 3x smaller than the
other. A candidate that is both much smaller and much faster is the signature. An absolute instruction
threshold is useless here — half the suite is a single intrinsic plus the sink — which is why the check
compares the two sides of a matchup against each other instead.

**`ZeroMeasurement` warnings.** BenchmarkDotNet emits these when a method's duration is
indistinguishable from an empty method. The number is then an artifact of the harness, not of the
code. Treat any such matchup as "unmeasurable at this granularity" and, if it matters, benchmark a
loop of the operation instead of a single call.

**Static, predictable inputs.** This one has now bitten twice, in both directions.

A `select()` rewrite once measured faster purely because the mask was loop-invariant and the branch
predictor learned it. Once the mask varied per call the "optimisation" was slower and was reverted.

More recently, `QuaternionRotationFromMatrix` and `QuaternionCreateFromRotationMatrix` built **one**
rotation matrix in `OnSetup` and fed it to every iteration. `System.Numerics`' implementation branches
on the matrix trace to pick one of four formulas; with a constant input it takes the same branch every
time and the predictor never misses. Sia's implementation is branchless and gets no such gift. Feeding
a pool of eight varied rotations instead made the **baseline 70% slower** (1.33 → 2.31 ns) and cut the
reported ratio from 3.55x to 2.45x. Two thirds of that "gap" was the benchmark, not the code.

The rule: inputs must vary the way real call sites vary. Be especially suspicious when the baseline is
branchy and the candidate is branchless — that is the shape where a constant input flatters the
baseline most.

**A rewritten benchmark is a different experiment.** Because of the above, changing a benchmark
invalidates its own history. Each measurement records a `revision` — a hash of the benchmark class's
source — and the aggregation groups on it, so a rewrite starts a fresh record instead of inheriting an
old one it can no longer beat. See [Schema](Schema.md#why-revision-exists).

**Tiny render/output targets.** The general form of the above: a test whose input space is small
enough to be degenerate will produce a confidently wrong answer. A cube's centre pixel sitting exactly
on a triangle seam once produced a "matrix bug" that was purely a sampling coincidence.

**Trusting sub-2ns deltas without disassembly.** Below about 2ns the timing loop cannot resolve a
one-instruction difference reliably. The only trustworthy evidence at that scale is the emitted code:
run the single method in isolation and read `*-asm.md`. That is why the disassembly is ingested
alongside the timings.

**Inlining side effects.** `[MethodImpl(AggressiveInlining)]` on a function with a rarely-taken but
large fallback path (an SVD extraction, say) drags the fallback's stack frame into every call site.
This showed up here as a 13x→7x "improvement" that was really a code-size fix. The `Code Δ` column in
[Latest](Reports/Latest.md) exists to make that visible.

## Run scoping

The full suite is 272 matchups and takes hours. Every collection is therefore scoped, and the scope is
recorded on the run so partial data is never mistaken for a full sweep:

```bash
siaperf run --any-categories HighPriority          # the active hot spots
siaperf run --exclude-categories LowPriority       # everything not already confirmed optimal
siaperf run --filter '*Float4*'                    # one component
```

Priority tags are the suite's own triage, defined in the code repo's `CLAUDE.md`:
`HighPriority` (under investigation), `Normal` (established), `LowPriority` (confirmed at parity).

## What is *not* measured

- **Throughput over arrays.** Every benchmark measures a single operation on scalar/vector registers.
  Wide-loop throughput, where load/store bandwidth and auto-vectorisation dominate, is a different
  question this suite does not answer.
- **Precision.** Correctness against Unity's `com.unity.mathematics` is the fuzz suite's job
  (`Sia.Math.Tests/Fuzz.*.cs`), not this one. A "win" that changes results is a bug, and only the
  fuzz suite will catch it.
- **Cold start / JIT time.** All figures are steady-state after warmup.
