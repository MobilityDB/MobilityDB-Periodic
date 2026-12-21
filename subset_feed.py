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

"""Restrict a GTFS feed to the routes of one agency.

Usage: python3 -I subset_feed.py <feed directory> <agency_id> <output directory>
Writes to the output directory the files that load_feed.py loads, restricted
to the agency: the agency, its routes, their trips, the stop times of those
trips, the stops they visit with their parent stations, the calendar and
calendar dates of their services and their shapes. Rows keep the columns and
the order of the source file. Each file is read as load_feed.py's #load reads
it (csv, encoding utf-8-sig).
"""
import csv
import os
import sys


def restrict(feed, out, name, column, values, keep=()):
    """Write the rows of a file whose column holds one of the values, read
    row by row as #load reads the file (csv, encoding utf-8-sig); return the
    columns `keep` of the rows written"""
    path = os.path.join(feed, name + ".txt")
    if not os.path.exists(path):
        return []
    kept = []
    with open(path, newline="", encoding="utf-8-sig") as src, \
            open(os.path.join(out, name + ".txt"), "w", newline="",
                 encoding="utf-8") as dst:
        reader = csv.reader(src)
        writer = csv.writer(dst, lineterminator="\n")
        header = next(reader)
        writer.writerow(header)
        i = header.index(column)
        cols = [(c, header.index(c)) for c in keep if c in header]
        for row in reader:
            if row[i] in values:
                writer.writerow(row)
                if cols:
                    kept.append({c: row[j] for c, j in cols})
    return kept


def parents_of(feed, stop_ids):
    """The parent stations of the stops, read as #load reads the file"""
    path = os.path.join(feed, "stops.txt")
    with open(path, newline="", encoding="utf-8-sig") as f:
        reader = csv.reader(f)
        header = next(reader)
        if "parent_station" not in header:
            return set()
        i, p = header.index("stop_id"), header.index("parent_station")
        return {row[p] for row in reader if row[i] in stop_ids and row[p]}


def subset(feed, agency, out):
    os.makedirs(out, exist_ok=True)
    restrict(feed, out, "agency", "agency_id", {agency})
    routes = restrict(feed, out, "routes", "agency_id", {agency}, ["route_id"])
    trips = restrict(feed, out, "trips", "route_id",
                     {r["route_id"] for r in routes},
                     ["trip_id", "service_id", "shape_id"])
    stop_times = restrict(feed, out, "stop_times", "trip_id",
                          {t["trip_id"] for t in trips}, ["stop_id"])
    services = {t["service_id"] for t in trips}
    restrict(feed, out, "calendar", "service_id", services)
    restrict(feed, out, "calendar_dates", "service_id", services)
    restrict(feed, out, "shapes", "shape_id",
             {t["shape_id"] for t in trips if t.get("shape_id")})
    stop_ids = {s["stop_id"] for s in stop_times}
    restrict(feed, out, "stops", "stop_id",
             stop_ids | parents_of(feed, stop_ids))
    print(f"{agency}: {len(routes)} routes, {len(trips)} trips, "
          f"{len(stop_times)} stop times, {len(services)} services")


if __name__ == "__main__":
    subset(sys.argv[1], sys.argv[2], sys.argv[3])
