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
-- Build the templates and the occurrences of a NeTEx export loaded by
-- netex_load.py, as build.sql builds those of a GTFS feed (R3 trip_template,
-- R1 trip_occ), stop to stop.
-- A NeTEx timetable states its passing times in clock times of the time zone
-- of its frames, with a day offset for a time after midnight of the operating
-- day. The service dates of a journey are its DatedServiceJourneys and the
-- dates of its DayTypes: the days of the week of each DayType within its
-- OperatingPeriods (weekdays), with the OperatingDays and dates assigned to it
-- added, and those assigned as not available removed. The origin of a run is
-- the instant at which the clock reads its first passing time on its date,
-- origins(dates, zone, interval); its template measures every passing time as
-- the elapsed duration from the first one. A run during which the clock of
-- the zone changes is a template of its own, whose instants are the instants
-- at which the clock reads each passing time on that date, when the clock
-- reads them all; a run with a passing time that the clock skips keeps its
-- durations. The path of a journey pattern is the projections of its links.
-------------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DROP TABLE IF EXISTS feed_tz, stops, trips, stop_times, daytype_dates,
  service_dates, trip_points, trip_bounds, change_runs, pattern_path,
  trip_template, trip_occ CASCADE;

CREATE TABLE feed_tz AS
SELECT time_zone AS tz FROM netex_frame WHERE time_zone IS NOT NULL LIMIT 1;

CREATE TABLE stops AS
SELECT quay_id AS stop_id,
  ST_SetSRID(ST_MakePoint(longitude::float, latitude::float), 4326) AS stop_geom
FROM netex_quay;

-- A journey of a FlexibleLine is served on demand within time windows, with
-- no timetabled stop, as GTFS states no trip for it
CREATE TABLE trips AS
SELECT journey_id AS trip_id, line_id AS route_id, pattern_id
FROM netex_journey WHERE line_kind = 'Line';
ALTER TABLE trips ADD PRIMARY KEY (trip_id);

-- A passing time is a time of day and a day offset: the interval from the
-- midnight of the operating day, past 24:00 after midnight. The arrival is
-- taken, the departure where the stop states no arrival, as build.sql takes
-- the arrival_time of a stop time
CREATE TABLE stop_times AS
SELECT p.journey_id AS trip_id, p.stop_order::int AS stop_sequence,
  p.quay_id AS stop_id,
  CASE WHEN p.arrival_time IS NOT NULL
    THEN p.arrival_time::interval +
      make_interval(days => COALESCE(p.arrival_day_offset, '0')::int)
    ELSE p.departure_time::interval +
      make_interval(days => COALESCE(p.departure_day_offset, '0')::int)
  END AS arrival
FROM netex_passing p JOIN trips t ON t.trip_id = p.journey_id
WHERE COALESCE(p.arrival_time, p.departure_time) IS NOT NULL;

-- The service dates ----------------------------------------------------------------

-- The days of the week of a DayType as the mask of weekdays: bit 0 for Monday
-- to bit 6 for Sunday, with the groups of the NeTEx enumeration
CREATE TEMP TABLE daytype_mask AS
SELECT daytype_id, sum(DISTINCT CASE d
    WHEN 'Monday' THEN 1 WHEN 'Tuesday' THEN 2 WHEN 'Wednesday' THEN 4
    WHEN 'Thursday' THEN 8 WHEN 'Friday' THEN 16 WHEN 'Saturday' THEN 32
    WHEN 'Sunday' THEN 64 WHEN 'Weekdays' THEN 31 WHEN 'Weekend' THEN 96
    WHEN 'Everyday' THEN 127 END)::int AS mask
FROM netex_daytype, unnest(string_to_array(days_of_week, ' ')) AS d
GROUP BY daytype_id;

-- The dates of an assignment: the days of its DayType within its period, or
-- its OperatingDay, or its date
CREATE TEMP TABLE assignment_dates AS
SELECT a.daytype_id, COALESCE(a.is_available, 'true') <> 'false' AS available,
  CASE WHEN a.period_id IS NOT NULL THEN
    weekdays(span(COALESCE(f.calendar_date, p.from_date)::date,
      COALESCE(l.calendar_date, p.to_date)::date, true, true),
      COALESCE(m.mask, 127))
  ELSE set(COALESCE(o.calendar_date, a.date)::date) END AS dates
FROM netex_assignment a
  LEFT JOIN netex_period p ON p.period_id = a.period_id
  LEFT JOIN netex_opday f ON f.opday_id = p.from_opday
  LEFT JOIN netex_opday l ON l.opday_id = p.to_opday
  LEFT JOIN netex_opday o ON o.opday_id = a.opday_id
  LEFT JOIN daytype_mask m ON m.daytype_id = a.daytype_id;

-- The dates of a DayType: those of its available assignments minus those of
-- the assignments that are not available
CREATE TABLE daytype_dates AS
WITH a AS (
  SELECT daytype_id, setUnion(dates) AS dates FROM assignment_dates
  WHERE available AND dates IS NOT NULL GROUP BY daytype_id ),
x AS (
  SELECT daytype_id, setUnion(dates) AS dates FROM assignment_dates
  WHERE NOT available AND dates IS NOT NULL GROUP BY daytype_id )
SELECT daytype_id,
  CASE WHEN x.dates IS NULL THEN a.dates ELSE a.dates - x.dates END AS dates
FROM a LEFT JOIN x USING (daytype_id);

-- The dates of a journey: its DatedServiceJourneys and its DayTypes
CREATE TABLE service_dates AS
WITH d AS (
  SELECT j.journey_id AS trip_id, set(o.calendar_date::date) AS dates
  FROM netex_journey_day j JOIN netex_opday o USING (opday_id)
  UNION ALL
  SELECT j.journey_id, t.dates
  FROM netex_journey_type j JOIN daytype_dates t USING (daytype_id)
  WHERE t.dates IS NOT NULL )
SELECT trip_id, setUnion(dates) AS dates
FROM d JOIN trips USING (trip_id) GROUP BY trip_id;
ALTER TABLE service_dates ADD PRIMARY KEY (trip_id);

-- The paths ---------------------------------------------------------------------------

-- The path of a journey pattern: the projections of its ServiceLinks in the
-- order of the pattern, each a posList of latitude and longitude pairs, joined
-- end to start
CREATE TABLE pattern_path AS
WITH l AS (
  SELECT link_id, ST_FlipCoordinates(ST_SetSRID(ST_GeomFromText(
    'LINESTRING(' || rtrim(regexp_replace(pos_list,
      '(\S+) (\S+)( |$)', '\1 \2,', 'g'), ',') || ')'), 4326)) AS geom
  FROM netex_link WHERE pos_list IS NOT NULL )
SELECT pl.pattern_id,
  ST_RemoveRepeatedPoints(ST_MakeLine(l.geom ORDER BY pl.link_order::int))
    AS path,
  count(*) AS links
FROM netex_pattern_link pl JOIN l USING (link_id)
GROUP BY pl.pattern_id;
ALTER TABLE pattern_path ADD PRIMARY KEY (pattern_id);

-- R3: one template per journey -------------------------------------------------------

-- One instant per time: of two stops at the same time, the first is kept
CREATE TABLE trip_points AS
SELECT DISTINCT ON (st.trip_id, st.arrival) st.trip_id, st.arrival, s.stop_geom
FROM stop_times st JOIN stops s USING (stop_id)
ORDER BY st.trip_id, st.arrival, st.stop_sequence;

-- The origins of the runs at the first passing time, and the origins of the
-- runs during which the clock changes: those whose last passing time is not
-- read at the elapsed duration from the first one
CREATE TABLE trip_bounds AS
WITH b AS (
  SELECT trip_id, min(arrival) AS first_time, max(arrival) AS last_time
  FROM trip_points GROUP BY trip_id ),
o AS (
  SELECT b.trip_id, sd.dates, b.first_time,
    make_interval(secs => extract(epoch FROM b.last_time - b.first_time))
      AS elapsed,
    origins(sd.dates, (SELECT tz FROM feed_tz), b.first_time) AS origins,
    origins(sd.dates, (SELECT tz FROM feed_tz), b.last_time) AS ends
  FROM b JOIN service_dates sd USING (trip_id) )
SELECT trip_id, dates, first_time, origins,
  shift(shift(origins, elapsed) - ends, -elapsed) AS changes
FROM o;
ALTER TABLE trip_bounds ADD PRIMARY KEY (trip_id);

-- A run during which the clock changes keeps its clock times when the clock
-- reads every passing time of the run on its date: it is a template of its
-- own. A run with a passing time that the clock skips on its date has no
-- clock time to keep there, and keeps the durations of its passing times from
-- its origin, as every run with no change of the clock does
CREATE TABLE change_runs AS
WITH c AS (
  SELECT b.trip_id, d, b.first_time,
    startValue(origins(set(d), (SELECT tz FROM feed_tz), b.first_time)) AS origin
  FROM trip_bounds b, unnest(b.dates) AS d
  WHERE b.changes IS NOT NULL )
SELECT c.trip_id, c.d, c.origin,
  bool_and((startValue(origins(set(c.d), (SELECT tz FROM feed_tz), p.arrival))
    AT TIME ZONE (SELECT tz FROM feed_tz)) = c.d + p.arrival) AS clock
FROM c JOIN trip_bounds b USING (trip_id) JOIN trip_points p USING (trip_id)
WHERE b.changes @> c.origin
GROUP BY c.trip_id, c.d, c.origin;
ALTER TABLE change_runs ADD PRIMARY KEY (trip_id, d);

-- The template of a journey on the origins of its runs that keep their
-- durations, its instants the elapsed durations from the first passing time
CREATE TABLE trip_template AS
WITH k AS (
  SELECT trip_id, setUnion(origin) AS origins FROM change_runs WHERE clock
  GROUP BY trip_id ),
b AS (
  SELECT t.trip_id, t.dates, t.first_time,
    CASE WHEN k.origins IS NULL THEN t.origins ELSE t.origins - k.origins END
      AS origins
  FROM trip_bounds t LEFT JOIN k USING (trip_id) )
SELECT t.trip_id, t.route_id, b.dates, startValue(b.origins) AS ref, b.origins,
  tgeompointSeq(array_agg(tgeompoint(p.stop_geom, startValue(b.origins) +
    make_interval(secs => extract(epoch FROM p.arrival - b.first_time)))
    ORDER BY p.arrival)) AS trip
FROM trips t JOIN b USING (trip_id) JOIN trip_points p USING (trip_id)
WHERE b.origins IS NOT NULL
GROUP BY t.trip_id, t.route_id, b.dates, b.origins;
ALTER TABLE trip_template ADD PRIMARY KEY (trip_id);

-- R1: every occurrence materialized; a run during which the clock changes
-- that keeps its clock times is its own template, read on its date
CREATE TABLE trip_occ AS
SELECT t.trip_id, t.route_id, o AS origin, occurrence(t.trip, t.ref, o) AS trip
FROM trip_template t, unnest(t.origins) AS o;
INSERT INTO trip_occ
SELECT c.trip_id, t.route_id, c.origin,
  tgeompointSeq(array_agg(tgeompoint(p.stop_geom,
    startValue(origins(set(c.d), (SELECT tz FROM feed_tz), p.arrival)))
    ORDER BY p.arrival))
FROM change_runs c JOIN trips t USING (trip_id) JOIN trip_points p USING (trip_id)
WHERE c.clock
GROUP BY c.trip_id, t.route_id, c.d, c.origin;
ALTER TABLE trip_occ ADD PRIMARY KEY (trip_id, origin);

ANALYZE;

SELECT 'journeys' AS relation, count(*) AS n FROM trips
UNION ALL SELECT 'templates', count(*) FROM trip_template
UNION ALL SELECT 'occurrences', count(*) FROM trip_occ
UNION ALL SELECT 'clock change runs keeping their clock times', count(*)
  FROM change_runs WHERE clock
UNION ALL SELECT 'clock change runs keeping their durations', count(*)
  FROM change_runs WHERE NOT clock;
