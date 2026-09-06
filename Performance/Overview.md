# Performance Tracking — Overview

Sia.Math has had a BenchmarkDotNet suite for a long time, but every measurement it produced was
thrown away as soon as the console scrolled. Optimisation work therefore kept re-deriving the same
facts: which operations are slow, whether a change actually helped, and whether last month's win is
still a win. This system exists to make those measurements durable, comparable, and mechanically
collected.

## What it does

1. **Competes.** Every Sia.Math operation is benchmarked against an external reference implementation —
   usually `System.Numerics` or the BCL — in the same process, on the same data, in the same run.
   The number that matters is the ratio, not the absolute nanoseconds.
2. **Remembers.** Every run is stored permanently in this repo, with the machine, the commit, the
   runtime, and the exact intrinsic set the JIT was allowed to use.
3. **Explains.** Each run also captures the disassembly, so a slow result can be attributed to a
   concrete missing instruction rather than to a guess.
4. **Publishes.** The report pages under `Performance/Reports/` are regenerated from the database on
   every collection and pushed here automatically.

## The pipeline

```
Sia.Math.Benchmarks                 (the 272 Sys_/Sia_ benchmark pairs)
        │  dotnet run -c Release -- --exporters briefjson …
        ▼
BenchmarkDotNet.Artifacts/results/  *-report-brief.json   full-precision statistics
                                    *-report.csv          categories, ratio, code size
                                    *-asm.md              disassembly
        │  siaperf ingest
        ▼
data/runs/<run-id>.json             one immutable shard per run   ← SOURCE OF TRUTH
        │
        ▼
data/perf.db                        SQLite index (rebuildable)
        │  siaperf report
        ▼
Performance/Reports/*.md            generated pages
        │  git commit && git push
        ▼
this wiki
```

Three artifact formats are read because BenchmarkDotNet splits the information across them: the JSON
export carries full-precision statistics but no categories, the CSV carries categories, the ratio and
the native code size but rounds the timings, and the disassembly export carries neither but is the only
source for what instructions were emitted.

The disassembly is stored **unclassified** — a shard keeps the mnemonic and its operand shape, nothing
more. Which instruction-set family that belongs to is an interpretation, and interpretations live in
code. Improving the classifier and running `siaperf rebuild` therefore reclassifies every historical
run without re-measuring anything.

## Why shards *and* a database

`data/runs/<run-id>.json` is append-only and one file per run, so two machines collecting concurrently
can never produce a merge conflict, and a run can be audited or replayed years later. `data/perf.db`
is a convenience: it makes the reports a handful of SQL queries instead of a pile of ad-hoc JSON
walking, and it lets anyone query the whole history with any SQLite client. It is *derived* — if it
ever conflicts or corrupts, `siaperf rebuild` throws it away and regenerates it from the shards.

## Where the code lives

| Path (code repo) | Responsibility |
| --- | --- |
| `Sia.Math.PerfTracker/Runner/` | Launches BenchmarkDotNet with the exporters the ingester needs |
| `Sia.Math.PerfTracker/Ingest/` | Parses artifacts; classifies disassembly into ISA families; scans the suite inventory |
| `Sia.Math.PerfTracker/Host/` | Machine fingerprint, full `IsSupported` ISA probe, git plumbing |
| `Sia.Math.PerfTracker/Storage/` | The schema, the SQLite index, the JSON shard store |
| `Sia.Math.PerfTracker/Report/` | Markdown generation for every page under `Reports/` |

## Scope boundaries

- **Desktop and browser numbers are never mixed.** WASM runs are recorded with `platform = browser`
  and compared only against other browser runs; the interpreter/AOT distinction makes cross-platform
  ratios meaningless.
- **Timings are only compared within one `machine_id`.** The id hashes CPU model, architecture and
  core counts, deliberately ignoring OS build numbers so a Windows patch does not orphan history.
- **The tracker never edits the benchmark suite.** Coverage gaps are reported, not silently filled.
- **Several baselines per benchmark are supported.** `role` is `candidate` only for the `Sia_` method
  prefix; every other prefix is a baseline, and the scoreboard emits one row per baseline provider. A
  second competitor can be added without a schema change.
