PRAGMA journal_mode = DELETE;   -- no -wal/-shm sidecars to accidentally commit
PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS meta (
    key         TEXT PRIMARY KEY,
    value       TEXT NOT NULL
);

-- One benchmarking host. Timings are only ever compared within a single machine_id.
CREATE TABLE IF NOT EXISTS machine (
    id                        TEXT PRIMARY KEY,
    processor_name            TEXT NOT NULL,
    architecture              TEXT NOT NULL,
    physical_processor_count  INTEGER NOT NULL,
    physical_core_count       INTEGER NOT NULL,
    logical_core_count        INTEGER NOT NULL,
    os_version                TEXT NOT NULL,
    isa_support               TEXT NOT NULL,   -- JSON object: ISA name -> IsSupported
    first_seen_utc            TEXT NOT NULL,
    last_seen_utc             TEXT NOT NULL
);

-- One measured slice of the suite: a single BenchmarkDotNet process launch under one filter.
CREATE TABLE IF NOT EXISTS run (
    id               TEXT PRIMARY KEY,
    started_utc      TEXT NOT NULL,
    machine_id       TEXT NOT NULL REFERENCES machine(id),
    label            TEXT NOT NULL DEFAULT '',
    repo_commit      TEXT NOT NULL DEFAULT '',
    repo_branch      TEXT NOT NULL DEFAULT '',
    repo_dirty       INTEGER NOT NULL DEFAULT 0,
    runtime_version  TEXT NOT NULL DEFAULT '',
    sdk_version      TEXT NOT NULL DEFAULT '',
    configuration    TEXT NOT NULL DEFAULT '',
    bdn_version      TEXT NOT NULL DEFAULT '',
    job              TEXT NOT NULL DEFAULT '',
    filter           TEXT NOT NULL DEFAULT '',
    platform         TEXT NOT NULL DEFAULT 'desktop',
    intrinsics       TEXT NOT NULL DEFAULT '',
    notes            TEXT NOT NULL DEFAULT ''
);

-- One benchmark method inside a run. All timings are nanoseconds per operation.
CREATE TABLE IF NOT EXISTS measurement (
    run_id           TEXT NOT NULL REFERENCES run(id) ON DELETE CASCADE,
    suite            TEXT NOT NULL DEFAULT '',
    component        TEXT NOT NULL DEFAULT '',
    bench_class      TEXT NOT NULL,
    method           TEXT NOT NULL,
    full_name        TEXT NOT NULL,
    parameters       TEXT NOT NULL DEFAULT '',
    operation        TEXT NOT NULL DEFAULT '',
    priority         TEXT NOT NULL DEFAULT 'Normal',
    provider         TEXT NOT NULL DEFAULT '',
    role             TEXT NOT NULL DEFAULT '',
    n                INTEGER NOT NULL DEFAULT 0,
    mean_ns          REAL NOT NULL DEFAULT 0,
    min_ns           REAL NOT NULL DEFAULT 0,
    median_ns        REAL NOT NULL DEFAULT 0,
    p95_ns           REAL NOT NULL DEFAULT 0,
    stddev_ns        REAL NOT NULL DEFAULT 0,
    stderr_ns        REAL NOT NULL DEFAULT 0,
    error_ns         REAL NOT NULL DEFAULT 0,
    allocated_bytes  REAL NOT NULL DEFAULT 0,
    gen0             REAL NOT NULL DEFAULT 0,
    total_operations INTEGER NOT NULL DEFAULT 0,
    code_size_bytes  INTEGER NOT NULL DEFAULT 0,
    bdn_ratio        REAL NOT NULL DEFAULT 0,
    PRIMARY KEY (run_id, full_name, parameters)
);

CREATE INDEX IF NOT EXISTS ix_measurement_op ON measurement(component, operation, provider);
CREATE INDEX IF NOT EXISTS ix_measurement_class ON measurement(bench_class);

-- Instruction-set families actually emitted by the JIT, harvested from the DisassemblyDiagnoser export.
CREATE TABLE IF NOT EXISTS isa_usage (
    run_id     TEXT NOT NULL REFERENCES run(id) ON DELETE CASCADE,
    full_name  TEXT NOT NULL,
    isa        TEXT NOT NULL,
    mnemonic   TEXT NOT NULL,
    count      INTEGER NOT NULL,
    notable    INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (run_id, full_name, mnemonic)
);

-- The benchmark suite's static inventory, refreshed on every ingest; lets reports name never-run benchmarks.
CREATE TABLE IF NOT EXISTS bench_registry (
    bench_class   TEXT PRIMARY KEY,
    suite         TEXT NOT NULL,
    component     TEXT NOT NULL,
    operation     TEXT NOT NULL,
    group_tags    TEXT NOT NULL DEFAULT '',
    priority      TEXT NOT NULL,
    providers     TEXT NOT NULL,
    baseline_api  TEXT NOT NULL,
    source_line   INTEGER NOT NULL
);

-- The generated `math` surface, so coverage can be measured against the real API, not against the suite.
CREATE TABLE IF NOT EXISTS catalog_function (
    name TEXT PRIMARY KEY
);

-- Noise defence: the best (fastest) observation of each benchmark per machine, across every run that ever
-- measured it. Comparing best-vs-best cancels the machine's ~40% run-to-run variance far better than mean-vs-mean.
CREATE VIEW IF NOT EXISTS v_best AS
SELECT r.machine_id, m.component, m.suite, m.operation, m.priority, m.bench_class,
       m.provider, m.role, m.full_name,
       MIN(m.min_ns)   AS best_ns,
       MIN(m.mean_ns)  AS best_mean_ns,
       COUNT(*)        AS samples,
       MAX(r.started_utc) AS last_seen_utc
FROM measurement m
JOIN run r ON r.id = m.run_id
GROUP BY r.machine_id, m.component, m.operation, m.provider, m.full_name;

-- The head-to-head scoreboard: Sia's best against the baseline's best for the same operation.
CREATE VIEW IF NOT EXISTS v_matchup AS
SELECT b.machine_id, b.component, b.suite, b.operation, b.priority, b.bench_class,
       s.best_ns   AS baseline_ns,
       c.best_ns   AS candidate_ns,
       CASE WHEN c.best_ns > 0 AND s.best_ns > 0 THEN c.best_ns / s.best_ns END AS ratio,
       s.samples   AS baseline_samples,
       c.samples   AS candidate_samples,
       MAX(s.last_seen_utc, c.last_seen_utc) AS last_seen_utc
FROM (SELECT DISTINCT machine_id, component, suite, operation, priority, bench_class FROM v_best) b
JOIN v_best s ON s.machine_id = b.machine_id AND s.bench_class = b.bench_class AND s.role = 'baseline'
JOIN v_best c ON c.machine_id = b.machine_id AND c.bench_class = b.bench_class AND c.role = 'candidate';