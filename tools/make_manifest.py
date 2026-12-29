#!/usr/bin/env python3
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

# Writes latest.json for a release: every package's size and SHA-256 by kind, which the app reads
# to update itself. The release run signs the output.
#   tools/make_manifest.py DIST_DIR VERSION > DIST_DIR/latest.json

import hashlib
import json
import os
import re
import sys

dist, version = sys.argv[1], sys.argv[2]
v = re.escape(version)
kinds = {
    rf"OpenFetch-{v}-macos\.dmg": "macos",
    r"OpenFetch-Setup\.exe": "windows",
    rf"OpenFetch-{v}-linux-x86_64\.AppImage": "linux-appimage",
    rf"OpenFetch-{v}-linux-x64\.tar\.gz": "linux-tar",
    rf"OpenFetch-{v}-android-([\w-]+)\.apk": "android-{}",
}

files = {}
for name in sorted(os.listdir(dist)):
    for pattern, kind in kinds.items():
        m = re.fullmatch(pattern, name)
        if not m:
            continue
        path = os.path.join(dist, name)
        h = hashlib.sha256()
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        files[kind.format(*m.groups())] = {"name": name, "size": os.path.getsize(path), "sha256": h.hexdigest()}

if not files:
    sys.exit(f"no packages for {version} in {dist}")
json.dump({"version": version, "files": files}, sys.stdout, indent=1, sort_keys=True)
sys.stdout.write("\n")
