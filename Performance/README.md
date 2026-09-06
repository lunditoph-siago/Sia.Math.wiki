# Performance

Sia.Math's performance ledger: how every component measures against an external baseline, tracked over
time rather than re-derived from scratch each session.

## Working order

Start at the top and stop when you have what you need.

| # | Page | Read it when |
| --- | --- | --- |
| 1 | [Reports/Leaderboard](Reports/Leaderboard.md) | You want to know what to optimise next |
| 2 | [Backlog](Backlog.md) | You want to know *why*, and what has already been ruled out |
| 3 | [Reports/ISA-Usage](Reports/ISA-Usage.md) | A result is surprising and you need the emitted code |
| 4 | [Methodology](Methodology.md) | Before you believe any single number |
| 5 | [Playbook](Playbook.md) | You are about to collect data |

## Pages

**Hand-written — the design and the reasoning**

| Page | What it is |
| --- | --- |
| [Overview](Overview.md) | How the system fits together: pipeline, storage, where the code lives |
| [Methodology](Methodology.md) | How a number is produced, and the traps that have produced false ones here |
| [Schema](Schema.md) | The data contract: shard template, tables, views, design rules |
| [Components](Components.md) | The tracking matrix — every component, its baseline, its status |
| [Baselines](Baselines.md) | The baseline tiers and what a win against each one is worth |
| [ISA-Matrix](ISA-Matrix.md) | Instruction-set landscape, opportunities, and the portability policy |
| [Backlog](Backlog.md) | Open optimisation hypotheses, ranked, each with its evidence |
| [Playbook](Playbook.md) | The commands: collect, re-render, publish, recover |

**Generated — do not edit; run `siaperf report`**

| Page | What it is |
| --- | --- |
| [Reports/Leaderboard](Reports/Leaderboard.md) | Best-of-all-runs head-to-head, worst first |
| [Reports/Latest](Reports/Latest.md) | The most recent run, unaggregated |
| [Reports/Regressions](Reports/Regressions.md) | Benchmarks slower than their own historical best |
| [Reports/History](Reports/History.md) | Ratio trend across recent runs |
| [Reports/Coverage](Reports/Coverage.md) | What is measured, and every hole in the suite |
| [Reports/ISA-Usage](Reports/ISA-Usage.md) | Instruction families emitted, notable instructions, body-size outliers |
| [Reports/Machines](Reports/Machines.md) | Hosts that have contributed measurements |
| [Reports/Runs](Reports/Runs.md) | The run ledger |
