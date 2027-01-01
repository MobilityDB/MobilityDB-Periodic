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

# Benchmark of periodic temporal values on a GTFS feed.
# Usage: run.sh <feed directory> <output directory> [runs]
# The database is the one psql reads from the environment (PGHOST, PGPORT,
# PGDATABASE, PGUSER); it holds the extensions postgis and mobilitydb.
# Steps: load the feed, build the representations (build.sql), derive the
# parameters from the feed, check that every representation answers every
# query and update as the materialized one does (a difference stops the run),
# then time each query and update RUNS times.
# Outputs in <output directory>: build.log (construction times and sizes),
# params.txt, check.csv, timing.csv, summary.csv.
# Timing: the runs of one query and window share one session, opened by an
# untimed warm-up run of each representation (run 0), so that no timed run
# pays the initialization of the extension in a new session; the
# representations alternate within each round, so that a drift of the
# machine over the hours of a campaign reaches them alike. An update runs
# inside a transaction that is rolled back. Each run is timed by the Execution
# Time that EXPLAIN ANALYZE reports instead of the client clock, which would
# count the transfer of the answer.
set -euo pipefail
KIT="$(cd "$(dirname "$0")" && pwd)"
FEED="$1"; OUT="$2"; RUNS="${3:-10}"
mkdir -p "$OUT"
Q="$KIT/queries"
P() { psql -X -q -t -A -v ON_ERROR_STOP=1 "$@"; }

# TIMING_ONLY=1 times a database built and checked by an earlier run of this
# script on the same feed: the load, the build and the check are skipped, and
# the parameters are derived again from the database, as the earlier run did
if [ "${TIMING_ONLY:-0}" != 1 ]; then
echo ">> load $FEED"
python3 -I "$KIT/load_feed.py" "$FEED" > "$OUT/load.log" 2>&1
echo ">> build"
# SHAPES=1 follows the shapes of the feed between its stops (build.sql)
psql -X -v ON_ERROR_STOP=1 -v shapes="${SHAPES:-0}" -f "$KIT/build.sql" > "$OUT/build.log" 2>&1
fi

echo ">> parameters"
# The longest template, from its reference origin to its end, and the longest
# duration of a trip, each stated as a duration: an interval with a day unit
# (1 day -05:51:00) moves by an hour when it is added to or subtracted from a
# timestamptz across a day the clocks change, so the window of a query would
# start or end an hour away from where the duration puts it
UMAX=$(P -c "SELECT make_interval(secs => extract(epoch FROM
  max(endTimestamp(trip) - ref))) FROM trip_template;")
DMAX=$(P -c "SELECT make_interval(secs => extract(epoch FROM
  max(umax - umin))) FROM trip_template;")
TZ=$(P -c "SELECT tz FROM feed_tz;")
# The day served by most trips, and its morning peak in the agency time zone
DAY=$(P -c "SELECT d FROM trip_template, unnest(dates) AS d
  GROUP BY d ORDER BY count(*) DESC, d LIMIT 1;")
LO=$(P -c "SELECT (('$DAY'::date + time '08:00') AT TIME ZONE '$TZ');")
# The span of the whole feed
FIRST=$(P -c "SELECT min(startValue(origins)) FROM trip_template;")
LAST=$(P -c "SELECT max(endValue(origins)) + interval '$UMAX' FROM trip_template;")
# A square of about 1 km around the stop visited by most trips, in EWKT so
# that it keeps the SRID of the trips
REGION=$(P -c "SELECT ST_AsEWKT(ST_Expand(stop_geom, 0.005)) FROM stops
  JOIN (SELECT stop_id, count(*) AS n FROM stop_times GROUP BY stop_id) s
  USING (stop_id) ORDER BY n DESC, stop_id LIMIT 1;")
# Two trips of the service with most trips, the second starting closest after
# the first
read -r TRIP TRIP2 < <(P -F ' ' -c "WITH s AS (
  SELECT service_id FROM trip_template GROUP BY service_id
  ORDER BY count(*) DESC, service_id LIMIT 1),
  t AS (SELECT trip_id, startTimestamp(trip) AS st FROM trip_template
    JOIN s USING (service_id))
  SELECT a.trip_id, b.trip_id FROM t a JOIN t b ON b.st > a.st
  ORDER BY b.st - a.st, a.trip_id, b.trip_id LIMIT 1;")
# The stop visited by most trips, as a point, for Q3
STOP=$(P -c "SELECT ST_AsEWKT(stop_geom) FROM stops
  JOIN (SELECT stop_id, count(*) AS n FROM stop_times GROUP BY stop_id) s
  USING (stop_id) ORDER BY n DESC, stop_id LIMIT 1;")
# The updates: the template with most origins changes (U1); the service with
# most trips gains a date it lacks, its first within the feed (U2), and loses
# the date it runs nearest to the busiest day (U3)
TRIPU=$(P -c "SELECT trip_id FROM trip_template
  ORDER BY numValues(origins) DESC, trip_id LIMIT 1;")
SVC=$(P -c "SELECT service_id FROM trip_template GROUP BY service_id
  ORDER BY count(*) DESC, service_id LIMIT 1;")
ADDDATE=$(P -c "SELECT min(d::date) FROM service_dates s,
  generate_series('$FIRST'::date, '$LAST'::date, interval '1 day') AS d
  WHERE s.service_id = '$SVC' AND NOT (s.dates @> d::date);")
DELDATE=$(P -c "SELECT d FROM service_dates, unnest(dates) AS d
  WHERE service_id = '$SVC' ORDER BY abs(d - '$DAY'::date), d LIMIT 1;")
# The windows of Q5: each day of the feed whose length in the agency zone is
# not 24 hours, a daylight-saving change, and the date with most exceptions
DSTDAYS=$(P -c "SELECT coalesce(string_agg(d::date::text, ' ' ORDER BY d), '')
  FROM generate_series('$FIRST'::date, '$LAST'::date, interval '1 day') AS d
  WHERE ((d::date + 1)::timestamp AT TIME ZONE '$TZ') -
    (d::date::timestamp AT TIME ZONE '$TZ') <> interval '24 hours';")
XDAY=$(P -c "SELECT date FROM calendar_dates GROUP BY date
  ORDER BY count(*) DESC, date LIMIT 1;")
cat > "$OUT/params.txt" <<EOF
umax=$UMAX
dmax=$DMAX
tz=$TZ
day=$DAY
lo=$LO
first=$FIRST
last=$LAST
region=$REGION
trip=$TRIP
trip2=$TRIP2
stop=$STOP
tripu=$TRIPU
tripu_origins=$(P -c "SELECT numValues(origins) FROM trip_template WHERE trip_id = '$TRIPU';")
svc=$SVC
svc_trips=$(P -c "SELECT count(*) FROM trip_template WHERE service_id = '$SVC';")
adddate=$ADDDATE
deldate=$DELDATE
dstdays=$DSTDAYS
xday=$XDAY
groups=$(P -c "SELECT count(*) FROM group_template;")
trips=$(P -c "SELECT count(*) FROM trip_template;")
occurrences=$(P -c "SELECT count(*) FROM trip_occ;")
EOF
cat "$OUT/params.txt"

# The periods: from the morning peak of the busiest day, one hour, one day,
# one week, thirty days, and the whole feed (Q6); then the civil days of Q5,
# from midnight to midnight in the agency zone
declare -A WLO WHI
WINDOWS=(1h 1d 7d 30d all)
for w in 1h 1d 7d 30d; do
  case $w in 1h) iv='1 hour';; 1d) iv='1 day';; 7d) iv='7 days';; 30d) iv='30 days';; esac
  WLO[$w]=$LO; WHI[$w]=$(P -c "SELECT '$LO'::timestamptz + interval '$iv';")
done
WLO[all]=$FIRST; WHI[all]=$LAST
DAYWINDOWS=()
for d in $DSTDAYS; do DAYWINDOWS+=("dst-$d"); done
DAYWINDOWS+=("exc-$XDAY")
# The control of each of these days: the same day of the week, seven days
# earlier, when it is an ordinary day of 24 hours within the feed
for d in $DSTDAYS $XDAY; do
  c=$(P -c "SELECT c FROM (SELECT '$d'::date - 7 AS c) x
    WHERE c >= '$FIRST'::timestamptz::date AND ((c + 1)::timestamp AT TIME ZONE '$TZ') -
      (c::timestamp AT TIME ZONE '$TZ') = interval '24 hours';")
  if [ -n "$c" ]; then DAYWINDOWS+=("ord-$c"); fi
done
for w in "${DAYWINDOWS[@]}"; do
  d=${w#*-}
  WLO[$w]=$(P -c "SELECT '$d'::date::timestamp AT TIME ZONE '$TZ';")
  WHI[$w]=$(P -c "SELECT ('$d'::date + 1)::timestamp AT TIME ZONE '$TZ';")
done
# The variables every query and update reads
VARS=(-v "umax=$UMAX" -v "dmax=$DMAX" -v "region=$REGION" -v "trip=$TRIP" -v "trip2=$TRIP2"
  -v "t=$LO" -v "stop=$STOP" -v "tz=$TZ" -v "tripu=$TRIPU" -v "svc=$SVC"
  -v "adddate=$ADDDATE" -v "deldate=$DELDATE")
U="$KIT/updates"

# The text of a query file without its final semicolon, to nest it. A query
# carrying :variables is read by psql from its standard input, since psql
# substitutes no variable in the text of -c
body() { sed -e 's/;[[:space:]]*$//' "$1"; }

if [ "${TIMING_ONLY:-0}" != 1 ]; then
echo ">> check"
echo "query,window,repr,rows,missing,extra" > "$OUT/check.csv"
check_pair() { # query window lo hi reference candidate
  local q=$1 w=$2 lo=$3 hi=$4 ref=$5 cand=$6
  local sql="WITH r AS ($(body "$Q/${q}_${ref}.sql")), c AS ($(body "$Q/${q}_${cand}.sql"))
    SELECT (SELECT count(*) FROM r), (SELECT count(*) FROM (TABLE r EXCEPT TABLE c) x),
      (SELECT count(*) FROM (TABLE c EXCEPT TABLE r) y);"
  local res
  # The differences are taken by sorting: a hashed EXCEPT keeps every row in
  # memory and never spills, and the planner sizes it by an estimate of the
  # distinct rows (6.7 million over the whole Swiss feed, against its 66.8
  # million), so the check of the whole feed outgrows the memory of the machine.
  # Only the check is planned so; the timed queries keep the planner's choice
  res=$(PGOPTIONS="${PGOPTIONS:+$PGOPTIONS }-c enable_hashagg=off" \
    P -F ',' "${VARS[@]}" -v "lo=$lo" -v "hi=$hi" <<< "$sql")
  echo "$q,$w,$cand,$res" >> "$OUT/check.csv"
}
for w in "${WINDOWS[@]}" "${DAYWINDOWS[@]}"; do
  lo=${WLO[$w]}; hi=${WHI[$w]}
  for cand in r3 r3rel r2; do check_pair q1 $w "$lo" "$hi" r1 $cand; done
  # Q2 is checked from the templates, the origins and
  # the calendar; Q3 from the templates and the origins
  for cand in r3 r3rel r2; do check_pair q2 $w "$lo" "$hi" r1 $cand; done
  for cand in r3 r3rel; do check_pair q3 $w "$lo" "$hi" r1 $cand; done
  # The group templates answer by group and start, as R1 projected on them
  for cand in r3g r3grel; do check_pair q1 $w "$lo" "$hi" r1g $cand; done
  check_pair q2 $w "$lo" "$hi" r1g r3g
  check_pair q3 $w "$lo" "$hi" r1g r3g
done
check_pair q4 - "$LO" "$LO" r1 r3
# Q7 compares the distances at every shared origin; Q8 the paths of each route
P "${VARS[@]}" <<< "WITH r AS ($(body "$Q/q7_r1.sql")), c AS ($(body "$Q/q7_r3.sql"))
  SELECT 'q7,-,r3,' || (SELECT count(*) FROM r) || ',' ||
    (SELECT count(*) FROM r LEFT JOIN c USING (origin)
      WHERE c.dist IS NULL OR NOT (r.dist = c.dist)) || ',' ||
    (SELECT count(*) FROM c LEFT JOIN r USING (origin) WHERE r.origin IS NULL);" \
  >> "$OUT/check.csv"
P <<< "WITH r AS ($(body "$Q/q8_r1.sql")), c AS ($(body "$Q/q8_r3.sql"))
  SELECT 'q8,-,r3,' || (SELECT count(*) FROM r) || ',' ||
    (SELECT count(*) FROM r LEFT JOIN c USING (route_id)
      WHERE c.paths IS NULL OR NOT ST_Equals(r.paths, c.paths)) || ',' ||
    (SELECT count(*) FROM c LEFT JOIN r USING (route_id) WHERE r.route_id IS NULL);" \
  >> "$OUT/check.csv"
# Each update is applied to R1 and to R3 with its origins as rows (whose
# statement carries that of R3) in one transaction, which is rolled back once
# the representations are compared: Q1 over the two civil days from the one
# the update touches, and, for U1, every occurrence of the changed trip
# against its template and every start of its runs against its offset
check_update() { # update day
  local u=$1 d=$2 lo hi cand
  lo=$(P -c "SELECT '$d'::date::timestamp AT TIME ZONE '$TZ';")
  hi=$(P -c "SELECT ('$d'::date + 2)::timestamp AT TIME ZONE '$TZ';")
  {
    echo "BEGIN;"
    body "$U/${u}_r1.sql"; echo ";"
    body "$U/${u}_r3rel.sql"; echo ";"
    for cand in r3 r3rel; do
      echo "WITH r AS ($(body "$Q/q1_r1.sql")), c AS ($(body "$Q/q1_${cand}.sql"))
        SELECT '$u,q1-$d,$cand,' || (SELECT count(*) FROM r) || ',' ||
          (SELECT count(*) FROM (TABLE r EXCEPT TABLE c) x) || ',' ||
          (SELECT count(*) FROM (TABLE c EXCEPT TABLE r) y);"
    done
    if [ "$u" = u1 ]; then
      echo "SELECT 'u1,trip,r3,' || count(*) || ',' ||
          count(*) FILTER (WHERE o.trip <> occurrence(t.trip, t.ref, o.origin)) || ',' ||
          (SELECT count(*) FROM trip_origin x JOIN trip_template y USING (trip_id)
            WHERE x.trip_id = :'tripu' AND x.tstart <> x.origin + y.umin)
        FROM trip_occ o JOIN trip_template t USING (trip_id)
        WHERE o.trip_id = :'tripu';"
    fi
    echo "ROLLBACK;"
  } | PGOPTIONS="${PGOPTIONS:+$PGOPTIONS }-c enable_hashagg=off" \
    P "${VARS[@]}" -v "lo=$lo" -v "hi=$hi" >> "$OUT/check.csv"
}
check_update u1 "$DAY"
check_update u2 "$ADDDATE"
check_update u3 "$DELDATE"
cat "$OUT/check.csv"
if ! awk -F, 'NR > 1 && ($5 != 0 || $6 != 0) { print "MISMATCH " $0; bad = 1 }
    END { exit bad }' "$OUT/check.csv"; then
  echo "a representation answers otherwise than the materialized one"; exit 1
fi
echo "   every representation answers as the materialized one"
fi

echo ">> timing ($RUNS runs)"
echo "query,window,repr,run,ms,planning_ms,rows" > "$OUT/timing.csv"
# One session per query and window: run 0 of each representation warms the
# session and the caches, then RUNS rounds alternate the representations. The
# statements of an update run between BEGIN and ROLLBACK
time_block() { # query window lo hi dir repr...
  local q=$1 w=$2 lo=$3 hi=$4 dir=$5 i r; shift 5
  {
    for i in $(seq 0 "$RUNS"); do
      for r in "$@"; do
        echo "\\echo @@$q,$w,$r,$i"
        if [ "$dir" = "$U" ]; then echo "BEGIN;"; fi
        echo "EXPLAIN (ANALYZE, FORMAT JSON) $(body "$dir/${q}_${r}.sql");"
        if [ "$dir" = "$U" ]; then echo "ROLLBACK;"; fi
      done
    done
  } | P "${VARS[@]}" -v "lo=$lo" -v "hi=$hi" | python3 -I "$KIT/timing_parse.py" \
    >> "$OUT/timing.csv"
}
for w in "${WINDOWS[@]}" "${DAYWINDOWS[@]}"; do
  lo=${WLO[$w]}; hi=${WHI[$w]}
  time_block q1 "$w" "$lo" "$hi" "$Q" r1 r2 r3 r3rel
  time_block q2 "$w" "$lo" "$hi" "$Q" r1 r2 r3 r3rel
  time_block q3 "$w" "$lo" "$hi" "$Q" r1 r3 r3rel
  time_block q1 "$w" "$lo" "$hi" "$Q" r1g r3g r3grel
  time_block q2 "$w" "$lo" "$hi" "$Q" r1g r3g
  time_block q3 "$w" "$lo" "$hi" "$Q" r1g r3g
done
for q in q4 q7 q8; do time_block $q - "$LO" "$LO" "$Q" r1 r3; done
for u in u1 u2 u3; do time_block $u - "$LO" "$LO" "$U" r1 r3 r3rel; done
python3 -I "$KIT/summarize.py" "$OUT"
echo ">> done: $OUT"
