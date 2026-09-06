# Data Schema

The storage contract for everything under `data/`. Two representations of the same information: the
JSON shards are the source of truth, the SQLite database is a rebuildable index over them.

`schemaVersion` / the `meta.schema_version` row is currently **1**. Any breaking change bumps it and
`siaperf rebuild` migrates by simply re-reading every shard.

## Run shard — `data/runs/<run-id>.json`

One file per run, written once, never modified. The filename is the run id.

**Run id format:** `yyyyMMdd-HHmmss-<7-char commit>` — e.g. `20260906-234512-401073c`, or
`…-nogit` when collected outside a git checkout. Sorting filenames lexically sorts runs chronologically.

### Template

```jsonc
{
  "SchemaVersion": 1,

  // The host. Timings are only ever compared within one machine id.
  "Machine": {
    "Id": "c92f56a2cf72",            // sha256(cpu|arch|cores|os-family)[..12]
    "ProcessorName": "11th Gen Intel Core i5-11400H 2.70GHz",
    "Architecture": "X64",
    "PhysicalProcessorCount": 1,
    "PhysicalCoreCount": 6,
    "LogicalCoreCount": 12,
    "OsVersion": "Windows 11 (10.0.26200.9168)",
    "IsaSupport": {                  // every System.Runtime.Intrinsics class, probed at ingest time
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
    "MachineId": "c92f56a2cf72",
    "Label": "fma-rewrite",          // free-form: what this collection is about
    "RepoCommit": "401073c…",
    "RepoBranch": "master",
    "RepoDirty": true,               // uncommitted changes — the commit alone does not identify the code
    "RuntimeVersion": ".NET 10.0.11 (10.0.1126.37416)",
    "SdkVersion": "10.0.400",
    "Configuration": "RELEASE",
    "BdnVersion": "0.15.0",
    "Job": "ShortRun",
    "Filter": "*Float4*",            // the scope; partial runs must never read as full sweeps
    "Platform": "desktop",           // desktop | browser — never compared across
    "Intrinsics": "AVX-512F+CD+BW+DQ+VL+VBMI,AES,BMI1,BMI2,FMA,LZCNT,PCLMUL,POPCNT VectorSize=256",
    "Notes": ""
  },

  // One entry per benchmark method. All timings are nanoseconds per operation.
  "Measurements": [
    {
      "RunId": "20260906-234512-401073c",
      "Suite": "float4",             // source file stem
      "Component": "Float4",         // logical library component
      "BenchClass": "Float4Dot",
      "Method": "Sia_Dot",
      "FullName": "Sia.Math.Benchmarks.Float4Dot.Sia_Dot",
      "Parameters": "",
      "Operation": "Dot",            // the most specific [BenchmarkCategory]
      "Priority": "Normal",          // HighPriority | Normal | LowPriority
      "Provider": "Sia",             // method prefix: Sys | Sia | …
      "Role": "candidate",           // baseline | candidate
      "N": 15,
      "MeanNs": 0.3031, "MinNs": 0.2892, "MedianNs": 0.3030, "P95Ns": 0.3158,
      "StdDevNs": 0.0140, "StdErrNs": 0.0081, "ErrorNs": 0.2557,
      "AllocatedBytes": 0, "Gen0": 0, "TotalOperations": 268435456,
      "CodeSizeBytes": 38,
      "BdnRatio": 0.35               // BenchmarkDotNet's own ratio, kept as a cross-check
    }
  ],

  // What the JIT actually emitted, per method, classified into ISA families.
  "IsaUsage": [
    {
      "RunId": "20260906-234512-401073c",
      "FullName": "Sia.Math.Benchmarks.Float4Dot.Sia_Dot",
      "Isa": "SSE41",                // SSE | SSE3 | SSSE3 | SSE41 | AVX | AVX2 | AVX512 | FMA |
                                     // BMI | BMI1 | POPCNT | LZCNT | AdvSimd | Scalar
      "Mnemonic": "vdpps",
      "Count": 1,
      "Notable": true                // a known win or a known missed opportunity — see ISA-Matrix
    }
  ]
}
```

### Field rules

- **Nothing is nullable.** Missing values are `""`, `0` or `false`, so a consumer never needs null checks.
- **All timings are nanoseconds per operation**, as doubles, at the precision BenchmarkDotNet exports.
- **`MinNs` is the important one.** It feeds the min-of-mins aggregation; see [Methodology](Methodology.md).
- **`CodeSizeBytes` is `0` when the disassembly diagnoser did not run**, not when the method is empty.
- **`Operation` comes from the source scan, not the CSV.** BenchmarkDotNet alphabetises the merged
  `Categories` cell, which destroys the `("Physics", "PlaneConstruct")` group-then-operation ordering;
  the registry scanner preserves it and takes the last category as the operation.

## Database — `data/perf.db`

SQLite, created from `data/schema.sql` (dumped on every run for reference). `journal_mode = DELETE`,
so there are no `-wal`/`-shm` sidecars to accidentally commit.

### Tables

| Table | Grain | Notes |
| --- | --- | --- |
| `meta` | key/value | Holds `schema_version` |
| `machine` | one host | `isa_support` is the JSON probe blob |
| `run` | one process launch | Carries the full provenance: commit, dirty flag, runtime, filter, platform |
| `measurement` | one benchmark method in one run | PK `(run_id, full_name, parameters)` |
| `isa_usage` | one mnemonic in one method in one run | PK `(run_id, full_name, mnemonic)` |
| `bench_registry` | one benchmark class | Refreshed from source on every ingest; includes never-run classes |
| `catalog_function` | one generated `math` function | The API surface, for coverage against the suite |

### Views

**`v_best`** — the noise defence. Per `(machine, benchmark)`, the fastest observation ever recorded,
with `samples` counting how many runs contributed.

```sql
SELECT machine_id, component, operation, provider, role, full_name,
       MIN(min_ns) AS best_ns, COUNT(*) AS samples
FROM measurement JOIN run ON run.id = measurement.run_id
GROUP BY machine_id, component, operation, provider, full_name;
```

**`v_matchup`** — the scoreboard: each benchmark class's baseline best against its candidate best,
with the ratio. Every report that ranks work by opportunity reads this view.

### Useful queries

```sql
-- The current optimisation backlog: worst ratios first.
SELECT component, operation, baseline_ns, candidate_ns, ratio
FROM v_matchup WHERE ratio > 1.1 ORDER BY ratio DESC;

-- Did a specific change help? Compare two labels on the same machine.
SELECT m.operation, r.label, MIN(m.min_ns)
FROM measurement m JOIN run r ON r.id = m.run_id
WHERE m.role = 'candidate' AND r.label IN ('before', 'after')
GROUP BY m.operation, r.label;

-- Which Sia implementations never reach FMA despite the host supporting it?
SELECT DISTINCT m.component, m.operation
FROM measurement m
WHERE m.role = 'candidate'
  AND NOT EXISTS (SELECT 1 FROM isa_usage u
                  WHERE u.run_id = m.run_id AND u.full_name = m.full_name AND u.isa = 'FMA');

-- Code size drift for one operation across runs.
SELECT r.started_utc, m.method, m.code_size_bytes
FROM measurement m JOIN run r ON r.id = m.run_id
WHERE m.bench_class = 'Matrix4x4Mul' ORDER BY r.started_utc;
```

## Registry — `data/registry.json`

The benchmark suite inventory, scanned from `Sia.Math.Benchmarks/*.cs`. It exists so reports can name
benchmarks that exist but have **never run**, and so the operation/component of a class is known
before any measurement.

```jsonc
{
  "Entries": [
    {
      "BenchClass": "PhysicsPlaneConstruct",
      "Suite": "physics",
      "Component": "Physics",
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
  on `perf.db` (a binary file). Resolution is always: take either side, then `siaperf rebuild`.
- **A corrupt or hand-edited database** is never repaired in place — delete and `siaperf rebuild`.
- **A malformed shard** is skipped with a warning during rebuild rather than aborting the whole import.
