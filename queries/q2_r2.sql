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

-- Q2, R2: the trips crossing the region :region during the period [:lo, :hi],
-- from the templates and the source calendar resolved at query time, as in Q1;
-- the templates crossing the region are kept once, and only the occurrences of
-- the period are built, restricted to it and tested. The origins of the
-- services are resolved once per query (MATERIALIZED): inlined, their
-- aggregate is rescanned by the join with the templates, where setUnion
-- answers "Unknown compare function for type: unknown"
WITH days AS (
  SELECT d::date AS d
  FROM generate_series(:'lo'::date - 2, :'hi'::date + 1, interval '1 day') AS d ),
dates AS (
  SELECT c.service_id, days.d
  FROM calendar c JOIN days ON days.d BETWEEN c.start_date AND c.end_date
  WHERE (ARRAY[c.monday, c.tuesday, c.wednesday, c.thursday, c.friday,
    c.saturday, c.sunday])[extract(isodow FROM days.d)] = 1
  UNION
  SELECT service_id, date FROM calendar_dates JOIN days ON date = days.d
  WHERE exception_type = 1
  EXCEPT
  SELECT service_id, date FROM calendar_dates JOIN days ON date = days.d
  WHERE exception_type = 2 ),
svc AS MATERIALIZED (
  SELECT service_id, origins(setUnion(d), (SELECT tz FROM feed_tz)) AS origins
  FROM dates GROUP BY service_id )
SELECT t.trip_id, o.origin
FROM trip_template t JOIN svc USING (service_id),
  occurrences(t.trip, t.ref, svc.origins,
    span(:'lo'::timestamptz, :'hi'::timestamptz, true, true)) AS o
WHERE t.trip && stbox(:'region'::geometry)
  AND eIntersects(t.trip, :'region'::geometry)
  AND eIntersects(atTime(o.occurrence,
    span(:'lo'::timestamptz, :'hi'::timestamptz, true, true)), :'region'::geometry);
