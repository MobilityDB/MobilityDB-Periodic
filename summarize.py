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

"""Summarize timing.csv into summary.csv.

Usage: python3 -I summarize.py <output directory>
For each query, window and representation, over the timed runs (run >= 1;
run 0 is the warm-up of the session): the number of runs, the median, the
mean, the standard deviation, the 95% confidence interval of the mean from
the Student t distribution, the minimum and the maximum, and the time of the
warm-up run, all in milliseconds, with the rows the query returned.
"""
import csv
import math
import os
import statistics
import sys

# Two-sided 95% quantiles of the Student t distribution by degrees of freedom
T95 = {1: 12.706, 2: 4.303, 3: 3.182, 4: 2.776, 5: 2.571, 6: 2.447,
       7: 2.365, 8: 2.306, 9: 2.262, 10: 2.228, 14: 2.145, 19: 2.093,
       29: 2.045}


def t95(df):
    return T95[max(k for k in T95 if k <= df)]


def main():
    out = sys.argv[1]
    cells, warm, rows = {}, {}, {}
    with open(os.path.join(out, "timing.csv"), newline="") as f:
        for r in csv.DictReader(f):
            k = (r["query"], r["window"], r["repr"])
            if int(r["run"]) == 0:
                warm[k] = float(r["ms"])
            else:
                cells.setdefault(k, []).append(float(r["ms"]))
            rows[k] = r["rows"]
    with open(os.path.join(out, "summary.csv"), "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["query", "window", "repr", "runs", "median", "mean", "sd",
                    "ci95_low", "ci95_high", "min", "max", "warmup", "rows"])
        for k, v in cells.items():
            n, mean = len(v), statistics.fmean(v)
            sd = statistics.stdev(v) if n > 1 else 0.0
            h = t95(n - 1) * sd / math.sqrt(n) if n > 1 else 0.0
            w.writerow([*k, n, f"{statistics.median(v):.3f}", f"{mean:.3f}",
                        f"{sd:.3f}", f"{mean - h:.3f}", f"{mean + h:.3f}",
                        f"{min(v):.3f}", f"{max(v):.3f}",
                        f"{warm.get(k, float('nan')):.3f}", rows[k]])


main()
