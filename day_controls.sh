#!/bin/bash
#
# This MobilityDB code is provided under The PostgreSQL License.
# Copyright (c) 2016-2026, Université libre de Bruxelles and MobilityDB
# contributors
#
# MobilityDB includes portions of PostGIS version 3 source code released
# under the GNU General Public License (GPLv2 or later).
# Copyright (c) 2001-2026, PostGIS contributors
#
# Permission to use, copy, modify, and distribute this software and its
# documentation for any purpose, without fee, and without a written
# agreement is hereby granted, provided that the above copyright notice and
# this paragraph and the following two paragraphs appear in all copies.
#
# IN NO EVENT SHALL UNIVERSITE LIBRE DE BRUXELLES BE LIABLE TO ANY PARTY FOR
# DIRECT, INDIRECT, SPECIAL, INCIDENTAL, OR CONSEQUENTIAL DAMAGES, INCLUDING
# LOST PROFITS, ARISING OUT OF THE USE OF THIS SOFTWARE AND ITS DOCUMENTATION,
# EVEN IF UNIVERSITE LIBRE DE BRUXELLES HAS BEEN ADVISED OF THE POSSIBILITY
# OF SUCH DAMAGE.
#
# UNIVERSITE LIBRE DE BRUXELLES SPECIFICALLY DISCLAIMS ANY WARRANTIES,
# INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY
# AND FITNESS FOR A PARTICULAR PURPOSE. THE SOFTWARE PROVIDED HEREUNDER IS ON
# AN "AS IS" BASIS, AND UNIVERSITE LIBRE DE BRUXELLES HAS NO OBLIGATIONS TO
# PROVIDE MAINTENANCE, SUPPORT, UPDATES, ENHANCEMENTS, OR MODIFICATIONS.
#

# The days whose length is not 24 hours and the date with most exceptions of a
# feed, each timed against its control, the same day of the week seven days
# earlier, on a database that run.sh has built and checked.
# Usage: day_controls.sh <output directory of that run> <output directory> [rounds]
# The database is the one psql reads from the environment (PGHOST, PGPORT,
# PGDATABASE, PGUSER). It is only read: no statistics are gathered and no table
# is compacted, since either can change the plan under measurement.
# Timing: the runs of one query and representation share one session, opened by
# an untimed warm-up of each day (run 0); the days alternate within each round,
# so that a drift of the machine reaches a day and its control alike.
# Q1 on R3rel joins the origins of the period to their templates by a nested
# loop or by a hash join, whose estimated costs are close. It is timed with the
# plan the planner chooses (r3rel) and with each of the two imposed
# (r3rel-nest, r3rel-hash), the three alternating within each round and day.
# Outputs in <output directory>: params.txt (copied), setting.txt (versions,
# server settings, statistics, sizes, load of the machine), timing.csv,
# summary.csv, ratios.csv (the median of each day over that of its control) and
# plans/ (Q1 on R3rel for every day, as chosen and as imposed).
set -euo pipefail
KIT="$(cd "$(dirname "$0")" && pwd)"
RUN="$1"; OUT="$2"; ROUNDS="${3:-10}"
Q="$KIT/queries"
P() { psql -X -q -t -A -v ON_ERROR_STOP=1 "$@"; }
if [ -e "$OUT/timing.csv" ]; then echo "$OUT holds a run already"; exit 1; fi
mkdir -p "$OUT/plans"
cp "$RUN/params.txt" "$OUT/params.txt"
param() { grep "^$1=" "$OUT/params.txt" | cut -d= -f2-; }
TZ_FEED=$(param tz)
VARS=(-v "umax=$(param umax)" -v "dmax=$(param dmax)" -v "region=$(param region)"
  -v "stop=$(param stop)" -v "tz=$TZ_FEED")

# The parameters belong to this database
for t in trip:trips group:groups; do
  n=$(P -c "SELECT count(*) FROM ${t%:*}_template;")
  if [ "$n" != "$(param "${t#*:}")" ]; then
    echo "${t%:*}_template holds $n rows, params.txt states $(param "${t#*:}")"; exit 1
  fi
done

# Each day with its control, chosen as run.sh chooses it
PAIRS=(); DAYS=()
for w in $(for d in $(param dstdays); do echo "dst-$d"; done) "exc-$(param xday)"; do
  c=$(P -c "SELECT c FROM (SELECT '${w#*-}'::date - 7 AS c) x
    WHERE c >= '$(param first)'::timestamptz::date AND
      ((c + 1)::timestamp AT TIME ZONE '$TZ_FEED') -
      (c::timestamp AT TIME ZONE '$TZ_FEED') = interval '24 hours';")
  DAYS+=("$w")
  if [ -n "$c" ]; then DAYS+=("ord-$c"); PAIRS+=("$w=ord-$c"); fi
done
echo ">> days ${DAYS[*]}"

setting() {
  date -u +%FT%TZ; uptime
  P <<'SQL'
SELECT version();
SELECT extname, extversion FROM pg_extension ORDER BY 1;
SELECT mobilitydb_full_version();
SELECT name, current_setting(name) FROM pg_settings
  WHERE source NOT IN ('default', 'client', 'override') AND name !~ '(directories|path|file|directory)' ORDER BY 1;
SELECT relname, reltuples, relpages, last_vacuum, last_autovacuum, last_analyze,
    last_autoanalyze
  FROM pg_stat_user_tables JOIN pg_class USING (relname)
  WHERE relname IN ('trip_template', 'trip_origin', 'trip_occ', 'group_template',
    'group_origin') ORDER BY 1;
SELECT count(*) || ' other active sessions' FROM pg_stat_activity
  WHERE state = 'active' AND pid <> pg_backend_pid();
SQL
}
setting > "$OUT/setting.txt"

body() { sed -e 's/;[[:space:]]*$//' "$1"; }
bounds() { # day
  echo "SELECT '$1'::date::timestamp AT TIME ZONE '$TZ_FEED' AS lo,
    ('$1'::date + 1)::timestamp AT TIME ZONE '$TZ_FEED' AS hi \\gset"
}
plan() { # representation: the joins the planner may choose
  echo "RESET enable_nestloop; RESET enable_hashjoin; RESET enable_mergejoin;"
  case $1 in
    *-nest) echo "SET enable_hashjoin = off; SET enable_mergejoin = off;" ;;
    *-hash) echo "SET enable_nestloop = off; SET enable_mergejoin = off;" ;;
  esac
}
echo "query,window,repr,run,ms,planning_ms,rows" > "$OUT/timing.csv"
time_days() { # query repr...
  local q=$1 i w r; shift
  {
    for i in $(seq 0 "$ROUNDS"); do for w in "${DAYS[@]}"; do
      bounds "${w#*-}"
      for r in "$@"; do
        plan "$r"
        echo "\\echo @@$q,$w,$r,$i"
        echo "EXPLAIN (ANALYZE, FORMAT JSON) $(body "$Q/${q}_${r%-*}.sql");"
      done
    done; done
  } | P "${VARS[@]}" | python3 -I "$KIT/timing_parse.py" >> "$OUT/timing.csv"
}

echo ">> plans of Q1 on R3rel"
{
  for w in "${DAYS[@]}"; do
    bounds "${w#*-}"
    for r in r3rel r3rel-nest r3rel-hash; do
      plan "$r"
      echo "\\o $OUT/plans/q1_${r}_$w.txt"
      echo "EXPLAIN (ANALYZE, BUFFERS) $(body "$Q/q1_r3rel.sql");"
      echo "\\o"
    done
  done
} | P "${VARS[@]}"
for w in "${DAYS[@]}"; do
  grep -q 'Nested Loop' "$OUT/plans/q1_r3rel-nest_$w.txt" &&
    grep -q 'Hash Join' "$OUT/plans/q1_r3rel-hash_$w.txt" ||
    { echo "a join was not imposed on $w"; exit 1; }
  echo "$w: $(grep -oE 'Nested Loop|(Parallel )?Hash Join|Merge Join' \
    "$OUT/plans/q1_r3rel_$w.txt" | head -1)"
done | tee "$OUT/plans/chosen.txt"

echo ">> timing ($ROUNDS rounds)"
time_days q1 r3rel r3rel-nest r3rel-hash
for qr in q1:r1 q1:r2 q1:r3 q1:r1g q1:r3g q1:r3grel q2:r1 q2:r2 q2:r3 q2:r3rel \
    q2:r1g q2:r3g q3:r1 q3:r3 q3:r3rel q3:r1g q3:r3g; do
  time_days "${qr%:*}" "${qr#*:}"
  echo "   $qr"
done
uptime >> "$OUT/setting.txt"
python3 -I "$KIT/summarize.py" "$OUT"
python3 -I - "$OUT" "${PAIRS[@]}" <<'PY'
import csv
import sys

out, pairs = sys.argv[1], [p.split("=") for p in sys.argv[2:]]
with open(f"{out}/summary.csv", newline="") as f:
    cells = {(r["query"], r["repr"], r["window"]): r for r in csv.DictReader(f)}
# The representations of one query and day return as many rows, those naming an
# answer by its group counted apart
counts = {}
for (q, r, w), c in cells.items():
    grouped = r in ("r1g", "r3g", "r3grel")
    counts.setdefault((q, w, grouped), set()).add(float(c["rows"]))
bad = {k: v for k, v in counts.items() if len(v) > 1}
if bad:
    sys.exit(f"representations differ in rows: {bad}")
with open(f"{out}/ratios.csv", "w", newline="") as f:
    w = csv.writer(f)
    w.writerow(["query", "repr", "day", "control", "day_ms", "control_ms",
                "time_ratio", "rows_ratio"])
    for q, r in dict.fromkeys(k[:2] for k in cells):
        for day, control in pairs:
            a, b = cells[q, r, day], cells[q, r, control]
            m, n = float(a["median"]), float(b["median"])
            rows = float(b["rows"])
            w.writerow([q, r, day, control, a["median"], b["median"], f"{m / n:.3f}",
                        f"{float(a['rows']) / rows:.3f}" if rows else ""])
PY
echo ">> done: $OUT"
