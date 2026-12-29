#!/bin/sh
#    OpenFetch
#    Copyright (C) 2026 Saurabh Kumar Yadav
#
#    This program is free software: you can redistribute it and/or modify
#    it under the terms of the GNU General Public License as published by
#    the Free Software Foundation, either version 3 of the License, or
#    (at your option) any later version.
#
#    This program is distributed in the hope that it will be useful,
#    but WITHOUT ANY WARRANTY; without even the implied warranty of
#    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#    GNU General Public License for more details.
#
#    You should have received a copy of the GNU General Public License
#    along with this program.  If not, see <https://www.gnu.org/licenses/>.
#
#    Adapted from the same script of OpenAir (same author, same license) on 29 Dec 2026:
#    the names are OpenFetch's.

# Packs a release build of OpenFetch.app into build/dist/OpenFetch-<version>-macos.dmg.
#   flutter build macos --release && tools/make_dmg.sh [version]
set -e
root="$(cd "$(dirname "$0")/.." && pwd)"
version="${1:-$(sed -n 's/^version: *\([^+]*\).*/\1/p' "$root/pubspec.yaml")}"
app="$root/build/macos/Build/Products/Release/OpenFetch.app"
[ -d "$app" ] || { echo "Build first: flutter build macos --release"; exit 1; }
stage="$root/build/dmg"
out="$root/build/dist/OpenFetch-$version-macos.dmg"
rm -rf "$stage" && mkdir -p "$stage" "$(dirname "$out")"
cp -R "$app" "$stage/"
ln -s /Applications "$stage/Applications"
rm -f "$out"
hdiutil create -volname OpenFetch -srcfolder "$stage" -ov -format UDZO "$out" >/dev/null
rm -rf "$stage"
echo "$out"
