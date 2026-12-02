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

"""Read the output of one timing session and write its rows of timing.csv.

Usage: psql ... < session.sql | python3 -I timing_parse.py >> timing.csv
The session prints a marker line `@@query,window,repr,run` before each
`EXPLAIN (ANALYZE, FORMAT JSON)`, whose plan follows as JSON text. Each plan
gives one row: query, window, repr, run, the Execution Time and the Planning
Time in milliseconds, and the rows of the top plan node (of its first child
for a data-modifying statement without RETURNING, which returns none).
Run 0 is the untimed warm-up of the session, kept so that the cold and the
warm times can both be read.
"""
import json
import sys

MARK = "@@"


def rows_of(plan):
    if plan.get("Node Type") == "ModifyTable" and plan.get("Plans"):
        return plan["Plans"][0]["Actual Rows"]
    return plan["Actual Rows"]


def main():
    key, buf = None, []

    def flush():
        if key is None:
            return
        text = "\n".join(buf).strip()
        if not text:
            sys.exit(f"no plan after the marker {key}")
        p = json.loads(text)[0]
        print(f"{key},{p['Execution Time']:.3f},{p['Planning Time']:.3f},"
              f"{rows_of(p['Plan'])}")

    for line in sys.stdin:
        line = line.rstrip("\n")
        if line.startswith(MARK):
            flush()
            key, buf = line[len(MARK):], []
        else:
            buf.append(line)
    flush()


main()
