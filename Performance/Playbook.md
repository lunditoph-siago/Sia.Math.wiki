# Playbook

Everything operational: how to build the collector, how to collect, and how the data gets here.

## Setup

The collector is `Sia.Math.PerfTracker` in the code repo. It targets `net10.0`, so the machine's
global SDK is enough — no repo-local toolchain needed.

```bash
cd Sia.Math
dotnet build Sia.Math.PerfTracker/Sia.Math.PerfTracker.csproj -c Release
```

The produced executable is named `siaperf`. Either call it by path or put it on `PATH`:

```bash
# Windows
$env:PATH += ";$PWD\Sia.Math.PerfTracker\bin\Release\net10.0"
# bash
export PATH="$PWD/Sia.Math.PerfTracker/bin/Release/net10.0:$PATH"
```

It needs both repositories. Defaults assume the usual side-by-side checkout (`Sia/Sia.Math` and
`Sia/Sia.Math.wiki`); otherwise set them once:

```bash
export SIA_MATH_REPO=/path/to/Sia.Math
export SIA_MATH_WIKI=/path/to/Sia.Math.wiki
export SIA_MATH_WIKI_BRANCH=dev      # the default
```

## The normal loop

```bash
siaperf run --any-categories HighPriority --label nightly --repeat 3
```

That one command: checks out and pulls the wiki's `dev` branch → runs the benchmark suite three times
→ writes three shards to `data/runs/` → inserts them into `data/perf.db` → regenerates every page under
`Performance/Reports/` → commits → pushes.

To collect without publishing, add `--no-push` (commit locally) or `--no-commit` (leave the wiki dirty
for inspection).

## Commands

| Command | What it does |
| --- | --- |
| `siaperf run` | Run, ingest, report, commit, push |
| `siaperf ingest --artifacts <dir>` | Ingest an existing `BenchmarkDotNet.Artifacts` directory |
| `siaperf report` | Regenerate the report pages from the current database |
| `siaperf rebuild` | Delete `perf.db` and rebuild it from `data/runs/*.json` |
| `siaperf registry` | Print the benchmark suite inventory scanned from the sources |
| `siaperf env` | Print this host's machine id and full ISA support matrix |
| `siaperf query "<sql>"` | Raw SQL against `perf.db` |
| `siaperf sync` | Pull/commit/push the wiki without measuring anything |

### Scoping a run

Scope flags pass straight through to BenchmarkDotNet, and the resulting scope is recorded on the run so
partial data never reads as a full sweep.

```bash
siaperf run --filter '*Float4*'
siaperf run --any-categories HighPriority
siaperf run --exclude-categories LowPriority
siaperf run --all-categories HighPriority PopCount     # intersection, not union
siaperf run --job short                                # fast, noisy — triage only
siaperf run --bdn --runtimes --bdn net10.0             # any extra raw BenchmarkDotNet argument
```

The full suite is 272 matchups and takes hours; scoping is the norm, not the exception. A previous
attempt to run everything unscoped in the background was killed at the ~2-hour mark having covered
about a quarter of it — **batch by component or category instead**.

### Recording what a run is about

```bash
siaperf run --filter '*Mad*' --label before
# …edit the source…
siaperf run --filter '*Mad*' --label after --notes "explicit FusedMultiplyAdd in mad()"
```

`--label` is what makes an A/B comparison queryable later:

```bash
siaperf query "SELECT m.operation, r.label, MIN(m.min_ns)
               FROM measurement m JOIN run r ON r.id = m.run_id
               WHERE m.role='candidate' AND r.label IN ('before','after')
               GROUP BY m.operation, r.label"
```

Interleave the two variants rather than running all of `before` then all of `after` — see
[Methodology](Methodology.md#noise-and-the-min-of-mins-rule).

## Ingesting a run you already have

If the suite was run by hand, the artifacts can be ingested after the fact — provided the run exported
the brief JSON:

```bash
dotnet run --project Sia.Math.Benchmarks/Sia.Math.Benchmarks.csproj -c Release -- \
    --filter '*Quaternion*' --exporters briefjson --artifacts ./artifacts

siaperf ingest --artifacts ./artifacts --label manual
```

Without `--exporters briefjson` the ingester has no full-precision statistics and refuses the
directory. The CSV, github-markdown and disassembly exports come from BenchmarkDotNet's defaults and
do not need requesting.

## Recovering the database

`perf.db` is derived. It is never repaired in place:

```bash
siaperf rebuild
```

That deletes the file and replays every shard in `data/runs/`. An unreadable shard is skipped with a
warning rather than aborting the import; a shard written by a *newer* `siaperf` is skipped too, rather
than imported with fields this build would silently drop.

Run it after:

- a merge conflict on the binary `perf.db`;
- hand-editing anything under `data/`;
- a schema version bump;
- **any change to instruction classification** — `isa` and `notable` are derived on insert, not stored
  in the shard, so a fix to `IsaClassifier` reaches every historical run through `rebuild` alone. No
  benchmark has to be re-measured.

## Two machines at once

Shards are one file per run with a timestamp-plus-commit filename, so concurrent collection never
conflicts on data. The only conflicting file is the binary `perf.db`; resolve it by taking either
side and running `siaperf rebuild`.

Timings from different machines are never compared — every aggregation is grouped by `machine_id`, and
[Reports/Leaderboard](Reports/Leaderboard.md) prints one section per machine.

## Automating it

### Scheduled local collection

Any scheduler works; the command is self-contained and pushes on its own.

```bash
# nightly: the hot spots, three repetitions
siaperf run --any-categories HighPriority --label nightly --repeat 3

# weekly: everything not already confirmed at parity
siaperf run --exclude-categories LowPriority --label weekly --repeat 2
```

### CI

Running this on shared CI hardware is **not recommended for timings** — shared runners have variance
far above the effects being measured, and mixing them into the ledger pollutes the per-machine
aggregation with a machine whose numbers mean nothing. If it is wired up anyway, give the runner its
own `machine_id` (it gets one automatically) and read only its trend, never its ratios.

What *is* worth running in CI is the non-timing half:

```bash
siaperf registry          # fails loudly if the suite's conventions drift
```

## Troubleshooting

**"no `*-report-brief.json` under …"** — the run did not export brief JSON. `siaperf run` always
passes `--exporters briefjson`; a hand-run needs it explicitly.

**"… is not a git checkout"** — the wiki path is wrong. Pass `--wiki` or set `SIA_MATH_WIKI`.

**"could not locate the Sia.Math repo root"** — run from inside the checkout, or pass `--repo`.

**Reports show no ISA data** — `BenchBase` must keep its `[DisassemblyDiagnoser]` attribute; without it
BenchmarkDotNet writes no `*-asm.md` and the instruction evidence layer is empty.

**A benchmark shows up under the wrong operation** — the scanner takes the *last* `[BenchmarkCategory]`
as the operation and treats earlier ones as group tags. `[BenchmarkCategory("Physics", "PlaneConstruct")]`
is right; `[BenchmarkCategory("PlaneConstruct", "Physics")]` is not.

**"cannot pull with rebase: You have unstaged changes"** — should not happen any more; the pull uses
`--autostash`. If it does, the wiki has changes that are not from the tracker; commit or stash them.

**A row's Type column shows the whole class name** — `Subject` is the class name with the operation
suffix stripped, so it only works when the class is named `<Type><Operation>` (`UInt4Log2`). A class
whose name does not end with its operation keeps its full name, which is still unique but noisier.
