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

-- Q2, R3 with the origins as rows: the B-tree on the start of each occurrence
-- selects the occurrences meeting the period, as in Q1; their templates are
-- kept when they cross the region, which a time shift does not change, and
-- only the remaining occurrences are built, restricted to the period and tested
SELECT o.trip_id, o.origin
FROM trip_origin o JOIN trip_template t USING (trip_id)
WHERE o.tstart BETWEEN :'lo'::timestamptz - :'dmax'::interval
    AND :'hi'::timestamptz
  AND o.tstart + (t.umax - t.umin) >= :'lo'::timestamptz
  AND t.trip && stbox(:'region'::geometry)
  AND eIntersects(t.trip, :'region'::geometry)
  AND eIntersects(atTime(occurrence(t.trip, t.ref, o.origin),
    span(:'lo'::timestamptz, :'hi'::timestamptz, true, true)),
    :'region'::geometry);
