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

# Compare the occurrences that the NeTEx and the GTFS exports of the same
# timetable produce.
# Usage: compare_netex.sh <GTFS feed directory> <NeTEx directory>
#        <stop register file> <output directory>
# The database is the one psql reads from the environment. The GTFS feed is
# loaded (load_feed.py) and built stop to stop (build.sql, shapes = 0) in the
# schema gtfs; the NeTEx export is loaded (netex_load.py) and built
# (netex.sql) in the schema netex. A journey of the NeTEx export is the trip
# of the GTFS feed with the same identifier, and its occurrences, each a
# trajectory, are compared as run.sh's #check_pair compares two
# representations: the rows of one side absent from the other, both ways, by
# sorting. The origins are not compared: a GTFS origin is the noon minus 12
# hours of a service day, a NeTEx origin the instant of the first passing time
# of a run. compare.csv gives, for each side, its trips, templates and
# occurrences, and the occurrences absent from the other side; only_gtfs.csv
# and only_netex.csv list those, the runs of a day whose length is not 24
# hours first. P is run.sh's #P.
set -euo pipefail
KIT="$(cd "$(dirname "$0")" && pwd)"
FEED="$1"; NETEX="$2"; REGISTER="$3"; OUT="$4"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
P() { psql -X -q -t -A -v ON_ERROR_STOP=1 "$@"; }
BASE="${PGOPTIONS:-}"
for side in gtfs netex; do
  echo ">> $side: load and build"
  P -c "DROP SCHEMA IF EXISTS $side CASCADE; CREATE SCHEMA $side;"
  export PGOPTIONS="${BASE:+$BASE }-c search_path=$side,public"
  if [ "$side" = gtfs ]; then
    python3 -I "$KIT/load_feed.py" "$FEED" > "$OUT/load_gtfs.log" 2>&1
    psql -X -v ON_ERROR_STOP=1 -v shapes=0 -f "$KIT/build.sql" \
      > "$OUT/build_gtfs.log" 2>&1
  else
    python3 -I "$KIT/netex_load.py" "$NETEX" "$REGISTER" "$OUT/netex-csv" \
      > "$OUT/load_netex.log" 2>&1
    psql -X -v ON_ERROR_STOP=1 -f "$KIT/netex.sql" > "$OUT/build_netex.log" 2>&1
  fi
done
# The differences are taken by sorting, as #check_pair takes them; a run is
# dated in the time zone of the feed by the start of its trajectory
TZ=$(P -c "SELECT tz FROM gtfs.feed_tz")
export PGOPTIONS="${BASE:+$BASE }-c enable_hashagg=off -c timezone=$TZ"
for pair in "gtfs netex" "netex gtfs"; do
  set -- $pair
  P -c "\copy (
    WITH d AS (
      SELECT trip_id, trip FROM $1.trip_occ
      EXCEPT SELECT trip_id, trip FROM $2.trip_occ ),
    s AS (
      SELECT trip_id, timeSpan(trip) AS period,
        date(startTimestamp(trip)) AS day FROM d )
    SELECT trip_id, period, day,
      extract(epoch FROM (day + 1)::timestamptz - day::timestamptz) <> 86400
        AS change_day
    FROM s ORDER BY change_day DESC, period, trip_id)
    TO '$OUT/only_$1.csv' WITH (FORMAT csv, HEADER true)"
done
{
  echo "side,trips,templates,occurrences,change_runs_clock,change_runs_durations,absent_from_other"
  for side in gtfs netex; do
    if [ "$side" = netex ]; then
      CH=$(P -c "SELECT count(*) FILTER (WHERE clock) || ',' ||
        count(*) FILTER (WHERE NOT clock) FROM netex.change_runs")
    else
      CH=-,-
    fi
    echo "$side,$(P -c "SELECT count(*) FROM $side.trips"),$(P -c \
      "SELECT count(*) FROM $side.trip_template"),$(P -c \
      "SELECT count(*) FROM $side.trip_occ"),$CH,$(($(wc -l < "$OUT/only_$side.csv") - 1))"
  done
} > "$OUT/compare.csv"
cat "$OUT/compare.csv"
# The path of each journey, the projections of the links of its pattern,
# against the shape of the trip of the GTFS feed: the journeys with both, those
# whose two lines are equal, and the largest Hausdorff distance between them,
# in metres in ETRS89 / UTM zone 33N (EPSG 25833), the projection of Norway
P -c "\copy (
  WITH s AS (
    SELECT shape_id, ST_MakeLine(ST_SetSRID(ST_MakePoint(shape_pt_lon::float,
      shape_pt_lat::float), 4326) ORDER BY shape_pt_sequence::int) AS shape
    FROM gtfs.gtfs_shapes GROUP BY shape_id ),
  j AS (
    SELECT t.trip_id, p.path, s.shape
    FROM netex.trips t JOIN netex.pattern_path p USING (pattern_id)
      JOIN gtfs.trips g USING (trip_id) JOIN s USING (shape_id) ),
  g AS (
    SELECT DISTINCT path, shape FROM j )
  SELECT (SELECT count(*) FROM netex.trips) AS journeys,
    (SELECT count(*) FROM j) AS with_path_and_shape,
    (SELECT count(*) FROM j WHERE ST_Equals(path, shape)) AS equal,
    (SELECT count(*) FROM g) AS distinct_pairs,
    (SELECT round(max(ST_HausdorffDistance(ST_Transform(path, 25833),
      ST_Transform(shape, 25833)))::numeric, 3) FROM g) AS max_hausdorff_m )
  TO '$OUT/paths.csv' WITH (FORMAT csv, HEADER true)"
cat "$OUT/paths.csv"
