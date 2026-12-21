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

"""Write the GTFS files that load_feed.py loads from a NeTEx export.

Usage: python3 -I netex_to_gtfs.py <NeTEx directory> <stop register file>
       <output directory>
The NeTEx directory holds the files of one export of the Nordic profile (a
shared data file and one file per line); the stop register is the NeTEx
export of the national stop place register, which locates the quays. The
fields are mapped, no date is computed: each ServiceJourney is a trip and its
own service, the dates of the service are the CalendarDate of the
OperatingDays of its DatedServiceJourneys and of the DayTypes it references,
written to calendar_dates.txt; a journey of a FlexibleLine, served on demand,
is left out, as GTFS states no trip for it; a passing time with a day offset is written
past 24:00, as GTFS states a time after midnight of the service day. The
files are those of subset_feed.py, read by load_feed.py's #load.
"""
import csv
import glob
import os
import sys
import xml.etree.ElementTree as ET

NS = "{http://www.netex.org.uk/netex}"


def text(e, path):
    x = e.find(path)
    return None if x is None else x.text


def ref(e, path):
    x = e.find(path)
    return None if x is None else x.get("ref")


def gtfs_time(t, offset):
    h, m, s = t.split(":")
    return f"{int(h) + 24 * int(offset or 0):02d}:{m}:{s}"


def quays(register, wanted):
    """The longitude and latitude of each quay of the register that is wanted"""
    found = {}
    for _, e in ET.iterparse(register, events=("end",)):
        if e.tag == NS + "Quay":
            qid = e.get("id")
            if qid in wanted and qid not in found:
                lon = text(e, f"{NS}Centroid/{NS}Location/{NS}Longitude")
                lat = text(e, f"{NS}Centroid/{NS}Location/{NS}Latitude")
                if lon is not None:
                    found[qid] = (lon, lat)
            e.clear()
        elif e.tag == NS + "StopPlace":
            e.clear()
    return found


def write(out, name, header, rows):
    with open(os.path.join(out, name + ".txt"), "w", newline="",
              encoding="utf-8") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(header)
        w.writerows(rows)


def convert(netex, register, out):
    os.makedirs(out, exist_ok=True)
    files = sorted(glob.glob(os.path.join(netex, "*.xml")))
    shared = [f for f in files if os.path.basename(f).startswith("_")]
    lines = [f for f in files if f not in shared]
    # Shared data: operating days, the quay of each scheduled stop point, the
    # authority and the time zone of the frames
    opday, quay_of, tz, authority = {}, {}, None, None
    daytype_days = {}
    for f in shared:
        root = ET.parse(f).getroot()
        for e in root.iter(NS + "OperatingDay"):
            opday[e.get("id")] = text(e, NS + "CalendarDate")
        for e in root.iter(NS + "PassengerStopAssignment"):
            quay_of[ref(e, NS + "ScheduledStopPointRef")] = ref(e, NS + "QuayRef")
        for e in root.iter(NS + "DayTypeAssignment"):
            dt, od = ref(e, NS + "DayTypeRef"), ref(e, NS + "OperatingDayRef")
            if text(e, NS + "isAvailable") != "false" and od:
                daytype_days.setdefault(dt, set()).add(od)
        tz = tz or text(root, f".//{NS}DefaultLocale/{NS}TimeZone")
        a = root.find(f".//{NS}Authority")
        if a is not None and authority is None:
            authority = (a.get("id"), text(a, NS + "Name"), text(a, NS + "Url"))
    routes, trips, stop_times, dates = [], [], [], []
    for f in lines:
        root = ET.parse(f).getroot()
        line_of_route = {e.get("id"): ref(e, NS + "LineRef")
                         for e in root.iter(NS + "Route")}
        for e in root.iter(NS + "Line"):
            routes.append([authority[0] if authority else "", e.get("id"),
                           text(e, NS + "PublicCode") or "",
                           text(e, NS + "Name") or "",
                           text(e, NS + "TransportMode") or ""])
        stop_of, route_of = {}, {}
        for jp in root.iter(NS + "JourneyPattern"):
            route_of[jp.get("id")] = line_of_route.get(ref(jp, NS + "RouteRef"))
            for sp in jp.iter(NS + "StopPointInJourneyPattern"):
                stop_of[sp.get("id")] = (sp.get("order"),
                                         ref(sp, NS + "ScheduledStopPointRef"))
        days = {}
        for d in root.iter(NS + "DatedServiceJourney"):
            days.setdefault(ref(d, NS + "ServiceJourneyRef"), set()).add(
                ref(d, NS + "OperatingDayRef"))
        lines_fixed = {e.get("id") for e in root.iter(NS + "Line")}
        for sj in root.iter(NS + "ServiceJourney"):
            sid, jp = sj.get("id"), ref(sj, NS + "JourneyPatternRef")
            # A journey of a FlexibleLine is served on demand within time
            # windows, with no timetabled stop: GTFS states no trip for it
            if route_of.get(jp) not in lines_fixed:
                continue
            trips.append([route_of.get(jp), sid, sid, jp])
            ods = set(days.get(sid, ()))
            for dt in sj.iter(NS + "DayTypeRef"):
                ods |= daytype_days.get(dt.get("ref"), set())
            for od in sorted(ods):
                dates.append([sid, opday[od].replace("-", ""), "1"])
            for pt in sj.iter(NS + "TimetabledPassingTime"):
                order, ssp = stop_of[ref(pt, NS + "StopPointInJourneyPatternRef")]
                dep = text(pt, NS + "DepartureTime")
                arr = text(pt, NS + "ArrivalTime")
                arr_t = gtfs_time(arr, text(pt, NS + "ArrivalDayOffset")) \
                    if arr else gtfs_time(dep, text(pt, NS + "DepartureDayOffset"))
                dep_t = gtfs_time(dep, text(pt, NS + "DepartureDayOffset")) \
                    if dep else arr_t
                stop_times.append([sid, quay_of[ssp], arr_t, dep_t, order])
    located = quays(register, {s[1] for s in stop_times})
    write(out, "agency", ["agency_id", "agency_name", "agency_url",
                          "agency_timezone"],
          [[authority[0], authority[1], authority[2] or "", tz]])
    write(out, "stops", ["stop_id", "stop_name", "stop_lat", "stop_lon"],
          [[q, "", lat, lon] for q, (lon, lat) in sorted(located.items())])
    write(out, "routes", ["agency_id", "route_id", "route_short_name",
                          "route_long_name", "route_type"], routes)
    write(out, "trips", ["route_id", "trip_id", "service_id", "shape_id"],
          trips)
    write(out, "stop_times", ["trip_id", "stop_id", "arrival_time",
                              "departure_time", "stop_sequence"], stop_times)
    write(out, "calendar_dates", ["service_id", "date", "exception_type"],
          dates)
    print(f"{len(routes)} lines, {len(trips)} journeys, {len(stop_times)} "
          f"passing times, {len(dates)} dated journeys, {len(located)} quays")


if __name__ == "__main__":
    convert(sys.argv[1], sys.argv[2], sys.argv[3])
