/*****************************************************************************
 *
 * This MobilityDB code is provided under The PostgreSQL License.
 * Copyright (c) 2016-2026, Université libre de Bruxelles and MobilityDB
 * contributors
 *
 * MobilityDB includes portions of PostGIS version 3 source code released
 * under the GNU General Public License (GPLv2 or later).
 * Copyright (c) 2001-2026, PostGIS contributors
 *
 * Permission to use, copy, modify, and distribute this software and its
 * documentation for any purpose, without fee, and without a written
 * agreement is hereby granted, provided that the above copyright notice and
 * this paragraph and the following two paragraphs appear in all copies.
 *
 * IN NO EVENT SHALL UNIVERSITE LIBRE DE BRUXELLES BE LIABLE TO ANY PARTY FOR
 * DIRECT, INDIRECT, SPECIAL, INCIDENTAL, OR CONSEQUENTIAL DAMAGES, INCLUDING
 * LOST PROFITS, ARISING OUT OF THE USE OF THIS SOFTWARE AND ITS DOCUMENTATION,
 * EVEN IF UNIVERSITE LIBRE DE BRUXELLES HAS BEEN ADVISED OF THE POSSIBILITY
 * OF SUCH DAMAGE.
 *
 * UNIVERSITE LIBRE DE BRUXELLES SPECIFICALLY DISCLAIMS ANY WARRANTIES,
 * INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY
 * AND FITNESS FOR A PARTICULAR PURPOSE. THE SOFTWARE PROVIDED HEREUNDER IS ON
 * AN "AS IS" BASIS, AND UNIVERSITE LIBRE DE BRUXELLES HAS NO OBLIGATIONS TO
 * PROVIDE MAINTENANCE, SUPPORT, UPDATES, ENHANCEMENTS, OR MODIFICATIONS.
 *
 *****************************************************************************/

-------------------------------------------------------------------------------
-- Build the representations of a GTFS feed loaded by load_feed.py.
--   R3  trip_template: one template per trip at the origin of its first service
--       day, with the origins of all its service days (tstzset), and the same
--       origins as rows of trip_origin for the index on (origin)
--   R1  trip_occ: one materialized trip per trip and service day
--   R2  reads trip_template with the source calendar at query time (queries)
-- Trajectories run stop to stop through the stops of stop_times, the same for
-- every feed, with or without shapes.txt. The times of a service day are
-- measured from its origin, noon minus 12 hours in the agency time zone.
-------------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

-- Typed tables -----------------------------------------------------------------
-- A date is read by the cast to date, which takes the YYYYMMDD of the GTFS
-- specification and the YYYY-MM-DD some feeds write

DROP TABLE IF EXISTS feed_tz, stops, trips, stop_times, calendar, calendar_dates,
  service_dates, trip_template, trip_origin, trip_occ, trip_key, group_template,
  group_origin CASCADE;

CREATE TABLE feed_tz AS
SELECT agency_timezone AS tz FROM gtfs_agency LIMIT 1;

CREATE TABLE stops AS
SELECT stop_id,
  ST_SetSRID(ST_MakePoint(stop_lon::float, stop_lat::float), 4326) AS stop_geom
FROM gtfs_stops
WHERE NULLIF(stop_lon, '') IS NOT NULL AND NULLIF(stop_lat, '') IS NOT NULL;

CREATE TABLE trips AS
SELECT trip_id, route_id, service_id FROM gtfs_trips;

CREATE TABLE stop_times AS
SELECT trip_id, stop_sequence::int AS stop_sequence, stop_id,
  COALESCE(NULLIF(arrival_time, ''), NULLIF(departure_time, ''))::interval AS arrival
FROM gtfs_stop_times
WHERE COALESCE(NULLIF(arrival_time, ''), NULLIF(departure_time, '')) IS NOT NULL;

CREATE TABLE calendar AS
SELECT service_id, monday::int AS monday, tuesday::int AS tuesday,
  wednesday::int AS wednesday, thursday::int AS thursday, friday::int AS friday,
  saturday::int AS saturday, sunday::int AS sunday,
  start_date::date AS start_date, end_date::date AS end_date
FROM gtfs_calendar;

CREATE TABLE calendar_dates AS
SELECT service_id, date::date AS date,
  exception_type::int AS exception_type
FROM gtfs_calendar_dates;

-- The adapter: the service dates D = (B + A) - X -----------------------------------
-- B the days of the weekly rule within its bounds, A the dates added, X the dates
-- removed; a service defined by calendar_dates.txt alone has B empty.

CREATE TABLE service_dates AS
WITH b AS (
  SELECT c.service_id, setUnion(d::date) AS dates
  FROM calendar c,
    generate_series(c.start_date, c.end_date, interval '1 day') AS d
  WHERE (ARRAY[c.monday, c.tuesday, c.wednesday, c.thursday, c.friday,
    c.saturday, c.sunday])[extract(isodow FROM d)] = 1
  GROUP BY c.service_id ),
a AS (
  SELECT service_id, setUnion(date) AS dates FROM calendar_dates
  WHERE exception_type = 1 GROUP BY service_id ),
x AS (
  SELECT service_id, setUnion(date) AS dates FROM calendar_dates
  WHERE exception_type = 2 GROUP BY service_id ),
ba AS (
  SELECT service_id,
    CASE WHEN b.dates IS NULL THEN a.dates WHEN a.dates IS NULL THEN b.dates
      ELSE b.dates + a.dates END AS dates
  FROM b FULL JOIN a USING (service_id) )
SELECT service_id,
  CASE WHEN x.dates IS NULL THEN ba.dates ELSE ba.dates - x.dates END AS dates
FROM ba LEFT JOIN x USING (service_id);
DELETE FROM service_dates WHERE dates IS NULL;

-- R3: one template per trip ---------------------------------------------------------

CREATE TABLE trip_template AS
WITH sd AS (
  SELECT service_id, dates, origins(dates, (SELECT tz FROM feed_tz)) AS origins
  FROM service_dates ),
pts AS (
  -- One instant per time: of two stops at the same time, the first is kept
  SELECT DISTINCT ON (st.trip_id, st.arrival) st.trip_id, st.arrival, s.stop_geom
  FROM stop_times st JOIN stops s USING (stop_id)
  ORDER BY st.trip_id, st.arrival, st.stop_sequence )
SELECT t.trip_id, t.route_id, t.service_id, sd.dates,
  startValue(sd.origins) AS ref, sd.origins,
  tgeompointSeq(array_agg(tgeompoint(p.stop_geom, startValue(sd.origins) + p.arrival)
    ORDER BY p.arrival)) AS trip
FROM trips t JOIN sd USING (service_id) JOIN pts p USING (trip_id)
GROUP BY t.trip_id, t.route_id, t.service_id, sd.dates, sd.origins;
ALTER TABLE trip_template ADD PRIMARY KEY (trip_id);
-- The offsets of the start and the end of each template from its reference
-- origin: the occurrence at an origin spans [origin + umin, origin + umax].
-- Each offset is a duration: the difference of two timestamptz states the
-- hours beyond a day as a day, and an interval with a day unit added to an
-- origin moves by an hour across a day the clocks change
ALTER TABLE trip_template ADD COLUMN umin interval, ADD COLUMN umax interval;
UPDATE trip_template SET
  umin = make_interval(secs => extract(epoch FROM startTimestamp(trip) - ref)),
  umax = make_interval(secs => extract(epoch FROM endTimestamp(trip) - ref));
-- The update leaves a dead version of every row: the table is rewritten so
-- that its size is that of its rows alone, as the sizes compared require
VACUUM FULL trip_template;
CREATE INDEX trip_template_trip_gist ON trip_template USING gist (trip);

-- The origins as rows, each with the start of its occurrence, origin + umin,
-- under a B-tree: an occurrence meets [lo, hi] when its start lies in
-- [lo - the longest duration of a trip, hi] and its end, start + duration,
-- is at or after lo
CREATE TABLE trip_origin AS
SELECT trip_id, o AS origin, o + umin AS tstart
FROM trip_template, unnest(origins) AS o;
CREATE INDEX trip_origin_tstart ON trip_origin (tstart, trip_id);
-- The origins of one template within a period, for a query that reaches the
-- templates first (Q2 keeps the templates crossing its region): the B-tree
-- led by tstart answers a probe by one template by reading every origin of
-- the period, so a probe per template costs the templates times the period
CREATE INDEX trip_origin_trip_tstart ON trip_origin (trip_id, tstart);

-- R3g: one template per group of trips sharing their stops and the offsets of
-- their stop times from their first departure --------------------------------------
-- A feed publishes one trip per timetable variant, so the same run recurs under
-- many trip identifiers, each with its own departure and service days. The
-- template of a group starts at the fixed reference :'gref'; an origin of the
-- group is the start of one run, the origin of a service day plus the first
-- departure of a trip of the group, an elapsed duration from that origin.

\set gref '2000-01-03 00:00:00+00'

CREATE TABLE trip_key AS
WITH pts AS (
  SELECT DISTINCT ON (st.trip_id, st.arrival) st.trip_id, st.arrival, st.stop_id
  FROM stop_times st JOIN stops s USING (stop_id)
  ORDER BY st.trip_id, st.arrival, st.stop_sequence ),
f AS (
  SELECT trip_id, min(arrival) AS first_arrival FROM pts GROUP BY trip_id )
SELECT p.trip_id, f.first_arrival,
  md5(string_agg(p.stop_id || '@' || (p.arrival - f.first_arrival)::text, ','
    ORDER BY p.arrival)) AS group_id
FROM pts p JOIN f USING (trip_id)
GROUP BY p.trip_id, f.first_arrival;
ALTER TABLE trip_key ADD PRIMARY KEY (trip_id);

CREATE TABLE group_template AS
WITH rep AS (
  SELECT DISTINCT ON (k.group_id) k.group_id, t.trip, t.route_id
  FROM trip_key k JOIN trip_template t USING (trip_id)
  ORDER BY k.group_id, k.trip_id ),
o AS (
  SELECT k.group_id, setUnion(shift(t.origins, k.first_arrival)) AS origins,
    count(*) AS trips
  FROM trip_key k JOIN trip_template t USING (trip_id)
  GROUP BY k.group_id )
SELECT rep.group_id, rep.route_id, o.trips, :'gref'::timestamptz AS ref,
  o.origins, occurrence(rep.trip, startTimestamp(rep.trip), :'gref') AS trip
FROM rep JOIN o USING (group_id);
ALTER TABLE group_template ADD PRIMARY KEY (group_id);
-- The offsets are durations, as those of trip_template are
ALTER TABLE group_template ADD COLUMN umin interval, ADD COLUMN umax interval;
UPDATE group_template SET
  umin = make_interval(secs => extract(epoch FROM startTimestamp(trip) - ref)),
  umax = make_interval(secs => extract(epoch FROM endTimestamp(trip) - ref));
VACUUM FULL group_template;
CREATE INDEX group_template_trip_gist ON group_template USING gist (trip);

CREATE TABLE group_origin AS
SELECT group_id, o AS origin, o + umin AS tstart
FROM group_template, unnest(origins) AS o;
CREATE INDEX group_origin_tstart ON group_origin (tstart, group_id);
-- The origins of one group within a period, as trip_origin_trip_tstart
CREATE INDEX group_origin_group_tstart ON group_origin (group_id, tstart);

-- R1: every occurrence materialized ---------------------------------------------------

CREATE TABLE trip_occ AS
SELECT t.trip_id, t.route_id, o AS origin, occurrence(t.trip, t.ref, o) AS trip
FROM trip_template t, unnest(t.origins) AS o;
ALTER TABLE trip_occ ADD PRIMARY KEY (trip_id, origin);
CREATE INDEX trip_occ_trip_gist ON trip_occ USING gist (trip);

ANALYZE;

-- Sizes ----------------------------------------------------------------------------------

SELECT relname AS relation, pg_total_relation_size(oid) AS bytes,
  (SELECT reltuples::bigint FROM pg_class c2 WHERE c2.oid = c.oid) AS rows
FROM pg_class c
WHERE relname IN ('trip_template', 'trip_origin', 'trip_occ', 'service_dates',
  'trip_key', 'group_template', 'group_origin')
ORDER BY relname;
