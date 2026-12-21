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

"""Load a NeTEx export of the Nordic profile into PostgreSQL staging tables.

Usage: python3 -I netex_load.py <NeTEx directory> <stop register file>
       <work directory>
The connection is the one psql reads from the environment (PGHOST, PGPORT,
PGDATABASE, PGUSER). The NeTEx directory holds the files of one export (shared
data files, whose names start with an underscore, and one file per line); the
stop register is the NeTEx export of the national stop place register, which
locates the quays. Each element read becomes a row of a table netex_<name>
whose columns are text, written as CSV into the work directory and filled by
\\copy, as load_feed.py's #load fills the gtfs_<file> tables through its
#run_psql: the loader maps fields and computes nothing; every date, time and
geometry is computed by netex.sql in the database.

  netex_frame         time zone and authority of the frames
  netex_opday         OperatingDay: its CalendarDate
  netex_period        OperatingPeriod: its first and last OperatingDay or date
  netex_daytype       DayType: its DaysOfWeek
  netex_assignment    DayTypeAssignment: a DayType on an OperatingPeriod, an
                      OperatingDay or a date, available or not
  netex_journey       ServiceJourney: its JourneyPattern, Line and line kind
  netex_journey_day   DatedServiceJourney: a ServiceJourney on an OperatingDay
  netex_journey_type  the DayTypes a ServiceJourney references
  netex_passing       TimetabledPassingTime: order, quay, times and day offsets
  netex_quay          Quay of the register: its centroid
  netex_link          ServiceLink: its end points and the posList of its
                      projection
  netex_pattern_link  ServiceLinkInJourneyPattern: the links of a pattern
"""
import csv
import glob
import os
import subprocess
import sys
import xml.etree.ElementTree as ET

NS = "{http://www.netex.org.uk/netex}"
GML = "{http://www.opengis.net/gml/3.2}"

TABLES = {
    "frame": ["time_zone", "authority_id", "authority_name", "authority_url"],
    "opday": ["opday_id", "calendar_date"],
    "period": ["period_id", "from_opday", "to_opday", "from_date", "to_date"],
    "daytype": ["daytype_id", "days_of_week"],
    "assignment": ["daytype_id", "period_id", "opday_id", "date",
                   "is_available"],
    "journey": ["journey_id", "pattern_id", "line_id", "line_kind"],
    "journey_day": ["journey_id", "opday_id"],
    "journey_type": ["journey_id", "daytype_id"],
    "passing": ["journey_id", "stop_order", "quay_id", "arrival_time",
                "arrival_day_offset", "departure_time", "departure_day_offset"],
    "quay": ["quay_id", "longitude", "latitude"],
    "link": ["link_id", "from_point", "to_point", "pos_list"],
    "pattern_link": ["pattern_id", "link_order", "link_id"],
}


def text(e, path):
    x = e.find(path)
    return None if x is None else x.text


def ref(e, path):
    x = e.find(path)
    return None if x is None else x.get("ref")


def shared(root, rows, quay_of):
    """The rows of a shared data file: calendar, stop assignments, links"""
    for e in root.iter(NS + "OperatingDay"):
        rows["opday"].append([e.get("id"), text(e, NS + "CalendarDate")])
    for e in root.iter(NS + "OperatingPeriod"):
        rows["period"].append([e.get("id"), ref(e, NS + "FromOperatingDayRef"),
                               ref(e, NS + "ToOperatingDayRef"),
                               text(e, NS + "FromDate"),
                               text(e, NS + "ToDate")])
    for e in root.iter(NS + "DayType"):
        rows["daytype"].append([e.get("id"), text(
            e, f"{NS}properties/{NS}PropertyOfDay/{NS}DaysOfWeek")])
    for e in root.iter(NS + "DayTypeAssignment"):
        rows["assignment"].append([ref(e, NS + "DayTypeRef"),
                                   ref(e, NS + "OperatingPeriodRef"),
                                   ref(e, NS + "OperatingDayRef"),
                                   text(e, NS + "Date"),
                                   text(e, NS + "isAvailable")])
    for e in root.iter(NS + "PassengerStopAssignment"):
        quay_of[ref(e, NS + "ScheduledStopPointRef")] = ref(e, NS + "QuayRef")
    for e in root.iter(NS + "ServiceLink"):
        pos = e.find(f"{NS}projections/{NS}LinkSequenceProjection/"
                     f"{GML}LineString/{GML}posList")
        rows["link"].append([e.get("id"), ref(e, NS + "FromPointRef"),
                             ref(e, NS + "ToPointRef"),
                             None if pos is None else " ".join(pos.text.split())])
    tz = text(root, f".//{NS}DefaultLocale/{NS}TimeZone")
    a = root.find(f".//{NS}Authority")
    if tz is not None or a is not None:
        rows["frame"].append([tz, None if a is None else a.get("id"),
                              None if a is None else text(a, NS + "Name"),
                              None if a is None else text(a, NS + "Url")])


def line(root, rows, quay_of):
    """The rows of the file of one line: its journeys and their passing times"""
    kind = {}
    for k in ("Line", "FlexibleLine"):
        for e in root.iter(NS + k):
            kind[e.get("id")] = k
    line_of_route = {e.get("id"): ref(e, NS + "LineRef")
                     for e in root.iter(NS + "Route")}
    stop_of, line_of = {}, {}
    for jp in root.iter(NS + "JourneyPattern"):
        line_of[jp.get("id")] = line_of_route.get(ref(jp, NS + "RouteRef"))
        for sp in jp.iter(NS + "StopPointInJourneyPattern"):
            stop_of[sp.get("id")] = (sp.get("order"),
                                     ref(sp, NS + "ScheduledStopPointRef"))
        for sl in jp.iter(NS + "ServiceLinkInJourneyPattern"):
            rows["pattern_link"].append([jp.get("id"), sl.get("order"),
                                         ref(sl, NS + "ServiceLinkRef")])
    for d in root.iter(NS + "DatedServiceJourney"):
        rows["journey_day"].append([ref(d, NS + "ServiceJourneyRef"),
                                    ref(d, NS + "OperatingDayRef")])
    for sj in root.iter(NS + "ServiceJourney"):
        sid, jp = sj.get("id"), ref(sj, NS + "JourneyPatternRef")
        ln = ref(sj, NS + "LineRef") or line_of.get(jp)
        rows["journey"].append([sid, jp, ln, kind.get(ln)])
        for dt in sj.iter(NS + "DayTypeRef"):
            rows["journey_type"].append([sid, dt.get("ref")])
        for pt in sj.iter(NS + "TimetabledPassingTime"):
            order, ssp = stop_of[ref(pt, NS + "StopPointInJourneyPatternRef")]
            rows["passing"].append([
                sid, order, quay_of.get(ssp),
                text(pt, NS + "ArrivalTime"),
                text(pt, NS + "ArrivalDayOffset"),
                text(pt, NS + "DepartureTime"),
                text(pt, NS + "DepartureDayOffset")])


def quays(register, wanted, rows):
    """The centroid of each quay of the register that is wanted"""
    found = set()
    for _, e in ET.iterparse(register, events=("end",)):
        if e.tag == NS + "Quay":
            qid = e.get("id")
            if qid in wanted and qid not in found:
                loc = f"{NS}Centroid/{NS}Location/"
                lon, lat = text(e, loc + NS + "Longitude"), \
                    text(e, loc + NS + "Latitude")
                if lon is not None:
                    rows["quay"].append([qid, lon, lat])
                    found.add(qid)
            e.clear()
        elif e.tag == NS + "StopPlace":
            e.clear()


def run_psql(sql):
    subprocess.run(["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1", "-c", sql],
                   check=True)


def load(netex, register, work):
    os.makedirs(work, exist_ok=True)
    rows = {name: [] for name in TABLES}
    quay_of = {}
    files = sorted(glob.glob(os.path.join(netex, "*.xml")))
    for f in files:
        if os.path.basename(f).startswith("_"):
            shared(ET.parse(f).getroot(), rows, quay_of)
    for f in files:
        if not os.path.basename(f).startswith("_"):
            line(ET.parse(f).getroot(), rows, quay_of)
    quays(register, {r[2] for r in rows["passing"]}, rows)
    for name, cols in TABLES.items():
        path = os.path.join(work, f"netex_{name}.csv")
        with open(path, "w", newline="", encoding="utf-8") as f:
            w = csv.writer(f, lineterminator="\n")
            w.writerow(cols)
            w.writerows(rows[name])
        coldefs = ", ".join(f"{c} text" for c in cols)
        run_psql(f"DROP TABLE IF EXISTS netex_{name}; "
                 f"CREATE TABLE netex_{name} ({coldefs});")
        run_psql(f"\\copy netex_{name} FROM '{path}' "
                 "WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')")
        print(f"netex_{name}: {len(rows[name])} rows")


if __name__ == "__main__":
    load(os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2]),
         os.path.abspath(sys.argv[3]))
