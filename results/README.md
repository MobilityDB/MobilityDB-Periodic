# Results

Each directory holds the outputs of one run of `run.sh`: `load.log`, `build.log` (construction
times and relation sizes), `params.txt` (the parameters derived from the feed), `check.csv` (every
comparison with the materialized representation), `timing.csv` (every timed run) and, for the
second campaign, `summary.csv`.

| Directory | Feed | Timing |
|---|---|---|
| `swiss-2026-12-01-alternated` | Swiss, `gtfs_fp2026_20261121.zip` | the code of this repository: one connection per query and period, an untimed warm-up of each representation, ten rounds alternating the representations; Q1 to Q8, the daylight-saving and exception days, and the updates |
| `stib-2026-12-02-alternated` | STIB-MIVB, MobilityDB-workshop `data/gtfs_data.zip` | as above |
| `swiss-2026-11-30-consecutive` | Swiss, `gtfs_fp2026_20261121.zip` | an earlier version of `run.sh`: the ten runs of each representation in a row, each in a new connection; Q1, Q2, Q4, Q7 and Q8 over the five periods; `plans/` holds the `EXPLAIN (ANALYZE, BUFFERS, VERBOSE)` of Q2 on R3 and R3rel |

In the consecutive runs, a representation keeps its pages in memory between its runs; in the
alternated ones, the representations share the buffers of the server. The two agree within a few
percent except where the pages a query reads approach the buffers: Q1 over seven days on R1 reads
5.6 GB and takes 2.6 s consecutively against 6.7 to 14.4 s alternated. A new connection pays about
28 ms on its first call of some MEOS functions, which the consecutive runs include and the
alternated ones leave to the warm-up.

## Setting

- MobilityDB development branch at commit `ac8e91fba427a905f20a67565b3920606ffd554f`, built with
  every family; PostgreSQL 18.6; PostGIS 3.6.4 (GEOS 3.15.0, PROJ 9.8.1); H3 4.6.0.
- Server: `shared_buffers` 8GB, `effective_cache_size` 20GB, `work_mem` 256MB,
  `maintenance_work_mem` 4GB, `max_wal_size` 64GB, `checkpoint_timeout` 30min.
- Machine: AMD Ryzen 9 3900X (12 cores, 24 threads), 64 GB of memory, of which 31.3 GiB visible to
  the WSL2 virtual machine running PostgreSQL (Linux 6.18), on a Samsung 860 EVO SATA SSD. No other
  workload ran during the measurements.
- The R2 queries resolve the origins of the services in a `MATERIALIZED` common table expression:
  inlined, the `setUnion` aggregate of the dates becomes the inner side of a nested loop, which
  finalizes it again and fails on that MobilityDB development branch.
