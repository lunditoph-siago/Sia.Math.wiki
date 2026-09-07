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
    tool_version     TEXT NOT NULL DEFAULT '',
    job              TEXT NOT NULL DEFAULT '',
    filter           TEXT NOT NULL DEFAULT '',
    platform         TEXT NOT NULL DEFAULT 'desktop',
    intrinsics       TEXT NOT NULL DEFAULT '',
    notes            TEXT NOT NULL DEFAULT ''
);

-- One benchmark method inside a run. All timings are nanoseconds per operation.
-- suite/component/operation/priority are recorded as they were at measurement time so a shard stays
-- self-describing; the views prefer bench_registry's current values so renaming a category does not
-- split a benchmark's history in two.
CREATE TABLE IF NOT EXISTS measurement (
    run_id           TEXT NOT NULL REFERENCES run(id) ON DELETE CASCADE,
    suite            TEXT NOT NULL DEFAULT '',
    component        TEXT NOT NULL DEFAULT '',
    subject          TEXT NOT NULL DEFAULT '',
    bench_class      TEXT NOT NULL,
    revision         TEXT NOT NULL DEFAULT '',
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

CREATE INDEX IF NOT EXISTS ix_measurement_class ON measurement(bench_class, role);
CREATE INDEX IF NOT EXISTS ix_measurement_name ON measurement(full_name);

-- Instructions the JIT actually emitted, harvested from the DisassemblyDiagnoser export.
-- mnemonic + operand_shape are the raw observation; isa and notable are derived by IsaClassifier on insert,
-- so improving the classifier and running `siaperf rebuild` reclassifies every historical run.
CREATE TABLE IF NOT EXISTS isa_usage (
    run_id        TEXT NOT NULL REFERENCES run(id) ON DELETE CASCADE,
    full_name     TEXT NOT NULL,
    mnemonic      TEXT NOT NULL,
    operand_shape TEXT NOT NULL DEFAULT 'gpr',
    count         INTEGER NOT NULL,
    isa           TEXT NOT NULL,
    notable       INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (run_id, full_name, mnemonic, operand_shape)
);

CREATE INDEX IF NOT EXISTS ix_isa_usage_name ON isa_usage(full_name, isa);

-- The benchmark suite's static inventory, refreshed on every ingest; lets reports name never-run benchmarks
-- and gives the views an authoritative, current mapping from bench_class to component/operation/priority.
CREATE TABLE IF NOT EXISTS bench_registry (
    bench_class   TEXT PRIMARY KEY,
    revision      TEXT NOT NULL DEFAULT '',
    suite         TEXT NOT NULL,
    component     TEXT NOT NULL,
    subject       TEXT NOT NULL DEFAULT '',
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

-- Noise defence: the best (fastest) observation of each benchmark, across every run that ever measured it.
-- Comparing best-vs-best cancels the host's ~40% run-to-run variance far better than mean-vs-mean.
--
-- The grouping key is (machine, platform, benchmark identity) and nothing else:
--   * machine_id  — timings from different CPUs are not comparable;
--   * platform    — a browser/WASM run must never merge into a desktop best;
--   * full_name + parameters — the benchmark's real identity. Grouping by component/operation as well would
--     split a benchmark's history the moment one of its categories was renamed;
--   * revision — a rewritten benchmark is a different experiment. Changing what a benchmark measures (fixing
--     a degenerate input, say) must start a new record rather than silently mixing incomparable timings.
CREATE VIEW IF NOT EXISTS v_best AS
SELECT r.machine_id, r.platform,
       m.full_name, m.parameters, m.bench_class, m.revision, m.method, m.provider, m.role,
       COALESCE(NULLIF(reg.component, ''), m.component) AS component,
       COALESCE(NULLIF(reg.subject,   ''), m.subject)   AS subject,
       COALESCE(NULLIF(reg.suite,     ''), m.suite)     AS suite,
       COALESCE(NULLIF(reg.operation, ''), m.operation) AS operation,
       COALESCE(NULLIF(reg.priority,  ''), m.priority)  AS priority,
       MIN(m.min_ns)      AS best_ns,
       MIN(m.mean_ns)     AS best_mean_ns,
       COUNT(*)           AS samples,
       MAX(r.started_utc) AS last_seen_utc
FROM measurement m
JOIN run r ON r.id = m.run_id
LEFT JOIN bench_registry reg ON reg.bench_class = m.bench_class
GROUP BY r.machine_id, r.platform, m.full_name, m.parameters, m.revision;

-- The head-to-head scoreboard: the candidate's best against each baseline's best for the same benchmark class.
-- One row per (benchmark, baseline provider), so adding a second competitor alongside System.Numerics does not
-- silently turn into a cross join.
CREATE VIEW IF NOT EXISTS v_matchup AS
SELECT c.machine_id, c.platform, c.component, c.subject, c.suite, c.operation, c.priority, c.bench_class,
       s.provider  AS baseline_provider,
       s.best_ns   AS baseline_ns,
       c.best_ns   AS candidate_ns,
       CASE WHEN c.best_ns > 0 AND s.best_ns > 0 THEN c.best_ns / s.best_ns END AS ratio,
       s.samples   AS baseline_samples,
       c.samples   AS candidate_samples,
       MAX(s.last_seen_utc, c.last_seen_utc) AS last_seen_utc
FROM v_best c
JOIN v_best s
  ON  s.machine_id  = c.machine_id
  AND s.platform    = c.platform
  AND s.bench_class = c.bench_class
  AND s.parameters  = c.parameters
  AND s.revision    = c.revision
  AND s.role = 'baseline'
WHERE c.role = 'candidate';

-- Per-benchmark instruction totals, so a report can spot a candidate whose body is implausibly small
-- (dead-code elimination) or one that never reaches an ISA the host supports.
CREATE VIEW IF NOT EXISTS v_isa_profile AS
SELECT r.machine_id, r.platform, m.component, m.subject, m.operation, m.bench_class,
       m.provider, m.role, m.full_name,
       u.isa, SUM(u.count) AS instructions, MAX(u.notable) AS has_notable
FROM isa_usage u
JOIN measurement m ON m.run_id = u.run_id AND m.full_name = u.full_name
JOIN run r ON r.id = u.run_id
GROUP BY r.machine_id, r.platform, m.full_name, u.isa;