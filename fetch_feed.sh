#!/bin/bash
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

# Fetch a feed of the article and prepare the directory that run.sh reads.
# Usage: fetch_feed.sh <name> <feed directory>
# The name is one of the first column of feeds/FEEDS. The file is the copy
# kept as an asset of the release "feeds" of this repository; it is checked
# against the SHA-256 of feeds/FEEDS, unzipped, and, for a feed restricted to
# one agency, restricted to it by subset_feed.py.
set -euo pipefail
KIT="$(cd "$(dirname "$0")" && pwd)"
NAME="$1"; DIR="$2"
RELEASE=https://github.com/MobilityDB/MobilityDB-Periodic/releases/download/feeds
LINE=$(awk -F'\t' -v n="$NAME" '$1 == n' "$KIT/feeds/FEEDS")
[ -n "$LINE" ] || { echo "no feed $NAME in feeds/FEEDS" >&2; exit 1; }
IFS=$'\t' read -r _ FILE SHA AGENCY _ <<< "$LINE"
mkdir -p "$DIR"
ZIP="$DIR/$FILE"
[ -f "$ZIP" ] || curl -fL --retry 3 -o "$ZIP" "$RELEASE/$FILE"
echo "$SHA  $ZIP" | sha256sum -c -
if [ "$AGENCY" = - ]; then
  unzip -o -q "$ZIP" -d "$DIR/feed"
else
  unzip -o -q "$ZIP" -d "$DIR/full"
  python3 -I "$KIT/subset_feed.py" "$DIR/full" "$AGENCY" "$DIR/feed"
fi
echo "feed in $DIR/feed: bash run.sh $DIR/feed <output directory>"
