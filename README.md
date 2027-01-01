# MobilityDB-Periodic

Benchmark of periodic temporal values in [MobilityDB](https://github.com/MobilityDB/MobilityDB):
a GTFS feed is stored in several representations, from one trajectory per trip and service day to
one template per trip with the instants at which it starts again, and every query and update is
answered by each representation and checked against the materialized one before anything is
timed. It accompanies the article *Periodic Spatiotemporal Data as a Table Function: A
Template-and-Origins Model for MobilityDB* (Vaisman and Zimányi), whose evaluation it reproduces.

A periodic value is a template, an ordinary temporal value, with a set of origins; its
occurrences are produced on demand by the MobilityDB functions `origins`, `occurrence`,
`occurrenceOrigins` and `occurrences`, with no new type.

## Representations

| Representation | Tables | What a query reads |
|---|---|---|
| R1, materialized | `trip_occ` (one `tgeompoint` per trip and service day, GiST) | the occurrences through their index |
| R2, template and source calendar | `trip_template`, `calendar`, `calendar_dates` | the service days of the period resolved at query time |
| R3, template and origins | `trip_template` (one `tgeompoint` per trip and its origins as a `tstzset`, GiST on the template) | the origins of each template, by binary search (`occurrenceOrigins`, `occurrences`) |
| R3rel, origins as rows | `trip_origin` (B-trees on (start, trip) and on (trip, start)) with `trip_template` | the origins of the period through the B-tree on start, or those of one template through the B-tree on (trip, start) |
| R3g, grouped templates | `group_template` (one `tgeompoint` per group of trips with the same stops and the same times relative to their first departure, GiST) | the origins of each group template |
| R3grel, grouped origins as rows | `group_origin` (one origin per run of the group, B-trees on (start, group) and on (group, start)) | the runs of the period through the B-tree |

R1g is R1 naming each answer by the group of its trip and its start, the answer R3g gives, against
which R3g and R3grel are checked.

Trajectories run stop to stop through the stops of `stop_times.txt`. The times of a service day are
measured from its origin, noon minus twelve hours in the agency time zone (`origins(dateset, zone)`),
and every occurrence is the template shifted by the difference of two origins (`occurrence`).

## Workloads

The queries are in `queries/`, one file per query and representation, and the updates in
`updates/`:

- Q1, the trips running in a period; Q2, the trips crossing a region (a square of about 1 km around
  the stop with most stop times) in a period; Q3, the trips at that stop in a period. Each runs over
  one hour, one day, seven days and thirty days from 08:00 of the busiest service day, and over the
  whole feed; and over the civil days of the feed whose length is not 24 hours (daylight-saving
  changes) and its date with most exceptions, each with its control, the same day of the week
  seven days earlier when that is an ordinary day of 24 hours within the feed.
- Q4, the next start of a trip after an instant; Q7, the temporal distance of two trips of one
  service on every day both run; Q8, the extent of the paths of each route.
- U1, the timetable of the trip with most origins moves by a minute; U2, the service with most
  trips gains a date; U3, it loses one.

The parameters are derived from the feed itself and written to `params.txt`.

## Requirements

- PostgreSQL 18 with PostGIS, and MobilityDB holding `origins`, `occurrence`, `occurrenceOrigins`
  and `occurrences` (the development branch since MobilityDB #3939).
- `psql` on the PATH, the connection in `PGHOST`, `PGPORT`, `PGDATABASE` and `PGUSER`, and a
  database holding `CREATE EXTENSION mobilitydb CASCADE`.
- Python 3, standard library only.

## Feeds

The publishers replace their files as timetables change, so each feed the article measures is kept,
byte for byte, as an asset of the release
[`feeds`](https://github.com/MobilityDB/MobilityDB-Periodic/releases/tag/feeds) of this
repository. `feeds/FEEDS` names each file with its SHA-256, the agency a feed is restricted to, and
its source.

    bash fetch_feed.sh <swiss|stib|ruter> <directory>

downloads the file, checks its SHA-256, unzips it and, for Ruter, restricts it to the routes of the
operator (`subset_feed.py`); `<directory>/feed` is then the feed directory of `run.sh`.

- Switzerland: `gtfs_fp2026_20261121.zip`, SHA-256
  `f289e83c94c77b2a6031a191791b3448c4d626feef8d8019096a3df9957324ef`, of the dataset
  "Fahrplan 2026 (GTFS2020)" of opentransportdata.swiss, published on
  [opendata.swiss](https://opendata.swiss/en/dataset/fahrplan-2026-gtfs2020). Source:
  opentransportdata.swiss, under its terms of use.
- Brussels: `gtfs_data.zip`, SHA-256
  `e1516cb94235b41fc523779f1ce4e0673cb9d7b753761c3c378734049404d33b`, the STIB-MIVB feed of the
  [MobilityDB workshop](https://github.com/MobilityDB/MobilityDB-workshop) (`data/gtfs_data.zip`).
  Its dates are written `YYYY-MM-DD`; `build.sql` reads both that and the `YYYYMMDD` of the
  specification. Source: STIB-MIVB, Open Data, CC BY 4.0.
- Oslo: `rb_norway-aggregated-gtfs.zip`, SHA-256
  `02019355fc1ae86e83b5e66ce8c07498d4859c9ad48da455c109e7455c44c82c`, the national feed of Norway
  that Entur published on 3 December 2026 at 14:53 UTC (generation `1796309582075039` of
  `gs://marduk-production/outbound/gtfs/rb_norway-aggregated-gtfs.zip`), restricted to the agency
  `RUT:Authority:RUT`, Ruter. Contains data under the Norwegian Licence for Open Government Data
  (NLOD) 2.0 made available by Entur AS; the restriction is the only change.

## Running

    bash run.sh <feed directory> <output directory> [runs, default 10]

`SHAPES=1` follows the shapes of the feed between its stops. `TIMING_ONLY=1` times a database
that an earlier run on the same feed has built and checked: steps 1, 2 and 4 are skipped, and the
parameters are derived again from the database, as that run derived them.

1. `load_feed.py` loads each GTFS file into `gtfs_<file>`, its columns read from its header.
2. `build.sql` builds the typed tables, the service dates `(B ∪ A) \ X` of every service, the
   templates and their origins (R3, R3rel), the groups (R3g, R3grel) and every occurrence (R1),
   and prints the size of each relation; its `\timing` lines are the construction times
   (`build.log`).
3. Every query, period and update is answered by each representation and compared with R1
   (`check.csv`: rows, rows missing from the representation, rows it adds); a difference stops the
   run. An update is applied in a transaction, compared, and rolled back.
4. Each query and update is timed `runs` times by the Execution Time of `EXPLAIN ANALYZE`
   (`timing.csv`, with the planning time). The runs of one query and period share one database
   connection: run 0 of each representation is an untimed warm-up, which takes the initialization
   of the extension in that connection, then the representations alternate in each round. An
   update runs between `BEGIN` and `ROLLBACK`.
5. `summarize.py` writes `summary.csv`: for each query, period and representation, the median, the
   mean, the standard deviation and the 95% confidence interval of the mean over the timed runs,
   their minimum and maximum, the warm-up time and the rows.

Absolute times are valid only on a machine running nothing else during the measurement. The Swiss
feed needs about 120 GB of disk and some seven hours.

## The special days against their controls

    bash day_controls.sh <output directory of a run> <output directory> [rounds, default 10]

`day_controls.sh` times Q1 to Q3 over the days whose length is not 24 hours, the date with most
exceptions, and the control of each, on the database that run built and checked, which it only
reads. The days alternate within each round, so that a drift of the machine reaches a day and its
control alike, and `ratios.csv` gives the median of each day over that of its control. Q1 on R3rel
joins the origins of the period to their templates by a nested loop or by a hash join, whose
estimated costs are close: it is timed with the plan the planner chooses (`r3rel`) and with each of
the two imposed (`r3rel-nest`, `r3rel-hash`), and `plans/` holds the plan of every day under each.
`setting.txt` states the versions, the server settings, the statistics of the tables and the load
of the machine.

## The same schedule in NeTEx

`netex_load.py` reads a NeTEx export of the Nordic profile into staging tables `netex_*`, one per
element read, located by the national stop place register. It maps fields and computes nothing:
`netex.sql` computes every date and instant in the database, as `build.sql` does for a GTFS feed.
The service dates of a journey are its DatedServiceJourneys and the dates of its DayTypes, the days
of the week of each DayType within its OperatingPeriods (`weekdays`) with the OperatingDays and
dates assigned to it added and those assigned as not available removed. A NeTEx timetable states
its passing times in clock times, so the origin of a run is the instant at which the clock reads its
first passing time on its date, `origins(dates, zone, interval)`, and its template measures every
passing time as the elapsed duration from the first one. A run during which the clock changes is a
template of its own, read on its date, when the clock reads every one of its passing times; a run
with a passing time that the clock skips has no clock time to keep there, and keeps its durations
from its origin. A journey of a FlexibleLine, served on demand within time windows, is left out, as
GTFS states no trip for it. The path of a journey is the projections of the ServiceLinks of its
pattern, which `compare_netex.sh` compares with the shapes of the GTFS feed (`paths.csv`).

    bash fetch_feed.sh ruter <directory>
    bash fetch_feed.sh ruter-netex <netex directory>
    bash fetch_feed.sh stop-register <register directory>
    bash compare_netex.sh <directory>/feed <netex directory>/feed \
      <register directory>/feed/*.xml <output directory>

`compare_netex.sh` builds the GTFS feed stop to stop (`build.sql`) and the NeTEx export
(`netex.sql`) in one database, each in its own schema, and compares their occurrences, a journey
with its trajectory, both ways, as `run.sh` compares two representations (`compare.csv`, with
`only_gtfs.csv` and `only_netex.csv` listing every occurrence found on one side only, the runs of a
day whose length is not 24 hours first).

## Results

`results/` holds the runs reported in the article; see `results/README.md`.

## License

The PostgreSQL License, as MobilityDB; see `LICENSE.txt`.
