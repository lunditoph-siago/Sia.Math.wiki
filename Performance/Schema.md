# Data Schema

The storage contract for everything under `data/`. Two representations of the same information: the
JSON shards are the source of truth, the SQLite database is a rebuildable index over them.

Schema version **2**. Any breaking change bumps it; `siaperf rebuild` migrates by re-reading every shard.
A shard written by a *newer* tool than the one importing is skipped with a warning rather than
partially imported.

## Design rules

Four rules explain most of the shape below.

1. **The shard is the truth; the database is a cache.** Anything the database stores that can be
   recomputed is recomputed on `rebuild`. That is what makes a classifier fix retroactive instead of
   requiring the benchmarks to be re-measured.
2. **Store the raw observation, derive the interpretation.** The disassembly gives a mnemonic and an
   operand shape — that is what a shard keeps. Which ISA family that belongs to is an opinion, and
   opinions live in code, not in storage.
3. **Aggregate on identity, display on metadata.** `full_name` identifies a benchmark forever; its
   component and operation are labels that may be renamed. Grouping on the labels would split a
   benchmark's history the day someone renames a category, so the views group on identity and read
   labels from the *current* registry.
4. **Nothing is nullable.** Missing values are `""`, `0` or `false`, so no consumer needs null checks.

## Run shard — `data/runs/<run-id>.json`

One file per run, written once, never modified. The filename is the run id.

**Run id format:** `yyyyMMdd-HHmmss-<7-char commit>` — e.g. `20260906-234512-401073c`, or
`…-nogit` when collected outside a git checkout. Sorting filenames lexically sorts runs chronologically.

### Template

```jsonc
{
  "SchemaVersion": 2,
  "ToolVersion": "1.0.0",          // which siaperf wrote this — the only way to explain a format quirk later

  // The host. Timings are only ever compared within one machine id.
  "Machine": {
    "Id": "b930af2f482b",          // sha256(cpu|arch|cores|os-family)[..12]
    "ProcessorName": "11th Gen Intel Core i5-11400H 2.70GHz",
    "Architecture": "X64",
    "PhysicalProcessorCount": 1,
    "PhysicalCoreCount": 6,
    "LogicalCoreCount": 12,
    "OsVersion": "Windows 11 (10.0.26200.9168)",
    "IsaSupport": {                // every System.Runtime.Intrinsics class, probed at ingest time
      "X86.Avx512F": true,
      "X86.Avx512F.VL": true,
      "X86.Fma": true,
      "X86.Sse41": true,
      "Arm.AdvSimd": false,
      "Wasm.PackedSimd": false,
      "Vector256.IsHardwareAccelerated": true
      // …~90 entries
    }
  },

  // What was measured, when, and under what conditions.
  "Run": {
    "Id": "20260906-234512-401073c",
    "StartedUtc": "2026-09-06T23:45:12Z",
    "MachineId": "b930af2f482b",
    "Label": "fma-rewrite",        // free-form: what this collection is about
    "RepoCommit": "401073c…",
    "RepoBranch": "master",
    "RepoDirty": true,             // uncommitted changes — the commit alone does not identify the code
    "RuntimeVersion": ".NET 10.0.11 (10.0.1126.37416)",
    "SdkVersion": "10.0.400",
    "Configuration": "RELEASE",
    "BdnVersion": "0.15.0",
    "Job": "DefaultJob",
    "Filter": "any:HighPriority",  // the scope; partial runs must never read as full sweeps
    "Platform": "desktop",         // desktop | browser — never aggregated together
    "Intrinsics": "AVX-512F+CD+BW+DQ+VL+VBMI,AES,BMI1,BMI2,FMA,LZCNT,PCLMUL,POPCNT VectorSize=256",
    "Notes": ""
  },

  // One entry per benchmark method. All timings are nanoseconds per operation.
  "Measurements": [
    {
      "Suite": "bitops",           // source file stem
      "Component": "BitOps",       // coarse grouping, used for navigation and coverage
      "Subject": "UInt4",          // the concrete type under test
      "BenchClass": "UInt4Log2",
      "Revision": "3f9c1a02",       // hash of the class's source — a rewritten benchmark is a different experiment
      "Method": "Sia_Log2",
      "FullName": "Sia.Math.Benchmarks.UInt4Log2.Sia_Log2",
      "Parameters": "",
      "Operation": "Log2",         // the most specific [BenchmarkCategory]
      "Priority": "LowPriority",   // HighPriority | Normal | LowPriority
      "Provider": "Sia",           // method prefix: Sys | Sia | Unity | …
      "Role": "candidate",         // candidate (the implementation under test) | baseline
      "N": 15,
      "MeanNs": 1.7305, "MinNs": 1.7077, "MedianNs": 1.7290, "P95Ns": 1.7601,
      "StdDevNs": 0.0184, "StdErrNs": 0.0047, "ErrorNs": 0.0173,
      "AllocatedBytes": 0, "Gen0": 0, "TotalOperations": 134217728,
      "CodeSizeBytes": 121,
      "BdnRatio": 1.94             // BenchmarkDotNet's own ratio, kept as a cross-check
    }
  ],

  // What the JIT actually emitted, per method — raw and unclassified on purpose.
  "IsaUsage": [
    { "FullName": "Sia.Math.Benchmarks.UInt4Log2.Sia_Log2", "Mnemonic": "vpternlogd",
      "OperandShape": "xmm", "Count": 2 }
  ]
}
```

### Why `Revision` exists

A benchmark's timings are only comparable to timings of *the same experiment*. Rewriting a benchmark —
fixing a degenerate input, changing what it sinks, swapping the baseline call — makes the old numbers
incomparable, but nothing in the run metadata would say so: same class name, same machine, same commit
shape. The min-of-mins aggregation would then quietly mix two different experiments and report the
faster one as the record.

`Revision` is a hash of the class's source text (whitespace-collapsed, so reindenting is not a rewrite).
It is part of the `v_best` grouping key and of the `v_matchup` join, so a rewritten benchmark starts a
fresh record instead of inheriting a record it can no longer beat.

This is not hypothetical — it is why the field exists. Two quaternion benchmarks were fed a single
fixed rotation matrix, which handed `System.Numerics`' branch-on-trace implementation a perfectly
predicted branch. Fixing the input made the baseline 70% slower and cut the reported gap almost in
half; without `Revision`, the ledger would have kept reporting the old, unfairly fast baseline as the
record forever.

### Why `Subject` exists

`Component` alone cannot identify a row. `bitops.cs` benchmarks `UInt`, `UInt2`, `UInt3` and `UInt4`
against the same six operations, so `BitOps / Log2` names four different benchmarks with four
different numbers. `Subject` is the class name with the operation suffix stripped — `UInt4Log2` minus
`Log2` — and `(Subject, Operation)` is unique. Reports display `Subject`; `Component` is kept for
grouping and coverage.

### Why `IsaUsage` stores no ISA

The shard records only `Mnemonic` + `OperandShape` (`zmm`, `ymm`, `xmm`, `mask`, `gpr`). The ISA family
and the "notable instruction" flag are derived by `IsaClassifier` when a shard is inserted, so they end
up in the database as ordinary columns you can query — but they are never persisted in the shard.
Improving the classifier and running `siaperf rebuild` therefore reclassifies the entire history.

`OperandShape` is kept rather than the full operand text because it is the only part classification
needs: an opmask operand or a `zmm` register is what distinguishes AVX-512 from AVX in an otherwise
identical mnemonic.

### Field rules

- **All timings are nanoseconds per operation**, as doubles, at the precision BenchmarkDotNet exports.
- **`MinNs` is the important one.** It feeds the min-of-mins aggregation; see [Methodology](Methodology.md).
- **`CodeSizeBytes` is `0` when the disassembly diagnoser did not run**, not when the method is empty.
- **`Operation` comes from the source scan, not the CSV.** BenchmarkDotNet alphabetises the merged
  `Categories` cell, which destroys the `("Physics", "PlaneConstruct")` group-then-operation ordering;
  the registry scanner preserves it and takes the last category as the operation.
- **`Role` is `candidate` only for the `Sia_` prefix.** Every other prefix is a baseline, so a second
  competitor (`Unity_`) can be added without a schema change — it produces one extra matchup row, not
  a cross join.

## Database — `data/perf.db`

SQLite, created from `data/schema.sql` (dumped on every run for reference). `journal_mode = DELETE`,
so there are no `-wal`/`-shm` sidecars to accidentally commit.

### Tables

| Table | Grain | Notes |
| --- | --- | --- |
| `meta` | key/value | Holds `schema_version` |
| `machine` | one host | `isa_support` is the JSON probe blob |
| `run` | one process launch | Full provenance: commit, dirty flag, runtime, filter, platform, tool version |
| `measurement` | one benchmark method in one run | PK `(run_id, full_name, parameters)` |
| `isa_usage` | one mnemonic+shape in one method in one run | Raw `mnemonic`/`operand_shape` plus derived `isa`/`notable` |
| `bench_registry` | one benchmark class | Rebuilt from source on every ingest; includes never-run classes |
| `catalog_function` | one generated `math` function | The API surface, for coverage against the suite |

### Views

**`v_best`** — the noise defence. Per `(machine_id, platform, full_name, parameters)`, the fastest
observation ever recorded, with `samples` counting how many runs contributed.

The grouping key is deliberately minimal:

- `machine_id` — timings from different CPUs are not comparable;
- `platform` — a browser/WASM run must never merge into a desktop best;
- `full_name` + `parameters` — the benchmark's real identity;
- `revision` — a rewritten benchmark is a different experiment.

Component, subject, operation and priority are *selected* from `bench_registry` where it still knows
the class (`COALESCE(NULLIF(reg.x, ''), m.x)`), so renaming a category relabels the whole history
instead of splitting it.

**`v_matchup`** — the scoreboard: the candidate's best against **each** baseline's best for the same
class and parameters, one row per `(benchmark, baseline_provider)`.

**`v_isa_profile`** — instruction totals per `(machine, platform, benchmark, isa)`. Used both for the
ISA family table and for the body-size outlier check that catches dead-code elimination.

### Useful queries

```sql
-- The current optimisation backlog: worst ratios first.
SELECT subject, operation, baseline_ns, candidate_ns, ratio
FROM v_matchup WHERE ratio > 1.1 ORDER BY ratio DESC;

-- Did a specific change help? Compare two labels on the same machine.
SELECT m.subject, m.operation, r.label, MIN(m.min_ns)
FROM measurement m JOIN run r ON r.id = m.run_id
WHERE m.role = 'candidate' AND r.label IN ('before', 'after')
GROUP BY m.subject, m.operation, r.label;

-- Which Sia implementations never reach FMA, on a host that supports it?
SELECT DISTINCT p.subject, p.operation
FROM v_isa_profile p
WHERE p.role = 'candidate'
  AND NOT EXISTS (SELECT 1 FROM v_isa_profile q
                  WHERE q.full_name = p.full_name AND q.isa = 'FMA');

-- Where does AVX-512 actually appear?
SELECT subject, operation, provider, SUM(instructions)
FROM v_isa_profile WHERE isa = 'AVX512' GROUP BY subject, operation, provider;

-- Code size drift for one benchmark across runs.
SELECT r.started_utc, m.method, m.code_size_bytes
FROM measurement m JOIN run r ON r.id = m.run_id
WHERE m.bench_class = 'Matrix4x4Mul' ORDER BY r.started_utc;
```

## Registry — `data/registry.json`

The benchmark suite inventory, scanned from `Sia.Math.Benchmarks/*.cs`. It exists so reports can name
benchmarks that exist but have **never run**, and so the component/subject/operation of a class is
known before any measurement.

```jsonc
{
  "Entries": [
    {
      "BenchClass": "PhysicsPlaneConstruct",
      "Suite": "physics",
      "Component": "Physics",
      "Subject": "Physics",              // class name minus the operation suffix
      "Operation": "PlaneConstruct",     // last [BenchmarkCategory] — the specific one
      "Groups": ["Physics"],             // earlier categories — broad grouping tags
      "Priority": "Normal",
      "Providers": ["Sys", "Sia"],
      "BaselineApi": "Plane.Normalize",  // the BCL call the Sys_ method makes; "" when none exists
      "SourceLine": 7
    }
  ],
  "CatalogFunctions": ["abs", "atan2", "ceillog2", "…"]
}
```

## Conflict and recovery

- **Two machines collecting at once** cannot conflict on shards (distinct filenames) and will conflict
  on `perf.db` (a binary file, marked as such in `.gitattributes`). Resolution is always: take either
  side, then `siaperf rebuild`.
- **A corrupt or hand-edited database** is never repaired in place — delete and `siaperf rebuild`.
- **An unreadable shard** is skipped with a warning rather than aborting the whole import.
- **A shard from a newer tool** is skipped, not partially imported — update `siaperf` and retry.
