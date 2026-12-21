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

# Compare the occurrences that two feeds of the same schedule produce.
# Usage: compare_feeds.sh <feed directory A> <feed directory B> <output directory>
# The database is the one psql reads from the environment. Each feed is loaded
# (load_feed.py) and built stop to stop (build.sql, shapes = 0) in its own
# schema, feed_a and feed_b; then the occurrences of R1, trip_occ, are
# compared as run.sh's #check_pair compares two representations: the rows of
# one side absent from the other, both ways, by sorting. compare.csv gives,
# for each side, its trips, templates and occurrences and the occurrences
# absent from the other side; only_a.csv and only_b.csv list those, the days
# whose length is not 24 hours first. P is run.sh's #P.
set -euo pipefail
KIT="$(cd "$(dirname "$0")" && pwd)"
FEEDA="$1"; FEEDB="$2"; OUT="$3"
mkdir -p "$OUT"
P() { psql -X -q -t -A -v ON_ERROR_STOP=1 "$@"; }
BASE="${PGOPTIONS:-}"
for side in a b; do
  if [ "$side" = a ]; then FEED=$FEEDA; else FEED=$FEEDB; fi
  echo ">> feed_$side: load and build $FEED"
  P -c "DROP SCHEMA IF EXISTS feed_$side CASCADE; CREATE SCHEMA feed_$side;"
  export PGOPTIONS="${BASE:+$BASE }-c search_path=feed_$side,public"
  python3 -I "$KIT/load_feed.py" "$FEED" > "$OUT/load_$side.log" 2>&1
  psql -X -v ON_ERROR_STOP=1 -v shapes=0 -f "$KIT/build.sql" \
    > "$OUT/build_$side.log" 2>&1
done
# The differences are taken by sorting, as #check_pair takes them
export PGOPTIONS="${BASE:+$BASE }-c enable_hashagg=off"
for pair in "a b" "b a"; do
  set -- $pair
  P -c "\copy (
    WITH d AS (
      SELECT trip_id, origin, trip FROM feed_$1.trip_occ
      EXCEPT SELECT trip_id, origin, trip FROM feed_$2.trip_occ )
    SELECT trip_id, origin, timeSpan(trip) AS period,
      extract(epoch FROM (date(origin) + 1)::timestamptz - date(origin)::timestamptz)
        <> 86400 AS change_day
    FROM d ORDER BY change_day DESC, origin, trip_id)
    TO '$OUT/only_$1.csv' WITH (FORMAT csv, HEADER true)"
done
{
  echo "side,trips,templates,occurrences,absent_from_other"
  for side in a b; do
    echo "$side,$(P -c "SELECT count(*) FROM feed_$side.trips"),$(P -c \
      "SELECT count(*) FROM feed_$side.trip_template"),$(P -c \
      "SELECT count(*) FROM feed_$side.trip_occ"),$(($(wc -l < "$OUT/only_$side.csv") - 1))"
  done
} > "$OUT/compare.csv"
cat "$OUT/compare.csv"
