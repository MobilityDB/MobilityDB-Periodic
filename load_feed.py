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

"""Load a GTFS feed into PostgreSQL staging tables, whatever columns it carries.

Usage: python3 -I load_feed.py <feed directory>
The connection is the one psql reads from the environment (PGHOST, PGPORT,
PGDATABASE, PGUSER). Each GTFS file present becomes a table gtfs_<file> whose
text columns are named by the file's header line, filled by \\copy; a file
that is absent becomes an empty table with the columns the specification
requires, so that build.sql reads every feed the same way.

Built as the \\copy statements of the MobilityDB workshop's load_gtfs.sql
(data/gtfs_data.zip), whose column lists are written for the feed of
Brussels, with the column list read from the header of each file instead.
"""
import csv
import os
import subprocess
import sys

REQUIRED = {
    "agency": ["agency_id", "agency_name", "agency_url", "agency_timezone"],
    "stops": ["stop_id", "stop_name", "stop_lat", "stop_lon"],
    "routes": ["route_id", "route_short_name", "route_type"],
    "trips": ["route_id", "service_id", "trip_id"],
    "stop_times": ["trip_id", "arrival_time", "departure_time", "stop_id",
                   "stop_sequence"],
    "calendar": ["service_id", "monday", "tuesday", "wednesday", "thursday",
                 "friday", "saturday", "sunday", "start_date", "end_date"],
    "calendar_dates": ["service_id", "date", "exception_type"],
    "shapes": ["shape_id", "shape_pt_lat", "shape_pt_lon", "shape_pt_sequence"],
}

# Columns the specification makes optional and the build reads when the shapes
# are followed (SHAPES=1): added empty to a table whose file lacks them
OPTIONAL = {
    "trips": ["shape_id"],
    "stop_times": ["shape_dist_traveled"],
    "shapes": ["shape_dist_traveled"],
}


def run_psql(sql):
    subprocess.run(["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1", "-c", sql],
                   check=True)


def load(feed):
    for name, required in REQUIRED.items():
        path = os.path.join(feed, name + ".txt")
        if os.path.exists(path):
            with open(path, newline="", encoding="utf-8-sig") as f:
                cols = [c.strip() for c in next(csv.reader(f))]
        else:
            cols = required
        missing = [c for c in required if c not in cols]
        if missing and os.path.exists(path):
            raise SystemExit(f"{name}.txt lacks the columns {missing}")
        coldefs = ", ".join(f'"{c}" text' for c in cols)
        run_psql(f"DROP TABLE IF EXISTS gtfs_{name}; "
                 f"CREATE TABLE gtfs_{name} ({coldefs});")
        if os.path.exists(path):
            collist = ", ".join(f'"{c}"' for c in cols)
            run_psql(f"\\copy gtfs_{name} ({collist}) FROM '{path}' "
                     "WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')")
            print(f"loaded {name}.txt")
        else:
            print(f"{name}.txt absent: empty table")
        for col in OPTIONAL.get(name, []):
            if col not in cols:
                run_psql(f'ALTER TABLE gtfs_{name} ADD COLUMN "{col}" text')


if __name__ == "__main__":
    load(os.path.abspath(sys.argv[1]))
